# Spacegaucho

Spacegaucho is a tiling window manager for macOS. Development now centers on an independent Swift implementation. The root package currently builds **SpacegauchoCore**, a library for tracking windows across observations and native tab switches. It has no app executable yet.

## Build and test

Use Swift 6 on macOS 14 or newer. Run these commands from the repository root.

```sh
swift build
scripts/test
```

Run `scripts/check --no-web` for Swift formatting, build, tests and Git whitespace checks. The full `scripts/check` also checks the website with Bun. None of these commands installs an app or moves windows.

See [the design and roadmap](docs/architecture.md) and [contributor guide](AGENTS.md).

## Existing app

The [Rust and Rune implementation](reference/rust/README.md) is the working desktop app forked from [Spaceman](https://github.com/anomalyco/spaceman). Its source, setup instructions and recovery procedures live in [reference/rust](reference/rust/). Run its commands from that directory. The website and changelog still describe that app.

Keep the installed app's state intact until it has restored every parked window. Never run two window managers that apply frames at the same time.

## License

[MIT](LICENSE). The [reference license](reference/rust/LICENSE) preserves the original copyright notice.
