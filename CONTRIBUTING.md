# Contributing to Vesper

Contributions are welcome. Before opening a pull request, review the constraints and workflow below.

## Requirements

- **Toolchain:** Swift 6.4 or later (`swift-tools-version: 6.4`), running on macOS 26 (Tahoe)+ on Apple Silicon (`arm64`).
- **Strict Concurrency & Warnings:** All targets compile in Swift 6 mode with strict concurrency checking and `-warnings-as-errors`. Compiler warnings fail the build.
- **Zero Third-Party Dependencies:** Vesper depends exclusively on the Swift standard library, Darwin/POSIX interfaces, and Apple system frameworks. Do not add external SwiftPM packages.

## Commit History

Vesper enforces a strict **one-file-per-commit** history:

- Each created or modified file must be committed individually in its own commit.
- Use Conventional Commit prefixes: `feat`, `fix`, `refactor`, `test`, `docs`, `chore` (optionally scoped by target, e.g., `feat(fs): enumerate directories with getattrlistbulk`).
- Keep commits atomic and focused; do not bundle unrelated edits or formatting changes.

## Verification

Before committing any Swift change or opening a pull request:

```sh
swift test
```

All tests must pass with zero compiler warnings. Do not weaken or delete assertions to make a test pass. New behavior in `VesperCore`, `VesperTerminal`, `VesperFS`, `VesperPreview`, or `VesperUI` should include corresponding unit tests.

## Pull Requests

- Target the `main` branch.
- Respect the module boundaries documented in [docs/architecture.md](docs/architecture.md); `VesperCore` must remain free of I/O and platform imports.
- Keep pull requests focused on a single feature, fix, or milestone item from [docs/roadmap.md](docs/roadmap.md).
- Describe the problem, the design choice, and how the change was verified.
