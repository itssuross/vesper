import XCTest
import VesperTerminal

final class InputParserTests: XCTestCase {
    func testUTF8SplitAcrossChunkBoundaries() {
        var parser = InputParser()
        let bytes = Array("é你🚀a".utf8)
        var events: [TerminalEvent] = []

        for b in bytes {
            events.append(contentsOf: parser.feed([b]))
        }

        XCTAssertEqual(events, [
            .key(TerminalKey(code: .character("é"))),
            .key(TerminalKey(code: .character("你"))),
            .key(TerminalKey(code: .character("🚀"))),
            .key(TerminalKey(code: .character("a"))),
        ])
    }

    func testASCIIControlBytes() {
        var parser = InputParser()
        let events = parser.feed([0x01, 0x04, 0x08, 0x09, 0x0D, 0x15, 0x1A, 0x7F])

        XCTAssertEqual(events, [
            .key(TerminalKey(code: .character("a"), modifiers: .control)),
            .key(TerminalKey(code: .character("d"), modifiers: .control)),
            .key(TerminalKey(code: .backspace)),
            .key(TerminalKey(code: .tab)),
            .key(TerminalKey(code: .enter)),
            .key(TerminalKey(code: .character("u"), modifiers: .control)),
            .key(TerminalKey(code: .character("z"), modifiers: .control)),
            .key(TerminalKey(code: .backspace)),
        ])
    }

    func testLegacyCSIAndModifiedXtermKeys() {
        var parser = InputParser()
        let seq =
            "\u{1B}[A\u{1B}[B\u{1B}[C\u{1B}[D" +
            "\u{1B}[H\u{1B}[F\u{1B}[5~\u{1B}[6~\u{1B}[3~\u{1B}[Z" +
            "\u{1B}[1;5A\u{1B}[1;2C\u{1B}[3;3~\u{1B}OP\u{1B}[24~"

        let events = parser.feed(Array(seq.utf8))
        XCTAssertEqual(events, [
            .key(TerminalKey(code: .up)),
            .key(TerminalKey(code: .down)),
            .key(TerminalKey(code: .right)),
            .key(TerminalKey(code: .left)),
            .key(TerminalKey(code: .home)),
            .key(TerminalKey(code: .end)),
            .key(TerminalKey(code: .pageUp)),
            .key(TerminalKey(code: .pageDown)),
            .key(TerminalKey(code: .delete)),
            .key(TerminalKey(code: .backtab)),
            .key(TerminalKey(code: .up, modifiers: .control)),
            .key(TerminalKey(code: .right, modifiers: .shift)),
            .key(TerminalKey(code: .delete, modifiers: .alt)),
            .key(TerminalKey(code: .function(1))),
            .key(TerminalKey(code: .function(12))),
        ])
    }

    func testKittyCSIuDisambiguationAndModifiers() {
        var parser = InputParser()
        let seq =
            "\u{1B}[27u" +
            "\u{1B}[13;2u" +
            "\u{1B}[9;5u" +
            "\u{1B}[127;3u" +
            "\u{1B}[97;5u" +
            "\u{1B}[97;6u" +
            "\u{1B}[97;9u" +
            "\u{1B}[97;16u" +
            "\u{1B}[97;1:3u"

        let events = parser.feed(Array(seq.utf8))
        XCTAssertEqual(events, [
            .key(TerminalKey(code: .escape)),
            .key(TerminalKey(code: .enter, modifiers: .shift)),
            .key(TerminalKey(code: .tab, modifiers: .control)),
            .key(TerminalKey(code: .backspace, modifiers: .alt)),
            .key(TerminalKey(code: .character("a"), modifiers: .control)),
            .key(TerminalKey(code: .character("a"), modifiers: [.shift, .control])),
            .key(TerminalKey(code: .character("a"), modifiers: .superKey)),
            .key(TerminalKey(code: .character("a"), modifiers: [.shift, .alt, .control, .superKey])),
        ])
    }

    func testBracketedPasteAcrossChunks() {
        var parser = InputParser()
        let part1 = Array("\u{1B}[200~line1\nline2\u{1B}[20".utf8)
        let part2 = Array("1~q".utf8)

        XCTAssertEqual(parser.feed(part1), [])
        XCTAssertEqual(parser.feed(part2), [
            .paste("line1\nline2"),
            .key(TerminalKey(code: .character("q"))),
        ])
    }

    func testSGRMousePressReleaseDragAndScroll() {
        var parser = InputParser()
        let seq =
            "\u{1B}[<0;10;5M" +
            "\u{1B}[<0;10;5m" +
            "\u{1B}[<1;1;1M" +
            "\u{1B}[<2;20;8M" +
            "\u{1B}[<32;11;5M" +
            "\u{1B}[<20;3;4M" +
            "\u{1B}[<64;15;7M" +
            "\u{1B}[<65;15;7M"

        let events = parser.feed(Array(seq.utf8))
        XCTAssertEqual(events, [
            .mouse(MouseEvent(button: .left, action: .press, x: 9, y: 4)),
            .mouse(MouseEvent(button: .left, action: .release, x: 9, y: 4)),
            .mouse(MouseEvent(button: .middle, action: .press, x: 0, y: 0)),
            .mouse(MouseEvent(button: .right, action: .press, x: 19, y: 7)),
            .mouse(MouseEvent(button: .left, action: .drag, x: 10, y: 4)),
            .mouse(MouseEvent(button: .left, action: .press, x: 2, y: 3, modifiers: [.shift, .control])),
            .mouse(MouseEvent(button: .wheelUp, action: .scroll, x: 14, y: 6)),
            .mouse(MouseEvent(button: .wheelDown, action: .scroll, x: 14, y: 6)),
        ])
    }

    func testAPCDrainingAndLoneEscapeFlush() {
        var parser = InputParser()
        let apcThenKey = Array("\u{1B}_Gi=1;OK\u{1B}\\j".utf8)
        XCTAssertEqual(parser.feed(apcThenKey), [
            .key(TerminalKey(code: .character("j"))),
        ])

        XCTAssertEqual(parser.feed([0x1B]), [])
        XCTAssertTrue(parser.hasPendingEscape)
        XCTAssertEqual(parser.flushPendingEscape(), [.key(TerminalKey(code: .escape))])
        XCTAssertFalse(parser.hasPendingEscape)
        XCTAssertEqual(parser.flushPendingEscape(), [])
    }
}
