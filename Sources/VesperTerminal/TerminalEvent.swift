public struct TerminalModifiers: OptionSet, Sendable, Equatable, Hashable {
    public let rawValue: UInt8

    public init(rawValue: UInt8) {
        self.rawValue = rawValue
    }

    // Bit positions align with Kitty Keyboard Protocol (modifier - 1) bitmask.
    public static let shift    = TerminalModifiers(rawValue: 1 << 0)
    public static let alt      = TerminalModifiers(rawValue: 1 << 1)
    public static let control  = TerminalModifiers(rawValue: 1 << 2)
    public static let superKey = TerminalModifiers(rawValue: 1 << 3)
}

public enum TerminalKeyCode: Sendable, Equatable, Hashable {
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

public struct TerminalKey: Sendable, Equatable, Hashable {
    public let code: TerminalKeyCode
    public let modifiers: TerminalModifiers

    public init(code: TerminalKeyCode, modifiers: TerminalModifiers = []) {
        self.code = code
        self.modifiers = modifiers
    }
}

public enum MouseButton: Sendable, Equatable, Hashable {
    case left
    case middle
    case right
    case wheelUp
    case wheelDown
    case none
}

public enum MouseAction: Sendable, Equatable, Hashable {
    case press
    case release
    case drag
    case move
    case scroll
}

public struct MouseEvent: Sendable, Equatable, Hashable {
    public let button: MouseButton
    public let action: MouseAction
    public let x: Int
    public let y: Int
    public let modifiers: TerminalModifiers

    public init(
        button: MouseButton,
        action: MouseAction,
        x: Int,
        y: Int,
        modifiers: TerminalModifiers = []
    ) {
        self.button = button
        self.action = action
        self.x = x
        self.y = y
        self.modifiers = modifiers
    }
}

public enum TerminalSignal: Sendable, Equatable {
    case resize(TerminalSize)
    case interrupt
    case terminate
    case suspend
    case resume
}

public enum TerminalEvent: Sendable, Equatable {
    case key(TerminalKey)
    case mouse(MouseEvent)
    case paste(String)
    case signal(TerminalSignal)
}
