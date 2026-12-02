# AGENTS.md

Operational rules for Gemini 4 Neon running in Antigravity CLI across fresh, single-prompt sessions on `vesper`.

## Architecture & Constraints

- **Toolchain:** Swift 6.4 (`swift-tools-version: 6.4`), Swift 6 language mode with strict concurrency checking enabled everywhere.
- **Compiler Flags:** Zero warnings are permitted; warning enforcement uses SwiftPM's `.treatAllWarnings(as: .error)` setting across all targets.
- **Platform:** macOS 26 (Tahoe) and later, Apple Silicon (`arm64`) exclusively. Do not add Linux, Intel (`x86_64`), or pre-macOS 26 compatibility shims.
- **Packaging:** 100% SwiftPM. Zero third-party dependencies. Use only the Swift standard library, Darwin/POSIX APIs, and Apple system frameworks.
- **Apple/Darwin API Reference:** Mandatory — consult `docs/reference/apple-apis.md` before implementing any Darwin, APFS, FSEvents, termios, QuickLook, AppKit, or Spotlight code.
- **Terminal Target:** Optimized for Ghostty (24-bit TrueColor, DEC Mode 2026 synchronized output, Kitty Keyboard Protocol, Kitty Graphics Protocol) with graceful fallback for other macOS terminals.

## Target Graph

Dependencies flow strictly downward. Never introduce circular imports or leak I/O into `VesperCore`.

```
VesperCLI (@main entry point, argument parsing, event loop wiring)
 ├── VesperUI (Miller columns, status bar, modals, layout)
 ├── VesperPreview (QuickLookThumbnailing, ImageIO, text/hex streaming)
 ├── VesperFS (getattrlistbulk, APFS clonefile, FSEvents, UTType)
 ├── VesperTerminal (raw termios, signals, Kitty protocols, cell-grid diff renderer)
 └── VesperCore (pure state, reducer, fuzzy matcher, zero I/O)
```

- `VesperCore`: Pure value types, deterministic reducer, selection/navigation logic, fuzzy matching. Must import only the Swift standard library (no `Darwin`, no `Foundation` I/O, no `Dispatch`).
- `VesperTerminal`: Raw `termios`, `SIGWINCH`/signal handling, VT/CSI/OSC/Kitty keyboard and graphics encoding/decoding, double-buffered cell grid and diff renderer.
- `VesperFS`: High-throughput directory enumeration via `getattrlistbulk`, APFS copy-on-write via `clonefile`, live watching via `FSEvents`, file classification via `UTType`.
- `VesperPreview`: Bounded async previews via `QuickLookThumbnailing`, `ImageIO` rasterization for Kitty Graphics Protocol, and chunked text/hex streaming.
- `VesperUI`: Composes `VesperCore` state into `VesperTerminal` cell-grid draws (Miller columns, header/status bars, overlays, command/filter modals).
- `VesperCLI`: `@main` executable wiring `VesperTerminal`, `VesperFS`, `VesperPreview`, `VesperUI`, and `VesperCore` into the runtime loop.

## Code Style

- Write clean, idiomatic Swift 6: prefer value types (`struct`, `enum`), `Sendable` conformance, structured concurrency (`async`/`await`, `TaskGroup`, `AsyncStream`), and `~Copyable` where ownership semantics prevent resource leaks (e.g., file descriptors, raw terminal guards).
- Avoid `Foundation` where Swift stdlib or direct Darwin calls are faster and cleaner, especially on hot paths (directory listing, diff rendering, input parsing).
- Omit narrative comments, section banners, and doc-block boilerplate. Only write comments when explaining a non-obvious Darwin C-interop invariant, `unsafe` memory safety constraint (`// SAFETY: ...`), or terminal protocol quirk.
- Keep diffs minimal and scoped to the task. Do not refactor unrelated files.

## Verification Gate

- Run `swift test` before committing any Swift code change.
- Never commit failing tests, skipped assertions, or compiler warnings.
- For documentation-only changes, verify `git diff` and markdown structure before committing.

## Git Discipline

- **One File Per Commit:** Every created or modified file must be committed individually in its own commit immediately after editing. Never stage multiple files in a single commit.
- **Commit Messages:** Use Conventional Commits: `feat`, `fix`, `refactor`, `test`, `docs`, `chore` (e.g., `feat(terminal): add DEC 2026 sync frame wrapper`).
- **Clean Working Tree:** End every session with `git status` clean and no untracked temporary files or build artifacts.
- Never run destructive git commands (`git reset --hard`, `git push --force`, `git clean -fd`).

## Effort Guidance

Select reasoning effort according to task complexity:

- **Low:** Documentation edits, `.gitignore`, metadata, trivial renames, and simple config tweaks.
- **Medium:** Standard feature modules, `VesperCore` reducer actions, `VesperUI` views, and unit tests.
- **High:** Darwin C-interop (`getattrlistbulk`, `termios`, `clonefile`, `FSEvents`), strict Swift 6 concurrency boundaries, Kitty Graphics/Keyboard protocol state machines, and cell-grid diff rendering optimizations.
