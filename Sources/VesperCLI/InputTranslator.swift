import VesperCore
import VesperTerminal

public struct InputTranslator: Sendable {
    public let keymap: Keymap
    public private(set) var pendingSequence: [KeyEvent] = []

    public init(keymap: Keymap = .default) {
        self.keymap = keymap
    }

    public var pendingDisplay: String {
        guard !pendingSequence.isEmpty else { return "" }
        return pendingSequence.map(Self.formatKeyEvent).joined()
    }

    public mutating func clearPending() {
        pendingSequence.removeAll(keepingCapacity: true)
    }

    public mutating func translate(
        _ event: TerminalEvent,
        mode: ExplorerMode,
        homeDirectory: String?
    ) -> [ExplorerAction] {
        switch mode {
        case .normal:
            return translateNormal(event, homeDirectory: homeDirectory)

        case .filter(let query):
            clearPending()
            return translateFilter(event, query: query)

        case .help:
            clearPending()
            return translateHelp(event)

        case .confirmTrash:
            clearPending()
            return translateConfirmTrash(event)
        }
    }

    public static func mapModifiers(_ modifiers: TerminalModifiers) -> KeyModifiers {
        var result: KeyModifiers = []
        if modifiers.contains(.shift) { result.insert(.shift) }
        if modifiers.contains(.control) { result.insert(.control) }
        if modifiers.contains(.alt) { result.insert(.alt) }
        if modifiers.contains(.superKey) { result.insert(.superKey) }
        return result
    }

    public static func mapKey(_ key: TerminalKey) -> KeyEvent {
        let code: KeyCode
        switch key.code {
        case .character(let ch):
            code = .character(ch)
        case .enter:
            code = .enter
        case .escape:
            code = .escape
        case .tab:
            code = .tab
        case .backtab:
            code = .backtab
        case .backspace:
            code = .backspace
        case .delete:
            code = .delete
        case .up:
            code = .up
        case .down:
            code = .down
        case .left:
            code = .left
        case .right:
            code = .right
        case .home:
            code = .home
        case .end:
            code = .end
        case .pageUp:
            code = .pageUp
        case .pageDown:
            code = .pageDown
        case .function(let n):
            code = .function(n)
        }
        return KeyEvent(code: code, modifiers: mapModifiers(key.modifiers))
    }

    private mutating func translateNormal(
        _ event: TerminalEvent,
        homeDirectory: String?
    ) -> [ExplorerAction] {
        switch event {
        case .key(let terminalKey):
            let mapped = Self.normalizeForKeymap(Self.mapKey(terminalKey))
            pendingSequence.append(mapped)
            switch keymap.resolve(pendingSequence) {
            case .matched(let action):
                pendingSequence.removeAll(keepingCapacity: true)
                return [Self.expandAction(action, homeDirectory: homeDirectory)]
            case .pending:
                return []
            case .unmatched:
                pendingSequence.removeAll(keepingCapacity: true)
                return []
            }

        case .mouse(let mouse):
            guard mouse.action == .scroll else { return [] }
            switch mouse.button {
            case .wheelUp:
                return [.moveSelection(-3)]
            case .wheelDown:
                return [.moveSelection(3)]
            case .left, .middle, .right, .none:
                return []
            }

        case .paste, .signal:
            return []
        }
    }

    private func translateFilter(_ event: TerminalEvent, query: String) -> [ExplorerAction] {
        switch event {
        case .key(let key):
            let mods = Self.mapModifiers(key.modifiers)
            switch key.code {
            case .escape:
                return [.cancelFilter]
            case .enter:
                return [.confirmFilter]
            case .backspace:
                guard !query.isEmpty else { return [] }
                return [.updateFilter(String(query.dropLast()))]
            case .up:
                return [.moveSelection(-1)]
            case .down:
                return [.moveSelection(1)]
            case .character(let ch):
                if mods == .control {
                    if ch == "p" || ch == "P" {
                        return [.moveSelection(-1)]
                    }
                    if ch == "n" || ch == "N" {
                        return [.moveSelection(1)]
                    }
                    return []
                }
                guard mods.isDisjoint(with: [.control, .alt, .superKey]) else {
                    return []
                }
                guard Self.isPrintableCharacter(ch) else {
                    return []
                }
                let appended = Self.applyShiftIfNeeded(ch, shift: mods.contains(.shift))
                return [.updateFilter(query + String(appended))]
            default:
                return []
            }

        case .paste(let text):
            let sanitized = text.filter(Self.isPrintableCharacter)
            guard !sanitized.isEmpty else { return [] }
            return [.updateFilter(query + sanitized)]

        case .mouse, .signal:
            return []
        }
    }

    private func translateHelp(_ event: TerminalEvent) -> [ExplorerAction] {
        guard case .key(let key) = event else { return [] }
        let mods = Self.mapModifiers(key.modifiers)
        guard mods.isDisjoint(with: [.control, .alt, .superKey]) else { return [] }

        switch key.code {
        case .escape, .enter:
            return [.dismissModal]
        case .character("?"), .character("q"), .character(" "):
            return [.dismissModal]
        default:
            return []
        }
    }

    private func translateConfirmTrash(_ event: TerminalEvent) -> [ExplorerAction] {
        guard case .key(let key) = event else { return [] }
        let mods = Self.mapModifiers(key.modifiers)
        guard mods.isDisjoint(with: [.control, .alt, .superKey]) else { return [] }

        switch key.code {
        case .enter, .character("y"), .character("Y"):
            return [.confirmTrash]
        case .escape, .character("n"), .character("N"):
            return [.dismissModal]
        default:
            return []
        }
    }

    private static func normalizeForKeymap(_ event: KeyEvent) -> KeyEvent {
        // Kitty CSI u may report `.shift` alongside printable characters; Keymap binds shifted glyphs directly.
        guard event.modifiers == .shift, case .character(let ch) = event.code else {
            return event
        }
        return KeyEvent(code: .character(applyShiftIfNeeded(ch, shift: true)), modifiers: [])
    }

    private static func applyShiftIfNeeded(_ ch: Character, shift: Bool) -> Character {
        guard shift, ch.isASCII, ch.isLowercase else { return ch }
        return Character(ch.uppercased())
    }

    private static func isPrintableCharacter(_ ch: Character) -> Bool {
        guard !ch.isNewline else { return false }
        for scalar in ch.unicodeScalars {
            let v = scalar.value
            if v < 0x20 || v == 0x7F || (v >= 0x80 && v <= 0x9F) {
                return false
            }
            if (v >= 0xE000 && v <= 0xF8FF)
                || (v >= 0xF0000 && v <= 0xFFFFD)
                || (v >= 0x100000 && v <= 0x10FFFD) {
                return false
            }
        }
        return true
    }

    private static func expandAction(_ action: ExplorerAction, homeDirectory: String?) -> ExplorerAction {
        if case .jumpToPath("~") = action, let home = homeDirectory, !home.isEmpty {
            return .jumpToPath(home)
        }
        return action
    }

    private static func formatKeyEvent(_ event: KeyEvent) -> String {
        let base: String
        switch event.code {
        case .character(let ch):
            base = String(ch)
        case .enter:
            base = "Enter"
        case .escape:
            base = "Esc"
        case .tab:
            base = "Tab"
        case .backtab:
            base = "S-Tab"
        case .backspace:
            base = "BS"
        case .delete:
            base = "Del"
        case .up:
            base = "Up"
        case .down:
            base = "Down"
        case .left:
            base = "Left"
        case .right:
            base = "Right"
        case .home:
            base = "Home"
        case .end:
            base = "End"
        case .pageUp:
            base = "PgUp"
        case .pageDown:
            base = "PgDn"
        case .function(let n):
            base = "F\(n)"
        }

        var prefix = ""
        if event.modifiers.contains(.control) { prefix += "C-" }
        if event.modifiers.contains(.alt) { prefix += "M-" }
        if event.modifiers.contains(.superKey) { prefix += "S-" }
        if event.modifiers.contains(.shift) { prefix += "Shift-" }
        return prefix + base
    }
}
