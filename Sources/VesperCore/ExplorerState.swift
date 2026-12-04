public enum ExplorerMode: Sendable, Equatable {
    case normal
    case filter(query: String)
    case help
    case confirmTrash(paths: [String])
}

public enum ClipboardMode: Sendable, Equatable {
    case copy
    case cut
}

public struct ClipboardState: Sendable, Equatable {
    public var mode: ClipboardMode
    public var paths: [String]

    public init(mode: ClipboardMode, paths: [String]) {
        self.mode = mode
        self.paths = paths
    }
}

public struct ExplorerState: Sendable, Equatable {
    public var currentPath: String
    public var parentPath: String?
    public var rawParentEntries: [FileEntry]
    public var parentEntries: [FileEntry]
    public var rawEntries: [FileEntry]
    public var visibleEntries: [FileEntry]
    public var previewEntries: [FileEntry]
    public var selectedIndex: Int
    public var scrollOffset: Int
    public var selectionMemory: [String: String]
    public var markedPaths: Set<String>
    public var sortOptions: SortOptions
    public var showHidden: Bool
    public var mode: ExplorerMode
    public var clipboard: ClipboardState?
    public var pendingCutPaths: [String]
    public var statusMessage: String?
    public var statusIsError: Bool
    public var terminalCols: Int
    public var terminalRows: Int
    public var shouldQuit: Bool

    public init(
        currentPath: String,
        rawParentEntries: [FileEntry]? = nil,
        parentEntries: [FileEntry] = [],
        rawEntries: [FileEntry] = [],
        visibleEntries: [FileEntry] = [],
        previewEntries: [FileEntry] = [],
        selectedIndex: Int = 0,
        scrollOffset: Int = 0,
        selectionMemory: [String: String] = [:],
        markedPaths: Set<String> = [],
        sortOptions: SortOptions = .default,
        showHidden: Bool = false,
        mode: ExplorerMode = .normal,
        clipboard: ClipboardState? = nil,
        pendingCutPaths: [String] = [],
        statusMessage: String? = nil,
        statusIsError: Bool = false,
        terminalCols: Int = 80,
        terminalRows: Int = 24,
        shouldQuit: Bool = false
    ) {
        let normalized = Self.normalizePath(currentPath)
        self.currentPath = normalized
        self.parentPath = Self.parentDirectory(of: normalized)
        self.rawParentEntries = rawParentEntries ?? parentEntries
        self.parentEntries = parentEntries
        self.rawEntries = rawEntries
        self.visibleEntries = visibleEntries
        self.previewEntries = previewEntries
        self.selectedIndex = selectedIndex
        self.scrollOffset = scrollOffset
        self.selectionMemory = selectionMemory
        self.markedPaths = markedPaths
        self.sortOptions = sortOptions
        self.showHidden = showHidden
        self.mode = mode
        self.clipboard = clipboard
        self.pendingCutPaths = pendingCutPaths
        self.statusMessage = statusMessage
        self.statusIsError = statusIsError
        self.terminalCols = terminalCols
        self.terminalRows = terminalRows
        self.shouldQuit = shouldQuit
    }

    public var selectedEntry: FileEntry? {
        guard visibleEntries.indices.contains(selectedIndex) else { return nil }
        return visibleEntries[selectedIndex]
    }

    public var activeTargetPaths: [String] {
        if !markedPaths.isEmpty {
            return markedPaths.sorted()
        }
        if let selected = selectedEntry {
            return [selected.fullPath]
        }
        return []
    }

    public var viewportHeight: Int {
        max(1, terminalRows - 2)
    }

    public static func normalizePath(_ path: String) -> String {
        guard !path.isEmpty else { return "" }
        let isAbsolute = path.hasPrefix("/")
        var components: [Substring] = []

        for part in path.split(separator: "/", omittingEmptySubsequences: true) {
            if part == "." {
                continue
            } else if part == ".." {
                if !components.isEmpty && components.last != ".." {
                    components.removeLast()
                } else if !isAbsolute {
                    components.append(part)
                }
            } else {
                components.append(part)
            }
        }

        if isAbsolute {
            return "/" + components.joined(separator: "/")
        }
        return components.isEmpty ? "." : components.joined(separator: "/")
    }

    public static func parentDirectory(of path: String) -> String? {
        let normalized = normalizePath(path)
        guard !normalized.isEmpty, normalized != "/" else { return nil }

        guard let lastSlash = normalized.lastIndex(of: "/") else {
            return nil
        }

        if lastSlash == normalized.startIndex {
            return "/"
        }
        return String(normalized[..<lastSlash])
    }

    public static func lastPathComponent(of path: String) -> String? {
        let normalized = normalizePath(path)
        guard !normalized.isEmpty, normalized != "/" else { return nil }
        guard let lastSlash = normalized.lastIndex(of: "/") else {
            return normalized
        }
        let next = normalized.index(after: lastSlash)
        guard next < normalized.endIndex else { return nil }
        return String(normalized[next...])
    }
}
