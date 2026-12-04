import XCTest
import VesperCore

final class KeymapTests: XCTestCase {
    private let keymap = Keymap.default

    private func key(_ ch: Character, modifiers: KeyModifiers = []) -> KeyEvent {
        KeyEvent(code: .character(ch), modifiers: modifiers)
    }

    func testSingleKeyMatches() {
        XCTAssertEqual(keymap.resolve([key("j")]), .matched(.moveSelection(1)))
        XCTAssertEqual(keymap.resolve([KeyEvent(code: .down)]), .matched(.moveSelection(1)))
        XCTAssertEqual(keymap.resolve([key("k")]), .matched(.moveSelection(-1)))
        XCTAssertEqual(keymap.resolve([KeyEvent(code: .up)]), .matched(.moveSelection(-1)))
        XCTAssertEqual(keymap.resolve([key("l")]), .matched(.enterSelected))
        XCTAssertEqual(keymap.resolve([KeyEvent(code: .enter)]), .matched(.enterSelected))
        XCTAssertEqual(keymap.resolve([key("h")]), .matched(.goToParent))
        XCTAssertEqual(keymap.resolve([KeyEvent(code: .backspace)]), .matched(.goToParent))
        XCTAssertEqual(keymap.resolve([key("G")]), .matched(.selectLast))
        XCTAssertEqual(keymap.resolve([key(".")]), .matched(.toggleHidden))
        XCTAssertEqual(keymap.resolve([key("s")]), .matched(.cycleSortKey))
        XCTAssertEqual(keymap.resolve([key("S")]), .matched(.toggleSortDirection))
        XCTAssertEqual(keymap.resolve([key(" ")]), .matched(.toggleMark))
        XCTAssertEqual(keymap.resolve([key("u")]), .matched(.clearMarks))
        XCTAssertEqual(keymap.resolve([KeyEvent(code: .escape)]), .matched(.dismissModal))
        XCTAssertEqual(keymap.resolve([key("/")]), .matched(.openFilter))
        XCTAssertEqual(keymap.resolve([key("?")]), .matched(.openHelp))
        XCTAssertEqual(keymap.resolve([key("p")]), .matched(.paste))
        XCTAssertEqual(keymap.resolve([key("D")]), .matched(.requestTrash))
        XCTAssertEqual(keymap.resolve([KeyEvent(code: .delete)]), .matched(.requestTrash))
        XCTAssertEqual(keymap.resolve([key("o")]), .matched(.openSelected))
        XCTAssertEqual(keymap.resolve([key("O")]), .matched(.revealSelected))
        XCTAssertEqual(keymap.resolve([key("q")]), .matched(.quit))
    }

    func testMultiKeyChordPendingAndMatchedResolution() {
        XCTAssertEqual(keymap.resolve([key("g")]), .pending)
        XCTAssertEqual(keymap.resolve([key("g"), key("g")]), .matched(.selectFirst))
        XCTAssertEqual(keymap.resolve([key("g"), key("h")]), .matched(.jumpToPath("~")))
        XCTAssertEqual(keymap.resolve([key("g"), key("r")]), .matched(.jumpToPath("/")))

        XCTAssertEqual(keymap.resolve([key("y")]), .pending)
        XCTAssertEqual(keymap.resolve([key("y"), key("y")]), .matched(.yank))

        XCTAssertEqual(keymap.resolve([key("d")]), .pending)
        XCTAssertEqual(keymap.resolve([key("d"), key("d")]), .matched(.cut))
    }

    func testUnmatchedSequences() {
        XCTAssertEqual(keymap.resolve([]), .unmatched)
        XCTAssertEqual(keymap.resolve([key("z")]), .unmatched)
        XCTAssertEqual(keymap.resolve([key("g"), key("z")]), .unmatched)
        XCTAssertEqual(keymap.resolve([key("y"), key("x")]), .unmatched)
        XCTAssertEqual(keymap.resolve([key("g"), key("g"), key("g")]), .unmatched)
    }

    func testModifierDistinction() {
        XCTAssertEqual(keymap.resolve([key("u", modifiers: .control)]), .matched(.pageUp))
        XCTAssertEqual(keymap.resolve([key("u")]), .matched(.clearMarks))
        XCTAssertEqual(keymap.resolve([key("u", modifiers: .alt)]), .unmatched)

        XCTAssertEqual(keymap.resolve([key("d", modifiers: .control)]), .matched(.pageDown))
        XCTAssertEqual(keymap.resolve([key("d")]), .pending)

        XCTAssertEqual(keymap.resolve([key("r", modifiers: .control)]), .matched(.refresh))
        XCTAssertEqual(keymap.resolve([key("r")]), .unmatched)

        XCTAssertEqual(keymap.resolve([key("j", modifiers: .alt)]), .unmatched)
        XCTAssertEqual(keymap.resolve([key("j", modifiers: [.control, .shift])]), .unmatched)
    }
}
