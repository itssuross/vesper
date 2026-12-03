import Darwin
import Foundation
import XCTest
import VesperFS
import VesperPreview

final class TextAndHexReaderTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("vesper-text-hex-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    func testEmptyFileReturnsEmpty() throws {
        let fileURL = tempDir.appendingPathComponent("empty.txt")
        FileManager.default.createFile(atPath: fileURL.path, contents: Data())

        let (kind, content) = try TextAndHexReader.read(path: fileURL.path, maxBytes: 4096, maxLines: 50)
        XCTAssertEqual(kind, .empty)
        XCTAssertEqual(content, .empty)
    }

    func testUTF8TextNormalizationTabExpansionAndTruncation() throws {
        let fileURL = tempDir.appendingPathComponent("sample.txt")
        let text = "line1\tcol2\r\nline2 café\rline3\nline4\n"
        try Data(text.utf8).write(to: fileURL)

        let (kind, content) = try TextAndHexReader.read(path: fileURL.path, maxBytes: 4096, maxLines: 2)
        XCTAssertEqual(kind, .text)
        XCTAssertEqual(content, .text(lines: ["line1    col2", "line2 café"], truncated: true))

        let (byteKind, byteContent) = try TextAndHexReader.read(path: fileURL.path, maxBytes: 10, maxLines: 50)
        XCTAssertEqual(byteKind, .text)
        guard case .text(let byteLines, let byteTruncated) = byteContent else {
            return XCTFail("Expected text content")
        }
        XCTAssertTrue(byteTruncated)
        XCTAssertEqual(byteLines, ["line1    col2"])
    }

    func testStripsANSICSIAndOSCEscapesAndControlCharacters() throws {
        let fileURL = tempDir.appendingPathComponent("ansi.log")
        let payload = "\u{1B}[31;1mERROR\u{1B}[0m: \u{1B}]0;Window Title\u{07}safe\u{1B}]8;;https://example.com\u{1B}\\link\u{1B}]8;;\u{1B}\\\n\u{1B}_Ga=T,f=100;AAAA\u{1B}\\clean\u{07}\u{7F}text\n"
        try Data(payload.utf8).write(to: fileURL)

        let (kind, content) = try TextAndHexReader.read(path: fileURL.path, maxBytes: 4096, maxLines: 50)
        XCTAssertEqual(kind, .text)
        guard case .text(let lines, let truncated) = content else {
            return XCTFail("Expected text content")
        }
        XCTAssertFalse(truncated)
        XCTAssertEqual(lines, ["ERROR: safelink", "cleantext"])
        for line in lines {
            XCTAssertFalse(line.contains("\u{1B}"), "Escape byte must never survive sanitization")
            XCTAssertFalse(line.contains("\u{07}"))
            XCTAssertFalse(line.contains("\u{7F}"))
        }
    }

    func testNULByteTriggersCanonicalHexOutput() throws {
        let fileURL = tempDir.appendingPathComponent("blob.bin")
        let bytes: [UInt8] = Array("Hello World\n".utf8) + [0x00, 0x01, 0x02, 0x03, 0xDE, 0xAD, 0xBE, 0xEF]
        try Data(bytes).write(to: fileURL)

        let (kind, content) = try TextAndHexReader.read(path: fileURL.path, maxBytes: 4096, maxLines: 10)
        XCTAssertEqual(kind, .binary)
        guard case .hex(let lines, let totalBytes, let truncated) = content else {
            return XCTFail("Expected hex content")
        }
        XCTAssertEqual(totalBytes, Int64(bytes.count))
        XCTAssertFalse(truncated)
        XCTAssertEqual(lines.count, 2)
        XCTAssertEqual(
            lines[0],
            "00000000  48 65 6c 6c 6f 20 57 6f  72 6c 64 0a 00 01 02 03  |Hello World.....|"
        )
        XCTAssertEqual(
            lines[1],
            "00000010  de ad be ef                                       |....|"
        )

        let (_, cappedContent) = try TextAndHexReader.read(path: fileURL.path, maxBytes: 4096, maxLines: 1)
        guard case .hex(let cappedLines, _, let cappedTruncated) = cappedContent else {
            return XCTFail("Expected hex content")
        }
        XCTAssertEqual(cappedLines.count, 1)
        XCTAssertTrue(cappedTruncated)
    }

    func testFIFOFailsCleanlyWithoutBlocking() throws {
        let fifoPath = tempDir.appendingPathComponent("pipe.fifo").path
        let rc = fifoPath.withCString { mkfifo($0, 0o600) }
        XCTAssertEqual(rc, 0)

        XCTAssertThrowsError(try TextAndHexReader.read(path: fifoPath, maxBytes: 4096, maxLines: 50)) { error in
            XCTAssertEqual(error as? ErrnoError, ErrnoError(EINVAL))
        }
    }
}
