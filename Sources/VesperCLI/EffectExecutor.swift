import Foundation
import Synchronization
import VesperCore
import VesperFS
import VesperPreview
import VesperTerminal
import VesperUI

public struct DirectoryChangeMatch: Sendable, Equatable {
    public let changedPaths: Set<String>
    public let requiresFullInvalidation: Bool

    public var isRelevant: Bool {
        requiresFullInvalidation || !changedPaths.isEmpty
    }

    public init(changedPaths: Set<String> = [], requiresFullInvalidation: Bool = false) {
        self.changedPaths = changedPaths
        self.requiresFullInvalidation = requiresFullInvalidation
    }
}

public enum RuntimeEvent: Sendable {
    case terminal(TerminalEvent)
    case escapeTimeout
    case action(ExplorerAction)
    case previewLoaded(
        generation: UInt64,
        path: String,
        modifiedSeconds: Int64,
        modifiedNanoseconds: Int32,
        size: Int64,
        result: PreviewResult
    )
    case directoryChanged(path: String)

    public var previewPayload: PreviewLoadedPayload? {
        guard case .previewLoaded(
            let generation,
            let path,
            let modifiedSeconds,
            let modifiedNanoseconds,
            let size,
            let result
        ) = self else {
            return nil
        }
        return PreviewLoadedPayload(
            generation: generation,
            path: path,
            modifiedSeconds: modifiedSeconds,
            modifiedNanoseconds: modifiedNanoseconds,
            size: size,
            result: result
        )
    }
}

private final class DirectoryChangeStore: Sendable {
    private let state = Mutex<[String: DirectoryChangeMatch]>([:])

    func merge(_ match: DirectoryChangeMatch, for path: String) {
        state.withLock { store in
            if let existing = store[path] {
                var merged = existing.changedPaths
                merged.formUnion(match.changedPaths)
                store[path] = DirectoryChangeMatch(
                    changedPaths: merged,
                    requiresFullInvalidation: existing.requiresFullInvalidation || match.requiresFullInvalidation
                )
            } else {
                store[path] = match
            }
        }
    }

    func take(for path: String) -> DirectoryChangeMatch? {
        state.withLock { $0.removeValue(forKey: path) }
    }

    func remove(for path: String) {
        state.withLock { _ = $0.removeValue(forKey: path) }
    }

    func removeAll() {
        state.withLock { $0.removeAll() }
    }
}

private final class BurstChangeAccumulator: Sendable {
    private let state = Mutex<DirectoryChangeMatch>(DirectoryChangeMatch())

    func merge(_ match: DirectoryChangeMatch) {
        state.withLock { current in
            var merged = current.changedPaths
            merged.formUnion(match.changedPaths)
            current = DirectoryChangeMatch(
                changedPaths: merged,
                requiresFullInvalidation: current.requiresFullInvalidation || match.requiresFullInvalidation
            )
        }
    }

    func take() -> DirectoryChangeMatch {
        state.withLock { current in
            let value = current
            current = DirectoryChangeMatch()
            return value
        }
    }
}

public actor EffectExecutor {
    private let continuation: AsyncStream<RuntimeEvent>.Continuation
    private let previewPipeline: PreviewPipeline
    private let allowGraphics: Bool
    private let watchDebounce: Duration
    private let pendingDirectoryChanges = DirectoryChangeStore()

    private var directoryTask: Task<Void, Never>?
    private var parentTask: Task<Void, Never>?
    private var previewTask: Task<Void, Never>?
    private var previewGeneration: UInt64 = 0
    private var watcherTask: Task<Void, Never>?
    private var watchedPath: String?
    private var operationTasks: [UUID: Task<Void, Never>] = [:]

    public init(
        continuation: AsyncStream<RuntimeEvent>.Continuation,
        capabilities: TerminalCapabilities,
        disableGraphics: Bool = false,
        previewPipeline: PreviewPipeline = PreviewPipeline(),
        watchDebounce: Duration = .milliseconds(100)
    ) {
        self.continuation = continuation
        self.previewPipeline = previewPipeline
        self.allowGraphics = capabilities.kittyGraphics && !disableGraphics
        self.watchDebounce = watchDebounce
    }

    @discardableResult
    public func execute(
        _ effects: [ExplorerEffect],
        terminalSize: TerminalSize,
        previewRect: PaneRect?,
        showHidden: Bool = false,
        sortOptions: SortOptions = .default
    ) -> UInt64 {
        for effect in effects {
            execute(
                effect,
                terminalSize: terminalSize,
                previewRect: previewRect,
                showHidden: showHidden,
                sortOptions: sortOptions
            )
        }
        return previewGeneration
    }

    @discardableResult
    public func execute(
        _ effect: ExplorerEffect,
        terminalSize: TerminalSize,
        previewRect: PaneRect?,
        showHidden: Bool = false,
        sortOptions: SortOptions = .default
    ) -> UInt64 {
        switch effect {
        case .loadDirectory(let path):
            startDirectoryLoad(path: path)

        case .loadParent(let path):
            startParentLoad(path: path)

        case .loadPreview(let entry):
            startPreviewLoad(
                entry: entry,
                terminalSize: terminalSize,
                previewRect: previewRect,
                showHidden: showHidden,
                sortOptions: sortOptions
            )

        case .copyPaths(let sources, destinationDirectory: let destination):
            startFileOperation { pipeline, continuation in
                Self.performCopy(
                    sources: sources,
                    destinationDirectory: destination,
                    pipeline: pipeline,
                    continuation: continuation
                )
            }

        case .movePaths(let sources, destinationDirectory: let destination):
            startFileOperation { pipeline, continuation in
                Self.performMove(
                    sources: sources,
                    destinationDirectory: destination,
                    pipeline: pipeline,
                    continuation: continuation
                )
            }

        case .trashPaths(let paths):
            startFileOperation { pipeline, continuation in
                Self.performTrash(
                    paths: paths,
                    pipeline: pipeline,
                    continuation: continuation
                )
            }

        case .openFile(let path):
            startFileOperation { _, continuation in
                do {
                    try await DesktopIntegration.openFile(at: URL(fileURLWithPath: path))
                } catch {
                    continuation.yield(.action(.operationFailed(message: "Open failed: \(error.localizedDescription)")))
                }
            }

        case .revealInFinder(let paths):
            startFileOperation { _, _ in
                let urls = paths.map { URL(fileURLWithPath: $0) }
                DesktopIntegration.revealInFinder(urls)
            }

        case .syncSystemClipboard(let paths):
            startFileOperation { _, _ in
                let urls = paths.map { URL(fileURLWithPath: $0) }
                DesktopIntegration.copyFileURLsToPasteboard(urls)
            }
        }
        return previewGeneration
    }

    public func watchDirectory(_ rawPath: String) {
        let normalized = ExplorerState.normalizePath(rawPath)
        guard !normalized.isEmpty else { return }
        if watchedPath == normalized, watcherTask != nil {
            return
        }

        watcherTask?.cancel()
        watcherTask = nil
        if let previous = watchedPath {
            pendingDirectoryChanges.remove(for: previous)
        }
        watchedPath = normalized

        let continuation = self.continuation
        let debounce = self.watchDebounce
        let pendingDirectoryChanges = self.pendingDirectoryChanges

        watcherTask = Task.detached(priority: .utility) {
            await Self.runDirectoryWatchers(
                path: normalized,
                debounce: debounce,
                continuation: continuation,
                pendingDirectoryChanges: pendingDirectoryChanges
            )
        }
    }

    public func stopWatching() {
        watcherTask?.cancel()
        watcherTask = nil
        watchedPath = nil
        pendingDirectoryChanges.removeAll()
    }

    public func invalidatePreview(path: String) {
        previewPipeline.invalidate(path: path)
    }

    public func invalidatePreviewsForDirectoryChange(path: String, selectedEntry: FileEntry?) {
        let normalizedPath = ExplorerState.normalizePath(path)
        let summary = pendingDirectoryChanges.take(for: normalizedPath)

        previewPipeline.invalidate(path: normalizedPath)
        guard let summary else {
            if let selectedEntry {
                previewPipeline.invalidate(path: selectedEntry.fullPath)
            }
            return
        }

        for changedPath in summary.changedPaths where changedPath != normalizedPath {
            previewPipeline.invalidate(path: changedPath)
        }

        if let selectedEntry,
           Self.shouldInvalidateSelectedPreview(
               selected: selectedEntry,
               changedPaths: summary.changedPaths,
               requiresFullInvalidation: summary.requiresFullInvalidation
           ) {
            previewPipeline.invalidate(path: selectedEntry.fullPath)
        }
    }

    public static func filterFSEventEvents(
        paths: [String],
        flags: [UInt32],
        watchedPath: String,
        canonicalWatchedPath: String
    ) -> DirectoryChangeMatch {
        let normalizedWatched = ExplorerState.normalizePath(watchedPath)
        let normalizedCanonical = ExplorerState.normalizePath(canonicalWatchedPath)
        guard !normalizedWatched.isEmpty, !normalizedCanonical.isEmpty else {
            return DirectoryChangeMatch()
        }

        let count = min(paths.count, flags.count)
        var changedPaths: Set<String> = []
        var requiresFullInvalidation = false

        for index in 0..<count {
            let eventFlags = flags[index]
            if (eventFlags & FSEventBatch.rescanFlagsMask) != 0 {
                requiresFullInvalidation = true
                changedPaths.insert(normalizedWatched)
                continue
            }

            let eventPath = ExplorerState.normalizePath(paths[index])
            guard !eventPath.isEmpty else { continue }

            if eventPath == normalizedCanonical || eventPath == normalizedWatched {
                changedPaths.insert(normalizedWatched)
                if normalizedCanonical != normalizedWatched {
                    changedPaths.insert(normalizedCanonical)
                }
                continue
            }

            let parent = ExplorerState.parentDirectory(of: eventPath)
            if parent == normalizedCanonical || parent == normalizedWatched {
                changedPaths.insert(eventPath)
                if parent == normalizedCanonical,
                   normalizedCanonical != normalizedWatched,
                   let name = ExplorerState.lastPathComponent(of: eventPath) {
                    let mapped = normalizedWatched == "/" ? "/\(name)" : "\(normalizedWatched)/\(name)"
                    changedPaths.insert(mapped)
                }
            }
        }

        return DirectoryChangeMatch(
            changedPaths: changedPaths,
            requiresFullInvalidation: requiresFullInvalidation
        )
    }

    public static func shouldInvalidateSelectedPreview(
        selected: FileEntry,
        changedPaths: Set<String>,
        requiresFullInvalidation: Bool
    ) -> Bool {
        if requiresFullInvalidation {
            return true
        }
        guard !changedPaths.isEmpty else {
            return false
        }

        let selectedNormalized = ExplorerState.normalizePath(selected.fullPath)
        let selectedCanonical = DirectoryWatcher.canonicalPath(of: selectedNormalized)

        for rawChanged in changedPaths {
            let changed = ExplorerState.normalizePath(rawChanged)
            if changed == selectedNormalized || changed == selectedCanonical {
                return true
            }
            if selected.isNavigableDirectory {
                if isStrictDescendant(child: changed, ancestor: selectedNormalized)
                    || isStrictDescendant(child: changed, ancestor: selectedCanonical) {
                    return true
                }
            }
        }

        return false
    }

    public func clearPreviewCache() {
        previewPipeline.clearCache()
    }

    public func cancelAll() {
        directoryTask?.cancel()
        directoryTask = nil
        parentTask?.cancel()
        parentTask = nil
        previewGeneration &+= 1
        previewTask?.cancel()
        previewTask = nil
        stopWatching()

        for task in operationTasks.values {
            task.cancel()
        }
        operationTasks.removeAll()
    }

    public static func defaultPreviewImageRect(for terminalSize: TerminalSize) -> PaneRect? {
        let cols = Int(terminalSize.cols)
        let rows = Int(terminalSize.rows)
        guard cols >= 4, rows >= 3 else { return nil }

        let rawLayout = ColumnLayout(cols: cols)
        let previewWidth: Int
        if rawLayout.parent > 0 && rawLayout.preview > 0 {
            previewWidth = rawLayout.preview
        } else if rawLayout.parent == 0 && rawLayout.preview > 0 {
            previewWidth = max(1, rawLayout.preview - 1)
        } else {
            return nil
        }

        let bodyHeight = rows - 2
        let padX = previewWidth >= 4 ? 1 : 0
        let innerWidth = previewWidth - padX * 2
        let imageHeight = bodyHeight >= 4 ? (bodyHeight - 2) : bodyHeight
        guard innerWidth >= 2, imageHeight >= 2 else { return nil }

        let xOffset = cols - previewWidth + padX
        return PaneRect(x: xOffset, y: 1, width: innerWidth, height: imageHeight)
    }

    private func startDirectoryLoad(path: String) {
        directoryTask?.cancel()
        let continuation = self.continuation
        directoryTask = Task.detached(priority: .userInitiated) {
            do {
                let entries = try BulkDirectoryScanner.scan(path: path)
                guard !Task.isCancelled else { return }
                continuation.yield(.action(.directoryLoaded(path: path, entries: entries)))
            } catch {
                guard !Task.isCancelled else { return }
                continuation.yield(.action(.directoryLoadFailed(path: path, message: String(describing: error))))
            }
        }
    }

    private func startParentLoad(path: String) {
        parentTask?.cancel()
        let continuation = self.continuation
        parentTask = Task.detached(priority: .userInitiated) {
            do {
                let entries = try BulkDirectoryScanner.scan(path: path)
                guard !Task.isCancelled else { return }
                continuation.yield(.action(.parentLoaded(path: path, entries: entries)))
            } catch {
                // Parent directory may have execute-only traversal permissions; leave parent pane empty.
            }
        }
    }

    private func isCurrentPreviewGeneration(_ generation: UInt64) -> Bool {
        previewGeneration == generation
    }

    private func startPreviewLoad(
        entry: FileEntry?,
        terminalSize: TerminalSize,
        previewRect: PaneRect?,
        showHidden: Bool,
        sortOptions: SortOptions
    ) {
        previewGeneration &+= 1
        let generation = previewGeneration
        previewTask?.cancel()
        guard let entry else {
            previewTask = nil
            return
        }

        let geometry = PreviewGeometry(terminalSize: terminalSize, previewRect: previewRect)
        let request = PreviewRequest(
            entry: entry,
            maxTextLines: geometry.maxTextLines,
            maxPixelWidth: geometry.pixelWidth,
            maxPixelHeight: geometry.pixelHeight,
            allowGraphics: allowGraphics,
            showHidden: showHidden,
            sortOptions: sortOptions
        )

        let pipeline = self.previewPipeline
        let continuation = self.continuation
        previewTask = Task.detached(priority: .userInitiated) {
            let result = await pipeline.load(request)
            guard !Task.isCancelled else { return }
            guard await self.isCurrentPreviewGeneration(generation) else { return }
            continuation.yield(
                .previewLoaded(
                    generation: generation,
                    path: entry.fullPath,
                    modifiedSeconds: entry.modifiedSeconds,
                    modifiedNanoseconds: entry.modifiedNanoseconds,
                    size: entry.size,
                    result: result
                )
            )
        }
    }

    private func startFileOperation(
        _ operation: @escaping @Sendable (PreviewPipeline, AsyncStream<RuntimeEvent>.Continuation) async -> Void
    ) {
        let id = UUID()
        let pipeline = self.previewPipeline
        let continuation = self.continuation
        let task = Task.detached(priority: .userInitiated) {
            await operation(pipeline, continuation)
            await self.finishOperation(id: id)
        }
        operationTasks[id] = task
    }

    private func finishOperation(id: UUID) {
        operationTasks.removeValue(forKey: id)
    }

    private static func performCopy(
        sources: [String],
        destinationDirectory: String,
        pipeline: PreviewPipeline,
        continuation: AsyncStream<RuntimeEvent>.Continuation
    ) {
        let normalizedDestDir = ExplorerState.normalizePath(destinationDirectory)
        var copied = 0
        for rawSource in sources {
            let src = ExplorerState.normalizePath(rawSource)
            guard !isSameOrDescendant(child: normalizedDestDir, ancestor: src) else {
                continuation.yield(.action(.operationFailed(message: "Cannot copy directory into itself")))
                if copied > 0 {
                    continuation.yield(.action(.refresh))
                }
                return
            }

            let name = ExplorerState.lastPathComponent(of: src) ?? URL(fileURLWithPath: src).lastPathComponent
            var didCopy = false
            for _ in 0..<8 {
                let dst = FileOperations.uniqueDestinationPath(forFileName: name, inDirectory: normalizedDestDir)
                do {
                    try FileOperations.copyItem(from: src, to: dst)
                    pipeline.invalidate(path: dst)
                    copied += 1
                    didCopy = true
                    break
                } catch let err where err == ErrnoError(EEXIST) {
                    continue
                } catch {
                    pipeline.invalidate(path: normalizedDestDir)
                    continuation.yield(.action(.operationFailed(message: "Copy failed: \(error.description)")))
                    if copied > 0 {
                        continuation.yield(.action(.refresh))
                    }
                    return
                }
            }
            if !didCopy {
                pipeline.invalidate(path: normalizedDestDir)
                continuation.yield(.action(.operationFailed(message: "Copy failed: \(ErrnoError(EEXIST).description)")))
                if copied > 0 {
                    continuation.yield(.action(.refresh))
                }
                return
            }
        }

        pipeline.invalidate(path: normalizedDestDir)
        let label = copied == 1 ? "item" : "items"
        continuation.yield(.action(.operationCompleted(message: "Copied \(copied) \(label)")))
        continuation.yield(.action(.refresh))
    }

    private static func performMove(
        sources: [String],
        destinationDirectory: String,
        pipeline: PreviewPipeline,
        continuation: AsyncStream<RuntimeEvent>.Continuation
    ) {
        let normalizedDestDir = ExplorerState.normalizePath(destinationDirectory)
        let canonicalDestDir = FileOperations.canonicalPath(of: normalizedDestDir)
        var moved = 0
        for rawSource in sources {
            let src = ExplorerState.normalizePath(rawSource)
            guard !isSameOrDescendant(child: normalizedDestDir, ancestor: src) else {
                continuation.yield(.action(.operationFailed(message: "Cannot move directory into itself")))
                if moved > 0 {
                    continuation.yield(.action(.refresh))
                }
                return
            }

            if let srcParent = ExplorerState.parentDirectory(of: src),
               FileOperations.canonicalPath(of: srcParent) == canonicalDestDir {
                continue
            }

            let name = ExplorerState.lastPathComponent(of: src) ?? URL(fileURLWithPath: src).lastPathComponent
            var didMove = false
            for _ in 0..<8 {
                let dst = FileOperations.uniqueDestinationPath(forFileName: name, inDirectory: normalizedDestDir)
                do {
                    try FileOperations.moveItem(from: src, to: dst)
                    pipeline.invalidate(path: src)
                    pipeline.invalidate(path: dst)
                    if let srcParent = ExplorerState.parentDirectory(of: src) {
                        pipeline.invalidate(path: srcParent)
                    }
                    moved += 1
                    didMove = true
                    break
                } catch let err where err == ErrnoError(EEXIST) {
                    continue
                } catch {
                    pipeline.invalidate(path: normalizedDestDir)
                    continuation.yield(.action(.operationFailed(message: "Move failed: \(error.description)")))
                    if moved > 0 {
                        continuation.yield(.action(.refresh))
                    }
                    return
                }
            }
            if !didMove {
                pipeline.invalidate(path: normalizedDestDir)
                continuation.yield(.action(.operationFailed(message: "Move failed: \(ErrnoError(EEXIST).description)")))
                if moved > 0 {
                    continuation.yield(.action(.refresh))
                }
                return
            }
        }

        guard moved > 0 else {
            continuation.yield(.action(.operationFailed(message: "Items already in destination directory")))
            return
        }

        pipeline.invalidate(path: normalizedDestDir)
        let label = moved == 1 ? "item" : "items"
        continuation.yield(.action(.operationCompleted(message: "Moved \(moved) \(label)")))
        continuation.yield(.action(.refresh))
    }

    private static func performTrash(
        paths: [String],
        pipeline: PreviewPipeline,
        continuation: AsyncStream<RuntimeEvent>.Continuation
    ) {
        var trashed = 0
        for rawPath in paths {
            let normalized = ExplorerState.normalizePath(rawPath)
            do {
                _ = try FileOperations.trashItem(at: normalized)
                pipeline.invalidate(path: normalized)
                if let parent = ExplorerState.parentDirectory(of: normalized) {
                    pipeline.invalidate(path: parent)
                }
                trashed += 1
            } catch {
                continuation.yield(.action(.operationFailed(message: "Trash failed: \(error.localizedDescription)")))
                if trashed > 0 {
                    continuation.yield(.action(.refresh))
                }
                return
            }
        }

        let label = trashed == 1 ? "item" : "items"
        continuation.yield(.action(.operationCompleted(message: "Moved \(trashed) \(label) to Trash")))
        continuation.yield(.action(.refresh))
    }

    private static func isSameOrDescendant(child: String, ancestor: String) -> Bool {
        FileOperations.isSameOrDescendant(child: child, ancestor: ancestor)
    }

    private static func isStrictDescendant(child: String, ancestor: String) -> Bool {
        guard child != ancestor else { return false }
        if ancestor == "/" { return child.hasPrefix("/") }
        return child.hasPrefix(ancestor + "/")
    }

    private static func runDirectoryWatchers(
        path: String,
        debounce: Duration,
        continuation: AsyncStream<RuntimeEvent>.Continuation,
        pendingDirectoryChanges: DirectoryChangeStore
    ) async {
        // Canonicalize because FSEvents always delivers /private/... paths on macOS.
        let canonicalWatchedPath = DirectoryWatcher.canonicalPath(of: path)

        let (triggerStream, triggerContinuation) = AsyncStream<DirectoryChangeMatch>.makeStream(
            bufferingPolicy: .bufferingNewest(64)
        )

        await withTaskGroup(of: Void.self) { outer in
            outer.addTask {
                defer { triggerContinuation.finish() }
                await withTaskGroup(of: Void.self) { watchers in
                    watchers.addTask {
                        let fsStream = DirectoryWatcher.watchFSEvents(paths: [canonicalWatchedPath], latency: 0.05)
                        for await batch in fsStream {
                            if Task.isCancelled { break }
                            let match = Self.filterFSEventEvents(
                                paths: batch.paths,
                                flags: batch.flags,
                                watchedPath: path,
                                canonicalWatchedPath: canonicalWatchedPath
                            )
                            if match.isRelevant {
                                triggerContinuation.yield(match)
                            }
                        }
                    }

                    watchers.addTask {
                        guard let vnodeStream = try? DirectoryWatcher.watchVnode(path: path) else {
                            return
                        }
                        for await event in vnodeStream {
                            if Task.isCancelled { break }
                            let requiresFull = (event == .delete || event == .rename || event == .revoke)
                            triggerContinuation.yield(
                                DirectoryChangeMatch(
                                    changedPaths: [path],
                                    requiresFullInvalidation: requiresFull
                                )
                            )
                        }
                    }

                    await watchers.waitForAll()
                }
            }

            outer.addTask {
                // Coalesce bursty vnode + FSEvents notifications into a single debounced refresh signal.
                let pendingBurst = BurstChangeAccumulator()
                var pendingEmit: Task<Void, Never>?
                defer { pendingEmit?.cancel() }

                for await trigger in triggerStream {
                    if Task.isCancelled { break }
                    pendingBurst.merge(trigger)
                    pendingEmit?.cancel()
                    pendingEmit = Task {
                        do {
                            try await Task.sleep(for: debounce)
                            guard !Task.isCancelled else { return }
                            let snapshot = pendingBurst.take()
                            guard snapshot.isRelevant else { return }
                            pendingDirectoryChanges.merge(snapshot, for: path)
                            continuation.yield(.directoryChanged(path: path))
                        } catch {
                            return
                        }
                    }
                }
            }

            await outer.waitForAll()
        }
    }
}
