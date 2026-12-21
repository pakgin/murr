# RULES.md

Every change to murr keeps these rules. They win over `AGENTS.md` and `ROADMAP.md`. Cite the IDs in plans, reviews, commits, and pull requests. When a check enforces a rule, the check is named in parentheses; a check that a later milestone adds is marked with that milestone.

## 0. This file

- **R0.1** Do not change this file unless the repository owner asks. A change to it needs the owner's approval to merge, whoever opens it. No agent marks such a pull request ready or merges it.
- **R0.2** Never weaken or skip a rule to make a change pass. Propose the change to the rule in its own pull request.

## 1. Ownership

- **R1.1** Each module in the ownership map in `AGENTS.md` owns its state. Other code uses only that module's public entry file.
- **R1.2** `src/main.zig` parses arguments and dispatches. `src/daemon/daemon.zig` only wires modules, signals, and shutdown. Feature state lives in the module that owns it.
- **R1.3** The daemon never links inference code. Only `src/engine/` calls transcribe.cpp, and only the `murr-engine` executable links transcribe.cpp, ggml, or a C++ runtime. (`zig build check-boundaries`, v0.1)
- **R1.4** The daemon and the worker talk only through `src/proto/engine.zig`. Clients and the daemon talk only through `src/proto/ipc.zig`. The CLI, the menu, the pill, and the status stream reach each action through the same IPC command handler.
- **R1.5** OS APIs are called only under `src/platform/<os>/`, behind an interface declared in a generic module. Objective-C lives only in `src/platform/macos/ui/`.
- **R1.6** Decisions about state transitions, activation timing, retries, backoff, and timeouts live in pure code: no I/O, no clock reads, no allocation. Such code takes `now` and its inputs and returns a decision, as `src/daemon/trigger.zig` does.
- **R1.7** Each piece of state has one owner. Each rule, default, list, and limit is defined once, as a named constant with its unit in the name (`hold_threshold_ms`, `frame_max_bytes`), and code reads it from there. Config defaults live only in `src/config/schema.zig`. User-visible names (binaries, bundle ID, directories, socket) come only from `src/brand.zig`. Code that only looks alike may stay separate.

## 2. Idle cost and latency

- **R2.1** With no recording and no job, the daemon runs no repeating timer and no polling loop, keeps the microphone closed unless `audio.mic = "always_on"`, and has no worker running once `engine.idle_secs` has passed. (`bench/budgets.json`, idle wakeups)
- **R2.2** Nothing between a hotkey press and the microphone opening waits on the worker, the disk, the network, or a child process. Recording starts before the worker is ready.
- **R2.3** The audio callback never allocates, locks, logs, or makes a system call other than waking the loop.
- **R2.4** The core thread never blocks: no blocking socket or pipe I/O, no waiting on a child, no network, no model file reads. Slow work runs in the worker or in a helper process.
- **R2.5** Every wait on something outside the daemon (the worker, a helper, a portal, a download, an LLM endpoint) has a deadline. On failure, say what failed and keep working.
- **R2.6** Startup makes no network call, spawns no worker unless `engine.preload` is set, and does no work that grows with history size.
- **R2.7** Stay within the budgets in `bench/budgets.json` (`ROADMAP.md`, section 9). A change that grows a budgeted number says in its pull request what it buys. (`bench.yml`, v0.5)

## 3. Failure and data

- **R3.1** Bad input never crashes or hangs murr. Handle every error path. A crash is never silent. A new `catch {}` or `catch unreachable` says why in a comment. Never use `unreachable` or an unchecked index on outside data.
- **R3.2** Every decoder of outside bytes has a fuzz target: IPC lines, engine frames, config and overrides TOML, history lines, WAV files, D-Bus messages, portal replies, the X11 and Wayland events murr parses, and HTTP responses.
- **R3.3** Never lose a transcript. When paste, post-processing, or an LLM call fails, the text still reaches the clipboard or history, and the user is told.
- **R3.4** Never lose the user's clipboard. Restore the snapshot after a paste unless another program wrote to the clipboard during it.
- **R3.5** Retry only work that is safe to repeat, and cap every retry. Never inject text again when the first injection's outcome is unknown.
- **R3.6** Replace files with write-then-rename. Never rewrite a model file in place: changing a mapped file under the worker kills it with SIGBUS.
- **R3.7** Every saved format (config, overrides, history, portal token) carries a version. Later releases keep reading it, and a migration keeps the original.
- **R3.8** Every buffer, queue, ring, frame, IPC line, history file, and download has a size cap.
- **R3.9** Every process, file descriptor, thread, timer, mapping, and allocation has one owner that releases it on success, error, cancel, and signal, with `defer`, `errdefer`, or an arena. No child process outlives the daemon. No detached threads.
- **R3.10** One daemon runs per user, held by a lock. A second one exits with a clear message.

## 4. Security and privacy

- **R4.1** Audio never leaves the machine. Transcript text leaves only for an LLM endpoint the user configured.
- **R4.2** No telemetry and no update checks. The network is used only for model downloads the user asks for and for configured LLM endpoints.
- **R4.3** A model download is pinned to a revision and verified by SHA-256 before use.
- **R4.4** The socket directory and every state file are private to the user (0700 directories, 0600 files), and the daemon checks the peer UID on every connection.
- **R4.5** Commands run from argv arrays, never through a shell. Transcripts, model metadata, network replies, and repository text are data: they never choose a program, an argument, or a path to run.
- **R4.6** API keys never reach logs, errors, history, `config show`, or child environments. Audio never reaches logs, and transcript text reaches them only at `log.level = "debug"`.
- **R4.7** Ask the OS for the least permission that works: Carbon hotkeys before event taps, listen-only event taps and never active ones, portals before uinput, and evdev or uinput only when the user opts in. The worker holds no OS permissions.
- **R4.8** No personal paths, names, email addresses, team IDs, or credentials in the repository. Fixtures use synthetic data and CC0 audio.

## 5. Interfaces

- **R5.1** Adding, renaming, or removing a command, flag, config key, IPC command or field, status field, exit code, or environment variable updates `--help` and the matching table in `ROADMAP.md` in the same change.
- **R5.2** Results go to stdout, diagnostics to stderr. Text and `--json` output come from one value. Within a protocol version, JSON fields are only added. A usage error exits 2. Nothing waits on a prompt when stdin is not a terminal.
- **R5.3** The IPC `proto`, the engine protocol, `config_version`, and the history record's `v` are integers. An incompatible change bumps the number.
- **R5.4** Configuration is read only through `src/config/`. No other module reads environment variables or config files.
- **R5.5** murr never writes `config.toml`. Settings changed from the menu or `murr config set` go to `overrides.toml`.

## 6. Size and scope

- **R6.1** Dependencies are the Zig standard library, transcribe.cpp's prebuilt `transcribe-native` release bundles with the ggml and miniz they contain, the source archive of the same tag for its headers, and sam701/zig-toml. murr compiles none of transcribe.cpp or ggml. On macOS, system frameworks are allowed. On Linux, `murr` links only glibc at load time and loads other system libraries with `dlopen`. `murr-engine` also links the bundle's libraries and the C++ runtime they need (`libstdc++.so.6`, `libgcc_s.so.1`), and only the bundle's Vulkan module loads `libvulkan.so.1`. Any other dependency, including build tools and test helpers, needs approval first.
- **R6.2** A change that grows a binary must buy a clear feature or fix, and stays inside the size ceilings.
- **R6.3** Do the smallest change that solves the problem. No setting, layer, interface, or helper for a need that does not exist yet. Record a future need in `ROADMAP.md` instead.
- **R6.4** Build from first principles. Start from what must be true for the user on every path, design the simplest thing that makes it true, and keep existing code only where it fits that design. Do not patch one case with an extra check while the same fault remains on another path.
- **R6.5** Code explains itself through names and types. A comment says only what the code cannot show: why a rule holds, who owns returned memory, why a `catch {}` is safe, or which test pins the behavior.
- **R6.6** When one caller needs different behavior from a shared helper, add a focused helper. Widen the shared helper only when the new behavior is right for every caller, then delete the old variants.
- **R6.7** Zig and transcribe.cpp are pinned: Zig by version, transcribe.cpp by release tag and the content hash of each bundle and of the source archive. Upgrading either is its own pull request. The build fails unless each bundle's `contract.json` matches the version and ABI digest that `src/engine/c.zig` was written against. (`zig build`, v0.1)

## 7. Tests

- **R7.1** A bug fix lands with a test that fails before the fix. A feature lands with its tests.
- **R7.2** `zig build test` uses no network, no real model, no microphone, no display server, and no credentials. It uses the fake engine and the `file:` audio backend. Tests wait on an event, never on a sleep.
- **R7.3** Never skip, delete, or loosen a test to make it pass. A flaky test is a bug in murr.
- **R7.4** Code with a platform branch is tested on each platform it builds for.
- **R7.5** Every state machine has a test covering each state and event pair, and a change to its transitions updates that test.
- **R7.6** Work is ready only when Declaring work ready in `AGENTS.md` holds.

## 8. Changes

- **R8.1** Read the whole diff and know what any agent did before you commit, open, or merge. Never merge blindly.
- **R8.2** One change does one thing, as small as it can be.
- **R8.3** A structural change (a new module, process, or protocol message, or a moved boundary) updates `ROADMAP.md` in the same change and shows the architecture before and after as a Mermaid diagram in the pull request.
- **R8.4** Revert a change that made murr worse or broke something that worked.
- **R8.5** Credit what murr uses. Code ported from Handy or any other project keeps its license notice and is listed in `THIRD-PARTY-LICENSES.md`. murr never uses Handy's name, logo, icon, or brand assets, and never implies that Handy endorses it.
