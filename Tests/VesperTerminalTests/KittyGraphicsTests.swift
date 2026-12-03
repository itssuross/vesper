import Foundation
import XCTest
import VesperTerminal

final class KittyGraphicsTests: XCTestCase {
    func testBase64MatchesRFC4648AndBinaryBytes() {
        let vectors: [(String, String)] = [
            ("", ""),
            ("f", "Zg=="),
            ("fo", "Zm8="),
            ("foo", "Zm9v"),
            ("foob", "Zm9vYg=="),
            ("fooba", "Zm9vYmE="),
            ("foobar", "Zm9vYmFy"),
        ]
        for (input, expected) in vectors {
            let encoded = String(decoding: KittyGraphics.encodeBase64(Array(input.utf8)), as: UTF8.self)
            XCTAssertEqual(encoded, expected)
        }

        let allBytes = (0..<256).map { UInt8($0) }
        let encoded = String(decoding: KittyGraphics.encodeBase64(allBytes), as: UTF8.self)
        XCTAssertEqual(encoded, Data(allBytes).base64EncodedString())
    }

    func testEncodePNGSingleChunkAndMultiChunkAt4096Bytes() throws {
        // Exact single-chunk boundary: 3072 raw bytes -> 4096 Base64 bytes -> 1 chunk with m=0.
        let exactOne = [UInt8](repeating: 0xAB, count: 3072)
        let singleOut = String(
            decoding: KittyGraphics.encodePNG(exactOne, imageID: 7, cols: 40, rows: 20),
            as: UTF8.self
        )
        XCTAssertTrue(singleOut.hasPrefix("\u{1B}_Ga=T,f=100,i=7,c=40,r=20,C=1,q=2,m=0;"))
        XCTAssertTrue(singleOut.hasSuffix("\u{1B}\\"))
        XCTAssertFalse(singleOut.contains("\u{1B}_Gm="))

        // 7000 raw bytes -> 3 chunks (3072, 3072, 856 raw -> 4096, 4096, 1144 Base64).
        let multiPayload = (0..<7000).map { UInt8($0 & 0xFF) }
        let multiOut = String(
            decoding: KittyGraphics.encodePNG(multiPayload, imageID: 99, cols: 50, rows: 25),
            as: UTF8.self
        )
        let chunks = splitAPCChunks(multiOut)
        XCTAssertEqual(chunks.count, 3)

        XCTAssertEqual(chunks[0].header, "a=T,f=100,i=99,c=50,r=25,C=1,q=2,m=1")
        XCTAssertEqual(chunks[0].payload.count, 4096)

        XCTAssertEqual(chunks[1].header, "m=1")
        XCTAssertEqual(chunks[1].payload.count, 4096)

        XCTAssertEqual(chunks[2].header, "m=0")
        XCTAssertEqual(chunks[2].payload.count, 1144)

        let combinedB64 = chunks.map(\.payload).joined()
        let decoded = try XCTUnwrap(Data(base64Encoded: combinedB64))
        XCTAssertEqual([UInt8](decoded), multiPayload)
    }

    func testEncodeRGBAChunkingAndParameters() throws {
        // 32x32 RGBA = 4096 raw bytes -> 2 chunks (3072 + 1024 raw -> 4096 + 1368 Base64).
        let rgba = (0..<(32 * 32 * 4)).map { UInt8(($0 * 7) & 0xFF) }
        let out = String(
            decoding: KittyGraphics.encodeRGBA(
                rgba,
                width: 32,
                height: 32,
                imageID: 12,
                cols: 16,
                rows: 8
            ),
            as: UTF8.self
        )
        let chunks = splitAPCChunks(out)
        XCTAssertEqual(chunks.count, 2)
        XCTAssertEqual(chunks[0].header, "a=T,f=32,s=32,v=32,i=12,c=16,r=8,C=1,q=2,m=1")
        XCTAssertEqual(chunks[0].payload.count, 4096)
        XCTAssertEqual(chunks[1].header, "m=0")
        XCTAssertEqual(chunks[1].payload.count, 1368)

        let decoded = try XCTUnwrap(Data(base64Encoded: chunks[0].payload + chunks[1].payload))
        XCTAssertEqual([UInt8](decoded), rgba)
    }

    func testDeleteSequencesAndEmptyGuards() {
        XCTAssertEqual(
            String(decoding: KittyGraphics.deleteImage(id: 42), as: UTF8.self),
            "\u{1B}_Ga=d,d=I,i=42,q=2\u{1B}\\"
        )
        XCTAssertEqual(
            String(decoding: KittyGraphics.deleteAllImages(), as: UTF8.self),
            "\u{1B}_Ga=d,d=A,q=2\u{1B}\\"
        )
        XCTAssertTrue(KittyGraphics.encodePNG([], imageID: 1, cols: 10, rows: 10).isEmpty)
        XCTAssertTrue(KittyGraphics.encodeRGBA([1, 2, 3, 4], width: 0, height: 1, imageID: 1, cols: 10, rows: 10).isEmpty)
    }

    func testTargetPixelSizeMath() {
        let size = TerminalSize(rows: 40, cols: 120, xPixel: 1200, yPixel: 800)
        XCTAssertEqual(size.cellWidthPx, 10.0, accuracy: 0.001)
        XCTAssertEqual(size.cellHeightPx, 20.0, accuracy: 0.001)

        let px = KittyGraphics.targetPixelSize(paneCols: 45, paneRows: 30, terminalSize: size)
        XCTAssertEqual(px.width, 450)
        XCTAssertEqual(px.height, 600)

        let noPixels = TerminalSize(rows: 40, cols: 120, xPixel: 0, yPixel: 0)
        XCTAssertEqual(noPixels.cellWidthPx, 0)
        XCTAssertEqual(noPixels.cellHeightPx, 0)
        let unavailable = KittyGraphics.targetPixelSize(paneCols: 45, paneRows: 30, terminalSize: noPixels)
        XCTAssertEqual(unavailable.width, 0)
        XCTAssertEqual(unavailable.height, 0)
    }

    func testFittedCellSizePreservesAspectRatioAndHandlesFallback() {
        let size = TerminalSize(rows: 40, cols: 120, xPixel: 1200, yPixel: 800)

        // 16:9 landscape (400x225 px) in 50x30 pane (500x600 px) -> 50x14 cells.
        let wide = KittyGraphics.fittedCellSize(
            imagePixelWidth: 400,
            imagePixelHeight: 225,
            paneCols: 50,
            paneRows: 30,
            terminalSize: size
        )
        XCTAssertEqual(wide.cols, 50)
        XCTAssertEqual(wide.rows, 14)
        let wideRenderedAspect = (Double(wide.cols) * size.cellWidthPx) / (Double(wide.rows) * size.cellHeightPx)
        XCTAssertEqual(wideRenderedAspect, 400.0 / 225.0, accuracy: 0.05)

        // 1:2 portrait (200x400 px) in 50x30 pane -> 30x30 cells.
        let tall = KittyGraphics.fittedCellSize(
            imagePixelWidth: 200,
            imagePixelHeight: 400,
            paneCols: 50,
            paneRows: 30,
            terminalSize: size
        )
        XCTAssertEqual(tall.cols, 30)
        XCTAssertEqual(tall.rows, 30)
        let tallRenderedAspect = (Double(tall.cols) * size.cellWidthPx) / (Double(tall.rows) * size.cellHeightPx)
        XCTAssertEqual(tallRenderedAspect, 200.0 / 400.0, accuracy: 0.01)

        // 1:1 square (300x300 px) in 50x30 pane -> 50x25 cells.
        let square = KittyGraphics.fittedCellSize(
            imagePixelWidth: 300,
            imagePixelHeight: 300,
            paneCols: 50,
            paneRows: 30,
            terminalSize: size
        )
        XCTAssertEqual(square.cols, 50)
        XCTAssertEqual(square.rows, 25)
        let squareRenderedAspect = (Double(square.cols) * size.cellWidthPx) / (Double(square.rows) * size.cellHeightPx)
        XCTAssertEqual(squareRenderedAspect, 1.0, accuracy: 0.01)

        // Fallback when terminal cell pixel dimensions are unavailable (defaults to 1:2 cell ratio).
        let noPixels = TerminalSize(rows: 40, cols: 120, xPixel: 0, yPixel: 0)
        let fallbackWide = KittyGraphics.fittedCellSize(
            imagePixelWidth: 400,
            imagePixelHeight: 225,
            paneCols: 50,
            paneRows: 30,
            terminalSize: noPixels
        )
        XCTAssertEqual(fallbackWide.cols, 50)
        XCTAssertEqual(fallbackWide.rows, 14)

        let fallbackTall = KittyGraphics.fittedCellSize(
            imagePixelWidth: 200,
            imagePixelHeight: 400,
            paneCols: 50,
            paneRows: 30,
            terminalSize: noPixels
        )
        XCTAssertEqual(fallbackTall.cols, 30)
        XCTAssertEqual(fallbackTall.rows, 30)

        let fallbackSquare = KittyGraphics.fittedCellSize(
            imagePixelWidth: 300,
            imagePixelHeight: 300,
            paneCols: 50,
            paneRows: 30,
            terminalSize: noPixels
        )
        XCTAssertEqual(fallbackSquare.cols, 50)
        XCTAssertEqual(fallbackSquare.rows, 25)

        // Extreme aspect ratios clamp cleanly to >= 1 and within pane bounds.
        let ultraWide = KittyGraphics.fittedCellSize(
            imagePixelWidth: 4000,
            imagePixelHeight: 20,
            paneCols: 50,
            paneRows: 30,
            terminalSize: size
        )
        XCTAssertEqual(ultraWide.cols, 50)
        XCTAssertEqual(ultraWide.rows, 1)

        let empty = KittyGraphics.fittedCellSize(
            imagePixelWidth: 400,
            imagePixelHeight: 225,
            paneCols: 0,
            paneRows: 30,
            terminalSize: size
        )
        XCTAssertEqual(empty.cols, 0)
        XCTAssertEqual(empty.rows, 0)
    }

    private func splitAPCChunks(_ text: String) -> [(header: String, payload: String)] {
        let parts = text.components(separatedBy: "\u{1B}\\").filter { !$0.isEmpty }
        return parts.compactMap { part in
            guard part.hasPrefix("\u{1B}_G") else { return nil }
            let body = String(part.dropFirst(3))
            guard let semi = body.firstIndex(of: ";") else { return nil }
            return (String(body[..<semi]), String(body[body.index(after: semi)...]))
        }
    }
}
