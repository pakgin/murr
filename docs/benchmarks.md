# Benchmarks

Measurements behind the budgets in [ROADMAP.md, section 9](../ROADMAP.md#9-performance-budgets). From v0.5, `zig build bench -- --markdown` regenerates the tables in this file; until then they are maintained by hand.

## Method

- Machine: the author's Mac, Apple silicon, 32 GB.
- macOS memory is `phys_footprint`, the metric the `footprint` tool reports. Linux memory is `Pss` from `/proc/<pid>/smaps_rollup`.
- Memory-mapped model weights are clean file-backed pages and are not included in `phys_footprint`. Engine measurements report mapped bytes separately.
- Footprints are sampled after a 60 s settle.

## Reference: Handy idle

Measured 2026-12-18. Model not loaded; the window was in whatever state it had been left in. The Handy version was not recorded; record it on the next run.

| Process | Footprint |
| --- | --- |
| WebKit WebContent (84714) | 98 MB |
| `handy` main (84709) | 75 MB |
| WebKit WebContent (84716, probably the overlay window) | 37 MB |
| WebKit GPU | 21 MB |
| Safari AutoFill helper | 18 MB |
| WebKit Networking | 5.7 MB |
| Total for the instance | about 255 MB |
| Of which webview helpers | about 180 MB (about 70%) |

Open questions about this measurement:

- A second `handy` process appeared (PID 30087 at 57.9 MB in Activity Monitor, then PID 30128 at 78 MB under `footprint`). It shares no memory with the WebKit helpers. It may be a separate instance, or a tray-only instance without a webview; if it is a separate instance, the total is about 333 MB. Check with `ps -o pid,ppid,etime,command -p <pid>`. Since Handy 0.10 runs inference in a `--transcribe-worker` child process, it may also be that worker.
- Not yet measured: Handy with its window closed to the tray (the webview may be destroyed, which would change the 70% figure for typical use), and Handy with a model loaded.

These numbers are context for why murr avoids a webview. Any published comparison has to use the same model on the same machine, measured by the same harness.

## Native UI skeleton (`bench/uimeasure/uimeasure.m`)

Measured 2026-12-18. A throwaway program: an accessory-policy AppKit app with one status item and menu, plus one non-activating pill panel with a waveform animating at 30 fps. It has no audio, VAD, hotkey, socket or engine.

| Stage | Footprint | Change |
| --- | --- | --- |
| 0: process start, Foundation only | 1.7 MB | |
| 0b: after AppKit init | 6.9 MB | +5.2 |
| 1: run loop running | 7.8 MB | +0.9 |
| 2: status item and menu added | 13.6 MB | +5.8 |
| 3: pill visible and animating | 15.1 MB | +1.5 |
| 4: pill hidden, window kept | 14.9 MB | -0.2 |
| 5: pill destroyed | 14.5 MB | -0.4 |

What this means for the design:

- The pill costs about 0.9 MB net, and hiding versus destroying it differs by 0.4 MB, so the daemon creates it once and hides it.
- The status item and menu are the largest single cost (+5.8 MB). v0.3 measures a text title or a template image drawn in code instead of the SF Symbol.
- The skeleton is not the finished app. The UI-build budget (18 MB) is an estimate until v0.3 measures the real daemon.

## Stub binaries with transcribe.cpp

Measured 2026-12-18 on an Apple M5 with 32 GB, macOS 27.2.1, Zig 0.17.1, `zig build -Doptimize=ReleaseSmall`, from `ls -l`. `murr-engine` links transcribe.cpp v0.6.0 and ggml's CPU backend, and on macOS also its Metal backend unless `-Dmetal=false`. It only reports their versions, its devices and one ABI size.

| Target | `murr` | `murr-engine`, default families (whisper, silero_vad) | `murr-engine`, all 25 families |
| --- | --- | --- | --- |
| aarch64-macos (native) | 166,296 B | 7,150,360 B | 7,150,632 B |
| aarch64-macos (native), `-Dmetal=false` | 166,296 B | 1,094,456 B | 1,094,744 B |
| x86_64-linux-gnu.2.31 | 149,600 B | 1,875,256 B | 3,497,776 B |
| aarch64-linux-gnu.2.31 | 145,832 B | 1,860,744 B | 3,312,480 B |

Metal adds 6,055,904 bytes, of which 5,740,129 are the embedded kernel sources in the `__ggml_metallib` section. A build for `-Dtarget=aarch64-macos.15.0` is the same size as the native one.

These are not the engine's real size. The stub never calls the model loader, so on macOS the linker drops every family: all 25 families add 272 bytes. The Linux link keeps more of them. The engine's size with a loaded model is measured once the worker calls the loader.

## Metal kernel compile

Measured the same day on the same machine. When the engine registers the Metal device, ggml compiles the 37 embedded kernel libraries in parallel and logs how long that took.

| Run | Kernel compile | Engine start to exit |
| --- | --- | --- |
| First run of a new engine build | 4.45 to 4.96 s | 5.46 s |
| Every later run | 13 to 17 ms | 0.05 s |

The first-run range covers four builds: Debug for the native target, and ReleaseSmall for the native target and for `aarch64-macos.15.0` with Xcode's SDK and with Command Line Tools' SDK. The start-to-exit times are the native ReleaseSmall build's. macOS caches compiled shaders per binary: a copy of a binary that has already run hits the cache under another path or name, and a rebuilt binary misses it.

## To be measured

| Milestone | Measurement |
| --- | --- |
| v0.1 | Engine binary size; loaded engine footprint excluding mapped weights; spawn-to-loaded time (warm page cache, cold page cache, first-ever Metal shader compile); transcription latency for the fixture clips on Metal and CPU |
| v0.2 | Headless daemon idle footprint and wakeups; daemon binary size; `murr status` round trip; press-to-mic latency; release-to-inject latency, warm and with no worker running |
| v0.3 | UI-build idle footprint; status item cost with a text title or a drawn template image |
| v0.6 | WER, latency and loaded footprint for each catalog model, used to pick the default |
| v0.8 | The v0.2 set on Linux (X11 and sway) |
