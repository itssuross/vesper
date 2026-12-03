import Foundation
import VesperCore
import VesperFS
import VesperPreview
import VesperTerminal
import VesperUI

public enum RuntimeEvent: Sendable {
    case terminal(TerminalEvent)
    case escapeTimeout
    case action(ExplorerAction)
    case previewLoaded(path: String, modifiedSeconds: Int64, size: Int64, result: PreviewResult)
    case directoryChanged(path: String)
}

public actor EffectExecutor {
    private let continuation: AsyncStream<RuntimeEvent>.Continuation
    private let previewPipeline: PreviewPipeline
    private let allowGraphics: Bool
    private let watchDebounce: Duration

    private var directoryTask: Task<Void, Never>?
    private var parentTask: Task<Void, Never>?
    private var previewTask: Task<Void, Never>?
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

    public func execute(
        _ effects: [ExplorerEffect],
        terminalSize: TerminalSize,
        previewRect: PaneRect?
    ) {
        for effect in effects {
            execute(effect, terminalSize: terminalSize, previewRect: previewRect)
        }
    }

    public func execute(
        _ effect: ExplorerEffect,
        terminalSize: TerminalSize,
        previewRect: PaneRect?
    ) {
        switch effect {
        case .loadDirectory(let path):
            startDirectoryLoad(path: path)

        case .loadParent(let path):
            startParentLoad(path: path)

        case .loadPreview(let entry):
            startPreviewLoad(entry: entry, terminalSize: terminalSize, previewRect: previewRect)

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
    }

    public func watchDirectory(_ rawPath: String) {
        let normalized = ExplorerState.normalizePath(rawPath)
        guard !normalized.isEmpty else { return }
        if watchedPath == normalized, watcherTask != nil {
            return
        }

        watcherTask?.cancel()
        watcherTask = nil
        watchedPath = normalized

        let continuation = self.continuation
        let debounce = self.watchDebounce

        watcherTask = Task.detached(priority: .utility) {
            await Self.runDirectoryWatchers(
                path: normalized,
                debounce: debounce,
                continuation: continuation
            )
        }
    }

    public func stopWatching() {
        watcherTask?.cancel()
        watcherTask = nil
        watchedPath = nil
    }

    public func invalidatePreview(path: String) {
        previewPipeline.invalidate(path: path)
    }

    public func clearPreviewCache() {
        previewPipeline.clearCache()
    }

    public func cancelAll() {
        directoryTask?.cancel()
        directoryTask = nil
        parentTask?.cancel()
        parentTask = nil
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

    private func startPreviewLoad(
        entry: FileEntry?,
        terminalSize: TerminalSize,
        previewRect: PaneRect?
    ) {
        previewTask?.cancel()
        guard let entry else {
            previewTask = nil
            return
        }

        let effectiveRect = previewRect ?? Self.defaultPreviewImageRect(for: terminalSize)
        let pixelSize: (width: Int, height: Int)
        let maxTextLines: Int
        if let rect = effectiveRect, !rect.isEmpty {
            pixelSize = KittyGraphics.targetPixelSize(
                paneCols: rect.width,
                paneRows: rect.height,
                terminalSize: terminalSize
            )
            maxTextLines = max(40, min(250, rect.height + 16))
        } else {
            pixelSize = (0, 0)
            maxTextLines = max(40, min(250, Int(terminalSize.rows)))
        }

        let request = PreviewRequest(
            entry: entry,
            maxTextLines: maxTextLines,
            maxPixelWidth: pixelSize.width,
            maxPixelHeight: pixelSize.height,
            allowGraphics: allowGraphics
        )

        let pipeline = self.previewPipeline
        let continuation = self.continuation
        previewTask = Task.detached(priority: .userInitiated) {
            let result = await pipeline.load(request)
            guard !Task.isCancelled else { return }
            continuation.yield(
                .previewLoaded(
                    path: entry.fullPath,
                    modifiedSeconds: entry.modifiedSeconds,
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
            let dst = FileOperations.uniqueDestinationPath(forFileName: name, inDirectory: normalizedDestDir)
            do {
                try FileOperations.copyItem(from: src, to: dst)
                pipeline.invalidate(path: dst)
                copied += 1
            } catch {
                pipeline.invalidate(path: normalizedDestDir)
                continuation.yield(.action(.operationFailed(message: "Copy failed: \(error.description)")))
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

            if ExplorerState.parentDirectory(of: src) == normalizedDestDir {
                continue
            }

            let name = ExplorerState.lastPathComponent(of: src) ?? URL(fileURLWithPath: src).lastPathComponent
            let dst = FileOperations.uniqueDestinationPath(forFileName: name, inDirectory: normalizedDestDir)
            do {
                try FileOperations.moveItem(from: src, to: dst)
                pipeline.invalidate(path: src)
                pipeline.invalidate(path: dst)
                if let srcParent = ExplorerState.parentDirectory(of: src) {
                    pipeline.invalidate(path: srcParent)
                }
                moved += 1
            } catch {
                pipeline.invalidate(path: normalizedDestDir)
                continuation.yield(.action(.operationFailed(message: "Move failed: \(error.description)")))
                if moved > 0 {
                    continuation.yield(.action(.refresh))
                }
                return
            }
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
        if child == ancestor { return true }
        if ancestor == "/" { return child.hasPrefix("/") }
        return child.hasPrefix(ancestor + "/")
    }

    private static func runDirectoryWatchers(
        path: String,
        debounce: Duration,
        continuation: AsyncStream<RuntimeEvent>.Continuation
    ) async {
        let (triggerStream, triggerContinuation) = AsyncStream<Void>.makeStream(
            bufferingPolicy: .bufferingNewest(1)
        )

        await withTaskGroup(of: Void.self) { outer in
            outer.addTask {
                defer { triggerContinuation.finish() }
                await withTaskGroup(of: Void.self) { watchers in
                    watchers.addTask {
                        let fsStream = DirectoryWatcher.watchFSEvents(paths: [path], latency: 0.05)
                        for await _ in fsStream {
                            if Task.isCancelled { break }
                            triggerContinuation.yield(())
                        }
                    }

                    watchers.addTask {
                        guard let vnodeStream = try? DirectoryWatcher.watchVnode(path: path) else {
                            return
                        }
                        for await _ in vnodeStream {
                            if Task.isCancelled { break }
                            triggerContinuation.yield(())
                        }
                    }

                    await watchers.waitForAll()
                }
            }

            outer.addTask {
                // Coalesce bursty vnode + FSEvents notifications into a single debounced refresh signal.
                var pendingEmit: Task<Void, Never>?
                defer { pendingEmit?.cancel() }

                for await _ in triggerStream {
                    if Task.isCancelled { break }
                    pendingEmit?.cancel()
                    pendingEmit = Task {
                        do {
                            try await Task.sleep(for: debounce)
                            guard !Task.isCancelled else { return }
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
