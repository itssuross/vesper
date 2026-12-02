import Darwin
import Foundation
import VesperFS
import XCTest

final class DirectoryWatcherTests: XCTestCase {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("vesper-watch-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
        }
        return dir.resolvingSymlinksInPath()
    }

    func testWatchVnodeDetectsDirectoryWrite() async throws {
        let root = try makeTempDir()
        let stream = try DirectoryWatcher.watchVnode(path: root.path)

        let received: VnodeEvent? = await withTaskGroup(of: VnodeEvent?.self) { group in
            group.addTask {
                for await event in stream {
                    if event == .write {
                        return event
                    }
                }
                return nil
            }

            group.addTask {
                try? await Task.sleep(for: .milliseconds(25))
                let probe = root.appendingPathComponent("trigger.txt")
                try? Data("vnode".utf8).write(to: probe)
                try? await Task.sleep(for: .seconds(3))
                return nil
            }

            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }

        XCTAssertEqual(received, .write)
    }

    func testWatchVnodeDetectsFileRename() async throws {
        let root = try makeTempDir()
        let original = root.appendingPathComponent("before.txt")
        let renamed = root.appendingPathComponent("after.txt")
        try Data("rename-me".utf8).write(to: original)

        let stream = try DirectoryWatcher.watchVnode(path: original.path)

        let received: VnodeEvent? = await withTaskGroup(of: VnodeEvent?.self) { group in
            group.addTask {
                for await event in stream {
                    if event == .rename {
                        return event
                    }
                }
                return nil
            }

            group.addTask {
                try? await Task.sleep(for: .milliseconds(25))
                try? FileOperations.moveItem(from: original.path, to: renamed.path)
                try? await Task.sleep(for: .seconds(3))
                return nil
            }

            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }

        XCTAssertEqual(received, .rename)
    }

    func testWatchVnodeMissingPathThrowsENOENT() {
        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent("vesper-missing-watch-\(UUID().uuidString)")
            .path

        XCTAssertThrowsError(try DirectoryWatcher.watchVnode(path: missing)) { error in
            XCTAssertEqual(error as? ErrnoError, ErrnoError(ENOENT))
        }
    }

    func testWatchFSEventsDetectsFileCreationWithinBoundedTimeout() async throws {
        let root = try makeTempDir()
        let targetFile = root.appendingPathComponent("fsevent-probe.txt")
        let stream = DirectoryWatcher.watchFSEvents(paths: [root.path], latency: 0.01)

        let matchedPath: String? = await withTaskGroup(of: String?.self) { group in
            group.addTask {
                for await batch in stream {
                    if let hit = batch.paths.first(where: { $0.hasSuffix("fsevent-probe.txt") || $0 == root.path }) {
                        return hit
                    }
                }
                return nil
            }

            group.addTask {
                try? await Task.sleep(for: .milliseconds(50))
                try? Data("fsevents".utf8).write(to: targetFile)
                try? await Task.sleep(for: .seconds(3))
                return nil
            }

            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }

        XCTAssertNotNil(matchedPath)
    }
}
