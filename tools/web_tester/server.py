#!/usr/bin/env python3
"""
ShortsSplitter Web Tester & Video Processing Server
--------------------------------------------------
A local web application to test video splitting, 9:16 Shorts conversions,
crop-to-fill, blurred backgrounds, and solid letterbox padding directly
on your computer before exporting to your phone.

Uses standard Python library (no external pip dependencies needed) + system FFmpeg.
"""

import http.server
import json
import mimetypes
import os
import re
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import urllib.parse
import uuid
from email.message import Message
from pathlib import Path

_THIS_DIR = str(Path(__file__).resolve().parent)
if _THIS_DIR not in sys.path:
    sys.path.insert(0, _THIS_DIR)

from youtube_ai_service import (  # noqa: E402
    AI_PROVIDER_PRESETS,
    CATEGORY_CHOICES,
    LANGUAGE_CHOICES,
    UploadPausedError,
    YOUTUBE_API_BASE,
    YOUTUBE_THUMBNAIL_URL,
    YOUTUBE_UPLOAD_URL,
    YouTubeAiConfigStore,
    add_video_to_playlist,
    compute_schedule_timestamps,
    create_youtube_playlist,
    extract_auto_thumbnail,
    generate_ai_metadata_for_clip,
    merge_gemini_keys,
    normalize_youtube_metadata,
    parse_gemini_keys,
    resolve_is_short,
    test_ai_connection,
    upload_custom_thumbnail,
    upload_video_resumable,
)
from youtube_metadata_guard import derive_safe_playlist_title  # noqa: E402
from youtube_seo_cache import YouTubeSeoCacheStore  # noqa: E402

# Directories
BASE_DIR = Path(__file__).resolve().parent
PROJECT_DIR = BASE_DIR.parent.parent
UPLOADS_DIR = BASE_DIR / "uploads"
OUTPUTS_DIR = BASE_DIR / "outputs"
SAMPLES_DIR = BASE_DIR / "samples"
THUMBS_DIR = BASE_DIR / "temp" / "thumbs"

UPLOADS_DIR.mkdir(parents=True, exist_ok=True)
OUTPUTS_DIR.mkdir(parents=True, exist_ok=True)
SAMPLES_DIR.mkdir(parents=True, exist_ok=True)
THUMBS_DIR.mkdir(parents=True, exist_ok=True)
YT_AI_STORE = YouTubeAiConfigStore(BASE_DIR)
YT_SEO_CACHE = YouTubeSeoCacheStore(BASE_DIR / "temp" / "yt_seo_cache.db")

# Asynchronous FFmpeg export job registry (eliminates long idle HTTP connections)
JOBS_LOCK = threading.Lock()
JOBS = {}
JOB_TTL_SECONDS = 7200

# Copy /tmp sample if it exists
TMP_SAMPLE = Path("/tmp/test_video/source_23s.mp4")
if TMP_SAMPLE.exists() and not (SAMPLES_DIR / "sample_23s.mp4").exists():
    try:
        shutil.copy(TMP_SAMPLE, SAMPLES_DIR / "sample_23s.mp4")
    except Exception:
        pass


def get_ffmpeg_path():
    p = shutil.which("ffmpeg")
    if p:
        return p
    local_p = Path.home() / ".local/bin/ffmpeg"
    if local_p.exists():
        return str(local_p)
    return "ffmpeg"


def get_ffprobe_path():
    p = shutil.which("ffprobe")
    if p:
        return p
    local_p = Path.home() / ".local/bin/ffprobe"
    if local_p.exists():
        return str(local_p)
    return "ffprobe"


FFMPEG = get_ffmpeg_path()
FFPROBE = get_ffprobe_path()

_PROBE_CACHE_LOCK = threading.Lock()
_PROBE_CACHE = {}


def probe_raw_uneditlisted_duration(file_path):
    """
    Probes true packet/track span ignoring MP4 `elst` edit lists (`-ignore_editlist 1`).
    YouTube checks raw decoded/packet span rather than edit-list trims, so a nominal
    180.000s clip with B-frame DTS shift (-0.083s) or AAC priming (-0.021s) reports
    ~180.083s raw duration and triggers 3:01 standard-video classification.
    """
    cmd = [
        FFPROBE,
        "-ignore_editlist", "1",
        "-v", "quiet",
        "-print_format", "json",
        "-show_format",
        "-show_streams",
        str(file_path),
    ]
    try:
        res = subprocess.run(cmd, capture_output=True, text=True, check=True)
        data = json.loads(res.stdout)
    except Exception:
        return 0.0

    candidates = []
    fmt = data.get("format") or {}
    try:
        fd = float(fmt.get("duration") or 0.0)
        if fd > 0.0:
            candidates.append(fd)
    except (TypeError, ValueError):
        pass
    for st in data.get("streams") or []:
        try:
            sd = float(st.get("duration") or 0.0)
            ss = float(st.get("start_time") or 0.0)
            if sd > 0.0:
                candidates.append(sd + max(0.0, ss))
        except (TypeError, ValueError):
            pass
    return round(max(candidates), 3) if candidates else 0.0


def prepare_shorts_safe_upload_clip(clip_path: Path, nominal_duration: float = 0.0):
    """
    Ensures any clip uploaded as a YouTube Short has raw un-edited duration strictly
    below 179.5s (by stream-copy trimming tail packets past 178.900s with
    `-avoid_negative_ts make_zero`) so YouTube never rounds 180.083s up to 3:01.
    Returns `(upload_path, should_delete_after_upload)`.
    """
    raw_probe = probe_raw_uneditlisted_duration(clip_path)
    eff_dur = max(float(nominal_duration or 0.0), float(raw_probe or 0.0))
    if eff_dur <= 179.4 or eff_dur > 182.0:
        return clip_path, False

    tmp_out = THUMBS_DIR / f"shorts_safe_{uuid.uuid4().hex[:10]}.mp4"
    copy_cmd = [
        FFMPEG, "-y", "-v", "error",
        "-i", str(clip_path),
        "-t", "178.900",
        "-map", "0:v:0", "-map", "0:a?",
        "-c", "copy",
        "-avoid_negative_ts", "make_zero",
        "-movflags", "+faststart",
        str(tmp_out),
    ]
    try:
        res = subprocess.run(copy_cmd, capture_output=True, text=True)
        if res.returncode == 0 and tmp_out.exists() and tmp_out.stat().st_size > 2048:
            trimmed_raw = probe_raw_uneditlisted_duration(tmp_out)
            if 0.0 < trimmed_raw <= 179.5:
                return tmp_out, True

        # Rare GOP/editlist edge case: fast single-pass zero-B-frame re-encode tail guard
        enc_cmd = [
            FFMPEG, "-y", "-v", "error",
            "-i", str(clip_path),
            "-t", "178.900",
            "-map", "0:v:0", "-map", "0:a?",
            "-c:v", "libx264", "-preset", "ultrafast", "-crf", "22",
            "-pix_fmt", "yuv420p", "-bf", "0",
            "-c:a", "aac", "-b:a", "192k", "-ar", "48000",
            "-avoid_negative_ts", "make_zero",
            "-movflags", "+faststart",
            str(tmp_out),
        ]
        res_enc = subprocess.run(enc_cmd, capture_output=True, text=True)
        if res_enc.returncode == 0 and tmp_out.exists() and tmp_out.stat().st_size > 2048:
            return tmp_out, True
    except Exception:
        pass
    try:
        if tmp_out.exists():
            tmp_out.unlink()
    except OSError:
        pass
    return clip_path, False


def probe_video(file_path, verify_tail=True):
    """Probes a video file using ffprobe (memoized by path, mtime, and size)."""
    if not os.path.exists(file_path):
        return None

    try:
        st = os.stat(file_path)
        cache_key = (str(file_path), st.st_mtime_ns, st.st_size, bool(verify_tail))
    except OSError:
        cache_key = None

    if cache_key is not None:
        with _PROBE_CACHE_LOCK:
            cached = _PROBE_CACHE.get(cache_key)
            if cached is not None:
                return dict(cached)

    cmd = [
        FFPROBE,
        "-v", "quiet",
        "-print_format", "json",
        "-show_format",
        "-show_streams",
        str(file_path)
    ]
    try:
        res = subprocess.run(cmd, capture_output=True, text=True, check=True)
        data = json.loads(res.stdout)
    except Exception as e:
        print(f"Error probing {file_path}: {e}")
        return None

    streams = data.get("streams", [])
    format_info = data.get("format", {})

    video_stream = next((s for s in streams if s.get("codec_type") == "video"), None)
    audio_stream = next((s for s in streams if s.get("codec_type") == "audio"), None)

    # Collect all audio streams to detect multi-track and surround sound
    audio_streams = []
    default_audio_idx = 0
    a_idx = 0
    for s in streams:
        if s.get("codec_type") == "audio":
            tags = s.get("tags", {})
            lang = tags.get("language", f"track_{a_idx+1}")
            title = tags.get("title", f"Track {a_idx+1} ({lang.upper()})")
            disposition = s.get("disposition", {})
            is_default = disposition.get("default", 0) == 1
            if is_default:
                default_audio_idx = a_idx
            channels = int(s.get("channels", 2))
            ch_layout = s.get("channel_layout", "stereo")
            audio_streams.append({
                "audio_index": a_idx,
                "stream_index": int(s.get("index", 0)),
                "language": lang,
                "title": title,
                "channels": channels,
                "channel_layout": ch_layout,
                "is_default": is_default
            })
            a_idx += 1

    width = int(video_stream.get("width", 0)) if video_stream else 0
    height = int(video_stream.get("height", 0)) if video_stream else 0

    # Rotation tag handling
    rotation = 0
    if video_stream:
        side_data_list = video_stream.get("side_data_list", [])
        for sd in side_data_list:
            if "rotation" in sd:
                rotation = int(sd["rotation"])
        if "tags" in video_stream and "rotate" in video_stream["tags"]:
            try:
                rotation = int(video_stream["tags"]["rotate"])
            except ValueError:
                pass

    if rotation in [90, 270, -90, -270]:
        width, height = height, width

    duration = float(format_info.get("duration", 0.0))
    if duration <= 0.0 and video_stream:
        duration = float(video_stream.get("duration", 0.0))

    # Guard against truncated/incomplete video files (e.g. partial download or interrupted copy)
    is_truncated = False
    original_duration = duration
    if verify_tail and duration > 5.0 and video_stream:
        chk_target = max(0.0, duration - 2.0)
        chk_cmd = [
            FFMPEG, "-v", "error", "-ss", f"{chk_target:.2f}",
            "-i", str(file_path), "-frames:v", "1", "-f", "null", "-"
        ]
        chk_res = subprocess.run(chk_cmd, capture_output=True, text=True)
        if chk_res.returncode != 0 or "ended prematurely" in chk_res.stderr or "nothing was encoded" in chk_res.stderr:
            is_truncated = True
            low = 0.0
            high = duration
            for _ in range(12):
                mid = (low + high) / 2.0
                mid_cmd = [
                    FFMPEG, "-v", "error", "-ss", f"{mid:.2f}",
                    "-i", str(file_path), "-frames:v", "1", "-f", "null", "-"
                ]
                mid_res = subprocess.run(mid_cmd, capture_output=True, text=True)
                if mid_res.returncode == 0 and "ended prematurely" not in mid_res.stderr and "nothing was encoded" not in mid_res.stderr:
                    low = mid
                else:
                    high = mid
            duration = round(low, 2)

    fps = 30.0
    if video_stream and "r_frame_rate" in video_stream:
        parts = video_stream["r_frame_rate"].split("/")
        if len(parts) == 2 and float(parts[1]) > 0:
            fps = round(float(parts[0]) / float(parts[1]), 2)

    aspect_ratio = f"{width}:{height}"
    if width > 0 and height > 0:
        ratio_val = width / height
        if abs(ratio_val - (16 / 9)) < 0.05:
            aspect_ratio = "16:9 (Landscape)"
        elif abs(ratio_val - (9 / 16)) < 0.05:
            aspect_ratio = "9:16 (Shorts/Vertical)"
        elif abs(ratio_val - 1.0) < 0.05:
            aspect_ratio = "1:1 (Square)"
        elif abs(ratio_val - (4 / 3)) < 0.05:
            aspect_ratio = "4:3 (Standard)"
        else:
            aspect_ratio = f"{width}x{height} ({ratio_val:.2f}:1)"

    size_bytes = int(format_info.get("size", os.path.getsize(file_path)))
    size_mb = f"{size_bytes / (1024 * 1024):.2f} MB"

    raw_duration = duration
    if 178.0 <= duration <= 182.5:
        probed_raw = probe_raw_uneditlisted_duration(file_path)
        if probed_raw > 0.0:
            raw_duration = max(duration, probed_raw)

    result_meta = {
        "filepath": str(file_path),
        "filename": os.path.basename(file_path),
        "width": width,
        "height": height,
        "duration": round(duration, 3),
        "raw_duration": round(raw_duration, 3),
        "duration_ms": int(round(duration * 1000)),
        "duration_formatted": f"{int(duration // 60)}:{int(duration % 60):02d}.{int(round((duration % 1) * 1000)):03d}",
        "fps": fps,
        "aspect_ratio": aspect_ratio,
        "has_video": video_stream is not None,
        "video_codec": video_stream.get("codec_name", "unknown") if video_stream else "none",
        "has_audio": len(audio_streams) > 0,
        "audio_codec": audio_stream.get("codec_name", "unknown") if audio_stream else "none",
        "audio_streams": audio_streams,
        "default_audio_idx": default_audio_idx,
        "size_bytes": size_bytes,
        "size_mb": size_mb,
        "is_truncated": is_truncated,
        "original_duration": round(original_duration, 2),
        "original_duration_formatted": f"{int(original_duration // 60)}:{int(original_duration % 60):02d}",
    }
    if cache_key is not None:
        with _PROBE_CACHE_LOCK:
            if len(_PROBE_CACHE) > 256:
                _PROBE_CACHE.clear()
            _PROBE_CACHE[cache_key] = result_meta
    return dict(result_meta)


MAX_SHORTS_DURATION_SECONDS = 180.0
DEFAULT_SHORTS_MARGIN_SECONDS = 1.0


def plan_clips(
    source_duration,
    split_duration,
    trim_start=0.0,
    trim_end=None,
    merge_remainder=True,
    base_name="video",
    shorts_margin=DEFAULT_SHORTS_MARGIN_SECONDS,
):
    """
    Computes clip segments strictly according to ShortsSplitter rules:
    - Zero gaps, zero overlaps
    - Default 1.0s safety margin under 180s (179.0s effective max) so AAC/MP4 headers never push YouTube Shorts to 3:01
    - Trailing remainder < 3.0s merged into penultimate clip if sum <= effective cap
    """
    if trim_end is None or trim_end <= 0 or trim_end > source_duration:
        trim_end = source_duration
    trim_start = max(0.0, float(trim_start))
    trim_end = min(source_duration, float(trim_end))
    active_duration = max(0.0, trim_end - trim_start)

    margin = max(0.0, min(5.0, float(DEFAULT_SHORTS_MARGIN_SECONDS if shorts_margin is None else shorts_margin)))
    effective_cap = max(1.0, MAX_SHORTS_DURATION_SECONDS - margin)
    effective_split = min(float(split_duration), effective_cap) if float(split_duration or 0) > 0 else 0.0

    if effective_split <= 0 or effective_split >= active_duration:
        return [{
            "index": 1,
            "start": round(trim_start, 3),
            "end": round(trim_end, 3),
            "duration": round(active_duration, 3),
            "name": f"{base_name}_part_001.mp4"
        }]

    segments = []
    current_time = trim_start
    index = 1

    while current_time < trim_end:
        end_time = min(current_time + effective_split, trim_end)
        dur = end_time - current_time
        if dur <= 0.05:
            break
        segments.append({
            "index": index,
            "start": round(current_time, 3),
            "end": round(end_time, 3),
            "duration": round(dur, 3),
            "name": f"{base_name}_part_{index:03d}.mp4"
        })
        current_time = end_time
        index += 1

    if len(segments) > 1:
        last = segments[-1]
        penultimate = segments[-2]
        if merge_remainder and last["duration"] < 3.0 and (penultimate["duration"] + last["duration"]) <= effective_cap:
            penultimate["duration"] = round(penultimate["duration"] + last["duration"], 3)
            penultimate["end"] = last["end"]
            segments.pop()
        elif last["duration"] < 1.0 and penultimate["duration"] > 2.0:
            adjusted_cut = round(trim_end - 1.0, 3)
            penultimate["end"] = adjusted_cut
            penultimate["duration"] = round(adjusted_cut - penultimate["start"], 3)
            last["start"] = adjusted_cut
            last["duration"] = round(trim_end - adjusted_cut, 3)

    return segments


def get_bold_font(font_size=52):
    font_candidates = [
        "/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf",
        "/usr/share/fonts/truetype/liberation/LiberationSans-Bold.ttf",
        "/usr/share/fonts/truetype/freefont/FreeSansBold.ttf",
        "/usr/share/fonts/truetype/noto/NotoSans-Bold.ttf",
        "/usr/share/fonts/truetype/noto/NotoSans-Regular.ttf",
    ]
    from PIL import ImageFont
    for fp in font_candidates:
        if os.path.exists(fp):
            try:
                return ImageFont.truetype(fp, font_size)
            except Exception:
                pass
    try:
        return ImageFont.load_default(size=font_size)
    except Exception:
        return ImageFont.load_default()


def _wrap_overlay_lines(draw, text, font, max_text_width):
    """Wraps all text onto lines fitting max_text_width without dropping words."""
    lines = []
    for raw_para in str(text).splitlines() or [""]:
        words = raw_para.split(" ")
        current = ""
        for word in words:
            candidate = word if not current else f"{current} {word}"
            bbox = draw.textbbox((0, 0), candidate, font=font)
            if (bbox[2] - bbox[0]) <= max_text_width or not current:
                current = candidate
            else:
                lines.append(current)
                current = word
        if current:
            lines.append(current)
    return lines or [str(text)]


def resolve_overlay_text_tokens(template, clip_idx, total_parts, base_name="video"):
    """Substitutes {n}, {total}, and {name} tokens in an overlay template/custom message."""
    if not template or not str(template).strip():
        return None
    return (
        str(template)
        .strip()
        .replace("{n}", str(clip_idx))
        .replace("{total}", str(total_parts))
        .replace("{name}", str(base_name or "video"))
    )


def _draw_overlay_pill(draw, text, width, height, position="top_center", font_size=52):
    """Draws a single auto-wrapped dark rounded pill badge onto a transparent RGBA canvas."""
    scale_factor = max(0.5, width / 1080.0)
    pad_x = max(20, int(34 * scale_factor))
    pad_y = max(10, int(16 * scale_factor))
    margin_edge = max(24, int(48 * scale_factor))
    max_text_width = max(120, int(width * 0.80))

    min_font_size = max(18, int(22 * scale_factor))
    effective_font_size = max(28, int(font_size * scale_factor))
    font = get_bold_font(effective_font_size)
    lines = _wrap_overlay_lines(draw, text, font, max_text_width)
    joined = "\n".join(lines)
    line_spacing = max(6, int(10 * scale_factor))

    while effective_font_size > min_font_size:
        bbox_chk = draw.multiline_textbbox((0, 0), joined, font=font, spacing=line_spacing, align="center")
        if (bbox_chk[2] - bbox_chk[0]) <= max_text_width and len(lines) <= 3:
            break
        effective_font_size = max(min_font_size, effective_font_size - 4)
        font = get_bold_font(effective_font_size)
        lines = _wrap_overlay_lines(draw, text, font, max_text_width)
        joined = "\n".join(lines)

    bbox = draw.multiline_textbbox((0, 0), joined, font=font, spacing=line_spacing, align="center")
    text_w = bbox[2] - bbox[0]
    text_h = bbox[3] - bbox[1]

    badge_w = text_w + (pad_x * 2)
    badge_h = text_h + (pad_y * 2)

    if position in ("bottom_center", "bottom_left", "bottom_right"):
        y0 = int(height * 0.78)
    elif position == "center":
        y0 = (height - badge_h) // 2
    else:  # top_center, top_left, top_right
        y0 = int(height * 0.14)

    if position in ("top_left", "bottom_left"):
        x0 = margin_edge
    elif position in ("top_right", "bottom_right"):
        x0 = width - badge_w - margin_edge
    else:
        x0 = (width - badge_w) // 2

    x0 = max(16, min(x0, width - badge_w - 16))
    y0 = max(16, min(y0, height - badge_h - 16))
    x1 = x0 + badge_w
    y1 = y0 + badge_h

    pill_radius = min(badge_h // 2, max(24, int(36 * scale_factor))) if len(lines) > 1 else (badge_h // 2)
    border_w = max(2, int(2 * scale_factor))

    draw.rounded_rectangle(
        [x0, y0, x1, y1],
        radius=pill_radius,
        fill=(15, 17, 26, 210),
        outline=(255, 255, 255, 55),
        width=border_w
    )

    text_x = x0 + pad_x - bbox[0]
    text_y = y0 + pad_y - bbox[1]
    shadow_offset = max(2, int(2 * scale_factor))

    draw.multiline_text(
        (text_x + shadow_offset, text_y + shadow_offset),
        joined,
        font=font,
        fill=(0, 0, 0, 200),
        spacing=line_spacing,
        align="center",
    )
    draw.multiline_text(
        (text_x, text_y),
        joined,
        font=font,
        fill=(255, 255, 255, 255),
        spacing=line_spacing,
        align="center",
    )


def create_text_overlay_png(
    text,
    width=1080,
    height=1920,
    position="top_center",
    font_size=52,
    out_path=None,
    secondary_text=None,
    secondary_position=None,
):
    """
    Renders primary overlay text (and optional secondary pill such as 'To Be Continued...' / 'The End')
    into a single transparent PNG file matching ShortsSplitter's safe zones.
    """
    try:
        from PIL import Image, ImageDraw
        if out_path is None:
            out_path = str(OUTPUTS_DIR / f".tmp_overlay_{int(time.time() * 1000)}.png")
        img = Image.new("RGBA", (width, height), (0, 0, 0, 0))
        draw = ImageDraw.Draw(img)

        if text and str(text).strip():
            _draw_overlay_pill(draw, text, width, height, position=position, font_size=font_size)

        if secondary_text and str(secondary_text).strip():
            sec_pos = secondary_position
            if not sec_pos:
                sec_pos = "top_center" if position.startswith("bottom") else "bottom_center"
            # Slightly refined secondary pill size when paired with a primary part badge
            sec_font_size = max(36, int(font_size * 0.92)) if (text and str(text).strip()) else font_size
            _draw_overlay_pill(draw, secondary_text, width, height, position=sec_pos, font_size=sec_font_size)

        img.save(out_path, "PNG")
        return out_path
    except Exception as e:
        print(f"Overlay creation failed: {e}")
        return None


def build_ffmpeg_command(
    input_path,
    output_path,
    start,
    duration,
    mode="blur_background",
    aspect_ratio="9:16",
    bg_color="black",
    vertical_align="center",
    overlay_text=None,
    overlay_position="top_center",
    font_size=52,
    clip_idx=1,
    total_clips=1,
    total_parts=None,
    base_name=None,
    overlay_png_path=None,
    secondary_overlay_text=None,
    secondary_overlay_position=None,
    audio_track_idx=0,
    resolution="1080p"
):
    """
    Builds the FFmpeg command matching ShortsSplitter FilterGraphBuilder:
    Supports 1080p (Full HD) and 4K (Ultra HD) output resolutions.
    CRITICAL: ALWAYS maps video with -map 0:v (or -map [outv]) AND a SINGLE stereo audio track
    (-map 0:a:{idx}?, -ac 2, -ar 48000) to guarantee 100% Android & YouTube Shorts compliance.
    """
    # Safe audio mapping: exactly 1 audio stream, preventing multi-track breakage in mobile apps
    audio_map = f"0:a:{audio_track_idx}?" if audio_track_idx is not None else "0:a:0?"

    # Resolve target canvas dimensions based on aspect ratio and resolution
    is_4k = (resolution == "4k")
    if is_4k:
        if aspect_ratio == "1:1":
            target_w, target_h = 2160, 2160
        elif aspect_ratio == "16:9":
            target_w, target_h = 3840, 2160
        elif aspect_ratio == "4:5":
            target_w, target_h = 2160, 2700
        elif aspect_ratio == "original" or mode == "original":
            meta = probe_video(input_path)
            if meta and meta.get("width") and meta.get("height"):
                target_w = (int(meta["width"]) // 2) * 2
                target_h = (int(meta["height"]) // 2) * 2
            else:
                target_w, target_h = 3840, 2160
        else:  # 9:16 4K Shorts/Reels/TikTok
            target_w, target_h = 2160, 3840
        h264_level = "5.1"
        crf_val = "18"  # Visually lossless cinema mastering quality for 4K
        audio_bitrate = "320k"
    else:
        if aspect_ratio == "1:1":
            target_w, target_h = 1080, 1080
        elif aspect_ratio == "16:9":
            target_w, target_h = 1920, 1080
        elif aspect_ratio == "4:5":
            target_w, target_h = 1080, 1350
        elif aspect_ratio == "original" or mode == "original":
            meta = probe_video(input_path)
            if meta and meta.get("width") and meta.get("height"):
                target_w = (int(meta["width"]) // 2) * 2
                target_h = (int(meta["height"]) // 2) * 2
            else:
                target_w, target_h = 1920, 1080
        else:  # 9:16 standard 1080p Shorts/Reels/TikTok
            target_w, target_h = 1080, 1920
        h264_level = "4.1"
        crf_val = "22"  # Balanced high quality standard
        audio_bitrate = "192k"

    # Sanitize color string for FFmpeg pad filter
    color_val = bg_color.strip() if bg_color else "black"
    if color_val.startswith("#"):
        color_val = f"0x{color_val[1:]}"
    elif color_val.lower() == "dark grey" or color_val.lower() == "dark grey":
        color_val = "0x212121"

    # Vertical alignment expression for pad and overlay filters
    if vertical_align == "top":
        pad_y = "0"
        overlay_y = "0"
    elif vertical_align == "bottom":
        pad_y = "(oh-ih)"
        overlay_y = "(H-h)"
    else:  # center
        pad_y = "(oh-ih)/2"
        overlay_y = "(H-h)/2"

    cmd = [
        FFMPEG,
        "-y",
        "-ss", f"{start:.3f}",
        "-i", input_path,
    ]

    overlay_png = None
    if overlay_text or secondary_overlay_text:
        resolved_total = total_parts if total_parts is not None else total_clips
        resolved_name = base_name or Path(input_path).stem
        text = resolve_overlay_text_tokens(
            overlay_text, clip_idx, resolved_total, resolved_name
        ) if overlay_text else None
        sec_text = resolve_overlay_text_tokens(
            secondary_overlay_text, clip_idx, resolved_total, resolved_name
        ) if secondary_overlay_text else None
        if text or sec_text:
            overlay_png = create_text_overlay_png(
                text,
                target_w,
                target_h,
                position=overlay_position,
                font_size=font_size,
                out_path=overlay_png_path,
                secondary_text=sec_text,
                secondary_position=secondary_overlay_position,
            )
            if overlay_png:
                cmd.extend(["-i", overlay_png])

    safe_duration = float(duration)
    if 179.5 < safe_duration <= MAX_SHORTS_DURATION_SECONDS and aspect_ratio != "16:9":
        safe_duration = 179.5
    cmd.extend(["-t", f"{safe_duration:.3f}"])

    if overlay_png:
        # Complex filter overlay with PNG
        if mode == "crop_to_fill":
            fc = (
                f"[0:v]scale={target_w}:{target_h}:force_original_aspect_ratio=increase,crop={target_w}:{target_h},setsar=1[v_base];"
                f"[v_base][1:v]overlay=0:0[outv]"
            )
        elif mode == "blur_background":
            fc = (
                f"[0:v]scale=108:192:force_original_aspect_ratio=increase,crop=108:192,boxblur=5:1,scale={target_w}:{target_h}:flags=bicubic[bg];"
                f"[0:v]scale={target_w}:{target_h}:force_original_aspect_ratio=decrease,scale=trunc(iw/2)*2:trunc(ih/2)*2[fg];"
                f"[bg][fg]overlay=(W-w)/2:{overlay_y},setsar=1[v_base];"
                f"[v_base][1:v]overlay=0:0[outv]"
            )
        elif mode == "solid_color" or mode == "black_letterbox":
            fc = (
                f"[0:v]scale={target_w}:{target_h}:force_original_aspect_ratio=decrease,scale=trunc(iw/2)*2:trunc(ih/2)*2,pad={target_w}:{target_h}:(ow-iw)/2:{pad_y}:color={color_val},setsar=1[v_base];"
                f"[v_base][1:v]overlay=0:0[outv]"
            )
        else:
            fc = (
                f"[0:v]scale=trunc(iw/2)*2:trunc(ih/2)*2,setsar=1[v_base];"
                f"[v_base][1:v]overlay=0:0[outv]"
            )

        cmd.extend([
            "-filter_complex", fc,
            "-map", "[outv]",
            "-map", audio_map,
        ])
    else:
        # Standard filter without PNG overlay
        if mode == "crop_to_fill":
            vf = f"scale={target_w}:{target_h}:force_original_aspect_ratio=increase,crop={target_w}:{target_h},setsar=1"
            cmd.extend([
                "-vf", vf,
                "-map", "0:v",
                "-map", audio_map,
            ])
        elif mode == "blur_background":
            fc = (
                f"[0:v]scale=108:192:force_original_aspect_ratio=increase,crop=108:192,boxblur=5:1,scale={target_w}:{target_h}:flags=bicubic[bg];"
                f"[0:v]scale={target_w}:{target_h}:force_original_aspect_ratio=decrease,scale=trunc(iw/2)*2:trunc(ih/2)*2[fg];"
                f"[bg][fg]overlay=(W-w)/2:{overlay_y},setsar=1[outv]"
            )
            cmd.extend([
                "-filter_complex", fc,
                "-map", "[outv]",
                "-map", audio_map,
            ])
        elif mode == "solid_color" or mode == "black_letterbox":
            vf = f"scale={target_w}:{target_h}:force_original_aspect_ratio=decrease,scale=trunc(iw/2)*2:trunc(ih/2)*2,pad={target_w}:{target_h}:(ow-iw)/2:{pad_y}:color={color_val},setsar=1"
            cmd.extend([
                "-vf", vf,
                "-map", "0:v",
                "-map", audio_map,
            ])
        else:
            vf = "scale=trunc(iw/2)*2:trunc(ih/2)*2,setsar=1"
            cmd.extend([
                "-vf", vf,
                "-map", "0:v",
                "-map", audio_map,
            ])

    # YouTube Shorts & Android 100% compliant encoding settings:
    # 1. H.264 High Profile (Level 4.1 for 1080p, Level 5.1 for 4K) with 2-second keyframe GOP interval
    # 2. AAC Stereo (2-channel downmix, 48kHz, 192k for 1080p, 320k for 4K) preventing surround failures
    # 3. MOOV atom at head (+faststart) for instant playback
    cmd.extend([
        "-c:v", "libx264",
        "-profile:v", "high",
        "-level", h264_level,
        "-preset", "veryfast",
        "-crf", crf_val,
        "-g", "48",
        "-keyint_min", "24",
        "-pix_fmt", "yuv420p",
        "-avoid_negative_ts", "make_zero",
        "-c:a", "aac",
        "-b:a", audio_bitrate,
        "-ac", "2",
        "-ar", "48000",
        "-movflags", "+faststart",
        "-max_muxing_queue_size", "1024",
        output_path
    ])

    return cmd


def _parse_ffmpeg_out_time(val_str):
    """Parses FFmpeg progress out_time (`HH:MM:SS.xxxxxx`) into seconds."""
    parts = val_str.strip().split(":")
    if len(parts) == 3:
        try:
            return float(parts[0]) * 3600.0 + float(parts[1]) * 60.0 + float(parts[2])
        except ValueError:
            return None
    return None


def _cleanup_expired_jobs():
    now = time.time()
    with JOBS_LOCK:
        expired = [
            jid for jid, job in JOBS.items()
            if job.get("status") in ("done", "error") and (now - job.get("updated_at", now)) > JOB_TTL_SECONDS
        ]
        for jid in expired:
            JOBS.pop(jid, None)


def execute_single_clip_job(data, progress_cb=None):
    """
    Executes single-clip transcoding & validation. Shared by both synchronous
    `/api/process_single` and resilient async `/api/process_single_start`.
    Returns `(http_status_code, json_payload)`.
    """
    file_path = data.get("filepath")
    if not file_path or not os.path.exists(file_path):
        return 400, {"error": "Input file not found"}

    mode = data.get("mode", "blur_background")
    aspect_ratio = data.get("aspect_ratio", "9:16")
    bg_color = data.get("bg_color", "black")
    vertical_align = data.get("vertical_align", "center")
    overlay_position = data.get("overlay_position", "top_center")
    font_size = int(data.get("font_size", 52))

    seg = data.get("segment", {})
    idx = int(seg.get("index", 1))
    start = float(seg.get("start", 0.0))
    duration = float(seg.get("duration", 0.0))
    total_clips = int(data.get("total_clips", 1))
    total_parts = int(data.get("total_parts") or total_clips)
    overlay_text = data.get("overlay_text")
    if overlay_text is not None and str(overlay_text).strip() == "":
        overlay_text = None
    secondary_overlay_text = data.get("secondary_overlay_text")
    if secondary_overlay_text is not None and str(secondary_overlay_text).strip() == "":
        secondary_overlay_text = None
    secondary_overlay_position = data.get("secondary_overlay_position")

    custom_base = data.get("custom_base_name") or Path(file_path).stem
    base_name = re.sub(r'[^a-zA-Z0-9_-]', '_', custom_base)
    timestamp = int(time.time())
    pad_width = max(3, len(str(max(total_clips, total_parts))))

    # Subfolder per video project: Movies/StoryFeed/[foldername]/[all_split_video]
    folder_name = data.get("folder_name") or base_name
    target_dir = OUTPUTS_DIR / folder_name
    target_dir.mkdir(parents=True, exist_ok=True)

    clip_name = f"{base_name}_part_{idx:0{pad_width}d}_{timestamp}.mp4"
    out_clip_path = str(target_dir / clip_name)

    audio_track_idx = data.get("audio_track_idx")
    if audio_track_idx is not None:
        audio_track_idx = int(audio_track_idx)
    else:
        source_meta = probe_video(file_path, verify_tail=False)
        audio_track_idx = source_meta.get("default_audio_idx", 0) if source_meta else 0

    resolution = data.get("resolution", "1080p")
    resolved_primary_text = resolve_overlay_text_tokens(
        overlay_text, idx, total_parts, base_name
    ) if overlay_text else None
    resolved_secondary_text = resolve_overlay_text_tokens(
        secondary_overlay_text, idx, total_parts, base_name
    ) if secondary_overlay_text else None
    combined_parts = [p for p in (resolved_primary_text, resolved_secondary_text) if p]
    resolved_overlay_text = " • ".join(combined_parts) if combined_parts else None
    temp_overlay_png = (
        str(OUTPUTS_DIR / f".tmp_overlay_{idx}_{int(time.time() * 1000)}.png")
        if resolved_overlay_text
        else None
    )

    cmd = build_ffmpeg_command(
        input_path=file_path,
        output_path=out_clip_path,
        start=start,
        duration=duration,
        mode=mode,
        aspect_ratio=aspect_ratio,
        bg_color=bg_color,
        vertical_align=vertical_align,
        overlay_text=overlay_text,
        overlay_position=overlay_position,
        font_size=font_size,
        clip_idx=idx,
        total_clips=total_clips,
        total_parts=total_parts,
        base_name=base_name,
        overlay_png_path=temp_overlay_png,
        secondary_overlay_text=secondary_overlay_text,
        secondary_overlay_position=secondary_overlay_position,
        audio_track_idx=audio_track_idx,
        resolution=resolution
    )

    t0 = time.time()
    stderr_text = ""
    returncode = 0
    try:
        if progress_cb is not None:
            cmd_progress = cmd[:-1] + ["-progress", "pipe:1", "-nostats", cmd[-1]]
            proc = subprocess.Popen(
                cmd_progress,
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                text=True,
                bufsize=1,
            )
            stderr_lines = []

            def _drain_stderr():
                try:
                    if proc.stderr is not None:
                        for line in proc.stderr:
                            stderr_lines.append(line)
                except Exception:
                    pass

            err_thread = threading.Thread(target=_drain_stderr, daemon=True)
            err_thread.start()

            cur_fps = None
            cur_speed = None
            if proc.stdout is not None:
                for raw_line in proc.stdout:
                    line = raw_line.strip()
                    if "=" not in line:
                        continue
                    key, val = line.split("=", 1)
                    if key == "fps":
                        cur_fps = val.strip()
                    elif key == "speed":
                        cur_speed = val.strip()
                    elif key == "out_time":
                        out_sec = _parse_ffmpeg_out_time(val)
                        if out_sec is not None and duration > 0:
                            pct = min(99, max(0, int((out_sec / duration) * 100)))
                            progress_cb(pct, cur_fps, cur_speed)
                    elif key == "out_time_us" and val.strip().isdigit() and duration > 0:
                        out_sec = int(val.strip()) / 1_000_000.0
                        pct = min(99, max(0, int((out_sec / duration) * 100)))
                        progress_cb(pct, cur_fps, cur_speed)

            returncode = proc.wait()
            err_thread.join(timeout=3)
            stderr_text = "".join(stderr_lines)
        else:
            res = subprocess.run(cmd, check=True, capture_output=True, text=True)
            stderr_text = res.stderr or ""
    except subprocess.CalledProcessError as err:
        returncode = err.returncode or 1
        stderr_text = err.stderr or ""
    finally:
        if temp_overlay_png and os.path.exists(temp_overlay_png):
            try:
                os.remove(temp_overlay_png)
            except Exception:
                pass

    if returncode != 0:
        if (
            "ended prematurely" in stderr_text
            or "Output file is empty" in stderr_text
            or "Invalid argument" in stderr_text
            or "nothing was encoded" in stderr_text
        ):
            if os.path.exists(out_clip_path):
                try:
                    os.remove(out_clip_path)
                except Exception:
                    pass
            return 200, {
                "success": False,
                "eof_reached": True,
                "error": f"Source video ended at clip {idx}."
            }
        return 500, {
            "error": f"FFmpeg processing failed on clip {idx}: {stderr_text[:300]}"
        }

    proc_time = round(time.time() - t0, 2)

    clip_meta = probe_video(out_clip_path, verify_tail=False)
    clip_file_size = os.path.getsize(out_clip_path) if os.path.exists(out_clip_path) else 0
    if not clip_meta or not clip_meta.get("has_video") or clip_file_size < 2048:
        if os.path.exists(out_clip_path):
            try:
                os.remove(out_clip_path)
            except Exception:
                pass
        return 200, {
            "success": False,
            "eof_reached": True,
            "error": f"Clip {idx} reached end of available media in source video."
        }

    clip_data = {
        "index": idx,
        "name": clip_name,
        "start": start,
        "duration": duration,
        "resolution": f"{clip_meta['width']}x{clip_meta['height']}",
        "aspect_ratio": clip_meta["aspect_ratio"],
        "size_mb": clip_meta["size_mb"],
        "has_video": clip_meta["has_video"],
        "has_audio": clip_meta["has_audio"],
        "video_codec": clip_meta["video_codec"],
        "overlay_text": resolved_overlay_text,
        "url": f"/api/video/{clip_name}",
        "download_url": f"/api/download/{clip_name}",
        "processing_time": f"{proc_time}s"
    }

    return 200, {
        "success": True,
        "clip": clip_data
    }


class ShortsTesterRequestHandler(http.server.SimpleHTTPRequestHandler):
    def __init__(self, *args, **kwargs):
        super().__init__(*args, directory=str(BASE_DIR), **kwargs)

    def _resolve_output_asset_by_url_suffix(self, raw_suffix: str):
        """Resolves URL-encoded clip path (supports subfolder paths & glob fallback safely)."""
        rel = urllib.parse.unquote(str(raw_suffix or "")).lstrip("/")
        if not rel or ".." in Path(rel).parts:
            return None
        base_resolved = OUTPUTS_DIR.resolve()
        direct = (OUTPUTS_DIR / rel).resolve()
        try:
            direct.relative_to(base_resolved)
            if direct.exists() and direct.is_file():
                return direct
        except ValueError:
            return None
        leaf = Path(rel).name
        if leaf:
            for cand in OUTPUTS_DIR.rglob("*"):
                if cand.is_file() and cand.name == leaf:
                    return cand
        return None

    def do_HEAD(self):
        url = urllib.parse.urlparse(self.path)
        path = url.path
        if path.startswith("/api/video/"):
            clip_path = self._resolve_output_asset_by_url_suffix(path[len("/api/video/"):])
            if clip_path and clip_path.exists():
                file_size = clip_path.stat().st_size
                self.send_response(200)
                self.send_header("Content-Type", "video/mp4")
                self.send_header("Content-Length", str(file_size))
                self.send_header("Accept-Ranges", "bytes")
                self.end_headers()
                return
        elif path == "/api/video_raw":
            query = urllib.parse.parse_qs(url.query)
            target = query.get("path", [None])[0]
            if target and os.path.exists(target):
                file_size = os.path.getsize(target)
                self.send_response(200)
                self.send_header("Content-Type", "video/mp4")
                self.send_header("Content-Length", str(file_size))
                self.send_header("Accept-Ranges", "bytes")
                self.end_headers()
                return
        super().do_HEAD()

    def do_GET(self):
        url = urllib.parse.urlparse(self.path)
        path = url.path

        if path == "/" or path == "/index.html":
            self.send_file(BASE_DIR / "index.html", "text/html")
            return

        if path == "/api/status":
            self.send_json({
                "status": "ok",
                "ffmpeg": FFMPEG,
                "ffprobe": FFPROBE,
                "python": sys.version.split()[0]
            })
            return

        if path == "/api/samples":
            samples = []
            seen = set()
            video_exts = (".mp4", ".mkv", ".mov", ".avi", ".webm")
            candidate_files = (
                list(PROJECT_DIR.glob("*.mp4"))
                + list(SAMPLES_DIR.glob("*"))
                + list(UPLOADS_DIR.glob("*"))
                + list(Path("/tmp/test_video").glob("*.mp4"))
            )
            for p in candidate_files:
                if not p.is_file() or p.name.startswith(".") or not p.name.lower().endswith(video_exts):
                    continue
                if str(p) in seen:
                    continue
                seen.add(str(p))
                meta = probe_video(p, verify_tail=False)
                if meta and meta.get("has_video"):
                    meta["sample_url"] = f"/api/video_raw?path={urllib.parse.quote(str(p))}"
                    samples.append(meta)
            self.send_json({"samples": samples})
            return

        if path == "/api/existing_clips":
            self.handle_existing_clips(url)
            return

        if path == "/api/outputs/folders":
            self.handle_list_output_folders()
            return

        if path == "/api/youtube/status":
            self.handle_youtube_status()
            return

        if path == "/api/youtube/oauth_callback":
            self.handle_youtube_oauth_callback(url)
            return

        if path == "/api/youtube/thumb":
            query = urllib.parse.parse_qs(url.query)
            fname = os.path.basename((query.get("name", [""])[0] or "").strip())
            if fname:
                tp = THUMBS_DIR / fname
                if tp.exists() and tp.is_file():
                    mime = "image/png" if tp.suffix.lower() == ".png" else "image/jpeg"
                    self.send_file(tp, mime)
                    return
            self.send_error(404, "Thumbnail not found")
            return

        if path.startswith("/api/job/"):
            job_id = path[len("/api/job/"):]
            self.handle_job_status(job_id)
            return

        if path.startswith("/api/video/"):
            clip_path = self._resolve_output_asset_by_url_suffix(path[len("/api/video/"):])
            if clip_path and clip_path.exists():
                self.stream_video(clip_path)
            else:
                self.send_error(404, "File not found")
            return

        if path == "/api/video_raw":
            query = urllib.parse.parse_qs(url.query)
            target = query.get("path", [None])[0]
            if target and os.path.exists(target):
                self.stream_video(Path(target))
            else:
                self.send_error(404, "File not found")
            return

        if path.startswith("/api/download/"):
            clip_path = self._resolve_output_asset_by_url_suffix(path[len("/api/download/"):])
            if clip_path and clip_path.exists():
                self.download_file(clip_path)
            else:
                self.send_error(404, "File not found")
            return

        super().do_GET()

    def do_POST(self):
        url = urllib.parse.urlparse(self.path)
        path = url.path

        if path == "/api/upload":
            self.handle_upload()
            return

        if path == "/api/probe":
            self.handle_probe()
            return

        if path == "/api/plan":
            self.handle_plan()
            return

        if path == "/api/process_single_start":
            self.handle_process_single_start()
            return

        if path == "/api/process_single":
            self.handle_process_single()
            return

        if path == "/api/process":
            self.handle_process()
            return

        if path == "/api/youtube/config":
            self.handle_youtube_config()
            return

        if path == "/api/youtube/auth_start":
            self.handle_youtube_auth_start()
            return

        if path == "/api/youtube/disconnect":
            self.handle_youtube_disconnect()
            return

        if path == "/api/ai/generate_metadata":
            self.handle_ai_generate_metadata()
            return

        if path == "/api/ai/test_connection":
            self.handle_ai_test_connection()
            return

        if path == "/api/ai/reset_keys":
            self.handle_ai_reset_keys()
            return

        if path == "/api/ai/seo_cache_save":
            self.handle_ai_seo_cache_save()
            return

        if path == "/api/ai/seo_cache_get":
            self.handle_ai_seo_cache_get()
            return

        if path == "/api/youtube/schedule_slots":
            self.handle_youtube_schedule_slots()
            return

        if path == "/api/youtube/create_playlist":
            self.handle_youtube_create_playlist()
            return

        if path == "/api/youtube/publish_single_start":
            self.handle_youtube_publish_single_start()
            return

        if path == "/api/youtube/pause":
            self.handle_youtube_pause()
            return

        if path == "/api/youtube/extract_thumbnail":
            self.handle_youtube_extract_thumbnail()
            return

        if path == "/api/youtube/upload_thumbnail":
            self.handle_youtube_upload_thumbnail()
            return

        self.send_error(404, "Endpoint not found")

    @staticmethod
    def _parse_content_disposition(header_val: str) -> tuple[str, str | None]:
        msg = Message()
        msg["content-disposition"] = header_val
        params = msg.get_params(header="content-disposition") or []
        param_map = {k.lower(): v for k, v in params[1:] if isinstance(k, str)}
        return param_map.get("name", ""), param_map.get("filename")

    def _parse_multipart_streaming(self, content_type: str, content_length: int, temp_dir: Path):
        msg = Message()
        msg["content-type"] = content_type
        boundary = msg.get_param("boundary")
        if not boundary:
            raise ValueError("Missing multipart boundary")
        boundary_bytes = boundary.encode("latin-1") if isinstance(boundary, str) else boundary
        marker = b"--" + boundary_bytes
        part_sep = b"\r\n" + marker

        fields = {}
        uploaded_files = []
        remaining = content_length
        buf = b""
        chunk_size = 256 * 1024

        def _read_more():
            nonlocal remaining, buf
            if remaining <= 0:
                return False
            to_read = min(chunk_size, remaining)
            data = self.rfile.read(to_read)
            if not data:
                remaining = 0
                return False
            remaining -= len(data)
            buf += data
            return True

        # Advance to initial boundary
        while marker not in buf:
            if not _read_more():
                return fields, uploaded_files
        start_pos = buf.index(marker) + len(marker)
        buf = buf[start_pos:]

        while True:
            while len(buf) < 4 and _read_more():
                pass
            if buf.startswith(b"--"):
                break
            if buf.startswith(b"\r\n"):
                buf = buf[2:]
            while b"\r\n\r\n" not in buf:
                if not _read_more():
                    return fields, uploaded_files
            hdr_end = buf.index(b"\r\n\r\n")
            hdr_raw = buf[:hdr_end].decode("utf-8", errors="replace")
            buf = buf[hdr_end + 4:]

            field_name = ""
            filename = None
            for line in hdr_raw.split("\r\n"):
                if line.lower().startswith("content-disposition:"):
                    field_name, filename = self._parse_content_disposition(line.split(":", 1)[1].strip())

            if filename is not None and field_name:
                fd, tmp_name = tempfile.mkstemp(prefix="up_", dir=str(temp_dir))
                os.close(fd)
                tmp_path = Path(tmp_name)
                with open(tmp_path, "wb") as out_f:
                    while True:
                        idx = buf.find(part_sep)
                        if idx >= 0:
                            out_f.write(buf[:idx])
                            buf = buf[idx + len(part_sep):]
                            break
                        safe_len = len(buf) - (len(part_sep) + 4)
                        if safe_len > 0:
                            out_f.write(buf[:safe_len])
                            buf = buf[safe_len:]
                        if not _read_more():
                            out_f.write(buf)
                            buf = b""
                            break
                uploaded_files.append((field_name, filename, tmp_path))
            else:
                val_bytes = bytearray()
                while True:
                    idx = buf.find(part_sep)
                    if idx >= 0:
                        val_bytes.extend(buf[:idx])
                        buf = buf[idx + len(part_sep):]
                        break
                    safe_len = len(buf) - (len(part_sep) + 4)
                    if safe_len > 0 and len(val_bytes) < 2 * 1024 * 1024:
                        val_bytes.extend(buf[:safe_len])
                        buf = buf[safe_len:]
                    if not _read_more():
                        val_bytes.extend(buf)
                        buf = b""
                        break
                if field_name:
                    fields[field_name] = bytes(val_bytes).decode("utf-8", errors="replace")

        return fields, uploaded_files

    def _read_multipart_upload(self, temp_dir: Path):
        content_type = self.headers.get("Content-Type", "")
        if not content_type.startswith("multipart/form-data"):
            self.send_json({"error": "Expected multipart/form-data"}, status=400)
            return None
        try:
            content_length = int(self.headers.get("Content-Length", "0") or "0")
        except ValueError:
            content_length = 0
        if content_length <= 0:
            self.send_json({"error": "Invalid Content-Length"}, status=400)
            return None
        try:
            fields, uploaded_files = self._parse_multipart_streaming(
                content_type, content_length, temp_dir
            )
        except Exception as exc:
            self.send_json({"error": f"Multipart parse error: {exc}"}, status=400)
            return None
        file_entry = next((e for e in uploaded_files if e[0] == "file"), None)
        if not file_entry or not file_entry[1]:
            self.send_json({"error": "No file field in form"}, status=400)
            return None
        return fields, file_entry[1], file_entry[2]

    def handle_upload(self):
        """Handles video file upload using streaming stdlib multipart/form-data."""
        with tempfile.TemporaryDirectory(dir=str(UPLOADS_DIR)) as tmp_dir:
            parsed = self._read_multipart_upload(Path(tmp_dir))
            if not parsed:
                return
            fields, raw_filename, tmp_path = parsed

            safe_name = os.path.basename(raw_filename)
            if not safe_name or safe_name.startswith("."):
                safe_name = re.sub(r'[^a-zA-Z0-9_.-]', '_', os.path.basename(raw_filename))
            else:
                safe_name = re.sub(r'[\\/:*?"<>|]', '_', safe_name).strip()
            dest_mode = (fields.get("dest") or "").strip().lower()
            folder_raw = (fields.get("folder_name") or "").strip()
            if dest_mode == "outputs":
                existing_dir = self._resolve_output_folder_dir(folder_raw, create_missing=True)
                safe_folder = existing_dir.name
                out_path = existing_dir / safe_name
            else:
                safe_folder = ""
                out_path = UPLOADS_DIR / re.sub(r'[^a-zA-Z0-9_.-]', '_', safe_name)

            shutil.move(str(tmp_path), str(out_path))

        meta = probe_video(out_path, verify_tail=(dest_mode != "outputs"))
        if not meta:
            self.send_json({"error": "Uploaded file is not a valid video"}, status=400)
            return

        meta["folder_name"] = safe_folder
        if dest_mode == "outputs":
            rel_url = out_path.relative_to(OUTPUTS_DIR).as_posix()
            meta["url"] = f"/api/video/{urllib.parse.quote(rel_url)}"
            meta["download_url"] = f"/api/download/{urllib.parse.quote(rel_url)}"
        else:
            meta["sample_url"] = f"/api/video_raw?path={urllib.parse.quote(str(out_path))}"
        self.send_json({"success": True, "metadata": meta})

    def handle_probe(self):
        """Probes a file path given in JSON body."""
        data = self.read_json_body()
        file_path = data.get("filepath")
        if not file_path or not os.path.exists(file_path):
            self.send_json({"error": "File does not exist"}, status=400)
            return

        meta = probe_video(file_path)
        if not meta:
            self.send_json({"error": "Failed to probe video file"}, status=400)
            return

        meta["sample_url"] = f"/api/video_raw?path={urllib.parse.quote(str(file_path))}"
        self.send_json({"success": True, "metadata": meta})

    def handle_plan(self):
        """Plans clip segments based on input video duration and split options."""
        data = self.read_json_body()
        file_path = data.get("filepath")
        if not file_path or not os.path.exists(file_path):
            self.send_json({"error": "File not found"}, status=400)
            return

        split_dur = float(data.get("split_duration", 0))
        trim_start = float(data.get("trim_start", 0.0))
        trim_end = data.get("trim_end")
        if trim_end is not None:
            trim_end = float(trim_end)
        merge_remainder = bool(data.get("merge_remainder", True))
        shorts_margin = float(data.get("shorts_margin", DEFAULT_SHORTS_MARGIN_SECONDS))
        custom_base = data.get("custom_base_name") or Path(file_path).stem
        custom_base = re.sub(r'[^a-zA-Z0-9_-]', '_', custom_base)

        source_meta = probe_video(file_path)
        if not source_meta:
            self.send_json({"error": "Could not read video metadata"}, status=400)
            return

        segments = plan_clips(
            source_duration=source_meta["duration"],
            split_duration=split_dur,
            trim_start=trim_start,
            trim_end=trim_end,
            merge_remainder=merge_remainder,
            base_name=custom_base,
            shorts_margin=shorts_margin,
        )
        self.send_json({
            "success": True,
            "total_clips": len(segments),
            "segments": segments,
            "source_meta": source_meta
        })

    def handle_process_single(self):
        """Processes a single clip segment synchronously and returns its metadata."""
        data = self.read_json_body()
        status_code, payload = execute_single_clip_job(data)
        self.send_json(payload, status=status_code)

    def handle_process_single_start(self):
        """Starts a single clip transcode asynchronously and returns job_id immediately."""
        data = self.read_json_body()
        file_path = data.get("filepath")
        if not file_path or not os.path.exists(file_path):
            self.send_json({"error": "Input file not found"}, status=400)
            return

        _cleanup_expired_jobs()
        job_id = uuid.uuid4().hex
        now = time.time()
        with JOBS_LOCK:
            JOBS[job_id] = {
                "job_id": job_id,
                "status": "running",
                "pause_requested": False,
                "progress": 0,
                "fps": None,
                "speed": None,
                "started_at": now,
                "updated_at": now,
                "result": None,
                "error": None,
                "status_code": 200,
            }

        def _is_pause_requested():
            with JOBS_LOCK:
                job = JOBS.get(job_id)
                return bool(job and job.get("pause_requested"))

        def _progress_cb(pct, fps_val, speed_val):
            with JOBS_LOCK:
                job = JOBS.get(job_id)
                if job is not None and job.get("status") == "running":
                    job["progress"] = pct
                    if fps_val:
                        job["fps"] = fps_val
                    if speed_val:
                        job["speed"] = speed_val
                    job["updated_at"] = time.time()

        def _worker():
            try:
                status_code, payload = execute_single_clip_job(data, progress_cb=_progress_cb)
                with JOBS_LOCK:
                    job = JOBS.get(job_id)
                    if job is not None:
                        job["status_code"] = status_code
                        job["updated_at"] = time.time()
                        if status_code >= 400 or ("error" in payload and not payload.get("eof_reached")):
                            job["status"] = "error"
                            job["error"] = payload.get("error", "Transcoding failed")
                            job["result"] = payload
                        else:
                            job["status"] = "done"
                            job["progress"] = 100
                            job["result"] = payload
            except Exception as exc:
                with JOBS_LOCK:
                    job = JOBS.get(job_id)
                    if job is not None:
                        job["status"] = "error"
                        job["status_code"] = 500
                        job["error"] = str(exc)
                        job["updated_at"] = time.time()

        threading.Thread(target=_worker, daemon=True).start()
        self.send_json({"success": True, "job_id": job_id}, status=202)

    def handle_job_status(self, job_id):
        """Returns live status & FFmpeg telemetry for an async clip export job."""
        with JOBS_LOCK:
            job = JOBS.get(job_id)
            snapshot = dict(job) if job is not None else None

        if snapshot is None:
            self.send_json({"error": "Job not found"}, status=404)
            return

        snapshot["elapsed_sec"] = round(time.time() - snapshot.get("started_at", time.time()), 1)
        self.send_json(snapshot)

    def _resolve_output_folder_dir(self, folder_raw: str, create_missing: bool = False):
        """Resolves a safe single-level folder inside OUTPUTS_DIR (exact name first, then sanitized)."""
        clean_raw = Path(str(folder_raw or "")).name.strip()
        if not clean_raw or clean_raw in (".", ".."):
            clean_raw = "Custom_Upload" if create_missing else ""
        if not clean_raw:
            return None
        base_resolved = OUTPUTS_DIR.resolve()
        cand_exact = (OUTPUTS_DIR / clean_raw).resolve()
        try:
            if cand_exact.parent == base_resolved:
                if cand_exact.exists() and cand_exact.is_dir():
                    return cand_exact
        except OSError:
            pass
        safe_folder = re.sub(r'[^a-zA-Z0-9_-]', '_', clean_raw)
        cand_safe = (OUTPUTS_DIR / safe_folder).resolve()
        try:
            if cand_safe.parent == base_resolved:
                if cand_safe.exists() and cand_safe.is_dir():
                    return cand_safe
                if create_missing:
                    # Prefer readable exact folder name with disallowed chars replaced minimally
                    clean_create = re.sub(r'[\\/:*?"<>|]+', '_', clean_raw).strip(" .") or safe_folder
                    cand_create = (OUTPUTS_DIR / clean_create).resolve()
                    if cand_create.parent == base_resolved:
                        cand_create.mkdir(parents=True, exist_ok=True)
                        return cand_create
        except OSError:
            pass
        return None

    def _collect_valid_videos_recursive(self, folder_dir: Path):
        """Recursively collects all non-hidden playable video files inside folder_dir."""
        video_exts = (".mp4", ".mkv", ".mov", ".webm", ".avi", ".m4v")
        found = []
        folder_resolved = folder_dir.resolve()
        for clip_path in folder_dir.rglob("*"):
            if not clip_path.is_file():
                continue
            try:
                rel_parts = clip_path.resolve().relative_to(folder_resolved).parts
            except (OSError, ValueError):
                continue
            if any(part.startswith(".") for part in rel_parts):
                continue
            if not clip_path.name.lower().endswith(video_exts):
                continue
            try:
                stat = clip_path.stat()
            except OSError:
                continue
            if stat.st_size < 512:
                continue
            found.append((clip_path, stat))
        return found

    def handle_list_output_folders(self):
        """Lists all exported / local upload subfolders in OUTPUTS_DIR recursively."""
        folders = []
        if OUTPUTS_DIR.exists():
            for entry in OUTPUTS_DIR.iterdir():
                if not entry.is_dir() or entry.name.startswith("."):
                    continue
                clips = self._collect_valid_videos_recursive(entry)
                if not clips:
                    continue
                latest_mtime = max(st.st_mtime for _, st in clips)
                folders.append({
                    "folder_name": entry.name,
                    "clip_count": len(clips),
                    "updated_at": int(latest_mtime),
                })
        folders.sort(key=lambda x: x["updated_at"], reverse=True)
        self.send_json({"success": True, "folders": folders})

    def handle_existing_clips(self, url):
        """Lists ALL valid video clips recursively inside OUTPUTS_DIR/<folder_name> without dropping distinct videos."""
        query = urllib.parse.parse_qs(url.query)
        folder_raw = (query.get("folder_name", [""])[0] or "").strip()
        if not folder_raw:
            self.send_json({"clips": []})
            return

        target_dir = self._resolve_output_folder_dir(folder_raw, create_missing=False)
        if not target_dir or not target_dir.exists() or not target_dir.is_dir():
            self.send_json({"clips": []})
            return

        part_re = re.compile(r"_part_(\d+)(?:_short)?(?:_\d+)?\.[a-z0-9]+$", re.IGNORECASE)
        deduped_parts = {}
        loose_videos = []
        for clip_path, stat in sorted(self._collect_valid_videos_recursive(target_dir), key=lambda pair: str(pair[0]).lower()):
            rel_parent = str(clip_path.parent.relative_to(target_dir))
            m = part_re.search(clip_path.name)
            if m:
                idx = int(m.group(1))
                # Deduplicate ONLY timestamped re-runs of the SAME base stem in the SAME subfolder
                stem_prefix = clip_path.name[:m.start()].lower()
                dedup_key = (rel_parent, stem_prefix, idx)
                prev = deduped_parts.get(dedup_key)
                if prev is None or stat.st_mtime > prev[0]:
                    deduped_parts[dedup_key] = (stat.st_mtime, idx, rel_parent, stem_prefix, clip_path)
            else:
                loose_videos.append(clip_path)

        ordered_parts = sorted(
            deduped_parts.values(),
            key=lambda item: (item[1], item[2], item[3], item[4].name.lower()),
        )
        ordered_entries = [(item[1], item[4]) for item in ordered_parts]
        # Avoid duplicate sequential numbering if two series both had _part_001
        has_part_collisions = len({item[1] for item in ordered_parts}) < len(ordered_parts)
        if has_part_collisions:
            ordered_entries = [(pos + 1, item[4]) for pos, item in enumerate(ordered_parts)]

        next_idx = (max(idx for idx, _ in ordered_entries) + 1) if ordered_entries else 1
        for vp in sorted(loose_videos, key=lambda p: str(p.relative_to(target_dir)).lower()):
            ordered_entries.append((next_idx, vp))
            next_idx += 1

        cached_map = YT_SEO_CACHE.get_folder_seo_map(
            target_dir.name,
            [cp.name for _, cp in ordered_entries],
        )
        clips = []
        for idx, clip_path in ordered_entries:
            clip_meta = probe_video(clip_path, verify_tail=False)
            if not clip_meta or not clip_meta.get("has_video"):
                continue
            rel_from_outputs = clip_path.relative_to(OUTPUTS_DIR).as_posix()
            quoted_rel = urllib.parse.quote(rel_from_outputs)
            cached = cached_map.get(clip_path.name)
            clips.append({
                "index": idx,
                "name": clip_path.name,
                "start": 0.0,
                "duration": clip_meta["duration"],
                "raw_duration": clip_meta.get("raw_duration", clip_meta["duration"]),
                "resolution": f"{clip_meta['width']}x{clip_meta['height']}",
                "aspect_ratio": clip_meta["aspect_ratio"],
                "size_mb": clip_meta["size_mb"],
                "has_video": True,
                "has_audio": clip_meta["has_audio"],
                "video_codec": clip_meta["video_codec"],
                "overlay_text": None,
                "cached_seo": cached,
                "url": f"/api/video/{quoted_rel}",
                "download_url": f"/api/download/{quoted_rel}",
                "processing_time": "saved",
                "from_disk": True,
            })

        self.send_json({"success": True, "folder": target_dir.name, "clips": clips})

    def handle_process(self):
        """Processes video splitting and 9:16 conversion."""
        data = self.read_json_body()
        file_path = data.get("filepath")
        if not file_path or not os.path.exists(file_path):
            self.send_json({"error": "Input file not found"}, status=400)
            return

        mode = data.get("mode", "blur_background")
        split_dur = float(data.get("split_duration", 0))
        merge_remainder = bool(data.get("merge_remainder", True))
        overlay_text = data.get("overlay_text")
        if overlay_text is not None and str(overlay_text).strip() == "":
            overlay_text = None
        per_part_messages = data.get("per_part_messages") or {}

        source_meta = probe_video(file_path)
        if not source_meta:
            self.send_json({"error": "Could not read video metadata"}, status=400)
            return

        shorts_margin = float(data.get("shorts_margin", DEFAULT_SHORTS_MARGIN_SECONDS))
        segments = plan_clips(
            source_meta["duration"],
            split_dur,
            merge_remainder=merge_remainder,
            shorts_margin=shorts_margin,
        )
        total_clips = len(segments)

        base_name = Path(file_path).stem
        base_name = re.sub(r'[^a-zA-Z0-9_-]', '_', base_name)
        timestamp = int(time.time())

        clips_result = []
        pad_width = max(3, len(str(total_clips)))

        start_time_all = time.time()
        audio_track_idx = data.get("audio_track_idx")
        if audio_track_idx is not None:
            audio_track_idx = int(audio_track_idx)
        else:
            audio_track_idx = source_meta.get("default_audio_idx", 0)

        folder_name = data.get("folder_name") or base_name
        target_dir = OUTPUTS_DIR / folder_name
        target_dir.mkdir(parents=True, exist_ok=True)

        for seg in segments:
            idx = seg["index"]
            clip_name = f"{base_name}_part_{idx:0{pad_width}d}_{timestamp}.mp4"
            out_clip_path = str(target_dir / clip_name)

            part_msg = per_part_messages.get(str(idx))
            effective_part_overlay = part_msg if (part_msg is not None and str(part_msg).strip() != "") else overlay_text
            temp_overlay_png = (
                str(OUTPUTS_DIR / f".tmp_overlay_{idx}_{int(time.time() * 1000)}.png")
                if effective_part_overlay
                else None
            )

            cmd = build_ffmpeg_command(
                input_path=file_path,
                output_path=out_clip_path,
                start=seg["start"],
                duration=seg["duration"],
                mode=mode,
                overlay_text=effective_part_overlay,
                clip_idx=idx,
                total_clips=total_clips,
                total_parts=total_clips,
                base_name=base_name,
                overlay_png_path=temp_overlay_png,
                audio_track_idx=audio_track_idx
            )

            print(f"Executing: {' '.join(cmd)}")
            t0 = time.time()
            try:
                subprocess.run(cmd, check=True, capture_output=True, text=True)
            except subprocess.CalledProcessError as err:
                print(f"FFmpeg error: {err.stderr}")
                self.send_json({
                    "error": f"FFmpeg processing failed on clip {idx}: {err.stderr[:300]}"
                }, status=500)
                return
            finally:
                if temp_overlay_png and os.path.exists(temp_overlay_png):
                    try:
                        os.remove(temp_overlay_png)
                    except Exception:
                        pass

            proc_time = round(time.time() - t0, 2)

            # Probe generated clip to ensure video is valid
            clip_meta = probe_video(out_clip_path)
            if not clip_meta or not clip_meta.get("has_video"):
                self.send_json({
                    "error": f"Clip {idx} was generated without a valid video stream (black screen defect prevented)."
                }, status=500)
                return

            clips_result.append({
                "index": idx,
                "name": clip_name,
                "start": seg["start"],
                "duration": seg["duration"],
                "resolution": f"{clip_meta['width']}x{clip_meta['height']}",
                "aspect_ratio": clip_meta["aspect_ratio"],
                "size_mb": clip_meta["size_mb"],
                "has_video": clip_meta["has_video"],
                "has_audio": clip_meta["has_audio"],
                "video_codec": clip_meta["video_codec"],
                "url": f"/api/video/{clip_name}",
                "download_url": f"/api/download/{clip_name}",
                "processing_time": f"{proc_time}s"
            })

        total_proc_time = round(time.time() - start_time_all, 2)

        self.send_json({
            "success": True,
            "total_clips": total_clips,
            "clips": clips_result,
            "mode": mode,
            "total_processing_time": f"{total_proc_time}s"
        })

    def stream_video(self, file_path):
        """Streams a video file supporting HTTP Range requests for instant HTML5 playback."""
        if not file_path.exists():
            self.send_error(404, "File not found")
            return

        file_size = file_path.stat().st_size
        range_header = self.headers.get("Range")

        if not range_header:
            try:
                self.send_response(200)
                self.send_header("Content-Type", "video/mp4")
                self.send_header("Content-Length", str(file_size))
                self.send_header("Accept-Ranges", "bytes")
                self.end_headers()
                with open(file_path, "rb") as f:
                    shutil.copyfileobj(f, self.wfile)
            except (BrokenPipeError, ConnectionResetError, OSError):
                pass
            return

        # Parse range header
        match = re.match(r"bytes=(\d+)-(\d*)", range_header)
        if not match:
            self.send_error(416, "Requested Range Not Satisfiable")
            return

        start = int(match.group(1))
        end = int(match.group(2)) if match.group(2) else file_size - 1

        if start >= file_size or end >= file_size or start > end:
            self.send_response(416)
            self.send_header("Content-Range", f"bytes */{file_size}")
            self.end_headers()
            return

        chunk_size = end - start + 1
        try:
            self.send_response(206)
            self.send_header("Content-Type", "video/mp4")
            self.send_header("Content-Range", f"bytes {start}-{end}/{file_size}")
            self.send_header("Content-Length", str(chunk_size))
            self.send_header("Accept-Ranges", "bytes")
            self.end_headers()

            with open(file_path, "rb") as f:
                f.seek(start)
                bytes_left = chunk_size
                while bytes_left > 0:
                    buf = f.read(min(bytes_left, 65536))
                    if not buf:
                        break
                    self.wfile.write(buf)
                    bytes_left -= len(buf)
        except (BrokenPipeError, ConnectionResetError, OSError):
            pass

    def download_file(self, file_path):
        file_size = file_path.stat().st_size
        try:
            self.send_response(200)
            self.send_header("Content-Type", "application/octet-stream")
            self.send_header("Content-Disposition", f'attachment; filename="{file_path.name}"')
            self.send_header("Content-Length", str(file_size))
            self.end_headers()
            with open(file_path, "rb") as f:
                shutil.copyfileobj(f, self.wfile)
        except (BrokenPipeError, ConnectionResetError):
            pass

    def send_file(self, path, mime_type):
        if not path.exists():
            self.send_error(404, "File not found")
            return
        content = path.read_bytes()
        try:
            self.send_response(200)
            self.send_header("Content-Type", mime_type)
            self.send_header("Content-Length", str(len(content)))
            self.end_headers()
            self.wfile.write(content)
        except (BrokenPipeError, ConnectionResetError):
            pass

    def send_json(self, data, status=200):
        body = json.dumps(data, indent=2).encode("utf-8")
        try:
            self.send_response(status)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.send_header("Access-Control-Allow-Origin", "*")
            self.end_headers()
            self.wfile.write(body)
        except (BrokenPipeError, ConnectionResetError):
            pass

    def read_json_body(self):
        length = int(self.headers.get("Content-Length", 0))
        if length <= 0:
            return {}
        raw = self.rfile.read(length)
        try:
            return json.loads(raw.decode("utf-8"))
        except Exception:
            return {}

    def _get_origin_base(self):
        host = self.headers.get("Host") or "localhost:8080"
        return f"http://{host}"

    def _resolve_output_clip_path(self, clip_name, folder_name=""):
        if not clip_name:
            return None
        safe_name = os.path.basename(str(clip_name))
        if folder_name:
            folder_dir = self._resolve_output_folder_dir(str(folder_name), create_missing=False)
            if folder_dir:
                cand = folder_dir / safe_name
                if cand.exists() and cand.is_file():
                    return cand
                for p in folder_dir.rglob("*"):
                    if p.is_file() and p.name == safe_name:
                        return p
        direct = OUTPUTS_DIR / safe_name
        if direct.exists() and direct.is_file():
            return direct
        for p in OUTPUTS_DIR.rglob("*"):
            if p.is_file() and p.name == safe_name:
                return p
        return None

    @staticmethod
    def _resolve_local_mock_base(raw_base):
        if not raw_base:
            return None
        s = str(raw_base).strip()
        if s.startswith("http://127.0.0.1:") or s.startswith("http://localhost:"):
            return s.rstrip("/")
        return None

    def handle_youtube_status(self):
        tok = YT_AI_STORE.get_tokens()
        sec = YT_AI_STORE.get_secrets()
        pool_summary = YT_AI_STORE.get_gemini_pool_summary()
        has_blocked = any(item.get("status") != "active" for item in pool_summary)
        self.send_json({
            "connected": bool(tok.get("access_token")),
            "channel_id": tok.get("channel_id", ""),
            "channel_title": tok.get("channel_title", ""),
            "has_gemini_key": bool(sec.get("gemini_api_key") or sec.get("gemini_api_keys")),
            "has_ai_key": bool(sec.get("ai_api_key") or sec.get("gemini_api_key") or sec.get("gemini_api_keys")),
            "gemini_keys_count": len(sec.get("gemini_api_keys") or []),
            "gemini_keys_summary": pool_summary,
            "has_blocked_gemini_keys": has_blocked,
            "ai_provider": sec.get("ai_provider", "gemini"),
            "ai_base_url": sec.get("ai_base_url", ""),
            "ai_model": sec.get("ai_model", ""),
            "ai_account_label": sec.get("ai_account_label", ""),
            "ai_presets": AI_PROVIDER_PRESETS,
            "has_client_id": bool(sec.get("client_id")),
            "has_client_secret": bool(sec.get("client_secret")),
            "redirect_uri": f"{self._get_origin_base()}/api/youtube/oauth_callback",
            "categories": CATEGORY_CHOICES,
            "languages": LANGUAGE_CHOICES,
        })

    def handle_youtube_config(self):
        data = self.read_json_body()
        YT_AI_STORE.save_secrets(
            gemini_api_key=data.get("gemini_api_key"),
            gemini_api_keys=data.get("gemini_api_keys"),
            add_gemini_keys=data.get("add_gemini_keys"),
            remove_gemini_fingerprint=data.get("remove_gemini_fingerprint"),
            reset_gemini_keys=bool(data.get("reset_gemini_keys")),
            client_id=data.get("client_id"),
            client_secret=data.get("client_secret"),
            ai_provider=data.get("ai_provider"),
            ai_api_key=data.get("ai_api_key"),
            ai_base_url=data.get("ai_base_url"),
            ai_model=data.get("ai_model"),
            ai_account_label=data.get("ai_account_label"),
        )
        self.handle_youtube_status()

    def handle_ai_reset_keys(self):
        YT_AI_STORE.reset_gemini_key_states()
        self.handle_youtube_status()

    def handle_youtube_auth_start(self):
        data = self.read_json_body()
        sec = YT_AI_STORE.get_secrets()
        client_id = (data.get("client_id") or sec.get("client_id") or "").strip()
        client_secret = (data.get("client_secret") or sec.get("client_secret") or "").strip()
        if not client_id:
            self.send_json({"error": "Google OAuth Client ID is required before connecting YouTube."}, status=400)
            return
        YT_AI_STORE.save_secrets(client_id=client_id, client_secret=client_secret)
        redirect_uri = f"{self._get_origin_base()}/api/youtube/oauth_callback"
        auth_url = YT_AI_STORE.build_auth_url(client_id, client_secret, redirect_uri)
        self.send_json({"success": True, "auth_url": auth_url, "redirect_uri": redirect_uri})

    def handle_youtube_oauth_callback(self, url):
        query = urllib.parse.parse_qs(url.query)
        err = (query.get("error", [""])[0] or "").strip()
        if err:
            html_err = (
                f"<html><body style='font-family:sans-serif;background:#12131c;color:#fff;padding:32px'>"
                f"<h2>YouTube Sign-In Cancelled / Failed</h2><p>{err}</p></body></html>"
            )
            self._send_html(html_err, status=400)
            return

        code = (query.get("code", [""])[0] or "").strip()
        state_tok = (query.get("state", [""])[0] or "").strip()
        if not code or not state_tok:
            self._send_html("<h2>Missing OAuth code or state.</h2>", status=400)
            return
        try:
            rec = YT_AI_STORE.exchange_oauth_code(code, state_tok)
            ch = rec.get("channel_title", "YouTube Channel")
            html_ok = (
                "<html><body style='font-family:sans-serif;background:#12131c;color:#4ADE80;padding:32px;text-align:center'>"
                f"<h2>Connected to {ch}!</h2>"
                "<p style='color:#cbd5e1'>You can close this window and return to ShortsSplitter.</p>"
                "<script>if(window.opener){window.opener.postMessage({type:'youtube_oauth_done',connected:true},'*');}"
                "setTimeout(()=>window.close(),1200);</script></body></html>"
            )
            self._send_html(html_ok, status=200)
        except Exception as exc:
            html_fail = (
                "<html><body style='font-family:sans-serif;background:#12131c;color:#FCA5A5;padding:32px'>"
                f"<h2>OAuth Connection Error</h2><pre>{exc}</pre></body></html>"
            )
            self._send_html(html_fail, status=500)

    def _send_html(self, html_str, status=200):
        body = html_str.encode("utf-8")
        try:
            self.send_response(status)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
        except (BrokenPipeError, ConnectionResetError):
            pass

    def handle_youtube_disconnect(self):
        YT_AI_STORE.clear_tokens()
        self.send_json({"success": True, "connected": False})

    def handle_ai_test_connection(self):
        data = self.read_json_body()
        sec = YT_AI_STORE.get_secrets()
        saved_prov = (sec.get("ai_provider") or "gemini").strip().lower()
        ai_provider = (data.get("ai_provider") or saved_prov).strip().lower()
        explicit_key = (data.get("ai_api_key") or data.get("gemini_api_key") or "").strip()
        gemini_keys = sec.get("gemini_api_keys") or []
        if data.get("gemini_api_keys"):
            gemini_keys = merge_gemini_keys(data.get("gemini_api_keys"), explicit_key)
        elif ai_provider == "gemini" and explicit_key:
            gemini_keys = merge_gemini_keys(gemini_keys, explicit_key)
            YT_AI_STORE.save_secrets(add_gemini_keys=explicit_key, ai_provider="gemini")

        if explicit_key:
            ai_key = explicit_key
        elif ai_provider == saved_prov:
            ai_key = (sec.get("ai_api_key") or (sec.get("gemini_api_key") if ai_provider == "gemini" else "") or "").strip()
        elif ai_provider == "gemini":
            ai_key = (sec.get("gemini_api_key") or "").strip()
        else:
            ai_key = ""
        ai_base = (data.get("ai_base_url") or (sec.get("ai_base_url") if ai_provider == saved_prov else "") or "").strip()
        ai_model = (data.get("ai_model") or (sec.get("ai_model") if ai_provider == saved_prov else "") or "").strip()
        res = test_ai_connection(
            ai_provider=ai_provider,
            api_key=ai_key,
            base_url=ai_base,
            model=ai_model,
            gemini_api_keys=gemini_keys if ai_provider == "gemini" else None,
            gemini_key_states=sec.get("gemini_key_states") or {},
        )
        if ai_provider == "gemini" and isinstance(res.get("key_states"), dict):
            YT_AI_STORE.save_gemini_key_states(res["key_states"])
            res["gemini_keys_summary"] = YT_AI_STORE.get_gemini_pool_summary()
        self.send_json(res, status=200 if res.get("success") else 400)

    def handle_ai_generate_metadata(self):
        data = self.read_json_body()
        sec = YT_AI_STORE.get_secrets()
        saved_prov = (sec.get("ai_provider") or "gemini").strip().lower()
        ai_provider = (data.get("ai_provider") or saved_prov).strip().lower()
        gemini_key = (data.get("gemini_api_key") or (sec.get("gemini_api_key") if ai_provider == "gemini" else "") or "").strip()
        explicit_key = (data.get("ai_api_key") or data.get("gemini_api_key") or "").strip()
        gemini_keys = list(sec.get("gemini_api_keys") or [])
        if data.get("gemini_api_keys"):
            gemini_keys = merge_gemini_keys(data.get("gemini_api_keys"), explicit_key)
        elif ai_provider == "gemini" and explicit_key:
            gemini_keys = merge_gemini_keys(gemini_keys, explicit_key)

        if explicit_key:
            ai_key = explicit_key
        elif ai_provider == saved_prov:
            ai_key = (sec.get("ai_api_key") or gemini_key or "").strip()
        elif ai_provider == "gemini":
            ai_key = gemini_key
        else:
            ai_key = ""
        ai_base = (data.get("ai_base_url") or (sec.get("ai_base_url") if ai_provider == saved_prov else "") or "").strip()
        ai_model = (data.get("ai_model") or (sec.get("ai_model") if ai_provider == saved_prov else "") or "").strip()

        if any(k in data for k in ("ai_provider", "ai_api_key", "ai_base_url", "ai_model", "gemini_api_key", "gemini_api_keys", "ai_account_label")):
            YT_AI_STORE.save_secrets(
                gemini_api_key=gemini_key or None,
                gemini_api_keys=gemini_keys if ai_provider == "gemini" and gemini_keys else None,
                ai_provider=ai_provider,
                ai_api_key=ai_key or None,
                ai_base_url=ai_base or None,
                ai_model=ai_model or None,
                ai_account_label=data.get("ai_account_label"),
            )

        clip_path = self._resolve_output_clip_path(
            data.get("clip_name", ""),
            data.get("folder_name", ""),
        )
        width = int(data.get("width") or 0)
        height = int(data.get("height") or 0)
        dur = float(data.get("duration") or 0.0)
        if clip_path and (width == 0 or dur == 0.0):
            meta = probe_video(clip_path, verify_tail=False)
            if meta:
                width = width or int(meta.get("width") or 0)
                height = height or int(meta.get("height") or 0)
                dur = dur or float(meta.get("duration") or 0.0)

        folder_raw = (data.get("folder_name") or "").strip()
        clip_raw = (data.get("clip_name") or "").strip()
        exclude_movie_names = bool(data.get("exclude_movie_names", True))
        use_cache = bool(data.get("use_cache", True))
        force_regenerate = bool(data.get("force_regenerate", False))
        source_names = [
            s for s in (
                folder_raw,
                data.get("source_name") or "",
                clip_raw,
            )
            if str(s).strip()
        ]
        blocked_terms = list(data.get("blocked_terms") or [])

        if use_cache and not force_regenerate and clip_raw:
            cached = YT_SEO_CACHE.get_clip_seo(folder_raw, clip_raw)
            if cached and cached.get("has_ai_seo") and str(cached.get("title") or "").strip():
                is_short = resolve_is_short(data.get("video_type") or "auto", dur, width, height)
                norm_cached = normalize_youtube_metadata(
                    cached,
                    series_title=data.get("series_title") or "",
                    part_index=int(data.get("part_index", 1)),
                    total_parts=int(data.get("total_parts", 1)),
                    playlist_url=data.get("playlist_url") or "",
                    is_short=is_short,
                    exclude_movie_names=exclude_movie_names,
                    source_names=source_names,
                    blocked_terms=blocked_terms + list(cached.get("detectedMediaNames") or []),
                    niche=data.get("niche") or "Entertainment",
                )
                norm_cached["source"] = cached.get("source") or "cached"
                norm_cached["cached"] = True
                norm_cached["note"] = "Loaded saved SEO from database cache (skipped duplicate AI call)."
                norm_cached["gemini_keys_summary"] = YT_AI_STORE.get_gemini_pool_summary()
                self.send_json({"success": True, **norm_cached})
                return

        mock_gemini = self._resolve_local_mock_base(data.get("_test_mock_gemini_base"))
        result = generate_ai_metadata_for_clip(
            gemini_api_key=gemini_key,
            gemini_api_keys=gemini_keys if ai_provider == "gemini" else None,
            gemini_key_states=YT_AI_STORE.get_secrets().get("gemini_key_states") or {},
            on_key_states_updated=YT_AI_STORE.save_gemini_key_states,
            ai_provider=ai_provider,
            ai_api_key=ai_key,
            ai_base_url=mock_gemini or ai_base,
            ai_model=ai_model,
            series_title="" if exclude_movie_names and not str(data.get("series_title") or "").strip() else (data.get("series_title") or data.get("folder_name") or "ShortsSeries"),
            part_index=int(data.get("part_index", 1)),
            total_parts=int(data.get("total_parts", 1)),
            niche=data.get("niche") or "Entertainment",
            language=data.get("language") or "English",
            clip_path=str(clip_path) if clip_path else "",
            clip_duration=dur,
            width=width,
            height=height,
            video_type=data.get("video_type") or "auto",
            overlay_text=data.get("overlay_text") or "",
            playlist_url=data.get("playlist_url") or "",
            previous_title=data.get("previous_title") or "",
            ffmpeg_bin=FFMPEG,
            gemini_base_url=mock_gemini or "https://generativelanguage.googleapis.com/v1beta",
            exclude_movie_names=exclude_movie_names,
            source_names=source_names,
            blocked_terms=blocked_terms,
        )
        if clip_raw and not data.get("_test_skip_cache"):
            has_ai = result.get("source") not in ("offline_fallback", "template", "")
            YT_SEO_CACHE.upsert_clip_seo(folder_raw, clip_raw, result, has_ai_seo=has_ai)
        result["gemini_keys_summary"] = YT_AI_STORE.get_gemini_pool_summary()
        self.send_json({"success": True, **result})

    def handle_ai_seo_cache_save(self):
        data = self.read_json_body()
        folder_name = (data.get("folder_name") or "").strip()
        items = data.get("items")
        if isinstance(items, list):
            saved_count = 0
            for it in items:
                if not isinstance(it, dict):
                    continue
                cname = (it.get("clip_name") or it.get("clipName") or "").strip()
                if cname:
                    src = str(it.get("aiSource") or it.get("source") or "manual")
                    has_ai = bool(it.get("has_ai_seo")) or it.get("status") in ("ai_ready", "published") or src not in ("template", "offline_fallback", "")
                    YT_SEO_CACHE.upsert_clip_seo(folder_name, cname, it, has_ai_seo=has_ai)
                    saved_count += 1
            self.send_json({"success": True, "saved": saved_count})
            return
        clip_name = (data.get("clip_name") or data.get("clipName") or "").strip()
        if not clip_name:
            self.send_json({"error": "clip_name or items required"}, status=400)
            return
        YT_SEO_CACHE.upsert_clip_seo(folder_name, clip_name, data, has_ai_seo=True)
        self.send_json({"success": True, "saved": 1})

    def handle_ai_seo_cache_get(self):
        data = self.read_json_body()
        folder_name = (data.get("folder_name") or "").strip()
        clip_names = data.get("clip_names") or []
        seo_map = YT_SEO_CACHE.get_folder_seo_map(folder_name, clip_names)
        self.send_json({"success": True, "seo_map": seo_map})

    def handle_youtube_extract_thumbnail(self):
        data = self.read_json_body()
        clip_path = self._resolve_output_clip_path(
            data.get("clip_name", ""),
            data.get("folder_name", ""),
        )
        if not clip_path or not clip_path.exists():
            self.send_json({"error": "Clip not found for thumbnail extraction."}, status=404)
            return
        meta = probe_video(clip_path, verify_tail=False) or {}
        dur = float(data.get("duration") or meta.get("duration") or 4.0)
        thumb_name = f"thumb_{clip_path.stem}_{int(time.time())}.jpg"
        out_path = THUMBS_DIR / thumb_name
        try:
            extract_auto_thumbnail(clip_path, FFMPEG, out_path, duration=dur)
            self.send_json({
                "success": True,
                "thumbnail_name": thumb_name,
                "thumbnail_url": f"/api/youtube/thumb?name={urllib.parse.quote(thumb_name)}",
            })
        except Exception as exc:
            self.send_json({"error": f"Thumbnail extraction failed: {exc}"}, status=500)

    def handle_youtube_upload_thumbnail(self):
        with tempfile.TemporaryDirectory(dir=str(THUMBS_DIR)) as tmp_dir:
            parsed = self._read_multipart_upload(Path(tmp_dir))
            if not parsed:
                return
            _, raw_filename, tmp_path = parsed
            ext = os.path.splitext(raw_filename)[1].lower()
            if ext not in (".jpg", ".jpeg", ".png"):
                ext = ".jpg"
            thumb_name = f"custom_thumb_{uuid.uuid4().hex[:10]}{ext}"
            out_path = THUMBS_DIR / thumb_name
            shutil.move(str(tmp_path), str(out_path))
        self.send_json({
            "success": True,
            "thumbnail_name": thumb_name,
            "thumbnail_url": f"/api/youtube/thumb?name={urllib.parse.quote(thumb_name)}",
        })

    def handle_youtube_pause(self):
        data = self.read_json_body()
        job_id = (data.get("job_id") or "").strip()
        if not job_id:
            self.send_json({"success": True, "paused": False})
            return
        with JOBS_LOCK:
            job = JOBS.get(job_id)
            if job is not None:
                job["pause_requested"] = True
                job["updated_at"] = time.time()
                self.send_json({"success": True, "paused": True})
                return
        self.send_json({"success": True, "paused": False})

    def handle_youtube_schedule_slots(self):
        data = self.read_json_body()
        try:
            count = int(data.get("count", 0))
            slots = compute_schedule_timestamps(
                count,
                mode=data.get("mode", "daily_slots"),
                start_iso=data.get("start_iso", ""),
                interval_hours=float(data.get("interval_hours", 4.0)),
                daily_slots=data.get("daily_slots"),
                tz_offset_minutes=int(data.get("tz_offset_minutes", 0)),
                max_per_day=int(data.get("max_per_day", 0)),
                skip_weekdays=data.get("skip_weekdays"),
                skip_dates=data.get("skip_dates"),
            )
            self.send_json({"success": True, "timestamps": slots})
        except ValueError as exc:
            self.send_json({"error": str(exc)}, status=400)

    def handle_youtube_create_playlist(self):
        data = self.read_json_body()
        exclude_movie_names = bool(data.get("exclude_movie_names", True))
        raw_title = (data.get("title") or "").strip()
        source_names = [
            s for s in (
                data.get("folder_name") or "",
                data.get("source_name") or "",
            )
            if str(s).strip()
        ]
        if exclude_movie_names:
            title = derive_safe_playlist_title(
                series_title=data.get("series_title") or "",
                niche=data.get("niche") or "Entertainment",
                exclude_movie_names=True,
                source_names=source_names,
                blocked_terms=data.get("blocked_terms") or [],
            )
            desc = "Watch all parts in sequence! Subscribe for more uploads."
        else:
            title = raw_title
            desc = data.get("description", "")
        if not title:
            self.send_json({"error": "Playlist title is required."}, status=400)
            return
        mock_api = self._resolve_local_mock_base(data.get("_test_mock_api_base"))
        try:
            access_token = (
                "mock_access_token"
                if mock_api
                else YT_AI_STORE.ensure_valid_access_token()
            )
            pl = create_youtube_playlist(
                access_token=access_token,
                title=title,
                description=desc,
                privacy_status=data.get("privacy_status", "public"),
                api_base=mock_api or YOUTUBE_API_BASE,
            )
            self.send_json({"success": True, **pl})
        except Exception as exc:
            self.send_json({"error": f"Failed to create playlist: {exc}"}, status=500)

    def handle_youtube_publish_single_start(self):
        data = self.read_json_body()
        clip_name = data.get("clip_name", "")
        folder_name = data.get("folder_name", "")
        clip_path = self._resolve_output_clip_path(clip_name, folder_name)
        if not clip_path or not clip_path.exists():
            self.send_json({"error": f"Clip file not found on disk: {clip_name}"}, status=400)
            return

        clip_key = str(clip_path.resolve())
        if not data.get("force_reupload") and not data.get("_test_skip_cache"):
            cached = YT_SEO_CACHE.get_clip_seo(folder_name, clip_name)
            existing_vid = str((cached or {}).get("videoId") or "").strip()
            if cached and cached.get("status") == "published" and existing_vid:
                _cleanup_expired_jobs()
                dup_job_id = uuid.uuid4().hex
                now = time.time()
                with JOBS_LOCK:
                    JOBS[dup_job_id] = {
                        "job_id": dup_job_id,
                        "clip_key": clip_key,
                        "status": "done",
                        "pause_requested": False,
                        "progress": 100,
                        "fps": None,
                        "speed": None,
                        "started_at": now,
                        "updated_at": now,
                        "result": {
                            "video_id": existing_vid,
                            "studio_url": cached.get("studioUrl") or f"https://studio.youtube.com/video/{existing_vid}/edit",
                            "publish_at": cached.get("publishAt") or "",
                            "already_published": True,
                        },
                        "error": None,
                        "status_code": 200,
                    }
                self.send_json({
                    "success": True,
                    "job_id": dup_job_id,
                    "already_published": True,
                })
                return

        mock_api = self._resolve_local_mock_base(data.get("_test_mock_api_base"))
        mock_upload = self._resolve_local_mock_base(data.get("_test_mock_upload_base"))
        try:
            access_token = (
                "mock_access_token"
                if (mock_api or mock_upload)
                else YT_AI_STORE.ensure_valid_access_token()
            )
        except Exception as exc:
            self.send_json({"error": str(exc)}, status=401)
            return

        _cleanup_expired_jobs()
        job_id = uuid.uuid4().hex
        now = time.time()
        with JOBS_LOCK:
            for existing_id, existing_job in JOBS.items():
                if (
                    existing_job.get("clip_key") == clip_key
                    and existing_job.get("status") == "running"
                ):
                    self.send_json({
                        "success": True,
                        "job_id": existing_id,
                        "deduped": True,
                    })
                    return
            JOBS[job_id] = {
                "job_id": job_id,
                "clip_key": clip_key,
                "status": "running",
                "pause_requested": False,
                "progress": 0,
                "fps": None,
                "speed": None,
                "started_at": now,
                "updated_at": now,
                "result": None,
                "error": None,
                "status_code": 200,
            }

        def _is_pause_requested():
            with JOBS_LOCK:
                job = JOBS.get(job_id)
                return bool(job and job.get("pause_requested"))

        def _progress_cb(pct):
            with JOBS_LOCK:
                job = JOBS.get(job_id)
                if job is not None and job.get("status") == "running":
                    job["progress"] = pct
                    job["updated_at"] = time.time()

        def _worker():
            try:
                clip_meta = probe_video(clip_path, verify_tail=False) or {}
                is_short = resolve_is_short(
                    data.get("video_type") or "auto",
                    float(data.get("duration") or clip_meta.get("duration") or 0.0),
                    int(clip_meta.get("width") or 0),
                    int(clip_meta.get("height") or 0),
                )
                exclude_movie_names = bool(data.get("exclude_movie_names", True))
                source_names = [
                    s for s in (
                        folder_name,
                        data.get("source_name") or "",
                        clip_name,
                    )
                    if str(s).strip()
                ]
                norm = normalize_youtube_metadata(
                    data,
                    series_title=data.get("series_title") or folder_name or "Shorts",
                    part_index=int(data.get("part_index", 1)),
                    total_parts=int(data.get("total_parts", 1)),
                    playlist_url=data.get("playlist_url", ""),
                    is_short=is_short,
                    exclude_movie_names=exclude_movie_names,
                    source_names=source_names,
                    blocked_terms=data.get("blocked_terms") or [],
                    niche=data.get("niche") or "Entertainment",
                )
                snippet = {
                    "title": norm["title"],
                    "description": norm["description"],
                    "tags": norm["tags"],
                    "categoryId": norm["categoryId"],
                }
                def_lang = (data.get("default_language") or norm.get("defaultLanguage") or "").strip()
                aud_lang = (data.get("default_audio_language") or norm.get("defaultAudioLanguage") or def_lang).strip()
                if def_lang:
                    snippet["defaultLanguage"] = def_lang
                if aud_lang:
                    snippet["defaultAudioLanguage"] = aud_lang

                upload_clip_path = clip_path
                cleanup_temp_clip = False
                if is_short:
                    upload_clip_path, cleanup_temp_clip = prepare_shorts_safe_upload_clip(
                        clip_path,
                        nominal_duration=float(
                            data.get("duration") or clip_meta.get("duration") or 0.0
                        ),
                    )
                try:
                    up_res = upload_video_resumable(
                        access_token=access_token,
                        file_path=upload_clip_path,
                        snippet=snippet,
                        publish_mode=data.get("publish_mode", "scheduled"),
                        publish_at_iso=data.get("publish_at", ""),
                        made_for_kids=bool(data.get("made_for_kids", False)),
                        contains_synthetic_media=bool(data.get("contains_synthetic_media", False)),
                        license_type=data.get("license", "youtube"),
                        embeddable=bool(data.get("embeddable", True)),
                        public_stats_viewable=bool(data.get("public_stats_viewable", True)),
                        notify_subscribers=bool(data.get("notify_subscribers", True)),
                        has_paid_promotion=bool(data.get("has_paid_promotion", False)),
                        recording_date=data.get("recording_date", ""),
                        is_short=is_short,
                        progress_cb=_progress_cb,
                        cancel_check=_is_pause_requested,
                        upload_url_base=(
                            f"{mock_upload}/upload/youtube/v3/videos"
                            if mock_upload
                            else YOUTUBE_UPLOAD_URL
                        ),
                    )
                finally:
                    if cleanup_temp_clip and upload_clip_path != clip_path:
                        try:
                            if upload_clip_path.exists():
                                upload_clip_path.unlink()
                        except OSError:
                            pass
                # Persist uploaded video_id immediately so post-upload thumb/playlist
                # steps can never trigger duplicate video re-uploads if they warn.
                if not data.get("_test_skip_cache") and up_res.get("video_id"):
                    YT_SEO_CACHE.upsert_clip_seo(
                        folder_name,
                        clip_name,
                        {
                            **norm,
                            "status": "published",
                            "aiSource": data.get("ai_source") or "ai_ready",
                            "videoId": up_res.get("video_id", ""),
                            "studioUrl": up_res.get("studio_url", ""),
                            "publishAt": up_res.get("publish_at", ""),
                        },
                        has_ai_seo=True,
                    )

                thumb_name = os.path.basename((data.get("thumbnail_name") or "").strip())
                if thumb_name:
                    tp = THUMBS_DIR / thumb_name
                    if tp.exists():
                        thumb_base = (
                            f"{mock_upload}/upload/youtube/v3/thumbnails/set"
                            if mock_upload
                            else YOUTUBE_THUMBNAIL_URL
                        )
                        try:
                            up_res["thumbnail_uploaded"] = upload_custom_thumbnail(
                                access_token=access_token,
                                video_id=up_res["video_id"],
                                thumb_path=tp,
                                thumb_url_base=thumb_base,
                            )
                        except Exception as thumb_exc:
                            up_res["thumbnail_warning"] = str(thumb_exc)

                playlist_id = (data.get("playlist_id") or "").strip()
                if playlist_id:
                    try:
                        add_video_to_playlist(
                            access_token=access_token,
                            playlist_id=playlist_id,
                            video_id=up_res["video_id"],
                            api_base=mock_api or YOUTUBE_API_BASE,
                        )
                        up_res["playlist_id"] = playlist_id
                    except Exception as pl_exc:
                        up_res["playlist_warning"] = str(pl_exc)

                with JOBS_LOCK:
                    job = JOBS.get(job_id)
                    if job is not None:
                        job["status"] = "done"
                        job["progress"] = 100
                        job["updated_at"] = time.time()
                        job["result"] = {"success": True, **up_res, "snippet": snippet}
            except UploadPausedError:
                with JOBS_LOCK:
                    job = JOBS.get(job_id)
                    if job is not None:
                        job["status"] = "paused"
                        job["error"] = None
                        job["updated_at"] = time.time()
            except Exception as exc:
                with JOBS_LOCK:
                    job = JOBS.get(job_id)
                    if job is not None:
                        job["status"] = "error"
                        job["status_code"] = 500
                        job["error"] = str(exc)
                        job["updated_at"] = time.time()

        threading.Thread(target=_worker, daemon=True).start()
        self.send_json({"success": True, "job_id": job_id}, status=202)


def run_server(port=8080):
    server_address = ("", port)
    try:
        httpd = http.server.ThreadingHTTPServer(server_address, ShortsTesterRequestHandler)
    except OSError:
        port = 8081
        server_address = ("", port)
        httpd = http.server.ThreadingHTTPServer(server_address, ShortsTesterRequestHandler)

    print("=" * 65)
    print(" 🚀 ShortsSplitter Local Web Tester & Laboratory")
    print(f" 🌐 Open in browser: http://localhost:{port}")
    print(f" 🎬 FFmpeg Engine:   {FFMPEG}")
    print(f" 📂 Working Dir:     {BASE_DIR}")
    print("=" * 65)
    try:
        httpd.serve_forever()
    except KeyboardInterrupt:
        print("\nStopping server...")
        httpd.server_close()


if __name__ == "__main__":
    port_arg = int(sys.argv[1]) if len(sys.argv) > 1 else 8080
    run_server(port_arg)
