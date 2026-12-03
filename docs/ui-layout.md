# VesperUI Layout, Theming, and Rendering

`VesperUI` is a pure rendering module that depends exclusively on `VesperCore` and `VesperTerminal`. It imports no `Darwin`, `Foundation`, `VesperFS`, or `VesperPreview` APIs. Every frame is a deterministic function from `RenderContext` into a `ScreenBuffer` cell grid and a `RenderOutput` descriptor.

## Responsive Miller-Column Layout

`ExplorerView.render(into:context:)` partitions the terminal into three vertical bands:

- **Row `0` (Header):** Home-abbreviated `currentPath` plus selected entry name on the left (middle-truncated via `DisplayWidth` so wide characters never overflow), and right-aligned badges for marked count (`M:N`), hidden-file visibility (`H`), and active sort order (`name ↑`, `size ↓`, etc.).
- **Rows `1 ..< rows - 1` (Miller Columns):** Widths come from `ColumnLayout(cols:)`, adjusted to reserve 1-column vertical dividers (`│`) so panes and dividers sum exactly to `buffer.cols`:
  - **`cols >= 80` (3-column):** Parent (`cols/6 - 1`) + divider + Current (`cols/3 - 1`) + divider + Preview (`cols - parent - current`).
  - **`40 <= cols < 80` (2-column):** Current (`cols/2`) + divider + Preview (`cols - current - 1`).
  - **`cols < 40` (1-column):** Current (`cols`), no dividers, preview collapsed.
  - **`cols < 4 || rows < 3` (degenerate):** Buffer is cleared and rendering exits cleanly with `imagePlacement = nil`.
- **Row `rows - 1` (Bottom Bar):** Displays the interactive fuzzy filter prompt (`/<query>_`) with match counts in `.filter` mode, or POSIX permissions, compact byte size, status messages, pending key prefix, clipboard badge (`YANK:N` / `CUT:N`), and selection index (`i/N`) in normal mode.

## Terminal-Native Theming

`Theme.native` is the default theme and intentionally leaves `base.fg` and `base.bg` as `.default` while mapping semantic roles to ANSI-16 palette indices (`ansi(4)` directories, `ansi(6)` symlinks, `ansi(2)` executables, `ansi(3)` marks and fuzzy-match highlights, `ansi(1)` errors and destructive modals) and terminal attributes (`.dim` borders/hidden/muted text, `.reverse` + `.bold` active selection).

Because no hardcoded RGB background is painted, Vesper automatically inherits Ghostty's configured palette, window transparency, and macOS light/dark appearance switches. Users who prefer an explicit 24-bit palette can select `Theme.tokyoNight`.

## Icon Sets and Capability Fallback

`IconSet` provides three presets:

- **`.nerdFont`:** Uses Nerd Font glyphs bundled directly in Ghostty (directories, symlinks, `.app` packages, Swift, Rust, C/C++, Markdown, JSON/YAML/TOML, shell scripts, images, PDFs, archives, executables, and generic files).
- **`.unicode`:** Single-column universal Unicode symbols that render cleanly without a patched font.
- **`.ascii`:** Pure 7-bit ASCII indicators for conservative terminals.

`IconSet.recommended(for:)` selects `.nerdFont` when `capabilities.kittyGraphics || capabilities.kittyKeyboard` is true and falls back to `.unicode` otherwise.

## Preview Decoupling and Kitty Graphics Coordination

To keep `VesperUI` independent of `VesperPreview` and Apple graphics frameworks, `VesperCLI` translates preview results into the pure `PreviewPaneModel` enum (`.empty`, `.loading`, `.directory`, `.text`, `.hex`, `.image`, `.metadata`, `.error`).

For `.image(pixelWidth:pixelHeight:metadataLines:)`:

1. `PaneRenderer.renderPreviewPane` reserves up to two bottom rows for concise metadata captions when `rect.height >= 4`.
2. The remaining top area becomes a 0-based `PaneRect` returned as `RenderOutput.imagePlacement` (or `nil` if smaller than `2 × 2` cells or when the preview column is collapsed).
3. Whenever a modal overlay (`.help` or `.confirmTrash`) is active, `ExplorerView` forces `imagePlacement = nil`. `VesperCLI` uses this signal to clear active Kitty Graphics placements so terminal images never bleed above modal dialogs.

## Pure `ScreenBuffer` UI Testing

Because `ExplorerView.render` writes only to an in-memory `ScreenBuffer`, the entire UI layer is tested deterministically in `VesperUITests` without a TTY or filesystem:

- `ThemeAndIconSetTests` verifies `.native` default-color invariants, `.tokyoNight` TrueColor tokens, capability-based icon selection, and entry glyph resolution.
- `FormattingTests` covers 1024-base byte sizing, 10-character POSIX permission strings, segment-boundary `~` home abbreviation, and CJK-safe middle truncation.
- `ExplorerViewTests` renders complete `ExplorerState` scenes across `120×30`, `70×20`, `32×12`, and `4×3` buffers, asserting ANSI diff output for headers, columns, fuzzy filter prompts, modals, and `imagePlacement` suppression.
