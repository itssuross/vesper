import XCTest
import VesperTerminal

final class ScreenBufferTests: XCTestCase {
    func testInitialRenderAndDEC2026Toggle() {
        var ghosttyScreen = ScreenBuffer(cols: 10, rows: 2)
        ghosttyScreen.writeString(x: 0, y: 0, maxWidth: 10, text: "Hello")
        let ghosttyBytes = ghosttyScreen.renderDiff(capabilities: .ghostty)
        let ghosttyOut = String(decoding: ghosttyBytes, as: UTF8.self)

        XCTAssertTrue(ghosttyOut.hasPrefix("\u{1B}[?2026h"))
        XCTAssertTrue(ghosttyOut.hasSuffix("\u{1B}[?2026l"))
        XCTAssertTrue(ghosttyOut.contains("\u{1B}[1;1HHello"))

        var stdScreen = ScreenBuffer(cols: 10, rows: 2)
        stdScreen.writeString(
            x: 0,
            y: 0,
            maxWidth: 10,
            text: "Hi",
            fg: .rgb(255, 0, 0)
        )
        let stdBytes = stdScreen.renderDiff(capabilities: .standard)
        let stdOut = String(decoding: stdBytes, as: UTF8.self)

        XCTAssertFalse(stdOut.contains("\u{1B}[?2026h"))
        XCTAssertFalse(stdOut.contains("\u{1B}[?2026l"))
        XCTAssertFalse(stdOut.contains("38;2;"))
        XCTAssertTrue(stdOut.contains("38;5;"))
    }

    func testUnchangedSecondFrameReturnsZeroBytes() {
        var screen = ScreenBuffer(cols: 8, rows: 2)
        screen.writeString(x: 0, y: 0, maxWidth: 8, text: "vesper")

        let first = screen.renderDiff(capabilities: .ghostty)
        XCTAssertFalse(first.isEmpty)

        let second = screen.renderDiff(capabilities: .ghostty)
        XCTAssertTrue(second.isEmpty)
    }

    func testSingleCellDirtyDiffAndFrontSyncIntegrity() {
        var screen = ScreenBuffer(cols: 6, rows: 1)
        screen.writeString(x: 0, y: 0, maxWidth: 6, text: "Hello!")
        _ = screen.renderDiff(capabilities: .ghostty)

        // Mutate only cell (2, 0) -> 'X'.
        screen.setCell(x: 2, y: 0, Cell.make("X"))
        let diff1 = String(decoding: screen.renderDiff(capabilities: .ghostty), as: UTF8.self)
        XCTAssertEqual(diff1, "\u{1B}[?2026h\u{1B}[1;3HX\u{1B}[?2026l")

        // Next unchanged frame must produce zero bytes (front synced cleanly).
        XCTAssertTrue(screen.renderDiff(capabilities: .ghostty).isEmpty)

        // Mutate a different cell (5, 0) -> '?'; previous dirty cell (2, 0) must not ghost.
        screen.setCell(x: 5, y: 0, Cell.make("?"))
        let diff2 = String(decoding: screen.renderDiff(capabilities: .ghostty), as: UTF8.self)
        XCTAssertEqual(diff2, "\u{1B}[?2026h\u{1B}[1;6H?\u{1B}[?2026l")
    }

    func testSGRBatchingEmitsSingleEscapeForStyledRun() {
        var screen = ScreenBuffer(cols: 6, rows: 1)
        _ = screen.renderDiff(capabilities: .ghostty)

        screen.writeString(
            x: 1,
            y: 0,
            maxWidth: 4,
            text: "ABCD",
            fg: .rgb(12, 34, 56),
            attrs: [.bold, .italic]
        )
        let diff = String(decoding: screen.renderDiff(capabilities: .ghostty), as: UTF8.self)
        let sgr = "\u{1B}[1;3;38;2;12;34;56m"
        XCTAssertEqual(diff, "\u{1B}[?2026h\u{1B}[1;2H\(sgr)ABCD\u{1B}[0m\u{1B}[?2026l")
    }

    func testWideGlyphContinuationAndClipping() {
        var screen = ScreenBuffer(cols: 5, rows: 1)
        _ = screen.renderDiff(capabilities: .ghostty)

        // "你好" needs 4 columns; maxWidth 3 must fit only "你" + continuation without splitting "好".
        let written = screen.writeString(x: 0, y: 0, maxWidth: 3, text: "你好")
        XCTAssertEqual(written, 2)
        XCTAssertEqual(screen.cell(x: 0, y: 0)?.width, 2)
        XCTAssertEqual(screen.cell(x: 1, y: 0)?.width, 0)
        XCTAssertEqual(screen.cell(x: 2, y: 0), Cell.blank())

        // Write narrow char right after wide glyph; cursor advances by 2 so no extra CUP is emitted.
        screen.setCell(x: 2, y: 0, Cell.make("Z"))
        let diff = String(decoding: screen.renderDiff(capabilities: .ghostty), as: UTF8.self)
        XCTAssertEqual(diff, "\u{1B}[?2026h\u{1B}[1;1H你Z\u{1B}[?2026l")

        // Overwriting the continuation half clears the orphaned lead half.
        screen.setCell(x: 1, y: 0, Cell.make("b"))
        XCTAssertEqual(screen.cell(x: 0, y: 0), Cell.blank())
        XCTAssertEqual(screen.cell(x: 1, y: 0), Cell.make("b"))
    }

    func testWithRowResizeAndInvalidate() {
        var screen = ScreenBuffer(cols: 4, rows: 2)
        _ = screen.renderDiff(capabilities: .ghostty)

        screen.withRow(1) { row in
            row[0] = Cell.make("R")
            row[1] = Cell.make("1")
        }
        let rowDiff = String(decoding: screen.renderDiff(capabilities: .ghostty), as: UTF8.self)
        XCTAssertEqual(rowDiff, "\u{1B}[?2026h\u{1B}[2;1HR1\u{1B}[?2026l")
        XCTAssertTrue(screen.renderDiff(capabilities: .ghostty).isEmpty)

        screen.invalidate()
        let invalidatedDiff = String(decoding: screen.renderDiff(capabilities: .ghostty), as: UTF8.self)
        XCTAssertTrue(invalidatedDiff.contains("\u{1B}[2;1HR1"))

        screen.resize(cols: 6, rows: 3)
        XCTAssertEqual(screen.cols, 6)
        XCTAssertEqual(screen.rows, 3)
        let resizedDiff = screen.renderDiff(capabilities: .ghostty)
        XCTAssertFalse(resizedDiff.isEmpty)
        XCTAssertTrue(screen.renderDiff(capabilities: .ghostty).isEmpty)
    }

    func testOverflowZWJClusterLeavesNoOrphanedContinuationOrStaleCells() {
        var screen = ScreenBuffer(cols: 5, rows: 1)
        screen.writeString(x: 0, y: 0, maxWidth: 5, text: "ZZZZZ")
        _ = screen.renderDiff(capabilities: .ghostty)

        screen.clear()
        let written = screen.writeString(x: 0, y: 0, maxWidth: 5, text: "👨‍👩‍👧‍👦A")
        XCTAssertEqual(written, 2)

        let first = screen.cell(x: 0, y: 0)
        XCTAssertEqual(first?.width, 1)
        XCTAssertEqual(first?.utf8Len, 3)
        XCTAssertEqual(first?.utf8[0], 0xEF)
        XCTAssertEqual(first?.utf8[1], 0xBF)
        XCTAssertEqual(first?.utf8[2], 0xBD)
        XCTAssertEqual(screen.cell(x: 1, y: 0), Cell.make("A"))
        XCTAssertEqual(screen.cell(x: 2, y: 0), Cell.blank())

        for x in 0..<screen.cols {
            let cell = screen.cell(x: x, y: 0)
            if cell?.width == 0 {
                XCTAssertTrue(x > 0 && screen.cell(x: x - 1, y: 0)?.width == 2, "Orphaned continuation cell at x=\(x)")
            }
        }

        let diff = String(decoding: screen.renderDiff(capabilities: .ghostty), as: UTF8.self)
        XCTAssertEqual(diff, "\u{1B}[?2026h\u{1B}[1;1H\u{FFFD}A   \u{1B}[?2026l")
        XCTAssertFalse(diff.contains("Z"))

        // Inline <=16-byte ZWJ emoji still renders as a 2-column glyph with a valid continuation cell.
        screen.clear()
        let inlineWritten = screen.writeString(x: 0, y: 0, maxWidth: 5, text: "👨‍💻A")
        XCTAssertEqual(inlineWritten, 3)
        XCTAssertEqual(screen.cell(x: 0, y: 0)?.width, 2)
        XCTAssertEqual(screen.cell(x: 1, y: 0)?.width, 0)
        XCTAssertEqual(screen.cell(x: 2, y: 0), Cell.make("A"))
    }
}
