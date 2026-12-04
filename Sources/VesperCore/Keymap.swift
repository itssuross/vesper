public enum KeyLookupResult: Sendable, Equatable {
    case matched(ExplorerAction)
    case pending
    case unmatched
}

public struct Keymap: Sendable, Equatable {
    private struct TrieNode: Sendable, Equatable {
        var action: ExplorerAction?
        var children: [KeyEvent: TrieNode] = [:]
    }

    private var root = TrieNode()

    public init(bindings: [([KeyEvent], ExplorerAction)] = []) {
        for (sequence, action) in bindings {
            bind(sequence, to: action)
        }
    }

    public mutating func bind(_ sequence: [KeyEvent], to action: ExplorerAction) {
        guard !sequence.isEmpty else { return }
        insert(sequence, index: 0, action: action, into: &root)
    }

    public func resolve(_ sequence: [KeyEvent]) -> KeyLookupResult {
        guard !sequence.isEmpty else { return .unmatched }

        var node = root
        for event in sequence {
            guard let next = node.children[event] else {
                return .unmatched
            }
            node = next
        }

        if let action = node.action {
            return .matched(action)
        }
        return node.children.isEmpty ? .unmatched : .pending
    }

    private func insert(
        _ sequence: [KeyEvent],
        index: Int,
        action: ExplorerAction,
        into node: inout TrieNode
    ) {
        let key = sequence[index]
        var child = node.children[key] ?? TrieNode()
        if index == sequence.count - 1 {
            child.action = action
        } else {
            insert(sequence, index: index + 1, action: action, into: &child)
        }
        node.children[key] = child
    }

    public static let `default`: Keymap = {
        func key(_ ch: Character, modifiers: KeyModifiers = []) -> KeyEvent {
            KeyEvent(code: .character(ch), modifiers: modifiers)
        }

        return Keymap(bindings: [
            ([key("j")], .moveSelection(1)),
            ([KeyEvent(code: .down)], .moveSelection(1)),
            ([key("k")], .moveSelection(-1)),
            ([KeyEvent(code: .up)], .moveSelection(-1)),
            ([key("l")], .enterSelected),
            ([KeyEvent(code: .right)], .enterSelected),
            ([KeyEvent(code: .enter)], .enterSelected),
            ([key("h")], .goToParent),
            ([KeyEvent(code: .left)], .goToParent),
            ([KeyEvent(code: .backspace)], .goToParent),
            ([key("G")], .selectLast),
            ([key("g"), key("g")], .selectFirst),
            ([key("u", modifiers: .control)], .pageUp),
            ([KeyEvent(code: .pageUp)], .pageUp),
            ([key("d", modifiers: .control)], .pageDown),
            ([KeyEvent(code: .pageDown)], .pageDown),
            ([key("g"), key("h")], .jumpToPath("~")),
            ([key("g"), key("r")], .jumpToPath("/")),

            ([key(".")], .toggleHidden),
            ([key("s")], .cycleSortKey),
            ([key("S")], .toggleSortDirection),
            ([key(" ")], .toggleMark),
            ([key("u")], .clearMarks),
            ([KeyEvent(code: .escape)], .dismissModal),
            ([key("/")], .openFilter),
            ([key("?")], .openHelp),
            ([key("r", modifiers: .control)], .refresh),

            ([key("y"), key("y")], .yank),
            ([key("d"), key("d")], .cut),
            ([key("p")], .paste),
            ([key("D")], .requestTrash),
            ([KeyEvent(code: .delete)], .requestTrash),
            ([key("o")], .openSelected),
            ([key("O")], .revealSelected),
            ([key("q")], .quit),
        ])
    }()
}
