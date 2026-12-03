import Darwin
import Foundation
import VesperFS
import XCTest

final class FileOperationsTests: XCTestCase {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("vesper-ops-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
        }
        return dir.resolvingSymlinksInPath()
    }

    func testAPFSCloneCopyPreservesBytesAndExtendedAttributes() throws {
        let root = try makeTempDir()
        let capabilities = try VolumeInspector.capabilities(for: root)
        try XCTSkipUnless(capabilities.supportsCloning, "Temporary volume does not support APFS cloning")

        let src = root.appendingPathComponent("source.bin")
        let dst = root.appendingPathComponent("cloned.bin")
        let payload = Data((0..<4096).map { UInt8($0 & 0xFF) })
        try payload.write(to: src)

        let attrName = "com.vesper.test.tag"
        let attrValue = Array("apfs-cow-preserved".utf8)
        let setRC = attrValue.withUnsafeBytes { raw in
            setxattr(src.path, attrName, raw.baseAddress, raw.count, 0, XATTR_NOFOLLOW)
        }
        XCTAssertEqual(setRC, 0)

        try FileOperations.copyItem(from: src.path, to: dst.path)

        let copiedData = try Data(contentsOf: dst)
        XCTAssertEqual(copiedData, payload)

        var readBuf = [UInt8](repeating: 0, count: 64)
        let readLen = getxattr(dst.path, attrName, &readBuf, readBuf.count, 0, XATTR_NOFOLLOW)
        XCTAssertEqual(readLen, attrValue.count)
        XCTAssertEqual(Array(readBuf.prefix(readLen)), attrValue)

        XCTAssertThrowsError(try FileOperations.copyItem(from: src.path, to: dst.path)) { error in
            XCTAssertEqual(error as? ErrnoError, ErrnoError(EEXIST))
        }
    }

    func testRecursiveDirectoryCopyPreservesTreeAndSymlinks() throws {
        let root = try makeTempDir()
        let srcDir = root.appendingPathComponent("tree", isDirectory: true)
        let nestedDir = srcDir.appendingPathComponent("nested", isDirectory: true)
        try FileManager.default.createDirectory(at: nestedDir, withIntermediateDirectories: true)

        let leafFile = nestedDir.appendingPathComponent("leaf.txt")
        let leafPayload = Data("recursive copy payload".utf8)
        try leafPayload.write(to: leafFile)

        let symlinkPath = srcDir.appendingPathComponent("leaf-link").path
        try FileManager.default.createSymbolicLink(atPath: symlinkPath, withDestinationPath: "nested/leaf.txt")

        let dstDir = root.appendingPathComponent("tree-copy", isDirectory: true)
        try FileOperations.copyItem(from: srcDir.path, to: dstDir.path)

        let copiedLeaf = dstDir.appendingPathComponent("nested/leaf.txt")
        XCTAssertEqual(try Data(contentsOf: copiedLeaf), leafPayload)

        let copiedLink = dstDir.appendingPathComponent("leaf-link")
        var linkStat = stat()
        XCTAssertEqual(lstat(copiedLink.path, &linkStat), 0)
        XCTAssertEqual(linkStat.st_mode & S_IFMT, S_IFLNK)
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: copiedLink.path), "nested/leaf.txt")
    }

    func testAtomicMoveItemAndCreateDirectory() throws {
        let root = try makeTempDir()
        let createdDir = root.appendingPathComponent("created", isDirectory: true)
        try FileOperations.createDirectory(at: createdDir.path)

        let src = root.appendingPathComponent("origin.txt")
        let payload = Data("atomic rename".utf8)
        try payload.write(to: src)

        let dst = createdDir.appendingPathComponent("moved.txt")
        try FileOperations.moveItem(from: src.path, to: dst.path)

        XCTAssertFalse(FileManager.default.fileExists(atPath: src.path))
        XCTAssertEqual(try Data(contentsOf: dst), payload)
    }

    func testMoveItemRejectsExistingDestinationWithEEXISTAndPreservesBothFiles() throws {
        let root = try makeTempDir()
        let src = root.appendingPathComponent("source.txt")
        let dst = root.appendingPathComponent("existing.txt")
        let srcPayload = Data("source-contents".utf8)
        let dstPayload = Data("existing-contents".utf8)
        try srcPayload.write(to: src)
        try dstPayload.write(to: dst)

        XCTAssertThrowsError(try FileOperations.moveItem(from: src.path, to: dst.path)) { error in
            XCTAssertEqual(error as? ErrnoError, ErrnoError(EEXIST))
        }

        XCTAssertEqual(try Data(contentsOf: src), srcPayload)
        XCTAssertEqual(try Data(contentsOf: dst), dstPayload)
    }

    func testCopyAndMoveRejectSymlinkIndirectedSelfDescendantDestination() throws {
        let rawDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("vesper-self-guard-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: rawDir, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: rawDir)
        }

        let canonicalRoot = rawDir.resolvingSymlinksInPath()
        let srcDir = canonicalRoot.appendingPathComponent("parent", isDirectory: true)
        let insideDir = srcDir.appendingPathComponent("inside", isDirectory: true)
        try FileManager.default.createDirectory(at: insideDir, withIntermediateDirectories: true)
        try Data("keep".utf8).write(to: srcDir.appendingPathComponent("file.txt"))

        let symlinkToInside = canonicalRoot.appendingPathComponent("shortcut")
        try FileManager.default.createSymbolicLink(atPath: symlinkToInside.path, withDestinationPath: insideDir.path)

        XCTAssertTrue(FileOperations.isSameOrDescendant(child: symlinkToInside.path, ancestor: srcDir.path))
        let uncanonicalSrc = rawDir.appendingPathComponent("parent").path
        XCTAssertTrue(FileOperations.isSameOrDescendant(child: insideDir.path, ancestor: uncanonicalSrc))

        let copyDst = symlinkToInside.appendingPathComponent("parent-copy")
        XCTAssertThrowsError(try FileOperations.copyItem(from: srcDir.path, to: copyDst.path)) { error in
            XCTAssertEqual(error as? ErrnoError, ErrnoError(EINVAL))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: copyDst.path))

        let moveDst = symlinkToInside.appendingPathComponent("parent-moved")
        XCTAssertThrowsError(try FileOperations.moveItem(from: srcDir.path, to: moveDst.path)) { error in
            XCTAssertEqual(error as? ErrnoError, ErrnoError(EINVAL))
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: srcDir.appendingPathComponent("file.txt").path))

        // Copying a symlink entry itself into its target directory is non-recursive and allowed.
        let linkCopyDst = insideDir.appendingPathComponent("shortcut-copy")
        try FileOperations.copyItem(from: symlinkToInside.path, to: linkCopyDst.path)
        var linkStat = stat()
        XCTAssertEqual(lstat(linkCopyDst.path, &linkStat), 0)
        XCTAssertEqual(linkStat.st_mode & S_IFMT, S_IFLNK)
    }

    func testUniqueDestinationPathIncrementsOnCollision() throws {
        let root = try makeTempDir()

        let first = FileOperations.uniqueDestinationPath(forFileName: "report.pdf", inDirectory: root.path)
        XCTAssertEqual(first, root.appendingPathComponent("report.pdf").path)
        try Data("v1".utf8).write(to: URL(fileURLWithPath: first))

        let second = FileOperations.uniqueDestinationPath(forFileName: "report.pdf", inDirectory: root.path)
        XCTAssertEqual(second, root.appendingPathComponent("report 2.pdf").path)
        try Data("v2".utf8).write(to: URL(fileURLWithPath: second))

        let third = FileOperations.uniqueDestinationPath(forFileName: "report.pdf", inDirectory: root.path)
        XCTAssertEqual(third, root.appendingPathComponent("report 3.pdf").path)

        let dotFirst = FileOperations.uniqueDestinationPath(forFileName: ".gitignore", inDirectory: root.path)
        try Data("a".utf8).write(to: URL(fileURLWithPath: dotFirst))
        let dotSecond = FileOperations.uniqueDestinationPath(forFileName: ".gitignore", inDirectory: root.path)
        XCTAssertEqual(dotSecond, root.appendingPathComponent(".gitignore 2").path)
    }

    func testTrashItemMovesFileToTrashAndCleansUp() throws {
        let root = try makeTempDir()
        let victim = root.appendingPathComponent("vesper-trash-test-\(UUID().uuidString).txt")
        try Data("temporary trash test".utf8).write(to: victim)

        let trashedURL = try FileOperations.trashItem(at: victim.path)
        if let trashedURL {
            addTeardownBlock {
                try? FileManager.default.removeItem(at: trashedURL)
            }
            XCTAssertTrue(FileManager.default.fileExists(atPath: trashedURL.path))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: victim.path))
    }

    func testVolumeInspectorResolveAliasIgnoresRegularFilesAndSymlinks() throws {
        let root = try makeTempDir()
        let file = root.appendingPathComponent("plain.txt")
        try Data("hi".utf8).write(to: file)

        let link = root.appendingPathComponent("plain-link")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: file.path)

        XCTAssertNil(try VolumeInspector.resolveAlias(at: file))
        XCTAssertNil(try VolumeInspector.resolveAlias(at: link))

        let caps = try VolumeInspector.capabilities(for: root)
        XCTAssertTrue(caps.isLocal)
        XCTAssertFalse(caps.isReadOnly)
    }
}
