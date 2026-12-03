import CoreServices
import Foundation
import Synchronization
import XCTest
import VesperCLI
import VesperCore
import VesperPreview
import VesperTerminal

private final class RuntimeEventCollector: Sendable {
    private let state = Mutex<[RuntimeEvent]>([])

    func append(_ event: RuntimeEvent) {
        state.withLock { $0.append(event) }
    }

    func popAction(timeout: Duration) async -> ExplorerAction? {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while true {
            if let next = state.withLock({ list -> ExplorerAction? in
                while !list.isEmpty {
                    let event = list.removeFirst()
                    if case .action(let action) = event {
                        return action
                    }
                }
                return nil
            }) {
                return next
            }
            if clock.now >= deadline {
                return nil
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }
}

private final class DirectoryEventCollector: Sendable {
    private let state = Mutex<[String]>([])

    func append(_ path: String) {
        state.withLock { $0.append(path) }
    }

    func popNext(timeout: Duration) async -> String? {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while true {
            if let next = state.withLock({ list -> String? in
                guard !list.isEmpty else { return nil }
                return list.removeFirst()
            }) {
                return next
            }
            if clock.now >= deadline {
                return nil
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }
}

final class EffectExecutorTests: XCTestCase {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("vesper-executor-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
        }
        return dir
    }

    private func startCollector(for stream: AsyncStream<RuntimeEvent>) -> (DirectoryEventCollector, Task<Void, Never>) {
        let collector = DirectoryEventCollector()
        let task = Task {
            for await event in stream {
                if case .directoryChanged(let path) = event {
                    collector.append(path)
                }
            }
        }
        return (collector, task)
    }

    func testFilterFSEventEventsIgnoresDeepDescendantsAndMatchesDirectChildren() {
        let watched = "/var/folders/test/watched"
        let canonical = "/private/var/folders/test/watched"

        let noise = EffectExecutor.filterFSEventEvents(
            paths: [
                "\(canonical)/a/b/c/noise.txt",
                "\(canonical)/a/b",
                "\(canonical)/Library/Caches/app/item.db",
            ],
            flags: [0, 0, 0],
            watchedPath: watched,
            canonicalWatchedPath: canonical
        )
        XCTAssertFalse(noise.isRelevant)
        XCTAssertTrue(noise.changedPaths.isEmpty)
        XCTAssertFalse(noise.requiresFullInvalidation)

        let directChild = EffectExecutor.filterFSEventEvents(
            paths: [
                "\(canonical)/a/b/c/noise.txt",
                "\(canonical)/child.txt",
            ],
            flags: [0, 0],
            watchedPath: watched,
            canonicalWatchedPath: canonical
        )
        XCTAssertTrue(directChild.isRelevant)
        XCTAssertFalse(directChild.requiresFullInvalidation)
        XCTAssertTrue(directChild.changedPaths.contains("\(canonical)/child.txt"))
        XCTAssertTrue(directChild.changedPaths.contains("\(watched)/child.txt"))
        XCTAssertFalse(directChild.changedPaths.contains("\(canonical)/a/b/c/noise.txt"))

        let selfChange = EffectExecutor.filterFSEventEvents(
            paths: ["\(canonical)/"],
            flags: [0],
            watchedPath: watched,
            canonicalWatchedPath: canonical
        )
        XCTAssertTrue(selfChange.isRelevant)
        XCTAssertTrue(selfChange.changedPaths.contains(watched))

        let rootNoise = EffectExecutor.filterFSEventEvents(
            paths: ["/Users/dev/Library/Caches/data.bin"],
            flags: [0],
            watchedPath: "/",
            canonicalWatchedPath: "/"
        )
        XCTAssertFalse(rootNoise.isRelevant)

        let rootDirect = EffectExecutor.filterFSEventEvents(
            paths: ["/Users"],
            flags: [0],
            watchedPath: "/",
            canonicalWatchedPath: "/"
        )
        XCTAssertTrue(rootDirect.isRelevant)
        XCTAssertTrue(rootDirect.changedPaths.contains("/Users"))

        for flag in [
            UInt32(kFSEventStreamEventFlagMustScanSubDirs),
            UInt32(kFSEventStreamEventFlagRootChanged),
            UInt32(kFSEventStreamEventFlagHistoryDone),
            UInt32(kFSEventStreamEventFlagKernelDropped),
        ] {
            let rescan = EffectExecutor.filterFSEventEvents(
                paths: ["\(canonical)/a/b/c/noise.txt"],
                flags: [flag],
                watchedPath: watched,
                canonicalWatchedPath: canonical
            )
            XCTAssertTrue(rescan.isRelevant)
            XCTAssertTrue(rescan.requiresFullInvalidation)
        }
    }

    func testShouldInvalidateSelectedPreviewTargetsOnlyAffectedEntries() {
        let selectedFile = FileEntry(
            name: "photo.png",
            fullPath: "/work/photo.png",
            kind: .file
        )
        let selectedDir = FileEntry(
            name: "subdir",
            fullPath: "/work/subdir",
            kind: .directory
        )

        XCTAssertFalse(
            EffectExecutor.shouldInvalidateSelectedPreview(
                selected: selectedFile,
                changedPaths: ["/work", "/work/other.txt"],
                requiresFullInvalidation: false
            )
        )
        XCTAssertTrue(
            EffectExecutor.shouldInvalidateSelectedPreview(
                selected: selectedFile,
                changedPaths: ["/work", "/work/photo.png"],
                requiresFullInvalidation: false
            )
        )
        XCTAssertTrue(
            EffectExecutor.shouldInvalidateSelectedPreview(
                selected: selectedFile,
                changedPaths: ["/work/other.txt"],
                requiresFullInvalidation: true
            )
        )

        XCTAssertFalse(
            EffectExecutor.shouldInvalidateSelectedPreview(
                selected: selectedDir,
                changedPaths: ["/work", "/work/other.txt", "/work/subdir-2/file.txt"],
                requiresFullInvalidation: false
            )
        )
        XCTAssertTrue(
            EffectExecutor.shouldInvalidateSelectedPreview(
                selected: selectedDir,
                changedPaths: ["/work/subdir"],
                requiresFullInvalidation: false
            )
        )
        XCTAssertTrue(
            EffectExecutor.shouldInvalidateSelectedPreview(
                selected: selectedDir,
                changedPaths: ["/work/subdir/nested.txt"],
                requiresFullInvalidation: false
            )
        )
    }

    func testWatchDirectoryIgnoresDeepNestedWritesAndReportsDirectChildChanges() async throws {
        let root = try makeTempDir()
        let realWatched = root.appendingPathComponent("real-watched", isDirectory: true)
        let deepDir = realWatched
            .appendingPathComponent("a", isDirectory: true)
            .appendingPathComponent("b", isDirectory: true)
            .appendingPathComponent("c", isDirectory: true)
        try FileManager.default.createDirectory(at: deepDir, withIntermediateDirectories: true)

        let symlinkWatched = root.appendingPathComponent("watched-link")
        try FileManager.default.createSymbolicLink(atPath: symlinkWatched.path, withDestinationPath: realWatched.path)
        let watchedPath = ExplorerState.normalizePath(symlinkWatched.path)

        try await Task.sleep(for: .milliseconds(150))

        let (stream, continuation) = AsyncStream<RuntimeEvent>.makeStream(bufferingPolicy: .unbounded)
        let (collector, consumerTask) = startCollector(for: stream)
        let executor = EffectExecutor(
            continuation: continuation,
            capabilities: .standard,
            watchDebounce: .milliseconds(40)
        )
        defer {
            consumerTask.cancel()
            continuation.finish()
        }

        await executor.watchDirectory(watchedPath)
        try await Task.sleep(for: .milliseconds(150))

        let noiseFile = deepDir.appendingPathComponent("noise.txt")
        try Data("nested-1".utf8).write(to: noiseFile)
        try Data("nested-2".utf8).write(to: noiseFile)

        let spurious = await collector.popNext(timeout: .milliseconds(350))
        XCTAssertNil(spurious, "Deep nested write under watched/a/b/c/noise.txt must not trigger directoryChanged")

        let directChild = realWatched.appendingPathComponent("child.txt")
        try Data("v1".utf8).write(to: directChild)
        let createdEvent = await collector.popNext(timeout: .seconds(2))
        XCTAssertEqual(createdEvent, watchedPath)

        try await Task.sleep(for: .milliseconds(100))
        try Data("v2-modified".utf8).write(to: directChild)
        let modifiedEvent = await collector.popNext(timeout: .seconds(2))
        XCTAssertEqual(modifiedEvent, watchedPath)

        try await Task.sleep(for: .milliseconds(100))
        let renamedChild = realWatched.appendingPathComponent("renamed.txt")
        try FileManager.default.moveItem(at: directChild, to: renamedChild)
        let renamedEvent = await collector.popNext(timeout: .seconds(2))
        XCTAssertEqual(renamedEvent, watchedPath)

        await executor.cancelAll()
        consumerTask.cancel()
        continuation.finish()
    }

    func testInvalidatePreviewsForDirectoryChangePreservesUnaffectedSelectedPreview() async throws {
        let root = try makeTempDir()
        let watched = root.resolvingSymlinksInPath()
        let selectedURL = watched.appendingPathComponent("selected.txt")
        let otherURL = watched.appendingPathComponent("other.txt")
        try Data("keep cached".utf8).write(to: selectedURL)
        try Data("other v1".utf8).write(to: otherURL)

        let cache = PreviewCache(maxEntries: 16, maxBytes: 1024 * 1024)
        let pipeline = PreviewPipeline(cache: cache)

        let selectedEntry = FileEntry(name: "selected.txt", fullPath: selectedURL.path, kind: .file, size: 11, modifiedSeconds: 10)
        let otherEntry = FileEntry(name: "other.txt", fullPath: otherURL.path, kind: .file, size: 8, modifiedSeconds: 10)
        let selectedKey = PreviewCacheKey(request: PreviewRequest(entry: selectedEntry))
        let otherKey = PreviewCacheKey(request: PreviewRequest(entry: otherEntry))

        cache.insert(PreviewResult(path: selectedEntry.fullPath, kind: .text, content: .text(lines: ["keep cached"], truncated: false)), for: selectedKey)
        cache.insert(PreviewResult(path: otherEntry.fullPath, kind: .text, content: .text(lines: ["other v1"], truncated: false)), for: otherKey)

        try await Task.sleep(for: .milliseconds(150))

        let (stream, continuation) = AsyncStream<RuntimeEvent>.makeStream(bufferingPolicy: .unbounded)
        let (collector, consumerTask) = startCollector(for: stream)
        let executor = EffectExecutor(
            continuation: continuation,
            capabilities: .standard,
            previewPipeline: pipeline,
            watchDebounce: .milliseconds(40)
        )
        defer {
            consumerTask.cancel()
            continuation.finish()
        }

        await executor.watchDirectory(watched.path)
        try await Task.sleep(for: .milliseconds(150))

        try Data("other v2".utf8).write(to: otherURL)
        let changedPath1 = await collector.popNext(timeout: .seconds(2))
        XCTAssertEqual(changedPath1, watched.path)

        await executor.invalidatePreviewsForDirectoryChange(path: watched.path, selectedEntry: selectedEntry)
        XCTAssertNotNil(cache.get(selectedKey), "Unrelated sibling modification must not invalidate selected preview")
        XCTAssertNil(cache.get(otherKey), "Modified sibling preview should be invalidated")

        try await Task.sleep(for: .milliseconds(100))
        try Data("selected updated".utf8).write(to: selectedURL)
        let changedPath2 = await collector.popNext(timeout: .seconds(2))
        XCTAssertEqual(changedPath2, watched.path)

        await executor.invalidatePreviewsForDirectoryChange(path: watched.path, selectedEntry: selectedEntry)
        XCTAssertNil(cache.get(selectedKey), "Modifying selected file must invalidate its preview")

        await executor.cancelAll()
        consumerTask.cancel()
        continuation.finish()
    }

    func testCopyAndMoveRejectSymlinkSelfDescendantAndPreserveCutClipboardOnNoOp() async throws {
        let root = try makeTempDir()
        let canonicalRoot = root.resolvingSymlinksInPath()
        let srcDir = canonicalRoot.appendingPathComponent("folder", isDirectory: true)
        let insideDir = srcDir.appendingPathComponent("inside", isDirectory: true)
        try FileManager.default.createDirectory(at: insideDir, withIntermediateDirectories: true)

        let itemFile = srcDir.appendingPathComponent("item.txt")
        try Data("payload".utf8).write(to: itemFile)

        let shortcutToInside = canonicalRoot.appendingPathComponent("shortcut-inside")
        try FileManager.default.createSymbolicLink(atPath: shortcutToInside.path, withDestinationPath: insideDir.path)

        let dirAlias = canonicalRoot.appendingPathComponent("folder-alias")
        try FileManager.default.createSymbolicLink(atPath: dirAlias.path, withDestinationPath: srcDir.path)

        let (stream, continuation) = AsyncStream<RuntimeEvent>.makeStream(bufferingPolicy: .unbounded)
        let collector = RuntimeEventCollector()
        let consumerTask = Task {
            for await event in stream {
                collector.append(event)
            }
        }
        let executor = EffectExecutor(
            continuation: continuation,
            capabilities: .standard
        )
        defer {
            consumerTask.cancel()
            continuation.finish()
        }

        let termSize = TerminalSize(rows: 24, cols: 80)

        await executor.execute(
            .copyPaths([srcDir.path], destinationDirectory: shortcutToInside.path),
            terminalSize: termSize,
            previewRect: nil
        )
        let copyAction = await collector.popAction(timeout: .seconds(2))
        XCTAssertEqual(copyAction, .operationFailed(message: "Cannot copy directory into itself"))

        await executor.execute(
            .movePaths([srcDir.path], destinationDirectory: shortcutToInside.path),
            terminalSize: termSize,
            previewRect: nil
        )
        let moveSelfAction = await collector.popAction(timeout: .seconds(2))
        XCTAssertEqual(moveSelfAction, .operationFailed(message: "Cannot move directory into itself"))

        // Moving across a symlink alias pointing to the exact same parent directory must be a no-op that preserves cut clipboard.
        var reducerState = ExplorerState(currentPath: dirAlias.path)
        reducerState.clipboard = ClipboardState(mode: .cut, paths: [itemFile.path])
        let pasteEffects = ExplorerReducer.reduce(state: &reducerState, action: .paste)
        XCTAssertEqual(pasteEffects, [.movePaths([itemFile.path], destinationDirectory: dirAlias.path)])
        XCTAssertEqual(reducerState.clipboard, ClipboardState(mode: .cut, paths: [itemFile.path]))

        await executor.execute(pasteEffects, terminalSize: termSize, previewRect: nil)
        let rawNoOpAction = await collector.popAction(timeout: .seconds(2))
        let noOpAction = try XCTUnwrap(rawNoOpAction)
        _ = ExplorerReducer.reduce(state: &reducerState, action: noOpAction)
        XCTAssertEqual(reducerState.clipboard, ClipboardState(mode: .cut, paths: [itemFile.path]))
        XCTAssertTrue(FileManager.default.fileExists(atPath: itemFile.path))

        await executor.cancelAll()
        consumerTask.cancel()
        continuation.finish()
    }
}
