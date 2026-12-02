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

try:
    from youtube_metadata_guard import (
        collect_blocked_terms,
        is_blocked_tag,
        scrub_text,
        strip_hashtags,
    )
except ImportError:
    from .youtube_metadata_guard import (
        collect_blocked_terms,
        is_blocked_tag,
        scrub_text,
        strip_hashtags,
    )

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

AI_PROVIDER_PRESETS = {
    "gemini": {
        "label": "Google Gemini (Separate Account Supported)",
        "base_url": GEMINI_API_BASE,
        "default_model": "gemini-2.5-flash",
        "requires_key": True,
    },
    "openai": {
        "label": "OpenAI (ChatGPT / GPT-4o)",
        "base_url": "https://api.openai.com/v1",
        "default_model": "gpt-4o-mini",
        "requires_key": True,
    },
    "groq": {
        "label": "Groq (Fast Free-Tier Llama)",
        "base_url": "https://api.groq.com/openai/v1",
        "default_model": "llama-3.3-70b-versatile",
        "requires_key": True,
    },
    "openrouter": {
        "label": "OpenRouter (Multi-Model)",
        "base_url": "https://openrouter.ai/api/v1",
        "default_model": "google/gemini-2.0-flash-001",
        "requires_key": True,
    },
    "ollama": {
        "label": "Local Ollama (Private / No Key)",
        "base_url": "http://localhost:11434/v1",
        "default_model": "qwen2.5:7b",
        "requires_key": False,
    },
    "custom": {
        "label": "Custom OpenAI-Compatible Endpoint",
        "base_url": "https://api.openai.com/v1",
        "default_model": "gpt-4o-mini",
        "requires_key": False,
    },
    "offline": {
        "label": "Smart Offline SEO (No AI Key Required)",
        "base_url": "",
        "default_model": "",
        "requires_key": False,
    },
}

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


def parse_gemini_keys(raw_keys) -> list:
    if not raw_keys:
        return []
    parts = raw_keys if isinstance(raw_keys, list) else re.split(r"[\r\n,;]+", str(raw_keys))
    out = []
    seen = set()
    for p in parts:
        clean = str(p).strip()
        if clean and clean not in seen:
            seen.add(clean)
            out.append(clean)
    return out


def merge_gemini_keys(keys_list, single_raw: str = "") -> list:
    out = []
    seen = set()
    for entry in list(keys_list or []) + parse_gemini_keys(single_raw):
        clean = str(entry).strip()
        if clean and clean not in seen:
            seen.add(clean)
            out.append(clean)
    return out


def mask_api_key(key: str) -> str:
    clean = (key or "").strip()
    if not clean:
        return ""
    if len(clean) <= 8:
        return f"{clean[:2]}***"
    return f"{clean[:4]}...{clean[-4:]}"


def key_fingerprint(key: str) -> str:
    return hashlib.sha256((key or "").strip().encode("utf-8")).hexdigest()[:12]


def classify_gemini_failure(status_code: int = None, message: str = ""):
    lower = (message or "").lower()
    if (
        status_code == 429
        or "resource_exhausted" in lower
        or "quota" in lower
        or "rate limit" in lower
        or "too many requests" in lower
    ):
        return "exhausted"
    if (
        status_code in (400, 401, 403)
        or "expired" in lower
        or "api_key_invalid" in lower
        or "api key not valid" in lower
        or "permission_denied" in lower
        or "unauthorized" in lower
    ):
        return "expired"
    return None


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
        gemini_key = saved.get("gemini_api_key") or os.environ.get("GEMINI_API_KEY", "")
        ai_provider = (saved.get("ai_provider") or "gemini").strip().lower()
        if ai_provider not in AI_PROVIDER_PRESETS:
            ai_provider = "gemini"
        ai_key = saved.get("ai_api_key")
        if ai_key is None and ai_provider == "gemini":
            ai_key = gemini_key
        gemini_keys = merge_gemini_keys(
            saved.get("gemini_api_keys") or [],
            gemini_key or (ai_key if ai_provider == "gemini" else "") or os.environ.get("GEMINI_API_KEYS", ""),
        )
        raw_states = saved.get("gemini_key_states")
        key_states = raw_states if isinstance(raw_states, dict) else {}
        preset = AI_PROVIDER_PRESETS.get(ai_provider, AI_PROVIDER_PRESETS["gemini"])
        primary_gemini = gemini_keys[0] if gemini_keys else gemini_key
        return {
            "gemini_api_key": primary_gemini,
            "gemini_api_keys": gemini_keys,
            "gemini_key_states": key_states,
            "ai_provider": ai_provider,
            "ai_api_key": (ai_key or primary_gemini or "").strip(),
            "ai_base_url": (saved.get("ai_base_url") or preset["base_url"]).strip(),
            "ai_model": (saved.get("ai_model") or preset["default_model"]).strip(),
            "ai_account_label": (saved.get("ai_account_label") or "").strip(),
            "client_id": saved.get("client_id") or os.environ.get("YOUTUBE_CLIENT_ID", ""),
            "client_secret": saved.get("client_secret") or os.environ.get("YOUTUBE_CLIENT_SECRET", ""),
        }

    def save_secrets(
        self,
        gemini_api_key=None,
        client_id=None,
        client_secret=None,
        ai_provider=None,
        ai_api_key=None,
        ai_base_url=None,
        ai_model=None,
        ai_account_label=None,
        gemini_api_keys=None,
        add_gemini_keys=None,
        remove_gemini_fingerprint=None,
        gemini_key_states=None,
        reset_gemini_keys=False,
    ):
        cur = self._read_json(self.secrets_path)
        existing_keys = merge_gemini_keys(
            cur.get("gemini_api_keys") or [],
            cur.get("gemini_api_key") or "",
        )
        if gemini_api_key is not None:
            parsed_single = parse_gemini_keys(gemini_api_key)
            cur["gemini_api_key"] = parsed_single[0] if parsed_single else str(gemini_api_key).strip()
            if parsed_single:
                existing_keys = merge_gemini_keys(existing_keys, gemini_api_key)
        if ai_provider is not None:
            prov = str(ai_provider).strip().lower()
            cur["ai_provider"] = prov if prov in AI_PROVIDER_PRESETS else "gemini"
        if ai_api_key is not None:
            raw_ai = str(ai_api_key).strip()
            parsed_ai = parse_gemini_keys(raw_ai)
            cur["ai_api_key"] = parsed_ai[0] if (cur.get("ai_provider", "gemini") == "gemini" and parsed_ai) else raw_ai
            if cur.get("ai_provider", "gemini") == "gemini" and raw_ai:
                cur["gemini_api_key"] = cur["ai_api_key"]
                existing_keys = merge_gemini_keys(existing_keys, raw_ai)
        if gemini_api_keys is not None:
            existing_keys = parse_gemini_keys(gemini_api_keys)
        if add_gemini_keys is not None:
            existing_keys = merge_gemini_keys(existing_keys, add_gemini_keys)
        if remove_gemini_fingerprint:
            fp_target = str(remove_gemini_fingerprint).strip()
            existing_keys = [k for k in existing_keys if key_fingerprint(k) != fp_target]
            if cur.get("gemini_api_key") and key_fingerprint(cur["gemini_api_key"]) == fp_target:
                cur["gemini_api_key"] = existing_keys[0] if existing_keys else ""
            if cur.get("ai_provider", "gemini") == "gemini" and cur.get("ai_api_key") and key_fingerprint(cur["ai_api_key"]) == fp_target:
                cur["ai_api_key"] = existing_keys[0] if existing_keys else ""

        if existing_keys or gemini_api_keys is not None or remove_gemini_fingerprint:
            cur["gemini_api_keys"] = existing_keys
            if existing_keys and not cur.get("gemini_api_key"):
                cur["gemini_api_key"] = existing_keys[0]

        if reset_gemini_keys:
            cur["gemini_key_states"] = {}
        elif gemini_key_states is not None and isinstance(gemini_key_states, dict):
            cur["gemini_key_states"] = {
                k: v for k, v in gemini_key_states.items() if k in existing_keys or not existing_keys
            }
        elif remove_gemini_fingerprint and isinstance(cur.get("gemini_key_states"), dict):
            cur["gemini_key_states"] = {
                k: v for k, v in cur["gemini_key_states"].items() if k in existing_keys
            }

        if ai_base_url is not None:
            cur["ai_base_url"] = str(ai_base_url).strip()
        if ai_model is not None:
            cur["ai_model"] = str(ai_model).strip()
        if ai_account_label is not None:
            cur["ai_account_label"] = str(ai_account_label).strip()
        if client_id is not None:
            cur["client_id"] = str(client_id).strip()
        if client_secret is not None:
            cur["client_secret"] = str(client_secret).strip()
        self._write_json_secure(self.secrets_path, cur)

    def save_gemini_key_states(self, states: dict):
        cur = self._read_json(self.secrets_path)
        cur["gemini_key_states"] = dict(states or {})
        self._write_json_secure(self.secrets_path, cur)

    def reset_gemini_key_states(self):
        cur = self._read_json(self.secrets_path)
        cur["gemini_key_states"] = {}
        self._write_json_secure(self.secrets_path, cur)

    def get_gemini_pool_summary(self) -> list:
        sec = self.get_secrets()
        keys = sec.get("gemini_api_keys") or []
        states = sec.get("gemini_key_states") or {}
        out = []
        for idx, k in enumerate(keys, start=1):
            st = states.get(k) if isinstance(states.get(k), dict) else {}
            out.append({
                "index": idx,
                "masked": mask_api_key(k),
                "fingerprint": key_fingerprint(k),
                "status": st.get("status", "active"),
                "reason": st.get("reason", ""),
            })
        return out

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
    exclude_movie_names: bool = True,
    source_names: list = None,
    blocked_terms: list = None,
    niche: str = "Entertainment",
) -> dict:
    """Clamps title (<=100), description (<=5000), tags (<=500 total), language codes, #Shorts, and strips blocked movie/source names."""
    detected_from_raw = raw.get("detectedMediaNames") or []
    if isinstance(detected_from_raw, str):
        detected_from_raw = [t.strip() for t in detected_from_raw.split(",") if t.strip()]
    all_explicit = list(blocked_terms or []) + [str(t).strip() for t in detected_from_raw if str(t).strip()]
    blocked = (
        collect_blocked_terms(source_names=source_names, explicit_blocked_terms=all_explicit)
        if exclude_movie_names
        else []
    )

    clean_series = re.sub(r"[_-]+", " ", series_title or "Video").strip()
    if exclude_movie_names:
        clean_series = scrub_text(clean_series, blocked).strip() or (
            f"{niche} Story" if niche and niche.lower() != "entertainment" else "Wait For That Twist"
        )

    raw_title = str(raw.get("title") or "")
    if exclude_movie_names:
        raw_title = scrub_text(raw_title, blocked)
    title = re.sub(r"\s+", " ", raw_title).strip()
    if not strip_hashtags(title):
        safe_hook = (
            ("Wait For That Twist" if total_parts > 1 else "Watch Till The Very End")
            if exclude_movie_names
            else clean_series
        )
        if total_parts > 1:
            title = f"{safe_hook} | Part {part_index}/{total_parts}"
        else:
            title = safe_hook
        if is_short:
            title = f"{title} #Shorts"

    if is_short and "#shorts" not in title.lower():
        if len(title) + len(" #Shorts") <= MAX_TITLE_CHARS:
            title = f"{title} #Shorts"
        else:
            title = f"{title[:MAX_TITLE_CHARS - 8].rstrip()} #Shorts"
    if len(title) > MAX_TITLE_CHARS:
        title = title[:MAX_TITLE_CHARS].rstrip()
    title = re.sub(r"[<>]+", "", title).strip() or "Wait For That Twist"

    desc = str(raw.get("description") or "").strip()
    if exclude_movie_names:
        desc = scrub_text(desc, blocked).strip()
    desc = re.sub(r"[<>]+", "", desc).strip()
    if not strip_hashtags(desc):
        if total_parts > 1:
            desc = (
                "Watch Part {p} of {t}! Wait for the unexpected twist.\nSubscribe so you don't miss the next part.".format(p=part_index, t=total_parts)
                if exclude_movie_names
                else f"Watch Part {part_index} of {total_parts} from {clean_series}!\nSubscribe so you don't miss the next part."
            )
        else:
            desc = (
                "Watch till the very end!\nSubscribe for more videos!"
                if exclude_movie_names
                else f"{clean_series}\nSubscribe for more videos!"
            )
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

    def _try_add_tag(candidate_tag: str):
        nonlocal budget
        clean_t = re.sub(r"[<>]+", "", re.sub(r"\s+", " ", str(candidate_tag).replace("#", ""))).strip()
        if not clean_t:
            return
        if exclude_movie_names and is_blocked_tag(clean_t, blocked):
            return
        if clean_t.lower() in seen:
            return
        quoted_len = len(clean_t) + (2 if " " in clean_t else 0)
        cost = quoted_len + (1 if tags else 0)
        if budget + cost > MAX_TAGS_TOTAL_CHARS:
            return
        seen.add(clean_t.lower())
        tags.append(clean_t)
        budget += cost

    for tag in raw_tags:
        _try_add_tag(tag)

    if is_short:
        _try_add_tag("shorts")
    if len(tags) < 3 and exclude_movie_names:
        fallback_pool = (["youtubeshorts", "viral shorts"] if is_short else []) + ["trending", "must watch", "storytime"]
        for g in fallback_pool:
            _try_add_tag(g)

    cat_id = str(raw.get("categoryId") or "24").strip()
    if cat_id not in CATEGORY_CHOICES:
        cat_id = "24"

    def_lang = str(raw.get("defaultLanguage") or "").strip()
    aud_lang = str(raw.get("defaultAudioLanguage") or def_lang).strip()
    pinned_comment = str(raw.get("pinnedComment") or "").strip()
    if exclude_movie_names:
        pinned_comment = scrub_text(pinned_comment, blocked).strip()

    return {
        "title": title,
        "description": desc,
        "tags": tags,
        "categoryId": cat_id,
        "defaultLanguage": def_lang,
        "defaultAudioLanguage": aud_lang,
        "pinnedComment": pinned_comment,
        "detectedMediaNames": blocked,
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
    exclude_movie_names: bool = True,
    source_names: list = None,
    blocked_terms: list = None,
) -> dict:
    blocked = (
        collect_blocked_terms(source_names=source_names, explicit_blocked_terms=blocked_terms)
        if exclude_movie_names
        else []
    )
    clean_series = (
        ""
        if exclude_movie_names
        else (re.sub(r"[_-]+", " ", series_title or "Story").strip() or "Story")
    )
    safe_niche = scrub_text(niche or "Entertainment", blocked).strip() or "Entertainment"
    is_final = total_parts >= 2 and part_index == total_parts
    fmt_word = "Short" if is_short else "Episode"
    if total_parts > 1:
        if exclude_movie_names:
            title = (
                f"Finale Part {part_index}/{total_parts} • Unbelievable Ending"
                if is_final
                else f"Part {part_index}/{total_parts} • Wait For That Moment"
            )
        else:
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
        if exclude_movie_names:
            title = (
                "Watch Till The Very End 🔥"
                if is_short
                else f"{safe_niche} Highlight • Watch Till The End"
            )
        else:
            title = f"{clean_series} | Full {fmt_word}"
        next_line = "Subscribe & turn on notifications for more uploads!"

    niche_tag = re.sub(r"[^a-zA-Z0-9]", "", safe_niche)
    series_tag = "" if exclude_movie_names else re.sub(r"[^a-zA-Z0-9]", "", clean_series)
    tags_header = (
        f"#Shorts #{niche_tag or 'Viral'} #{series_tag or 'MustWatch'}"
        if is_short
        else f"#{niche_tag or 'Entertainment'} #{series_tag or 'StoryTime'}"
    )
    desc = f"{next_line}\n\n{tags_header}" if exclude_movie_names else f"{clean_series}\n{next_line}\n\n{tags_header}"

    raw_tags = (
        [
            "trending",
            "must watch",
            "plot twist",
            safe_niche.lower(),
            language.lower() if language else "english",
            "storytelling",
        ]
        if exclude_movie_names
        else [
            clean_series.lower(),
            f"{clean_series.lower()} part {part_index}" if total_parts > 1 else f"{clean_series.lower()} full video",
            safe_niche.lower(),
            language.lower() if language else "english",
            "storytelling",
        ]
    )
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

    pinned = (
        ("What did you think of that ending?" if is_final else f"Which moment from Part {part_index} was your favorite?")
        if exclude_movie_names
        else (
            f"What did you think of the ending of {clean_series}?"
            if is_final
            else f"Which part of {clean_series} is your favorite so far?"
        )
    )
    res = normalize_youtube_metadata(
        {
            "title": title,
            "description": desc,
            "tags": raw_tags,
            "categoryId": "24",
            "defaultLanguage": lang_code,
            "defaultAudioLanguage": lang_code,
            "pinnedComment": pinned,
        },
        series_title=series_title,
        part_index=part_index,
        total_parts=total_parts,
        playlist_url=playlist_url,
        is_short=is_short,
        exclude_movie_names=exclude_movie_names,
        source_names=source_names,
        blocked_terms=blocked_terms,
        niche=safe_niche,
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


def _extract_json_object(raw_text: str) -> dict:
    txt = (raw_text or "").strip()
    if txt.startswith("```"):
        txt = re.sub(r"^```(?:json)?\s*", "", txt, flags=re.IGNORECASE)
        txt = re.sub(r"\s*```$", "", txt)
    try:
        obj = json.loads(txt)
        if isinstance(obj, dict):
            return obj
    except Exception:
        pass
    m = re.search(r"\{.*\}", txt, flags=re.S)
    if m:
        obj = json.loads(m.group(0))
        if isinstance(obj, dict):
            return obj
    raise ValueError("AI response did not contain valid JSON object")


def _call_openai_compat(
    *,
    base_url: str,
    api_key: str,
    model: str,
    prompt: str,
    frame_parts: list = None,
) -> dict:
    url = f"{base_url.rstrip('/')}/chat/completions"
    headers = {"Content-Type": "application/json"}
    if api_key:
        headers["Authorization"] = f"Bearer {api_key}"

    content_blocks = []
    for part in frame_parts or []:
        inline = part.get("inlineData") if isinstance(part, dict) else None
        if inline and str(inline.get("mimeType", "")).startswith("image/"):
            b64 = inline.get("data", "")
            mime = inline.get("mimeType", "image/jpeg")
            if b64:
                content_blocks.append({"type": "image_url", "image_url": {"url": f"data:{mime};base64,{b64}"}})
    content_blocks.append({"type": "text", "text": prompt})

    def _send(use_images: bool, use_json_mode: bool) -> dict:
        msg_content = content_blocks if (use_images and len(content_blocks) > 1) else prompt
        payload = {
            "model": model,
            "messages": [
                {"role": "system", "content": "Return strictly valid JSON only with keys: title, description, tags, categoryId, defaultLanguage, defaultAudioLanguage, pinnedComment, containsSyntheticMedia, detectedMediaNames. Never mention movie, web-series, TV show, novel, book, anime, actor, author, or character names inside title, description, tags, or pinnedComment."},
                {"role": "user", "content": msg_content},
            ],
            "temperature": 0.65,
        }
        if use_json_mode:
            payload["response_format"] = {"type": "json_object"}
        req = urllib.request.Request(url, data=json.dumps(payload).encode("utf-8"), headers=headers, method="POST")
        with urllib.request.urlopen(req, timeout=45) as resp:
            raw = json.loads(resp.read().decode("utf-8"))
        txt = raw["choices"][0]["message"]["content"]
        return _extract_json_object(txt)

    try:
        return _send(use_images=bool(frame_parts), use_json_mode=True)
    except urllib.error.HTTPError as err:
        if err.code in (400, 404, 422):
            return _send(use_images=False, use_json_mode=False)
        raise


def test_ai_connection(
    *,
    ai_provider: str = "gemini",
    api_key: str = "",
    base_url: str = "",
    model: str = "",
    gemini_api_keys: list = None,
    gemini_key_states: dict = None,
) -> dict:
    prov = (ai_provider or "gemini").strip().lower()
    if prov == "offline":
        return {"success": True, "provider": "offline", "message": "Offline Smart SEO ready (no API key needed)."}
    preset = AI_PROVIDER_PRESETS.get(prov, AI_PROVIDER_PRESETS["custom"])
    eff_base = (base_url or preset["base_url"]).strip()
    eff_model = (model or preset["default_model"]).strip()

    if prov == "gemini":
        keys = merge_gemini_keys(gemini_api_keys, api_key)
        if not keys:
            return {"success": False, "error": "Add at least one Gemini API key (or choose Offline Smart SEO)."}
        updated_states = dict(gemini_key_states or {})
        reports = []
        working = 0
        now_ts = int(time.time())
        for idx, k in enumerate(keys, start=1):
            endpoint = f"{eff_base.rstrip('/')}/models/{eff_model}:generateContent?key={urllib.parse.quote(k)}"
            body = {"contents": [{"parts": [{"text": 'Return exact JSON: {"ok": true}'}]}], "generationConfig": {"responseMimeType": "application/json"}}
            req = urllib.request.Request(endpoint, data=json.dumps(body).encode("utf-8"), headers={"Content-Type": "application/json"}, method="POST")
            try:
                with urllib.request.urlopen(req, timeout=15) as resp:
                    if 200 <= resp.status < 300:
                        working += 1
                        updated_states[k] = {"status": "active", "reason": "Verified", "updated_at": now_ts}
                        reports.append(f"Key {idx} ({mask_api_key(k)}): Ready ✓")
                        continue
            except urllib.error.HTTPError as http_err:
                err_txt = http_err.read().decode("utf-8", errors="ignore")
                kind = classify_gemini_failure(http_err.code, err_txt) or "expired"
                updated_states[k] = {"status": kind, "reason": f"HTTP {http_err.code}: {err_txt[:100]}", "updated_at": now_ts}
                reports.append(f"Key {idx} ({mask_api_key(k)}): {kind}")
            except Exception as exc:
                reports.append(f"Key {idx} ({mask_api_key(k)}): {exc}")
        return {
            "success": working > 0,
            "provider": "gemini",
            "model": eff_model,
            "key_states": updated_states,
            "message": f"{working}/{len(keys)} Gemini key(s) ready — " + " • ".join(reports),
            **({"error": f"No working Gemini keys ({' • '.join(reports)})"} if working == 0 else {}),
        }

    clean_key = (api_key or "").strip()
    if preset.get("requires_key") and not clean_key:
        return {"success": False, "error": f"Enter an API key for {preset['label']}."}

    try:
        _call_openai_compat(base_url=eff_base, api_key=clean_key, model=eff_model, prompt='Return strictly JSON: {"ok": true}')
        return {"success": True, "provider": prov, "model": eff_model, "message": f"{prov} connected ({eff_model})."}
    except Exception as exc:
        return {"success": False, "error": f"AI connection failed: {exc}"}


def generate_ai_metadata_for_clip(
    *,
    gemini_api_key: str = "",
    gemini_api_keys: list = None,
    gemini_key_states: dict = None,
    on_key_states_updated=None,
    ai_provider: str = "gemini",
    ai_api_key: str = "",
    ai_base_url: str = "",
    ai_model: str = "",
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
    exclude_movie_names: bool = True,
    source_names: list = None,
    blocked_terms: list = None,
) -> dict:
    is_short = resolve_is_short(video_type, clip_duration, width, height)
    eff_source_names = list(source_names or [])
    if clip_path:
        eff_source_names.append(Path(clip_path).name)
    blocked = (
        collect_blocked_terms(source_names=eff_source_names, explicit_blocked_terms=blocked_terms)
        if exclude_movie_names
        else []
    )
    prov = (ai_provider or "gemini").strip().lower()
    if prov not in AI_PROVIDER_PRESETS:
        prov = "gemini"
    preset = AI_PROVIDER_PRESETS[prov]
    eff_base = (ai_base_url or (gemini_base_url if prov == "gemini" else preset["base_url"])).strip()
    eff_model = (ai_model or (model if prov == "gemini" and not ai_model else preset["default_model"])).strip()

    if prov == "gemini":
        configured_keys = merge_gemini_keys(gemini_api_keys, ai_api_key or gemini_api_key)
        states = dict(gemini_key_states or {})
        candidate_keys = [
            k for k in configured_keys
            if (states.get(k) or {}).get("status", "active") == "active"
        ]
        if not configured_keys:
            fallback = _build_offline_fallback_metadata(
                series_title, part_index, total_parts, niche, language, playlist_url,
                is_short=is_short, exclude_movie_names=exclude_movie_names,
                source_names=eff_source_names, blocked_terms=blocked_terms,
            )
            fallback["source"] = "offline_fallback"
            fallback["note"] = "No API key configured for gemini; used smart template."
            return fallback
        if not candidate_keys:
            fallback = _build_offline_fallback_metadata(
                series_title, part_index, total_parts, niche, language, playlist_url,
                is_short=is_short, exclude_movie_names=exclude_movie_names,
                source_names=eff_source_names, blocked_terms=blocked_terms,
            )
            fallback["source"] = "offline_fallback"
            fallback["note"] = "All Gemini API keys expired/exhausted; using Offline SEO fallback until reset."
            return fallback
    else:
        eff_key = (ai_api_key or "").strip()
        if prov == "offline" or (preset.get("requires_key") and not eff_key):
            fallback = _build_offline_fallback_metadata(
                series_title, part_index, total_parts, niche, language, playlist_url,
                is_short=is_short, exclude_movie_names=exclude_movie_names,
                source_names=eff_source_names, blocked_terms=blocked_terms,
            )
            fallback["source"] = "offline_fallback"
            fallback["note"] = "Offline SEO template selected." if prov == "offline" else f"No API key configured for {prov}; used smart template."
            return fallback

    parts_payload = []
    if clip_path:
        parts_payload.extend(_extract_clip_multimodal_parts(Path(clip_path), ffmpeg_bin, clip_duration))

    fmt_desc = "vertical/square YouTube Short (include #Shorts)" if is_short else "standard horizontal YouTube Video (do NOT force #Shorts)"
    safe_prev = scrub_text(previous_title, blocked) if exclude_movie_names else previous_title
    safe_topic = scrub_text(series_title, blocked) if exclude_movie_names else series_title
    safe_overlay = scrub_text(overlay_text, blocked) if exclude_movie_names else overlay_text
    continuity_note = (
        f"Previous part title for continuity (do not repeat verbatim): {safe_prev}"
        if safe_prev
        else ""
    )
    topic_line = (
        (
            f"Safe Theme/Mood Hint: '{safe_topic}'. Part {part_index} of {total_parts}.\n"
            if safe_topic
            else f"Story Part {part_index} of {total_parts} (use only observed visuals & dialogue, NOT file/folder names).\n"
        )
        if exclude_movie_names
        else f"Series/Project: '{series_title}'. Part {part_index} of {total_parts}.\n"
    )
    anti_copyright = (
        "STRICT ANTI-COPYRIGHT / NO-MOVIE-NAME RULE:\n"
        "- NEVER mention ANY movie name, film title, TV/web-series name, OTT show, drama, anime/cartoon, book/novel/audiobook/manga title, author, studio/publisher, sequel/season number, character name, actor/celebrity real name, song title, or source filename anywhere in `title`, `description`, `tags`, hashtags, or `pinnedComment`.\n"
        "- Even if you recognize the film, web series, novel, characters, actors, dialogue, posters, subtitles, or watermarks from the frames or audio, DO NOT name or hint at its exact title or franchise.\n"
        "- Focus strictly on generic high-CTR scene/action/emotion hooks and broad mood/genre/topic search tags (e.g. 'plot twist', 'dramatic scene', 'suspense', 'viral shorts').\n"
        "- Populate `detectedMediaNames` with any recognized movie/web-series/novel/book/actor/character/author names found in media/context (or [] if none) so our safety filter guarantees they stay excluded.\n\n"
        if exclude_movie_names
        else ""
    )
    prompt = (
        "You are an expert YouTube Studio growth, CTR, and audience-retention strategist.\n"
        f"Analyze the context/media for {fmt_desc}.\n"
        f"{topic_line}"
        f"Preferred Niche: {niche}. Preferred Language: {language}.\n"
        f"Duration: {clip_duration:.1f}s. On-screen text badge: '{safe_overlay}'. {continuity_note}\n\n"
        f"{anti_copyright}"
        "Return strict JSON populating ALL YouTube Studio metadata fields accurately:\n"
        "1. title (<= 95 chars): High-CTR curiosity/scene hook.\n"
        "2. description (<= 1800 chars): Engaging opening hook, scene/story context, CTA, safe niche hashtags.\n"
        "3. tags: Array of 10-15 generic high-volume search keywords (no # symbols, total chars < 450).\n"
        "4. categoryId: Best numeric category ID from 24, 1, 22, 27, 20, 28, 23, 10, 17, 26, 25, 2, 15, 19.\n"
        "5. defaultLanguage: Two-letter BCP-47 code for title/description.\n"
        "6. defaultAudioLanguage: Two-letter BCP-47 code spoken in audio.\n"
        "7. pinnedComment: Engaging first-comment CTA question.\n"
        "8. containsSyntheticMedia: Boolean true ONLY if synthetic AI visuals/voice.\n"
        "9. detectedMediaNames: Array of recognized movie/show/actor names (empty [] if none)."
    )

    if prov == "gemini":
        gemini_parts = list(parts_payload) + [{"text": prompt}]
        body = {
            "contents": [{"parts": gemini_parts}],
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
                        "detectedMediaNames": {"type": "ARRAY", "items": {"type": "STRING"}},
                    },
                    "required": [
                        "title", "description", "tags", "categoryId",
                        "defaultLanguage", "defaultAudioLanguage", "pinnedComment", "containsSyntheticMedia"
                    ],
                },
                "temperature": 0.65,
            },
        }
        last_err = None
        for idx, candidate in enumerate(candidate_keys):
            endpoint = f"{eff_base.rstrip('/')}/models/{eff_model}:generateContent?key={urllib.parse.quote(candidate)}"
            req = urllib.request.Request(endpoint, data=json.dumps(body).encode("utf-8"), headers={"Content-Type": "application/json"}, method="POST")
            try:
                with urllib.request.urlopen(req, timeout=40) as resp:
                    raw_resp = json.loads(resp.read().decode("utf-8"))
                parsed = json.loads(raw_resp["candidates"][0]["content"]["parts"][0]["text"])
                normalized = normalize_youtube_metadata(
                    parsed,
                    series_title=series_title,
                    part_index=part_index,
                    total_parts=total_parts,
                    playlist_url=playlist_url,
                    is_short=is_short,
                    exclude_movie_names=exclude_movie_names,
                    source_names=eff_source_names,
                    blocked_terms=blocked_terms,
                    niche=niche,
                )
                normalized["source"] = "gemini"
                if idx > 0:
                    normalized["note"] = f"Auto-switched to Gemini key {mask_api_key(candidate)}."
                return normalized
            except urllib.error.HTTPError as http_err:
                err_txt = http_err.read().decode("utf-8", errors="ignore")
                last_err = f"HTTP {http_err.code}: {err_txt[:120]}"
                kind = classify_gemini_failure(http_err.code, err_txt)
                if kind:
                    states[candidate] = {"status": kind, "reason": last_err, "updated_at": int(time.time())}
                    if on_key_states_updated:
                        on_key_states_updated(states)
            except Exception as exc:
                last_err = str(exc)
        fallback = _build_offline_fallback_metadata(
            series_title, part_index, total_parts, niche, language, playlist_url,
            is_short=is_short, exclude_movie_names=exclude_movie_names,
            source_names=eff_source_names, blocked_terms=blocked_terms,
        )
        fallback["source"] = "offline_fallback"
        fallback["note"] = f"All Gemini keys unavailable ({last_err}); used Offline SEO fallback."
        return fallback

    try:
        parsed = _call_openai_compat(base_url=eff_base, api_key=eff_key, model=eff_model, prompt=prompt, frame_parts=parts_payload)
        normalized = normalize_youtube_metadata(
            parsed,
            series_title=series_title,
            part_index=part_index,
            total_parts=total_parts,
            playlist_url=playlist_url,
            is_short=is_short,
            exclude_movie_names=exclude_movie_names,
            source_names=eff_source_names,
            blocked_terms=blocked_terms,
            niche=niche,
        )
        normalized["source"] = prov
        return normalized
    except Exception as exc:
        fallback = _build_offline_fallback_metadata(
            series_title, part_index, total_parts, niche, language, playlist_url,
            is_short=is_short, exclude_movie_names=exclude_movie_names,
            source_names=eff_source_names, blocked_terms=blocked_terms,
        )
        fallback["source"] = "offline_fallback"
        fallback["note"] = f"{prov} unavailable ({exc}); used smart template."
        return fallback


def compute_schedule_timestamps(
    count: int,
    *,
    mode: str = "daily_slots",
    start_iso: str = "",
    interval_hours: float = 4.0,
    daily_slots: list = None,
    tz_offset_minutes: int = 0,
    max_per_day: int = 0,
    skip_weekdays: list = None,
    skip_dates: list = None,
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

    skip_wd_set = {int(w) for w in (skip_weekdays or []) if 1 <= int(w) <= 7}
    if len(skip_wd_set) >= 7:
        raise ValueError("Cannot skip all 7 weekdays — keep at least 1 active day.")
    skip_date_set = {str(d).strip() for d in (skip_dates or []) if str(d).strip()}
    cap_per_day = max(0, int(max_per_day or 0))

    def _day_is_blocked(local_day: datetime) -> bool:
        if local_day.isoweekday() in skip_wd_set:
            return True
        if local_day.strftime("%Y-%m-%d") in skip_date_set:
            return True
        return False

    results = []
    if mode in ("daily_slots", "dailySlots"):
        parsed_slots = []
        seen_slots = set()
        for slot in (daily_slots or []):
            m = re.match(r"^\s*(\d{1,2}):(\d{2})\s*$", str(slot))
            if m:
                hh, mm = int(m.group(1)), int(m.group(2))
                if 0 <= hh <= 23 and 0 <= mm <= 59 and (hh, mm) not in seen_slots:
                    seen_slots.add((hh, mm))
                    parsed_slots.append((hh, mm))
        parsed_slots.sort()
        if not parsed_slots:
            parsed_slots = [(8, 30), (13, 0), (18, 0), (21, 30)]

        start_local = start_dt_utc.astimezone(local_tz)
        day_cursor = start_local.replace(hour=0, minute=0, second=0, microsecond=0)
        checked_days = 0
        while len(results) < count and checked_days < 3650:
            checked_days += 1
            if not _day_is_blocked(day_cursor):
                placed_today = 0
                for hh, mm in parsed_slots:
                    if cap_per_day > 0 and placed_today >= cap_per_day:
                        break
                    candidate_utc = day_cursor.replace(hour=hh, minute=mm).astimezone(timezone.utc)
                    if candidate_utc >= start_dt_utc:
                        results.append(candidate_utc.strftime("%Y-%m-%dT%H:%M:%SZ"))
                        placed_today += 1
                        if len(results) >= count:
                            break
            day_cursor += timedelta(days=1)
        return results

    step = timedelta(hours=max(float(interval_hours or 4.0), 0.25))
    start_local_ref = start_dt_utc.astimezone(local_tz)
    cur_utc = start_dt_utc
    per_day_counts = {}
    safety = 0
    while len(results) < count and safety < count * 500 + 3650:
        safety += 1
        cur_local = cur_utc.astimezone(local_tz)
        day_key = cur_local.strftime("%Y-%m-%d")
        if _day_is_blocked(cur_local) or (cap_per_day > 0 and per_day_counts.get(day_key, 0) >= cap_per_day):
            next_day_local = (cur_local + timedelta(days=1)).replace(
                hour=start_local_ref.hour, minute=start_local_ref.minute, second=0, microsecond=0
            )
            day_hops = 0
            while _day_is_blocked(next_day_local) and day_hops < 3650:
                next_day_local += timedelta(days=1)
                day_hops += 1
            cur_utc = next_day_local.astimezone(timezone.utc)
            if cur_utc < start_dt_utc:
                cur_utc = start_dt_utc
            continue
        results.append(cur_utc.strftime("%Y-%m-%dT%H:%M:%SZ"))
        per_day_counts[day_key] = per_day_counts.get(day_key, 0) + 1
        cur_utc += step
    return results


def _raise_youtube_http_error(exc: urllib.error.HTTPError, context: str):
    raw_body = ""
    try:
        raw_body = exc.read().decode("utf-8", errors="replace")
    except Exception:
        raw_body = ""
    reason = ""
    api_msg = ""
    try:
        parsed = json.loads(raw_body) if raw_body.strip().startswith("{") else {}
        err_obj = parsed.get("error") or {}
        api_msg = str(err_obj.get("message") or "").strip()
        errs = err_obj.get("errors") or []
        if errs and isinstance(errs, list):
            reason = str((errs[0] or {}).get("reason") or "").strip()
    except Exception:
        pass
    low = f"{reason} {api_msg} {raw_body}".lower()
    if "uploadlimitexceeded" in low or "exceeded the number of videos" in low:
        raise RuntimeError(
            "YouTube daily upload limit reached for this channel (HTTP 400 uploadLimitExceeded). "
            "Wait up to 24h for YouTube's upload quota to reset or enable Intermediate Features in YouTube Studio."
        ) from exc
    if "invalidpublishat" in low:
        raise RuntimeError(
            f"YouTube rejected scheduled publishAt timestamp (HTTP {exc.code} invalidPublishAt): {api_msg or raw_body}"
        ) from exc
    detail = api_msg or raw_body.strip() or str(exc.reason or exc)
    tag = f" ({reason})" if reason else ""
    raise RuntimeError(f"YouTube API HTTP {exc.code}{tag} during {context}: {detail[:350]}") from exc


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
    try:
        with urllib.request.urlopen(req, timeout=20) as resp:
            res = json.loads(resp.read().decode("utf-8"))
    except urllib.error.HTTPError as exc:
        _raise_youtube_http_error(exc, "playlist creation")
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
    try:
        with urllib.request.urlopen(req, timeout=20) as resp:
            return json.loads(resp.read().decode("utf-8"))
    except urllib.error.HTTPError as exc:
        _raise_youtube_http_error(exc, "playlist item attachment")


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
    try:
        with urllib.request.urlopen(req, timeout=30) as resp:
            return 200 <= resp.status < 300
    except urllib.error.HTTPError as exc:
        _raise_youtube_http_error(exc, "thumbnail upload")


class UploadPausedError(Exception):
    """Raised cleanly when user pauses an in-flight upload job."""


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
    cancel_check=None,
    upload_url_base: str = YOUTUBE_UPLOAD_URL,
    chunk_bytes: int = 4 * 1024 * 1024,
) -> dict:
    if cancel_check and cancel_check():
        raise UploadPausedError("Upload paused by user.")
    if not file_path.exists():
        raise FileNotFoundError(f"Clip file missing: {file_path}")

    file_size = file_path.stat().st_size
    license_clean = license_type if license_type in ("youtube", "creativeCommon") else "youtube"

    if publish_mode in ("scheduled", "interval", "daily_slots", "scheduled_interval", "scheduled_daily_slots") and publish_at_iso:
        effective_pub_at = str(publish_at_iso).strip()
        if upload_url_base == YOUTUBE_UPLOAD_URL:
            try:
                parsed_pub = datetime.fromisoformat(effective_pub_at.replace("Z", "+00:00"))
                min_future = datetime.now(timezone.utc) + timedelta(minutes=2)
                if parsed_pub < min_future:
                    effective_pub_at = (datetime.now(timezone.utc) + timedelta(minutes=10)).strftime("%Y-%m-%dT%H:%M:%SZ")
            except Exception:
                pass
        status_obj = {
            "privacyStatus": "private",
            "publishAt": effective_pub_at,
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
    try:
        with urllib.request.urlopen(init_req, timeout=30) as resp:
            session_uri = resp.headers.get("Location")
    except urllib.error.HTTPError as exc:
        _raise_youtube_http_error(exc, "resumable upload init")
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
            if cancel_check and cancel_check():
                raise UploadPausedError("Upload paused by user.")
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
