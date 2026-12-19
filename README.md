# murr

murr is a local dictation tool for macOS and Linux, written in Zig. The goal is to hold a hotkey, speak, and have the text appear in the focused app, with audio that never leaves the machine.

Nothing transcribes yet. The repository holds the design in [ROADMAP.md](ROADMAP.md) and a build skeleton with two stub executables, `murr` and `murr-engine`.

## Build

murr needs Zig 0.17.1. With [mise](https://mise.jdx.dev), `mise install` picks it up from `mise.toml`. The first build downloads transcribe.cpp v0.6.0 (about 52 MB) into `zig-pkg/` and compiles it and its ggml into `murr-engine`.

```
zig build                      # zig-out/bin/murr and zig-out/bin/murr-engine
zig build test
./zig-out/bin/murr version
```

## Contributing

Read [RULES.md](RULES.md), then [AGENTS.md](AGENTS.md), before changing anything.

## Credits

The design builds on [Handy](https://github.com/cjpais/Handy) by CJ Pais and its contributors. [ROADMAP.md section 15](ROADMAP.md#15-credits) lists what it takes from Handy and from the other projects it learns from. murr is an independent project and is not affiliated with or endorsed by Handy.

## License

[MIT](LICENSE). `murr-engine` includes transcribe.cpp, ggml and the other code listed in [THIRD-PARTY-LICENSES.md](THIRD-PARTY-LICENSES.md).
