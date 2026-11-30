# ShortsSplitter Local Web Tester

A standalone local web application to test video splitting, 9:16 Shorts conversions, crop-to-fill, blurred backgrounds, and solid letterboxing directly on your PC with instant video playback.

## Features
- **Zero Python Dependencies:** Uses standard Python library (`http.server`, `urllib`, `subprocess`). No `pip install` required.
- **Fast Local Transcoding:** Runs local FFmpeg with multi-threaded `libx264` ultrafast preset and AAC audio.
- **Per-Part & Section Overlay Controls:** Configure automatic part numbers (`Part {n}/{total}`), independently add or deny a middle-parts message (`Parts 1 ➔ Second-Last`, e.g. `To Be Continued...`) and a final-part message (`The End`), combine them (`Show Both (Top + Bottom)` vs `Replace Part Label`), or customize/hide any clip individually in Plan Review.
- **Fail-Safe Export & Session Recovery:** Async single-clip polling (`/api/process_single_start` + `/api/job/<id>`), disk resume (`/api/existing_clips`), `localStorage` session checkpoints, and an interactive failure recovery dialog (`Retry From Part K`, `Skip Part K`, `Back to Plan Review`).
- **Gemini AI Metadata & Scheduled YouTube Studio Publisher (Step 7):** Connects via PKCE Google OAuth 2.0, analyzes keyframes and speech audio with Gemini AI (plus offline SEO fallback and per-clip **Regen AI**), detects or switches between `YouTube Short` (`#Shorts`) and `Standard Video`, exposes full Studio API controls (`Every N Hrs`, `Daily Slots`, `Public Now`, `Unlisted`, `Draft`, Title & Audio languages, License, Recording Date, COPPA Kids, Altered/AI Synthetic Content, Paid Promotion, Embeddable, Public Stats, Notify Subscribers, Auto-Frame / Custom Thumbnails, and Pinned Comment hooks), links Series Playlists, offers direct publish access for already-saved disk clips from Step 1 / Step 4, and streams resumable uploads with per-part failure recovery.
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

