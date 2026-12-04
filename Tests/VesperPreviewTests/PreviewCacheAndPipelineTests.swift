import CoreGraphics
import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
import VesperCore
import VesperFS
import VesperPreview

final class PreviewCacheAndPipelineTests: XCTestCase {
    private static let pngSignature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]

    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("vesper-pipeline-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    func testCacheHitMissAndStatKeyInvalidation() {
        let cache = PreviewCache(maxEntries: 8, maxBytes: 1024 * 1024)
        let keyV1 = PreviewCacheKey(
            path: "/tmp/file.txt",
            size: 100,
            modifiedSeconds: 1_700_000_000,
            modifiedNanoseconds: 0,
            maxPixelWidth: 0,
            maxPixelHeight: 0,
            allowGraphics: true
        )
        let resultV1 = PreviewResult(path: keyV1.path, kind: .text, content: .text(lines: ["v1"], truncated: false))

        XCTAssertNil(cache.get(keyV1))
        cache.insert(resultV1, for: keyV1)
        XCTAssertEqual(cache.get(keyV1), resultV1)

        let keyModifiedTime = PreviewCacheKey(
            path: keyV1.path,
            size: 100,
            modifiedSeconds: 1_700_000_001,
            modifiedNanoseconds: 0,
            maxPixelWidth: 0,
            maxPixelHeight: 0,
            allowGraphics: true
        )
        XCTAssertNil(cache.get(keyModifiedTime))

        let keyModifiedSize = PreviewCacheKey(
            path: keyV1.path,
            size: 101,
            modifiedSeconds: 1_700_000_000,
            modifiedNanoseconds: 0,
            maxPixelWidth: 0,
            maxPixelHeight: 0,
            allowGraphics: true
        )
        XCTAssertNil(cache.get(keyModifiedSize))
    }

    func testCacheLRUCountEvictionRespectsRecency() {
        let cache = PreviewCache(maxEntries: 2, maxBytes: 1024 * 1024)
        let keyA = makeKey(path: "/tmp/a.txt")
        let keyB = makeKey(path: "/tmp/b.txt")
        let keyC = makeKey(path: "/tmp/c.txt")

        let resA = PreviewResult(path: keyA.path, kind: .text, content: .text(lines: ["a"], truncated: false))
        let resB = PreviewResult(path: keyB.path, kind: .text, content: .text(lines: ["b"], truncated: false))
        let resC = PreviewResult(path: keyC.path, kind: .text, content: .text(lines: ["c"], truncated: false))

        cache.insert(resA, for: keyA)
        cache.insert(resB, for: keyB)
        XCTAssertEqual(cache.get(keyA), resA)

        cache.insert(resC, for: keyC)
        XCTAssertEqual(cache.stats.count, 2)
        XCTAssertEqual(cache.get(keyA), resA)
        XCTAssertNil(cache.get(keyB))
        XCTAssertEqual(cache.get(keyC), resC)
    }

    func testCacheByteBudgetEvictionAndInvalidatePath() {
        let cache = PreviewCache(maxEntries: 10, maxBytes: 1200)
        let payload = [UInt8](repeating: 0xAA, count: 500)
        let meta = PreviewMetadata(typeIdentifier: "public.png", typeDescription: "PNG", byteSize: 500, permissions: 0o644)
        let image = PreviewImage(pngBytes: payload, pixelWidth: 10, pixelHeight: 10)

        let key1 = makeKey(path: "/tmp/one.png", width: 100, height: 100)
        let key2 = makeKey(path: "/tmp/two.png", width: 100, height: 100)
        let key3 = makeKey(path: "/tmp/one.png", width: 200, height: 200)

        cache.insert(PreviewResult(path: key1.path, kind: .image, content: .image(image, metadata: meta)), for: key1)
        XCTAssertEqual(cache.stats.count, 1)
        XCTAssertLessThanOrEqual(cache.stats.bytes, 1200)

        cache.insert(PreviewResult(path: key2.path, kind: .image, content: .image(image, metadata: meta)), for: key2)
        XCTAssertLessThanOrEqual(cache.stats.bytes, 1200)
        XCTAssertNil(cache.get(key1))
        XCTAssertNotNil(cache.get(key2))

        cache.removeAll()
        XCTAssertEqual(cache.stats.count, 0)
        XCTAssertEqual(cache.stats.bytes, 0)

        let smallCache = PreviewCache(maxEntries: 10, maxBytes: 1024 * 1024)
        let textRes = PreviewResult(path: key1.path, kind: .text, content: .text(lines: ["ok"], truncated: false))
        let otherRes = PreviewResult(path: key2.path, kind: .text, content: .text(lines: ["keep"], truncated: false))
        smallCache.insert(textRes, for: key1)
        smallCache.insert(textRes, for: key3)
        smallCache.insert(otherRes, for: key2)

        smallCache.invalidate(path: key1.path)
        XCTAssertNil(smallCache.get(key1))
        XCTAssertNil(smallCache.get(key3))
        XCTAssertEqual(smallCache.get(key2), otherRes)
    }

    func testPipelineRoutesDirectoryTextBinaryImageSpecialAndMissing() async throws {
        let pipeline = PreviewPipeline()

        let subDir = tempDir.appendingPathComponent("folder", isDirectory: true)
        try FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)
        try Data("b".utf8).write(to: subDir.appendingPathComponent("zeta.txt"))
        try Data("a".utf8).write(to: subDir.appendingPathComponent("alpha.txt"))
        try Data("h".utf8).write(to: subDir.appendingPathComponent(".hidden"))

        let dirEntry = FileEntry(name: "folder", fullPath: subDir.path, kind: .directory)
        let dirResult = await pipeline.load(PreviewRequest(entry: dirEntry))
        XCTAssertEqual(dirResult.kind, .directory)
        guard case .directory(let entries, let totalCount) = dirResult.content else {
            return XCTFail("Expected directory preview")
        }
        XCTAssertEqual(totalCount, 2)
        XCTAssertEqual(entries.map(\.name), ["alpha.txt", "zeta.txt"])

        let textURL = tempDir.appendingPathComponent("notes.txt")
        try Data("hello\nworld\n".utf8).write(to: textURL)
        let textEntry = FileEntry(name: "notes.txt", fullPath: textURL.path, kind: .file, size: 12, modifiedSeconds: 10)
        let textResult = await pipeline.load(PreviewRequest(entry: textEntry))
        XCTAssertEqual(textResult.kind, .text)
        XCTAssertEqual(textResult.content, .text(lines: ["hello", "world"], truncated: false))

        let binURL = tempDir.appendingPathComponent("data.dat")
        try Data([0x00, 0x01, 0x41, 0x42]).write(to: binURL)
        let binEntry = FileEntry(name: "data.dat", fullPath: binURL.path, kind: .file, size: 4, modifiedSeconds: 10)
        let binResult = await pipeline.load(PreviewRequest(entry: binEntry))
        XCTAssertEqual(binResult.kind, .binary)
        guard case .hex(let hexLines, let totalBytes, let truncated) = binResult.content else {
            return XCTFail("Expected hex preview")
        }
        XCTAssertEqual(totalBytes, 4)
        XCTAssertFalse(truncated)
        XCTAssertEqual(hexLines.count, 1)

        let zipEntry = FileEntry(
            name: "bundle.zip",
            fullPath: tempDir.appendingPathComponent("bundle.zip").path,
            kind: .file,
            size: 512,
            modifiedSeconds: 10
        )
        let zipResult = await pipeline.load(PreviewRequest(entry: zipEntry))
        XCTAssertEqual(zipResult.kind, .archive)
        guard case .metadataOnly = zipResult.content else {
            return XCTFail("Expected metadataOnly for archive")
        }

        let pngURL = tempDir.appendingPathComponent("pic.png")
        try createTestPNG(at: pngURL, width: 64, height: 64)
        let pngEntry = FileEntry(name: "pic.png", fullPath: pngURL.path, kind: .file, size: 256, modifiedSeconds: 10)

        let graphicsResult = await pipeline.load(
            PreviewRequest(entry: pngEntry, maxPixelWidth: 48, maxPixelHeight: 48, allowGraphics: true)
        )
        XCTAssertEqual(graphicsResult.kind, .image)
        guard case .image(let previewImage, let metadata) = graphicsResult.content else {
            return XCTFail("Expected image preview")
        }
        XCTAssertEqual(Array(previewImage.pngBytes.prefix(8)), Self.pngSignature)
        XCTAssertLessThanOrEqual(previewImage.pixelWidth, 48)
        XCTAssertEqual(metadata.typeIdentifier, UTType.png.identifier)

        let noGraphicsResult = await pipeline.load(
            PreviewRequest(entry: pngEntry, maxPixelWidth: 48, maxPixelHeight: 48, allowGraphics: false)
        )
        XCTAssertEqual(noGraphicsResult.kind, .image)
        guard case .metadataOnly(let metaOnly) = noGraphicsResult.content else {
            return XCTFail("Expected metadataOnly when allowGraphics is false")
        }
        XCTAssertEqual(metaOnly.typeIdentifier, UTType.png.identifier)

        let fifoEntry = FileEntry(name: "fake.fifo", fullPath: tempDir.appendingPathComponent("fake.fifo").path, kind: .fifo)
        let fifoResult = await pipeline.load(PreviewRequest(entry: fifoEntry))
        XCTAssertEqual(fifoResult.kind, .binary)
        guard case .metadataOnly(let fifoMeta) = fifoResult.content else {
            return XCTFail("Expected metadataOnly for FIFO")
        }
        XCTAssertEqual(fifoMeta.typeIdentifier, "public.fifo")

        let missingEntry = FileEntry(
            name: "missing.txt",
            fullPath: tempDir.appendingPathComponent("missing.txt").path,
            kind: .file
        )
        let missingResult = await pipeline.load(PreviewRequest(entry: missingEntry))
        guard case .error(let message) = missingResult.content else {
            return XCTFail("Expected error for missing file")
        }
        XCTAssertFalse(message.isEmpty)
    }

    func testPipelinePreviewsDirectoryFileSpecialBrokenAndLoopSymlinks() async throws {
        let pipeline = PreviewPipeline()

        let realDir = tempDir.appendingPathComponent("target-dir", isDirectory: true)
        try FileManager.default.createDirectory(at: realDir, withIntermediateDirectories: true)
        try Data("inside".utf8).write(to: realDir.appendingPathComponent("child.txt"))

        let dirLink = tempDir.appendingPathComponent("dir-link")
        try FileManager.default.createSymbolicLink(atPath: dirLink.path, withDestinationPath: "target-dir")

        let realFile = tempDir.appendingPathComponent("target.txt")
        try Data("line1\nline2\n".utf8).write(to: realFile)
        let fileLink = tempDir.appendingPathComponent("file-link")
        try FileManager.default.createSymbolicLink(atPath: fileLink.path, withDestinationPath: "target.txt")

        let fifoURL = tempDir.appendingPathComponent("pipe.fifo")
        XCTAssertEqual(mkfifo(fifoURL.path, 0o600), 0)
        let fifoLink = tempDir.appendingPathComponent("fifo-link")
        try FileManager.default.createSymbolicLink(atPath: fifoLink.path, withDestinationPath: "pipe.fifo")

        let brokenLink = tempDir.appendingPathComponent("broken-link")
        try FileManager.default.createSymbolicLink(atPath: brokenLink.path, withDestinationPath: "missing-target")

        let loopA = tempDir.appendingPathComponent("loop-a")
        let loopB = tempDir.appendingPathComponent("loop-b")
        try FileManager.default.createSymbolicLink(atPath: loopA.path, withDestinationPath: "loop-b")
        try FileManager.default.createSymbolicLink(atPath: loopB.path, withDestinationPath: "loop-a")

        let scanned = try BulkDirectoryScanner.scan(path: tempDir.path)
        let byName = Dictionary(uniqueKeysWithValues: scanned.map { ($0.name, $0) })

        let dirLinkEntry = try XCTUnwrap(byName["dir-link"])
        let dirLinkResult = await pipeline.load(PreviewRequest(entry: dirLinkEntry))
        XCTAssertEqual(dirLinkResult.kind, .directory)
        guard case .directory(let dirEntries, let totalCount) = dirLinkResult.content else {
            return XCTFail("Expected directory preview for directory symlink, got \(dirLinkResult.content)")
        }
        XCTAssertEqual(totalCount, 1)
        XCTAssertEqual(dirEntries.map(\.name), ["child.txt"])

        // Also verify fallback stat guard when FileEntry was constructed without symlinkTargetKind.
        let unhintedDirLink = FileEntry(
            name: "dir-link",
            fullPath: dirLink.path,
            kind: .symlink,
            isSymlink: true,
            symlinkTarget: "target-dir"
        )
        let unhintedResult = await PreviewPipeline().load(PreviewRequest(entry: unhintedDirLink))
        XCTAssertEqual(unhintedResult.kind, .directory)
        guard case .directory(let fallbackEntries, _) = unhintedResult.content else {
            return XCTFail("Expected directory preview for unhinted directory symlink")
        }
        XCTAssertEqual(fallbackEntries.map(\.name), ["child.txt"])

        let fileLinkEntry = try XCTUnwrap(byName["file-link"])
        let fileLinkResult = await pipeline.load(PreviewRequest(entry: fileLinkEntry))
        XCTAssertEqual(fileLinkResult.kind, .text)
        XCTAssertEqual(fileLinkResult.content, .text(lines: ["line1", "line2"], truncated: false))

        let fifoLinkEntry = try XCTUnwrap(byName["fifo-link"])
        let fifoLinkResult = await pipeline.load(PreviewRequest(entry: fifoLinkEntry))
        XCTAssertEqual(fifoLinkResult.kind, .binary)
        guard case .metadataOnly(let fifoMeta) = fifoLinkResult.content else {
            return XCTFail("Expected metadataOnly for FIFO symlink, got \(fifoLinkResult.content)")
        }
        XCTAssertEqual(fifoMeta.typeIdentifier, "public.fifo")
        XCTAssertEqual(fifoMeta.symlinkTarget, "pipe.fifo")

        let brokenEntry = try XCTUnwrap(byName["broken-link"])
        let brokenResult = await pipeline.load(PreviewRequest(entry: brokenEntry))
        guard case .metadataOnly(let brokenMeta) = brokenResult.content else {
            return XCTFail("Expected metadataOnly for dangling symlink, got \(brokenResult.content)")
        }
        XCTAssertEqual(brokenMeta.symlinkTarget, "missing-target")
        XCTAssertTrue(brokenMeta.typeDescription.localizedCaseInsensitiveContains("broken"))

        let loopEntry = try XCTUnwrap(byName["loop-a"])
        let loopResult = await pipeline.load(PreviewRequest(entry: loopEntry))
        guard case .metadataOnly(let loopMeta) = loopResult.content else {
            return XCTFail("Expected metadataOnly for symlink loop, got \(loopResult.content)")
        }
        XCTAssertEqual(loopMeta.symlinkTarget, "loop-b")
        XCTAssertTrue(loopMeta.typeDescription.localizedCaseInsensitiveContains("loop"))
    }

    func testCacheKeyDistinguishesTextLineAndByteBudgets() async throws {
        let cache = PreviewCache(maxEntries: 16, maxBytes: 1024 * 1024)
        let pipeline = PreviewPipeline(cache: cache)

        let textURL = tempDir.appendingPathComponent("long.txt")
        let body = (1...60).map { "line-\($0)" }.joined(separator: "\n") + "\n"
        try Data(body.utf8).write(to: textURL)

        let entry = FileEntry(
            name: "long.txt",
            fullPath: textURL.path,
            kind: .file,
            size: Int64(body.utf8.count),
            modifiedSeconds: 100,
            modifiedNanoseconds: 0
        )

        let shortKey = PreviewCacheKey(request: PreviewRequest(entry: entry, maxTextLines: 40, maxTextBytes: 65_536))
        let tallKey = PreviewCacheKey(request: PreviewRequest(entry: entry, maxTextLines: 80, maxTextBytes: 65_536))
        let smallByteKey = PreviewCacheKey(request: PreviewRequest(entry: entry, maxTextLines: 80, maxTextBytes: 64))
        XCTAssertNotEqual(shortKey, tallKey)
        XCTAssertNotEqual(tallKey, smallByteKey)

        let shortResult = await pipeline.load(PreviewRequest(entry: entry, maxTextLines: 40))
        guard case .text(let shortLines, let shortTruncated) = shortResult.content else {
            return XCTFail("Expected truncated text preview")
        }
        XCTAssertEqual(shortLines.count, 40)
        XCTAssertTrue(shortTruncated)

        let tallResult = await pipeline.load(PreviewRequest(entry: entry, maxTextLines: 80))
        guard case .text(let tallLines, let tallTruncated) = tallResult.content else {
            return XCTFail("Expected full text preview after line budget increase")
        }
        XCTAssertEqual(tallLines.count, 60)
        XCTAssertFalse(tallTruncated)
    }

    func testDirectoryPreviewHonorsShowHiddenAndSortOptionsAndCacheKeys() async throws {
        let subDir = tempDir.appendingPathComponent("synced", isDirectory: true)
        let nestedDir = subDir.appendingPathComponent("nested", isDirectory: true)
        try FileManager.default.createDirectory(at: nestedDir, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: subDir.appendingPathComponent(".hidden"))
        try Data(repeating: 0x61, count: 10).write(to: subDir.appendingPathComponent("small.txt"))
        try Data(repeating: 0x62, count: 100).write(to: subDir.appendingPathComponent("big.txt"))

        let dirEntry = FileEntry(name: "synced", fullPath: subDir.path, kind: .directory)
        let pipeline = PreviewPipeline()

        let defaultHiddenFalse = await pipeline.load(
            PreviewRequest(entry: dirEntry, showHidden: false, sortOptions: .default)
        )
        guard case .directory(let hiddenFalseEntries, let hiddenFalseCount) = defaultHiddenFalse.content else {
            return XCTFail("Expected directory preview")
        }
        XCTAssertEqual(hiddenFalseCount, 3)
        XCTAssertEqual(hiddenFalseEntries.map(\.name), ["nested", "big.txt", "small.txt"])

        let hiddenTrue = await pipeline.load(
            PreviewRequest(entry: dirEntry, showHidden: true, sortOptions: .default)
        )
        guard case .directory(let hiddenTrueEntries, let hiddenTrueCount) = hiddenTrue.content else {
            return XCTFail("Expected directory preview with hidden entries")
        }
        XCTAssertEqual(hiddenTrueCount, 4)
        XCTAssertEqual(hiddenTrueEntries.map(\.name), ["nested", ".hidden", "big.txt", "small.txt"])

        let sizeDesc = await pipeline.load(
            PreviewRequest(
                entry: dirEntry,
                showHidden: true,
                sortOptions: SortOptions(key: .size, ascending: false, directoriesFirst: true)
            )
        )
        guard case .directory(let sizeDescEntries, _) = sizeDesc.content else {
            return XCTFail("Expected size-descending directory preview")
        }
        XCTAssertEqual(sizeDescEntries.map(\.name), ["nested", "big.txt", "small.txt", ".hidden"])

        let sizeAsc = await pipeline.load(
            PreviewRequest(
                entry: dirEntry,
                showHidden: true,
                sortOptions: SortOptions(key: .size, ascending: true, directoriesFirst: true)
            )
        )
        guard case .directory(let sizeAscEntries, _) = sizeAsc.content else {
            return XCTFail("Expected size-ascending directory preview")
        }
        XCTAssertEqual(sizeAscEntries.map(\.name), ["nested", ".hidden", "small.txt", "big.txt"])
    }

    private func makeKey(path: String, width: Int = 0, height: Int = 0) -> PreviewCacheKey {
        PreviewCacheKey(
            path: path,
            size: 10,
            modifiedSeconds: 1_700_000_000,
            modifiedNanoseconds: 0,
            maxPixelWidth: width,
            maxPixelHeight: height,
            allowGraphics: true
        )
    }

    private func createTestPNG(at url: URL, width: Int, height: Int) throws {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            throw ThumbnailError.encodingFailed
        }
        context.setFillColor(red: 0.8, green: 0.25, blue: 0.2, alpha: 1.0)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))

        guard let cgImage = context.makeImage(),
              let destination = CGImageDestinationCreateWithURL(
                  url as CFURL,
                  UTType.png.identifier as CFString,
                  1,
                  nil
              )
        else {
            throw ThumbnailError.encodingFailed
        }
        CGImageDestinationAddImage(destination, cgImage, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw ThumbnailError.encodingFailed
        }
    }
}
