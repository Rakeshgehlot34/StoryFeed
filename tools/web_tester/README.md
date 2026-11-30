# ShortsSplitter Local Web Tester

A standalone local web application to test video splitting, 9:16 Shorts conversions, crop-to-fill, blurred backgrounds, and solid letterboxing directly on your PC with instant video playback.

## Features
- **Zero Python Dependencies:** Uses standard Python library (`http.server`, `urllib`, `subprocess`). No `pip install` required.
- **Fast Local Transcoding:** Runs local FFmpeg with multi-threaded `libx264` ultrafast preset and AAC audio.
- **Per-Part & Section Overlay Controls:** Configure automatic part numbers (`Part {n}/{total}`), independently add or deny a middle-parts message (`Parts 1 ➔ Second-Last`, e.g. `To Be Continued...`) and a final-part message (`The End`), combine them (`Show Both (Top + Bottom)` vs `Replace Part Label`), or customize/hide any clip individually in Plan Review.
- **Fail-Safe Export & Session Recovery:** Async single-clip polling (`/api/process_single_start` + `/api/job/<id>`), disk resume (`/api/existing_clips`), `localStorage` session checkpoints, and an interactive failure recovery dialog (`Retry From Part K`, `Skip Part K`, `Back to Plan Review`).
- **Decoupled AI Metadata & Local-Time Scheduled YouTube Studio Publisher (Step 7):** Separates **YouTube Channel OAuth** from the **AI Metadata Engine** (supports Google Gemini on any separate account, OpenAI, Groq, OpenRouter, Ollama local private AI, Custom OpenAI-compatible URLs, or Offline Smart SEO, with `/api/ai/test_connection` verification). Defaults to **Local Windows** (customizable **Morning `08:30`**, **Afternoon `13:00`**, **Evening `18:00`**, **Before Night `21:30`**, extra `HH:MM` slots, **Max Videos / Day**, **Active/Skip Weekdays**, and **Skip Specific Dates**) alongside `Every N Hrs`, `Public Now`, `Unlisted`, and `Draft`, exposes complete YouTube Studio metadata controls, Auto-Frame / Custom Thumbnails, Series Playlists, and streams resumable uploads with per-part failure recovery.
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

