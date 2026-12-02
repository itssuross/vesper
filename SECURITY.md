# Security Policy

## Supported Versions

Vesper targets macOS 26 (Tahoe) and later on Apple Silicon (`arm64`) exclusively. Security fixes are applied to the latest release on `main`.

| Version | Supported |
| --- | --- |
| Latest release (`main`) | Yes |
| Earlier pre-1.0 releases | No |

## Reporting a Vulnerability

Do not open a public GitHub issue for security vulnerabilities.

Report vulnerabilities privately through GitHub Security Advisories:

https://github.com/itssuross/vesper/security/advisories/new

Include:

- A clear description of the vulnerability and its impact (for example, terminal escape sequence injection, path traversal, or unsafe symlink/APFS handling).
- Steps to reproduce or a minimal proof of concept.
- Your macOS version, Swift toolchain version, and terminal emulator.

You can expect an initial acknowledgment within 72 hours. Once validated, a fix will be prepared and coordinated before public disclosure.
