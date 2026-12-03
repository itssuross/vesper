import VesperTerminal

public struct TextStyle: Sendable, Equatable {
    public let fg: TerminalColor
    public let bg: TerminalColor
    public let attrs: CellAttributes

    public init(
        fg: TerminalColor = .default,
        bg: TerminalColor = .default,
        attrs: CellAttributes = []
    ) {
        self.fg = fg
        self.bg = bg
        self.attrs = attrs
    }
}

public struct Theme: Sendable, Equatable {
    public let base: TextStyle
    public let border: TextStyle
    public let header: TextStyle
    public let headerBadge: TextStyle
    public let directory: TextStyle
    public let file: TextStyle
    public let symlink: TextStyle
    public let executable: TextStyle
    public let hidden: TextStyle
    public let marked: TextStyle
    public let selected: TextStyle
    public let parentSelected: TextStyle
    public let statusBar: TextStyle
    public let statusBadge: TextStyle
    public let statusError: TextStyle
    public let filterPrompt: TextStyle
    public let matchHighlight: TextStyle
    public let modalBorder: TextStyle
    public let modalFill: TextStyle
    public let modalTitle: TextStyle
    public let modalDanger: TextStyle
    public let previewText: TextStyle
    public let previewMuted: TextStyle

    public init(
        base: TextStyle,
        border: TextStyle,
        header: TextStyle,
        headerBadge: TextStyle,
        directory: TextStyle,
        file: TextStyle,
        symlink: TextStyle,
        executable: TextStyle,
        hidden: TextStyle,
        marked: TextStyle,
        selected: TextStyle,
        parentSelected: TextStyle,
        statusBar: TextStyle,
        statusBadge: TextStyle,
        statusError: TextStyle,
        filterPrompt: TextStyle,
        matchHighlight: TextStyle,
        modalBorder: TextStyle,
        modalFill: TextStyle,
        modalTitle: TextStyle,
        modalDanger: TextStyle,
        previewText: TextStyle,
        previewMuted: TextStyle
    ) {
        self.base = base
        self.border = border
        self.header = header
        self.headerBadge = headerBadge
        self.directory = directory
        self.file = file
        self.symlink = symlink
        self.executable = executable
        self.hidden = hidden
        self.marked = marked
        self.selected = selected
        self.parentSelected = parentSelected
        self.statusBar = statusBar
        self.statusBadge = statusBadge
        self.statusError = statusError
        self.filterPrompt = filterPrompt
        self.matchHighlight = matchHighlight
        self.modalBorder = modalBorder
        self.modalFill = modalFill
        self.modalTitle = modalTitle
        self.modalDanger = modalDanger
        self.previewText = previewText
        self.previewMuted = previewMuted
    }

    public static let native = Theme(
        base: TextStyle(fg: .default, bg: .default, attrs: []),
        border: TextStyle(fg: .default, bg: .default, attrs: [.dim]),
        header: TextStyle(fg: .default, bg: .default, attrs: [.bold]),
        headerBadge: TextStyle(fg: .ansi(4), bg: .default, attrs: [.bold]),
        directory: TextStyle(fg: .ansi(4), bg: .default, attrs: [.bold]),
        file: TextStyle(fg: .default, bg: .default, attrs: []),
        symlink: TextStyle(fg: .ansi(6), bg: .default, attrs: []),
        executable: TextStyle(fg: .ansi(2), bg: .default, attrs: []),
        hidden: TextStyle(fg: .default, bg: .default, attrs: [.dim]),
        marked: TextStyle(fg: .ansi(3), bg: .default, attrs: [.bold]),
        selected: TextStyle(fg: .default, bg: .default, attrs: [.reverse, .bold]),
        parentSelected: TextStyle(fg: .default, bg: .default, attrs: [.reverse]),
        statusBar: TextStyle(fg: .default, bg: .default, attrs: []),
        statusBadge: TextStyle(fg: .ansi(6), bg: .default, attrs: [.bold]),
        statusError: TextStyle(fg: .ansi(1), bg: .default, attrs: [.bold]),
        filterPrompt: TextStyle(fg: .ansi(3), bg: .default, attrs: [.bold]),
        matchHighlight: TextStyle(fg: .ansi(3), bg: .default, attrs: [.bold, .underline]),
        modalBorder: TextStyle(fg: .ansi(4), bg: .default, attrs: []),
        modalFill: TextStyle(fg: .default, bg: .default, attrs: []),
        modalTitle: TextStyle(fg: .default, bg: .default, attrs: [.bold]),
        modalDanger: TextStyle(fg: .ansi(1), bg: .default, attrs: [.bold]),
        previewText: TextStyle(fg: .default, bg: .default, attrs: []),
        previewMuted: TextStyle(fg: .default, bg: .default, attrs: [.dim])
    )

    public static let tokyoNight: Theme = {
        let bg = TerminalColor.rgb(0x1A, 0x1B, 0x26)
        let bgSurface = TerminalColor.rgb(0x24, 0x28, 0x3B)
        let bgSelect = TerminalColor.rgb(0x29, 0x2E, 0x42)
        let fg = TerminalColor.rgb(0xC0, 0xCA, 0xF5)
        let muted = TerminalColor.rgb(0x56, 0x5F, 0x89)
        let blue = TerminalColor.rgb(0x7A, 0xA2, 0xF7)
        let cyan = TerminalColor.rgb(0x7D, 0xCF, 0xFF)
        let green = TerminalColor.rgb(0x9E, 0xCE, 0x6A)
        let yellow = TerminalColor.rgb(0xE0, 0xAF, 0x68)
        let red = TerminalColor.rgb(0xF7, 0x76, 0x8E)

        return Theme(
            base: TextStyle(fg: fg, bg: bg, attrs: []),
            border: TextStyle(fg: muted, bg: bg, attrs: []),
            header: TextStyle(fg: fg, bg: bgSurface, attrs: [.bold]),
            headerBadge: TextStyle(fg: blue, bg: bgSurface, attrs: [.bold]),
            directory: TextStyle(fg: blue, bg: bg, attrs: [.bold]),
            file: TextStyle(fg: fg, bg: bg, attrs: []),
            symlink: TextStyle(fg: cyan, bg: bg, attrs: []),
            executable: TextStyle(fg: green, bg: bg, attrs: []),
            hidden: TextStyle(fg: muted, bg: bg, attrs: []),
            marked: TextStyle(fg: yellow, bg: bg, attrs: [.bold]),
            selected: TextStyle(fg: fg, bg: bgSelect, attrs: [.bold]),
            parentSelected: TextStyle(fg: fg, bg: bgSurface, attrs: []),
            statusBar: TextStyle(fg: fg, bg: bgSurface, attrs: []),
            statusBadge: TextStyle(fg: cyan, bg: bgSurface, attrs: [.bold]),
            statusError: TextStyle(fg: red, bg: bgSurface, attrs: [.bold]),
            filterPrompt: TextStyle(fg: yellow, bg: bgSurface, attrs: [.bold]),
            matchHighlight: TextStyle(fg: yellow, bg: bgSelect, attrs: [.bold, .underline]),
            modalBorder: TextStyle(fg: blue, bg: bgSurface, attrs: []),
            modalFill: TextStyle(fg: fg, bg: bgSurface, attrs: []),
            modalTitle: TextStyle(fg: blue, bg: bgSurface, attrs: [.bold]),
            modalDanger: TextStyle(fg: red, bg: bgSurface, attrs: [.bold]),
            previewText: TextStyle(fg: fg, bg: bg, attrs: []),
            previewMuted: TextStyle(fg: muted, bg: bg, attrs: [])
        )
    }()
}
