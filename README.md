# handyz

handyz is a local dictation tool for macOS and Linux, written in Zig. The goal is to hold a hotkey, speak, and have the text appear in the focused app, with audio that never leaves the machine.

Nothing transcribes yet. The repository holds the design in [ROADMAP.md](ROADMAP.md) and a build skeleton with two stub executables, `handyz` and `handyz-engine`. `handyz` is a working name that changes before the first release ([ROADMAP.md section 14](ROADMAP.md#14-name)).

## Build

handyz needs Zig 0.17.1. With [mise](https://mise.jdx.dev), `mise install` picks it up from `mise.toml`.

```
zig build                      # zig-out/bin/handyz and zig-out/bin/handyz-engine
zig build test
./zig-out/bin/handyz version
```

## Contributing

Read [RULES.md](RULES.md), then [AGENTS.md](AGENTS.md), before changing anything.

## Credits

The design builds on [Handy](https://github.com/cjpais/Handy) by CJ Pais and its contributors. [ROADMAP.md section 15](ROADMAP.md#15-credits) lists what it takes from Handy and from the other projects it learns from. handyz is an independent project and is not affiliated with or endorsed by Handy.

## License

[MIT](LICENSE)
