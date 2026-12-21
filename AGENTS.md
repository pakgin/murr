# AGENTS.md

murr runs all day on other people's machines: Macs with different keyboards and permission states, and Linux desktops from X11 to GNOME on Wayland. Design and test changes for that whole range, not for one setup.

Read [RULES.md](RULES.md) first. It takes precedence over this file and over [ROADMAP.md](ROADMAP.md). Cite rule IDs in plans, reviews, commits, and pull requests. Only the repository owner can request changes to `RULES.md`, and no agent marks a pull request that changes it ready or merges it (R0.1).

[ROADMAP.md](ROADMAP.md) is the design: decisions, processes, modules, protocols, config, budgets, and milestones. Read the sections for the module you touch before changing it. [docs/benchmarks.md](docs/benchmarks.md) holds the measurements.

## What we are building

A local dictation tool. The user holds a hotkey, speaks, and the text appears in the focused app. A small daemon (`murr`) owns audio, hotkeys, UI, the socket, and text output. A separate worker (`murr-engine`) runs transcribe.cpp, and exits when idle.

Weigh every change against these properties:

- Idle cost. With nothing happening, the daemon holds no model, runs no timers, and uses almost no memory or CPU (R2.1).
- Fast start. Recording begins when the key goes down, whether or not the worker is ready (R2.2).
- No lost text. A transcript always reaches the app, the clipboard, or history, and the user's clipboard comes back after a paste (R3.3, R3.4).
- Local and private. Audio stays on the machine, and nothing phones home (R4.1, R4.2).
- Least permission. Ask the OS for as little as works (R4.7).
- Scriptable. Everything the menu can do, the CLI and the socket can do too (R1.4).

Before implementing a change, ask whether it keeps the dictation loop fast and reliable and the idle cost near zero. Test the whole loop, from key press to pasted text, not only the component you changed.

## Status

The repository holds the design and a build skeleton: `zig build` produces stub `murr` and `murr-engine` executables, `murr-engine` links transcribe.cpp and ggml's CPU and Metal backends, and `murr version` is the only command. Most commands and paths in this file describe the target layout in `ROADMAP.md`. When something doesn't exist yet, create it where `ROADMAP.md` puts it instead of inventing another layout. Don't document a command in `README.md` before it exists. Update this table in the change that moves a milestone.

| Milestone | Scope | Status |
| --- | --- | --- |
| v0.1 hear | `build.zig` for transcribe.cpp and ggml, `murr-engine`, the run loop, `murr once`, `murr transcribe`, `model pull`, engine benchmarks | in progress: transcribe.cpp builds with CPU and Metal, and `check-upstream` and `check-boundaries` run in CI |
| v0.2 daemon | Session, trigger, supervisor, IPC and CLI, config, paste, history, cues, `status --follow`, `doctor` | not started |
| v0.3 app | Menu bar item, pill, signed and notarized `.app`, Homebrew cask | not started |
| v0.4 hotkeys | Carbon and event-tap backends | not started |
| v0.5 budgets | CI budgets enforced | not started |
| v0.6 models | Parakeet, Moonshine, catalog, vocabulary, translate | not started |
| v0.7 post | Command and LLM post-processing | not started |
| v0.8 linux | X11, wlroots, D-Bus, tray, tarball, Nix flake | not started |
| v0.9 portals | GNOME and KDE through portals and libei | not started |
| v1.0 stable | Frozen formats, generated docs | not started |

## Map every path first

Before diagnosing, proposing, or editing, map the paths the change affects. One failing path shows a symptom, not the scope.

1. Write the user's goal in one sentence, and what must be true on every path. Separate verified constraints from assumptions.
2. List every entry point that reaches the behavior: each hotkey backend, the CLI, the menu, the pill buttons, the socket, `once` and `transcribe`, and the status stream.
3. Trace each one from input through the owning module to the visible result and the saved state. Follow the other routes too: cancel, a worker that crashes, hangs, or is still loading, idle unload, config reload, a missing permission, and a device unplugged while recording.
4. Check both platforms. On Linux, check each session type the change touches: X11, wlroots, KDE, and GNOME.
5. Record one row per path: `entry point → owner → outcome | path:line | expected vs. observed | how verified`.

For a bug, reproduce the symptom first, then trace back to the first step where correct input produces wrong output, and look for the same faulty decision on other paths. For timing problems (the hold threshold, paste and restore, worker startup), compare the logs of a failing and a working run. Timestamps alone don't prove a cause.

If a product decision is still open, explain the tradeoffs and ask before implementing it.

### Adding a feature

Answer these before writing code:

1. Which module owns it (see the [ownership map](#ownership-map))? If none fits, does it need a new one (R8.3)?
2. Does it run while idle, or between the key press and the microphone opening (R2.1, R2.2)? What does it cost there?
3. Does it need a config key, an IPC command, a CLI flag, or a status field? Which protocol or format version does it touch (R5.1, R5.3)?
4. Does it behave differently per platform or per Linux session type? Which backends need it?
5. Does it need an OS permission (R4.7)?
6. Which tests and fuzz targets land with it (R7.1, R3.2)? Which budget could it move (R2.7)?

Get approval before adding any dependency (R6.1).

## Build and test

Run commands from the repository root with Zig 0.17.1, which `build.zig.zon` and `mise.toml` pin. The commands exist from v0.1 unless a later milestone is noted.

| Task | Command |
| --- | --- |
| Build both executables | `zig build` |
| Release build | `zig build -Doptimize=ReleaseSmall` |
| Headless macOS daemon | `zig build -Dui=false` |
| Unit and integration tests | `zig build test` |
| Tests matching a name | `zig build test -Dtest-filter='hold_or_toggle'` |
| Golden engine tests (downloads models) | `zig build test-engine` |
| Fuzz | `zig build test --fuzz` |
| Engine source lists against upstream (R6.7) | `zig build check-upstream` |
| Daemon has no inference code (R1.3) | `zig build check-boundaries` |
| Benchmarks | `zig build bench` (daemon numbers from v0.2) |
| Format check (skips hidden directories such as `.zig-cache`) | `zig fmt --check .` |
| macOS app bundle | `zig build app -Dsign-identity="murr dev"` (v0.3) |
| Transcribe a file | `./zig-out/bin/murr transcribe tests/fixtures/<clip>.wav` |
| Run the daemon in the foreground | `./zig-out/bin/murr daemon --foreground` (v0.2) |

Give a test a distinctive name, filter on it, and check that the intended tests ran.

## Declaring work ready

Don't call work ready, done, or complete until you have run the freshly built binary from this checkout (`./zig-out/bin/murr`, never an installed copy) and exercised the change on its happy path. Passing tests are necessary, not sufficient.

1. `zig build` succeeds, `zig fmt --check` is clean, and `zig build test` passes.
2. Focused tests for the changed paths pass, and every path you mapped has a before and after result.
3. Exercise the change:
   - Engine or model changes: run `murr transcribe` on the fixtures, once on Metal and once with `--backend cpu`.
   - Daemon changes: run `murr daemon --foreground` with `audio.device = "file:<fixture>"` and `output.method = "none"`, drive it with `murr start`, `murr stop`, and `murr status --follow`, and read the log.
   - UI, hotkey, paste, and permission changes need a real desktop session. If you can't run one, say so and ask the user to verify.
4. Confirm there was no crash, stderr and the log have no errors, and the behavior matches what you are about to report.
5. For a performance or size change, report the measured before and after from `zig build bench`, on the same target with the same build options.

If you can't run the binary, a display, or the target platform, say so and ask the user to verify. "The tests pass" does not replace running it.

## Working on someone's machine

murr uses the microphone, the clipboard, and synthetic key events. On a developer's machine, those interfere with what the developer is doing.

- Don't open the microphone, post key events, or change the clipboard on the user's machine without asking. Runs you start yourself use the `file:` audio backend and `output.method = "none"`.
- Don't reset or edit privacy permissions (`tccutil reset`, System Settings), and don't add the user to the `input` group.
- Don't run `murr service install` or change login items without asking.
- Sign macOS dev builds with a stable self-signed identity (`-Dsign-identity`). Zig's default ad-hoc signature changes on every build, so TCC treats each build as a new app and the permission grants stop applying.
- Run Linux injection tests under Xvfb or headless sway, never in the user's session.

## Code style

- Format with `zig fmt`. Use `camelCase` for functions, `snake_case` for variables, fields, and files, and `PascalCase` for types. Use `pub` only for declarations used outside the file.
- Put the unit in the name: `_ms`, `_secs`, `_bytes`, `_samples` (R1.7).
- In `ui.m`, use ARC, AppKit, and Core Graphics only (no SwiftUI, no web views). Prefix every exported function with `ui_` and declare it in `ui.h`.
- Write `murr` in lowercase except in exact identifiers. CLI flags are kebab-case. Config keys and JSON fields are `snake_case`.
- No emoji in code, output, or docs, except when quoting an OS label exactly. Don't use a double hyphen as a dash in prose.
- Treat any fixture, log, or screenshot you plan to commit as public: synthetic data, CC0 audio, and paths like `/Users/example/` (R4.8). Don't commit `zig-out/`, `.zig-cache/`, `zig-pkg/`, models, or recordings.

## Architecture

There are two executables. `murr` is the daemon, the CLI, and the UI, and it never links inference code (R1.3). `murr-engine` is the worker. `ROADMAP.md` sections 3 and 4 describe both, and section 6 has the full repository layout.

### Ownership map

Paths in this table are relative to `src/`.

| Change | Owner and boundary |
| --- | --- |
| Argument parsing, dispatch | `main.zig`. Wiring only (R1.2). |
| Product name, bundle ID, directories, socket name | `brand.zig` only (R1.7). |
| Error codes seen by users, IPC clients, and `doctor` | `errors.zig`. |
| Run loop: file descriptors, one-shot timers, wake | `daemon/loop.zig` declares it; `platform/<os>/loop.zig` implements it. |
| Recording state and the job queue | `daemon/session.zig`. |
| Hold, toggle, and hold-or-toggle timing | `daemon/trigger.zig`. Pure (R1.6). |
| Worker lifecycle: spawn, idle unload, watchdog, backoff, CPU fallback | `daemon/supervisor.zig`. Its decisions are pure functions; the supervisor runs the effects. |
| Daemon and worker wire format | `proto/engine.zig`, shared by both executables (R1.4). |
| Socket protocol | Types in `proto/ipc.zig`; `daemon/ipc_server.zig` serves it and `cli/client.zig` connects to it. |
| transcribe.cpp calls | `engine/` only. Externs in `engine/c.zig`; `engine/abi_test.zig` pins struct layouts. |
| Config keys and defaults | `config/schema.zig`. Parsing and layering in `config/load.zig`, upgrades in `config/migrate.zig` (R5.4, R5.5). |
| Config, state and model directories | `config/paths.zig`, the only reader of `HOME` and the XDG variables (R5.4). |
| Model catalog and downloads | `models/`. |
| Text rules after transcription | `daemon/textproc.zig`. |
| Post-processing steps | `daemon/postprocess.zig`. The LLM client runs as `murr _llm` from `llm/client.zig`. |
| History | `daemon/history.zig`. |
| Cues and status events | `daemon/feedback.zig`. |
| Audio capture | Interface in `audio/capture.zig`, ring in `audio/ring.zig`, backends in `platform/<os>/`. |
| Paste, type, clipboard | Interface and paste sequence in `inject/inject.zig`; backends in `platform/<os>/`. |
| Hotkeys and chord grammar | `hotkey/hotkey.zig`; backends in `platform/<os>/`. |
| macOS UI | `platform/macos/ui/ui.m` behind `ui.h` (R1.5). |
| Linux session detection and backend choice | `platform/linux/session.zig`. |
| D-Bus, tray, portals, notifications | `platform/linux/dbus/`. |
| Optional Linux libraries | `platform/linux/dl.zig`. Nothing else calls `dlopen`. |

### Processes and threads

- The core thread owns all daemon state and never blocks (R2.4). Other threads only move bytes and call `loop.wake()`.
- The audio callback copies samples into the ring and wakes the loop, nothing else (R2.3).
- Only `daemon/supervisor.zig` spawns the worker. Only `daemon/postprocess.zig` and `models/` spawn helpers. Every child is reaped through the loop, and shutdown stops all of them (R3.9).
- The daemon has no repeating timers. While recording, the pill redraw and the level stream use one-shot timers that re-arm themselves, and they stop when recording stops (R2.1).

### Adding a CLI or IPC command

1. Add the request and result types to `proto/ipc.zig` and the handler to `daemon/ipc_server.zig`. New error codes go in `errors.zig`.
2. Add the subcommand to `cli/commands.zig`, rendering text and `--json` from one value (R5.2).
3. If the menu offers the action, its item calls the same handler (R1.4).
4. Update `--help` and the command table in `ROADMAP.md` section 4.12 (R5.1).
5. Add an integration test to `tests/e2e.zig`.

### Adding a config key

1. Add the field and its default to `config/schema.zig`, in `snake_case` with its unit (R1.7).
2. Validate it in `config/load.zig`, and decide what a reload does with it: apply it at once, after the current job, or at the next recording.
3. A rename or type change adds a step to `config/migrate.zig`, with a test.
4. Update the example config in `ROADMAP.md` section 4.13 (R5.1).

### Adding a platform backend

1. Implement the generic module's interface under `platform/<os>/` (R1.5).
2. On Linux, add the backend to the selection and fallback chain in `platform/linux/session.zig`, load its libraries through `dl.zig`, and make `doctor` report whether it is available.
3. Use the least permission that works (R4.7), and document what the backend asks for.
4. Add it to the platform checklist in `tests/platform/`.

### Changing the engine protocol

Bump the version in `proto/engine.zig`, change both sides in the same commit, and add a frame round-trip test and fuzz inputs for the new messages (R3.2, R5.3). Update the message table in `ROADMAP.md` section 4.4.

### Upgrading transcribe.cpp or Zig

Each upgrade is its own pull request (R6.7).

- transcribe.cpp: `zig fetch --save` the new tag, run `zig build check-upstream` and fix the source lists in `build/` (a file murr never compiles goes in that build file's `upstream_skipped`, with the reason), run `zig build test` (if its ABI test fails, compare `src/engine/c.zig` with the headers, then update `transcribe_abi_hash` there) and `zig build test-engine`, and compare `zig build bench` before and after.
- Zig: change `build.zig.zon`, `mise.toml`, and CI together, then fix deprecations. Read the release notes first: the standard library and the build system change between minor versions.

### Adding a model or a family

- A catalog entry in `models/catalog.zon` needs a pinned revision, SHA-256, size, license, and capabilities. Check that the license allows listing the model, and record any attribution it requires (Parakeet is CC-BY-4.0).
- A new family goes into the default `-Dfamilies` in `build/transcribe.zig`, gets golden fixtures in `tests/fixtures/`, and records its WER, latency, and footprint in `docs/benchmarks.md`.

## Zig conventions

- When unsure of a standard library or build API, read the source of the pinned Zig (`lib/std/` under `zig env`'s `lib_dir`) instead of recalling an older version. The standard library changed in 0.15 (`std.Io.Reader` and `Writer`), 0.16 (`std.Io` passed everywhere), and 0.17 (the build runner and translate-c).
- Pass `std.Io` and allocators explicitly, and document who owns returned memory. Each job gets an arena that is freed when the job ends. Use `errdefer` after every step that acquires something, so a later failure can't leak it.
- Don't use `@cImport`. Declare C functions as hand-written `extern` declarations in the module that calls them, and pin struct layouts with a test wherever the library offers ABI queries, as `engine/abi_test.zig` does.
- Return errors; never panic on a runtime condition. Map errors that users see to codes in `errors.zig`.
- Put `test` blocks in the file they cover. Use `std.testing.allocator` to catch leaks, a fake clock for timing, and `std.testing.tmpDir()` for files.

## Testing

- `zig build test` runs the unit and integration tests without models, network, microphone, or display (R7.2). Integration tests start the daemon with `tests/fake_engine.zig` and the `file:` audio backend, and drive it over the real socket.
- `trigger`, `session`, and `supervisor` each have a table test over every state and event pair (R7.5).
- Every decoder of outside bytes has a fuzz target (R3.2). Commit a failing input together with its fix.
- `zig build test-engine` needs downloaded models. CI runs it with a model cache; it is not part of `zig build test`.
- Behavior that CI can't reach (permissions, focus, real keyboards, GNOME and KDE) is on the per-release checklist in `tests/platform/` (`ROADMAP.md` section 10).

## Commits and pull requests

- Only commit, push, or open a pull request when asked. Read the whole diff first (R8.1).
- Commit messages are `type(scope): summary`, for example `feat(engine): stream audio into the VAD`. Types are `feat`, `fix`, `perf`, `refactor`, `test`, `docs`, `build`, `ci`, and `chore`. The scope is the module (`engine`, `supervisor`, `inject`, `config`, `macos`, `linux`) or `repo`.
- Cite rule IDs in the body when a change exists because of a rule, or touches one.
- One change does one thing (R8.2). A structural change updates `ROADMAP.md` and shows a before and after Mermaid diagram (R8.3).
- Open pull requests as drafts until Declaring work ready holds.
- A change to `RULES.md` needs the owner's approval (R0.1).

## Documentation

- `ROADMAP.md` is the target design. Keep it true: when a change alters a decision, table, limit, protocol, or flow, update it in the same change.
- `docs/benchmarks.md` holds measurements only. Update it from `zig build bench` output, with the machine, date, and build options, never with estimates.
- `README.md`, once it exists, describes only what exists.
- When murr takes something new from Handy or another project, add it to the credits in `ROADMAP.md` section 15 (R8.5).

## What not to do

- Don't link transcribe.cpp, ggml, or C++ into `murr`, and don't import `engine/` from daemon code (R1.3).
- Don't add a repeating timer, a polling loop, or a thread that runs while idle (R2.1).
- Don't block the core thread, or allocate or lock in the audio callback (R2.3, R2.4).
- Don't call wtype, ydotool, xdotool, or similar tools from a default code path. They are reachable only through `output.method = "command"`.
- Don't create an active event tap (R4.7).
- Don't write `config.toml` (R5.5), and don't rewrite a model file in place (R3.6).
- Don't log API keys or audio, or transcript text above `debug` (R4.6).
- Don't use Handy's name, logo, or assets (R8.5).
- Don't add a dependency, a setting, or a background process without discussion (R6.1, R6.3).

## Maintaining this guide

Keep this file short enough to read in full. Once code exists, keep task-specific procedures beside the code they cover and link to them from here. When a milestone lands, update Status and replace target descriptions with what exists.
