public struct KeyModifiers: OptionSet, Sendable, Equatable, Hashable {
    public let rawValue: UInt8

    public init(rawValue: UInt8) {
        self.rawValue = rawValue
    }

    public static let shift = KeyModifiers(rawValue: 1 << 0)
    public static let control = KeyModifiers(rawValue: 1 << 1)
    public static let alt = KeyModifiers(rawValue: 1 << 2)
    public static let superKey = KeyModifiers(rawValue: 1 << 3)
}

public enum KeyCode: Sendable, Equatable, Hashable {
    case character(Character)
    case enter
    case escape
    case tab
    case backtab
    case backspace
    case delete
    case up
    case down
    case left
    case right
    case home
    case end
    case pageUp
    case pageDown
    case function(UInt8)
}

public struct KeyEvent: Sendable, Equatable, Hashable {
    public let code: KeyCode
    public let modifiers: KeyModifiers

    public init(code: KeyCode, modifiers: KeyModifiers = []) {
        self.code = code
        self.modifiers = modifiers
    }
}
