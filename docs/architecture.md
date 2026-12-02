# Architecture

Vesper is a native Swift 6.4 terminal file explorer for macOS 26 (Tahoe)+ on Apple Silicon (`arm64`), built with zero third-party dependencies. Its architecture separates pure state transitions from terminal I/O, APFS filesystem operations, and asynchronous preview generation.

## Module Graph

```
              ┌───────────┐
              │ VesperCLI │  (@main, runtime loop, effect executor)
              └─────┬─────┘
        ┌───────────┼───────────┬───────────────┐
        ▼           ▼           ▼               ▼
   ┌──────────┐ ┌───────────────┐ ┌──────────┐ ┌──────────────┐
   │ VesperUI │ │ VesperPreview │ │ VesperFS │ │VesperTerminal│
   └────┬─────┘ └───────┬───────┘ └────┬─────┘ └──────┬───────┘
        │               │              │              │
        ├───────────────┴──────────────┴──────────────┤
        ▼                                             │
   ┌────────────┐                                     │
   │ VesperCore │  (pure Swift stdlib, zero I/O)      │
   └────────────┘                                     │
```

`VesperUI` depends on `VesperCore` and `VesperTerminal`. `VesperFS` and `VesperPreview` depend only on `VesperCore` (and system frameworks). `VesperTerminal` has no dependency on `VesperFS`, `VesperPreview`, or `VesperUI`.

### 1. `VesperCore`

Pure Swift standard library module with zero I/O, zero `Darwin` imports, and zero `Foundation` dependencies.

- **State:** Immutable value types (`Sendable`) representing navigation history, active Miller column directories, cursor/selection indices, marks, sort/filter settings, modal state, preview descriptors, and status notifications.
- **Actions & Reducer:** Deterministic `reduce(state:action:) -> [Effect]` function. All state mutations happen here, making the entire behavioral core directly unit-testable without a TTY or filesystem.
- **Fuzzy Matcher:** Allocation-conscious subsequence scoring for interactive filtering and jump-to-file modals.

### 2. `VesperTerminal`

Low-level terminal control, input decoding, and diff rendering.

- **Raw Mode & Signals:** Manages `termios` raw mode behind a `~Copyable` guard so terminal state is always restored on normal exit or signal termination. Handles `SIGWINCH` (resize), `SIGINT`, `SIGTERM`, and `SIGTSTP`/`SIGCONT` via async signal sources.
- **Capability Detection:** Probes terminal capabilities at startup (Ghostty / Kitty Keyboard Protocol, Kitty Graphics Protocol, DEC Mode 2026 synchronized output, 24-bit TrueColor) and falls back cleanly for standard macOS terminals.
- **Input Decoder:** Incremental byte-stream parser supporting Kitty Keyboard Protocol (`CSI u`), legacy VT/xterm escape sequences, UTF-8 text, and SGR mouse events, emitting typed `InputEvent` values.
- **Cell-Grid Diff Renderer:** Double-buffered 2D cell grid (`front` and `back` buffers) storing grapheme cluster/scalar, foreground/background 24-bit RGB or palette color, and text attributes.

### 3. `VesperFS`

macOS-native filesystem layer built directly on Darwin syscalls and Apple frameworks.

- **Directory Enumeration:** Uses `getattrlistbulk(2)` into a reusable aligned buffer to fetch entry names, object types, sizes, timestamps, flags, and symlink targets in minimal syscalls, avoiding per-entry `stat(2)` overhead.
- **File Operations:** Uses APFS `clonefile(2)` for instant copy-on-write duplication, `FileManager.trashItem` for safe Trash integration, and atomic rename/move primitives.
- **Live Watching:** Bridges `FSEvents` into an `AsyncStream` scoped to currently visible directories, coalescing bursts before notifying the reducer.
- **Classification:** Maps entries to `UniformTypeIdentifiers.UTType` for icon/color styling and preview routing.

### 4. `VesperPreview`

Bounded, cancellable preview pipeline.

- **Text & Hex Streaming:** Reads bounded byte prefixes from regular files, detects binary vs. UTF-8 text, expands tabs safely, and sanitizes control characters to prevent terminal escape injection.
- **Graphical Thumbnails:** Uses `QuickLookThumbnailing` and `ImageIO` to render images, PDFs, and rich documents into RGBA/PNG payloads sized to the preview pane's pixel dimensions for transmission over the Kitty Graphics Protocol.

### 5. `VesperUI`

Stateless layout and rendering layer translating `VesperCore.AppState` into `VesperTerminal` drawing commands.

- **Miller Columns:** Parent, active, and preview columns with dynamic width allocation, truncation, and scroll-offset pinning.
- **Chrome & Overlays:** Path header, bottom status/keyhint bar, fuzzy filter prompt, confirmation modals, and operation progress indicators.

### 6. `VesperCLI`

The `@main` executable target.

- Parses CLI flags (starting path, chooser output file, capability overrides).
- Owns the top-level structured concurrency `TaskGroup` connecting terminal input, resize signals, `FSEvents`, filesystem jobs, and preview tasks to the central event loop.

## Data Flow

Vesper runs a unidirectional state/action loop:

```
  Input / SIGWINCH / FSEvents / Async Effect Results
                        │
                        ▼
                ┌───────────────┐
                │   Action Q    │
                └───────┬───────┘
                        ▼
       reduce(&state, action) -> [Effect]
              │                   │
              ▼                   ▼
     Render(state -> grid)   Dispatch Effects
              │             (FS / Preview / Shell)
              ▼                   │
      Diff & Flush TTY            └──► emits new Actions
```

1. External events (keystrokes, resizes, filesystem change batches, completed directory loads, preview payloads) are converted into `Action` values.
2. The reducer mutates `AppState` synchronously and returns declarative `Effect` values (e.g., load directory, watch path, generate preview, copy via `clonefile`, spawn `$EDITOR`).
3. Side-effect runners execute asynchronously off the event loop and feed completion or failure `Action`s back into the loop.
4. When `state` changes, `VesperUI` draws into the back buffer and `VesperTerminal` flushes the minimal diff.

## Rendering Pipeline

Every frame follows a fixed, deterministic sequence:

1. **Clear Back Buffer:** Reset the back `CellGrid` to the background style.
2. **Compose UI:** `VesperUI` lays out the header, Miller columns, preview pane (text or graphics placeholder), status bar, and any active modal into the back buffer.
3. **Diff Pass:** Compare `back` against `front` row-by-row, coalescing contiguous changed cells and emitting cursor moves and SGR state changes only when attributes actually differ.
4. **Synchronized Output:** Wrap the frame byte buffer in DEC Mode 2026 (`CSI ? 2026 h` ... `CSI ? 2026 l`) when supported so Ghostty presents the entire frame atomically without tearing.
5. **Graphics Layer:** Emit or clear Kitty Graphics Protocol image placements within the preview pane's cell bounds, synchronized with pane geometry and cleared immediately when navigating away or opening a modal.
6. **Single Write & Swap:** Flush the assembled byte buffer in a single `write(2)` loop (handling `EINTR`/partial writes) and swap `front` and `back`.

## Concurrency Boundaries

All targets compile with Swift 6 strict concurrency (`Sendable` checked everywhere):

- **Event Loop Actor:** A single isolated actor owns `AppState`, runs the reducer, and coordinates frame scheduling. Because `reduce` is synchronous and pure, state transitions are atomic and race-free.
- **Cancellable In-Flight Work:** Directory loads and preview generations are keyed by `(path, generationID)`. Moving the cursor cancels stale preview tasks immediately and drops out-of-date results if they race with newer actions.
- **Blocking I/O Isolation:** Blocking Darwin syscalls (`getattrlistbulk`, `clonefile`, file reads) run on dedicated non-blocking worker tasks so input latency and frame pacing remain unaffected by slow volumes or network mounts.
- **Terminal Output Ownership:** Only the renderer writes to stdout; all terminal teardown and signal restoration synchronize through the terminal guard so raw mode and alternate screen buffers are never left corrupted.
