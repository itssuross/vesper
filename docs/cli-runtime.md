# VesperCLI Runtime and Shell Integration

`VesperCLI` is the `@main` executable target that wires `VesperCore`, `VesperTerminal`, `VesperFS`, `VesperPreview`, and `VesperUI` into a single interactive terminal application without bootstrapping `NSApplication.shared`.

## CLI Interface

`CLIOptions.parse(arguments:currentDirectory:homeDirectory:)` is a pure, testable parser supporting:

| Flag | Description |
| --- | --- |
| `[path]` | Optional starting directory (or file, which opens its parent with that file selected). Expands leading `~` and resolves relative paths against the working directory. |
| `--cwd-file <path>` | Writes the final visited directory (UTF-8, single trailing newline) atomically to `<path>` on clean exit. |
| `--no-graphics` | Disables Kitty Graphics Protocol image transmission even on Ghostty. |
| `--theme <native\|tokyo-night>` | Selects the UI color palette (`native` inherits the host terminal palette and transparency). |
| `--icons <auto\|nerd\|unicode\|ascii>` | Overrides icon preset detection (`auto` picks Nerd Fonts on Ghostty/Kitty-capable terminals, Unicode otherwise). |
| `-a`, `--show-hidden` | Enables hidden dotfiles and Finder-invisible entries at startup. |
| `-v`, `--version` | Prints the `vesper` version string and exits with code `0`. |
| `-h`, `--help` | Prints usage text and exits with code `0`. |
| `--` | Marks end of flags so paths beginning with `-` can be opened safely. |

Parse failures write a concise diagnostic to `stderr` and exit with status `2`. Runtime failures (such as launching without an interactive TTY on `stdin`/`stdout`) write to `stderr` and exit with status `1` before touching `termios`.

## Serialized `RuntimeEvent` Loop

`AppRuntime.run(config:)` funnels every asynchronous input source into a single unbounded `AsyncStream<RuntimeEvent>` consumed sequentially by one `for await` loop:

- **`.terminal(TerminalEvent)`:** Decoded keystrokes, SGR mouse events, bracketed paste payloads, and `DispatchSource` terminal signals (`SIGWINCH`, `SIGINT`, `SIGTERM`, `SIGTSTP`, `SIGCONT`).
- **`.escapeTimeout`:** Fired 35 ms after a chunk ends on a bare `0x1B` byte when no follow-up CSI/SS3/Alt byte arrives.
- **`.action(ExplorerAction)`:** Background completions from `EffectExecutor` (directory scans, parent scans, file operation results, and refreshes).
- **`.previewLoaded(path:modifiedSeconds:size:result:)`:** Completed `PreviewPipeline` results, checked against the currently selected entry before updating the preview pane so stale loads from rapid scrolling are discarded.
- **`.directoryChanged(path:)`:** Debounced filesystem change notifications from active watchers.

Because `ExplorerState`, `InputTranslator`, `ScreenBuffer`, and `KittyImageLayerState` are mutated exclusively inside this single loop, state transitions and frame flushes are deterministic and race-free.

## Escape Disambiguation Timeout

Under legacy VT input (or terminals without Kitty Keyboard Protocol disambiguation), pressing the physical Escape key emits a lone `0x1B`, which is also the prefix of CSI (`ESC [`), SS3 (`ESC O`), and Alt-modified sequences.

`AppRuntime` guards `InputParser` with a generation-tagged `Mutex`:

1. Each stdin chunk cancels any armed timer, increments the generation counter, and feeds bytes into `InputParser`.
2. If `InputParser.hasPendingEscape` is true at chunk end, a 35 ms timer records the current generation.
3. If another chunk arrives before 35 ms, the timer is cancelled and the generation advances, so split arrow/CSI sequences parse without emitting a spurious Escape.
4. If the 35 ms timer expires while the generation still matches, it marks that generation ready and yields `.escapeTimeout`. The main loop flushes `InputParser.flushPendingEscape()` only if the ready generation still matches, preventing a late timeout from flushing a subsequent Escape keystroke.

## Kitty Graphics Screen-Layer Tracking

Terminal graphics occupy a separate compositor layer from text cells and must stay synchronized with cell-grid diff flushes. `KittyImageLayerState` tracks `(activeImageID, renderedPath, renderedPlacement, renderedModifiedSeconds, renderedSize)` across frames:

- **Suppression before text flush:** When a modal (`.help` or `.confirmTrash`) opens, the preview pane collapses, the selection moves to a non-image file, or `--no-graphics` is active, `ExplorerView.render` yields `imagePlacement = nil` (or `currentPreviewImage = nil`). `AppRuntime` transmits `KittyGraphics.deleteAllImages()` before flushing the cell grid so images never linger over modal dialogs.
- **Zero-copy no-op redraws:** Cursor movement in the parent/status chrome or repeated identical frames with matching `(path, modifiedSeconds, size, placement)` emit zero bytes—avoiding redundant Base64 re-transmission.
- **Resize and replacement:** On `SIGWINCH`, any active image is cleared and `.loadPreview` is re-issued with updated `KittyGraphics.targetPixelSize` dimensions so QuickLook re-renders sharply for the new preview pane geometry. Moving or replacing an image emits `deleteAllImages()`, positions the cursor to 1-based `(y + 1, x + 1)`, and transmits chunked PNG APC payloads with a monotonically incrementing `imageID`.

## Debounced Watcher Replacement

`EffectExecutor` is an `actor` that owns cancellable `Task` handles for directory scans, parent scans, previews, file operations, and live directory watching:

- Rapid navigation cancels any superseded directory, parent, or preview load immediately before starting the next request.
- Whenever `state.currentPath` changes, `watchDirectory(_:)` cancels the previous watcher `Task` before starting a new one. Cancelling the `AsyncStream` consumers terminates `FSEvents` (`FSEventStreamStop`/`Invalidate`/`Release`) and cancels the `DispatchSourceFileSystemObject` (`close(watchedFD)`), preventing `O_EVTONLY` file descriptor leaks across long sessions.
- Both `DirectoryWatcher.watchVnode` and `DirectoryWatcher.watchFSEvents` feed an internal trigger stream coalesced behind a 100 ms debounce window before emitting `.directoryChanged(path:)`.

## Job Control (`SIGTSTP` / `SIGCONT`) Recovery

Because raw mode (`cfmakeraw`) disables `ISIG`, `AppRuntime` handles both kernel `SIGTSTP` signals and raw `Ctrl+Z` (`0x1A`) identically:

1. **Suspend:** Cancels any pending Escape timer, writes `imageLayer.clearSequence()` if a Kitty image is active, and calls `TerminalSession.suspend()` (which restores `termios`, exits the alternate screen, pops Kitty Keyboard Protocol, resets `SIGTSTP` to `SIG_DFL`, and raises `SIGTSTP`).
2. **Resume (`SIGCONT`):** Calls `TerminalSession.resume()` (re-arming `SIGTSTP` to `SIG_IGN`, re-entering raw mode and alternate screen), re-queries `TIOCGWINSZ`, invalidates `ScreenBuffer`, resets `KittyImageLayerState` so the next frame re-transmits any visible image, invalidates stale previews, and dispatches `.refresh` followed by an immediate redraw.

Similarly, both `SIGINT`/`SIGTERM` and raw `Ctrl+C` (`0x03`) trigger clean shutdown, cancelling all background tasks, restoring terminal state via `defer`, and writing `--cwd-file` if configured.

## Shell `cd`-on-Exit Integration

A child process cannot change its parent shell's working directory directly. Use `--cwd-file` with a shell wrapper function so quitting `vesper` leaves your shell in the directory you navigated to.

### `zsh` (`~/.zshrc`)

```zsh
v() {
  local tmp cwd
  tmp="$(mktemp -t vesper-cwd.XXXXXX)" || return 1
  command vesper --cwd-file "$tmp" "$@"
  local status_code=$?
  if [[ -r "$tmp" ]]; then
    IFS= read -r cwd < "$tmp"
    if [[ -n "$cwd" && "$cwd" != "$PWD" && -d "$cwd" ]]; then
      builtin cd -- "$cwd"
    fi
  fi
  rm -f -- "$tmp"
  return $status_code
}
```

### `fish` (`~/.config/fish/functions/v.fish`)

```fish
function v --wraps vesper --description "Launch vesper and cd to its last directory on exit"
    set -l tmp (mktemp -t vesper-cwd.XXXXXX)
    command vesper --cwd-file $tmp $argv
    set -l status_code $status
    if test -r $tmp
        set -l cwd (string trim -- (cat $tmp))
        if test -n "$cwd" -a "$cwd" != "$PWD" -a -d "$cwd"
            builtin cd -- $cwd
        end
    end
    rm -f -- $tmp
    return $status_code
end
```
