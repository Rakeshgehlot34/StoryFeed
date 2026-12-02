# ShortsSplitter Local Web Tester

A standalone local web application to test video splitting, 9:16 Shorts conversions, crop-to-fill, blurred backgrounds, and solid letterboxing directly on your PC with instant video playback.

## Features
- **Zero Python Dependencies:** Uses standard Python library (`http.server`, `urllib`, `subprocess`). No `pip install` required.
- **Fast Local Transcoding:** Runs local FFmpeg with multi-threaded `libx264` ultrafast preset and AAC audio.
- **Per-Part & Section Overlay Controls:** Configure automatic part numbers (`Part {n}/{total}`), independently add or deny a middle-parts message (`Parts 1 ➔ Second-Last`, e.g. `To Be Continued...`) and a final-part message (`The End`), combine them (`Show Both (Top + Bottom)` vs `Replace Part Label`), or customize/hide any clip individually in Plan Review.
- **Fail-Safe Export & Session Recovery:** Async single-clip polling (`/api/process_single_start` + `/api/job/<id>`), disk resume (`/api/existing_clips`), `localStorage` session checkpoints, and an interactive failure recovery dialog (`Retry From Part K`, `Skip Part K`, `Back to Plan Review`).
- **Safe 3-Minute Shorts Margin (179.0s Default):** Defaults to a `1.0s` Shorts safety margin (`179.0s` target under the 3-minute `180s` preset) plus `-avoid_negative_ts make_zero` so MP4 edit lists and AAC encoder priming never push YouTube Shorts over `180.000s` (`3:01` Video bug).
- **Decoupled Multi-Key Gemini AI & Direct Folder / Local Video YouTube Scheduler (Step 1 & Step 7):** Separates **YouTube Channel OAuth** from the **AI Metadata Engine** (supports multi-key Gemini pools with automatic failover on expiry/quota exhaustion until explicit reset via `/api/ai/reset_keys` and Offline Smart SEO fallback, plus OpenAI, Groq, OpenRouter, Ollama local private AI, Custom OpenAI-compatible URLs, with `/api/ai/test_connection` verification). Step 7 also lets you browse any recursive server folder (`/api/outputs/folders`), pick a full local folder (`📁 Pick Local Folder`), or upload multiple local videos (`🎬 Pick Local Video(s)`) directly for YouTube scheduling (also reachable straight from Step 1) and displays exact millisecond lengths (`MM:SS.mmm`). Includes **Block Movie & Show Names (Copyright Safe)** (`youtube_metadata_guard.py`, enabled by default) to exclude film/series/actor/source filename titles from AI prompts, titles, descriptions, hashtags, tags, and playlists. Defaults to **Local Windows** (customizable **Morning `08:30`**, **Afternoon `13:00`**, **Evening `18:00`**, **Before Night `21:30`**, extra `HH:MM` slots, **Max Videos / Day**, **Active/Skip Weekdays**, and **Skip Specific Dates**) alongside `Every N Hrs`, `Public Now`, `Unlisted`, and `Draft`, exposes complete YouTube Studio metadata controls, Auto-Frame / Custom Thumbnails, Series Playlists, and streams resumable uploads with per-part failure recovery.
- **100% Matching Logic:** Uses the exact same filter graphs and split rules as the ShortsSplitter Flutter application.
- **Instant In-Browser Playback:** Built-in phone mockup with HTML5 video player and HTTP range streaming.
- **Defect-Free Guarantee:** Explicitly maps `-map 0:v` and `-map 0:a?` to guarantee no black screens or dropped video streams.

## Quick Start
Run from the repository root:
```bash
./run_web_tester.sh
```
Or directly with Python:
```bash
python3 tools/web_tester/server.py 8080
```
Then open:
```
http://localhost:8080
```


## Key Web Tester Features
- **Start / Middle / End Custom Messages (Step 3 & Step 4):** Toggleable Part 1 opening hooks, Parts 2–Second-Last messages, and Final Part closing messages with live preview and quick modal editors.
- **Persistent SQLite SEO Cache (`temp/yt_seo_cache.db`):** AI SEO responses and manual edits save automatically per folder & clip (`/api/ai/seo_cache_save`, `/api/ai/seo_cache_get`) and hydrate via `/api/existing_clips`, skipping duplicate AI calls unless `🔄 Regen AI` is clicked.
- **Pause / Resume Upload Queue (`/api/youtube/pause`):** Cleanly pauses active resumable uploads after the current chunk without marking items failed and resumes from the paused index into the existing playlist.
- **Python 3.13+ Compatible Multipart Streaming:** `server.py` streams multipart video and thumbnail uploads directly to disk using Python standard library primitives (`cgi`-free).
