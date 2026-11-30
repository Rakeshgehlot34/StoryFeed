#!/usr/bin/env python3
"""
Gemini AI Video/Shorts Metadata Generator + Complete YouTube Data API v3 Publisher
----------------------------------------------------------------------------------
Standard-library service powering YouTube Studio metadata generation (Shorts &
standard videos), full API option mapping, thumbnails, playlists, and scheduled uploads.
"""

import base64
import hashlib
import http.client
import json
import os
import re
import secrets
import shutil
import subprocess
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request
from datetime import datetime, timedelta, timezone
from pathlib import Path

YOUTUBE_UPLOAD_SCOPE = "https://www.googleapis.com/auth/youtube.upload"
YOUTUBE_MANAGE_SCOPE = "https://www.googleapis.com/auth/youtube"
GOOGLE_AUTH_URL = "https://accounts.google.com/o/oauth2/v2/auth"
GOOGLE_TOKEN_URL = "https://oauth2.googleapis.com/token"
YOUTUBE_API_BASE = "https://www.googleapis.com/youtube/v3"
YOUTUBE_UPLOAD_URL = "https://www.googleapis.com/upload/youtube/v3/videos"
YOUTUBE_THUMBNAIL_URL = "https://www.googleapis.com/upload/youtube/v3/thumbnails/set"
GEMINI_API_BASE = "https://generativelanguage.googleapis.com/v1beta"

MAX_TITLE_CHARS = 100
MAX_DESCRIPTION_CHARS = 5000
MAX_TAGS_TOTAL_CHARS = 500

CATEGORY_CHOICES = {
    "24": "Entertainment",
    "1": "Film & Animation",
    "22": "People & Blogs",
    "27": "Education",
    "20": "Gaming",
    "28": "Science & Technology",
    "23": "Comedy",
    "10": "Music",
    "17": "Sports",
    "26": "Howto & Style",
    "25": "News & Politics",
    "2": "Autos & Vehicles",
    "15": "Pets & Animals",
    "19": "Travel & Events",
}

LANGUAGE_CHOICES = {
    "": "Auto / Channel Default",
    "en": "English (en)",
    "hi": "Hindi (hi)",
    "ta": "Tamil (ta)",
    "te": "Telugu (te)",
    "ml": "Malayalam (ml)",
    "kn": "Kannada (kn)",
    "es": "Spanish (es)",
    "pt": "Portuguese (pt)",
    "fr": "French (fr)",
    "de": "German (de)",
    "ar": "Arabic (ar)",
    "ja": "Japanese (ja)",
}


class YouTubeAiConfigStore:
    """Thread-safe local JSON persistence for OAuth tokens and user-provided keys."""

    def __init__(self, base_dir: Path):
        self.tokens_path = base_dir / ".youtube_tokens.json"
        self.secrets_path = base_dir / ".web_secrets.json"
        self._pending_oauth = {}

    def _read_json(self, path: Path) -> dict:
        if not path.exists():
            return {}
        try:
            return json.loads(path.read_text(encoding="utf-8"))
        except Exception:
            return {}

    def _write_json_secure(self, path: Path, payload: dict):
        path.write_text(json.dumps(payload, indent=2), encoding="utf-8")
        try:
            os.chmod(path, 0o600)
        except OSError:
            pass

    def get_secrets(self) -> dict:
        saved = self._read_json(self.secrets_path)
        return {
            "gemini_api_key": saved.get("gemini_api_key")
            or os.environ.get("GEMINI_API_KEY", ""),
            "client_id": saved.get("client_id")
            or os.environ.get("YOUTUBE_CLIENT_ID", ""),
            "client_secret": saved.get("client_secret")
            or os.environ.get("YOUTUBE_CLIENT_SECRET", ""),
        }

    def save_secrets(self, gemini_api_key=None, client_id=None, client_secret=None):
        cur = self._read_json(self.secrets_path)
        if gemini_api_key is not None:
            cur["gemini_api_key"] = str(gemini_api_key).strip()
        if client_id is not None:
            cur["client_id"] = str(client_id).strip()
        if client_secret is not None:
            cur["client_secret"] = str(client_secret).strip()
        self._write_json_secure(self.secrets_path, cur)

    def get_tokens(self) -> dict:
        return self._read_json(self.tokens_path)

    def save_tokens(self, tokens: dict):
        self._write_json_secure(self.tokens_path, tokens)

    def clear_tokens(self):
        if self.tokens_path.exists():
            self.tokens_path.unlink()

    def build_auth_url(self, client_id: str, client_secret: str, redirect_uri: str) -> str:
        verifier = secrets.token_urlsafe(48)
        challenge_bytes = hashlib.sha256(verifier.encode("ascii")).digest()
        code_challenge = base64.urlsafe_b64encode(challenge_bytes).decode("ascii").rstrip("=")
        state_token = secrets.token_urlsafe(24)

        self._pending_oauth[state_token] = {
            "verifier": verifier,
            "client_id": client_id,
            "client_secret": client_secret,
            "redirect_uri": redirect_uri,
            "created_at": time.time(),
        }
        cutoff = time.time() - 900
        for k in list(self._pending_oauth.keys()):
            if self._pending_oauth[k]["created_at"] < cutoff:
                del self._pending_oauth[k]

        params = {
            "client_id": client_id,
            "redirect_uri": redirect_uri,
            "response_type": "code",
            "scope": f"{YOUTUBE_UPLOAD_SCOPE} {YOUTUBE_MANAGE_SCOPE}",
            "access_type": "offline",
            "prompt": "consent",
            "include_granted_scopes": "true",
            "state": state_token,
            "code_challenge": code_challenge,
            "code_challenge_method": "S256",
        }
        return f"{GOOGLE_AUTH_URL}?{urllib.parse.urlencode(params)}"

    def exchange_oauth_code(self, code: str, state_token: str, token_url: str = GOOGLE_TOKEN_URL, api_base: str = YOUTUBE_API_BASE) -> dict:
        pending = self._pending_oauth.pop(state_token, None)
        if not pending:
            raise ValueError("Invalid or expired OAuth state parameter. Please click Connect YouTube again.")

        form = urllib.parse.urlencode({
            "code": code,
            "client_id": pending["client_id"],
            "client_secret": pending["client_secret"],
            "redirect_uri": pending["redirect_uri"],
            "grant_type": "authorization_code",
            "code_verifier": pending["verifier"],
        }).encode("utf-8")

        req = urllib.request.Request(
            token_url,
            data=form,
            headers={"Content-Type": "application/x-www-form-urlencoded"},
            method="POST",
        )
        with urllib.request.urlopen(req, timeout=20) as resp:
            tok = json.loads(resp.read().decode("utf-8"))

        access_token = tok.get("access_token")
        if not access_token:
            raise ValueError(f"OAuth token exchange returned no access_token: {tok}")

        expires_in = int(tok.get("expires_in", 3600))
        channel_info = fetch_my_channel(access_token, api_base=api_base)

        record = {
            "client_id": pending["client_id"],
            "client_secret": pending["client_secret"],
            "access_token": access_token,
            "refresh_token": tok.get("refresh_token", ""),
            "expires_at": int(time.time()) + expires_in - 60,
            "channel_id": channel_info.get("channel_id", ""),
            "channel_title": channel_info.get("channel_title", "Connected YouTube Channel"),
            "connected_at": datetime.now(timezone.utc).isoformat(),
        }
        self.save_tokens(record)
        return record

    def ensure_valid_access_token(self, token_url: str = GOOGLE_TOKEN_URL) -> str:
        tok = self.get_tokens()
        access_token = tok.get("access_token", "")
        if not access_token:
            raise RuntimeError("YouTube channel is not connected. Connect via OAuth first.")

        if int(tok.get("expires_at", 0)) > int(time.time()):
            return access_token

        refresh_token = tok.get("refresh_token", "")
        secrets_cfg = self.get_secrets()
        client_id = tok.get("client_id") or secrets_cfg.get("client_id", "")
        client_secret = tok.get("client_secret") or secrets_cfg.get("client_secret", "")
        if not refresh_token or not client_id:
            raise RuntimeError("OAuth access token expired and no refresh token is available. Reconnect YouTube.")

        form = urllib.parse.urlencode({
            "client_id": client_id,
            "client_secret": client_secret,
            "refresh_token": refresh_token,
            "grant_type": "refresh_token",
        }).encode("utf-8")
        req = urllib.request.Request(
            token_url,
            data=form,
            headers={"Content-Type": "application/x-www-form-urlencoded"},
            method="POST",
        )
        with urllib.request.urlopen(req, timeout=20) as resp:
            refreshed = json.loads(resp.read().decode("utf-8"))

        new_access = refreshed.get("access_token")
        if not new_access:
            raise RuntimeError("Failed to refresh YouTube OAuth access token.")
        tok["access_token"] = new_access
        tok["expires_at"] = int(time.time()) + int(refreshed.get("expires_in", 3600)) - 60
        self.save_tokens(tok)
        return new_access


def fetch_my_channel(access_token: str, api_base: str = YOUTUBE_API_BASE) -> dict:
    url = f"{api_base}/channels?part=snippet&mine=true"
    req = urllib.request.Request(
        url,
        headers={"Authorization": f"Bearer {access_token}"},
        method="GET",
    )
    try:
        with urllib.request.urlopen(req, timeout=15) as resp:
            data = json.loads(resp.read().decode("utf-8"))
        items = data.get("items") or []
        if items:
            first = items[0]
            return {
                "channel_id": first.get("id", ""),
                "channel_title": (first.get("snippet") or {}).get("title", "YouTube Channel"),
            }
    except Exception:
        pass
    return {"channel_id": "", "channel_title": "Connected YouTube Channel"}


def resolve_is_short(video_type: str = "auto", duration: float = 0.0, width: int = 0, height: int = 0) -> bool:
    vt = (video_type or "auto").strip().lower()
    if vt == "shorts":
        return True
    if vt in ("video", "standard", "standard_video"):
        return False
    if duration and float(duration) > 180.0:
        return False
    if width > 0 and height > 0 and width > height:
        return False
    return True


def normalize_youtube_metadata(
    raw: dict,
    series_title: str,
    part_index: int,
    total_parts: int,
    playlist_url: str = "",
    is_short: bool = True,
) -> dict:
    """Clamps title (<=100), description (<=5000), tags (<=500 total), language codes, and #Shorts only when is_short=True."""
    clean_series = re.sub(r"[_-]+", " ", series_title or "Video").strip()
    title = re.sub(r"\s+", " ", str(raw.get("title") or "")).strip()
    if not title:
        if total_parts > 1:
            title = f"{clean_series} | Part {part_index}/{total_parts}"
        else:
            title = clean_series
        if is_short:
            title = f"{title} #Shorts"

    if is_short and "#shorts" not in title.lower():
        if len(title) + len(" #Shorts") <= MAX_TITLE_CHARS:
            title = f"{title} #Shorts"
        else:
            title = f"{title[:MAX_TITLE_CHARS - 8].rstrip()} #Shorts"
    if len(title) > MAX_TITLE_CHARS:
        title = title[:MAX_TITLE_CHARS].rstrip()

    desc = str(raw.get("description") or "").strip()
    if not desc:
        if total_parts > 1:
            desc = (
                f"Watch Part {part_index} of {total_parts} from {clean_series}!\n"
                "Subscribe so you don't miss the next part."
            )
        else:
            desc = f"{clean_series}\nSubscribe for more videos!"
        if is_short:
            desc = f"{desc}\n\n#Shorts #YouTubeShorts"
    if playlist_url and playlist_url not in desc:
        desc = f"{desc}\n\nFull Series Playlist: {playlist_url}"
    if is_short and "#shorts" not in desc.lower():
        desc = f"{desc}\n#Shorts"
    if len(desc) > MAX_DESCRIPTION_CHARS:
        desc = desc[:MAX_DESCRIPTION_CHARS].rstrip()

    raw_tags = raw.get("tags") or []
    if isinstance(raw_tags, str):
        raw_tags = [t.strip() for t in raw_tags.split(",") if t.strip()]
    tags = []
    seen = set()
    budget = 0
    for tag in raw_tags:
        clean_t = re.sub(r"\s+", " ", str(tag).replace("#", "")).strip()
        if not clean_t or clean_t.lower() in seen:
            continue
        cost = len(clean_t) + (1 if tags else 0)
        if budget + cost > MAX_TAGS_TOTAL_CHARS:
            break
        seen.add(clean_t.lower())
        tags.append(clean_t)
        budget += cost

    if is_short and "shorts" not in seen and budget + 7 <= MAX_TAGS_TOTAL_CHARS:
        tags.append("shorts")

    cat_id = str(raw.get("categoryId") or "24").strip()
    if cat_id not in CATEGORY_CHOICES:
        cat_id = "24"

    def_lang = str(raw.get("defaultLanguage") or "").strip()
    aud_lang = str(raw.get("defaultAudioLanguage") or def_lang).strip()
    pinned_comment = str(raw.get("pinnedComment") or "").strip()

    return {
        "title": title,
        "description": desc,
        "tags": tags,
        "categoryId": cat_id,
        "defaultLanguage": def_lang,
        "defaultAudioLanguage": aud_lang,
        "pinnedComment": pinned_comment,
        "containsSyntheticMedia": bool(raw.get("containsSyntheticMedia", False)),
        "isShort": bool(is_short),
    }


def _build_offline_fallback_metadata(
    series_title: str,
    part_index: int,
    total_parts: int,
    niche: str,
    language: str,
    playlist_url: str = "",
    is_short: bool = True,
) -> dict:
    clean_series = re.sub(r"[_-]+", " ", series_title or "Story").strip()
    is_final = total_parts >= 2 and part_index == total_parts
    fmt_word = "Short" if is_short else "Episode"
    if total_parts > 1:
        hook_prefix = (
            f"Finale Part {part_index}/{total_parts}: The Ending"
            if is_final
            else f"Part {part_index}/{total_parts} • Wait For The Moment"
        )
        title = f"{clean_series} — {hook_prefix}"
        next_line = (
            "Thanks for watching the complete series! Share your thoughts in the comments."
            if is_final
            else f"Part {part_index} of {total_parts} — Subscribe for Part {part_index + 1}!"
        )
    else:
        title = f"{clean_series} | Full {fmt_word}"
        next_line = "Subscribe & turn on notifications for more uploads!"

    niche_tag = re.sub(r"[^a-zA-Z0-9]", "", niche or "Entertainment")
    series_tag = re.sub(r"[^a-zA-Z0-9]", "", clean_series)
    tags_header = (
        f"#Shorts #{niche_tag or 'Viral'} #{series_tag or 'Story'}"
        if is_short
        else f"#{niche_tag or 'Entertainment'} #{series_tag or 'Video'}"
    )
    desc = f"{clean_series}\n{next_line}\n\n{tags_header}"

    raw_tags = [
        clean_series.lower(),
        f"{clean_series.lower()} part {part_index}" if total_parts > 1 else f"{clean_series.lower()} full video",
        niche.lower() if niche else "entertainment",
        language.lower() if language else "english",
        "storytelling",
    ]
    if is_short:
        raw_tags = ["shorts", "youtubeshorts", "viral shorts"] + raw_tags

    lang_raw = (language or "").strip()
    lang_code = ""
    if lang_raw in LANGUAGE_CHOICES:
        lang_code = lang_raw
    else:
        for k, v in LANGUAGE_CHOICES.items():
            if k and (lang_raw.lower() == k.lower() or lang_raw.lower() in v.lower()):
                lang_code = k
                break

    res = normalize_youtube_metadata(
        {
            "title": title,
            "description": desc,
            "tags": raw_tags,
            "categoryId": "24",
            "defaultLanguage": lang_code,
            "defaultAudioLanguage": lang_code,
            "pinnedComment": (
                f"Which part of {clean_series} is your favorite so far?"
                if not is_final
                else f"What did you think of the ending of {clean_series}?"
            ),
        },
        series_title=series_title,
        part_index=part_index,
        total_parts=total_parts,
        playlist_url=playlist_url,
        is_short=is_short,
    )
    return res


def _extract_clip_multimodal_parts(clip_path: Path, ffmpeg_bin: str, duration: float) -> list:
    if not clip_path or not clip_path.exists():
        return []
    parts = []
    dur = max(float(duration or 10.0), 1.0)
    tmp_dir = Path(tempfile.mkdtemp(prefix="yt_ai_media_"))
    try:
        for idx, frac in enumerate([0.15, 0.50, 0.85]):
            ts = min(max(dur * frac, 0.2), max(dur - 0.3, 0.2))
            frame_path = tmp_dir / f"f_{idx}.jpg"
            cmd = [
                ffmpeg_bin, "-y", "-ss", f"{ts:.2f}", "-i", str(clip_path),
                "-frames:v", "1", "-vf", "scale=360:-2", "-q:v", "6", str(frame_path),
            ]
            subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=15)
            if frame_path.exists() and frame_path.stat().st_size > 256:
                b64 = base64.b64encode(frame_path.read_bytes()).decode("ascii")
                parts.append({"inlineData": {"mimeType": "image/jpeg", "data": b64}})

        # Compact first 35s mono MP3 speech snippet (<= 250 KB) so Gemini hears dialogue too
        audio_path = tmp_dir / "speech.mp3"
        acmd = [
            ffmpeg_bin, "-y", "-i", str(clip_path), "-t", "35", "-vn",
            "-ac", "1", "-ar", "16000", "-b:a", "32k", str(audio_path),
        ]
        subprocess.run(acmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=15)
        if audio_path.exists() and 1024 < audio_path.stat().st_size <= 350000:
            ab64 = base64.b64encode(audio_path.read_bytes()).decode("ascii")
            parts.append({"inlineData": {"mimeType": "audio/mp3", "data": ab64}})
    except Exception:
        pass
    finally:
        shutil.rmtree(tmp_dir, ignore_errors=True)
    return parts


def extract_auto_thumbnail(clip_path: Path, ffmpeg_bin: str, out_path: Path, duration: float = 0.0) -> Path:
    ts = max(float(duration or 4.0) * 0.35, 0.5)
    out_path.parent.mkdir(parents=True, exist_ok=True)
    cmd = [
        ffmpeg_bin, "-y", "-ss", f"{ts:.2f}", "-i", str(clip_path),
        "-frames:v", "1", "-vf", "scale=1280:-2", "-q:v", "3", str(out_path),
    ]
    subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=True, timeout=20)
    return out_path


def generate_ai_metadata_for_clip(
    *,
    gemini_api_key: str,
    series_title: str,
    part_index: int,
    total_parts: int,
    niche: str = "Entertainment",
    language: str = "English",
    clip_path: str = "",
    clip_duration: float = 0.0,
    width: int = 0,
    height: int = 0,
    video_type: str = "auto",
    overlay_text: str = "",
    playlist_url: str = "",
    previous_title: str = "",
    ffmpeg_bin: str = "ffmpeg",
    model: str = "gemini-2.5-flash",
    gemini_base_url: str = GEMINI_API_BASE,
) -> dict:
    is_short = resolve_is_short(video_type, clip_duration, width, height)
    clean_key = (gemini_api_key or "").strip()
    if not clean_key:
        fallback = _build_offline_fallback_metadata(
            series_title, part_index, total_parts, niche, language, playlist_url, is_short=is_short
        )
        fallback["source"] = "offline_fallback"
        fallback["note"] = "No Gemini API key configured; generated smart template metadata."
        return fallback

    parts_payload = []
    if clip_path:
        parts_payload.extend(_extract_clip_multimodal_parts(Path(clip_path), ffmpeg_bin, clip_duration))

    fmt_desc = "vertical/square YouTube Short (include #Shorts)" if is_short else "standard horizontal YouTube Video (do NOT force #Shorts)"
    continuity_note = (
        f"Previous part title for continuity (do not repeat verbatim): {previous_title}"
        if previous_title
        else ""
    )
    prompt = (
        "You are an expert YouTube Studio growth, CTR, and audience-retention strategist.\n"
        f"Analyze the provided video frames and audio dialogue for {fmt_desc}.\n"
        f"Series/Project: '{series_title}'. Part {part_index} of {total_parts}.\n"
        f"Preferred Niche: {niche}. Preferred Language: {language}.\n"
        f"Duration: {clip_duration:.1f}s. On-screen text badge: '{overlay_text}'. {continuity_note}\n\n"
        "Return strict JSON populating ALL YouTube Studio metadata fields accurately based on what happens in the clip:\n"
        "1. title (<= 95 chars): High-CTR curiosity/scene hook matching actual visuals/dialogue.\n"
        "2. description (<= 1800 chars): Engaging opening hook (first 2 lines before 'Show more'), concise summary/story context, continuity CTA, and 3-5 targeted hashtags.\n"
        "3. tags: Array of 10-15 high-intent search keywords & phrases (no # symbols, total chars < 450).\n"
        "4. categoryId: Best numeric category ID from 24, 1, 22, 27, 20, 28, 23, 10, 17, 26, 25, 2, 15, 19.\n"
        "5. defaultLanguage: Two-letter BCP-47 code for title/description (e.g. 'en', 'hi', 'ta', 'es').\n"
        "6. defaultAudioLanguage: Two-letter BCP-47 code spoken in audio (or same as defaultLanguage).\n"
        "7. pinnedComment: Engaging first-comment question/CTA for viewers to boost comment velocity.\n"
        "8. containsSyntheticMedia: Boolean true ONLY if clip depicts realistic AI-generated visuals/voice."
    )

    parts_payload.append({"text": prompt})
    body = {
        "contents": [{"parts": parts_payload}],
        "generationConfig": {
            "responseMimeType": "application/json",
            "responseSchema": {
                "type": "OBJECT",
                "properties": {
                    "title": {"type": "STRING"},
                    "description": {"type": "STRING"},
                    "tags": {"type": "ARRAY", "items": {"type": "STRING"}},
                    "categoryId": {"type": "STRING"},
                    "defaultLanguage": {"type": "STRING"},
                    "defaultAudioLanguage": {"type": "STRING"},
                    "pinnedComment": {"type": "STRING"},
                    "containsSyntheticMedia": {"type": "BOOLEAN"},
                },
                "required": [
                    "title", "description", "tags", "categoryId",
                    "defaultLanguage", "defaultAudioLanguage", "pinnedComment", "containsSyntheticMedia"
                ],
            },
            "temperature": 0.7,
        },
    }

    endpoint = f"{gemini_base_url.rstrip('/')}/models/{model}:generateContent?key={urllib.parse.quote(clean_key)}"
    req = urllib.request.Request(
        endpoint,
        data=json.dumps(body).encode("utf-8"),
        headers={"Content-Type": "application/json"},
        method="POST",
    )
    try:
        with urllib.request.urlopen(req, timeout=40) as resp:
            raw_resp = json.loads(resp.read().decode("utf-8"))
        text_out = raw_resp["candidates"][0]["content"]["parts"][0]["text"]
        parsed = json.loads(text_out)
        normalized = normalize_youtube_metadata(
            parsed,
            series_title=series_title,
            part_index=part_index,
            total_parts=total_parts,
            playlist_url=playlist_url,
            is_short=is_short,
        )
        normalized["source"] = "gemini"
        return normalized
    except Exception as exc:
        fallback = _build_offline_fallback_metadata(
            series_title, part_index, total_parts, niche, language, playlist_url, is_short=is_short
        )
        fallback["source"] = "offline_fallback"
        fallback["note"] = f"Gemini unavailable ({exc}); used smart template."
        return fallback


def compute_schedule_timestamps(
    count: int,
    *,
    mode: str = "interval",
    start_iso: str = "",
    interval_hours: float = 4.0,
    daily_slots: list = None,
    tz_offset_minutes: int = 0,
) -> list:
    if count <= 0:
        return []
    if mode in ("public", "unlisted", "private", "privateDraft"):
        return ["" for _ in range(count)]

    local_tz = timezone(timedelta(minutes=int(tz_offset_minutes or 0)))
    now_utc = datetime.now(timezone.utc)
    min_future = now_utc + timedelta(minutes=5)
    start_dt_utc = min_future + timedelta(minutes=5)

    if start_iso:
        try:
            iso_clean = start_iso.strip().replace("Z", "+00:00")
            parsed = datetime.fromisoformat(iso_clean)
            if parsed.tzinfo is None:
                parsed = parsed.replace(tzinfo=local_tz)
            start_dt_utc = parsed.astimezone(timezone.utc)
        except Exception:
            pass
    if start_dt_utc < min_future:
        start_dt_utc = min_future

    results = []
    if mode in ("daily_slots", "dailySlots") and daily_slots:
        parsed_slots = []
        for slot in daily_slots:
            m = re.match(r"^\s*(\d{1,2}):(\d{2})\s*$", str(slot))
            if m:
                hh, mm = int(m.group(1)), int(m.group(2))
                if 0 <= hh <= 23 and 0 <= mm <= 59:
                    parsed_slots.append((hh, mm))
        parsed_slots.sort()
        if not parsed_slots:
            parsed_slots = [(12, 0), (18, 0)]

        start_local = start_dt_utc.astimezone(local_tz)
        day_cursor = start_local.replace(hour=0, minute=0, second=0, microsecond=0)
        while len(results) < count:
            for hh, mm in parsed_slots:
                candidate_utc = day_cursor.replace(hour=hh, minute=mm).astimezone(timezone.utc)
                if candidate_utc >= start_dt_utc:
                    results.append(candidate_utc.strftime("%Y-%m-%dT%H:%M:%SZ"))
                    if len(results) >= count:
                        break
            day_cursor += timedelta(days=1)
        return results

    step = timedelta(hours=max(float(interval_hours or 4.0), 0.25))
    cur = start_dt_utc
    for _ in range(count):
        results.append(cur.strftime("%Y-%m-%dT%H:%M:%SZ"))
        cur += step
    return results


def create_youtube_playlist(access_token: str, title: str, description: str = "", privacy_status: str = "public", api_base: str = YOUTUBE_API_BASE) -> dict:
    payload = {
        "snippet": {"title": title[:150], "description": description[:5000]},
        "status": {"privacyStatus": privacy_status},
    }
    url = f"{api_base.rstrip('/')}/playlists?part=snippet,status"
    req = urllib.request.Request(
        url,
        data=json.dumps(payload).encode("utf-8"),
        headers={"Authorization": f"Bearer {access_token}", "Content-Type": "application/json"},
        method="POST",
    )
    with urllib.request.urlopen(req, timeout=20) as resp:
        res = json.loads(resp.read().decode("utf-8"))
    pid = res.get("id", "")
    return {"playlist_id": pid, "playlist_url": f"https://www.youtube.com/playlist?list={pid}" if pid else ""}


def add_video_to_playlist(access_token: str, playlist_id: str, video_id: str, api_base: str = YOUTUBE_API_BASE):
    payload = {"snippet": {"playlistId": playlist_id, "resourceId": {"kind": "youtube#video", "videoId": video_id}}}
    url = f"{api_base.rstrip('/')}/playlistItems?part=snippet"
    req = urllib.request.Request(
        url,
        data=json.dumps(payload).encode("utf-8"),
        headers={"Authorization": f"Bearer {access_token}", "Content-Type": "application/json"},
        method="POST",
    )
    with urllib.request.urlopen(req, timeout=20) as resp:
        return json.loads(resp.read().decode("utf-8"))


def upload_custom_thumbnail(access_token: str, video_id: str, thumb_path: Path, thumb_url_base: str = YOUTUBE_THUMBNAIL_URL) -> bool:
    if not thumb_path or not thumb_path.exists():
        return False
    mime = "image/png" if thumb_path.suffix.lower() == ".png" else "image/jpeg"
    url = f"{thumb_url_base.rstrip('/')}?videoId={urllib.parse.quote(video_id)}&uploadType=media"
    req = urllib.request.Request(
        url,
        data=thumb_path.read_bytes(),
        headers={"Authorization": f"Bearer {access_token}", "Content-Type": mime},
        method="POST",
    )
    with urllib.request.urlopen(req, timeout=30) as resp:
        return 200 <= resp.status < 300


def upload_video_resumable(
    *,
    access_token: str,
    file_path: Path,
    snippet: dict,
    publish_mode: str = "scheduled",
    publish_at_iso: str = "",
    made_for_kids: bool = False,
    contains_synthetic_media: bool = False,
    license_type: str = "youtube",
    embeddable: bool = True,
    public_stats_viewable: bool = True,
    notify_subscribers: bool = True,
    has_paid_promotion: bool = False,
    recording_date: str = "",
    is_short: bool = True,
    progress_cb=None,
    upload_url_base: str = YOUTUBE_UPLOAD_URL,
    chunk_bytes: int = 4 * 1024 * 1024,
) -> dict:
    if not file_path.exists():
        raise FileNotFoundError(f"Clip file missing: {file_path}")

    file_size = file_path.stat().st_size
    license_clean = license_type if license_type in ("youtube", "creativeCommon") else "youtube"

    if publish_mode in ("scheduled", "interval", "daily_slots", "scheduled_interval", "scheduled_daily_slots") and publish_at_iso:
        status_obj = {
            "privacyStatus": "private",
            "publishAt": publish_at_iso,
            "selfDeclaredMadeForKids": bool(made_for_kids),
            "containsSyntheticMedia": bool(contains_synthetic_media),
            "license": license_clean,
            "embeddable": bool(embeddable),
            "publicStatsViewable": bool(public_stats_viewable),
        }
    else:
        privacy = publish_mode if publish_mode in ("public", "unlisted", "private") else "private"
        status_obj = {
            "privacyStatus": privacy,
            "selfDeclaredMadeForKids": bool(made_for_kids),
            "containsSyntheticMedia": bool(contains_synthetic_media),
            "license": license_clean,
            "embeddable": bool(embeddable),
            "publicStatsViewable": bool(public_stats_viewable),
        }

    parts = ["snippet", "status"]
    resource_body = {"snippet": snippet, "status": status_obj}

    clean_rec_date = (recording_date or "").strip()
    if clean_rec_date:
        if len(clean_rec_date) == 10:
            clean_rec_date = f"{clean_rec_date}T00:00:00Z"
        parts.append("recordingDetails")
        resource_body["recordingDetails"] = {"recordingDate": clean_rec_date}

    if has_paid_promotion:
        parts.append("paidProductPlacementDetails")
        resource_body["paidProductPlacementDetails"] = {"hasPaidProductPlacement": True}

    meta_payload = json.dumps(resource_body).encode("utf-8")
    query_params = urllib.parse.urlencode({
        "uploadType": "resumable",
        "part": ",".join(parts),
        "notifySubscribers": "true" if notify_subscribers else "false",
    })
    init_url = f"{upload_url_base.rstrip('/')}?{query_params}"
    init_req = urllib.request.Request(
        init_url,
        data=meta_payload,
        headers={
            "Authorization": f"Bearer {access_token}",
            "Content-Type": "application/json; charset=UTF-8",
            "X-Upload-Content-Length": str(file_size),
            "X-Upload-Content-Type": "video/mp4",
        },
        method="POST",
    )
    with urllib.request.urlopen(init_req, timeout=30) as resp:
        session_uri = resp.headers.get("Location")
    if not session_uri:
        raise RuntimeError("YouTube resumable upload initialization returned no Location header.")

    parsed_uri = urllib.parse.urlsplit(session_uri)
    is_https = parsed_uri.scheme == "https"
    conn_cls = http.client.HTTPSConnection if is_https else http.client.HTTPConnection
    target_path = parsed_uri.path + (f"?{parsed_uri.query}" if parsed_uri.query else "")

    offset = 0
    response_json = None
    with open(file_path, "rb") as f:
        while offset < file_size:
            f.seek(offset)
            chunk = f.read(chunk_bytes)
            end_byte = offset + len(chunk) - 1
            conn = conn_cls(parsed_uri.netloc, timeout=120)
            try:
                conn.request(
                    "PUT",
                    target_path,
                    body=chunk,
                    headers={
                        "Authorization": f"Bearer {access_token}",
                        "Content-Type": "video/mp4",
                        "Content-Length": str(len(chunk)),
                        "Content-Range": f"bytes {offset}-{end_byte}/{file_size}",
                    },
                )
                r = conn.getresponse()
                resp_body = r.read()
                if r.status in (200, 201):
                    response_json = json.loads(resp_body.decode("utf-8"))
                    if progress_cb:
                        progress_cb(100)
                    break
                if r.status == 308:
                    range_hdr = r.getheader("Range")
                    offset = int(range_hdr.split("-")[1]) + 1 if (range_hdr and "-" in range_hdr) else end_byte + 1
                    if progress_cb:
                        progress_cb(min(99, int((offset * 100) / max(file_size, 1))))
                    continue
                raise RuntimeError(f"YouTube upload HTTP {r.status}: {resp_body.decode('utf-8', errors='replace')}")
            finally:
                conn.close()

    if not response_json or not response_json.get("id"):
        raise RuntimeError("Upload completed without returning a YouTube video ID.")

    video_id = response_json["id"]
    watch_url = f"https://youtube.com/shorts/{video_id}" if is_short else f"https://www.youtube.com/watch?v={video_id}"
    return {
        "video_id": video_id,
        "watch_url": watch_url,
        "studio_url": f"https://studio.youtube.com/video/{video_id}/edit",
        "publish_at": status_obj.get("publishAt"),
        "privacy_status": status_obj["privacyStatus"],
    }
