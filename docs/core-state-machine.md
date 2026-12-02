# VesperCore State Machine

`VesperCore` is a pure Swift standard-library module with zero I/O, zero `Darwin` imports, and zero `Foundation` dependencies. Every user interaction, filesystem result, and terminal resize flows through a single synchronous reducer so behavioral correctness is verified deterministically in `XCTest` without a TTY or live filesystem.

## Unidirectional State / Action / Effect Loop

```
  KeyEvent ──► Keymap.resolve() ──► ExplorerAction
                                           │
  FS / Preview / Resize / Errors ──────────┤
                                           ▼
               ExplorerReducer.reduce(state: inout ExplorerState, action: ExplorerAction)
                                           │
                      ┌────────────────────┴────────────────────┐
                      ▼                                         ▼
              Updated ExplorerState                     [ExplorerEffect]
               (rendered by VesperUI)              (executed by VesperCLI)
                                                                │
                                                                └──► feeds async ExplorerActions back
```

1. **Pure State (`ExplorerState`)**: Stores normalized POSIX paths (`currentPath`, `parentPath`), column entry arrays (`parentEntries`, `rawEntries`, `visibleEntries`, `previewEntries`), cursor and viewport state (`selectedIndex`, `scrollOffset`, `terminalCols`, `terminalRows`), `selectionMemory`, `markedPaths`, `sortOptions`, `showHidden`, modal `mode`, `clipboard`, and `statusMessage`.
2. **Typed Actions (`ExplorerAction`)**: Unified union covering navigation, view/sort toggles, marks, filter/modals, file operations, async runtime callbacks (`.directoryLoaded`, `.parentLoaded`, `.previewDirectoryLoaded`, `.directoryLoadFailed`, `.operationCompleted`, `.operationFailed`, `.terminalResized`), and `.quit`.
3. **Declarative Effects (`ExplorerEffect`)**: The reducer never performs syscalls or launches tasks. Instead, it returns value-type effect descriptions (`.loadDirectory`, `.loadParent`, `.loadPreview`, `.copyPaths`, `.movePaths`, `.trashPaths`, `.openFile`, `.revealInFinder`, `.syncSystemClipboard`) that `VesperCLI` executes asynchronously.

## Visible Entry Pipeline & Viewport Invariants

`rawEntries` holds the unfiltered listing returned by `VesperFS`. Whenever `rawEntries`, `showHidden`, `sortOptions`, or an active `.filter(query:)` changes, `ExplorerReducer` recomputes `visibleEntries`:

1. `SortOptions.apply(to:showHidden:)` filters hidden entries (unless `showHidden` is enabled), optionally groups navigable directories (`kind == .directory && !isPackage`) ahead of files/packages, sorts by `SortKey` (`.name`, `.size`, `.modified`, `.extension`) using pure-Swift natural numeric comparison, and breaks ties deterministically by UTF-8 byte order and `fullPath`.
2. When `mode == .filter(let query)` with a non-empty query, `FuzzyMatcher.filter(query:entries:)` ranks case-insensitive subsequence matches via dynamic programming (rewarding start-of-string, word boundaries, camelCase transitions, and consecutive runs while penalizing gaps and excess length).
3. Cursor preservation attempts to keep `selectedIndex` pinned to the same entry name across sort/filter/reload updates.
4. `clampSelectionAndScroll` enforces two invariants after every transition or terminal resize:
   - `selectedIndex` stays within `0..<visibleEntries.count` (or `0` when empty).
   - `scrollOffset` stays within `0...max(0, visibleEntries.count - viewportHeight)` with `selectedIndex` visible inside `[scrollOffset, scrollOffset + viewportHeight - 1]`.

## `selectionMemory` Semantics

`selectionMemory: [String: String]` maps a normalized directory path to the last selected entry name in that directory:

- **Cursor movement**: Every selection change records `selectionMemory[currentPath] = selectedEntry.name`.
- **Entering a directory (`.enterSelected`)**: Saves the entered directory's name under the leaving path before switching `currentPath`. When the target directory finishes loading, its previous cursor entry is restored if still present.
- **Ascending to parent (`.goToParent`)**: Saves the current directory's cursor under `currentPath` AND writes the leaving directory's basename (`ExplorerState.lastPathComponent(of:)`) under `parentPath`. When the parent directory loads, the cursor lands directly on the subdirectory the user just exited.
- **Jumping (`.jumpToPath`)**: Saves the leaving directory's cursor before navigating so returning later restores context.

## `Keymap` Prefix Trie

`Keymap` stores bindings in a value-type prefix trie keyed by `KeyEvent` (`code` + `modifiers` bitmask):

- `resolve(_ sequence: [KeyEvent]) -> KeyLookupResult` returns:
  - `.matched(ExplorerAction)` when the sequence lands on a terminal binding (e.g., `j`, `Ctrl+u`, `gg`, `gh`, `yy`).
  - `.pending` when the sequence is a valid prefix of a longer chord (e.g., `g`, `y`, `d`).
  - `.unmatched` when the sequence is empty or diverges from all bindings (e.g., `gz`, `Alt+j`, `ggg`).
- Modifiers are part of the trie edge key, so `d` (`.pending` for `dd`) and `Ctrl+d` (`.matched(.pageDown)`) never collide.

## Stale-Load Guards & Two-Step Destructive Ops

Because directory listings and previews run asynchronously off the main event loop, responses can arrive out of order during rapid navigation:

- `.directoryLoaded(path:entries:)` and `.directoryLoadFailed(path:message:)` are ignored unless `ExplorerState.normalizePath(path) == state.currentPath`.
- `.parentLoaded(path:entries:)` is ignored unless `ExplorerState.normalizePath(path) == state.parentPath`.
- `.previewDirectoryLoaded(path:entries:)` is ignored unless `ExplorerState.normalizePath(path)` matches `state.selectedEntry?.fullPath`.
- Navigating or changing selection clears `previewEntries` immediately before emitting `.loadPreview(state.selectedEntry)`.

Destructive trash operations are always two-step: `.requestTrash` transitions `mode` to `.confirmTrash(paths:)` with zero side effects; only `.confirmTrash` while in `.confirmTrash` emits `.trashPaths(paths)` and resets `mode` to `.normal`. Any `.dismissModal` cancels the confirmation without emitting effects.
