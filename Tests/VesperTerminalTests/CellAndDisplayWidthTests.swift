import XCTest
import VesperTerminal

final class CellAndDisplayWidthTests: XCTestCase {
    func testCellMemoryLayoutIsExactly32Bytes() {
        XCTAssertEqual(MemoryLayout<Cell>.size, 32)
        XCTAssertEqual(MemoryLayout<Cell>.stride, 32)
    }

    func testTerminalColorPackingRoundTrip() {
        let cases: [TerminalColor] = [
            .default,
            .ansi(0),
            .ansi(7),
            .ansi(15),
            .ansi(196),
            .ansi(255),
            .rgb(0, 0, 0),
            .rgb(18, 52, 86),
            .rgb(255, 128, 64),
            .rgb(255, 255, 255),
        ]
        for color in cases {
            let packed = color.packed
            XCTAssertEqual(TerminalColor.unpack(packed), color)
            XCTAssertEqual(TerminalColor(packed: packed), color)
        }

        XCTAssertEqual(TerminalColor.default.packed & 0xFF, 0)
        XCTAssertEqual(TerminalColor.rgb(1, 2, 3).packed & 0xFF, 1)
        XCTAssertEqual(TerminalColor.ansi(42).packed & 0xFF, 2)
    }

    func testCellUTF8InlinePackingAndEquality() {
        XCTAssertEqual(Cell.blank(), Cell.make(" "))
        XCTAssertEqual(Cell(), Cell.blank())

        let cjk = Cell.make(
            "漢",
            width: 2,
            attrs: [.bold, .underline],
            fg: .rgb(10, 20, 30),
            bg: .ansi(235),
            hyperlinkID: 7
        )
        XCTAssertEqual(cjk.utf8Len, 3)
        XCTAssertEqual(cjk.width, 2)
        XCTAssertEqual(cjk.attributes, [.bold, .underline])
        XCTAssertEqual(cjk.foreground, .rgb(10, 20, 30))
        XCTAssertEqual(cjk.background, .ansi(235))
        XCTAssertEqual(cjk.hyperlinkID, 7)

        let expectedUTF8 = Array("漢".utf8)
        for i in 0..<expectedUTF8.count {
            XCTAssertEqual(cjk.utf8[i], expectedUTF8[i])
        }

        let emoji = Cell.make("🚀", width: 2)
        XCTAssertEqual(emoji.utf8Len, 4)
        XCTAssertEqual(emoji.width, 2)

        let cont = Cell.continuation(bg: .ansi(16))
        XCTAssertEqual(cont.width, 0)
        XCTAssertEqual(cont.utf8Len, 0)
        XCTAssertEqual(cont.background, .ansi(16))

        // Grapheme cluster exceeding 16 UTF-8 bytes falls back cleanly to U+FFFD (3 bytes, width 1).
        let hugeCluster: Character = "👨‍👩‍👧‍👦"
        XCTAssertGreaterThan(hugeCluster.utf8.count, 16)
        let overflowCell = Cell.make(hugeCluster, width: 2)
        XCTAssertEqual(overflowCell.utf8Len, 3)
        XCTAssertEqual(overflowCell.width, 1)
        XCTAssertEqual(overflowCell.utf8[0], 0xEF)
        XCTAssertEqual(overflowCell.utf8[1], 0xBF)
        XCTAssertEqual(overflowCell.utf8[2], 0xBD)
    }

    func testDisplayWidthASCIIAndControlCharacters() {
        for scalarVal in UInt8(0x20)...UInt8(0x7E) {
            let ch = Character(Unicode.Scalar(scalarVal))
            XCTAssertEqual(DisplayWidth.cellWidth(of: ch), 1)
        }
        XCTAssertEqual(DisplayWidth.cellWidth(of: "\u{00}"), 0)
        XCTAssertEqual(DisplayWidth.cellWidth(of: "\t"), 0)
        XCTAssertEqual(DisplayWidth.cellWidth(of: "\n"), 0)
        XCTAssertEqual(DisplayWidth.cellWidth(of: "\r"), 0)
        XCTAssertEqual(DisplayWidth.cellWidth(of: "\r\n"), 0)
        XCTAssertEqual(DisplayWidth.cellWidth(of: "\u{1B}"), 0)
        XCTAssertEqual(DisplayWidth.cellWidth(of: "\u{7F}"), 0)

        XCTAssertEqual(DisplayWidth.displayWidth(of: "vesper-0.1"), 10)
        XCTAssertEqual(DisplayWidth.displayWidth(of: "a\nb\tc"), 3)
    }

    func testDisplayWidthUnicodeCJKCombiningAndEmoji() {
        XCTAssertEqual(DisplayWidth.cellWidth(of: "e\u{0301}"), 1)
        XCTAssertEqual(DisplayWidth.cellWidth(of: "\u{0301}"), 0)

        XCTAssertEqual(DisplayWidth.cellWidth(of: "你"), 2)
        XCTAssertEqual(DisplayWidth.cellWidth(of: "あ"), 2)
        XCTAssertEqual(DisplayWidth.cellWidth(of: "한"), 2)
        XCTAssertEqual(DisplayWidth.cellWidth(of: "Ａ"), 2)

        XCTAssertEqual(DisplayWidth.cellWidth(of: "🔥"), 2)
        XCTAssertEqual(DisplayWidth.cellWidth(of: "🇺🇸"), 2)
        XCTAssertEqual(DisplayWidth.cellWidth(of: "👨‍💻"), 2)
        XCTAssertEqual(DisplayWidth.cellWidth(of: "🏳️‍🌈"), 2)
        XCTAssertEqual(DisplayWidth.cellWidth(of: "👨‍👩‍👧‍👦"), 1)
        XCTAssertEqual(DisplayWidth.cellWidth(of: "❤️"), 2)
        XCTAssertEqual(DisplayWidth.cellWidth(of: "❤\u{FE0E}"), 1)

        XCTAssertEqual(DisplayWidth.displayWidth(of: "hi你好🚀"), 8)
        XCTAssertEqual(DisplayWidth.displayWidth(of: "cafe\u{0301}"), 4)
    }

    func testTruncateHandlesASCIIAndWideBoundaries() {
        XCTAssertEqual(DisplayWidth.truncate("hello", maxColumns: 5), "hello")
        XCTAssertEqual(DisplayWidth.truncate("hello", maxColumns: 10), "hello")
        XCTAssertEqual(DisplayWidth.truncate("hello world", maxColumns: 6), "hello…")
        XCTAssertEqual(DisplayWidth.truncate("hello", maxColumns: 1), "…")
        XCTAssertEqual(DisplayWidth.truncate("hello", maxColumns: 0), "")

        XCTAssertEqual(DisplayWidth.truncate("你好世界", maxColumns: 5), "你好…")
        XCTAssertEqual(DisplayWidth.truncate("你好世界", maxColumns: 4), "你…")
        XCTAssertLessThanOrEqual(DisplayWidth.displayWidth(of: DisplayWidth.truncate("你好世界", maxColumns: 4)), 4)
        XCTAssertEqual(DisplayWidth.truncate("🔥🚀✨", maxColumns: 3), "🔥…")
    }

    func testOverflowGraphemeWidthAgreesBetweenDisplayWidthAndCell() {
        XCTAssertEqual(MemoryLayout<Cell>.stride, 32)

        let overflowClusters: [Character] = [
            "👨‍👩‍👧‍👦",
            "👨‍👩‍👧",
            "👩🏽‍❤️‍💋‍👨",
        ]
        for cluster in overflowClusters {
            XCTAssertGreaterThan(cluster.utf8.count, Cell.maxInlineUTF8Bytes)
            let displayW = DisplayWidth.cellWidth(of: cluster)
            let cell = Cell.make(cluster, width: 2)
            XCTAssertEqual(displayW, 1)
            XCTAssertEqual(Int(cell.width), displayW)
            XCTAssertEqual(cell.utf8Len, 3)
            XCTAssertEqual(cell.utf8[0], 0xEF)
            XCTAssertEqual(cell.utf8[1], 0xBF)
            XCTAssertEqual(cell.utf8[2], 0xBD)
        }

        XCTAssertEqual(DisplayWidth.displayWidth(of: "👨‍👩‍👧‍👦A"), 2)
        XCTAssertEqual(DisplayWidth.truncate("👨‍👩‍👧‍👦ABCD", maxColumns: 5), "👨‍👩‍👧‍👦ABCD")
        XCTAssertEqual(DisplayWidth.truncate("👨‍👩‍👧‍👦ABCDE", maxColumns: 5), "👨‍👩‍👧‍👦ABC…")
    }
}
