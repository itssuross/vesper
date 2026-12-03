# Native macOS 26 (Tahoe) & Swift 6.4 Technical Reference for a Zero-Dependency arm64 TUI File Explorer

Target platform: **macOS 26 (Tahoe)+**, **Apple Silicon (`arm64`)**, **Swift 6.4** (SwiftPM, `Swift Build` default build system, zero third-party dependencies), **Ghostty** primary terminal.

---

## 1. High-Performance Darwin Filesystem & APFS APIs

### 1.1 `getattrlistbulk` (`Darwin`) in Swift 6.4

`getattrlistbulk(2)` enumerates a directory and retrieves per-entry metadata in a single kernel transition per buffer fill, eliminating the `N + 1` `readdir`/`lstat` syscall overhead ([`getattrlistbulk(2)` man page](https://man.freebsd.org/cgi/man.cgi?query=getattrlistbulk&sektion=2&manpath=macOS+13.6.5)).

#### Required Imports & C Signature

```swift
import Darwin
```

```c
int getattrlistbulk(
    int dirfd,
    struct attrlist *attrList,
    void *attrBuf,
    size_t attrBufSize,
    uint64_t options
);
```

In Swift's `Darwin` overlay, `getattrlistbulk` is imported as:

```swift
public func getattrlistbulk(
    _ dirfd: Int32,
    _ attrList: UnsafeMutableRawPointer!,
    _ attrBuf: UnsafeMutableRawPointer!,
    _ attrBufSize: Int,
    _ options: UInt64
) -> Int32
```

#### Exact `attrlist` Setup & Mandatory Ordering

Per [`getattrlistbulk(2)`](https://github.com/apple/darwin-xnu/blob/master/bsd/man/man2/getattrlistbulk.2) and [`getattrlist(2)`](https://leancrew.com/all-this/man/man2/getattrlist.html):

1. `bitmapcount` **must** be `UInt16(ATTR_BIT_MAP_COUNT)` (`5`), or the syscall returns `EINVAL`.
2. `commonattr` **must** include `ATTR_CMN_RETURNED_ATTRS` (or `ATTR_CMN_NAME`, otherwise `EINVAL`). Always request both `ATTR_CMN_RETURNED_ATTRS` and `ATTR_CMN_ERROR` so per-entry errors and omitted attributes on heterogeneous filesystems (e.g., SMB/FUSE mounts) can be decoded safely.
3. Volume attributes (`volattr`) are forbidden (`EINVAL`).
4. Attributes are packed into each entry in strict **bit-index order** within `commonattr`, then `dirattr` (for directories) or `fileattr` (for non-directories), then `forkattr`.

| Attribute Bit | Group | C Type | Notes |
| --- | --- | --- | --- |
| `ATTR_CMN_RETURNED_ATTRS` | `commonattr` | `attribute_set_t` | Always placed immediately after the leading `uint32_t` entry length. |
| `ATTR_CMN_NAME` | `commonattr` | `attrreference_t` | `attr_dataoffset` is relative to `&attrreference_t`, **not** entry start ([`getattrlistbulk` spec](https://github.com/quivent/getattrlistbulk-rs/blob/main/SPECIFICATION.md)). |
| `ATTR_CMN_OBJTYPE` | `commonattr` | `fsobj_type_t` (`UInt32`) | Values from `enum vtype` (`VREG`, `VDIR`, `VLNK`, `VSOCK`, `VFIFO`, `VCHR`, `VBLK`). |
| `ATTR_CMN_MODTIME` | `commonattr` | `timespec` (`tv_sec`, `tv_nsec`) | 16 bytes on `arm64`. |
| `ATTR_CMN_FNDRINFO` | `commonattr` | `32` raw bytes | Bytes 8–9 hold big-endian `FinderFlags`; bit `0x4000` is `kIsInvisible`. |
| `ATTR_CMN_ACCESSMASK` | `commonattr` | `UInt32` | POSIX mode bits (`st_mode & 0o7777` + type bits). |
| `ATTR_CMN_FLAGS` | `commonattr` | `UInt32` | BSD `st_flags`: `UF_HIDDEN` (`0x00008000`), `SF_FIRMLINK` (`0x00800000`), `UF_IMMUTABLE`, etc. |
| `ATTR_CMN_ERROR` | `commonattr` | `UInt32` | Placed immediately after `ATTR_CMN_RETURNED_ATTRS`; non-zero indicates per-entry `errno`. |
| `ATTR_FILE_TOTALSIZE` | `fileattr` | `off_t` (`Int64`) | Logical size of data + resource forks; only present for non-directories (`VDIR` omits `fileattr`). |

> **macOS 26 / APFS Gotchas**
> - **Mount points & Firmlinks**: A directory with `SF_FIRMLINK` in `ATTR_CMN_FLAGS` or `DIR_MNTSTATUS_MNTPOINT` in `ATTR_DIR_MOUNTSTATUS` returns attributes of the *underlying* firmlink/mountpoint entry, not its target; issue a follow-up `getattrlist(2)` if target metadata is required ([`getattrlistbulk(2)`](https://github.com/apple/darwin-xnu/blob/master/bsd/man/man2/getattrlistbulk.2)).
> - **Hidden items**: A file is Finder-hidden if its name starts with `.`, OR `(flags & UInt32(UF_HIDDEN)) != 0`, OR `(finderFlags & 0x4000) != 0` (`kIsInvisible` at big-endian offset `8` of the 32-byte `ATTR_CMN_FNDRINFO` blob).
> - **Buffer alignment**: Each entry starts at an **8-byte aligned** offset from the start of `attrBuf` (`entryPtr += Int(entryLength)`). Within an entry, `getattrlistbulk` packs fields sequentially according to the kernel ABI (4-byte aligned for 32-bit fields, 8-byte aligned on `arm64` for `timespec`/`off_t` only if `FSOPT_PACK_INVAL_ATTRS` is not disrupting layout—never assume C struct padding matches a variable-presence stream). Always read fields sequentially using `RawSpan.load(as:)` (Swift 6.4 [SE-0525](https://github.com/swiftlang/swift-evolution/blob/main/proposals/0525-rawspan-safe-loading-api.md)) or `UnsafeRawPointer.loadUnaligned(fromByteOffset:as:)` to eliminate alignment UB completely.

#### Safe Swift 6.4 Implementation (Zero Alignment UB)

```swift
import Darwin

public struct BulkDirEntry: Sendable {
    public let name: String
    public let objType: fsobj_type_t
    public let modTime: timespec
    public let accessMask: UInt32
    public let bsdFlags: UInt32
    public let isFinderInvisible: Bool
    public let totalSize: Int64
}

public func readDirectoryBulk(path: String, bufferSize: Int = 64 * 1024) throws(ErrnoError) -> [BulkDirEntry] {
    let dirfd = open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
    guard dirfd >= 0 else { throw ErrnoError(errno) }
    defer { close(dirfd) }

    var attrList = attrlist()
    attrList.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
    attrList.commonattr = attrgroup_t(
        ATTR_CMN_RETURNED_ATTRS |
        ATTR_CMN_NAME |
        ATTR_CMN_OBJTYPE |
        ATTR_CMN_MODTIME |
        ATTR_CMN_FNDRINFO |
        ATTR_CMN_ACCESSMASK |
        ATTR_CMN_FLAGS |
        ATTR_CMN_ERROR
    )
    attrList.fileattr = attrgroup_t(ATTR_FILE_TOTALSIZE)

    // 8-byte aligned heap buffer (reusable across frames in a persistent reader)
    let rawBuf = UnsafeMutableRawBufferPointer.allocate(byteCount: bufferSize, alignment: 8)
    defer { rawBuf.deallocate() }

    var entries: [BulkDirEntry] = []
    entries.reserveCapacity(256)

    while true {
        let count = withUnsafeMutablePointer(to: &attrList) { listPtr in
            getattrlistbulk(dirfd, listPtr, rawBuf.baseAddress!, bufferSize, UInt64(FSOPT_NOFOLLOW))
        }
        if count == 0 { break }
        if count < 0 { throw ErrnoError(errno) }

        var entryOffset = 0
        for _ in 0..<Int(count) {
            guard entryOffset + 4 <= bufferSize else { break }
            let entryLength = Int(rawBuf.loadUnaligned(fromByteOffset: entryOffset, as: UInt32.self))
            guard entryLength >= 4, entryOffset + entryLength <= bufferSize else { break }
            defer { entryOffset += entryLength }

            var cursor = entryOffset + 4

            // 1. ATTR_CMN_RETURNED_ATTRS (always first after length)
            let returned = rawBuf.loadUnaligned(fromByteOffset: cursor, as: attribute_set_t.self)
            cursor += MemoryLayout<attribute_set_t>.size

            // 2. ATTR_CMN_ERROR (always immediately after returned attrs)
            if (returned.commonattr & attrgroup_t(ATTR_CMN_ERROR)) != 0 {
                let entryErr = rawBuf.loadUnaligned(fromByteOffset: cursor, as: UInt32.self)
                cursor += MemoryLayout<UInt32>.size
                if entryErr != 0 { continue }
            }

            // 3. ATTR_CMN_NAME (attrreference_t: offset is relative to THIS cursor!)
            var name = ""
            if (returned.commonattr & attrgroup_t(ATTR_CMN_NAME)) != 0 {
                let refOffset = cursor
                let ref = rawBuf.loadUnaligned(fromByteOffset: cursor, as: attrreference_t.self)
                cursor += MemoryLayout<attrreference_t>.size
                let strStart = refOffset + Int(ref.attr_dataoffset)
                let strLen = Int(ref.attr_length)
                if strStart >= entryOffset, strLen > 0, strStart + strLen <= entryOffset + entryLength {
                    let slice = UnsafeRawBufferPointer(rebasing: rawBuf[strStart..<(strStart + strLen)])
                    // Strip trailing NUL terminator
                    let utf8Count = slice.last == 0 ? strLen - 1 : strLen
                    name = String(decoding: slice.prefix(utf8Count), as: UTF8.self)
                }
            }

            // 4. ATTR_CMN_OBJTYPE
            var objType: fsobj_type_t = 0
            if (returned.commonattr & attrgroup_t(ATTR_CMN_OBJTYPE)) != 0 {
                objType = rawBuf.loadUnaligned(fromByteOffset: cursor, as: fsobj_type_t.self)
                cursor += MemoryLayout<fsobj_type_t>.size
            }

            // 5. ATTR_CMN_MODTIME
            var modTime = timespec()
            if (returned.commonattr & attrgroup_t(ATTR_CMN_MODTIME)) != 0 {
                modTime = rawBuf.loadUnaligned(fromByteOffset: cursor, as: timespec.self)
                cursor += MemoryLayout<timespec>.size
            }

            // 6. ATTR_CMN_FNDRINFO (32 bytes; big-endian FinderFlags at bytes 8..9)
            var isFinderInvisible = false
            if (returned.commonattr & attrgroup_t(ATTR_CMN_FNDRINFO)) != 0 {
                let hi = UInt16(rawBuf[cursor + 8])
                let lo = UInt16(rawBuf[cursor + 9])
                let finderFlags = (hi << 8) | lo
                isFinderInvisible = (finderFlags & 0x4000) != 0
                cursor += 32
            }

            // 7. ATTR_CMN_ACCESSMASK
            var accessMask: UInt32 = 0
            if (returned.commonattr & attrgroup_t(ATTR_CMN_ACCESSMASK)) != 0 {
                accessMask = rawBuf.loadUnaligned(fromByteOffset: cursor, as: UInt32.self)
                cursor += MemoryLayout<UInt32>.size
            }

            // 8. ATTR_CMN_FLAGS
            var bsdFlags: UInt32 = 0
            if (returned.commonattr & attrgroup_t(ATTR_CMN_FLAGS)) != 0 {
                bsdFlags = rawBuf.loadUnaligned(fromByteOffset: cursor, as: UInt32.self)
                cursor += MemoryLayout<UInt32>.size
            }

            // 9. ATTR_FILE_TOTALSIZE (non-directories only)
            var totalSize: Int64 = 0
            if (returned.fileattr & attrgroup_t(ATTR_FILE_TOTALSIZE)) != 0 {
                totalSize = rawBuf.loadUnaligned(fromByteOffset: cursor, as: off_t.self)
                cursor += MemoryLayout<off_t>.size
            }

            entries.append(BulkDirEntry(
                name: name,
                objType: objType,
                modTime: modTime,
                accessMask: accessMask,
                bsdFlags: bsdFlags,
                isFinderInvisible: isFinderInvisible,
                totalSize: totalSize
            ))
        }
    }
    return entries
}
```

---

### 1.2 APFS Copy-on-Write Cloning (`clonefile` / `clonefileat`)

Per [`clonefile(2)`](https://leancrew.com/all-this/man/man2/clonefile.html), APFS clones share data blocks immediately with O(1) metadata cost while giving `dst` its own independent copy of attributes and extended attributes (`xattr`).

#### Exact Signatures & Flags (`import Darwin`)

```swift
public func clonefile(_ src: UnsafePointer<CChar>!, _ dst: UnsafePointer<CChar>!, _ flags: UInt32) -> Int32
public func clonefileat(
    _ src_dirfd: Int32, _ src: UnsafePointer<CChar>!,
    _ dst_dirfd: Int32, _ dst: UnsafePointer<CChar>!,
    _ flags: UInt32
) -> Int32
```

| Flag | Behavior |
| --- | --- |
| `CLONE_NOFOLLOW` | Do not follow a symbolic link at the final path component of `src`; clone the symlink itself. |
| `CLONE_NOOWNERCOPY` | Set ownership on `dst` as if created by `openat(2)`/`mkdirat(2)` (avoids `EPERM` when cloning files owned by another user without root). |
| `CLONE_ACL` | Copy ACLs from `src` in addition to applying target directory inherited ACLs. |

#### Behavioral Nuances & Cross-Volume Fallback

- **Extended Attributes (`xattr`)**: `clonefile(2)` automatically preserves all `xattr`s (Finder tags, quarantine flags, resource forks) on `dst` without extra `listxattr`/`fsetxattr` syscalls ([`clonefile(2)`](https://leancrew.com/all-this/man/man2/clonefile.html)).
- **Security bits**: `setuid` and `setgid` mode bits are stripped on cloned regular files.
- **Destination precondition**: `dst` **must not exist** (`EEXIST` otherwise).
- **Directories**: Apple explicitly warns in [`clonefile(2)`](https://leancrew.com/all-this/man/man2/clonefile.html) that cloning directories directly via `clonefile(2)` is strongly discouraged—use `copyfile(3)` with `COPYFILE_CLONE | COPYFILE_RECURSIVE | COPYFILE_ALL` for directory trees.
- **Fallback matrix**: Catch `EXDEV` (cross-volume) and `ENOTSUP` (non-APFS volume such as ExFAT/SMB) and fall back to `copyfile(3)` (`COPYFILE_ALL`, which preserves `xattr`, ACLs, and metadata) or `FileManager.default.copyItem(at:to:)`. Note that because `clonefile` allocates no new data blocks, a later overwrite of a cloned file can fail with `ENOSPC`.

```swift
import Darwin

public func fastCopyFile(src: String, dst: String) throws(ErrnoError) {
    let flags = UInt32(CLONE_NOFOLLOW | CLONE_NOOWNERCOPY | CLONE_ACL)
    if clonefile(src, dst, flags) == 0 { return }

    let err = errno
    if err == EXDEV || err == ENOTSUP {
        // Fallback: copyfile(3) preserves data, stat, xattr, and ACLs
        let state = copyfile_state_alloc()
        defer { copyfile_state_free(state) }
        let rc = copyfile(src, dst, state, copyfile_flags_t(COPYFILE_ALL | COPYFILE_EXCL | COPYFILE_NOFOLLOW))
        if rc != 0 { throw ErrnoError(errno) }
        return
    }
    throw ErrnoError(err)
}
```

---

### 1.3 `FileManager` & `URLResourceKey` on macOS 26

Required import: `import Foundation`.

#### Trash Operations

[`FileManager.trashItem(at:resultingItemURL:)`](https://developer.apple.com/documentation/foundation/filemanager/trashitem(at:resultingitemurl:)) has the exact signature:

```swift
open func trashItem(
    at url: URL,
    resultingItemURL outResultingURL: AutoreleasingUnsafeMutablePointer<NSURL?>?
) throws
```

- **Swift 6 Concurrency Caveat**: `FileManager.default` is thread-safe for standard operations **provided** you do not attach a `delegate`. For concurrent worker tasks that need custom delegates or cancellation, instantiate a dedicated `FileManager()` per task. `AutoreleasingUnsafeMutablePointer<NSURL?>` cannot be held across `await` suspension points—extract the `URL` synchronously inside a non-async helper before returning.
- **Volume semantics**: On local APFS volumes, `trashItem` performs an atomic rename into `~/.Trash` (or `.Trashes/<uid>` on external volumes). Network shares without trash support throw `NSFeatureUnsupportedError`.

#### `URLResourceKey` Batching & Volume Capabilities

Batch all required keys in a single `URL.resourceValues(forKeys:)` call (which maps to a single `getattrlist(2)` under the hood):

```swift
import Foundation

public struct VolumeCapabilities: Sendable {
    public let supportsCloning: Bool
    public let isLocal: Bool
    public let isReadOnly: Bool
}

public func queryVolumeCapabilities(for url: URL) throws -> VolumeCapabilities {
    let keys: Set<URLResourceKey> = [
        .volumeSupportsFileCloningKey,
        .volumeIsLocalKey,
        .volumeIsReadOnlyKey
    ]
    let values = try url.resourceValues(forKeys: keys)
    return VolumeCapabilities(
        supportsCloning: values.volumeSupportsFileCloning ?? false,
        isLocal: values.volumeIsLocal ?? false,
        isReadOnly: values.volumeIsReadOnly ?? false
    )
}
```

Key Apple Documentation references: [`volumeSupportsFileCloningKey`](https://developer.apple.com/documentation/foundation/urlresourcekey/volumesupportsfilecloningkey), [`volumeIsLocalKey`](https://developer.apple.com/documentation/foundation/urlresourcekey/volumeisinternalkey), [`isSymbolicLinkKey`](https://developer.apple.com/documentation/foundation/urlresourcekey/issymboliclinkkey), [`isAliasFileKey`](https://developer.apple.com/documentation/foundation/urlresourcekey/isaliasfilekey?changes=__11).

#### Symlink vs. macOS Alias Resolution

- **Symbolic links**: Check `values.isSymbolicLink == true` (or `VTYPE == VLNK` from `getattrlistbulk`). Resolve via `url.resolvingSymlinksInPath()` (or `readlink(2)` for the raw target without touching the filesystem).
- **macOS Finder Aliases**: Check `values.isAliasFile == true && values.isSymbolicLink == false` (note: `isAliasFileKey` returns `true` for *both* Finder aliases and symlinks on macOS!). Resolve Finder aliases via [`URL(resolvingAliasFileAt:options:)`](https://developer.apple.com/documentation/foundation/url/init(resolvingaliasfileat:options:)) passing `[.withoutUI, .withoutMounting]` so a headless TUI never triggers blocking Finder mount dialogs or UI prompts.

---

### 1.4 `FSEvents` (`CoreServices`) vs. `DispatchSourceFileSystemObject`

| Dimension | `FSEvents` (`CoreServices`) | `DispatchSourceFileSystemObject` (`Dispatch`) |
| --- | --- | --- |
| **Granularity** | Directory tree (or file-level with `kFSEventStreamCreateFlagFileEvents`) ([`FSEvents` docs](https://developer.apple.com/documentation/coreservices/file_system_events)). | Single vnode (exact open file descriptor). |
| **FD Footprint** | **0 FDs per watched path** (communicates with `fseventsd` over Mach IPC). | **1 `O_EVTONLY` FD per watched directory/file**. |
| **Latency & Coalescing** | Configurable `latency: CFTimeInterval`. Pass `kFSEventStreamCreateFlagNoDefer` for immediate first-event delivery followed by coalescing ([`NoDefer` docs](https://developer.apple.com/documentation/coreservices/1455376-fseventstreamcreateflags/kfseventstreamcreateflagnodefer)). | Sub-millisecond kernel `kqueue` (`EVFILT_VNODE`) notification; no built-in temporal coalescing. |
| **Recommended Role in TUI** | Active directory tree + recursive preview/git status invalidation. | Active directory + immediate parent directory (2–3 `O_EVTONLY` FDs total) for instant rename/delete detection of the CWD itself. |

> **macOS 26 Deprecation & FD Exhaustion Guardrails**
> - **`FSEventStreamScheduleWithRunLoop` is deprecated** ([Apple Docs](https://developer.apple.com/documentation/coreservices/file_system_events)). Always schedule streams with `FSEventStreamSetDispatchQueue(stream, queue)` on a dedicated serial `DispatchQueue`.
> - **Avoid FD exhaustion**: Never attach `DispatchSourceFileSystemObject` to every entry in a directory. Restrict it to at most 3 `O_EVTONLY` descriptors (active dir, parent dir, previewed file). `O_EVTONLY` prevents blocking volume unmounts.

#### Swift 6.4 Concurrency Bridging (`FSEvents` → `AsyncStream`)

```swift
import CoreServices
import Dispatch

public struct FSEventBatch: Sendable {
    public let paths: [String]
    public let flags: [FSEventStreamEventFlags]
}

public func watchDirectoryFSEvents(
    paths: [String],
    latency: CFTimeInterval = 0.05
) -> AsyncStream<FSEventBatch> {
    AsyncStream(bufferingPolicy: .bufferingNewest(16)) { continuation in
        // Box the continuation as a retained reference for the C callback context
        final class ContextBox: @unchecked Sendable {
            let continuation: AsyncStream<FSEventBatch>.Continuation
            init(_ c: AsyncStream<FSEventBatch>.Continuation) { self.continuation = c }
        }

        let box = ContextBox(continuation)
        let unmanaged = Unmanaged.passRetained(box)

        var context = FSEventStreamContext(
            version: 0,
            info: unmanaged.toOpaque(),
            retain: nil,
            release: { ptr in
                guard let ptr else { return }
                Unmanaged<ContextBox>.fromOpaque(ptr).release()
            },
            copyDescription: nil
        )

        let callback: FSEventStreamCallback = { _, info, numEvents, eventPaths, eventFlags, _ in
            guard let info else { return }
            let box = Unmanaged<ContextBox>.fromOpaque(info).takeUnretainedValue()
            let cfPaths = Unmanaged<CFArray>.fromOpaque(eventPaths).takeUnretainedValue()
            let count = CFArrayGetCount(cfPaths)
            var pathsOut: [String] = []
            var flagsOut: [FSEventStreamEventFlags] = []
            pathsOut.reserveCapacity(count)
            flagsOut.reserveCapacity(count)

            for i in 0..<count {
                if let rawStr = CFArrayGetValueAtIndex(cfPaths, i) {
                    let s = Unmanaged<CFString>.fromOpaque(rawStr).takeUnretainedValue() as String
                    pathsOut.append(s)
                    flagsOut.append(eventFlags[i])
                }
            }
            box.continuation.yield(FSEventBatch(paths: pathsOut, flags: flagsOut))
        }

        let flags = FSEventStreamCreateFlags(
            kFSEventStreamCreateFlagUseCFTypes |
            kFSEventStreamCreateFlagNoDefer |
            kFSEventStreamCreateFlagFileEvents
        )

        guard let stream = FSEventStreamCreate(
            kCFAllocatorDefault,
            callback,
            &context,
            paths as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            latency,
            flags
        ) else {
            unmanaged.release()
            continuation.finish()
            return
        }

        let queue = DispatchQueue(label: "tui.fsevents", qos: .userInitiated)
        FSEventStreamSetDispatchQueue(stream, queue)
        FSEventStreamStart(stream)

        // Store stream pointer safely for teardown
        nonisolated(unsafe) let streamRef = stream
        continuation.onTermination = { @Sendable _ in
            FSEventStreamStop(streamRef)
            FSEventStreamInvalidate(streamRef)
            FSEventStreamRelease(streamRef) // invokes context.release -> releases ContextBox
        }
    }
}
```

---

## 2. Terminal Control, Signals & Non-Blocking I/O in Darwin + Swift 6

### 2.1 Raw Mode (`termios`) & Dimensions (`TIOCGWINSZ`)

Required import: `import Darwin`.

- Query and save original terminal attributes with `tcgetattr(STDIN_FILENO, &orig)`.
- Enter raw mode via `cfmakeraw(&raw)` followed by `tcsetattr(STDIN_FILENO, TCSAFLUSH, &raw)`. Always set `raw.c_cc.16 = 1` (`VMIN`) and `raw.c_cc.17 = 0` (`VTIME`) — **including** when pairing raw `termios` with `O_NONBLOCK` + `DispatchSourceRead`. On Darwin/XNU (`ttread`), `VMIN = 0, VTIME = 0` causes `read(2)` on an empty TTY to return `0` (indistinguishable from EOF) instead of `-1` with `EAGAIN`, whereas `VMIN = 1, VTIME = 0` with `O_NONBLOCK` returns `n > 0` for available bytes, `-1` / `EAGAIN` when drained, and `0` exclusively on true EOF / PTY hangup.
- Query cell and pixel dimensions using `ioctl(STDOUT_FILENO, TIOCGWINSZ, &ws)` where `ws` is `Darwin.winsize`:
  - `ws.ws_row`, `ws.ws_col`: character grid dimensions.
  - `ws.ws_xpixel`, `ws.ws_ypixel`: total viewport pixels (populated by Ghostty).
  - **Kitty Graphics cell math**: `cellWidthPx = Double(ws.ws_xpixel) / Double(ws.ws_col)`, `cellHeightPx = Double(ws.ws_ypixel) / Double(ws.ws_row)`. For a preview pane of `paneCols × paneRows`, request a QuickLook thumbnail of pixel size `(paneCols * cellWidthPx, paneRows * cellHeightPx)`.

> **Darwin `ioctl` Swift C-Interop Gotcha**: `TIOCGWINSZ` is a C macro expanding to an `unsigned long` (`UInt` on 64-bit `arm64`). In Swift 6, `ioctl` is variadic in C and imported with `request: UInt`. Pass `UInt(TIOCGWINSZ)` explicitly.

```swift
import Darwin

public struct TerminalSize: Sendable, Equatable {
    public let rows: UInt16
    public let cols: UInt16
    public let xPixel: UInt16
    public let yPixel: UInt16

    public static func current(fd: Int32 = STDOUT_FILENO) -> TerminalSize? {
        var ws = winsize()
        guard ioctl(fd, UInt(TIOCGWINSZ), &ws) == 0, ws.ws_col > 0, ws.ws_row > 0 else {
            return nil
        }
        return TerminalSize(rows: ws.ws_row, cols: ws.ws_col, xPixel: ws.ws_xpixel, yPixel: ws.ws_ypixel)
    }
}
```

---

### 2.2 Signal Handling in Swift 6 (`DispatchSource.makeSignalSource`)

Raw C `signal()` / `sigaction()` handlers are **unsafe in Swift**: Swift closures, ARC retains/releases, existential boxing, `String` formatting, `malloc`, and Swift Concurrency continuations are **not async-signal-safe** and will deadlock on the heap or runtime lock if invoked asynchronously inside a signal frame.

Use [`DispatchSource.makeSignalSource(signal:queue:)`](https://developer.apple.com/documentation/dispatch/dispatchsource), which leverages Darwin's `kqueue` (`EVFILT_SIGNAL`) to deliver signals safely on a normal GCD thread ([Swift Toolkit](https://swifttoolkit.dev/posts/terminal-utilities)).

#### Mandatory `SIG_IGN` Rule & Job Control (`SIGTSTP` / `SIGCONT`)

1. For `SIGINT`, `SIGTERM`, and `SIGTSTP`, you **must** call `signal(sig, SIG_IGN)` *before* resuming the dispatch source; otherwise the kernel executes the default fatal/stop disposition before `kqueue` delivers the event.
2. For `SIGWINCH` and `SIGCONT`, default disposition is ignore/continue, so `SIG_IGN` is unnecessary (do **not** ignore `SIGCONT`).
3. **`SIGTSTP` (Ctrl+Z) suspend dance**: When your `SIGTSTP` dispatch source fires:
   - Restore terminal state (exit alt screen, pop Kitty keyboard mode, restore original `termios`).
   - Reset `signal(SIGTSTP, SIG_DFL)` and call `raise(SIGTSTP)` so the shell actually suspends the process group.
4. **`SIGCONT` (fg) resume dance**: When your `SIGCONT` dispatch source fires:
   - Re-arm `signal(SIGTSTP, SIG_IGN)`.
   - Re-apply raw `termios`, re-enter alt screen, re-push Kitty keyboard protocol, query `TIOCGWINSZ`, and trigger a full screen redraw.

---

### 2.3 Non-Blocking `STDIN_FILENO` Reading → `AsyncStream<[UInt8]>`

Set `O_NONBLOCK` on `STDIN_FILENO` with `fcntl`, then attach [`DispatchSource.makeReadSource(fileDescriptor:queue:)`](https://developer.apple.com/documentation/dispatch/dispatchsource). Yielding `[UInt8]` chunks (rather than byte-by-byte `UInt8`) avoids per-byte continuation wakeups when Ghostty delivers multi-byte CSI/Kitty keyboard sequences or bracketed paste bursts.

```swift
import Darwin
import Dispatch

public func makeStdinStream(fd: Int32 = STDIN_FILENO) -> AsyncStream<[UInt8]> {
    AsyncStream(bufferingPolicy: .unbounded) { continuation in
        let flags = fcntl(fd, F_GETFL)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)

        let queue = DispatchQueue(label: "tui.stdin", qos: .userInteractive)
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)

        source.setEventHandler {
            var buf = [UInt8](repeating: 0, count: 4096)
            while true {
                let n = Darwin.read(fd, &buf, buf.count)
                if n > 0 {
                    continuation.yield(Array(buf[0..<n]))
                } else if n == 0 {
                    continuation.finish()
                    source.cancel()
                    break
                } else {
                    if errno == EAGAIN || errno == EWOULDBLOCK { break }
                    if errno == EINTR { continue }
                    continuation.finish()
                    source.cancel()
                    break
                }
            }
        }

        continuation.onTermination = { @Sendable _ in
            source.cancel()
        }
        source.resume()
    }
}
```

---

### 2.4 Reliable Terminal State Restoration

On entry, emit a single batched setup sequence; on exit, signal termination (`SIGINT`/`SIGTERM`), `SIGTSTP`, or `atexit`, emit the exact inverse teardown sequence and restore `origTermios`:

| Feature | Enable Sequence | Restore / Teardown Sequence |
| --- | --- | --- |
| Alternate Screen Buffer | `\u{1B}[?1049h` | `\u{1B}[?1049l` |
| Cursor Visibility | `\u{1B}[?25l` (hide) | `\u{1B}[?25h` (show) |
| Bracketed Paste | `\u{1B}[?2004h` | `\u{1B}[?2004l` |
| SGR Mouse Tracking | `\u{1B}[?1000;1006h` | `\u{1B}[?1000;1006l` |
| Kitty Keyboard Protocol ([Spec](https://sw.kovidgoyal.net/kitty/keyboard-protocol/)) | `\u{1B}[>1u` (disambiguate) | `\u{1B}[<u` (pop stack) |
| Kitty Graphics Cleanup ([Spec](https://sw.kovidgoyal.net/kitty/graphics-protocol/)) | — | `\u{1B}_Ga=d,d=A\u{1B}\\` (delete all) |

> **Async-Signal-Safe Fatal Crash Teardown**: Wrap terminal ownership in a `~Copyable` `TerminalGuard` whose `deinit` restores `termios` and writes the static restore byte slice via `Darwin.write(STDOUT_FILENO, ...)`. For `SIGABRT`/`SIGSEGV` crash recovery, keep a static pre-allocated `termios` copy and static C string literal of the teardown sequence so a minimal C-only `sigaction` handler can call only `tcsetattr(STDIN_FILENO, TCSANOW, &savedTermios)` and `write(STDOUT_FILENO, ...)` (both async-signal-safe POSIX functions) before re-raising with `SIG_DFL`.

---

## 3. Native macOS Previews & Metadata (Zero Third-Party Dependencies)

### 3.1 `QuickLookThumbnailing` + `ImageIO` for Ghostty Kitty Graphics

Required imports: `import QuickLookThumbnailing`, `import CoreGraphics`, `import ImageIO`, `import UniformTypeIdentifiers`, `import Foundation`.

#### Exact Swift 6 API Signatures

- [`QLThumbnailGenerator.Request`](https://developer.apple.com/documentation/quicklookthumbnailing/qlthumbnailgenerator/request):
  ```swift
  init(
      fileAt url: URL,
      size: CGSize,
      scale: CGFloat,
      representationTypes: QLThumbnailGenerator.Request.RepresentationTypes
  )
  ```
- [`QLThumbnailGenerator.shared.generateBestRepresentation(for:)`](https://developer.apple.com/documentation/quicklookthumbnailing/qlthumbnailgenerator/generatebestrepresentation(for:completion:)):
  ```swift
  func generateBestRepresentation(
      for request: QLThumbnailGenerator.Request
  ) async throws -> QLThumbnailRepresentation
  ```
- [`QLThumbnailRepresentation.cgImage`](https://developer.apple.com/documentation/quicklookthumbnailing/qlthumbnailrepresentation): `var cgImage: CGImage { get }`.

#### Headless CLI Behavior & macOS 26 Caveats

- **No `NSApplication` or `RunLoop` required**: `QLThumbnailGenerator` communicates over XPC with the system QuickLook thumbnailing daemon. Calling the `async throws` overload from Swift structured concurrency works cleanly in a headless SwiftPM CLI binary without bootstrapping `NSApplication.shared` or running `RunLoop.main`. (Only if you call the legacy completion-handler overload from synchronous `main()` do you need to block the process from exiting.)
- **Deprecations**: Legacy `QLThumbnailCreate` and `QLThumbnailImageCreate` in `QuickLook` are **deprecated** ([Apple Docs](https://developer.apple.com/documentation/quicklook/qlthumbnailcreate(_:_:_:_:))); use `QuickLookThumbnailing` exclusively.
- **TCC / Sandboxing**: Unsandboxed CLI binaries inherit the host terminal's (Ghostty's) TCC permissions. Reading files in `~/Desktop`, `~/Documents`, or `~/Downloads` uses Ghostty's FDA/folder grants.
- **Sendable Caveat**: `QLThumbnailRepresentation` is an Objective-C `NSObject` subclass and not marked `Sendable`; extract its `CGImage` (which is immutable and `Sendable` in CoreGraphics) immediately inside the generating async function before crossing actor boundaries.

#### `CGImage` → PNG (`ImageIO`) or Raw RGBA → Kitty Graphics APC

Use [`CGImageDestinationCreateWithData`](https://developer.apple.com/documentation/imageio/cgimagedestinationcreatewithdata(_:_:_:_:)) for compact PNG payloads (`f=100`), or render into a `CGContext` with `CGImageAlphaInfo.premultipliedLast` + `CGBitmapInfo.byteOrder32Big` for zero-decode-overhead 32-bit RGBA (`f=32,s=<w>,v=<h>`) ([Kitty Graphics Protocol](https://sw.kovidgoyal.net/kitty/graphics-protocol/)).

```swift
import QuickLookThumbnailing
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import Foundation

public func generateThumbnailPNG(for url: URL, pixelSize: CGSize) async throws -> Data {
    let request = QLThumbnailGenerator.Request(
        fileAt: url,
        size: pixelSize,
        scale: 1.0, // pass exact pixel dimensions from TIOCGWINSZ
        representationTypes: .thumbnail
    )
    request.iconMode = false

    let rep = try await QLThumbnailGenerator.shared.generateBestRepresentation(for: request)
    let cgImage = rep.cgImage

    let mutableData = CFDataCreateMutable(kCFAllocatorDefault, 0)!
    guard let dest = CGImageDestinationCreateWithData(
        mutableData,
        UTType.png.identifier as CFString,
        1,
        nil
    ) else {
        throw ThumbnailError.destinationCreationFailed
    }
    CGImageDestinationAddImage(dest, cgImage, nil)
    guard CGImageDestinationFinalize(dest) else {
        throw ThumbnailError.finalizationFailed
    }
    return mutableData as Data
}

/// Formats PNG bytes into chunked Kitty Graphics APC sequences (4096-byte Base64 chunks).
public func encodeKittyGraphicsPNG(
    _ pngData: Data,
    imageID: UInt32,
    cols: Int,
    rows: Int
) -> [UInt8] {
    let b64 = pngData.base64EncodedString()
    let utf8 = Array(b64.utf8)
    let chunkSize = 4096
    var out: [UInt8] = []
    out.reserveCapacity(utf8.count + 256)

    var offset = 0
    var first = true
    while offset < utf8.count {
        let end = min(offset + chunkSize, utf8.count)
        let more = end < utf8.count ? 1 : 0
        if first {
            out.append(contentsOf: "\u{1B}_Ga=T,f=100,i=\(imageID),c=\(cols),r=\(rows),q=2,m=\(more);".utf8)
            first = false
        } else {
            out.append(contentsOf: "\u{1B}_Gm=\(more);".utf8)
        }
        out.append(contentsOf: utf8[offset..<end])
        out.append(contentsOf: "\u{1B}\\".utf8)
        offset = end
    }
    return out
}
```

*Note*: `q=2` suppresses terminal `OK` / error responses so Ghostty does not inject unsolicited APC replies into your `STDIN_FILENO` parser ([Kitty Graphics Protocol](https://github.com/cfoust/vtdn.dev/blob/main/docs/graphics/kitty-graphics.mdx)).

---

### 3.2 `UniformTypeIdentifiers` (`UTType`)

Required import: `import UniformTypeIdentifiers`.

`UTType` is a `Sendable`, `Hashable` value type ([`UniformTypeIdentifiers` docs](https://developer.apple.com/documentation/uniformtypeidentifiers)).

- **Zero-I/O hot-path classification**: In a 120fps directory list, use `UTType(filenameExtension: ext)` rather than hitting `URL.resourceValues(forKeys: [.contentTypeKey])` for every row; reserve `.contentTypeKey` for extensionless files or packages.
- **Conformance checks**:
  ```swift
  if type.conforms(to: .image) { /* render Kitty thumbnail */ }
  else if type.conforms(to: .pdf) { /* QuickLook page 1 */ }
  else if type.conforms(to: .sourceCode) { /* syntax preview */ }
  else if type.conforms(to: .archive) { /* archive listing */ }
  else if type.conforms(to: .package) { /* treat .app/.bundle as atomic */ }
  ```
- **Localized descriptions**: `type.localizedDescription` returns the user-facing macOS type string (e.g., `"Swift Source"`, `"PNG image"`).

---

### 3.3 `AppKit` (`NSWorkspace` & `NSPasteboard`) from a SwiftPM CLI Binary

Required import: `import AppKit`.

#### `NSWorkspace` Operations

- **Open with default app**:
  ```swift
  let config = NSWorkspace.OpenConfiguration()
  config.activates = true
  _ = try await NSWorkspace.shared.open(fileURL, configuration: config)
  ```
- **Open with specific app**: [`NSWorkspace.shared.open(_:withApplicationAt:configuration:)`](https://developer.apple.com/documentation/appkit/nsworkspace/open(_:withapplicationat:configuration:completionhandler:)) (`async throws -> NSRunningApplication`).
- **Reveal in Finder**: [`NSWorkspace.shared.activateFileViewerSelecting([fileURL])`](https://developer.apple.com/documentation/appkit/nsworkspace/activatefileviewerselecting(_:)).
- **Thread safety & `NSApplication` bootstrap**: Apple explicitly documents that `NSWorkspace.shared.open(_:withApplicationAt:configuration:)` and `activateFileViewerSelecting(_:)` can be called safely from **any thread**, and they do **not** require calling `NSApplication.shared` (avoiding `NSApplication.shared` prevents spawning a spurious Dock icon for your CLI binary).

#### `NSPasteboard` Operations & macOS 26 Privacy Nuances

```swift
import AppKit

// Copy file URLs + plain-text paths to general pasteboard
func copyFilesToPasteboard(_ urls: [URL]) {
    let pb = NSPasteboard.general
    pb.clearContents()
    pb.writeObjects(urls as [NSURL])
}

// Read file URLs from general pasteboard
func readFileURLsFromPasteboard() -> [URL] {
    let pb = NSPasteboard.general
    let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
    return (pb.readObjects(forClasses: [NSURL.self], options: options) as? [URL]) ?? []
}
```

> **macOS 26 `NSPasteboard` Deprecations & Privacy Gotchas**
> - `NSPasteboard.Name.generalPboard` is **deprecated** ([Apple Docs](https://developer.apple.com/documentation/appkit/nspasteboard/name-swift.struct)); always use `NSPasteboard.general`.
> - **Pasteboard Privacy (`macOS 15.4+` / `macOS 26`)**: Apple introduced [`NSPasteboard.accessBehavior`](https://developer.apple.com/documentation/appkit/nspasteboard/accessbehavior-swift.enum/ask) (`.ask`, `.alwaysAllow`, `.alwaysDeny`) and `detectPatterns` to inspect clipboard types without triggering a programmatic-paste alert ([Michael Tsai summary](https://mjtsai.com/blog/2025/05/12/pasteboard-privacy-preview-in-macos-15-4/)). In a CLI TUI, avoid background polling of `NSPasteboard.general` contents—only read on explicit user paste commands, or inspect `changeCount` / `detectPatterns` first.

---

### 3.4 Spotlight Indexed Search (`MDQuery` vs. `NSMetadataQuery`)

Required imports: `import CoreServices` (for `MDQuery` / `MDItem`) or `import Foundation` (for `NSMetadataQuery`).

For a headless SwiftPM CLI, **`MDQuery` (`CoreServices`) with `MDQuerySetDispatchQueue`** is strongly preferred over `NSMetadataQuery`:

- `NSMetadataQuery` requires an active `RunLoop` on the thread that calls `start()`, throws `NSInvalidArgumentException` if wrapped in a 1-element `NSCompoundPredicate`, and has lost legacy class-level scope introspection (`+supportedScopes`) in newer macOS SDKs ([MacPilot notes](https://github.com/misswell/MacPilot/blob/main/SUMMARY.md), [NSpace notes](https://github.com/SammySnake-d/NSpace/blob/main/CHANGELOG.md)).
- [`MDQuery`](https://developer.apple.com/documentation/coreservices/file_metadata/mdquery) supports `MDQuerySetDispatchQueue(query, queue)` and synchronous execution (`kMDQuerySynchronous`) on any GCD background queue without a `CFRunLoop`!

```swift
import CoreServices
import Dispatch

public func spotlightSearch(
    queryString: String, // e.g., #"kMDItemFSName == "*swift*"cd"#
    scopePaths: [String],
    maxResults: Int = 200
) async -> [String] {
    await withCheckedContinuation { continuation in
        DispatchQueue.global(qos: .userInitiated).async {
            guard let query = MDQueryCreate(kCFAllocatorDefault, queryString as CFString, nil, nil) else {
                continuation.resume(returning: [])
                return
            }
            MDQuerySetSearchScope(query, scopePaths as CFArray, 0)
            MDQuerySetMaxCount(query, maxResults)

            guard MDQueryExecute(query, CFOptionFlags(kMDQuerySynchronous.rawValue)) else {
                continuation.resume(returning: [])
                return
            }

            let count = MDQueryGetResultCount(query)
            var results: [String] = []
            results.reserveCapacity(count)
            for i in 0..<count {
                if let rawItem = MDQueryGetResultAtIndex(query, i) {
                    let item = Unmanaged<MDItem>.fromOpaque(rawItem).takeUnretainedValue()
                    if let path = MDItemCopyAttribute(item, kMDItemPath) as? String {
                        results.append(path)
                    }
                }
            }
            continuation.resume(returning: results)
        }
    }
}
```

---

## 4. Swift 6.4 Performance & Concurrency Primitives for a 60–120fps TUI

### 4.1 Zero-Allocation Cell Grids, UTF-8 & ANSI Batching

Swift 6.4 (released September 15, 2026) builds on Swift 6.2's `Span`/`InlineArray` with three game-changing systems primitives ([Swift 6.4 Release Blog](https://www.swift.org/blog/swift-6.4-released/)):

1. **`Span`, `MutableSpan`, `RawSpan`, `MutableRawSpan`, `UTF8Span`**: Non-escapable (`~Escapable`) bounds-checked views into contiguous memory with zero ARC/CoW overhead ([`Swift-InlineArray-Span`](https://github.com/artemnovichkov/xcode-26-system-prompts/blob/main/AdditionalDocumentation/Swift-InlineArray-Span.md)).
   - **Swift 6.4 SE-0525**: `RawSpan.load(as:)` and `MutableRawSpan.storeBytes` with `ConvertibleFromBytes`/`ConvertibleToBytes` allow safe unaligned binary parsing without `unsafe` pointers ([SE-0525](https://github.com/swiftlang/swift-evolution/blob/main/proposals/0525-rawspan-safe-loading-api.md)).
2. **`InlineArray<N, Element>` (`[N of T]` sugar)** & **`Iterable` (SE-0516)**: Stack/inline fixed-size storage with zero heap allocations. In Swift 6.4, `Iterable` allows zero-copy `for element in inlineArray` borrowing iteration via `nextSpan(maximumCount:)` ([Swift 6.4 Overview](https://medium.com/@rajanTheSilentCompiler/swift-6-4-explained-for-beginners-what-changed-why-it-matters-and-examples-you-can-actually-read-9adfddd3d7a8)).
3. **`UniqueArray` & `RigidArray` (`import Containers`, SE-0527)**: Non-copyable (`~Copyable`) arrays that hold `~Copyable` elements with zero copy-on-write checks; `RigidArray` has a fixed allocated capacity and guarantees zero hidden reallocations during a 120fps render loop.

#### Zero-Allocation Cell Grid & Single-`write()` Frame Flusher

```swift
import Darwin

/// Fixed 32-byte terminal cell: fits 2 cells per 64-byte Apple Silicon L1 cache line.
public struct Cell: Equatable, BitwiseCopyable, Sendable {
    /// Inline UTF-8 storage for a single grapheme cluster (covers 99.9% of ASCII + CJK + emoji).
    public var utf8: InlineArray<16, UInt8> = .init(repeating: 0)
    public var utf8Len: UInt8 = 0
    public var width: UInt8 = 1       // 0 = continuation, 1 = narrow, 2 = wide
    public var attrs: UInt16 = 0      // bold, italic, underline, dim, reverse
    public var fgRGBA: UInt32 = 0     // 0xRRGGBB01 (low byte = 1 means truecolor, 0 = default)
    public var bgRGBA: UInt32 = 0
}

/// Non-copyable double-buffered screen with a pre-allocated ANSI output buffer.
public struct ScreenBuffer: ~Copyable {
    public private(set) var cols: Int
    public private(set) var rows: Int
    private var front: [Cell]
    private var back: [Cell]
    private var outBuf: [UInt8]

    public init(cols: Int, rows: Int) {
        self.cols = cols
        self.rows = rows
        let count = cols * rows
        self.front = [Cell](repeating: Cell(), count: count)
        self.back = [Cell](repeating: Cell(), count: count)
        self.outBuf = []
        self.outBuf.reserveCapacity(count * 24) // pre-allocate once; zero allocs per frame
    }

    /// Borrow mutable access to a single row without CoW checks.
    public mutating func withRow(_ y: Int, _ body: (inout MutableSpan<Cell>) -> Void) {
        var span = back.mutableSpan
        var rowSpan = span.extracting(y * cols ..< (y + 1) * cols)
        body(&rowSpan)
    }

    /// Diff back vs front using Span, batch ANSI SGR/CUP into outBuf, emit in ONE write() syscall.
    public mutating func flush(fd: Int32 = STDOUT_FILENO) {
        outBuf.removeAll(keepingCapacity: true)
        // Synchronized Output Mode (DEC 2026 — supported natively by Ghostty)
        outBuf.append(contentsOf: "\u{1B}[?2026h".utf8)

        let frontSpan = front.span
        let backSpan = back.span

        for y in 0..<rows {
            var cursorValid = false
            for x in 0..<cols {
                let idx = y * cols + x
                let cell = backSpan[idx]
                if cell == frontSpan[idx] {
                    cursorValid = false
                    continue
                }
                if !cursorValid {
                    // Emit CUP: \e[<y+1>;<x+1>H
                    outBuf.append(contentsOf: "\u{1B}[\(y + 1);\(x + 1)H".utf8)
                    cursorValid = true
                }
                // Emit cell UTF-8 bytes directly from InlineArray via .span
                let len = Int(cell.utf8Len)
                if len > 0 {
                    let bytes = cell.utf8.span
                    for i in 0..<len { outBuf.append(bytes[i]) }
                } else {
                    outBuf.append(0x20) // space
                }
            }
        }

        outBuf.append(contentsOf: "\u{1B}[?2026l".utf8)

        // Single write() loop handling partial writes / EINTR
        outBuf.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var written = 0
            while written < raw.count {
                let n = Darwin.write(fd, base.advanced(by: written), raw.count - written)
                if n > 0 { written += n }
                else if errno == EINTR { continue }
                else { break }
            }
        }

        // Swap front and back buffers without copying
        swap(&front, &back)
    }
}
```

- **Grapheme width calculation**: Iterate `UTF8Span` for fast-path ASCII (`0x20...0x7E` → width `1`, zero Unicode tables). For non-ASCII bytes, segment into extended grapheme clusters and classify East Asian Wide (`W`/`F`) and emoji presentation scalars as width `2`, marking the trailing cell with `width = 0` (Ghostty handles multi-codepoint grapheme clusters natively; [Ghostty Features](https://ghostty.org/docs/features)).

---

### 4.2 `Synchronization` Module (`Mutex` & `Atomic`)

Required import: `import Synchronization` ([Apple Developer Documentation](https://developer.apple.com/documentation/synchronization)).

On Apple platforms, `Synchronization.Mutex<Value>` is backed directly by `os_unfair_lock`, is `~Copyable` and `Sendable` (even when wrapping `~Copyable` state), and uses typed-throws `withLock` / `withLockIfAvailable` closures ([The Synchronization Framework in Swift 6](https://blog.jacobstechtavern.com/p/the-synchronisation-framework)).

- **Render-loop pattern**: Avoid `actor` hops on the 120fps render hot path. Instead:
  - Background `FSEvents` and `QLThumbnailGenerator` tasks update a `Mutex<SharedExplorerState>` and flip an `Atomic<Bool>` dirty flag with `.releasing` ordering.
  - The TUI render loop checks `dirty.exchange(false, ordering: .acquiring)` (lock-free fast path when idle) and uses `state.withLockIfAvailable { ... }` so a slow background sort never stalls frame presentation.

```swift
import Synchronization

public final class ExplorerBridge: Sendable {
    private let dirty = Atomic<Bool>(false)
    private let state: Mutex<[BulkDirEntry]>

    public init() {
        self.state = Mutex([])
    }

    public func publishEntries(_ entries: sending [BulkDirEntry]) {
        state.withLock { $0 = entries }
        dirty.store(true, ordering: .releasing)
    }

    public func consumeIfDirty() -> [BulkDirEntry]? {
        guard dirty.exchange(false, ordering: .acquiring) else { return nil }
        return state.withLock { $0 }
    }
}
```

---

### 4.3 `XCTest` & SwiftPM 6.4 Testing Best Practices on macOS 26

#### SwiftPM 6.4 (`Swift Build`) Nuances

In SwiftPM 6.4, **Swift Build** is the default build system ([SwiftPM 6.4 Release Notes](https://docs.swift.org/latest/documentation/packagemanagerdocs/6.4/)):

- **Per-target test runners**: Swift Build generates one test runner per test target (unlike the legacy monolithic runner). Use `swift build --show-bin-path` rather than hardcoding `.build/debug`.
- **Deterministic flake hunting**: Use `swift test --repeat-until fail --maximum-repetitions 50` (for Swift Testing targets) or `swift test --parallel` to catch race conditions in `FSEvents` and PTY tests.

#### Testing PTY / Terminal Output via `openpty(3)`

[`openpty(3)`](https://keith.github.io/xcode-man-pages/openpty.3.html) allocates a real kernel pseudo-terminal pair (`primaryFD`, `replicaFD`) with deterministic `winsize`—no Ghostty GUI window required in CI.

```swift
import XCTest
import Darwin

final class TerminalPTYTests: XCTestCase {
    func testRawModeAndResizeInPTY() throws {
        var primaryFD: Int32 = -1
        var replicaFD: Int32 = -1
        var ws = winsize(ws_row: 40, ws_col: 120, ws_xpixel: 1200, ws_ypixel: 800)

        XCTAssertEqual(openpty(&primaryFD, &replicaFD, nil, nil, &ws), 0)
        defer {
            close(primaryFD)
            close(replicaFD)
        }

        // Verify TIOCGWINSZ reads exact cell & pixel dimensions from the replica
        let size = try XCTUnwrap(TerminalSize.current(fd: replicaFD))
        XCTAssertEqual(size.cols, 120)
        XCTAssertEqual(size.rows, 40)
        XCTAssertEqual(size.xPixel, 1200)
        XCTAssertEqual(size.yPixel, 800)

        // Flush a frame to replicaFD and verify ANSI output bytes on primaryFD
        var screen = ScreenBuffer(cols: 120, rows: 40)
        screen.flush(fd: replicaFD)

        var readBuf = [UInt8](repeating: 0, count: 1024)
        let n = Darwin.read(primaryFD, &readBuf, readBuf.count)
        XCTAssertGreaterThan(n, 0)
        let output = String(decoding: readBuf[0..<n], as: UTF8.self)
        XCTAssertTrue(output.contains("\u{1B}[?2026h"))
    }
}
```

*Caveat*: Never pass a small stack buffer to `openpty`'s `name` parameter; pass `nil` and use `ptsname_r(3)` if the slave path is needed ([`openpty(3)`](https://keith.github.io/xcode-man-pages/openpty.3.html)).

#### Testing `getattrlistbulk`, `clonefile` & `FSEvents` Deterministically

1. **Isolated APFS temp directories**: Create a unique directory per test under `FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)` and remove it in `addTeardownBlock`. Resolve symlinks via `url.resolvingSymlinksInPath()` (`/var` → `/private/var`) before passing paths to `FSEventStreamCreate`, because `FSEvents` always reports canonical `/private/var/...` paths!
2. **Verify APFS capability**: Guard CoW clone assertions with `try queryVolumeCapabilities(for: tempDir).supportsCloning` (`XCTSkipUnless`) so tests skip cleanly if run on a non-APFS ramdisk.
3. **Deterministic `FSEvents` assertions**: Pass `latency: 0.01` + `kFSEventStreamCreateFlagNoDefer` + `kFSEventStreamCreateFlagFileEvents`, and call `FSEventStreamFlushSync(stream)` (or await with a bounded 2-second timeout) after mutating a file so tests never rely on brittle `Thread.sleep` calls.
