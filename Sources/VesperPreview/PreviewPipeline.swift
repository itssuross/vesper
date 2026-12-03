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
            return loadDirectory(entry: entry, cacheKey: key)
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

    private func loadDirectory(entry: FileEntry, cacheKey: PreviewCacheKey) -> PreviewResult {
        do {
            let scanned = try BulkDirectoryScanner.scan(path: entry.fullPath)
            let sorted = SortOptions.default.apply(to: scanned, showHidden: false)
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

    private func loadSpecialFileIfNeeded(entry: FileEntry) -> PreviewResult? {
        let descriptor: (id: String, desc: String)?
        switch entry.kind {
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
            symlinkTarget: entry.symlinkTarget
        )
        return PreviewResult(
            path: entry.fullPath,
            kind: .binary,
            content: .metadataOnly(metadata)
        )
    }

    private func classifyEntry(_ entry: FileEntry) -> FileTypeInfo {
        let ext = filenameExtension(for: entry)
        if !ext.isEmpty {
            return FileTypeClassifier.classify(filenameExtension: ext)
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
