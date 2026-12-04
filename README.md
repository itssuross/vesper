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

## Usage & CLI Flags

```sh
vesper [options] [path]
```

| Flag | Description |
| --- | --- |
| `[path]` | Starting directory or file (defaults to current working directory; expands `~`) |
| `--cwd-file <path>` | Write the last visited directory to `<path>` on clean exit |
| `--no-graphics` | Disable Kitty Graphics image previews |
| `--theme <native\|tokyo-night>` | Color theme (`native` inherits terminal palette and transparency) |
| `--icons <auto\|nerd\|unicode\|ascii>` | Icon preset (`auto` selects Nerd Fonts on Ghostty) |
| `-a`, `--show-hidden` | Show hidden files on startup |
| `-v`, `--version` | Print version information |
| `-h`, `--help` | Show help message |

## Keybindings

| Key | Action |
| --- | --- |
| `j` / `k`, `↓` / `↑`, mouse wheel | Move selection down / up |
| `l` / `→` / `Enter` | Enter directory or open file |
| `h` / `←` / `Backspace` | Go to parent directory |
| `gg` / `G` | Jump to first / last entry |
| `Ctrl+u` / `Ctrl+d`, `PgUp` / `PgDn` | Page up / page down |
| `gh` / `gr` | Jump to `~` / `/` |
| `/` | Interactive fuzzy filter (`Enter` confirm, `Esc` cancel) |
| `.` | Toggle hidden files |
| `s` / `S` | Cycle sort key / toggle sort direction |
| `Space` | Toggle mark on selected entry |
| `u` / `Esc` | Clear all marks (and dismiss status message) |
| `yy` / `dd` / `p` | Yank (copy) / cut / paste (APFS `clonefile` CoW) |
| `D` / `Delete` | Move selected or marked items to macOS Trash (with confirmation) |
| `o` / `O` | Open with default app / reveal in Finder |
| `Ctrl+r` | Refresh active directory and preview |
| `?` | Toggle keybindings help overlay |
| `q` / `Ctrl+c` | Quit |

## Shell Integration (`cd` on Exit)

Add this wrapper function to `~/.zshrc` to change your shell's working directory to the last folder visited in Vesper (see [docs/cli-runtime.md](docs/cli-runtime.md) for `fish`):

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

## Documentation

- [Architecture](docs/architecture.md)
- [CLI Runtime & Shell Integration](docs/cli-runtime.md)
- [Roadmap](docs/roadmap.md)
- [Contributing](CONTRIBUTING.md)
- [Security Policy](SECURITY.md)

## License

MIT License. See [LICENSE](LICENSE).
