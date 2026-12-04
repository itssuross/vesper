import Darwin
import Foundation
import VesperCore
import VesperFS

public final class PreviewPipeline: Sendable {
    public let cache: PreviewCache
    public let maxDirectoryEntries: Int

    public init(
        cache: PreviewCache = PreviewCache(),
        maxDirectoryEntries: Int = 200
    ) {
        self.cache = cache
        self.maxDirectoryEntries = max(1, maxDirectoryEntries)
    }

    public func load(_ request: PreviewRequest) async -> PreviewResult {
        let key = PreviewCacheKey(request: request)
        if let cached = cache.get(key) {
            return cached
        }

        let entry = request.entry

        if Task.isCancelled {
            return PreviewResult(path: entry.fullPath, kind: .empty, content: .empty)
        }

        if entry.isNavigableDirectory {
            return loadDirectory(entry: entry, request: request, cacheKey: key)
        }

        if let symlinkResult = loadSymlinkIfNeeded(entry: entry, request: request, cacheKey: key) {
            return symlinkResult
        }

        if let specialResult = loadSpecialFileIfNeeded(entry: entry) {
            cache.insert(specialResult, for: key)
            return specialResult
        }

        let typeInfo = classifyEntry(entry)
        let metadata = PreviewMetadata(
            typeIdentifier: typeInfo.identifier,
            typeDescription: typeInfo.localizedDescription,
            byteSize: entry.size,
            permissions: entry.permissions,
            symlinkTarget: entry.symlinkTarget
        )

        if entry.isPackage || typeInfo.isPackage {
            let result = PreviewResult(
                path: entry.fullPath,
                kind: .directory,
                content: .metadataOnly(metadata)
            )
            cache.insert(result, for: key)
            return result
        }

        if typeInfo.isArchive {
            let result = PreviewResult(
                path: entry.fullPath,
                kind: .archive,
                content: .metadataOnly(metadata)
            )
            cache.insert(result, for: key)
            return result
        }

        if typeInfo.isImage || typeInfo.isPDF {
            let kind: PreviewKind = typeInfo.isImage ? .image : .pdf
            if request.allowGraphics, request.maxPixelWidth > 0, request.maxPixelHeight > 0 {
                do {
                    let image = try await ThumbnailRenderer.render(
                        path: entry.fullPath,
                        isImage: typeInfo.isImage,
                        maxPixelWidth: request.maxPixelWidth,
                        maxPixelHeight: request.maxPixelHeight
                    )
                    let result = PreviewResult(
                        path: entry.fullPath,
                        kind: kind,
                        content: .image(image, metadata: metadata)
                    )
                    cache.insert(result, for: key)
                    return result
                } catch is CancellationError {
                    return PreviewResult(
                        path: entry.fullPath,
                        kind: kind,
                        content: .metadataOnly(metadata)
                    )
                } catch {
                    let fallback = PreviewResult(
                        path: entry.fullPath,
                        kind: kind,
                        content: .metadataOnly(metadata)
                    )
                    cache.insert(fallback, for: key)
                    return fallback
                }
            }

            let result = PreviewResult(
                path: entry.fullPath,
                kind: kind,
                content: .metadataOnly(metadata)
            )
            cache.insert(result, for: key)
            return result
        }

        do {
            let (kind, content) = try TextAndHexReader.read(
                path: entry.fullPath,
                maxBytes: request.maxTextBytes,
                maxLines: request.maxTextLines
            )
            let result = PreviewResult(path: entry.fullPath, kind: kind, content: content)
            cache.insert(result, for: key)
            return result
        } catch {
            return PreviewResult(
                path: entry.fullPath,
                kind: .empty,
                content: .error(error.description)
            )
        }
    }

    public func invalidate(path: String) {
        cache.invalidate(path: path)
    }

    public func clearCache() {
        cache.removeAll()
    }

    private func loadDirectory(
        entry: FileEntry,
        request: PreviewRequest,
        cacheKey: PreviewCacheKey
    ) -> PreviewResult {
        do {
            let scanned = try BulkDirectoryScanner.scan(path: entry.fullPath)
            let sorted = request.sortOptions.apply(to: scanned, showHidden: request.showHidden)
            let capped = Array(sorted.prefix(maxDirectoryEntries))
            let result = PreviewResult(
                path: entry.fullPath,
                kind: .directory,
                content: .directory(entries: capped, totalCount: sorted.count)
            )
            cache.insert(result, for: cacheKey)
            return result
        } catch {
            return PreviewResult(
                path: entry.fullPath,
                kind: .directory,
                content: .error(error.description)
            )
        }
    }

    private func loadSymlinkIfNeeded(
        entry: FileEntry,
        request: PreviewRequest,
        cacheKey: PreviewCacheKey
    ) -> PreviewResult? {
        guard entry.isSymlink || entry.kind == .symlink else { return nil }
        let target = entry.symlinkTarget ?? readSymlinkTarget(path: entry.fullPath)

        if entry.isBrokenSymlink {
            var targetStat = stat()
            let isLoop = stat(entry.fullPath, &targetStat) != 0 && errno == ELOOP
            let result = makeBrokenSymlinkResult(entry: entry, target: target, isLoop: isLoop)
            cache.insert(result, for: cacheKey)
            return result
        }

        if let targetKind = entry.symlinkTargetKind {
            if let special = makeSpecialFileResult(for: targetKind, entry: entry, symlinkTarget: target) {
                cache.insert(special, for: cacheKey)
                return special
            }
            if targetKind == .directory {
                return nil
            }
            var targetStat = stat()
            if stat(entry.fullPath, &targetStat) != 0 {
                let err = errno
                if err == ENOENT || err == ELOOP || err == ENOTDIR || err == ENAMETOOLONG {
                    let result = makeBrokenSymlinkResult(entry: entry, target: target, isLoop: err == ELOOP)
                    cache.insert(result, for: cacheKey)
                    return result
                }
            }
            return nil
        }

        var targetStat = stat()
        guard stat(entry.fullPath, &targetStat) == 0 else {
            let err = errno
            if err == ENOENT || err == ELOOP || err == ENOTDIR || err == ENAMETOOLONG {
                let result = makeBrokenSymlinkResult(entry: entry, target: target, isLoop: err == ELOOP)
                cache.insert(result, for: cacheKey)
                return result
            }
            return nil
        }

        switch targetStat.st_mode & S_IFMT {
        case S_IFDIR:
            if entry.isPackage {
                return nil
            }
            return loadDirectory(entry: entry, request: request, cacheKey: cacheKey)
        case S_IFREG:
            return nil
        case S_IFSOCK:
            if let special = makeSpecialFileResult(for: .socket, entry: entry, symlinkTarget: target) {
                cache.insert(special, for: cacheKey)
                return special
            }
            return nil
        case S_IFIFO:
            if let special = makeSpecialFileResult(for: .fifo, entry: entry, symlinkTarget: target) {
                cache.insert(special, for: cacheKey)
                return special
            }
            return nil
        case S_IFBLK:
            if let special = makeSpecialFileResult(for: .blockDevice, entry: entry, symlinkTarget: target) {
                cache.insert(special, for: cacheKey)
                return special
            }
            return nil
        case S_IFCHR:
            if let special = makeSpecialFileResult(for: .charDevice, entry: entry, symlinkTarget: target) {
                cache.insert(special, for: cacheKey)
                return special
            }
            return nil
        default:
            if let special = makeSpecialFileResult(for: .unknown, entry: entry, symlinkTarget: target) {
                cache.insert(special, for: cacheKey)
                return special
            }
            return nil
        }
    }

    private func makeBrokenSymlinkResult(
        entry: FileEntry,
        target: String?,
        isLoop: Bool
    ) -> PreviewResult {
        let metadata = PreviewMetadata(
            typeIdentifier: "public.symlink",
            typeDescription: isLoop ? "Broken Symbolic Link (Loop)" : "Broken Symbolic Link",
            byteSize: entry.size,
            permissions: entry.permissions,
            symlinkTarget: target
        )
        return PreviewResult(
            path: entry.fullPath,
            kind: .binary,
            content: .metadataOnly(metadata)
        )
    }

    private func loadSpecialFileIfNeeded(entry: FileEntry) -> PreviewResult? {
        makeSpecialFileResult(for: entry.kind, entry: entry, symlinkTarget: entry.symlinkTarget)
    }

    private func makeSpecialFileResult(
        for kind: EntryKind,
        entry: FileEntry,
        symlinkTarget: String?
    ) -> PreviewResult? {
        let descriptor: (id: String, desc: String)?
        switch kind {
        case .socket:
            descriptor = ("public.unix-socket", "Unix Socket")
        case .fifo:
            descriptor = ("public.fifo", "Named Pipe (FIFO)")
        case .blockDevice:
            descriptor = ("public.block-device", "Block Device")
        case .charDevice:
            descriptor = ("public.character-device", "Character Device")
        case .unknown:
            descriptor = ("public.item", "Special File")
        case .file, .directory, .symlink:
            descriptor = nil
        }

        guard let descriptor else { return nil }
        let metadata = PreviewMetadata(
            typeIdentifier: descriptor.id,
            typeDescription: descriptor.desc,
            byteSize: entry.size,
            permissions: entry.permissions,
            symlinkTarget: symlinkTarget
        )
        return PreviewResult(
            path: entry.fullPath,
            kind: .binary,
            content: .metadataOnly(metadata)
        )
    }

    private func readSymlinkTarget(path: String) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        let count = readlink(path, &buffer, buffer.count)
        guard count > 0 else { return nil }
        return buffer.withUnsafeBytes { raw in
            String(decoding: raw.prefix(count), as: UTF8.self)
        }
    }

    private func classifyEntry(_ entry: FileEntry) -> FileTypeInfo {
        let ext = filenameExtension(for: entry)
        if !ext.isEmpty {
            return FileTypeClassifier.classify(filenameExtension: ext)
        }
        if entry.isSymlink || entry.kind == .symlink,
           let target = entry.symlinkTarget {
            let targetExt = URL(fileURLWithPath: target).pathExtension
            if !targetExt.isEmpty {
                return FileTypeClassifier.classify(filenameExtension: targetExt)
            }
        }
        return FileTypeClassifier.classify(url: URL(fileURLWithPath: entry.fullPath))
    }

    private func filenameExtension(for entry: FileEntry) -> String {
        if !entry.fileExtension.isEmpty {
            return entry.fileExtension
        }
        guard let dotIndex = entry.name.lastIndex(of: "."), dotIndex != entry.name.startIndex else {
            return ""
        }
        let afterDot = entry.name.index(after: dotIndex)
        guard afterDot != entry.name.endIndex else { return "" }
        return entry.name[afterDot...].lowercased()
    }
}
