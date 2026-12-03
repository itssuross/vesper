import XCTest
import VesperCLI
import VesperCore
import VesperTerminal

final class InputTranslatorTests: XCTestCase {
    func testModifierMappingPreservesDistinctBitPositions() {
        XCTAssertEqual(InputTranslator.mapModifiers(.control), .control)
        XCTAssertEqual(InputTranslator.mapModifiers(.alt), .alt)
        XCTAssertEqual(InputTranslator.mapModifiers([.shift, .control, .alt, .superKey]), [.shift, .control, .alt, .superKey])
    }

    func testNormalModeMultiKeyChordsAndHomeExpansion() {
        var translator = InputTranslator()

        XCTAssertEqual(
            translator.translate(.key(TerminalKey(code: .character("g"))), mode: .normal, homeDirectory: "/Users/dev"),
            []
        )
        XCTAssertEqual(translator.pendingDisplay, "g")

        XCTAssertEqual(
            translator.translate(.key(TerminalKey(code: .character("g"))), mode: .normal, homeDirectory: "/Users/dev"),
            [.selectFirst]
        )
        XCTAssertEqual(translator.pendingDisplay, "")

        XCTAssertEqual(
            translator.translate(.key(TerminalKey(code: .character("g"))), mode: .normal, homeDirectory: "/Users/dev"),
            []
        )
        XCTAssertEqual(
            translator.translate(.key(TerminalKey(code: .character("h"))), mode: .normal, homeDirectory: "/Users/dev"),
            [.jumpToPath("/Users/dev")]
        )

        XCTAssertEqual(
            translator.translate(.key(TerminalKey(code: .character("y"))), mode: .normal, homeDirectory: nil),
            []
        )
        XCTAssertEqual(translator.pendingDisplay, "y")
        XCTAssertEqual(
            translator.translate(.key(TerminalKey(code: .character("y"))), mode: .normal, homeDirectory: nil),
            [.yank]
        )
        XCTAssertTrue(translator.pendingSequence.isEmpty)

        // Unmatched second key clears pending chord state cleanly.
        _ = translator.translate(.key(TerminalKey(code: .character("g"))), mode: .normal, homeDirectory: nil)
        XCTAssertEqual(translator.pendingDisplay, "g")
        XCTAssertEqual(
            translator.translate(.key(TerminalKey(code: .character("z"))), mode: .normal, homeDirectory: nil),
            []
        )
        XCTAssertEqual(translator.pendingDisplay, "")

        // Kitty CSI u shifted character still resolves uppercase Keymap bindings.
        XCTAssertEqual(
            translator.translate(
                .key(TerminalKey(code: .character("G"), modifiers: .shift)),
                mode: .normal,
                homeDirectory: nil
            ),
            [.selectLast]
        )
    }

    func testMouseScrollWheelTranslationInNormalMode() {
        var translator = InputTranslator()

        let scrollUp = MouseEvent(button: .wheelUp, action: .scroll, x: 10, y: 5)
        let scrollDown = MouseEvent(button: .wheelDown, action: .scroll, x: 10, y: 5)
        let leftClick = MouseEvent(button: .left, action: .press, x: 10, y: 5)

        XCTAssertEqual(translator.translate(.mouse(scrollUp), mode: .normal, homeDirectory: nil), [.moveSelection(-3)])
        XCTAssertEqual(translator.translate(.mouse(scrollDown), mode: .normal, homeDirectory: nil), [.moveSelection(3)])
        XCTAssertEqual(translator.translate(.mouse(leftClick), mode: .normal, homeDirectory: nil), [])
    }

    func testFilterModeTypingBackspaceNavigationConfirmCancel() {
        var translator = InputTranslator()

        XCTAssertEqual(
            translator.translate(.key(TerminalKey(code: .character("a"))), mode: .filter(query: ""), homeDirectory: nil),
            [.updateFilter("a")]
        )
        XCTAssertEqual(
            translator.translate(.key(TerminalKey(code: .character("b"))), mode: .filter(query: "a"), homeDirectory: nil),
            [.updateFilter("ab")]
        )
        XCTAssertEqual(
            translator.translate(.key(TerminalKey(code: .backspace)), mode: .filter(query: "ab"), homeDirectory: nil),
            [.updateFilter("a")]
        )
        XCTAssertEqual(
            translator.translate(.key(TerminalKey(code: .backspace)), mode: .filter(query: ""), homeDirectory: nil),
            []
        )
        XCTAssertEqual(
            translator.translate(.key(TerminalKey(code: .up)), mode: .filter(query: "a"), homeDirectory: nil),
            [.moveSelection(-1)]
        )
        XCTAssertEqual(
            translator.translate(.key(TerminalKey(code: .down)), mode: .filter(query: "a"), homeDirectory: nil),
            [.moveSelection(1)]
        )
        XCTAssertEqual(
            translator.translate(
                .key(TerminalKey(code: .character("p"), modifiers: .control)),
                mode: .filter(query: "a"),
                homeDirectory: nil
            ),
            [.moveSelection(-1)]
        )
        XCTAssertEqual(
            translator.translate(
                .key(TerminalKey(code: .character("n"), modifiers: .control)),
                mode: .filter(query: "a"),
                homeDirectory: nil
            ),
            [.moveSelection(1)]
        )
        XCTAssertEqual(
            translator.translate(.key(TerminalKey(code: .enter)), mode: .filter(query: "a"), homeDirectory: nil),
            [.confirmFilter]
        )
        XCTAssertEqual(
            translator.translate(.key(TerminalKey(code: .escape)), mode: .filter(query: "a"), homeDirectory: nil),
            [.cancelFilter]
        )
    }

    func testHelpModeDismissal() {
        var translator = InputTranslator()

        let dismissKeys: [TerminalKeyCode] = [.escape, .enter, .character("?"), .character("q"), .character(" ")]
        for code in dismissKeys {
            XCTAssertEqual(
                translator.translate(.key(TerminalKey(code: code)), mode: .help, homeDirectory: nil),
                [.dismissModal]
            )
        }

        XCTAssertEqual(
            translator.translate(.key(TerminalKey(code: .character("j"))), mode: .help, homeDirectory: nil),
            []
        )
    }

    func testConfirmTrashModeHandling() {
        var translator = InputTranslator()
        let mode = ExplorerMode.confirmTrash(paths: ["/tmp/demo.txt"])

        for confirmCode in [TerminalKeyCode.character("y"), .character("Y"), .enter] {
            XCTAssertEqual(
                translator.translate(.key(TerminalKey(code: confirmCode)), mode: mode, homeDirectory: nil),
                [.confirmTrash]
            )
        }

        for cancelCode in [TerminalKeyCode.character("n"), .character("N"), .escape] {
            XCTAssertEqual(
                translator.translate(.key(TerminalKey(code: cancelCode)), mode: mode, homeDirectory: nil),
                [.dismissModal]
            )
        }

        XCTAssertEqual(
            translator.translate(.key(TerminalKey(code: .character("x"))), mode: mode, homeDirectory: nil),
            []
        )
    }

    func testFilterModeRejectsPUAAndC1ControlScalars() {
        var translator = InputTranslator()
        let forbiddenScalars: [UInt32] = [
            0x0080,
            0x009B,
            0x009F,
            57358,
            57441,
            0xE000,
            0xF8FF,
            0xF0000,
            0x100000,
        ]

        for value in forbiddenScalars {
            guard let scalar = Unicode.Scalar(value) else {
                XCTFail("Invalid test scalar \(value)")
                continue
            }
            let actions = translator.translate(
                .key(TerminalKey(code: .character(Character(scalar)))),
                mode: .filter(query: "abc"),
                homeDirectory: nil
            )
            XCTAssertEqual(actions, [], "Scalar U+\(String(value, radix: 16)) must not append in filter mode")
        }

        let mixedPaste = "ok\u{009B}\u{E00E}\u{F8FF}123"
        XCTAssertEqual(
            translator.translate(.paste(mixedPaste), mode: .filter(query: "x"), homeDirectory: nil),
            [.updateFilter("xok123")]
        )

        // Shifted CSI-u symbol works in both filter mode and normal mode keymap resolution.
        XCTAssertEqual(
            translator.translate(
                .key(TerminalKey(code: .character("?"), modifiers: .shift)),
                mode: .filter(query: "foo"),
                homeDirectory: nil
            ),
            [.updateFilter("foo?")]
        )
        XCTAssertEqual(
            translator.translate(
                .key(TerminalKey(code: .character("?"), modifiers: .shift)),
                mode: .normal,
                homeDirectory: nil
            ),
            [.openHelp]
        )
    }
}
