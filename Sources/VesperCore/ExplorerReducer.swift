public enum ExplorerEffect: Sendable, Equatable {
    case loadDirectory(String)
    case loadParent(String)
    case loadPreview(FileEntry?)
    case copyPaths([String], destinationDirectory: String)
    case movePaths([String], destinationDirectory: String)
    case trashPaths([String])
    case openFile(String)
    case revealInFinder([String])
    case syncSystemClipboard([String])
}

public enum ExplorerReducer {
    public static func reduce(
        state: inout ExplorerState,
        action: ExplorerAction
    ) -> [ExplorerEffect] {
        switch action {
        case .moveSelection(let delta):
            return moveSelection(state: &state, delta: delta)

        case .selectFirst:
            return selectIndex(state: &state, target: 0)

        case .selectLast:
            guard !state.visibleEntries.isEmpty else { return [] }
            return selectIndex(state: &state, target: state.visibleEntries.count - 1)

        case .pageUp:
            return moveSelection(state: &state, delta: -state.viewportHeight)

        case .pageDown:
            return moveSelection(state: &state, delta: state.viewportHeight)

        case .enterSelected:
            guard let selected = state.selectedEntry else { return [] }
            if selected.isNavigableDirectory {
                state.selectionMemory[state.currentPath] = selected.name
                let previousPath = state.currentPath
                let previousRawEntries = state.rawEntries
                return navigate(
                    state: &state,
                    to: selected.fullPath,
                    reusedParentPath: previousPath,
                    reusedParentRawEntries: previousRawEntries
                )
            }
            return [.openFile(selected.fullPath)]

        case .goToParent:
            guard let parent = state.parentPath else { return [] }
            if let currentSelected = state.selectedEntry {
                state.selectionMemory[state.currentPath] = currentSelected.name
            }
            if let leavingName = ExplorerState.lastPathComponent(of: state.currentPath) {
                state.selectionMemory[parent] = leavingName
            }
            return navigate(state: &state, to: parent)

        case .jumpToPath(let targetPath):
            if let currentSelected = state.selectedEntry {
                state.selectionMemory[state.currentPath] = currentSelected.name
            }
            return navigate(state: &state, to: targetPath)

        case .toggleHidden:
            state.showHidden.toggle()
            recomputeVisibleEntries(state: &state, preferredName: state.selectedEntry?.name)
            recomputeParentEntries(state: &state)
            state.previewEntries = []
            return [.loadPreview(state.selectedEntry)]

        case .cycleSortKey:
            let allKeys = SortKey.allCases
            if let idx = allKeys.firstIndex(of: state.sortOptions.key) {
                state.sortOptions.key = allKeys[(idx + 1) % allKeys.count]
            }
            recomputeVisibleEntries(state: &state, preferredName: state.selectedEntry?.name)
            recomputeParentEntries(state: &state)
            state.previewEntries = []
            return [.loadPreview(state.selectedEntry)]

        case .toggleSortDirection:
            state.sortOptions.ascending.toggle()
            recomputeVisibleEntries(state: &state, preferredName: state.selectedEntry?.name)
            recomputeParentEntries(state: &state)
            state.previewEntries = []
            return [.loadPreview(state.selectedEntry)]

        case .toggleMark:
            guard let selected = state.selectedEntry else { return [] }
            if state.markedPaths.contains(selected.fullPath) {
                state.markedPaths.remove(selected.fullPath)
            } else {
                state.markedPaths.insert(selected.fullPath)
            }
            return []

        case .clearMarks:
            state.markedPaths.removeAll()
            return []

        case .openFilter:
            if case .filter = state.mode {
                return []
            }
            state.mode = .filter(query: "")
            return []

        case .updateFilter(let query):
            let previousName = state.selectedEntry?.name
            state.mode = .filter(query: query)
            recomputeVisibleEntries(state: &state, preferredName: previousName)
            state.previewEntries = []
            return [.loadPreview(state.selectedEntry)]

        case .confirmFilter:
            let chosenName = state.selectedEntry?.name
            state.mode = .normal
            recomputeVisibleEntries(state: &state, preferredName: chosenName)
            if let current = state.selectedEntry {
                state.selectionMemory[state.currentPath] = current.name
            }
            state.previewEntries = []
            return [.loadPreview(state.selectedEntry)]

        case .cancelFilter:
            let preferred = state.selectedEntry?.name ?? state.selectionMemory[state.currentPath]
            state.mode = .normal
            recomputeVisibleEntries(state: &state, preferredName: preferred)
            state.previewEntries = []
            return [.loadPreview(state.selectedEntry)]

        case .openHelp:
            state.mode = .help
            return []

        case .dismissModal:
            switch state.mode {
            case .filter:
                let preferred = state.selectedEntry?.name ?? state.selectionMemory[state.currentPath]
                state.mode = .normal
                recomputeVisibleEntries(state: &state, preferredName: preferred)
                state.previewEntries = []
                return [.loadPreview(state.selectedEntry)]
            case .help, .confirmTrash:
                state.mode = .normal
                return []
            case .normal:
                state.statusMessage = nil
                state.statusIsError = false
                if !state.markedPaths.isEmpty {
                    state.markedPaths.removeAll()
                }
                return []
            }

        case .yank:
            let targets = state.activeTargetPaths
            guard !targets.isEmpty else { return [] }
            state.clipboard = ClipboardState(mode: .copy, paths: targets)
            state.pendingCutPaths = []
            state.markedPaths.removeAll()
            state.statusMessage = "Yanked \(targets.count) item\(targets.count == 1 ? "" : "s")"
            state.statusIsError = false
            return [.syncSystemClipboard(targets)]

        case .cut:
            let targets = state.activeTargetPaths
            guard !targets.isEmpty else { return [] }
            state.clipboard = ClipboardState(mode: .cut, paths: targets)
            state.pendingCutPaths = []
            state.markedPaths.removeAll()
            state.statusMessage = "Cut \(targets.count) item\(targets.count == 1 ? "" : "s")"
            state.statusIsError = false
            return [.syncSystemClipboard(targets)]

        case .paste:
            guard let clipboard = state.clipboard, !clipboard.paths.isEmpty else { return [] }
            switch clipboard.mode {
            case .copy:
                return [.copyPaths(clipboard.paths, destinationDirectory: state.currentPath)]
            case .cut:
                let movablePaths = clipboard.paths.filter {
                    ExplorerState.parentDirectory(of: $0) != state.currentPath
                }
                guard !movablePaths.isEmpty else {
                    state.statusMessage = "Items already in current directory"
                    state.statusIsError = false
                    return []
                }
                state.pendingCutPaths = movablePaths
                return [.movePaths(movablePaths, destinationDirectory: state.currentPath)]
            }

        case .requestTrash:
            let targets = state.activeTargetPaths
            guard !targets.isEmpty else { return [] }
            state.mode = .confirmTrash(paths: targets)
            return []

        case .confirmTrash:
            guard case .confirmTrash(let paths) = state.mode, !paths.isEmpty else {
                return []
            }
            state.mode = .normal
            state.markedPaths.subtract(paths)
            return [.trashPaths(paths)]

        case .openSelected:
            guard let selected = state.selectedEntry else { return [] }
            return [.openFile(selected.fullPath)]

        case .revealSelected:
            let targets = state.activeTargetPaths
            guard !targets.isEmpty else { return [] }
            return [.revealInFinder(targets)]

        case .refresh:
            var effects: [ExplorerEffect] = [.loadDirectory(state.currentPath)]
            if let parent = state.parentPath {
                effects.append(.loadParent(parent))
            }
            effects.append(.loadPreview(state.selectedEntry))
            return effects

        case .directoryLoaded(let path, let entries):
            guard ExplorerState.normalizePath(path) == state.currentPath else {
                return []
            }
            let preferred = state.selectedEntry?.name ?? state.selectionMemory[state.currentPath]
            state.rawEntries = entries
            recomputeVisibleEntries(state: &state, preferredName: preferred)
            if let selected = state.selectedEntry {
                state.selectionMemory[state.currentPath] = selected.name
            }
            state.previewEntries = []
            return [.loadPreview(state.selectedEntry)]

        case .parentLoaded(let path, let entries):
            guard let parentPath = state.parentPath,
                  ExplorerState.normalizePath(path) == parentPath else {
                return []
            }
            state.rawParentEntries = entries
            recomputeParentEntries(state: &state)
            return []

        case .previewDirectoryLoaded(let path, let entries):
            guard let selected = state.selectedEntry,
                  ExplorerState.normalizePath(path) == ExplorerState.normalizePath(selected.fullPath) else {
                return []
            }
            state.previewEntries = state.sortOptions.apply(to: entries, showHidden: state.showHidden)
            return []

        case .directoryLoadFailed(let path, let message):
            guard ExplorerState.normalizePath(path) == state.currentPath else {
                return []
            }
            state.rawEntries = []
            state.visibleEntries = []
            state.previewEntries = []
            state.selectedIndex = 0
            state.scrollOffset = 0
            state.statusMessage = message
            state.statusIsError = true
            return [.loadPreview(nil)]

        case .operationCompleted(let message):
            if !state.pendingCutPaths.isEmpty {
                if var clipboard = state.clipboard, clipboard.mode == .cut {
                    let movedSet = Set(state.pendingCutPaths.map { ExplorerState.normalizePath($0) })
                    clipboard.paths.removeAll { movedSet.contains(ExplorerState.normalizePath($0)) }
                    state.clipboard = clipboard.paths.isEmpty ? nil : clipboard
                }
                state.pendingCutPaths = []
            }
            state.statusMessage = message
            state.statusIsError = false
            var effects: [ExplorerEffect] = [.loadDirectory(state.currentPath)]
            if let parent = state.parentPath {
                effects.append(.loadParent(parent))
            }
            return effects

        case .operationFailed(let message):
            state.pendingCutPaths = []
            state.statusMessage = message
            state.statusIsError = true
            return []

        case .terminalResized(let cols, let rows):
            state.terminalCols = max(1, cols)
            state.terminalRows = max(1, rows)
            clampSelectionAndScroll(state: &state)
            return []

        case .quit:
            state.shouldQuit = true
            return []
        }
    }

    private static func moveSelection(
        state: inout ExplorerState,
        delta: Int
    ) -> [ExplorerEffect] {
        guard !state.visibleEntries.isEmpty else { return [] }
        return selectIndex(state: &state, target: state.selectedIndex + delta)
    }

    private static func selectIndex(
        state: inout ExplorerState,
        target: Int
    ) -> [ExplorerEffect] {
        guard !state.visibleEntries.isEmpty else { return [] }
        let previous = state.selectedIndex
        let clamped = min(max(0, target), state.visibleEntries.count - 1)
        state.selectedIndex = clamped
        clampSelectionAndScroll(state: &state)
        if let selected = state.selectedEntry {
            state.selectionMemory[state.currentPath] = selected.name
        }
        guard clamped != previous else { return [] }
        state.previewEntries = []
        return [.loadPreview(state.selectedEntry)]
    }

    private static func navigate(
        state: inout ExplorerState,
        to rawPath: String,
        reusedParentPath: String? = nil,
        reusedParentRawEntries: [FileEntry] = []
    ) -> [ExplorerEffect] {
        let normalized = ExplorerState.normalizePath(rawPath)
        let newParent = ExplorerState.parentDirectory(of: normalized)

        state.currentPath = normalized
        state.parentPath = newParent
        if let reusedParentPath, newParent == reusedParentPath {
            state.rawParentEntries = reusedParentRawEntries
            recomputeParentEntries(state: &state)
        } else {
            state.rawParentEntries = []
            state.parentEntries = []
        }
        state.rawEntries = []
        state.visibleEntries = []
        state.previewEntries = []
        state.selectedIndex = 0
        state.scrollOffset = 0
        state.mode = .normal
        state.statusMessage = nil
        state.statusIsError = false

        var effects: [ExplorerEffect] = [.loadDirectory(normalized)]
        if let newParent {
            effects.append(.loadParent(newParent))
        }
        effects.append(.loadPreview(nil))
        return effects
    }

    private static func recomputeParentEntries(state: inout ExplorerState) {
        state.parentEntries = state.sortOptions.apply(
            to: state.rawParentEntries,
            showHidden: state.showHidden
        )
    }

    private static func recomputeVisibleEntries(
        state: inout ExplorerState,
        preferredName: String?
    ) {
        let sorted = state.sortOptions.apply(to: state.rawEntries, showHidden: state.showHidden)
        if case .filter(let query) = state.mode, !query.isEmpty {
            state.visibleEntries = FuzzyMatcher.filter(query: query, entries: sorted).map(\.entry)
        } else {
            state.visibleEntries = sorted
        }

        if let preferredName,
           let matchedIndex = state.visibleEntries.firstIndex(where: { $0.name == preferredName }) {
            state.selectedIndex = matchedIndex
        } else if case .filter(let query) = state.mode, !query.isEmpty {
            state.selectedIndex = 0
        } else {
            state.selectedIndex = min(state.selectedIndex, max(0, state.visibleEntries.count - 1))
        }

        clampSelectionAndScroll(state: &state)
    }

    private static func clampSelectionAndScroll(state: inout ExplorerState) {
        guard !state.visibleEntries.isEmpty else {
            state.selectedIndex = 0
            state.scrollOffset = 0
            return
        }

        state.selectedIndex = min(max(0, state.selectedIndex), state.visibleEntries.count - 1)
        let height = state.viewportHeight

        if state.selectedIndex < state.scrollOffset {
            state.scrollOffset = state.selectedIndex
        } else if state.selectedIndex >= state.scrollOffset + height {
            state.scrollOffset = state.selectedIndex - height + 1
        }

        let maxOffset = max(0, state.visibleEntries.count - height)
        state.scrollOffset = min(max(0, state.scrollOffset), maxOffset)
    }
}
