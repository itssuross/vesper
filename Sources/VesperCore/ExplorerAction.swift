public enum ExplorerAction: Sendable, Equatable {
    case moveSelection(Int)
    case selectFirst
    case selectLast
    case pageUp
    case pageDown
    case enterSelected
    case goToParent
    case jumpToPath(String)

    case toggleHidden
    case cycleSortKey
    case toggleSortDirection

    case toggleMark
    case clearMarks

    case openFilter
    case updateFilter(String)
    case confirmFilter
    case cancelFilter
    case openHelp
    case dismissModal

    case yank
    case cut
    case paste
    case requestTrash
    case confirmTrash
    case openSelected
    case revealSelected
    case refresh

    case directoryLoaded(path: String, entries: [FileEntry])
    case parentLoaded(path: String, entries: [FileEntry])
    case previewDirectoryLoaded(path: String, entries: [FileEntry])
    case directoryLoadFailed(path: String, message: String)
    case operationCompleted(message: String)
    case operationFailed(message: String)
    case terminalResized(cols: Int, rows: Int)

    case quit
}
