# murr roadmap

Status: draft, revised 2026-12-20.

murr is a local speech-to-text dictation tool for macOS and Linux, written in Zig. You hold a hotkey, speak, and the text is pasted into the focused app; audio never leaves the machine. It follows the workflow of [Handy](https://github.com/cjpais/Handy) and uses the same inference library, [transcribe.cpp](https://github.com/handy-computer/transcribe.cpp). The design target is idle cost: the resident process holds no model and no inference runtime and wakes only on input, while the model runs in a worker process that exits when idle.

Measurements behind the numbers in this document are in [docs/benchmarks.md](docs/benchmarks.md).

## Contents

1. [Goals and non-goals](#1-goals-and-non-goals)
2. [Decisions](#2-decisions)
3. [Architecture](#3-architecture)
4. [Daemon and engine internals](#4-daemon-and-engine-internals)
5. [Security and privacy](#5-security-and-privacy)
6. [Repository layout](#6-repository-layout)
7. [Build](#7-build)
8. [Packaging and distribution](#8-packaging-and-distribution)
9. [Performance budgets](#9-performance-budgets)
10. [Testing](#10-testing)
11. [Versioning](#11-versioning)
12. [Milestones](#12-milestones)
13. [Risks and open questions](#13-risks-and-open-questions)
14. [Name](#14-name)
15. [Credits](#15-credits)

## 1. Goals and non-goals

Goals for 1.0:

1. Near-zero idle cost. The daemon links no inference code, runs no repeating timers while idle, and stays within the budgets in [section 9](#9-performance-budgets), which CI enforces.
2. The core Handy workflow: hold or toggle a hotkey, speak, get pasted text. Also history, custom words, post-processing through a command or a built-in LLM client, and Whisper's translate-to-English task.
3. Unix-style control. One binary is both daemon and CLI, and every action in the menu is also a socket command.
4. macOS (Apple silicon, 15.0 or later) and Linux (X11, wlroots compositors, GNOME and KDE on Wayland). Inference runs on the GPU where there is one, through Metal on macOS and Vulkan on Linux, and falls back to the CPU.
5. One plain TOML config file, plus a few menu toggles stored separately so the file is never rewritten by the program.

Out of scope before 1.0:

- A settings window. The menu bar menu and the config file cover settings.
- Windows. Platform code sits behind interfaces, so adding Windows means adding a `platform/windows/` directory.
- Live partial text while speaking. transcribe.cpp has a streaming API (`transcribe_stream_*`), so this stays possible later.
- CUDA and ROCm. Linux GPUs are used through Vulkan.
- Vulkan on macOS. macOS uses Metal.
- An overlay pill on Linux.
- Intel Macs, although transcribe.cpp publishes an x86_64 macOS bundle.
- Patching or rebuilding transcribe.cpp or ggml. murr uses upstream's prebuilt libraries as released ([7.3](#73-engine-libraries)).
- Telemetry, update checks, accounts. The only network traffic is model downloads and, when configured, the LLM post-processing request.

## 2. Decisions

| Area | Decision | Reason |
| --- | --- | --- |
| Engine library | transcribe.cpp 0.6.x (MIT), GGUF models | One C API covers Whisper, Parakeet, Moonshine, Silero VAD and 21 other families on ggml. Weights are memory-mapped on CPU and Metal. It is Handy's engine, so models and behavior match. |
| Process model | Inference in a separate `murr-engine` worker | The daemon never links ggml. Unloading means the worker exits, which returns all of its memory. A crash or GPU hang in the engine does not take the daemon down, and the worker needs no OS permissions. |
| Engine libraries | Upstream's prebuilt `transcribe-native` bundles, pinned by tag and hash in `build.zig.zon`; murr compiles no C++ | Every backend and family upstream ships, including Vulkan, without mirroring its CMake build. The cost is shipping shared libraries we did not build, with upstream's build flags ([7.3](#73-engine-libraries)). |
| Engine families | Every family in the bundle loads; the catalog lists only the tested models | The bundle carries all 25 families. Any `.gguf` loads through `model.id`, and a model joins the catalog only with golden tests and benchmarks ([4.5](#45-models)). |
| GPU backends | Metal on macOS, Vulkan on Linux, CPU fallback on both | Both come in the bundles. `engine.backend = "auto"` picks the GPU when one exists ([4.4](#44-engine-worker-and-protocol)). |
| Build | `build.zig` builds the Zig code and links the bundle for the target; CI builds and tests each target on its own runner | One toolchain for our code, and no C++ toolchain, CMake or Vulkan SDK for contributors or CI. |
| Zig | 0.17.1, pinned | Latest stable release (2026-11-02). fx pins the same version. |
| macOS floor | 15.0, arm64 only | Zig 0.17.1's standard library supports macOS 15.0 to 27.0 (`lib/std/Target.zig`). |
| macOS UI code | About 400 lines of Objective-C behind a C API | Zig 0.17.1 compiles `.m` files with `-fobjc-arc` and links AppKit (tested). Plain AppKit code is easier to review than runtime `objc_msgSend` calls from Zig. |
| Default macOS hotkey | Ctrl+Option+Space, hold-or-toggle, Carbon `RegisterEventHotKey` | No Input Monitoring prompt, and it keeps working while Secure Event Input is on. macOS 15 rejects Carbon hotkeys whose only modifiers are Option or Shift. |
| Linux D-Bus | Small pure-Zig client | Needed for the tray and the portals. Avoids a libdbus dependency in the tarball. |
| Linux UI | StatusNotifierItem tray and `status --follow` | Handy turns its Linux overlay off by default because of focus bugs. |
| Config | TOML via sam701/zig-toml, plus a machine-written overrides file | TOML is familiar to users; the overrides file keeps menu toggles out of the user's commented file. |
| History | JSONL file | Append-only, greppable, and needs no SQLite. |
| Distribution | macOS: signed and notarized `.app` through a Homebrew cask. Linux: tarball and Nix flake. | Signing keeps permission grants across updates; Homebrew requires it for casks. |
| License | MIT | Same as Handy and transcribe.cpp. |

## 3. Architecture

### 3.1 Processes

```
        hotkey · menu · CLI
                │
┌───────────────▼────────────────┐   framed binary    ┌──────────────────────────┐
│ murr daemon (long-running)     │◄──────────────────►│ murr-engine (worker)     │
│ loop, session, trigger         │   socketpair       │ libtranscribe + ggml     │
│ audio capture, inject, ui      │                    │ (upstream bundle)        │
│                                │                    │ VAD + STT, one model     │
│ ipc server, config, history    │                    │ no permissions, no net   │
└──────┬─────────────────┬───────┘                    └──────────────────────────┘
       │ unix socket     │ spawn, short-lived
  murr <command>      murr _llm · murr model pull · user post_process commands
```

| Process | Lifetime | Owns |
| --- | --- | --- |
| `murr daemon` (on macOS, the app itself) | Login to logout | OS permissions, audio capture, hotkeys, UI, the socket, config, history. Links no inference code. |
| `murr-engine` | From the first recording until `engine.idle_secs` after the last job | The model, the VAD model, all ggml, Metal and Vulkan state. Receives PCM, returns text. |
| Helpers: `murr _llm`, `murr model pull`, user commands | One request | Network and TLS state, user scripts. Keeps HTTP code paths out of the daemon's resident memory between uses. |
| CLI clients: `murr toggle`, `murr status`, and so on | One request | Nothing. Connect, send, print, exit. |

The daemon and the engine are separate executables rather than one binary with an `engine` subcommand. That way the daemon contains no C++ runtime, no ggml static initializers and no embedded Metal library, so its binary and idle footprint stay small. Only `murr-engine` loads the transcribe.cpp and ggml shared libraries. On macOS both executables and those libraries are signed Mach-O files inside the app bundle.

### 3.2 Comparison with Handy

Handy 0.10.3 (2026-12-07) is the reference design. Rows marked "same" follow Handy directly; the others differ for the reason given.

| Concern | Handy 0.10 | murr | Why |
| --- | --- | --- | --- |
| Shell | Tauri v2, web frontend in a WebKit webview | AppKit status item and Core Graphics panel on macOS, SNI tray on Linux, no web content | The webview helpers are most of Handy's idle memory ([benchmarks](docs/benchmarks.md)). |
| Settings | Settings window | TOML file and menu toggles | Scope. |
| Audio capture | `handy-recorder` on a cpal fork, `rubato` resampling | AudioQueue delivering 16 kHz mono float on macOS; PulseAudio simple API on Linux | The OS converts the format, so there is no resampler in our code. |
| VAD | Silero VAD v6.2 GGUF through transcribe.cpp | Same, inside the worker | Same. |
| Inference | transcribe.cpp in a supervised child process with CPU fallback | `murr-engine`, same structure | Same, plus the worker exits on idle unload. |
| Model unload | Never, immediately, 2, 5 (default), 10 or 15 minutes, 1 hour | `engine.idle_secs`, default 300 | Same default. |
| Activation | Toggle, push-to-talk, hold-or-toggle (300 ms) | Same three modes and threshold | Same. |
| Shortcuts | `handy-keys` on macOS and Windows, Tauri plugin on Linux, Carbon fallback under Secure Input | Carbon by default on macOS, listen-only event tap for modifier-only keys; portal, X11, evdev or compositor binds on Linux | Carbon needs no permission prompt. |
| Text output | Clipboard plus `enigo` keystroke; on Linux, shells out to wtype, dotool, ydotool or xdotool; "Reliable Paste" waits for the clipboard read | Native protocols per platform, no external tools by default; same read-detection idea | Native calls need no extra packages and report precise errors. |
| Remote control | Single-instance plugin forwards CLI flags; SIGUSR2 toggles | Unix socket, newline-delimited JSON | Supports replies, status streams and scripting. |
| Post-processing | Built-in LLM providers, Apple Intelligence, a transcription hook executable | Command steps and a built-in OpenAI- and Anthropic-format client | No Apple Intelligence before 1.0. |
| History | SQLite plus WAV files | JSONL, audio optional | No SQLite dependency. |
| Models | 88-entry catalog of GGUFs from huggingface.co/handy-computer | Small curated subset of the same GGUFs, pinned revisions and SHA-256; any other GGUF loads by path | Only models with golden tests and benchmarks are listed. |

### 3.3 One dictation, end to end

1. The user holds Ctrl+Option+Space. Carbon delivers `kEventHotKeyPressed` on the main thread, and `trigger` emits `press`.
2. `session` moves from idle to recording. It opens the microphone, plays the start cue, shows the pill, registers Escape as a temporary cancel hotkey, creates a job and asks `supervisor` for an engine. If no worker is running, the supervisor spawns `murr-engine` and sends `load`, which overlaps with the user speaking.
3. The audio thread writes 16 kHz float frames into a lock-free ring and wakes the loop about every 20 ms. The loop drains the ring, keeps a 16-bit copy of the utterance, computes RMS for the pill and forwards the frames to the worker. The worker reads frames while its model is still loading, so nothing waits on the load.
4. The worker feeds each frame to the streaming VAD (`transcribe_vad_stream_feed`) and buffers it.
5. The user releases the key after holding it for more than 300 ms, so `trigger` emits `stop`. `session` closes the microphone and sends `end`.
6. The worker runs the VAD over the whole recording, keeps only speech segments with 200 ms of padding, and returns `no_speech` if there are none. Otherwise it calls `transcribe_run` with the language, task and vocabulary, and returns `result`.
7. `textproc` applies replacements and the trailing space, then the post-processing steps if this job asked for them.
8. `inject` pastes the text ([4.6](#46-text-output)), `history` appends a record, the stop cue plays, the pill hides and status subscribers receive `idle`.
9. `supervisor` arms a one-shot idle timer. After `engine.idle_secs` with no job, it sends `shutdown` and the worker exits.

## 4. Daemon and engine internals

### 4.1 Event loop and threads

All daemon state lives on one thread, the core, which handles events one at a time and needs no locks. Other threads only move bytes and wake the core.

| Thread | Runs | Talks to the core through |
| --- | --- | --- |
| Main (core) | Run loop, session and engine state machines, IPC, hotkeys, UI, injection, engine socket I/O, child processes | It is the core. |
| Audio | AudioQueue callback (macOS) or `pa_simple_read` loop (Linux). Copies samples into the ring; never allocates or locks. | SPSC ring and `loop.wake()` |

`loop.zig` defines the run-loop interface; each platform implements it:

```zig
pub const Loop = struct {
    /// Installs the signal handlers, so one Loop exists at a time.
    pub fn init(self: *Loop, handlers: Handlers) !void;
    pub fn deinit(self: *Loop) void;
    pub fn addFd(self: *Loop, fd: posix.fd_t, events: Events, ctx: *anyopaque, cb: FdCallback) !FdHandle;
    pub fn removeFd(self: *Loop, h: FdHandle) void;
    /// One-shot only. There are no repeating timers in the daemon.
    pub fn addTimer(self: *Loop, after_ms: u32, ctx: *anyopaque, cb: TimerCallback) !TimerHandle;
    pub fn cancelTimer(self: *Loop, h: TimerHandle) void;
    /// Thread-safe and async-signal-safe. `handlers.on_wake` runs on the core.
    pub fn wake(self: *Loop) void;
    /// Until a callback calls `stop`.
    pub fn run(self: *Loop) !void;
    pub fn stop(self: *Loop) void;
};
```

`Handlers` holds `on_wake` and `on_signal`, which run on the core. Each fd and timer takes a slot in a fixed table, and a handle names a slot and its generation, so removing or cancelling through a stale handle, such as that of a timer that already fired, does nothing.

- macOS: `CFRunLoop` on the main thread, file descriptors through `CFFileDescriptor`, and timers through one-shot `CFRunLoopTimer`, all in the common modes so they keep firing while a menu is open. `wake` writes to the signal self-pipe below, which the loop reads through a `CFFileDescriptor` like any other fd. `CFRunLoopSourceSignal` and `CFRunLoopWakeUp` would be the direct route, but both lock a pthread mutex, which a signal handler can't do and the audio callback must not ([RULES.md](RULES.md) R2.3). It must be the main thread's run loop because AppKit, Carbon hotkeys and event taps deliver there.
- Linux: `poll(2)` over all file descriptors, one `timerfd` reprogrammed to the earliest deadline, and an `eventfd` for wake.
- Signals go through a self-pipe on both platforms. The handler only sets the signal's bit and writes a byte. SIGHUP reloads config, SIGTERM and SIGINT shut down in order (cancel the recording, stop the worker, remove the socket), SIGCHLD reaps helpers, and SIGPIPE is ignored. v0.1 catches SIGINT and SIGTERM for `once` and `transcribe`; the daemon adds the rest in v0.2.
- The only periodic work is the pill redraw (30 Hz) and the status level stream (10 Hz). Both run only while recording.

Zig 0.16 made all I/O take an explicit `std.Io`. The daemon creates one `std.Io.Threaded` at startup and passes it to modules for file and socket operations. Readiness is handled by our loop because it has to integrate with `CFRunLoop`.

### 4.2 State machines

There are three state machines, kept separate so each can be tested alone.

The recorder (`session.zig`) has two states:

| State | Event | Action | Next |
| --- | --- | --- | --- |
| idle | `start` (hotkey, IPC, pill) | Open mic, start cue, show pill, register Escape, create job, `supervisor.ensure()` | recording |
| recording | `stop` (release, toggle, IPC, pill check, `audio.max_record_secs`) | Close mic, send `end` for the job | idle |
| recording | `cancel` (Escape, IPC, pill X) | Close mic, cancel the job, cancel cue | idle |
| recording | `device_lost` | Close mic, send `end` (transcribe what was captured), error cue | idle |
| idle | `stop` or `cancel` | None; IPC reply `not_recording` | idle |

Jobs move through `queued → transcribing → post_processing → injecting → done`, or end as `failed` or `cancelled`. A new recording can start while the previous job is still transcribing. Jobs finish in the order they were created, and injection is serialized. At most two jobs can be unfinished; a third `start` is refused with an error cue.

The engine supervisor (`supervisor.zig`):

```
absent ─ensure─► spawning ─hello─► loading ─loaded─► ready ◄──► busy
   ▲                                                   │
   └──────── exit ◄── stopping ◄── idle timer / model change / quit
crashed ─► backoff (0.5 s, 1 s, 2 s, ... max 30 s) ─► absent
```

- The idle timer is armed when the worker is ready with no jobs and cancelled when a job arrives.
- A model or backend change waits for the current job, stops the worker, and loads the new model on the next job.
- Watchdog: each job has a deadline of 10 s plus twice its audio length. On expiry the supervisor kills the worker, respawns it, and retries the job once from the daemon's 16-bit copy.
- After two crashes within 60 s on a GPU backend (Metal or Vulkan), or one failed `load` there, the next spawn uses `--backend cpu` and status reports `degraded`. A CPU spawn never registers a GPU backend, so a broken driver's code never runs and can't crash the fallback ([4.4](#44-engine-worker-and-protocol)). Handy added the same fallback in PR #2208.

The trigger (`trigger.zig`) is a pure function of mode, key events and timestamps, tested with a fake clock:

- `hold`: press starts, release stops.
- `toggle`: each press toggles, release is ignored.
- `hold_or_toggle` (default): press starts. On release, if the key was held at least `hold_threshold_ms` (300), recording stops; otherwise it continues until the next press.
- Repeated presses while the key is down are ignored. On X11 the daemon calls `XkbSetDetectableAutoRepeat` so auto-repeat does not produce fake releases (Handy #1539).

### 4.3 Audio capture

```zig
pub const Capture = struct {
    pub fn open(self: *Capture, device: ?[]const u8, ring: *Ring, loop: *Loop) !void;
    pub fn close(self: *Capture) void;
    pub fn listDevices(gpa: Allocator) ![]Device;
};
```

All backends deliver 16 kHz mono `f32`.

- macOS: `AudioQueueNewInput` with 16 kHz mono packed Float32. AudioQueue accepts this format and converts from the device rate (checked locally; conversion quality is checked against a reference resampler in v0.1). Three buffers of 20 ms. The device is selected by UID through `kAudioQueueProperty_CurrentDevice`. A property listener on the default input device raises `device_lost`.
- Linux: the PulseAudio simple API (`pa_simple_new` with `PA_STREAM_RECORD`, `PA_SAMPLE_FLOAT32LE`, 16000 Hz, 1 channel) on a reader thread. It runs on PipeWire through pipewire-pulse. `libpulse-simple.so.0` is loaded with `dlopen`.
- `file:<path>`: reads a WAV and plays it into the ring in real time or as fast as possible. Tests, benchmarks and `murr transcribe` use it.

The ring is single-producer, single-consumer, lock-free, with a capacity of 32768 samples (2 s). Overflow drops the oldest samples and increments a counter shown in `status`. The utterance copy is 16-bit and grows in 1 s chunks up to `audio.max_record_secs` (default 300, at most 9.6 MB). It is freed when the job finishes.

`audio.mic` is `on_demand` by default: the microphone is open only while recording, so the macOS recording indicator shows only then and idle has no audio wakeups. `always_on` keeps the stream open with a 500 ms pre-roll so the first syllable is never clipped, at the cost of constant wakeups. v0.1 measures mic-open latency for `on_demand`.

The start cue plays while the microphone opens. Samples captured during the cue's known duration are zeroed so the cue never reaches the VAD.

### 4.4 Engine worker and protocol

`murr-engine` is a Zig program linked against `libtranscribe` from the bundle ([7.3](#73-engine-libraries)). It calls only the transcribe.cpp C API, never ggml directly. It has two threads: a reader that decodes frames from fd 3 and sets an atomic cancel flag on `cancel`, and a compute thread that runs VAD and transcription. `transcribe_set_abort_callback` reads the cancel flag.

The daemon starts it with `posix_spawn`, passing one end of `socketpair(AF_UNIX, SOCK_STREAM)` as fd 3, stdin from `/dev/null`, and stderr into the daemon log with an `[engine]` prefix:

```
murr-engine --fd 3 --backend auto|metal|vulkan|cpu --threads N
```

`--backend` sets the allowed-backend mask passed to `transcribe_init_backends_ex`. A backend outside the mask is never registered: its module is never opened and its driver code never runs.

| `--backend` | Mask | Device used |
| --- | --- | --- |
| `auto` (default) | All | The first GPU device registered (Metal on macOS, Vulkan on Linux), otherwise the CPU |
| `metal` | Metal and CPU | Metal; macOS only |
| `vulkan` | Vulkan and CPU | Vulkan; Linux only |
| `cpu` | CPU | The CPU. The supervisor's fallback spawn uses it. |

On Linux, `auto` uses Vulkan whenever a Vulkan GPU, integrated or discrete, is present. ggml-vulkan never uses CPU-type Vulkan devices such as llvmpipe. Without `libvulkan.so.1` or a GPU driver, the Vulkan module fails to load or finds no device, and the engine runs on the CPU and says so in `loaded`.

Each frame is a little-endian `u32` length, a `u8` type, and a payload of at most 1 MiB. Payloads are fixed structs and length-prefixed strings encoded by `proto/engine.zig`; there is no JSON on this path. Both binaries ship together, so a protocol version mismatch means a broken install: the daemon logs it and refuses to use the worker.

| Direction | Message | Fields |
| --- | --- | --- |
| daemon → engine | `hello` | `proto: u16` |
| | `load` | `model_path`, `vad_model_path`, `backend`, `n_threads` |
| | `begin` | `job_id: u32`, `language` (`auto` or ISO 639-1), `task` (`transcribe`/`translate`), `vocabulary: []str`, `prompt`, `vad {threshold, pad_ms}` |
| | `audio` | `job_id`, `samples: []f32` |
| | `end`, `cancel` | `job_id` |
| | `shutdown` | none |
| engine → daemon | `hello` | `proto`, `transcribe_version`, `transcribe_commit` |
| | `loaded` | `arch`, `variant`, `backend`, `device` (for example "Apple M1" or the Vulkan GPU's name), capability bits (translate, vocabulary, languages), `load_ms` |
| | `vad` | `job_id`, `speech_start` or `speech_end`, `at_ms` |
| | `result` | `job_id`, `text`, `detected_language`, `audio_ms`, `speech_ms`, timings (`vad_ms`, `stt_ms`, `total_ms`) |
| | `no_speech` | `job_id` |
| | `error` | `job_id` (0 if none), `code`, `message` |

The engine maps messages to the transcribe.cpp C API like this:

- Startup: `transcribe_log_set` with a callback that filters by level and writes to stderr, then `transcribe_init_backends_ex` with the mask from `--backend` and a NULL `artifact_dir`, so backend modules are found next to `libtranscribe` and nowhere else. The device is chosen with `transcribe_device_count`, `transcribe_device_get` and `transcribe_device_get_info`.
- `load`: `transcribe_model_load_params_init` and `transcribe_model_load_file` for the STT model and the VAD model, then `transcribe_session_init`, `transcribe_vad_session_init`, and `transcribe_model_get_capabilities`. If the STT model's `transcribe_model_roles` lacks `TRANSCRIBE_ROLE_ASR`, as a diarization or turn-detection model's does, `load` fails with an error that names its family.
- `begin` and `audio`: `transcribe_vad_stream_feed` per frame; the `vad` messages come from its probabilities (`transcribe_vad_get_result`, `transcribe_vad_probs`). Samples are appended to the job buffer.
- `end`: `transcribe_vad_run` over the job buffer, with `vad.threshold` and `vad.pad_ms` in `transcribe_vad_params`, and `transcribe_vad_get_segment` to collect speech. The streaming calls return only probabilities, never segments. Then `transcribe_run` with `transcribe_run_params` (task, language, vocabulary, prompt). Text comes from `transcribe_full_text`, plus `transcribe_detected_language` and `transcribe_get_timings`.
- `cancel`: `transcribe_vad_stream_reset`, which `end` doesn't need because `transcribe_vad_run` ends the stream.
- `shutdown`: `transcribe_session_free`, `transcribe_vad_session_free`, `transcribe_model_free`, exit 0.

Model weights are memory-mapped from the GGUF file on CPU and Metal, so they are clean file-backed pages that the OS can reclaim and that do not count in macOS `phys_footprint`. On Vulkan the weights are expected to be copied into device memory at load, which on an integrated GPU is system RAM. v0.8 measures this; either way, the worker's exit at idle unload returns it. A mapped file must never be rewritten in place (the process gets SIGBUS), so downloads always write a new file and rename it over the old one.

Bindings are hand-written `extern` declarations in `src/engine/c.zig` for the 60 or so functions and structs we use. `@cImport` is deprecated since Zig 0.16 and the TranslateC build step since 0.17, and a short hand-written file is easy to review. The bundles carry no headers, so `c.zig` is written against `include/transcribe.h` of the pinned tag, and the ABI test reads the headers from the source archive kept pinned for them ([7.3](#73-engine-libraries)). `src/engine/abi_test.zig` compares `@sizeOf` and `@alignOf` of each mirrored struct against `transcribe_abi_struct_size` and `transcribe_abi_struct_align`, and its field names against the C headers, because padding can hide a missing field. It also pins the digest in `include/transcribe.abihash`, which covers prototypes and enum values. An ABI change in a transcribe.cpp upgrade therefore fails `zig build test`. The build also checks the bundle's `contract.json`, whose `header_hash` is the same digest, so an upgrade can't skip reviewing the declarations.

The daemon knows only the protocol. A different engine would be a different worker binary that speaks it, selected with `engine.path`. There is no in-process engine interface.

### 4.5 Models

The catalog is `src/models/catalog.zon`, compiled into the daemon with `@import`:

```zig
.{
    .id = "parakeet-tdt-0.6b-v3",
    .quant = "Q4_K_M",
    .family = .parakeet,
    .role = .stt,
    .languages = .{ "bg", "cs", "da", "de", "el", "en", "es", "et", "fi", "fr", "hr", "hu", "it",
                    "lt", "lv", "mt", "nl", "pl", "pt", "ro", "ru", "sk", "sl", "sv", "uk" },
    .bytes = 485_000_000, // exact value and hash filled in from the pinned revision
    .sha256 = "<hex>",
    .url = "https://huggingface.co/handy-computer/parakeet-tdt-0.6b-v3-gguf/resolve/<rev>/parakeet-tdt-0.6b-v3-Q4_K_M.gguf",
    .license = "CC-BY-4.0",
    .capabilities = .{ .translate = false, .vocabulary = true },
}
```

Initial entries (Q8_0 sizes from the transcribe.cpp and Handy catalogs):

| Model | Size | Languages | License | From |
| --- | --- | --- | --- | --- |
| `silero-vad-v6.2` | about 1 MB | n/a | MIT | v0.1, required |
| `whisper-base.en` | 85 MB | English | MIT | v0.1, tests |
| `whisper-small` | 270 MB | 99 | MIT | v0.1, default until v0.6 |
| `whisper-large-v3-turbo` | 886 MB | 99 | MIT | v0.6 |
| `parakeet-tdt-0.6b-v3` | 740 MB (Q4_K_M 485 MB) | 25 European | CC-BY-4.0 | v0.6 |
| `parakeet-tdt-0.6b-v2` | 730 MB | English | CC-BY-4.0 | v0.6 |
| `moonshine-base`, `moonshine-tiny` | 77 MB, 35 MB | English | MIT | v0.6 |

Moonshine's older non-streaming models for other languages use a non-commercial license and are left out of the catalog. v0.6 picks the default model by benchmark ([milestones](#12-milestones)).

The engine can load every family in the bundle, so speech-to-text families outside the catalog (Canary, Granite, Voxtral, Qwen3-ASR, SenseVoice, GigaAM and the rest) work through `model.id = "<path>.gguf"`, untested by us. A model joins the catalog only with golden fixtures and its WER, latency and footprint in `docs/benchmarks.md`. The families with an LLM decoder (Voxtral, Canary-Qwen, Qwen3-ASR, Granite) need several times the memory of `whisper-small`, so they are left out until benchmarks justify one. The families that don't transcribe (diarization, speaker embeddings, turn detection) have no place in murr's flow.

Files live in `$XDG_DATA_HOME/murr/models/<id>-<quant>.gguf` (default `~/.local/share/murr/models` on both platforms). `model.paths` adds read-only directories to search, for example Handy's model folder so its downloads can be reused. `model.id` can also be a path to any `.gguf`, which skips the catalog and the checksum.

`murr model pull <id>[:quant]` uses `std.http.Client` (TLS from `std.crypto.tls`, system root certificates) and follows redirects. It resumes a `.partial` file with a Range request, hashes as it writes with `std.crypto.hash.sha2.Sha256`, then fsyncs and renames. A checksum mismatch deletes the partial file. The model's license is printed on first download because CC-BY-4.0 requires attribution. When the menu asks for a model that isn't installed, the daemon runs `murr model pull` as a child and reports progress through `status`. `model list`, `model use`, `model rm` and `model verify` round out the command.

### 4.6 Text output

```zig
pub const Injector = struct {
    /// Asynchronous; `done` runs on the loop when the text is delivered or the attempt ends.
    pub fn inject(self: *Injector, text: []const u8, opts: InjectOptions, done: DoneCallback) !void;
};
```

`output.method` is one of:

- `paste` (default): put the text on the clipboard, send the paste keys, restore the clipboard.
- `type`: synthesize the text as key events.
- `clipboard`: copy only.
- `none`: history and stdout only.
- `command`: run `output.command` with the text on stdin. This is the escape hatch for setups the native backends don't cover, for example `["wtype", "-"]`.

Other options are `output.paste_keys` (`cmd+v` on macOS; `shift+insert` on Linux, as in Handy), `output.restore_clipboard`, `output.submit` (`none`, `enter`, `ctrl+enter`, `cmd+enter`) and `output.trailing_space`.

The macOS paste sequence follows Handy's Reliable Paste (`paste_tx/`, issue #502), which waits for proof that the target app read the clipboard instead of sleeping for a fixed delay:

1. Snapshot `NSPasteboard`: for each item and each type whose data is available, copy the bytes. If the snapshot would exceed 16 MiB, skip restoring and log it. Record `changeCount`.
2. Clear the pasteboard and write one item through an `NSPasteboardItemDataProvider` for `public.utf8-plain-text`, with the `org.nspasteboard.TransientType` and `org.nspasteboard.AutoGeneratedType` markers so clipboard managers ignore it. Record the new `changeCount`.
3. Post Cmd-V with `CGEventPost(kCGHIDEventTap, ...)`. This needs Accessibility, which is checked first with `AXIsProcessTrusted`.
4. Wait for the provider callback, which means the target read the text, or for a 1000 ms timeout. Only reads after step 3 count.
5. If `changeCount` is still ours, restore the snapshot. If another app wrote to the pasteboard in the meantime, leave it alone.
6. Send `output.submit` keys if set.

Without Accessibility, the text is copied and the pill shows "Copied, press ⌘V". The text is never dropped.

`type` on macOS uses `CGEventKeyboardSetUnicodeString` in chunks of 20 UTF-16 units, which does not depend on the keyboard layout.

On Linux, `platform/linux/session.zig` picks backends at runtime from `XDG_SESSION_TYPE`, `WAYLAND_DISPLAY`, the advertised Wayland globals and the available portals:

| Session | Clipboard | Key events |
| --- | --- | --- |
| X11 | Own `CLIPBOARD` and `PRIMARY`; a `SelectionRequest` tells us the target read it | XTest (`libXtst`) |
| wlroots (sway, Hyprland, niri, river) | `ext-data-control-v1`, or `zwlr-data-control-v1` on older compositors | `zwp_virtual_keyboard_v1` with an uploaded keymap |
| KDE Plasma 6 | `ext-data-control-v1` (KWin 6.7) | RemoteDesktop portal with libei |
| GNOME | Clipboard portal inside the RemoteDesktop session (to verify in v0.9) | RemoteDesktop portal with libei |
| Any, opt-in | n/a | `/dev/uinput` (needs the `input` group or a udev rule) |

The RemoteDesktop portal session asks for the keyboard device type with `persist_mode = 2`, and the restore token is saved to `$XDG_STATE_HOME/murr/portal-token`, so the approval dialog appears once. Both `CLIPBOARD` and `PRIMARY` are set where the protocol allows, as Handy does.

### 4.7 Hotkeys

```toml
[hotkey]
dictate = "ctrl+option+space"
dictate_post = "ctrl+option+shift+space"   # same, with post-processing
cancel = "escape"                          # grabbed only while recording
mode = "hold_or_toggle"
hold_threshold_ms = 300
backend = "auto"
```

Chords use one grammar on both platforms: modifiers `ctrl`, `option` (alias `alt`), `shift`, `cmd` (alias `super`), side-specific variants such as `right_option`, and `fn`, followed by a key name. A chord can also be a modifier alone (`fn`, `right_option`).

macOS backends:

- `carbon`, the default for chords: `RegisterEventHotKey` with an event handler for `kEventHotKeyPressed` and `kEventHotKeyReleased`, which gives the key-up needed for hold-to-talk. It needs no permission and keeps working while Secure Event Input is on (in password fields, for example), where event taps stop receiving keys (Handy #1578). macOS 15 rejects Carbon hotkeys whose only modifiers are Option or Option+Shift with error -9868 ([Apple forum thread 763878](https://developer.apple.com/forums/thread/763878)). Apple reported this relaxed in 15.2, but later reports say it still fails intermittently, so config validation requires Ctrl or Cmd in Carbon chords and explains why.
- `eventtap`, for modifier-only keys: a listen-only `CGEventTapCreate` (`kCGEventTapOptionListenOnly`) on `kCGEventFlagsChanged`. It needs Input Monitoring, checked with `CGPreflightListenEventAccess` and requested with `CGRequestListenEventAccess`. For `fn`, the tap matches keycode `kVK_Function` (0x3F) together with `kCGEventFlagMaskSecondaryFn`. Only Apple keyboards send it, and a listen-only tap cannot stop the Globe action, so the docs tell fn users to set "Press 🌐 key to" Do Nothing. The tap re-enables itself on `kCGEventTapDisabledByTimeout`. murr never creates an active tap, because revoking Accessibility while an active tap runs can freeze input (Handy #1281).

Linux backends:

- `portal`: `org.freedesktop.portal.GlobalShortcuts` version 2. The daemon calls `CreateSession` and `BindShortcuts` with a preferred trigger; `Activated` becomes press and `Deactivated` becomes release. Available on GNOME 48 or later, KDE and Hyprland. It is not yet verified that `Deactivated` always means key release on GNOME and KDE. If it doesn't, hold mode is unavailable there, the mode falls back to toggle, and `doctor` says so.
- `x11`: `XGrabKey` on the root window for the chord, once for every combination of the lock modifiers (Num Lock, Caps Lock), plus `XkbSetDetectableAutoRepeat`.
- `evdev`: reads `/dev/input/event*`. It needs the `input` group, which grants the same access a keylogger has, so it is opt-in only.
- `none`: the compositor binds commands. For sway: `bindsym --no-repeat Ctrl+Alt+space exec murr start` and `bindsym --release Ctrl+Alt+space exec murr stop`.

### 4.8 User interface

On macOS the UI is `src/platform/macos/ui/ui.m` (Objective-C, ARC) behind this C API:

```c
typedef struct {
    void (*on_menu)(void *ctx, int item, const char *value);
    void (*on_pill)(void *ctx, int action);   /* 0 = cancel, 1 = stop */
    void *ctx;
} ui_callbacks;

int  ui_init(const ui_callbacks *cb);
void ui_set_state(int state, const char *detail);   /* idle, recording, transcribing, error */
void ui_set_level(float rms);                       /* 0..1, at most 30 Hz, only while recording */
void ui_set_menu(const ui_menu *menu);              /* models, languages, mode, toggles */
void ui_notify(const char *title, const char *body);
void ui_set_login_item(bool enabled);               /* SMAppService.mainApp */
void ui_shutdown(void);
```

The status item is an `NSStatusItem` with a template image drawn in code, so there are no image assets. It has three states: idle (outline), recording (filled) and error (badge). The menu:

```
Idle · whisper-small · engine unloaded
──────────────────────
Start dictation            ⌃⌥Space
Model                    ▸ installed models (✓ current), Download…
Language                 ▸ from ui.menu_languages
Mode                     ▸ Hold or toggle · Hold · Toggle
Post-processing          ▸ Off · profile names
Pause hotkeys
──────────────────────
Copy last transcript
Open history
Open config
Unload model now
──────────────────────
Launch at login
Permissions…               (shown only when one is missing)
Quit
```

Every menu item calls the same handler as the matching IPC command. Toggles persist through `config set`, which writes the overrides file ([4.13](#413-configuration)).

The pill is an `NSPanel` subclass with these properties:

- Style mask `borderless | nonactivatingPanel`; `canBecomeKey` returns NO and `becomesKeyOnlyIfNeeded` is YES, so clicking it never takes focus from the app being typed into.
- Level `NSStatusWindowLevel`; collection behavior `canJoinAllSpaces | fullScreenAuxiliary | stationary | ignoresCycle`; `hidesOnDeactivate` NO, so it shows over full-screen apps and on every Space.
- Size 180×36 pt, bottom center of the screen that contains the pointer.
- Drawn in `drawRect:` with Core Graphics: an X button on the left, a 24-bar waveform from the last 24 RMS values, and a check button on the right. X maps to `cancel` and the check to `stop`. In hold mode the buttons are hidden and the pill is only an indicator.

The pill is created once and hidden with `orderOut:` when idle. The skeleton measurement showed hiding and destroying differ by 0.4 MB, which is not worth the recreation cost. Its 30 Hz redraw timer exists only while recording. `ui.pill = false` disables it.

Permissions are requested at first use: the mic prompt comes from the first `AudioQueueStart`, Accessibility from the first paste, and Input Monitoring from enabling an event-tap hotkey. When one is missing, the "Permissions…" item opens an alert with a button to the matching System Settings pane (`x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone`, `?Privacy_Accessibility`, `?Privacy_ListenEvent`).

On Linux the tray implements `org.kde.StatusNotifierItem` with `IconPixmap` (32×32 ARGB32 drawn in code) and `com.canonical.dbusmenu` for the same menu, registered with `org.kde.StatusNotifierWatcher`. GNOME shows SNI icons only with the AppIndicator extension (Ubuntu enables it by default). Without a watcher, the tray is skipped and `doctor` explains why. Errors are shown through `org.freedesktop.Notifications`.

### 4.9 Feedback

Three cues (start, stop, error) are synthesized at startup as 16-bit PCM: two rising 60 ms sine tones, two falling tones, and two low tones, about 10 KB in total. They play through an AudioQueue output on macOS and `pa_simple` playback on Linux. Options are `feedback.sounds`, `feedback.volume`, and `feedback.sound_dir` for custom WAV files.

`murr status --follow` prints one JSON object per line on every change:

```json
{"state":"recording","since":"2026-12-18T10:21:07.412Z","model":"whisper-small:Q8_0","engine":"ready","level":0.42}
```

`level` is included at 10 Hz only while recording, and `--no-level` turns it off. `contrib/` has examples for waybar, sketchybar and tmux.

### 4.10 Text processing and post-processing

After a `result`, the text goes through these steps in order:

1. `text.replace` rules, in order. `match = "word"` matches case-insensitively at word boundaries, `"exact"` matches the literal string, and `"fuzzy"` uses Jaro-Winkler similarity of at least 0.9 on one- to three-word n-grams, an approach taken from Handy's `audio_toolkit/text.rs`.
2. Filler-word removal, if `text.remove_fillers` is on.
3. The trailing space, if `output.trailing_space` is on.
4. Post-processing steps, only when the job was started with `dictate_post`, `--post`, or `post_process.always = true`.

`text.vocabulary` is also sent to the engine when the model reports `TRANSCRIBE_FEATURE_VOCABULARY`, as Handy does (PR #2284).

Each post-processing step reads the text on stdin and writes the new text to stdout. If a step fails or times out, the text from before that step is used, the error cue plays and history records the failure. A failed step never loses the transcript.

- `command` steps run an argv array without a shell, with `MURR_LANGUAGE`, `MURR_MODEL` and `MURR_APP` (the frontmost app's bundle ID or `WM_CLASS`) in the environment. The default timeout is 30 s, matching Handy's transcription hook.
- `llm` steps run `murr _llm --profile <name>` as a child. Two request formats are supported: `openai` (`POST {base_url}/chat/completions`) and `anthropic` (`POST {base_url}/v1/messages`). Any OpenAI-compatible server works, for example Ollama, LM Studio, OpenRouter or Groq. The API key comes from `api_key_env` or `api_key_command` (for example `["security", "find-generic-password", "-s", "murr-llm", "-w"]`) and is never written to config, logs or history. The prompt template accepts `{{text}}`, `{{language}}` and `{{app}}`.

Translation sets `task = "translate"` in `begin`. It is accepted only for models whose capabilities include translate (Whisper and Canary). For other models the menu item is disabled and config validation reports an error.

### 4.11 History

`$XDG_STATE_HOME/murr/history.jsonl`, mode 0600, holds one record per job:

```json
{"v":1,"id":"0d2f8a1c9b3e4f05","ts":"2026-12-18T10:21:07.412Z","audio_ms":5320,"speech_ms":4710,
 "model":"whisper-small:Q8_0","language":"en","task":"transcribe","raw":"…","text":"…",
 "post":["cleanup"],"output":"paste","injected":true,
 "latency_ms":{"engine_wait":0,"vad":4,"stt":312,"post":0,"inject":71},"error":null}
```

- `id` is a 64-bit value from the millisecond timestamp and a counter, rendered as hex, so IDs sort by time.
- `history.max_entries` defaults to 1000; 0 disables history. When the file reaches twice the limit, it is rewritten to the newest `max_entries` records (temp file, then rename).
- `history.save_audio` defaults to false. When true, each record gets `audio/<id>.wav`, pruned along with its record.
- Jobs that returned `no_speech` are not recorded.
- Read history with `murr last [--raw]`, `murr history [-n 20] [--json]`, or the "Copy last transcript" menu item.

### 4.12 IPC and CLI

The socket is `$XDG_RUNTIME_DIR/murr/sock` on Linux. On macOS it is `<user temp dir>/murr/sock`, where the directory comes from `confstr(_CS_DARWIN_USER_TEMP_DIR)` so the app and a terminal agree even if `$TMPDIR` differs. The directory is 0700 and the socket 0600, and the daemon checks the peer UID (`SO_PEERCRED` on Linux, `getpeereid` on macOS) and closes connections from other users. The daemon takes `flock` on `<dir>/lock` to stay single-instance. If connecting fails and the lock is free, the stale socket is removed.

The protocol is newline-delimited JSON, UTF-8, at most 64 KiB per line. On connect the server sends `{"hello":{"proto":1,"version":"0.2.0"}}`. Requests and replies look like this:

```json
{"id":1,"cmd":"start","args":{"post":true}}
{"id":1,"ok":true,"result":{"job":42}}
{"id":2,"cmd":"stop"}
{"id":2,"ok":false,"error":{"code":"not_recording","message":"no recording in progress"}}
```

| Command | Arguments | Result |
| --- | --- | --- |
| `start` | `post?`, `language?`, `task?` | `{job}` |
| `stop`, `cancel` | none | `{job}` |
| `toggle` | `post?` | `{state}` |
| `status` | none | state, model, engine state, mode, queue length, warnings |
| `subscribe` | `level?` | The connection becomes an event stream until closed. |
| `last` | `raw?` | Last history record |
| `history` | `n` | Records, newest first |
| `model.list`, `model.use`, `model.unload` | `id` for `use` | Model info |
| `config.reload`, `config.show`, `config.set` | `key`, `value` for `set` | Effective config with the source of each key |
| `doctor` | none | List of checks |
| `quit` | none | `{}` |

Error codes come from one table in `src/errors.zig` that IPC, logs and `doctor` all use.

CLI commands and exit codes:

```
murr start [--post] | stop | toggle [--post] | cancel
murr status [--follow] [--json] [--no-level]
murr last [--raw] | history [-n N] [--json]
murr once [--language xx] [--translate]         standalone: record until silence, print text
murr transcribe <file.wav> [--model id]         standalone: transcribe a file, print text
murr model list | pull <id>[:quant] | use <id> | rm <id> | verify
murr config show | edit | path | set <key> <value>
murr reload | doctor | version
murr -h | --help
murr daemon [--foreground]
murr service install | uninstall                login item (macOS) or systemd user unit (Linux)

exit codes: 0 ok, 1 error, 2 usage, 3 daemon not running, 4 permission missing
```

`once` and `transcribe` run without the daemon, each spawning its own worker. `once` stops after `vad.once_silence_ms` (default 1200) of silence following speech, or on Ctrl-C. On macOS it records with the terminal's microphone permission, because TCC charges access to the responsible process, which is the terminal.

When the daemon is not running, commands that need it start it. On macOS they run `open -g -b <bundle-id>` through LaunchServices, so the app, not the terminal, is the responsible process for TCC; a symlinked binary run from a terminal is attributed to the terminal (Apple DTS, forum thread 731504). On Linux they run `systemctl --user start murr` if the unit is installed, and otherwise spawn `murr daemon` detached with `setsid`.

### 4.13 Configuration

The file is `$XDG_CONFIG_HOME/murr/config.toml` (default `~/.config/murr/config.toml` on both platforms). sam701/zig-toml parses it into the `Config` struct in `src/config/schema.zig`, which holds every key and default in one place. A missing file means all defaults.

`src/config/paths.zig` finds the config, state and model directories from the environment its caller passes in, so no other module reads it. As the XDG Base Directory spec says, an empty or relative `XDG_CONFIG_HOME`, `XDG_DATA_HOME` or `XDG_STATE_HOME` counts as unset, and the default then needs `HOME` to be an absolute path.

Settings are layered from lowest to highest priority:

1. Built-in defaults from `schema.zig`.
2. `config.toml`, written by the user.
3. `$XDG_STATE_HOME/murr/overrides.toml`, written only by the menu and `config set`.
4. Flags on the current CLI command.

The overrides file exists so the program never rewrites the user's commented file. On reload, if a key's value in `config.toml` changed since the last load, the override for that key is dropped, so the most recent edit wins. `murr config show` prints each effective value and where it came from.

- Unknown keys produce a warning, also listed by `doctor`.
- A type or validation error rejects the reload: the previous config stays active, the error cue plays and the log names the file and line.
- On reload, hotkeys are re-registered immediately. A model or backend change takes effect after the current job, and an audio device change at the next recording.
- `config_version = 1`. `src/config/migrate.zig` renames old keys and logs each change.

Full example with the default values:

```toml
config_version = 1

[model]
id = "whisper-small"          # catalog id, or a path to a .gguf file
quant = "Q8_0"
language = "auto"             # "auto" or an ISO 639-1 code
task = "transcribe"           # "translate" outputs English (Whisper and Canary only)
paths = []                    # extra read-only directories to search for GGUF files

[engine]
idle_secs = 300               # worker exits after this many idle seconds; 0 = after every job, -1 = never
preload = false               # start the worker when the daemon starts
backend = "auto"              # "auto", "metal" (macOS), "vulkan" (Linux), "cpu"
threads = 0                   # 0 lets transcribe.cpp choose
path = ""                     # alternative worker binary that speaks the engine protocol

[hotkey]
dictate = "ctrl+option+space"
dictate_post = "ctrl+option+shift+space"
cancel = "escape"
mode = "hold_or_toggle"       # "hold", "toggle", "hold_or_toggle"
hold_threshold_ms = 300
backend = "auto"              # macOS: "carbon", "eventtap"; Linux: "portal", "x11", "evdev", "none"

[audio]
device = ""                   # empty = system default input
mic = "on_demand"             # "always_on" keeps a pre-roll buffer and costs idle wakeups
max_record_secs = 300

[vad]
threshold = 0.5
pad_ms = 200
once_silence_ms = 1200

[output]
method = "paste"              # "paste", "type", "clipboard", "none", "command"
paste_keys = "cmd+v"          # Linux default: "shift+insert"
restore_clipboard = true
submit = "none"               # "enter", "ctrl+enter", "cmd+enter"
trailing_space = true
command = []                  # argv for method = "command"; text arrives on stdin

[text]
vocabulary = []               # e.g. ["Zig", "ggml", "Hyprland"]
remove_fillers = false

[[text.replace]]
from = "new line"
to = "\n"
match = "word"                # "word", "exact", "fuzzy"

[post_process]
always = false
steps = []                    # profile names, run in order, e.g. ["cleanup"]

[post_process.profiles.cleanup]
type = "llm"
format = "openai"             # or "anthropic"
base_url = "http://localhost:11434/v1"
model = "<model name>"
api_key_env = ""              # name of an environment variable holding the key
api_key_command = []          # or a command that prints the key
prompt = """Fix punctuation and obvious transcription errors. Reply with the corrected text only.

{{text}}"""
timeout_ms = 15000

[feedback]
sounds = true
volume = 0.5
sound_dir = ""

[ui]
menu_bar = true
pill = true
menu_languages = ["auto", "en"]

[history]
max_entries = 1000
save_audio = false

[log]
level = "info"                # "debug" also logs transcript text
```

### 4.14 Failure handling

| Failure | Detected by | Behavior |
| --- | --- | --- |
| Microphone permission denied | `AudioQueueStart` error | Error cue; pill and status show "Microphone access needed"; `doctor` explains the fix. |
| Input device unplugged while recording | Device property listener, read error | Stop, transcribe what was captured, error cue. |
| Model file missing | `stat` before spawn | Error cue; status `model_missing`; the menu offers the download. |
| Download checksum mismatch | SHA-256 | Delete the partial file and report; nothing is renamed into place. |
| Worker fails to spawn or load | Spawn error, `error` frame, or no `loaded` within 30 s | Job fails with error cue; next attempt after backoff. A failed load on a GPU backend makes the next attempt use the CPU. |
| No usable GPU (no `libvulkan.so.1`, no driver, no device) | No GPU device after `transcribe_init_backends_ex` | The engine runs on the CPU and `loaded` says so; `doctor` explains why. |
| GPU driver crashes or hangs | Worker crash or watchdog, twice within 60 s on Metal or Vulkan | Retry as above, then spawn with `--backend cpu`; status `degraded`. |
| Worker crashes or hangs during a job | Socket EOF and SIGCHLD, or watchdog | Kill, respawn, retry the job once from the daemon's copy; if that fails too, error cue and an error in history. |
| No speech | `no_speech` | Soft cue, nothing pasted, no history record. |
| Accessibility missing at paste | `AXIsProcessTrusted` | Copy the text; pill shows "Copied, press ⌘V". |
| Clipboard changed during paste | `changeCount` | Skip the restore. |
| Target never reads the clipboard | 1 s provider timeout | Restore; history marks `injected: null` (unknown). |
| Post-processing step fails | Exit status, timeout, HTTP status | Use the previous step's text; error cue; error in log and history. |
| Invalid config on reload | Parse or validation error | Keep the previous config; error cue; log file and line. |
| Second daemon started | `flock` fails | Exit 1 with "already running (pid N)". |
| Stale socket | `ECONNREFUSED` while the lock is free | Remove the socket and continue. |
| Portal request denied (Linux) | Portal response code | Try the next backend in the chain; `doctor` shows the chain. |

### 4.15 Logging and diagnostics

The log is `$XDG_STATE_HOME/murr/daemon.log`, rotated at 1 MiB with two files kept, and the worker's stderr is merged in with an `[engine]` prefix. Each line has a timestamp, level, module, message and `key=value` fields. Transcript text appears only at `debug` level.

`murr doctor` prints a checklist:

- Versions of murr, transcribe.cpp and each protocol.
- Paths in use, and config warnings.
- The engine backend and device in use, from the smoke test's `loaded`, and whether the supervisor has fallen back to the CPU.
- On macOS, the Microphone, Accessibility and Input Monitoring status.
- On Linux, the session type, the backends detected and the fallback chain for each, and whether `libstdc++.so.6` and `libvulkan.so.1` are present.
- Socket and lock state.
- Model files and their checksums.
- An engine smoke test: spawn, load, transcribe one second of silence, expect `no_speech`.

## 5. Security and privacy

- Audio stays on the machine. With a remote LLM step configured, only the transcript text is sent, to the configured endpoint.
- Network access is limited to model downloads (HTTPS, pinned revision, SHA-256) and configured LLM endpoints. There is no telemetry and no update check.
- The socket directory is 0700 and the socket 0600, and the daemon checks the peer UID. Any process running as the same user can start a recording; that is the same trust level as the user's shell, and the docs say so.
- Post-processing and output commands run from an argv array without a shell. Their environment is the daemon's, minus the variables named by `api_key_env`.
- API keys are read only from an environment variable or a command, and are redacted from logs, `config show` and history.
- History, overrides, the portal token and logs are mode 0600.
- murr creates its config, state and model directories, and any missing parent, with mode 0700. One that already exists keeps its mode: it may be the user's own, and the files murr writes in it are 0600. This doesn't apply to the socket directory, which must be 0700 (R4.4).
- The engine worker needs no OS permissions and makes no network connections. On Linux it can later be confined with seccomp or Landlock (after 1.0).
- The engine's shared libraries are upstream's release binaries, which murr does not build. They are pinned by tag and by Zig content hash in `build.zig.zon`, so a changed download fails the build, and they change only in a reviewed upgrade pull request ([7.3](#73-engine-libraries)). The engine loads backend modules only from its own library directory.
- Clipboard writes carry the transient marker so clipboard managers skip them, and the clipboard snapshot exists in memory only during the paste.

## 6. Repository layout

```
murr/
  build.zig                    build graph: daemon, engine, ui, tests, bench, bundle, dist
  build.zig.zon                version, minimum_zig_version = "0.17.1", pinned dependencies and engine bundles
  build/
    transcribe_native.zig      picks the bundle for the target, checks contract.json, installs the libraries, sets rpaths
    boundary_check.zig         checks that murr has no engine imports or inference symbols
    macos_sdk.zig              xcrun SDK lookup; framework, include and library paths
    bundle.zig                 .app assembly, Info.plist, codesign
  src/
    main.zig                   argv parsing, dispatch to cli or daemon
    brand.zig                  name, bundle ID, directory and socket names (one place to rename)
    errors.zig                 error codes shared by IPC, logs and doctor
    cli/
      client.zig               socket client, auto-start
      commands.zig             one function per subcommand, output formatting
      once.zig                 standalone record, transcribe, print
    daemon/
      daemon.zig               startup, wiring, signals, shutdown
      loop.zig                 Loop interface; picks the platform implementation
      session.zig              recorder state machine and job queue
      trigger.zig              hold, toggle and hold-or-toggle logic (pure)
      supervisor.zig           worker lifecycle, idle timer, watchdog, backoff
      textproc.zig             replacements, fillers, trailing space
      postprocess.zig          step runner for command and llm steps
      history.zig              JSONL append, compaction, queries
      feedback.zig             cue synthesis and playback, status events
      ipc_server.zig           listener, connections, dispatch, subscriptions
    engine/                    compiled into murr-engine only
      main.zig                 fd setup, reader and compute threads
      worker.zig               message handling, transcribe.cpp calls
      c.zig                    hand-written externs for transcribe.h and transcribe/vad.h, and the contract values they were written against
      abi_test.zig             struct layouts and ABI digest against the transcribe.cpp headers
    proto/
      engine.zig               frame encoding shared by daemon and engine
      ipc.zig                  JSON request, reply and event types
    config/
      paths.zig                config, state and model directories from HOME and the XDG variables
      schema.zig               Config struct with defaults
      load.zig                 TOML parsing, layering, validation, value sources
      migrate.zig              config_version upgrades
    models/
      catalog.zon              curated model list
      catalog.zig              lookup and paths
      pull.zig                 download, resume, SHA-256, rename
    llm/
      client.zig               `murr _llm`: openai and anthropic formats over std.http
    audio/
      capture.zig              interface and file backend
      ring.zig                 SPSC ring
      wav.zig                  WAV read and write
    inject/
      inject.zig               interface, paste sequence, method selection
    hotkey/
      hotkey.zig               interface, chord grammar and validation
    platform/
      macos/
        loop.zig               CFRunLoop implementation
        audio.zig              AudioQueue capture and cue playback
        hotkey_carbon.zig
        hotkey_eventtap.zig
        inject.zig             pasteboard snapshot and restore, CGEventPost, unicode typing
        permissions.zig        Accessibility, Input Monitoring, microphone checks
        ui/
          ui.h                 C API
          ui.m                 status item, menu, pill, alerts, login item
      linux/
        loop.zig               poll, timerfd, eventfd
        dl.zig                 dlopen table for optional libraries
        session.zig            X11 and Wayland detection, backend selection
        audio_pulse.zig        pa_simple capture and playback
        x11.zig                XGrabKey, XTest, selections
        wayland.zig            registry, data-control, virtual-keyboard
        ei.zig                 libei sender for portal sessions
        uinput.zig             opt-in fallback
        service.zig            systemd user unit and XDG autostart
        dbus/
          conn.zig             connection, EXTERNAL auth, message framing
          wire.zig             marshalling for the signatures we use
          sni.zig              StatusNotifierItem and dbusmenu
          portal.zig           GlobalShortcuts, RemoteDesktop, Clipboard
          notify.zig           org.freedesktop.Notifications
  tests/
    fixtures/                  short CC0 WAV clips and expected transcripts
    fake_engine.zig            protocol-conformant fake worker (can crash, hang, delay)
    e2e.zig                    daemon, fake engine, file audio, output to stdout
    platform/                  scripted parts of the platform checklists
  bench/
    footprint.zig              samples phys_footprint or PSS and wakeups of a running daemon
    latency.zig                IPC round trip, start to mic, release to inject
    uimeasure/uimeasure.m      UI skeleton from docs/benchmarks.md
    budgets.json               thresholds checked in CI
  packaging/
    macos/                     Info.plist, murr.entitlements, engine.entitlements
    linux/                     murr.service, murr.desktop
    homebrew/murr.rb           cask template for the tap
  contrib/                     waybar, sketchybar, tmux, sway, Hyprland, skhd snippets
  .github/workflows/           ci.yml: format, build, check-boundaries and test on each target's own runner (macOS arm64, Linux x86_64, Linux aarch64), and build for aarch64-macos.15.0, for each pull request; bench.yml from v0.5
  docs/
    benchmarks.md
  flake.nix
  mise.toml                    pins Zig 0.17.1 for local development
  LICENSE                      MIT
  THIRD-PARTY-LICENSES.md      transcribe.cpp, ggml, miniz, Silero VAD, the code each bundled family ports, zig-toml, and any code ported from Handy
  README.md                    what exists today and how to build it
  ROADMAP.md                   this design
  RULES.md                     rules every change keeps; they take precedence over AGENTS.md and this file
  AGENTS.md                    working guide for contributors and coding agents
  CLAUDE.md                    imports RULES.md and AGENTS.md for Claude Code
```

Conventions:

- A generic module (`audio/capture.zig`, `inject/inject.zig`, `hotkey/hotkey.zig`, `daemon/loop.zig`) declares the interface and picks the implementation at compile time with `switch (builtin.os.tag)`. Linux backends that depend on the session are a tagged union chosen at runtime.
- Each module defines its own error set. User-facing errors map to stable codes in `src/errors.zig`.
- Long-lived state uses the daemon's general-purpose allocator (`std.heap.DebugAllocator` with leak checks in tests). Each job gets an arena that is freed when the job finishes, so idle heap holds only config, catalog and connection state.

## 7. Build

### 7.1 Steps and options

```
zig build                    murr and murr-engine (and the UI layer on macOS); the bundle's libraries go to zig-out/lib
zig build test               unit and integration tests; no models needed
zig build test-engine        golden transcription tests; downloads models to the cache
zig build bench              footprint and latency report as JSON
zig build check-boundaries   fails if the daemon reaches engine code or links inference libraries or symbols
zig build app                macOS: zig-out/murr.app
zig build dist               release archives

-Dtest-filter='name'         run only tests whose name matches
-Dui=true|false              macOS UI layer; false builds a headless daemon
-Dsign-identity="..."        codesign identity for `app` and `dist`
-Dmacos-sdk=/path            overrides the xcrun lookup
```

`zig build check-boundaries` enforces the process split ([RULES.md](RULES.md) R1.3). `build/boundary_check.zig` fails, naming the module or file, if one of the daemon's modules has its root file in `src/engine/`, or if any file reachable from them imports `src/engine/`, including files for other platforms. Importing a module that `build.zig` did not pass to the check fails too, so a module added later cannot go unchecked. The check also fails if the symbol table of the built `murr` executable contains `ggml_`, `transcribe_` or mangled C++ symbols, or if `murr` lists `libtranscribe` or a `libggml` library among the shared libraries it loads. A stripped executable fails too, because there is nothing to check: `ReleaseSmall` strips on Linux, so run the check on a Debug build, as CI does.

There is no option to choose families or GPU backends at build time. The bundle decides what the engine holds, and `engine.backend` chooses among its backends at run time.

### 7.2 Toolchain and targets

- Zig 0.17.1 is pinned in `.minimum_zig_version`, in CI, and in `mise.toml`. A Zig upgrade is its own pull request.
- Targets: `aarch64-macos.15.0`, `x86_64-linux-gnu.2.31`, `aarch64-linux-gnu.2.31`, each with one bundle ([7.3](#73-engine-libraries)).
- CI builds and tests each target on a runner of its own OS and architecture: `macos-15` for arm64 macOS, `ubuntu-24.04` for x86_64 Linux and `ubuntu-24.04-arm` for aarch64 Linux. The tests then run against the libraries that target ships ([RULES.md](RULES.md) R7.4).
- Zig detects the SDK only for the native target. Once `-Dtarget` names macOS, with or without a version, linking a framework fails with `unable to find system framework`. `build/macos_sdk.zig` runs `xcrun --sdk macosx --show-sdk-path` for every macOS target, native included. It adds the SDK's framework directory, its `usr/include` after Zig's own libc headers, and its `usr/lib`, which resolves the frameworks' own dependencies such as Foundation's libobjc. This is the same approach jackielii/skhd.zig uses. `-Dmacos-sdk` overrides the lookup.
- Command Line Tools alone is enough on macOS, and a plain Zig install on Linux. Nothing in the build compiles C++ or Metal, and no CMake, C++ toolchain or Vulkan SDK is needed.
- macOS artifacts are built on macOS runners, because Apple's SDK license limits its use to Apple hardware.

### 7.3 Engine libraries

murr does not compile transcribe.cpp or ggml. Each transcribe.cpp release publishes a `transcribe-native-<version>-<tuple>.tar.gz` bundle per platform, built by upstream's CI from the tagged source with its own CMake. Each bundle holds the same bytes as upstream's validated Python wheel for that platform (`.github/workflows/python-wheels.yml` and `scripts/ci/extract_native_bundle.py` in transcribe.cpp). `murr-engine` links against the bundle for its target:

| Target | Bundle | Contents (v0.6.0, uncompressed) | Total |
| --- | --- | --- | --- |
| `aarch64-macos.15.0` | `macos-arm64-metal` | `libtranscribe.dylib` (2.1 MB, all 25 families), `libggml-metal.dylib` (6.0 MB, kernels embedded), `libggml-cpu.dylib`, `libggml-base.dylib`, `libggml.dylib` | 9.9 MB, 2.8 MB compressed |
| `x86_64-linux-gnu.2.31` | `linux-x86_64-cpu-vulkan` | `libtranscribe.so` (3.1 MB), `libggml-vulkan.so` (43.7 MB), 14 `libggml-cpu-<variant>.so` from `x64` and `sse42` to `zen4` and `sapphirerapids` (19.3 MB), `libggml-base.so`, `libggml.so` | 67.2 MB, 22.6 MB compressed |
| `aarch64-linux-gnu.2.31` | `linux-aarch64-cpu-vulkan` | `libtranscribe.so` (2.6 MB), `libggml-vulkan.so` (43.7 MB), 8 `libggml-cpu-<variant>.so` from `armv8.0` to `armv9.2` (8.0 MB), `libggml-base.so`, `libggml.so` | 55.4 MB, 18.3 MB compressed |

- Pinning. `build.zig.zon` lists each bundle as a lazy dependency with its release URL and Zig content hash. A host fetches only the bundles its targets need, and a download whose contents changed fails the build. The transcribe.cpp source archive of the same tag stays pinned only for its headers, which the ABI test reads; nothing in it is compiled.
- Contract. Each bundle carries a `contract.json` with `version`, `header_hash` and `backends`. `header_hash` is the ABI digest upstream also publishes as `include/transcribe.abihash` (`bbf5386cbd965136` for v0.6.0), which covers prototypes and enum values. `build/transcribe_native.zig` fails the build unless `version` and `header_hash` equal the version and digest `src/engine/c.zig` was written against, so a new bundle can't be linked until the extern declarations have been reviewed against its headers. The ABI test then checks the mirrored struct layouts at run time ([4.4](#44-engine-worker-and-protocol)).
- Layout. The libraries find one another through `@loader_path` on macOS and `$ORIGIN` on Linux, so they only need to share a directory. `zig build` installs them to `zig-out/lib/`. `murr-engine` links `libtranscribe` alone and finds it through two rpaths: `@executable_path/../lib` and `@executable_path/../Frameworks` on macOS, for the build tree and the app bundle ([8.1](#81-macos)), and `$ORIGIN/../lib` and `$ORIGIN/../../lib/murr` on Linux, for the build tree and the tarball ([8.2](#82-linux)). The daemon links none of them.
- Backends. On macOS, `libtranscribe` links ggml's CPU and Metal libraries directly. Metal's kernels are embedded in `libggml-metal.dylib` and compiled on the GPU at first use. On Linux, the CPU variants and Vulkan are modules that `transcribe_init_backends_ex` loads from `libtranscribe`'s directory. ggml picks the best CPU variant for the processor at run time, so one engine covers every x86_64 CPU from SSE4.2 up, including those without AVX2 (Handy #537), and every aarch64 CPU from armv8.0. The Vulkan module is opened only when the backend mask allows it ([4.4](#44-engine-worker-and-protocol)).
- Load-time requirements. The macOS libraries link only libc++, libobjc and system frameworks: Accelerate, Foundation, Metal, MetalKit and CoreFoundation. The Linux libraries need glibc symbols up to 2.27, `libstdc++.so.6` with `GLIBCXX_3.4.22` (GCC 6 or later) and `libgcc_s.so.1`, and the Vulkan module also needs `libvulkan.so.1`. These apply to `murr-engine` only; `murr` still links only glibc ([7.4](#74-platform-libraries)).
- Build flags. Upstream's flags apply as released: Release builds, `GGML_NATIVE` off on Apple silicon so that tinyBLAS stays compiled in, and ggml's all-variants CPU build on Linux. murr can't change them. A problem goes upstream, and murr stays on the last good tag until a release fixes it.
- Upgrades. Each upgrade is its own pull request ([RULES.md](RULES.md) R6.7). It changes the version in the bundle URLs and their hashes, updates `c.zig` and its contract values against the new `include/transcribe.h`, runs `zig build test` (which includes the ABI test) and `zig build test-engine` on each target, repeats the audit method in `THIRD-PARTY-LICENSES.md` and updates its list, and reports each bundle's size and `zig build bench` before and after.

### 7.4 Platform libraries

- macOS daemon: CoreFoundation, AudioToolbox, CoreAudio, Carbon (HIToolbox), ApplicationServices. The UI layer adds AppKit, CoreGraphics, ServiceManagement and UserNotifications. `-Dui=false` drops the UI layer and AppKit.
- macOS engine: `libtranscribe.dylib` and the ggml libraries from the bundle, which link libc++, libobjc, Accelerate, Foundation, Metal, MetalKit and CoreFoundation.
- Linux daemon: only glibc is linked at load time. `libpulse-simple`, `libX11`, `libXtst`, `libwayland-client`, `libxkbcommon` and `libei` are loaded with `dlopen` when a backend needs them. A missing library disables only that backend, and `doctor` reports it. D-Bus uses our own client.
- Linux engine: the bundle's libraries, plus `libstdc++.so.6` and `libgcc_s.so.1` at load time. `libvulkan.so.1` is loaded only through the Vulkan module, and without it the engine runs on the CPU.

## 8. Packaging and distribution

### 8.1 macOS

```
murr.app/Contents/
  Info.plist            CFBundleIdentifier from brand.zig, LSUIElement = true,
                        LSMinimumSystemVersion = 15.0, NSMicrophoneUsageDescription
  MacOS/murr            daemon and CLI; hardened runtime; com.apple.security.device.audio-input
  MacOS/murr-engine     worker; hardened runtime; no entitlements
  Frameworks/           libtranscribe.dylib and the ggml dylibs from the bundle, re-signed
  Resources/AppIcon.icns
```

- Signing goes inside out: each dylib in `Frameworks/`, then `murr-engine`, then `murr`, then the bundle. Upstream signs its dylibs ad hoc, and the hardened runtime's library validation loads only libraries signed by Apple or by the executable's own team, so each one is re-signed with our identity. Each step uses `codesign --options runtime --timestamp` with the Developer ID Application certificate. Then `xcrun notarytool submit --wait` and `xcrun stapler staple`. Every release uses the same certificate and bundle ID, which keeps TCC grants across updates.
- Install: a Homebrew cask in our own tap, with `binary "#{appdir}/murr.app/Contents/MacOS/murr"` putting the CLI on the PATH, plus a notarized zip on the release page. Homebrew 5 deprecated unsigned casks and disables casks that fail Gatekeeper from September 2026, so the cask is published only from v0.3, once signing works.
- Launch at login: the menu item calls `SMAppService.mainApp` register or unregister. The app is the daemon, so no separate LaunchAgent plist is needed.
- Updates: `brew upgrade` replaces the bundle at the same path with the same bundle ID and signature. The release checklist installs version N, grants the permissions, upgrades to N+1, then checks that `AXIsProcessTrusted()` is true and that the microphone is still authorized without a prompt.
- Development: sign dev builds with a self-signed code-signing certificate from Keychain Access (`-Dsign-identity="murr dev"`), so grants survive rebuilds. Zig's default ad-hoc signature changes with every build, which resets the grants.

### 8.2 Linux

```
murr-<version>-<arch>-linux.tar.gz
  bin/murr
  libexec/murr/murr-engine
  lib/murr/                             libtranscribe.so, the ggml libraries, CPU variants and the Vulkan module from the bundle
  share/systemd/user/murr.service
  share/applications/murr.desktop
  share/doc/murr/LICENSE, THIRD-PARTY-LICENSES.md
```

- `murr` needs glibc 2.31 or newer and nothing else at load time. `murr-engine` also needs `libstdc++.so.6` (GCC 6 or later) and `libgcc_s.so.1`, which desktop distributions install by default, and uses Vulkan when `libvulkan.so.1` and a GPU driver are present ([7.4](#74-platform-libraries)).
- The x86_64 tarball is about 23 MB compressed, most of it the Vulkan module (43.7 MB unpacked) and the CPU variants (19.3 MB). One engine serves every CPU class, because ggml picks the CPU variant at run time.
- `murr service install` writes a systemd user unit (`ExecStart=<path>/murr daemon`, `Restart=on-failure`), or an XDG autostart entry on systems without systemd.
- `flake.nix` exposes `packages.<system>.default`, built with Zig 0.17.1, and a dev shell. The bundle is a fixed-output fetch, and its libraries are patched with `autoPatchelfHook` against the store's libstdc++ and vulkan-loader. The wrapper sets the library path so the `dlopen` libraries resolve from the Nix store.

## 9. Performance budgets

Measurement method:

- Memory on macOS is `phys_footprint` from `task_info(TASK_VM_INFO)`, the same number the `footprint` tool shows. On Linux it is `Pss` from `/proc/<pid>/smaps_rollup`.
- Memory-mapped model weights are clean file-backed pages and are not counted in `phys_footprint`. The engine benchmark reports mapped bytes separately so the total isn't understated.
- Idle wakeups on macOS come from `top -l 2 -s 60 -pid <pid> -stats pid,idlew`; on Linux, from the change in `voluntary_ctxt_switches` in `/proc/<pid>/status` over 60 s.
- Footprints are sampled after a 60 s settle. Latency benchmarks use the `file:` audio backend and `output.method = "none"`.

| Metric | Initial target | First measured | Enforced from |
| --- | --- | --- | --- |
| Daemon idle footprint, macOS UI build | ≤ 18 MB | v0.3 | v0.5 |
| Daemon idle footprint, headless (macOS and Linux) | ≤ 8 MB | v0.2 | v0.5 |
| Daemon idle wakeups from our code | 0 per minute | v0.2 | v0.5 |
| Daemon binary, ReleaseSmall, stripped, macOS arm64 | ≤ 3 MB | v0.2 | v0.5 |
| Engine binary, `murr-engine` alone, without the bundle's libraries | Baseline from v0.1; growth over 256 KiB fails | v0.1 | v0.5 |
| transcribe.cpp bundle size per target, uncompressed and compressed | Tracked only; v0.6.0: 9.9 MB macOS arm64, 67.2 MB Linux x86_64, 55.4 MB Linux aarch64 | v0.1 | n/a |
| `murr status` round trip | ≤ 5 ms mean | v0.2 | v0.5 (Linux CI) |
| Hotkey press to mic capturing | ≤ 150 ms | v0.2 | Checked manually |
| Release to text injected, warm worker, 5 s clip, default model, M1 | ≤ 500 ms | v0.2 | v0.5 (macOS CI) |
| Extra latency with no worker running (model in page cache) | ≤ 300 ms | v0.2 | v0.5 |
| Engine footprint while loaded, excluding mapped weights | Tracked only | v0.1 | n/a |
| Release to text injected on Vulkan, and the first-run Vulkan pipeline build | Tracked only, on the checklist GPUs; CI has no GPU | v0.8 | n/a |

The targets are estimates from the UI skeleton measurement. Each milestone that first measures a metric replaces its target with the measured baseline plus a margin, and records the result in `docs/benchmarks.md`.

CI follows fx's approach. `bench/budgets.json` holds the thresholds; `bench.yml` builds ReleaseSmall, runs `zig build bench -- --ci`, and fails on a breach. The binary size job compares head with base and fails the daemon on growth over 32 KiB (warning at 16 KiB, fx's thresholds), with a ceiling per target. Changing a ceiling takes its own pull request, and the `ci:size-growth` label overrides a single failure. As fx did, a new budget starts as a warning and becomes a failure in a one-line change once it is stable on the runners.

Size budgets cover only the code murr builds: the daemon and `murr-engine`. The bundle's libraries are upstream's bytes, which murr can't shrink, so their size never fails CI. `zig build bench` records each bundle's size, `docs/benchmarks.md` keeps them per release, and a transcribe.cpp upgrade pull request reports the change for each target ([RULES.md](RULES.md) R2.7).

## 10. Testing

Unit tests run with `zig build test` on both platforms and need no models:

- `trigger`: table-driven over every mode and key sequence, with a fake clock.
- `session`: every state and event pair, iterated at comptime, is either defined or explicitly rejected.
- `supervisor`: fake process and fake clock for backoff, watchdog, idle unload and the CPU fallback from Metal and from Vulkan, after crashes and after a failed load.
- `proto/engine`: frame round trips, plus fuzzing with `zig build test --fuzz`.
- `proto/ipc`: golden JSON.
- `config`: defaults, layering, the override drop rule, migrations, unknown keys.
- `textproc`: replacements, including fuzzy matching.
- `ring`: a concurrent producer and consumer stress test.
- Chord parsing and validation, including the macOS 15 Option-only rule.
- D-Bus marshalling against golden bytes captured with `dbus-monitor`.
- History compaction.
- The catalog: every entry has a SHA-256, a license and a URL with a pinned revision.

Integration tests run on both platforms without models. `tests/e2e.zig` starts the daemon with `tests/fake_engine.zig` (which returns text derived from its input and can crash, hang or delay on command), the `file:` audio backend and `output.method = "none"`. It drives the daemon over the real socket: start, stop, cancel, queued jobs, crash retry, the hang watchdog, idle unload and reload.

Engine golden tests (`zig build test-engine`, with models cached in CI) run each clip in `tests/fixtures/` through `murr-engine` for every family with a catalog entry and require normalized WER under a per-clip threshold. Families outside the catalog are not tested. A silence clip must return `no_speech`, and a non-English clip with `task = "translate"` on Whisper must return English.

`abi_test.zig` checks struct layout against transcribe.cpp ([4.4](#44-engine-worker-and-protocol)), and the build checks the bundle's `contract.json` against `c.zig` ([7.3](#73-engine-libraries)). Both run on each target's own CI runner against the bundle that target ships.

Platform checks are a per-release checklist, with scripted parts in `tests/platform/`:

- macOS: first-run permission flow; grants surviving an in-place update; the pill never taking focus (type in TextEdit while clicking the pill); paste and restore with a clipboard manager running; hotkeys while Secure Event Input is on; `fn` on an Apple keyboard.
- Linux in CI: X11 under Xvfb, where a test client reports the text it receives through XTest and the clipboard; and sway with `WLR_BACKENDS=headless`, covering data-control and virtual-keyboard.
- Linux by hand each release: GNOME and KDE on Wayland, using the VM images listed in `tests/platform/README.md`.
- Vulkan by hand each release, since CI has no GPU: the fixtures on an Intel, an AMD and an NVIDIA GPU with `auto` choosing Vulkan; Vulkan against CPU latency on each; and a machine without `libvulkan.so.1` or a GPU driver, where `auto` runs on the CPU and `doctor` explains why.

## 11. Versioning

The scheme follows Zig's: semantic versioning with `0.MINOR.PATCH` before 1.0.

- The version is set in `build.zig.zon` (`.version`), next to the pinned `.minimum_zig_version`.
- Tags are `vMAJOR.MINOR.PATCH`. Pre-releases use `-rc.N`, for example `v0.3.0-rc.1`.
- A minor bump is a milestone below. Before 1.0, a minor release may change the CLI, the IPC protocol or the config format, with notes in the release.
- A patch bump contains fixes only.

Wire and file formats have their own integer versions: IPC `proto` (sent in `hello`), the engine protocol, `config_version`, and the history record's `v`. At 1.0, IPC proto 1, config version 1 and history v1 are frozen and follow semver after that. The engine protocol is never public, because the daemon and the engine ship together.

## 12. Milestones

```
v0.1 hear ─► v0.2 daemon ─► v0.3 app ─► v0.4 hotkeys ─► v0.5 budgets ─┬─► v0.6 models ─► v0.7 post ─────┐
                                                                      └─► v0.8 linux ──► v0.9 portals ──┴─► v1.0
```

After v0.5, the two branches are independent and can proceed in parallel.

### v0.1.0 "hear" (macOS, CLI only)

- `build.zig` links `murr-engine` against transcribe.cpp's pinned bundles for all three targets and checks their contracts, plus `check-boundaries`. The source build and `check-upstream` are removed.
- CI builds and tests on macOS arm64, Linux x86_64 and Linux aarch64 runners.
- `THIRD-PARTY-LICENSES.md` covers the code every bundled family ports, since the engine now ships all 25.
- `murr-engine` with the engine protocol, `c.zig`, the ABI test, and `--backend` through the backend mask.
- The run loop that `murr once`, `murr transcribe` and later the daemon share: `daemon/loop.zig` and its macOS backend, with SIGINT and SIGTERM through the self-pipe ([4.1](#41-event-loop-and-threads)).
- `murr once` and `murr transcribe` with AudioQueue capture.
- Catalog entries for `whisper-base.en`, `whisper-small` and `silero-vad-v6.2`, and `murr model pull` with SHA-256 checks.
- `bench/` measures the `murr-engine` binary size and each bundle's size, loaded engine footprint excluding mapped weights, spawn-to-loaded time with a warm page cache, a cold page cache and the first-ever Metal shader compile, and latency for the fixture clips.

Exit criteria: fixture clips pass their WER thresholds on Metal and CPU; AudioQueue's 16 kHz conversion matches a reference resampler on WER; all numbers are recorded in `docs/benchmarks.md`.

### v0.2.0 "daemon" (macOS, headless)

- Session, trigger and supervisor, including idle unload, watchdog, backoff and the CPU fallback.
- SIGHUP, SIGCHLD and ignored SIGPIPE on the v0.1 loop.
- IPC server and CLI client.
- Config with overrides, reload and validation.
- Paste with read detection and restore, plus the `type`, `clipboard`, `none` and `command` methods.
- Text replacements, history, sounds, `status --follow`, `doctor`, logging.
- The benchmark harness, with CI budgets in warning mode.

Exit criteria: usable all day through a skhd or Hammerspoon binding to `murr start` and `murr stop`; idle footprint and wakeups measured; the crash and hang tests pass with the fake engine; Carbon hotkeys checked for whether they work without `NSApplication` (this decides what the headless build offers).

### v0.3.0 "app"

- `ui.m`: status item, menu with overrides, pill, permission alerts, the login item.
- The `.app` bundle, signing, notarization, and the cask in our tap.
- CLI auto-start through LaunchServices.

Exit criteria: permissions survive an in-place update; the pill never takes focus; the UI build's idle footprint is measured against the 18 MB target; a text or drawn template icon is measured against the skeleton's SF Symbol figure.

### v0.4.0 "hotkeys"

- Carbon backend with the default chord, hold-or-toggle, the post-processing chord, and Escape while recording.
- Event-tap backend for modifier-only keys (`fn`, `right_option`), with the Input Monitoring flow.
- Chord grammar and validation.

Exit criteria: hold-to-talk works in common apps and while Secure Event Input is on elsewhere; the Input Monitoring flow is documented; no active event tap exists anywhere in the code.

### v0.5.0 "budgets"

- Every budget in [section 9](#9-performance-budgets) set from measured baselines and switched from warning to failure.
- `zig build bench -- --markdown` regenerates the tables in `docs/benchmarks.md`.

Exit criteria: a pull request that regresses any budget fails CI.

### v0.6.0 "models"

- Catalog entries from [4.5](#45-models) for Parakeet and Moonshine, with golden fixtures. Both families are already in the bundle.
- `model list`, `use`, `rm` and `verify`, resumable downloads, and model switching and downloading from the menu.
- Vocabulary passed to the engine, language selection, translate, fuzzy replacements, filler removal.
- The default model chosen by measured WER on the fixtures, latency and loaded footprint, on the reference machine and the smallest Apple silicon Mac available.

Exit criteria: switching models from the menu works without restarting the daemon; the default is chosen and the numbers behind it are recorded.

### v0.7.0 "post"

- Post-processing pipeline with `command` and `llm` steps, profiles, the post chord and `--post`.
- `murr _llm` with the `openai` and `anthropic` formats, key lookup through `api_key_env` and `api_key_command`, timeouts and fallback.

Exit criteria: tested against a local Ollama server and one hosted provider; a failing or timed-out step never loses text.

### v0.8.0 "linux"

- Linux loop, PulseAudio capture and playback.
- X11 backends (hotkey, XTest, selections), wlroots backends (data-control, virtual-keyboard), the opt-in uinput fallback.
- D-Bus client, SNI tray, notifications; the `x11` and `none` hotkey backends.
- The engine on the Linux bundles, with the CPU variant picked at run time on x86_64 and aarch64.
- Vulkan: `engine.backend = "auto"` picks it when a Vulkan GPU is present, with the supervisor's CPU fallback; `doctor` reports the device and the libraries it needs.
- The tarball, the flake and the systemd unit.

Exit criteria: X11 and sway/Hyprland pass the platform checklist; CI runs the Xvfb and headless sway tests; budgets cover Linux; the Vulkan checklist passes on an Intel, an AMD and an NVIDIA GPU, with Vulkan and CPU latency recorded for each; a machine without a Vulkan driver transcribes on the CPU; the engine runs on an x86_64 CPU without AVX2.

### v0.9.0 "portals"

- GlobalShortcuts portal (GNOME 48 or later, KDE).
- RemoteDesktop portal with libei, the Clipboard portal on GNOME, data-control on KDE, and restore tokens.
- The `evdev` hotkey backend.

Exit criteria: GNOME and KDE on Wayland pass the checklist, including hold-to-talk or the documented toggle fallback.

### v1.0.0 "stable"

- IPC proto 1, config version 1 and history v1 frozen.
- README, a man page generated from the command table, and a config reference generated from `schema.zig`.
- A documented Zig upgrade policy.

### After 1.0, not scheduled

- Windows: WASAPI capture, SendInput, a Win32 tray.
- Live partial text with streaming families (Moonshine Streaming, Nemotron streaming) through `transcribe_stream_*`.
- A layer-shell pill on KDE and wlroots.
- seccomp or Landlock confinement for the engine.
- CPU-only Intel Mac builds.
- Per-app post-processing profiles keyed on the frontmost app.

## 13. Risks and open questions

| Risk | Effect | Mitigation, and when it is resolved |
| --- | --- | --- |
| transcribe.cpp is young (0.6; the 0.2 release changed the API) | Upgrades break bindings or the build | Pin the tag and hash; ABI test and contract check; upgrades only in dedicated pull requests. |
| We ship binaries we did not build | A broken or compromised upstream release reaches users | Pinned by tag and Zig content hash; upgrades only in reviewed pull requests that run `test-engine` on each target; upstream builds the bundles in public CI from the tagged source. |
| Upstream stops publishing a bundle for one of our targets, or changes its layout | No engine for that target at a new tag | The contract check fails the build on a header or layout change; stay on the last good tag and raise it upstream. |
| Upstream's build flags differ from what murr would choose | A slower CPU path or a missing feature | v0.1's engine benchmarks record the bundle's CPU and Metal numbers; problems go upstream, since murr does not patch or rebuild ([7.3](#73-engine-libraries)). |
| First-ever Metal shader compile takes seconds | Slow first dictation after install | Measured in v0.1 with the source build: 4.5 to 5 s on an M5 the first time an engine build runs, then about 15 ms, because macOS caches compiled shaders per binary. Re-measured in v0.1 with the bundle's `libggml-metal.dylib`, to learn whether the cost now recurs only on a transcribe.cpp upgrade. If it matters, warm up once at first daemon start. |
| First-run Vulkan pipeline build may take seconds | Slow first dictation on a Linux GPU | Measured in v0.8 on the checklist GPUs, with the same warm-up option as Metal. |
| Vulkan driver bugs, or integrated GPUs slower than the CPU for small models | Crashes, hangs or slower dictation on some Linux machines | A CPU spawn never registers Vulkan; the supervisor falls back after crashes or a failed load; the v0.8 checklist measures Vulkan against CPU on Intel, AMD and NVIDIA; `engine.backend = "cpu"` overrides. If a tested GPU is slower, revisit what `auto` picks. |
| The Linux engine needs the system's C++ runtime (`libstdc++.so.6`, GCC 6 or later) | The engine doesn't start on a system without it | Desktop distributions install it; `doctor` checks it; the tarball's requirements say so. |
| Bundled families port code under other licenses, such as NVIDIA NeMo's (Apache-2.0) in sortformer and Sleef's (BSL-1.0) in nemotron3_diar and cohere_v2, and upstream's `THIRD-PARTY-LICENSES.md` lists only ggml, Silero VAD and miniz | Incomplete attribution in what murr redistributes ([RULES.md](RULES.md) R8.5) | v0.6.0's bundles are audited in `THIRD-PARTY-LICENSES.md`, which also records the method each upgrade repeats ([7.3](#73-engine-libraries)). One port is open there: parakeet's long-audio segmenter ports kestrel, which names no license. |
| The Linux tarball grows to about 23 MB compressed on x86_64 | Larger download | Tracked per release ([9](#9-performance-budgets)); the Vulkan module is most of it. |
| Worker spawn and load latency | Slower first dictation after an idle unload | Overlaps with speech; measured in v0.1 and v0.2; `engine.idle_secs` and `engine.preload` let users trade memory for latency. |
| Carbon hotkeys without `NSApplication` | Headless macOS build without the default hotkey | Checked in v0.2; the fallback is the event tap or CLI binds. |
| macOS 15 rejects Option-only Carbon chords (reported fixed in 15.2, still intermittent) | User chords fail to register | Validation requires Ctrl or Cmd for Carbon; other chords go to the event tap. |
| The Globe key's emoji picker can't be suppressed by a listen-only tap | `fn` users see the picker | Document the System Settings change. |
| GNOME has no data-control protocol | Paste on GNOME | Clipboard portal (checked in v0.9), libei typing, then uinput. |
| GlobalShortcuts `Deactivated` may not mean key release | No hold-to-talk on GNOME or KDE | Checked in v0.9; toggle fallback. |
| SNI on GNOME needs an extension | No tray on stock GNOME | Status stream and notifications; documented. |
| xdg-desktop-portal-wlr has no keyboard RemoteDesktop or EIS | n/a on wlroots | wlroots already uses virtual-keyboard. |
| Homebrew cask policy requires signing and notarization | No unsigned cask | Cask from v0.3 only. |
| Apple SDK license | No cross-compiling macOS from Linux | Build on macOS runners. |
| Zig churn: 0.18 will change std and the build system again | Upgrade cost | Pin; one upgrade per pull request; budget the time. |
| Zig 0.17 supports macOS 15 or later only | Sonoma users excluded | Accepted. |
| Models hosted under huggingface.co/handy-computer | URLs or revisions could move | Pinned revisions and SHA-256; `model.paths` and direct `.gguf` paths. |
| x86 CPUs without AVX2 (Handy #537) | SIGILL | The bundle's `x64` and `sse42` CPU variants, chosen by ggml at run time; checked in v0.8. |
| Model licenses (Parakeet is CC-BY-4.0, which requires attribution) | Compliance | License in the catalog, printed on pull and in `model list`, listed in the credits. |

## 14. Name

The project is named murr, a short form of "murmur". `handyz` was its working name until 2026-12-18. Handy's README says: "Handy is open-source software, but the Handy name, logo, icon, and brand assets are not open-source. Unofficial forks, rewrites, and redistributions must use their own branding and must not imply endorsement or affiliation."

Binary names, directory names and the socket path come from `src/brand.zig`, and the package name from `build.zig.zon`. The bundle ID and the icon arrive with the app bundle in v0.3, before any tag is published.

## 15. Credits

murr exists because of [Handy](https://github.com/cjpais/Handy) by CJ Pais and its contributors (MIT). Handy defined the workflow, showed that local dictation can be fast and accurate, and worked through most of the hard problems first. Parts of this design taken from Handy:

- Press a key, speak, get pasted text, with audio that never leaves the machine.
- Hold-or-toggle activation with a 300 ms threshold.
- Inference in a supervised child process with crash recovery and a CPU fallback (PR #2208).
- Waiting for proof that the target app read the clipboard before restoring it, Handy's Reliable Paste (issue #502).
- Carbon hotkeys for when Secure Event Input silences event taps (#1578).
- Shift+Insert as the Linux paste default, and setting PRIMARY as well.
- The model unload timeout and its five-minute default.
- Passing custom words to the engine's vocabulary API (PR #2284), and fuzzy word replacement.
- The transcription hook, which pipes text through a user command before pasting.
- Handy's troubleshooting docs and issue tracker, which document the Wayland, macOS permission and overlay focus problems this design plans for.

Code ported from Handy keeps its MIT copyright notice in the file header and is listed in `THIRD-PARTY-LICENSES.md`. murr is an independent project and is not affiliated with or endorsed by Handy.

Other projects this depends on or learned from:

- [transcribe.cpp](https://github.com/handy-computer/transcribe.cpp) (MIT), the inference engine, and the GGUF conversions at [huggingface.co/handy-computer](https://huggingface.co/handy-computer), each checked for WER against its reference implementation.
- [ggml](https://github.com/ggml-org/ggml) by Georgi Gerganov and contributors (MIT).
- Code that transcribe.cpp vendors or ports, listed with its licenses in `THIRD-PARTY-LICENSES.md`: [NVIDIA NeMo](https://github.com/NVIDIA-NeMo/NeMo) (Apache-2.0); Hugging Face [transformers](https://github.com/huggingface/transformers), [tokenizers](https://github.com/huggingface/tokenizers) and [spm_precompiled](https://github.com/huggingface/spm_precompiled) (Apache-2.0); [PyTorch](https://github.com/pytorch/pytorch) (BSD-3-Clause) and [torchaudio](https://github.com/pytorch/audio) (BSD-2-Clause); [Sleef](https://github.com/shibatch/sleef) (BSL-1.0); [whisper.cpp](https://github.com/ggml-org/whisper.cpp) and [llama.cpp](https://github.com/ggml-org/llama.cpp) (MIT); [miniz](https://github.com/richgel999/miniz) (MIT); and the [Unicode Character Database](https://www.unicode.org/ucd/) (Unicode-3.0).
- Code that ggml carries or compiles in, listed there too: [llamafile](https://github.com/mozilla-ai/llamafile)'s tinyBLAS (MIT), [YaRN](https://github.com/jquesnelle/yarn) (MIT), [Arm Optimized Routines](https://github.com/ARM-software/optimized-routines) (MIT OR Apache-2.0 WITH LLVM-exception), [OpenVINO](https://github.com/openvinotoolkit/openvino) (Apache-2.0), [FP16](https://github.com/Maratyszcza/FP16) (MIT), and Khronos' [Vulkan-Headers](https://github.com/KhronosGroup/Vulkan-Headers) (Apache-2.0) and [SPIRV-Headers](https://github.com/KhronosGroup/SPIRV-Headers) (MIT).
- Model authors: [Whisper](https://github.com/openai/whisper) by OpenAI (MIT), [Parakeet](https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3) by NVIDIA (CC-BY-4.0), [Moonshine](https://github.com/moonshine-ai/moonshine) by Moonshine AI (MIT for the models in our catalog), and [Silero VAD](https://github.com/snakers4/silero-vad) by the Silero team (MIT).
- [fx](https://github.com/vercel-labs/fx) by Vercel Labs (Apache-2.0), for the practice of publishing performance budgets and enforcing them in CI.
- [zig-toml](https://github.com/sam701/zig-toml) by sam701 (MIT).
- [Zig](https://ziglang.org) and its contributors.

## Sources

- Handy: https://github.com/cjpais/Handy (v0.10.3; `src-tauri/src`, `catalog/catalog.json`, README brand notice)
- transcribe.cpp: https://github.com/handy-computer/transcribe.cpp (v0.6.0; `include/transcribe.h`, `include/transcribe/vad.h`, `src/transcribe-arch.cpp`, `ggml/UPSTREAM`; release assets `transcribe-native-0.6.0-*.tar.gz` and their `contract.json`; `.github/workflows/python-wheels.yml`, `scripts/ci/extract_native_bundle.py`)
- Handy-hosted models: https://huggingface.co/handy-computer
- fx budgets: https://github.com/vercel-labs/fx (`.github/workflows/bench.yml`, `binary-size.yml`, `scripts/binary-size-ceilings.json`)
- Zig releases: https://ziglang.org/download/index.json; supported macOS range in `lib/std/Target.zig` of Zig 0.17.1
- macOS 15 Carbon hotkey restriction: https://developer.apple.com/forums/thread/763878
- TCC responsible process for command-line tools: Apple Developer Forums threads 701094 and 731504
- Event tap and Accessibility revocation hang: Apple Developer Forums thread 844416
- Wayland protocol support tables: https://wayland.app
- XDG portals: https://flatpak.github.io/xdg-desktop-portal/docs/
- macOS SDK paths with explicit deployment targets in Zig: https://github.com/jackielii/skhd.zig
- Homebrew 5.0.0 cask signing policy: https://brew.sh/blog/5.0.0
- Pasteboard markers: http://nspasteboard.org
