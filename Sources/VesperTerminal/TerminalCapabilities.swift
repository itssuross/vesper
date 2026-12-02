public struct TerminalCapabilities: Sendable, Equatable {
    public let trueColor: Bool
    public let synchronizedOutput: Bool
    public let kittyKeyboard: Bool
    public let kittyGraphics: Bool
    public let osc8Hyperlinks: Bool
    public let osc52Clipboard: Bool

    public init(
        trueColor: Bool,
        synchronizedOutput: Bool,
        kittyKeyboard: Bool,
        kittyGraphics: Bool,
        osc8Hyperlinks: Bool,
        osc52Clipboard: Bool
    ) {
        self.trueColor = trueColor
        self.synchronizedOutput = synchronizedOutput
        self.kittyKeyboard = kittyKeyboard
        self.kittyGraphics = kittyGraphics
        self.osc8Hyperlinks = osc8Hyperlinks
        self.osc52Clipboard = osc52Clipboard
    }

    public static let ghostty = TerminalCapabilities(
        trueColor: true,
        synchronizedOutput: true,
        kittyKeyboard: true,
        kittyGraphics: true,
        osc8Hyperlinks: true,
        osc52Clipboard: true
    )

    public static let standard = TerminalCapabilities(
        trueColor: false,
        synchronizedOutput: false,
        kittyKeyboard: false,
        kittyGraphics: false,
        osc8Hyperlinks: false,
        osc52Clipboard: false
    )

    public static func detect(environment: [String: String]) -> TerminalCapabilities {
        let termProgram = environment["TERM_PROGRAM"]?.lowercased() ?? ""
        let term = environment["TERM"]?.lowercased() ?? ""

        if termProgram == "ghostty" || term.contains("ghostty") {
            return .ghostty
        }

        let colorTerm = environment["COLORTERM"]?.lowercased() ?? ""
        let hasTrueColor = colorTerm == "truecolor" || colorTerm == "24bit"

        return TerminalCapabilities(
            trueColor: hasTrueColor,
            synchronizedOutput: false,
            kittyKeyboard: false,
            kittyGraphics: false,
            osc8Hyperlinks: false,
            osc52Clipboard: false
        )
    }
}
