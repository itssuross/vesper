# Vesper

Vesper (`vesper`) is a native Swift 6.4 terminal file explorer built exclusively for macOS 26 (Tahoe) and later on Apple Silicon (`arm64`). It has zero third-party dependencies and is built entirely with SwiftPM and Apple system frameworks.

Vesper is optimized for Ghostty—leveraging 24-bit TrueColor, DEC Mode 2026 synchronized output, the Kitty Keyboard Protocol, and the Kitty Graphics Protocol—while falling back gracefully on other macOS terminals.

## Requirements

- **OS:** macOS 26 (Tahoe) or later
- **Architecture:** Apple Silicon (`arm64`)
- **Toolchain:** Swift 6.4+ (`swift-tools-version: 6.4`)
- **Terminal:** Ghostty recommended (Terminal.app, iTerm2, and other VT-compatible terminals supported via capability fallback)

## Architecture

Vesper is structured as six SwiftPM targets with strict downward dependencies and zero I/O in its core state machine:

| Target | Responsibility |
| --- | --- |
| `VesperCore` | Pure value-type state, deterministic reducer, navigation logic, and fuzzy matcher (Swift stdlib only) |
| `VesperTerminal` | Raw `termios`, signal handling, Kitty keyboard/graphics protocols, double-buffered cell-grid diff renderer |
| `VesperFS` | Directory enumeration via `getattrlistbulk`, APFS copy-on-write via `clonefile`, `FSEvents` watching, `UTType` classification |
| `VesperPreview` | Async previews via `QuickLookThumbnailing`, `ImageIO`, and bounded text/hex streaming |
| `VesperUI` | Miller columns, status bar, modals, and layout composition onto the cell grid |
| `VesperCLI` | `@main` executable wiring terminal I/O, filesystem events, previews, and UI |

See [docs/architecture.md](docs/architecture.md) for the full design and [docs/roadmap.md](docs/roadmap.md) for milestone tracking.

## Building and Testing

```sh
# Run the test suite
swift test

# Build the release binary
swift build -c release
```

The compiled release binary is written to `.build/release/vesper`.

## Documentation

- [Architecture](docs/architecture.md)
- [Roadmap](docs/roadmap.md)
- [Contributing](CONTRIBUTING.md)
- [Security Policy](SECURITY.md)

## License

MIT License. See [LICENSE](LICENSE).
