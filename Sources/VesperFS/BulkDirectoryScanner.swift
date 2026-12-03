import Darwin
import VesperCore

public struct BulkDirectoryScanner: ~Copyable {
    public static let defaultBufferSize = 64 * 1024

    private let buffer: UnsafeMutableRawBufferPointer

    public init(bufferSize: Int = BulkDirectoryScanner.defaultBufferSize) {
        let clampedSize = max(bufferSize, 4096)
        // SAFETY: 8-byte aligned buffer required by getattrlistbulk(2) entry boundaries; released in deinit.
        self.buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: clampedSize, alignment: 8)
    }

    deinit {
        buffer.deallocate()
    }

    public static func scan(path: String) throws(ErrnoError) -> [FileEntry] {
        let scanner = BulkDirectoryScanner()
        return try scanner.scan(path: path)
    }

    public func scan(path: String) throws(ErrnoError) -> [FileEntry] {
        var dirfd: Int32 = -1
        while true {
            dirfd = open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
            if dirfd >= 0 { break }
            let err = errno
            if err == EINTR { continue }
            throw ErrnoError(err)
        }
        defer { close(dirfd) }

        var commonAttr: attrgroup_t = 0
        commonAttr |= attrgroup_t(ATTR_CMN_RETURNED_ATTRS)
        commonAttr |= attrgroup_t(ATTR_CMN_NAME)
        commonAttr |= attrgroup_t(ATTR_CMN_OBJTYPE)
        commonAttr |= attrgroup_t(ATTR_CMN_MODTIME)
        commonAttr |= attrgroup_t(ATTR_CMN_FNDRINFO)
        commonAttr |= attrgroup_t(ATTR_CMN_ACCESSMASK)
        commonAttr |= attrgroup_t(ATTR_CMN_FLAGS)
        commonAttr |= attrgroup_t(ATTR_CMN_ERROR)

        var attrList = attrlist()
        attrList.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        attrList.commonattr = commonAttr
        attrList.fileattr = attrgroup_t(ATTR_FILE_TOTALSIZE)

        let normalizedBase = normalizeBasePath(path)
        let bufferSize = buffer.count
        guard let baseAddress = buffer.baseAddress else { return [] }

        var entries: [FileEntry] = []
        entries.reserveCapacity(128)

        while true {
            let count = withUnsafeMutablePointer(to: &attrList) { listPtr in
                getattrlistbulk(dirfd, listPtr, baseAddress, bufferSize, UInt64(FSOPT_NOFOLLOW))
            }
            if count == 0 { break }
            if count < 0 {
                let err = errno
                if err == EINTR { continue }
                throw ErrnoError(err)
            }

            var entryOffset = 0
            for _ in 0..<Int(count) {
                guard entryOffset + MemoryLayout<UInt32>.size <= bufferSize else { break }
                let entryLength = Int(buffer.loadUnaligned(fromByteOffset: entryOffset, as: UInt32.self))
                let entryEnd = entryOffset + entryLength
                guard entryLength >= MemoryLayout<UInt32>.size, entryEnd <= bufferSize else { break }
                defer { entryOffset = entryEnd }

                var cursor = entryOffset + MemoryLayout<UInt32>.size

                // Kernel ABI: ATTR_CMN_RETURNED_ATTRS is always first, followed immediately by ATTR_CMN_ERROR.
                guard cursor + MemoryLayout<attribute_set_t>.size <= entryEnd else { continue }
                let returned = buffer.loadUnaligned(fromByteOffset: cursor, as: attribute_set_t.self)
                cursor += MemoryLayout<attribute_set_t>.size

                var entryError: UInt32 = 0
                if (returned.commonattr & attrgroup_t(ATTR_CMN_ERROR)) != 0 {
                    guard cursor + MemoryLayout<UInt32>.size <= entryEnd else { continue }
                    entryError = buffer.loadUnaligned(fromByteOffset: cursor, as: UInt32.self)
                    cursor += MemoryLayout<UInt32>.size
                }

                var name = ""
                if (returned.commonattr & attrgroup_t(ATTR_CMN_NAME)) != 0 {
                    guard cursor + MemoryLayout<attrreference_t>.size <= entryEnd else { continue }
                    let refOffset = cursor
                    let ref = buffer.loadUnaligned(fromByteOffset: cursor, as: attrreference_t.self)
                    cursor += MemoryLayout<attrreference_t>.size

                    // attr_dataoffset is relative to &attrreference_t, not entry start.
                    let strStart = refOffset + Int(ref.attr_dataoffset)
                    let strLen = Int(ref.attr_length)
                    if strStart >= entryOffset, strLen > 0, strStart + strLen <= entryEnd {
                        let slice = UnsafeRawBufferPointer(rebasing: buffer[strStart..<(strStart + strLen)])
                        let utf8Count = slice.last == 0 ? strLen - 1 : strLen
                        name = String(decoding: slice.prefix(utf8Count), as: UTF8.self)
                    }
                }

                if entryError != 0 { continue }
                guard !name.isEmpty, name != ".", name != ".." else { continue }

                var objType: fsobj_type_t = 0
                if (returned.commonattr & attrgroup_t(ATTR_CMN_OBJTYPE)) != 0 {
                    guard cursor + MemoryLayout<fsobj_type_t>.size <= entryEnd else { continue }
                    objType = buffer.loadUnaligned(fromByteOffset: cursor, as: fsobj_type_t.self)
                    cursor += MemoryLayout<fsobj_type_t>.size
                }

                var modTime = timespec()
                if (returned.commonattr & attrgroup_t(ATTR_CMN_MODTIME)) != 0 {
                    guard cursor + MemoryLayout<timespec>.size <= entryEnd else { continue }
                    modTime = buffer.loadUnaligned(fromByteOffset: cursor, as: timespec.self)
                    cursor += MemoryLayout<timespec>.size
                }

                // 32-byte FinderInfo blob: bytes 8...9 hold big-endian FinderFlags (0x4000 = kIsInvisible).
                var isFinderInvisible = false
                if (returned.commonattr & attrgroup_t(ATTR_CMN_FNDRINFO)) != 0 {
                    guard cursor + 32 <= entryEnd else { continue }
                    let finderFlags = (UInt16(buffer[cursor + 8]) << 8) | UInt16(buffer[cursor + 9])
                    isFinderInvisible = (finderFlags & 0x4000) != 0
                    cursor += 32
                }

                var accessMask: UInt32 = 0
                if (returned.commonattr & attrgroup_t(ATTR_CMN_ACCESSMASK)) != 0 {
                    guard cursor + MemoryLayout<UInt32>.size <= entryEnd else { continue }
                    accessMask = buffer.loadUnaligned(fromByteOffset: cursor, as: UInt32.self)
                    cursor += MemoryLayout<UInt32>.size
                }

                var bsdFlags: UInt32 = 0
                if (returned.commonattr & attrgroup_t(ATTR_CMN_FLAGS)) != 0 {
                    guard cursor + MemoryLayout<UInt32>.size <= entryEnd else { continue }
                    bsdFlags = buffer.loadUnaligned(fromByteOffset: cursor, as: UInt32.self)
                    cursor += MemoryLayout<UInt32>.size
                }

                var totalSize: Int64 = 0
                if (returned.fileattr & attrgroup_t(ATTR_FILE_TOTALSIZE)) != 0 {
                    guard cursor + MemoryLayout<off_t>.size <= entryEnd else { continue }
                    totalSize = buffer.loadUnaligned(fromByteOffset: cursor, as: off_t.self)
                    cursor += MemoryLayout<off_t>.size
                }

                let fullPath = normalizedBase == "/" ? "/\(name)" : "\(normalizedBase)/\(name)"
                var kind = mapObjectType(objType)
                var permissions = accessMask & 0o7777
                var isHidden = name.hasPrefix(".") || (bsdFlags & UInt32(UF_HIDDEN)) != 0 || isFinderInvisible

                // Firmlink entries report underlying synthetic metadata in getattrlistbulk; refresh via stat(2).
                if kind == .directory, (bsdFlags & UInt32(SF_FIRMLINK)) != 0 {
                    var targetStat = stat()
                    if stat(fullPath, &targetStat) == 0 {
                        modTime = targetStat.st_mtimespec
                        permissions = UInt32(targetStat.st_mode) & 0o7777
                        if (targetStat.st_flags & UInt32(UF_HIDDEN)) != 0 {
                            isHidden = true
                        }
                        if (targetStat.st_mode & S_IFMT) == S_IFDIR {
                            kind = .directory
                        }
                    }
                }

                var isPackage = false
                let symlinkTarget: String?
                var symlinkTargetKind: EntryKind?
                var isBrokenSymlink = false

                if kind == .directory {
                    if let ext = directoryExtension(for: name) {
                        isPackage = FileTypeClassifier.isPackageExtension(ext)
                    }
                    symlinkTarget = nil
                } else if kind == .symlink {
                    symlinkTarget = readSymlinkTarget(dirfd: dirfd, name: name)
                    let targetInfo = inspectSymlinkTarget(
                        dirfd: dirfd,
                        name: name,
                        fullPath: fullPath,
                        symlinkTarget: symlinkTarget
                    )
                    symlinkTargetKind = targetInfo.targetKind
                    isBrokenSymlink = targetInfo.isBroken
                    isPackage = targetInfo.isPackage
                } else {
                    symlinkTarget = nil
                }

                entries.append(FileEntry(
                    name: name,
                    fullPath: fullPath,
                    kind: kind,
                    size: totalSize,
                    modifiedSeconds: Int64(modTime.tv_sec),
                    modifiedNanoseconds: Int32(modTime.tv_nsec),
                    permissions: permissions,
                    isHidden: isHidden,
                    isSymlink: kind == .symlink,
                    isPackage: isPackage,
                    symlinkTarget: symlinkTarget,
                    symlinkTargetKind: symlinkTargetKind,
                    isBrokenSymlink: isBrokenSymlink
                ))
            }
        }

        return entries
    }

    private func mapObjectType(_ objType: fsobj_type_t) -> EntryKind {
        switch objType {
        case VREG.rawValue: return .file
        case VDIR.rawValue: return .directory
        case VLNK.rawValue: return .symlink
        case VSOCK.rawValue: return .socket
        case VFIFO.rawValue: return .fifo
        case VBLK.rawValue: return .blockDevice
        case VCHR.rawValue: return .charDevice
        default: return .unknown
        }
    }

    private func normalizeBasePath(_ path: String) -> String {
        if path == "/" { return "/" }
        var end = path.endIndex
        while end > path.startIndex {
            let prev = path.index(before: end)
            if path[prev] == "/" {
                end = prev
            } else {
                break
            }
        }
        return end == path.startIndex ? "/" : String(path[..<end])
    }

    private func directoryExtension(for name: String) -> String? {
        guard let dotIndex = name.lastIndex(of: "."), dotIndex != name.startIndex else {
            return nil
        }
        let afterDot = name.index(after: dotIndex)
        guard afterDot != name.endIndex else { return nil }
        return String(name[afterDot...])
    }

    private func readSymlinkTarget(dirfd: Int32, name: String) -> String? {
        var linkBuffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        let count = name.withCString { cName in
            readlinkat(dirfd, cName, &linkBuffer, linkBuffer.count)
        }
        guard count > 0 else { return nil }
        return linkBuffer.withUnsafeBytes { raw in
            String(decoding: raw.prefix(count), as: UTF8.self)
        }
    }

    private func inspectSymlinkTarget(
        dirfd: Int32,
        name: String,
        fullPath: String,
        symlinkTarget: String?
    ) -> (targetKind: EntryKind?, isPackage: Bool, isBroken: Bool) {
        var targetStat = stat()
        var statRC: Int32 = -1
        while true {
            statRC = name.withCString { cName in
                fstatat(dirfd, cName, &targetStat, 0)
            }
            if statRC == 0 { break }
            if errno == EINTR { continue }
            break
        }

        guard statRC == 0 else {
            let err = errno
            let broken = (err == ENOENT || err == ELOOP || err == ENOTDIR || err == ENAMETOOLONG)
            return (nil, false, broken)
        }

        let targetKind = mapStatMode(targetStat.st_mode)
        guard targetKind == .directory else {
            return (targetKind, false, false)
        }

        let targetIsPackage = isSymlinkTargetPackage(
            fullPath: fullPath,
            linkName: name,
            symlinkTarget: symlinkTarget
        )
        return (targetKind, targetIsPackage, false)
    }

    private func mapStatMode(_ mode: mode_t) -> EntryKind {
        switch mode & S_IFMT {
        case S_IFREG: return .file
        case S_IFDIR: return .directory
        case S_IFLNK: return .symlink
        case S_IFSOCK: return .socket
        case S_IFIFO: return .fifo
        case S_IFBLK: return .blockDevice
        case S_IFCHR: return .charDevice
        default: return .unknown
        }
    }

    private func isSymlinkTargetPackage(
        fullPath: String,
        linkName: String,
        symlinkTarget: String?
    ) -> Bool {
        // SAFETY: realpath(path, nil) returns a malloc-allocated NUL-terminated buffer owned by the caller.
        if let rawResolved = realpath(fullPath, nil) {
            defer { free(rawResolved) }
            let resolvedPath = String(cString: rawResolved)
            if let resolvedName = ExplorerState.lastPathComponent(of: resolvedPath),
               let ext = directoryExtension(for: resolvedName) {
                return FileTypeClassifier.isPackageExtension(ext)
            }
            return false
        }

        if let symlinkTarget,
           let targetName = ExplorerState.lastPathComponent(of: symlinkTarget),
           targetName != ".", targetName != "..",
           let ext = directoryExtension(for: targetName) {
            return FileTypeClassifier.isPackageExtension(ext)
        }

        if let ext = directoryExtension(for: linkName) {
            return FileTypeClassifier.isPackageExtension(ext)
        }
        return false
    }
}
