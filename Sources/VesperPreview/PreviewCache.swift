import Synchronization
import VesperCore

public struct PreviewCacheKey: Sendable, Hashable {
    public let path: String
    public let size: Int64
    public let modifiedSeconds: Int64
    public let modifiedNanoseconds: Int32
    public let maxTextLines: Int
    public let maxTextBytes: Int
    public let maxPixelWidth: Int
    public let maxPixelHeight: Int
    public let allowGraphics: Bool
    public let showHidden: Bool
    public let sortOptions: SortOptions

    public init(
        path: String,
        size: Int64,
        modifiedSeconds: Int64,
        modifiedNanoseconds: Int32,
        maxTextLines: Int = 200,
        maxTextBytes: Int = 65_536,
        maxPixelWidth: Int,
        maxPixelHeight: Int,
        allowGraphics: Bool,
        showHidden: Bool = false,
        sortOptions: SortOptions = .default
    ) {
        self.path = path
        self.size = size
        self.modifiedSeconds = modifiedSeconds
        self.modifiedNanoseconds = modifiedNanoseconds
        self.maxTextLines = maxTextLines
        self.maxTextBytes = maxTextBytes
        self.maxPixelWidth = maxPixelWidth
        self.maxPixelHeight = maxPixelHeight
        self.allowGraphics = allowGraphics
        self.showHidden = showHidden
        self.sortOptions = sortOptions
    }

    public init(request: PreviewRequest) {
        self.path = request.entry.fullPath
        self.size = request.entry.size
        self.modifiedSeconds = request.entry.modifiedSeconds
        self.modifiedNanoseconds = request.entry.modifiedNanoseconds
        self.maxTextLines = request.maxTextLines
        self.maxTextBytes = request.maxTextBytes
        self.maxPixelWidth = request.maxPixelWidth
        self.maxPixelHeight = request.maxPixelHeight
        self.allowGraphics = request.allowGraphics
        self.showHidden = request.showHidden
        self.sortOptions = request.sortOptions
    }
}

public final class PreviewCache: Sendable {
    private struct CacheEntry {
        let result: PreviewResult
        let estimatedBytes: Int
    }

    private struct Storage {
        var entries: [PreviewCacheKey: CacheEntry] = [:]
        var recencyOrder: [PreviewCacheKey] = []
        var totalBytes: Int = 0
    }

    public let maxEntries: Int
    public let maxBytes: Int

    private let storage: Mutex<Storage>

    public init(maxEntries: Int = 64, maxBytes: Int = 16 * 1024 * 1024) {
        self.maxEntries = max(0, maxEntries)
        self.maxBytes = max(0, maxBytes)
        self.storage = Mutex(Storage())
    }

    public var stats: (count: Int, bytes: Int) {
        storage.withLock { state in
            (count: state.entries.count, bytes: state.totalBytes)
        }
    }

    public func get(_ key: PreviewCacheKey) -> PreviewResult? {
        storage.withLock { state in
            guard let entry = state.entries[key] else {
                return nil
            }
            touch(&state.recencyOrder, key: key)
            return entry.result
        }
    }

    public func insert(_ result: PreviewResult, for key: PreviewCacheKey) {
        guard maxEntries > 0, maxBytes > 0 else { return }

        let cost = Self.estimatedByteSize(of: result)

        storage.withLock { state in
            if let existing = state.entries.removeValue(forKey: key) {
                state.totalBytes -= existing.estimatedBytes
                removeFromOrder(&state.recencyOrder, key: key)
            }

            guard cost <= maxBytes else {
                return
            }

            state.entries[key] = CacheEntry(result: result, estimatedBytes: cost)
            state.recencyOrder.append(key)
            state.totalBytes += cost

            while state.entries.count > maxEntries || state.totalBytes > maxBytes {
                guard !state.recencyOrder.isEmpty else { break }
                let oldestKey = state.recencyOrder.removeFirst()
                if let evicted = state.entries.removeValue(forKey: oldestKey) {
                    state.totalBytes -= evicted.estimatedBytes
                }
            }
        }
    }

    public func invalidate(path: String) {
        storage.withLock { state in
            var remainingOrder: [PreviewCacheKey] = []
            remainingOrder.reserveCapacity(state.recencyOrder.count)

            for key in state.recencyOrder {
                if key.path == path {
                    if let removed = state.entries.removeValue(forKey: key) {
                        state.totalBytes -= removed.estimatedBytes
                    }
                } else {
                    remainingOrder.append(key)
                }
            }
            state.recencyOrder = remainingOrder
        }
    }

    public func removeAll() {
        storage.withLock { state in
            state.entries.removeAll(keepingCapacity: false)
            state.recencyOrder.removeAll(keepingCapacity: false)
            state.totalBytes = 0
        }
    }

    private func touch(_ order: inout [PreviewCacheKey], key: PreviewCacheKey) {
        if let idx = order.firstIndex(of: key) {
            if idx != order.count - 1 {
                order.remove(at: idx)
                order.append(key)
            }
        } else {
            order.append(key)
        }
    }

    private func removeFromOrder(_ order: inout [PreviewCacheKey], key: PreviewCacheKey) {
        if let idx = order.firstIndex(of: key) {
            order.remove(at: idx)
        }
    }

    private static func estimatedByteSize(of result: PreviewResult) -> Int {
        var total = 64 + result.path.utf8.count
        switch result.content {
        case .empty:
            break
        case .directory(let entries, _):
            for entry in entries {
                total += 128 + entry.name.utf8.count + entry.fullPath.utf8.count
                if let target = entry.symlinkTarget {
                    total += target.utf8.count
                }
            }
        case .text(let lines, _):
            for line in lines {
                total += 24 + line.utf8.count
            }
        case .hex(let lines, _, _):
            for line in lines {
                total += 24 + line.utf8.count
            }
        case .image(let image, let metadata):
            total += image.pngBytes.count + estimatedMetadataSize(metadata)
        case .metadataOnly(let metadata):
            total += estimatedMetadataSize(metadata)
        case .error(let message):
            total += message.utf8.count
        }
        return total
    }

    private static func estimatedMetadataSize(_ metadata: PreviewMetadata) -> Int {
        64
            + metadata.typeIdentifier.utf8.count
            + metadata.typeDescription.utf8.count
            + (metadata.symlinkTarget?.utf8.count ?? 0)
    }
}
