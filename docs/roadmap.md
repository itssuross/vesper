# Roadmap

Vesper is developed in incremental, testable milestones. Every milestone maintains Swift 6.4 strict concurrency, `-warnings-as-errors`, zero third-party dependencies, and full unit test coverage.

## v0.1.0 — Core & Terminal Foundation

- SwiftPM `Package.swift` scaffold (`swift-tools-version: 6.4`, macOS 26 `arm64`, all 6 targets + test targets).
- `VesperCore`: `AppState`, `Action`, `Effect`, pure deterministic reducer, navigation/selection model, and fuzzy matcher with unit tests.
- `VesperTerminal`: `~Copyable` raw `termios` guard, alternate screen management, `SIGWINCH`/signal handling, capability detection (Ghostty / fallback), Kitty Keyboard Protocol (`CSI u`) and legacy VT input decoder, double-buffered cell grid, diff renderer, and DEC Mode 2026 synchronized output.

## v0.2.0 — Native Filesystem Engine

- `VesperFS`: High-throughput directory enumeration via `getattrlistbulk(2)` with aligned buffer reuse.
- Symlink resolution, hidden file filtering, natural sorting, and `UTType` classification.
- `FSEvents` directory watcher bridged to `AsyncStream` with burst coalescing and cancellation.
- Integration tests against temporary APFS directories.

## v0.3.0 — Miller Columns & Interactive Navigation

- `VesperUI`: Three-pane Miller column layout (parent, active, preview) with responsive column widths and scroll-offset tracking.
- Path header, status bar, keybinding hints, and modal overlays.
- Interactive fuzzy filter, jump-to-parent/child, multi-file selection marks, sort toggles, and `$EDITOR` / shell suspension handoff in `VesperCLI`.

## v0.4.0 — Async Previews & Kitty Graphics

- `VesperPreview`: Bounded, cancellable UTF-8 text and hex dump streaming with control-character sanitization.
- `QuickLookThumbnailing` and `ImageIO` rasterization sized to preview pane pixel geometry.
- Kitty Graphics Protocol image transmission, placement, and cleanup on navigation, resize, or modal open, with graceful text fallback on terminals without graphics support.

## v0.5.0 — macOS & APFS Power Features

- APFS copy-on-write duplication via `clonefile(2)` with fallback for cross-volume copies.
- Safe delete via `FileManager.trashItem`, atomic rename/move, and background progress reporting.
- Spotlight (`NSMetadataQuery` / `MDQuery`) instant search integration.
- Finder (`open -R`) and macOS clipboard (`NSPasteboard` / path & file URL copy) integration.

## v1.0.0 — Release Polish & Distribution

- End-to-end performance benchmarks (large directory enumeration, diff-render frame times, startup latency).
- Ghostty and fallback terminal compatibility verification across macOS 26+.
- Complete user documentation, man page, and Homebrew tap release formula (`brew install itssuross/tap/vesper`).
