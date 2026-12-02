import XCTest
import VesperTerminal

final class TerminalCapabilitiesTests: XCTestCase {
    func testGhosttyDetectionViaTermProgram() {
        let caps = TerminalCapabilities.detect(environment: ["TERM_PROGRAM": "ghostty"])
        XCTAssertEqual(caps, .ghostty)
        XCTAssertTrue(caps.trueColor)
        XCTAssertTrue(caps.synchronizedOutput)
        XCTAssertTrue(caps.kittyKeyboard)
        XCTAssertTrue(caps.kittyGraphics)
        XCTAssertTrue(caps.osc8Hyperlinks)
        XCTAssertTrue(caps.osc52Clipboard)
    }

    func testTrueColorDetectionViaColorTerm() {
        let caps = TerminalCapabilities.detect(environment: ["COLORTERM": "truecolor"])
        XCTAssertTrue(caps.trueColor)
        XCTAssertFalse(caps.synchronizedOutput)
        XCTAssertFalse(caps.kittyKeyboard)
        XCTAssertFalse(caps.kittyGraphics)
        XCTAssertFalse(caps.osc8Hyperlinks)
        XCTAssertFalse(caps.osc52Clipboard)
    }

    func testFallbackDefaults() {
        let caps = TerminalCapabilities.detect(environment: ["TERM": "xterm-256color"])
        XCTAssertEqual(caps, .standard)
        XCTAssertFalse(caps.trueColor)
        XCTAssertFalse(caps.kittyGraphics)
    }
}
