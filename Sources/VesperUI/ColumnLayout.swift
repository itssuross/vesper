public struct ColumnLayout: Sendable, Equatable {
    public let parent: Int
    public let current: Int
    public let preview: Int

    public init(parent: Int, current: Int, preview: Int) {
        self.parent = parent
        self.current = current
        self.preview = preview
    }

    public init(cols: Int) {
        guard cols > 0 else {
            self.init(parent: 0, current: 0, preview: 0)
            return
        }

        if cols < 40 {
            self.init(parent: 0, current: cols, preview: 0)
        } else if cols < 80 {
            let current = cols / 2
            self.init(parent: 0, current: current, preview: cols - current)
        } else {
            let parent = cols / 6
            let current = cols / 3
            self.init(parent: parent, current: current, preview: cols - parent - current)
        }
    }

    public var totalWidth: Int {
        parent + current + preview
    }
}
