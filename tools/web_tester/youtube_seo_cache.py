"""SQLite SEO & publish cache for Web Tester (survives restarts & folder switches)."""

import json
import sqlite3
import threading
import time
from pathlib import Path


class YouTubeSeoCacheStore:
    def __init__(self, db_path: Path):
        self.db_path = Path(db_path)
        self.db_path.parent.mkdir(parents=True, exist_ok=True)
        self._lock = threading.RLock()
        self._ensure_schema()

    def _connect(self) -> sqlite3.Connection:
        return sqlite3.connect(str(self.db_path), timeout=15)

    def _ensure_schema(self):
        with self._lock:
            with self._connect() as conn:
                conn.execute(
                    """
                    CREATE TABLE IF NOT EXISTS yt_seo_cache (
                        cache_key TEXT PRIMARY KEY,
                        folder_name TEXT NOT NULL,
                        clip_name TEXT NOT NULL,
                        payload_json TEXT NOT NULL,
                        has_ai_seo INTEGER NOT NULL DEFAULT 0,
                        updated_at INTEGER NOT NULL
                    )
                    """
                )
                conn.execute(
                    "CREATE INDEX IF NOT EXISTS idx_web_yt_seo_clip ON yt_seo_cache(clip_name, updated_at DESC)"
                )
                conn.commit()

    @staticmethod
    def _key(folder_name: str, clip_name: str) -> str:
        return f"{str(folder_name or '').strip()}|{str(clip_name or '').strip()}"

    def upsert_clip_seo(self, folder_name: str, clip_name: str, payload: dict, *, has_ai_seo: bool = True):
        cname = str(clip_name or "").strip()
        if not cname or not isinstance(payload, dict):
            return
        fname = str(folder_name or "").strip()
        now = int(time.time())
        key = self._key(fname, cname)
        data = {
            "title": str(payload.get("title") or ""),
            "description": str(payload.get("description") or ""),
            "tags": list(payload.get("tags") or []),
            "categoryId": str(payload.get("categoryId") or "24"),
            "defaultLanguage": str(payload.get("defaultLanguage") or ""),
            "defaultAudioLanguage": str(payload.get("defaultAudioLanguage") or ""),
            "pinnedComment": str(payload.get("pinnedComment") or ""),
            "containsSyntheticMedia": payload.get("containsSyntheticMedia"),
            "detectedMediaNames": list(payload.get("detectedMediaNames") or payload.get("blockedTerms") or []),
            "source": str(payload.get("source") or payload.get("aiSource") or "template"),
            "status": str(payload.get("status") or ("ai_ready" if has_ai_seo else "pending")),
            "videoId": str(payload.get("videoId") or payload.get("video_id") or ""),
            "studioUrl": str(payload.get("studioUrl") or payload.get("studio_url") or ""),
            "publishAt": str(payload.get("publishAt") or payload.get("publish_at") or ""),
            "thumbnailName": str(payload.get("thumbnailName") or ""),
            "thumbnailUrl": str(payload.get("thumbnailUrl") or ""),
            "publishModeOverride": str(payload.get("publishModeOverride") or "use_default"),
            "videoTypeOverride": str(payload.get("videoTypeOverride") or "use_default"),
            "has_ai_seo": bool(has_ai_seo),
            "updated_at": now,
        }
        with self._lock:
            with self._connect() as conn:
                conn.execute(
                    """
                    INSERT INTO yt_seo_cache (cache_key, folder_name, clip_name, payload_json, has_ai_seo, updated_at)
                    VALUES (?, ?, ?, ?, ?, ?)
                    ON CONFLICT(cache_key) DO UPDATE SET
                        folder_name=excluded.folder_name,
                        clip_name=excluded.clip_name,
                        payload_json=excluded.payload_json,
                        has_ai_seo=excluded.has_ai_seo,
                        updated_at=excluded.updated_at
                    """,
                    (key, fname, cname, json.dumps(data, ensure_ascii=False), 1 if has_ai_seo else 0, now),
                )
                conn.commit()

    def get_clip_seo(self, folder_name: str, clip_name: str) -> dict | None:
        cname = str(clip_name or "").strip()
        if not cname:
            return None
        fname = str(folder_name or "").strip()
        with self._lock:
            with self._connect() as conn:
                cur = conn.execute(
                    "SELECT payload_json FROM yt_seo_cache WHERE cache_key = ?",
                    (self._key(fname, cname),),
                )
                row = cur.fetchone()
                if not row:
                    cur = conn.execute(
                        "SELECT payload_json FROM yt_seo_cache WHERE clip_name = ? ORDER BY updated_at DESC LIMIT 1",
                        (cname,),
                    )
                    row = cur.fetchone()
        if not row:
            return None
        try:
            return json.loads(row[0])
        except Exception:
            return None

    def get_folder_seo_map(self, folder_name: str, clip_names=None) -> dict:
        fname = str(folder_name or "").strip()
        wanted = [str(n).strip() for n in (clip_names or ()) if str(n).strip()]
        out = {}
        with self._lock:
            with self._connect() as conn:
                if wanted:
                    placeholders = ",".join("?" for _ in wanted)
                    rows = conn.execute(
                        f"SELECT folder_name, clip_name, payload_json, updated_at FROM yt_seo_cache WHERE clip_name IN ({placeholders}) ORDER BY updated_at ASC",
                        wanted,
                    ).fetchall()
                else:
                    rows = conn.execute(
                        "SELECT folder_name, clip_name, payload_json, updated_at FROM yt_seo_cache WHERE folder_name = ? ORDER BY updated_at ASC",
                        (fname,),
                    ).fetchall()
        for row_folder, row_clip, raw_json, _ in rows:
            try:
                parsed = json.loads(raw_json)
            except Exception:
                continue
            if row_clip not in out or row_folder == fname:
                out[row_clip] = parsed
        return out

