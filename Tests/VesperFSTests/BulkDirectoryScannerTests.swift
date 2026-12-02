import Darwin
import Foundation
import VesperCore
import VesperFS
import XCTest

final class BulkDirectoryScannerTests: XCTestCase {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("vesper-bulk-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
        }
        return dir.resolvingSymlinksInPath()
    }

    func testScansRegularFilesDirectoriesSymlinksHiddenFlagsPackagesAndPermissions() throws {
        let root = try makeTempDir()

        let regularURL = root.appendingPathComponent("regular.txt")
        let payload = Data("hello getattrlistbulk\n".utf8)
        try payload.write(to: regularURL)
        XCTAssertEqual(chmod(regularURL.path, 0o640), 0)

        let subdirURL = root.appendingPathComponent("subdir", isDirectory: true)
        try FileManager.default.createDirectory(at: subdirURL, withIntermediateDirectories: false)

        let appBundleURL = root.appendingPathComponent("Demo.app", isDirectory: true)
        try FileManager.default.createDirectory(at: appBundleURL, withIntermediateDirectories: false)

        let dotfileURL = root.appendingPathComponent(".envrc")
        try Data("export X=1\n".utf8).write(to: dotfileURL)

        let flaggedHiddenURL = root.appendingPathComponent("secret.dat")
        try Data([0x01, 0x02, 0x03]).write(to: flaggedHiddenURL)
        XCTAssertEqual(chflags(flaggedHiddenURL.path, UInt32(UF_HIDDEN)), 0)

        let symlinkURL = root.appendingPathComponent("link-to-regular")
        try FileManager.default.createSymbolicLink(atPath: symlinkURL.path, withDestinationPath: "regular.txt")

        let entries = try BulkDirectoryScanner.scan(path: root.path)
        let byName = Dictionary(uniqueKeysWithValues: entries.map { ($0.name, $0) })

        XCTAssertNil(byName["."])
        XCTAssertNil(byName[".."])
        XCTAssertEqual(entries.count, 6)

        let regular = try XCTUnwrap(byName["regular.txt"])
        XCTAssertEqual(regular.kind, .file)
        XCTAssertEqual(regular.size, Int64(payload.count))
        XCTAssertEqual(regular.permissions, 0o640)
        XCTAssertFalse(regular.isHidden)
        XCTAssertFalse(regular.isSymlink)
        XCTAssertFalse(regular.isPackage)
        XCTAssertNil(regular.symlinkTarget)
        XCTAssertEqual(regular.fullPath, regularURL.path)
        XCTAssertGreaterThan(regular.modifiedSeconds, 0)

        let subdir = try XCTUnwrap(byName["subdir"])
        XCTAssertEqual(subdir.kind, .directory)
        XCTAssertFalse(subdir.isPackage)
        XCTAssertTrue(subdir.isNavigableDirectory)
        XCTAssertFalse(subdir.isHidden)

        let appBundle = try XCTUnwrap(byName["Demo.app"])
        XCTAssertEqual(appBundle.kind, .directory)
        XCTAssertTrue(appBundle.isPackage)
        XCTAssertFalse(appBundle.isNavigableDirectory)

        let dotfile = try XCTUnwrap(byName[".envrc"])
        XCTAssertEqual(dotfile.kind, .file)
        XCTAssertTrue(dotfile.isHidden)

        let flagged = try XCTUnwrap(byName["secret.dat"])
        XCTAssertEqual(flagged.kind, .file)
        XCTAssertTrue(flagged.isHidden)
        XCTAssertEqual(flagged.size, 3)

        let symlink = try XCTUnwrap(byName["link-to-regular"])
        XCTAssertEqual(symlink.kind, .symlink)
        XCTAssertTrue(symlink.isSymlink)
        XCTAssertEqual(symlink.symlinkTarget, "regular.txt")
    }

    func testMultiBatchScanningWithSmallBuffer() throws {
        let root = try makeTempDir()
        let totalFiles = 120
        for i in 0..<totalFiles {
            let fileURL = root.appendingPathComponent(String(format: "entry-%03d-long-filename.txt", i))
            try Data("x".utf8).write(to: fileURL)
        }

        let scanner = BulkDirectoryScanner(bufferSize: 4096)
        let entries = try scanner.scan(path: root.path)
        XCTAssertEqual(entries.count, totalFiles)
    }

    func testMissingPathThrowsENOENT() {
        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent("vesper-nonexistent-\(UUID().uuidString)")
            .path

        XCTAssertThrowsError(try BulkDirectoryScanner.scan(path: missing)) { error in
            XCTAssertEqual(error as? ErrnoError, ErrnoError(ENOENT))
        }
    }
}
