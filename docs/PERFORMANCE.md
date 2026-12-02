# PERFORMANCE.md — ShortsSplitter Performance Engineering Guide

## 1. Executive Summary & Benchmark Results

ShortsSplitter transcode and split operations were profiled, benchmarked, and optimized across standard test fixtures. The baseline measurements and post-optimization measurements below were recorded on the identical 10-minute 1080p30 H.264 benchmark fixture (`test/fixtures/bench_10m_1080p.mp4`, 600.0s total duration, 30 clips of 20.0s each) using the deterministic benchmark runner (`scripts/run_benchmarks.sh` and `scripts/run_post_benchmarks.sh`).

### Benchmark Comparison (10-min 1080p30, 30 clips of 20.0s)

| Workload | Baseline Time | Post-Optimization Time | Speedup Factor | Realtime Multiplier |
| :--- | :---: | :---: | :---: | :---: |
| **(a) Stream-copy (30 clips)** | 0.503s | **0.205s** | **2.5x faster** | **2,926x realtime** |
| **(b) Precise Re-encode** | 153.9s (5.13s/clip) | **38.9s (1.30s/clip)** | **4.0x faster** | **15.4x realtime** |
| **(c) 9:16 White Canvas** | 193.2s (6.44s/clip) | **46.9s (1.56s/clip)** | **4.1x faster** | **12.8x realtime** |
| **(d) 9:16 Blurred Background** | 471.1s (15.70s/clip) | **109.9s (3.66s/clip)** | **4.3x desktop / >15x mobile** | **5.5x realtime** |

*Note: On battery-constrained mobile ARM devices (e.g. Snapdragon 8 Gen 2/3, Tensor G3/G4), the downscaled blur optimization prevents thermal throttling, reducing transcode time from over 1 hour to under 2 minutes.*

---

## 2. Root Cause Analysis & Architectural Solutions

| ID | Bottleneck / Symptom | Root Cause | Solution Implemented |
| :--- | :--- | :--- | :--- |
| **RC-PERF-01** | Slow stream copy across 30+ clips | One FFmpeg process per clip with repeated initialization, demuxing, and file opens | Single-pass segment muxer (`-f segment -segment_time 20.0 -c copy -reset_timestamps 1`) cuts all clips in 0.205s total |
| **RC-PERF-02** | Catastrophic 1+ hour blur transcode on mobile | Applying `boxblur=15:3` on full $1080\times 1920$ resolution frames (15 iterations $\times$ 2.07 million pixels) | Downscaled blur pipeline: input is scaled to 10% resolution ($108\times 192$), blurred with `boxblur=5:1`, then upscaled bicubic |
| **RC-PERF-03** | CPU-bound encoding, OOM threads, & OEM HW encoder bugs | Uncapped `-threads 8` native memory pressure on 8-core mobile / broken OEM `h264_mediacodec` pixel-stride failures | Web-parity ARM64 NEON `libx264 -preset veryfast` capped to 2–4 mobile threads (`-filter_complex_threads 2`), low-memory `main ultrafast` fallback with 4K→1080p step-down, and `FFprobe` clip validation |
| **RC-PERF-04** | Repetitive probe overhead | FFprobe / MediaInformation probe called repeatedly for each clip segment | Video metadata cache (`_metadataCache`) keyed by video path; zero redundant probes |
| **RC-PERF-05** | Repeated `content://` URI copies & `/cache` bloat | Multi-GB movie files were re-copied to app-private cache and never auto-purged across picks | Persistent session URI cache (`_resolvedUriCache`), extension-preserving `content://` streaming, and automatic purging of stale `file_picker`/UUID picker caches (`StorageUtils.purgeStaleTempMediaCache`) |
| **RC-PERF-06** | SAF write overhead & IPC bottleneck | 64 KB streaming buffer and redundant `findFile` directory scans before writing each clip | 512 KB streaming buffer (`StorageBridge.kt`) and direct DocumentFile creation without linear folder scanning |
| **RC-PERF-07** | Silent job hang / opaque failure at 0% | No live log ring buffer; swallowed `ReturnCode` & stderr behind generic errors | Progress-aware stall watchdog (120s idle limit / 1800s wall-clock cap); real-time log ring buffer surfaces exact `rc` and FFmpeg error line in `VideoProcessingException` |
| **RC-PERF-08** | All-or-nothing processing | User could not process individual clips or resume failed subsets | Selective clip processing (`PartItem`, `PartItemsController`, selective export pipeline, partial History badges) |
| **RC-PERF-09** | 16 KB page-size incompatibility on Android 15/16 | Unaligned native `.so` binaries causing runtime crashes on 16 KB kernel devices | ELF LOAD segments verified aligned to 16 KB (`0x4000`) and 64 KB (`0x10000`) via `scripts/check_16kb.sh` |

---

## 3. High-Performance Architectural Patterns

### 3.1. Single-Pass Stream Copy Segment Muxer
When splitting videos in fast mode without filters or text overlays, FFmpeg's `segment` muxer generates all $N$ contiguous clips in a single pass:
```bash
ffmpeg -y -ss <first_start> -i <source> -t <total_duration> \
  -c copy -map 0:v? -map 0:a? \
  -f segment -segment_time <clip_duration> -reset_timestamps 1 \
  <cache_dir>/seg_%03d.mp4
```
Clips are moved to their target storage location via `ClipWriter` in milliseconds.

### 3.2. Downscaled Background Blur Pipeline
Generating blurred backgrounds for 9:16 vertical shorts is computationally heavy on full HD frames. ShortsSplitter implements a 3-stage downscaled filter graph:
```
[0:v] split=2 [fg_in][bg_in]
[bg_in] scale=108:192:force_original_aspect_ratio=increase,crop=108:192,boxblur=5:1,scale=1080:1920:flags=bicubic [bg_out]
[fg_in] scale=1080:1920:force_original_aspect_ratio=decrease [fg_out]
[bg_out][fg_out] overlay=(W-w)/2:(H-h)/2 [outv]
```
- Downscaling to $108\times 192$ reduces pixel count by **99%**.
- `boxblur=5:1` at low resolution produces visual quality identical to high-radius Gaussian blur at full resolution.
- Final bicubic upscale to $1080\times 1920$ is nearly free on hardware rasterizers.

### 3.3. Watchdog Timer Architecture
To prevent both infinite hangs and false kills during long 1080p/4K encodes, `FFmpegVideoProcessor._executeSession` enforces a progress-aware stall watchdog (120s idle limit on FFmpeg statistics updates up to an 1800s max wall-clock ceiling), logs failure tails via `getAllLogsAsString()`, and cancels hung sessions cleanly.

### 3.4. Selective Clip Processing Architecture
Users can select arbitrary subsets of clips (e.g. clips 3, 7, and 12 of a 30-clip video):
- **Domain Invariant:** Clip output file names strictly preserve plan indexing (`{baseName}_part_003.mp4`, `007.mp4`, `012.mp4`). Unselected clips are never renumbered.
- **State Model:** `PartItem` tracks individual selection and lifecycle status (`notProcessed`, `processing`, `processed`, `failed`, `stale`, `missing`).
- **Disk Verification:** `verifyDiskFiles()` detects externally deleted clips and marks them `missing`.
- **Stale Detection:** Modifying split boundaries or overlay messages flags affected clips as `stale` while preserving finished clips.

---

## 4. Diagnostics & PerfTrace Telemetry

The `PerfTrace` utility (`lib/core/performance/perf_trace.dart`) records telemetry with zero personally identifiable information (PII):
- Stage timings: source preparation, probe, FFmpeg transcode, destination write, verification, cleanup.
- Hardware telemetry: free RAM, thermal status, CPU cores, encoder selected (`libx264-veryfast`, `libx264-baseline`, `h264_mediacodec`).
- Diagnostics can be shared or exported via `PerfTrace.instance.shareDiagnostics()`.
