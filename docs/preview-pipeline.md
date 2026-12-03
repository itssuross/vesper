# VesperPreview Async Preview Pipeline

`VesperPreview` generates bounded, sanitized, and cancellable previews for the active Miller column selection. It relies exclusively on native Apple/Darwin modules (`Darwin`, `Foundation`, `CoreGraphics`, `ImageIO`, `QuickLookThumbnailing`, `UniformTypeIdentifiers`, `Synchronization`) plus `VesperCore` and `VesperFS`, with zero third-party dependencies and without ever bootstrapping `NSApplication.shared`.

## Pipeline Architecture & Routing

```
PreviewRequest (entry, text/pixel bounds, allowGraphics)
       │
       ▼
PreviewCache (Mutex-backed LRU keyed by path + stat + geometry)
       │ miss
       ▼
PreviewPipeline.load(_:)
 ├── Navigable directory (.directory && !isPackage)
 │     └── BulkDirectoryScanner.scan ──► SortOptions.default ──► .directory(entries, totalCount)
 ├── Special nodes (.socket, .fifo, .blockDevice, .charDevice, .unknown)
 │     └── .metadataOnly (never calls open(2))
 ├── FileTypeClassifier (filenameExtension hot path, URL .contentTypeKey fallback)
 │     ├── Package / Archive ──────────► .metadataOnly
 │     ├── Image / PDF
 │     │     ├── allowGraphics && bounds > 0 ──► ThumbnailRenderer ──► .image (fallback: .metadataOnly)
 │     │     └── graphics disabled ───────────► .metadataOnly
 │     └── Regular file ───────────────► TextAndHexReader ──► .empty | .text | .hex
 └── I/O error ────────────────────────► .error (not cached)
```

`PreviewPipeline` is `Sendable` and safe to invoke concurrently from structured concurrency tasks. Transient `.error` results and cancelled loads are intentionally never inserted into the cache so subsequent retries recover automatically.

## Bounded Non-Blocking I/O & ANSI Sanitization

`TextAndHexReader` guards against slow reads, huge files, blocking special nodes, and terminal escape injection:

1. **Non-blocking regular-file check:** Files are opened with `O_RDONLY | O_NONBLOCK | O_CLOEXEC` (retrying on `EINTR`). Immediately after `open(2)`, `fstat(2)` verifies `(st_mode & S_IFMT) == S_IFREG`. Directories fail with `EISDIR` and FIFOs, sockets, or device nodes fail immediately with `EINVAL` without blocking.
2. **Bounded reads:** At most `maxBytes` (default `64 KiB`) are read in a partial-read loop handling `EINTR` and `EAGAIN`/`EWOULDBLOCK`. Zero-byte files return `(.empty, .empty)`.
3. **Binary heuristic:** Up to the first `8,192` bytes are scanned. Any `0x00` byte or more than `10%` non-whitespace ASCII control bytes (excluding `\t`, `\n`, `\r`, `\f`, and `ESC` so short ANSI-colored logs remain text) routes to canonical 16-byte `hexdump -C` formatting (`00000000  48 65 6c ...  |Hel...|`), capped at `maxLines`.
4. **Terminal escape sanitization:** UTF-8 text is normalized (`\r\n` and `\r` → `\n`), tabs are expanded to 4 spaces, and all ANSI/VT escape sequences—7-bit and 8-bit CSI, OSC (BEL or ST terminated), DCS/SOS/PM/APC (including Kitty Graphics sequences), and remaining C0/C1/DEL control characters—are stripped before returning lines. Untrusted file contents can never inject raw escape sequences into Ghostty.

## Graphical Rasterization (`ImageIO` vs. `QuickLookThumbnailing`)

`ThumbnailRenderer` outputs compact PNG `[UInt8]` payloads plus exact `(pixelWidth, pixelHeight)` ready for Kitty Graphics Protocol (`f=100`) transmission:

- **`ImageIO` fast path (`isImage == true`):** Uses `CGImageSourceCreateWithURL` and `CGImageSourceCreateThumbnailAtIndex` with `kCGImageSourceCreateThumbnailFromImageAlways`, `kCGImageSourceCreateThumbnailWithTransform` (respecting EXIF orientation), and `kCGImageSourceThumbnailMaxPixelSize = max(maxPixelWidth, maxPixelHeight)`. If the aspect ratio causes either axis to exceed the target pane box, a second constrained pass fits both dimensions cleanly before encoding to PNG via `CGImageDestinationCreateWithData(..., UTType.png.identifier, 1, nil)`.
- **`QuickLookThumbnailing` path (PDFs & fallback):** Uses `QLThumbnailGenerator.shared.generateBestRepresentation(for:)` with `scale: 1.0`, `representationTypes: .thumbnail`, and `iconMode = false`. Because `QLThumbnailGenerator` talks to the system thumbnailing daemon over XPC, it works in a headless CLI without `NSApplication` or `RunLoop.main`.
- **Swift 6 concurrency boundary:** `QLThumbnailRepresentation` is a non-`Sendable` Objective-C object. `ThumbnailRenderer` extracts `representation.cgImage` (an immutable, `Sendable` `CGImage`) immediately inside the async helper before encoding to PNG bytes.

## `Mutex`-Backed LRU Caching & Stat-Key Invalidation

`PreviewCache` protects its hash map and recency list with `Synchronization.Mutex` for low-overhead, lock-confined synchronous access:

- **Automatic edit invalidation:** `PreviewCacheKey` embeds `(path, size, modifiedSeconds, modifiedNanoseconds, maxPixelWidth, maxPixelHeight, allowGraphics)`. Any file modification or pane resize produces a distinct key and naturally bypasses stale entries without requiring eager invalidation on every write.
- **Explicit invalidation:** `invalidate(path:)` purges all cached variants for a path (across sizes/graphics modes) when `FSEvents` or user mutations modify a file; `removeAll()` clears the cache on global resets.
- **Dual-budget eviction:** Evicts least-recently-used entries whenever `count > maxEntries` (default `64`) or estimated `bytes > maxBytes` (default `16 MiB`). Single items exceeding `maxBytes` are skipped rather than flushing the entire cache.

## Task Cancellation

Rapid cursor movement in the Miller columns cancels in-flight preview tasks. `PreviewPipeline` checks `Task.isCancelled` before starting work, and `ThumbnailRenderer` calls `try Task.checkCancellation()` both before and after `ImageIO` decoding and QuickLook XPC calls so superseded thumbnails exit promptly without populating the cache.
