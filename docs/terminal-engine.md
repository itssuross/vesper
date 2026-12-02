# VesperTerminal Rendering & I/O Engine

`VesperTerminal` owns all low-level TTY control, incremental input decoding, Kitty protocol encoding, and double-buffered cell-grid diff rendering. It imports only `Darwin`, `Dispatch`, and `Synchronization`—no `Foundation` on hot paths—and targets macOS 26 (Tahoe)+ on Apple Silicon (`arm64`), optimized for Ghostty with clean degradation to standard macOS terminals.

## Module Architecture

```
  primary TTY / stdin (O_NONBLOCK)                 stdout / PTY replica
              │                                             ▲
              ▼                                             │
  DispatchSourceRead ──► AsyncStream<[UInt8]>     ScreenBuffer.flush()
              │                                    (single write + POLLOUT)
              ▼                                             ▲
         InputParser ──► [TerminalEvent]         DEC 2026 + Delta SGR/CUP
                                                            ▲
  DispatchSourceSignal ──► AsyncStream<TerminalSignal>  front ⇄ back [Cell]
  (SIGWINCH/INT/TERM/TSTP/CONT)                         (32-byte L1-aligned)
```

## 32-Byte `Cell` Cache Layout & `DisplayWidth`

Every grid position is a fixed 32-byte `BitwiseCopyable`, `Sendable` `Cell` struct so two cells pack cleanly into a single 64-byte Apple Silicon L1 cache line with zero heap allocations:

| Byte Offset | Size | Field | Purpose |
| --- | --- | --- | --- |
| `0...15` | 16 B | `utf8: InlineArray<16, UInt8>` | Inline UTF-8 bytes of one grapheme cluster |
| `16` | 1 B | `utf8Len: UInt8` | Active byte count in `utf8` (`0...16`) |
| `17` | 1 B | `width: UInt8` | `0` = wide continuation, `1` = narrow, `2` = wide lead |
| `18...19` | 2 B | `attrs: UInt16` | `CellAttributes` bitmask (bold, dim, italic, underline, reverse, strikethrough) |
| `20...23` | 4 B | `fgPacked: UInt32` | Packed `TerminalColor` foreground |
| `24...27` | 4 B | `bgPacked: UInt32` | Packed `TerminalColor` background |
| `28...31` | 4 B | `hyperlinkID: UInt32` | Interned OSC 8 hyperlink table ID (`0` = none) |

- **Grapheme overflow fallback:** `Cell.make(_:...)` encodes UTF-8 directly into `InlineArray<16, UInt8>`. Clusters exceeding 16 UTF-8 bytes fall back to `U+FFFD` (`0xEF 0xBF 0xBD`, `width = 1`) rather than allocating on the heap.
- **Packed `TerminalColor`:** Stored in `UInt32` with the tag in the low byte: `0` for `.default`, `0xRRGGBB01` for 24-bit `.rgb(r, g, b)`, and `0x0000II02` for `.ansi(index)`. Equality checks reduce to single integer comparisons.
- **Unicode column width (`DisplayWidth`):** Provides a fast ASCII byte loop for printable `0x20...0x7E` strings and full grapheme-cluster width calculation for non-ASCII text (East Asian Wide ranges, regional-indicator flag pairs, ZWJ emoji sequences, keycap combining sequences, VS15/VS16 presentation overrides, and zero-width marks/controls).

## `~Copyable ScreenBuffer` Diff Algorithm & DEC 2026 Sync

`ScreenBuffer` is declared `~Copyable` to prevent accidental copy-on-write duplication of its `front` grid, `back` grid, and pre-allocated ANSI output byte buffer (`outBuf`, reserved to `max(cols * rows * 24, 4096)`).

### Writing & Wide-Glyph Integrity

- `clear(fg:bg:)` and `withRow(_:_:)` write directly through Swift 6.4 `MutableSpan<Cell>` views to avoid CoW uniqueness checks per cell.
- `setCell(x:y:_:)` enforces wide-cluster invariants: overwriting the trailing `width == 0` continuation of a 2-column glyph blanks the orphaned lead cell at `x - 1`, and overwriting a `width == 2` lead cell with a narrow cell blanks the orphaned continuation at `x + 1`.
- `writeString` clips at `min(cols, x + maxWidth)` and pairs every `width == 2` cell with `Cell.continuation(bg:)`.

### Diff Pass & SGR/CUP Minimization

`buildDiff(capabilities:)` scans `back.span` against `front.mutableSpan` row-by-row:

1. **Skip unchanged cells:** When `!needsFullRedraw && cell == frontSpan[idx]`, nothing is emitted.
2. **Mirror immediately:** Dirty cells are written straight into `frontSpan[idx]` during the scan so `front` always tracks exact terminal state without a separate full-grid copy. Continuation cells (`width == 0`) are synced into `front` without emitting output.
3. **Lazy frame opening:** On the first dirty cell, the buffer emits DEC Mode 2026 sync start (`CSI ? 2026 h`) when `capabilities.synchronizedOutput` is enabled, followed by `CSI 0 m` on full redraws. If no cells changed, `outBuf` remains empty and `flush` performs zero syscalls.
4. **Cursor tracking (CUP):** `CSI <row>;<col> H` (1-based) is emitted only when `(cursorX, cursorY)` does not already match `(x, y)`, eliminating redundant cursor moves across contiguous runs.
5. **Delta SGR:** Active `(activeAttrs, activeFg, activeBg)` state is tracked across the frame. A `0` reset is emitted only when previously set attribute bits must be cleared (`(activeAttrs & ~attrs) != 0`); otherwise only newly enabled attributes and changed colors are emitted in a single `;`-delimited SGR sequence. When `capabilities.trueColor == false`, packed RGB values are mapped to the 6×6×6 ANSI-256 color cube or 24-step grayscale ramp (`38;5;<idx>` / `48;5;<idx>`).
6. **Frame closing & atomic presentation:** At the end of a non-empty frame, any non-default SGR state is reset (`CSI 0 m`) and DEC Mode 2026 sync end (`CSI ? 2026 l`) is appended so Ghostty presents the full diff in a single compositor frame without tearing.

### Non-Blocking TTY Backpressure in `flush(fd:)`

`TerminalSession.makeInputStream()` sets `O_NONBLOCK` on `STDIN_FILENO`. Because `STDIN_FILENO` and `STDOUT_FILENO` on a controlling TTY share the same kernel open file description, `STDOUT_FILENO` becomes non-blocking as well. When a large frame exceeds the kernel PTY buffer, `Darwin.write` returns `-1` with `EAGAIN` (`EWOULDBLOCK`). Both `ScreenBuffer.flush` and `TerminalSession.writeAll` loop on `EINTR` and wait via `poll(POLLOUT)` on `EAGAIN`/`EWOULDBLOCK` (aborting cleanly on `POLLERR | POLLHUP | POLLNVAL`) so frames are never truncated mid-sequence or stripped of their closing `CSI ? 2026 l`.

## Kitty Keyboard Protocol & Streaming `InputParser`

`InputParser` is a byte-by-byte state machine (`ground`, `utf8(expectedLength:)`, `escape`, `csi`, `ss3`, `apc`, `apcEsc`, `osc`, `oscEsc`, `bracketedPaste`) that handles escape sequences split across arbitrary `read(2)` boundaries:

- **Kitty Keyboard Protocol (`CSI u`):** Enabled on Ghostty via `CSI > 1 u` (disambiguate escape codes) and popped on teardown via `CSI < u`. `parseKittyCSIu` decodes `<codepoint>[:<shifted>[:<base>]];<modifiers>[:<event-type>] u`, mapping codepoints `27`/`13`/`9`/`127`/`8` to `.escape`/`.enter`/`.tab`/`.backspace`, converting `(modifiers - 1) & 0x0F` directly into `TerminalModifiers` (`shift`, `alt`, `control`, `superKey`), and ignoring key-release notifications (`event-type == 3`).
- **Legacy ANSI/VT & UTF-8:** Supports C0 control bytes, 2–4 byte UTF-8 sequences, `Alt+<key>` via `ESC` prefix, SS3/CSI arrows and F1–F12 keys with xterm modifier parameters, and `CSI Z` backtab.
- **Bare Escape Disambiguation:** Because a solitary `0x1B` byte leaves the parser in `.escape`, callers inspect `hasPendingEscape` and call `flushPendingEscape()` after a short timeout (~25 ms) to emit `.key(TerminalKey(code: .escape))`.
- **SGR 1006 Mouse & Bracketed Paste:** Parses `CSI < cb;x;y M/m` into 0-based `MouseEvent` values (press, release, drag, move, wheel scroll + modifiers), accumulates `CSI 200 ~ ... CSI 201 ~` payloads into `.paste(String)`, and safely discards unsolicited APC (`ESC _ ... ESC \`) and OSC (`ESC ] ... BEL/ST`) replies.

## Kitty Graphics Protocol (`KittyGraphics`)

`KittyGraphics` formats image payloads into Kitty APC sequences with zero `Foundation` dependencies:

- **Chunked Base64 encoding:** Uses an `InlineArray<64, UInt8>` RFC 4648 table and slices raw input into 3,072-byte chunks, producing exact 4,096-byte Base64 payloads per APC frame (protocol maximum and multiple of 4).
- **Formats & Quiet Mode:** Supports PNG (`encodePNG`, `a=T,f=100,i=<id>,c=<cols>,r=<rows>,q=2,m=<0|1>`) and raw 32-bit RGBA (`encodeRGBA`, `a=T,f=32,s=<w>,v=<h>,...`), followed by continuation frames (`ESC _ G m=<0|1> ; <b64> ESC \`). Setting `q=2` suppresses terminal `OK`/error APC replies on stdin.
- **Cleanup & Pixel Sizing:** Emits targeted deletion (`a=d,d=I,i=<id>,q=2`) and full-screen image clearing (`a=d,d=A,q=2`), and computes exact thumbnail pixel targets from `TIOCGWINSZ` via `TerminalSize.cellWidthPx` / `cellHeightPx` (`ioctl(fd, UInt(TIOCGWINSZ), &ws)`).

## `TerminalSession`, `DispatchSource` Signals & Job-Control Lifecycle

`TerminalSession` guards raw terminal ownership with `Synchronization.Mutex` so `enter()` and `restore()` are thread-safe and idempotent, and `deinit` guarantees cleanup.

### Entry & Teardown Sequences

| Phase | Action |
| --- | --- |
| `enter()` | Saves `orig` via `tcgetattr`, applies `cfmakeraw` + `VMIN=0, VTIME=0` via `tcsetattr(..., TCSAFLUSH, &raw)`, arms crash state, writes `\e[?1049h\e[?25l\e[?2004h\e[?1000;1006h` (+ `\e[>1u` if `kittyKeyboard`). |
| `restore()` | Disarms crash state, writes exact inverse teardown (`\e_Ga=d,d=A,q=2\e\\` if `kittyGraphics`, `\e[<u` if `kittyKeyboard`, `\e[?1000;1006l\e[?2004l\e[?25h\e[?1049l`), and restores `orig` via `tcsetattr(..., TCSAFLUSH, &orig)`. |

### Async Streams & Signals

- **Input (`makeInputStream`):** Sets `O_NONBLOCK` on `inputFD`, attaches a `DispatchSource.makeReadSource` on a `.userInteractive` queue, drains up to 4 KB chunks per wake into `AsyncStream<[UInt8]>`, and cancels the dispatch source on stream termination.
- **Signals (`makeSignalStream`):** Uses `DispatchSource.makeSignalSource` (`EVFILT_SIGNAL`) for `SIGWINCH` (re-querying `TerminalSize.current(fd:)`), `SIGINT`, `SIGTERM`, `SIGTSTP`, and `SIGCONT`. Before resuming, `Darwin.signal` installs `SIG_IGN` for `SIGINT`, `SIGTERM`, and `SIGTSTP` so the kernel does not execute default fatal/stop dispositions ahead of `kqueue` delivery (`SIGWINCH` and `SIGCONT` keep default dispositions).
- **`SIGTSTP` / `SIGCONT` dance:**
  - `suspend()`: calls `restore()`, resets `Darwin.signal(SIGTSTP, SIG_DFL)`, and calls `Darwin.raise(SIGTSTP)` so the shell cleanly suspends the process group.
  - `resume()`: re-arms `Darwin.signal(SIGTSTP, SIG_IGN)` and calls `enter()` to re-apply raw mode and terminal modes before the caller triggers a full redraw.
- **Async-signal-safe crash teardown (`installCrashHandlers`):** Registers a `@convention(c)` `sigaction` handler with `SA_RESETHAND` for `SIGABRT`, `SIGSEGV`, `SIGBUS`, and `SIGILL`. On crash, `emergencyRestoreFromSignal()` flips a lock-free `Atomic<Bool>` (`exchange(false, ordering: .acquiring)`), writes a pre-allocated `StaticString` teardown sequence via raw `Darwin.write`, restores `termios` via `tcsetattr(..., TCSANOW, ...)`, and re-raises the signal with `SIG_DFL`.

## `openpty(3)` Integration Testing Strategy

`Tests/VesperTerminalTests/TerminalPTYTests.swift` exercises real kernel TTY semantics (`TIOCGWINSZ`, `termios` raw/restore transitions, `ScreenBuffer.flush`, and `DispatchSourceRead` input delivery) using `openpty(3)` without requiring an interactive terminal.

### Avoiding macOS PTY Deadlocks

macOS PTY pairs exhibit three kernel behaviors that deadlock naive single-threaded tests:

1. **Small PTY output buffer (~1–4 KB):** Synchronous `write(replicaFD, ...)` blocks once the kernel buffer fills if nobody is reading `primaryFD` concurrently.
2. **`TCSAFLUSH` implicit drain:** `TerminalSession.restore()` writes teardown escape bytes and then calls `tcsetattr(replicaFD, TCSAFLUSH, &orig)`, which blocks in the kernel until `primaryFD` drains every queued output byte.
3. **Shared `O_NONBLOCK` file description:** Setting `O_NONBLOCK` on `replicaFD` for `makeInputStream()` also makes writes to `replicaFD` non-blocking, triggering `EAGAIN` on frames larger than the PTY buffer.

### `PTYDrainer` Harness

Every PTY test that invokes `enter()`, `flush()`, or `restore()` starts a background `PTYDrainer` on `primaryFD` **before** any write or `tcsetattr` call:

- Runs a dedicated `DispatchQueue` loop calling `poll` over `[primaryFD, wakeReadFD]` with `O_NONBLOCK`, copying arriving bytes into a `Mutex`-protected buffer and signaling waiters via a `DispatchSemaphore`.
- Uses deterministic small dimensions (`20 × 8`) for standard flush tests and a dedicated >4 KB styled-cell test on an `O_NONBLOCK` PTY replica to verify `POLLOUT` backpressure recovery.
- Uses predicate-based waits (`takeWhen`, e.g., stopping as soon as `\u{1B}[?2026l` or the exact byte count arrives) and early-breaking `for await` input tasks so no test ever blocks waiting for EOF.
- Orders `defer` cleanup as `session.restore()` first (while `PTYDrainer` is still actively draining `primaryFD` for `TCSAFLUSH`), followed by `drainer.stop()` (waking `poll` via the self-pipe and joining via `DispatchGroup`) before closing `primaryFD` and `replicaFD`.
