import Darwin
import Foundation
import VesperCore

public enum FileOperations {
    public static func canonicalPath(of path: String) -> String {
        let normalized = ExplorerState.normalizePath(path)
        guard !normalized.isEmpty else { return normalized }

        if let resolved = resolveExistingPath(normalized) {
            return resolved
        }

        // Walk up until an existing ancestor resolves via realpath(3), then re-append tail components.
        var trailing: [String] = []
        var cursor = normalized
        while let parent = ExplorerState.parentDirectory(of: cursor),
              let leaf = ExplorerState.lastPathComponent(of: cursor) {
            trailing.append(leaf)
            cursor = parent
            if let resolvedAncestor = resolveExistingPath(cursor) {
                var result = resolvedAncestor
                for component in trailing.reversed() {
                    result = joinPath(result, component)
                }
                return result
            }
        }

        return normalized
    }

    public static func isSameOrDescendant(child: String, ancestor: String) -> Bool {
        let resolvedChild = canonicalPath(of: child)
        let resolvedAncestor = canonicalItemPath(of: ancestor)
        if resolvedChild == resolvedAncestor { return true }
        if resolvedAncestor == "/" { return resolvedChild.hasPrefix("/") }
        return resolvedChild.hasPrefix(resolvedAncestor + "/")
    }
    public static func uniqueDestinationPath(forFileName name: String, inDirectory dir: String) -> String {
        let base = stripTrailingSlashes(dir)
        let initial = joinPath(base, name)
        if !entryExists(at: initial) {
            return initial
        }

        let (stem, ext) = splitNameAndExtension(name)
        var index = 2
        while true {
            let candidate = joinPath(base, "\(stem) \(index)\(ext)")
            if !entryExists(at: candidate) {
                return candidate
            }
            index += 1
        }
    }

    public static func copyItem(from src: String, to dst: String) throws(ErrnoError) {
        let normalizedSrc = stripTrailingSlashes(src)
        let normalizedDst = stripTrailingSlashes(dst)

        var srcStat = stat()
        guard lstat(normalizedSrc, &srcStat) == 0 else {
            throw ErrnoError(errno)
        }

        if (srcStat.st_mode & S_IFMT) == S_IFDIR {
            if isSameOrDescendant(child: normalizedDst, ancestor: normalizedSrc) {
                throw ErrnoError(EINVAL)
            }
            if entryExists(at: normalizedDst) {
                throw ErrnoError(EEXIST)
            }
            try copyDirectory(from: normalizedSrc, to: normalizedDst)
        } else {
            try copyNonDirectory(from: normalizedSrc, to: normalizedDst)
        }
    }

    public static func moveItem(from src: String, to dst: String) throws(ErrnoError) {
        let normalizedSrc = stripTrailingSlashes(src)
        let normalizedDst = stripTrailingSlashes(dst)

        var srcStat = stat()
        if lstat(normalizedSrc, &srcStat) == 0,
           (srcStat.st_mode & S_IFMT) == S_IFDIR,
           isSameOrDescendant(child: normalizedDst, ancestor: normalizedSrc) {
            throw ErrnoError(EINVAL)
        }

        if renamex_np(normalizedSrc, normalizedDst, UInt32(RENAME_EXCL)) == 0 {
            return
        }

        var err = errno
        if err == ENOTSUP {
            if entryExists(at: normalizedDst) {
                throw ErrnoError(EEXIST)
            }
            if rename(normalizedSrc, normalizedDst) == 0 {
                return
            }
            err = errno
        }

        guard err == EXDEV else {
            throw ErrnoError(err)
        }

        try copyItem(from: normalizedSrc, to: normalizedDst)
        try removeRecursively(at: normalizedSrc)
    }

    public static func createDirectory(at path: String) throws(ErrnoError) {
        if mkdir(path, 0o755) != 0 {
            throw ErrnoError(errno)
        }
    }

    public static func trashItem(at path: String) throws -> URL? {
        // Dedicated FileManager instance avoids shared-delegate concurrency issues; synchronous extraction avoids holding AutoreleasingUnsafeMutablePointer across await.
        var resultingURL: NSURL?
        try FileManager().trashItem(at: URL(fileURLWithPath: path), resultingItemURL: &resultingURL)
        return resultingURL as URL?
    }

    private static func copyNonDirectory(from src: String, to dst: String) throws(ErrnoError) {
        let cloneFlags = UInt32(CLONE_NOFOLLOW | CLONE_NOOWNERCOPY | CLONE_ACL)
        if clonefile(src, dst, cloneFlags) == 0 {
            return
        }

        let err = errno
        guard err == EXDEV || err == ENOTSUP else {
            throw ErrnoError(err)
        }

        let state = copyfile_state_alloc()
        defer { copyfile_state_free(state) }

        var fallbackFlags: copyfile_flags_t = 0
        fallbackFlags |= copyfile_flags_t(COPYFILE_ALL)
        fallbackFlags |= copyfile_flags_t(COPYFILE_EXCL)
        fallbackFlags |= copyfile_flags_t(COPYFILE_NOFOLLOW)

        if copyfile(src, dst, state, fallbackFlags) != 0 {
            throw ErrnoError(errno)
        }
    }

    private static func copyDirectory(from src: String, to dst: String) throws(ErrnoError) {
        let state = copyfile_state_alloc()
        defer { copyfile_state_free(state) }

        // Never call clonefile(2) directly on directories; use recursive copyfile(3) with COPYFILE_CLONE.
        var cloneFlags: copyfile_flags_t = 0
        cloneFlags |= copyfile_flags_t(COPYFILE_CLONE)
        cloneFlags |= copyfile_flags_t(COPYFILE_RECURSIVE)
        cloneFlags |= copyfile_flags_t(COPYFILE_ALL)
        cloneFlags |= copyfile_flags_t(COPYFILE_NOFOLLOW)

        if copyfile(src, dst, state, cloneFlags) == 0 {
            return
        }

        let err = errno
        guard err == EXDEV || err == ENOTSUP else {
            throw ErrnoError(err)
        }

        let fallbackState = copyfile_state_alloc()
        defer { copyfile_state_free(fallbackState) }

        var fallbackFlags: copyfile_flags_t = 0
        fallbackFlags |= copyfile_flags_t(COPYFILE_RECURSIVE)
        fallbackFlags |= copyfile_flags_t(COPYFILE_ALL)
        fallbackFlags |= copyfile_flags_t(COPYFILE_NOFOLLOW)

        if copyfile(src, dst, fallbackState, fallbackFlags) != 0 {
            throw ErrnoError(errno)
        }
    }

    private static func removeRecursively(at path: String) throws(ErrnoError) {
        var st = stat()
        guard lstat(path, &st) == 0 else {
            throw ErrnoError(errno)
        }

        if (st.st_mode & S_IFMT) != S_IFDIR {
            if unlink(path) != 0 {
                throw ErrnoError(errno)
            }
            return
        }

        guard let dir = opendir(path) else {
            throw ErrnoError(errno)
        }
        defer { closedir(dir) }

        while true {
            errno = 0
            guard let entryPtr = readdir(dir) else {
                let err = errno
                if err != 0 {
                    throw ErrnoError(err)
                }
                break
            }

            let name = withUnsafePointer(to: &entryPtr.pointee.d_name) { ptr in
                ptr.withMemoryRebound(to: CChar.self, capacity: Int(entryPtr.pointee.d_namlen) + 1) { cStr in
                    String(cString: cStr)
                }
            }
            if name == "." || name == ".." { continue }
            try removeRecursively(at: joinPath(path, name))
        }

        if rmdir(path) != 0 {
            throw ErrnoError(errno)
        }
    }

    private static func resolveExistingPath(_ path: String) -> String? {
        // SAFETY: realpath(path, nil) returns a malloc-allocated NUL-terminated buffer owned by the caller.
        guard let raw = realpath(path, nil) else {
            return nil
        }
        defer { free(raw) }
        return ExplorerState.normalizePath(String(cString: raw))
    }

    private static func canonicalItemPath(of path: String) -> String {
        let normalized = ExplorerState.normalizePath(path)
        var st = stat()
        // Do not dereference a final symlink component because copy/move operates on the symlink entry itself.
        if lstat(normalized, &st) == 0, (st.st_mode & S_IFMT) == S_IFLNK {
            if let parent = ExplorerState.parentDirectory(of: normalized),
               let leaf = ExplorerState.lastPathComponent(of: normalized) {
                return joinPath(canonicalPath(of: parent), leaf)
            }
            return normalized
        }
        return canonicalPath(of: normalized)
    }

    private static func entryExists(at path: String) -> Bool {
        var st = stat()
        return lstat(path, &st) == 0
    }

    private static func stripTrailingSlashes(_ path: String) -> String {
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

    private static func joinPath(_ base: String, _ component: String) -> String {
        base == "/" ? "/\(component)" : "\(base)/\(component)"
    }

    private static func splitNameAndExtension(_ name: String) -> (stem: String, ext: String) {
        guard let dotIndex = name.lastIndex(of: "."), dotIndex != name.startIndex else {
            return (name, "")
        }
        let afterDot = name.index(after: dotIndex)
        guard afterDot != name.endIndex else {
            return (name, "")
        }
        return (String(name[..<dotIndex]), String(name[dotIndex...]))
    }
}
