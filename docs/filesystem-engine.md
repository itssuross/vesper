# VesperFS Darwin & APFS Engine

`VesperFS` implements all filesystem scanning, copy-on-write mutation, live directory watching, Spotlight search, volume inspection, and macOS desktop integration for Vesper. It targets macOS 26 (Tahoe)+ on Apple Silicon (`arm64`) using only native Apple/Darwin modules (`Darwin`, `Foundation`, `CoreServices`, `UniformTypeIdentifiers`, `AppKit`, `Dispatch`) and zero third-party dependencies.

## Module Architecture

```
                         VesperCore.FileEntry
                                  ▲
                                  │
   BulkDirectoryScanner ──────────┘   (getattrlistbulk + readlinkat)
   FileTypeClassifier   ────────────► UTType tagClass lookup / .contentTypeKey
   FileOperations       ────────────► clonefile(2) / copyfile(3) / rename(2) / Trash
   VolumeInspector      ────────────► batched URLResourceKey / headless Finder aliases
   DirectoryWatcher     ────────────► FSEvents (Mach IPC) + O_EVTONLY DispatchSource
   SpotlightSearch      ────────────► synchronous MDQuery on GCD queue
   DesktopIntegration   ────────────► headless NSWorkspace + on-demand NSPasteboard
```

## `getattrlistbulk(2)` Binary Parsing Invariants

`BulkDirectoryScanner` eliminates per-entry `readdir(3)` + `lstat(2)` syscall overhead by fetching entry metadata in bulk into a reusable, 8-byte aligned heap buffer (`64 KiB` default, owned by a `~Copyable` struct whose `deinit` deallocates the buffer).

### Requested Attribute Bitmap

`attrlist` sets `bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)`, `fileattr = ATTR_FILE_TOTALSIZE`, and `options = UInt64(FSOPT_NOFOLLOW)` with the following `commonattr` bitmask:

| Packing Order | Attribute Bit | C Type | Parsing Invariant |
| --- | --- | --- | --- |
| 0 | *(entry length)* | `UInt32` | Leading byte length of the packed record; next record starts at `entryOffset + entryLength` (8-byte aligned). |
| 1 | `ATTR_CMN_RETURNED_ATTRS` | `attribute_set_t` | Kernel ABI always packs this immediately after entry length regardless of bit index. |
| 2 | `ATTR_CMN_ERROR` | `UInt32` | Kernel ABI always packs this immediately after `ATTR_CMN_RETURNED_ATTRS`; non-zero skips the failed entry without aborting the directory scan. |
| 3 | `ATTR_CMN_NAME` | `attrreference_t` | `attr_dataoffset` is relative to `&attrreference_t`, **not** the start of the entry. Trailing NUL byte is stripped before UTF-8 decoding. |
| 4 | `ATTR_CMN_OBJTYPE` | `fsobj_type_t` | Maps `VREG`, `VDIR`, `VLNK`, `VSOCK`, `VFIFO`, `VBLK`, `VCHR` directly to `VesperCore.EntryKind`. |
| 5 | `ATTR_CMN_MODTIME` | `timespec` | Preserves nanosecond precision (`tv_sec`, `tv_nsec`). |
| 6 | `ATTR_CMN_FNDRINFO` | 32 raw bytes | Big-endian `FinderFlags` live at bytes `8...9`; bit `0x4000` (`kIsInvisible`) marks Finder-hidden items. |
| 7 | `ATTR_CMN_ACCESSMASK` | `UInt32` | Masked with `0o7777` (`~S_IFMT`) so only POSIX permission bits are retained. |
| 8 | `ATTR_CMN_FLAGS` | `UInt32` | BSD `st_flags`: `UF_HIDDEN` (`0x8000`) marks hidden entries; `SF_FIRMLINK` identifies APFS synthetic firmlinks. |
| 9 | `ATTR_FILE_TOTALSIZE` | `off_t` (`Int64`) | Only present when `returned.fileattr` includes `ATTR_FILE_TOTALSIZE` (omitted for `VDIR`). |

### Safety & macOS 26 Edge Cases

- **Zero alignment UB:** Because variable-presence fields are packed sequentially by the kernel without C struct alignment guarantees inside a record, every field read verifies `cursor + MemoryLayout<T>.size <= entryEnd` and reads via `loadUnaligned(fromByteOffset:as:)`.
- **Hidden visibility:** An entry is hidden if its name begins with `"."`, `(bsdFlags & UInt32(UF_HIDDEN)) != 0`, or big-endian `FinderFlags & 0x4000 != 0`.
- **Symlink targets:** For `VLNK` entries, `readlinkat(dirfd, name, ...)` resolves the link target directly against the already-open `O_RDONLY | O_DIRECTORY | O_CLOEXEC` directory descriptor without re-traversing parent path components.
- **Firmlinks & packages:** Directories carrying `SF_FIRMLINK` issue a best-effort `stat(2)` refresh so root firmlinks (e.g., `/Users`, `/Applications`) report target timestamps and permissions rather than synthetic underlying stubs. Directory bundles (`.app`, `.bundle`, `.xcodeproj`) are flagged `isPackage = true` purely via `FileTypeClassifier.isPackageExtension` with zero extra syscalls.

## APFS Copy-on-Write (`clonefile`) vs. `copyfile(3)` Strategy

`FileOperations` prioritizes zero-copy APFS semantics while degrading cleanly across non-APFS or cross-volume destinations:

- **Non-directories (`copyItem`):** Invokes `clonefile(src, dst, CLONE_NOFOLLOW | CLONE_NOOWNERCOPY | CLONE_ACL)` first. On APFS volumes this shares data extents in O(1) while preserving extended attributes (`xattr`), ACLs, and symlink identity without dereferencing symlinks. On `EXDEV` (cross-volume) or `ENOTSUP` (ExFAT, SMB, FAT32), it falls back to `copyfile(3)` with `COPYFILE_ALL | COPYFILE_EXCL | COPYFILE_NOFOLLOW`.
- **Directories (`copyItem`):** Apple explicitly discourages raw `clonefile(2)` on directories. Instead, `FileOperations` verifies `lstat(dst)` does not already exist (throwing `EEXIST`), strips trailing slashes on `src` (so `copyfile` copies the directory itself rather than its contents), and calls `copyfile(3)` with `COPYFILE_CLONE | COPYFILE_RECURSIVE | COPYFILE_ALL | COPYFILE_NOFOLLOW`—falling back to `COPYFILE_RECURSIVE | COPYFILE_ALL | COPYFILE_NOFOLLOW` on `EXDEV`/`ENOTSUP`.
- **Atomic moves (`moveItem`):** Calls `rename(2)` first; on `EXDEV`, copies via `copyItem` and recursively unlinks the source tree.
- **Collision-safe destinations (`uniqueDestinationPath`):** Uses `lstat(2)` (catching broken symlinks as existing entries) to increment colliding names (`report.pdf` → `report 2.pdf` → `report 3.pdf`, `.gitignore` → `.gitignore 2`).
- **Trash integration (`trashItem`):** Wraps a per-call `FileManager().trashItem(at:resultingItemURL:)` synchronously so `AutoreleasingUnsafeMutablePointer<NSURL?>` never crosses an `await` suspension point and no shared `FileManager.default` delegate state is touched.

## Volume Capabilities & Headless Finder Aliases

`VolumeInspector.capabilities(for:)` batches `.volumeSupportsFileCloningKey`, `.volumeIsLocalKey`, and `.volumeIsReadOnlyKey` into a single `URL.resourceValues(forKeys:)` call (one underlying `getattrlist(2)`).

`VolumeInspector.resolveAlias(at:)` guards against macOS's quirk where `isAliasFileKey` reports `true` for both Finder aliases and POSIX symlinks by requiring `isAliasFile == true && isSymbolicLink == false`. Finder aliases are resolved with `[.withoutUI, .withoutMounting]` so a headless terminal process never spawns blocking Finder mount dialogs.

## `UTType` Hot-Path Classification

`FileTypeClassifier` avoids per-row disk I/O during directory rendering by querying LaunchServices' in-memory type registry via `UTType(tag: ext, tagClass: .filenameExtension, conformingTo: nil)`.

> **Important `UTType` subtlety:** `UTType(filenameExtension:)` defaults `conformingTo` to `.data`. Because macOS packages (`.app`, `.bundle`, `.xcodeproj`) conform to `com.apple.package` → `public.directory` rather than `public.data`, the default initializer filters them out into dynamic types. Using `tagClass: .filenameExtension` with `conformingTo: nil` (and `conformingTo: .package` plus `!type.isDynamic` in `isPackageExtension`) classifies both data files and directory bundles accurately with zero filesystem I/O.

For extensionless paths (such as `Makefile` or bare folders) or unknown dynamic extensions, `classify(url:)` falls back to `URL.resourceValues(forKeys: [.contentTypeKey])`.

## Hybrid `FSEvents` + `O_EVTONLY` Watching

`DirectoryWatcher` separates recursive tree invalidation from immediate active-directory vnode tracking:

| Watcher | Mechanism | FD Cost | Strengths & Lifecycle |
| --- | --- | --- | --- |
| `watchFSEvents(paths:latency:)` | `CoreServices.FSEventStreamCreate` (`UseCFTypes \| NoDefer \| FileEvents`) | 0 FDs (Mach IPC to `fseventsd`) | Recursive file-level change batches with immediate first-event delivery and temporal coalescing. Scheduled exclusively via `FSEventStreamSetDispatchQueue` (never deprecated RunLoop APIs). `Unmanaged` context box is released by `FSEventStreamContext.release` during `onTermination` (`Stop` → `Invalidate` → `Release`). |
| `watchVnode(path:)` | `DispatchSource.makeFileSystemObjectSource` over `O_EVTONLY \| O_CLOEXEC` | 1 FD per watched vnode | Sub-millisecond kernel `kqueue` (`EVFILT_VNODE`) alerts for `.write`, `.delete`, `.rename`, `.attrib`, and `.revoke` without blocking volume unmounts. `onTermination` is assigned after `source.resume()` so cancellation always runs `setCancelHandler` and closes the FD cleanly. |

Callers should restrict `watchVnode` to the active directory, its parent, and an active preview target (2–3 descriptors total) to prevent FD exhaustion.

## Headless `MDQuery` Spotlight Search

`SpotlightSearch` uses `CoreServices.MDQuery` directly instead of `NSMetadataQuery` because `NSMetadataQuery` requires an active `RunLoop` on its starting thread.

- `escapeQueryValue(_:)` escapes `\`, `"`, and `'` per Apple's File Metadata Query Expression Syntax.
- `buildFilenamePredicate(matching:)` formats `kMDItemFSName == "*<escaped>*"cd` for case- and diacritic-insensitive filename matching.
- `search(query:scopePaths:maxResults:)` runs `MDQueryCreate` → `MDQuerySetSearchScope` → `MDQuerySetMaxCount` → `MDQueryExecute(..., kMDQuerySynchronous)` on a background `DispatchQueue` bridged to Swift concurrency via `withCheckedContinuation`.

## Headless `NSWorkspace` & `NSPasteboard` (macOS 26 Caveats)

`DesktopIntegration` integrates with Finder and the system clipboard while keeping Vesper strictly headless:

- **No Dock icon:** `DesktopIntegration` never references `NSApplication.shared`. `NSWorkspace.shared.open(_:configuration:)`, `open(_:withApplicationAt:configuration:)`, and `activateFileViewerSelecting(_:)` are documented thread-safe without AppKit application bootstrapping.
- **No deprecated pasteboard constants:** All clipboard operations use `NSPasteboard.general` (never deprecated `generalPboard`).
- **macOS 26 Pasteboard Privacy:** `readFileURLsFromPasteboard()` reads `[NSURL.self]` with `[.urlReadingFileURLsOnly: true]` strictly on explicit user paste commands—never via background polling—avoiding unsolicited macOS 26 clipboard privacy prompts.
