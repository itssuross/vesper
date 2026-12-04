import XCTest
import VesperCore

final class ExplorerReducerTests: XCTestCase {
    private func makeEntry(
        _ name: String,
        in dir: String = "/work",
        kind: EntryKind = .file,
        size: Int64 = 10,
        isHidden: Bool = false
    ) -> FileEntry {
        let prefix = dir == "/" ? "" : dir
        return FileEntry(
            name: name,
            fullPath: "\(prefix)/\(name)",
            kind: kind,
            size: size,
            isHidden: isHidden
        )
    }

    private func loadedState(
        path: String = "/work",
        entries: [FileEntry],
        rows: Int = 10
    ) -> ExplorerState {
        var state = ExplorerState(currentPath: path, terminalCols: 80, terminalRows: rows)
        _ = ExplorerReducer.reduce(state: &state, action: .directoryLoaded(path: path, entries: entries))
        return state
    }

    func testPurePathHelpers() {
        XCTAssertEqual(ExplorerState.normalizePath("/Users/dev//vesper/"), "/Users/dev/vesper")
        XCTAssertEqual(ExplorerState.normalizePath("/Users/dev/../vesper/./src"), "/Users/vesper/src")
        XCTAssertEqual(ExplorerState.normalizePath("///"), "/")

        XCTAssertNil(ExplorerState.parentDirectory(of: "/"))
        XCTAssertEqual(ExplorerState.parentDirectory(of: "/Users"), "/")
        XCTAssertEqual(ExplorerState.parentDirectory(of: "/Users/dev/vesper/"), "/Users/dev")
    }

    func testNavigationClampingAndScrollViewportTracking() {
        let entries = (1...12).map { makeEntry(String(format: "file%02d.txt", $0)) }
        var state = loadedState(entries: entries, rows: 6) // viewportHeight = 4

        XCTAssertEqual(state.selectedIndex, 0)
        XCTAssertEqual(state.scrollOffset, 0)

        let upAtTop = ExplorerReducer.reduce(state: &state, action: .moveSelection(-1))
        XCTAssertEqual(upAtTop, [])
        XCTAssertEqual(state.selectedIndex, 0)

        let pageDown = ExplorerReducer.reduce(state: &state, action: .pageDown)
        XCTAssertEqual(state.selectedIndex, 4)
        XCTAssertEqual(state.scrollOffset, 1)
        XCTAssertEqual(pageDown, [.loadPreview(entries[4])])

        let toLast = ExplorerReducer.reduce(state: &state, action: .selectLast)
        XCTAssertEqual(state.selectedIndex, 11)
        XCTAssertEqual(state.scrollOffset, 8) // 12 - 4
        XCTAssertEqual(toLast, [.loadPreview(entries[11])])

        let pastEnd = ExplorerReducer.reduce(state: &state, action: .moveSelection(5))
        XCTAssertEqual(pastEnd, [])
        XCTAssertEqual(state.selectedIndex, 11)

        _ = ExplorerReducer.reduce(state: &state, action: .terminalResized(cols: 100, rows: 12))
        XCTAssertEqual(state.viewportHeight, 10)
        XCTAssertEqual(state.scrollOffset, 2) // 12 - 10

        let toFirst = ExplorerReducer.reduce(state: &state, action: .selectFirst)
        XCTAssertEqual(state.selectedIndex, 0)
        XCTAssertEqual(state.scrollOffset, 0)
        XCTAssertEqual(toFirst, [.loadPreview(entries[0])])
    }

    func testSelectionMemoryAcrossEnterAndParentTransitions() {
        let rootEntries = [
            makeEntry("alpha", in: "/work", kind: .directory),
            makeEntry("beta", in: "/work", kind: .directory),
            makeEntry("readme.md", in: "/work", kind: .file),
        ]
        let betaEntries = [
            makeEntry("one.txt", in: "/work/beta"),
            makeEntry("two.txt", in: "/work/beta"),
            makeEntry("three.txt", in: "/work/beta"),
        ]

        var state = loadedState(path: "/work", entries: rootEntries)
        _ = ExplorerReducer.reduce(state: &state, action: .moveSelection(1)) // select "beta"
        XCTAssertEqual(state.selectedEntry?.name, "beta")

        let enterEffects = ExplorerReducer.reduce(state: &state, action: .enterSelected)
        XCTAssertEqual(state.currentPath, "/work/beta")
        XCTAssertEqual(state.parentPath, "/work")
        XCTAssertEqual(enterEffects, [.loadDirectory("/work/beta"), .loadParent("/work"), .loadPreview(nil)])

        _ = ExplorerReducer.reduce(state: &state, action: .directoryLoaded(path: "/work/beta", entries: betaEntries))
        _ = ExplorerReducer.reduce(state: &state, action: .moveSelection(2)) // select "two.txt" (sorted: one, three, two)
        let rememberedChild = state.selectedEntry?.name
        XCTAssertEqual(rememberedChild, "two.txt")

        let parentEffects = ExplorerReducer.reduce(state: &state, action: .goToParent)
        XCTAssertEqual(state.currentPath, "/work")
        XCTAssertEqual(parentEffects, [.loadDirectory("/work"), .loadParent("/"), .loadPreview(nil)])

        _ = ExplorerReducer.reduce(state: &state, action: .directoryLoaded(path: "/work", entries: rootEntries))
        XCTAssertEqual(state.selectedEntry?.name, "beta")

        _ = ExplorerReducer.reduce(state: &state, action: .enterSelected)
        _ = ExplorerReducer.reduce(state: &state, action: .directoryLoaded(path: "/work/beta", entries: betaEntries))
        XCTAssertEqual(state.selectedEntry?.name, "two.txt")
    }

    func testStaleAsyncResponsesAreIgnored() {
        let entries = [
            makeEntry("sub", in: "/work", kind: .directory),
            makeEntry("a.txt", in: "/work"),
        ]
        var state = loadedState(path: "/work", entries: entries)

        let staleDir = ExplorerReducer.reduce(
            state: &state,
            action: .directoryLoaded(path: "/other", entries: [makeEntry("ghost.txt", in: "/other")])
        )
        XCTAssertEqual(staleDir, [])
        XCTAssertEqual(state.visibleEntries.map(\.name), ["sub", "a.txt"])

        let staleParent = ExplorerReducer.reduce(
            state: &state,
            action: .parentLoaded(path: "/wrong-parent", entries: [makeEntry("x", in: "/wrong-parent")])
        )
        XCTAssertEqual(staleParent, [])
        XCTAssertTrue(state.parentEntries.isEmpty)

        let staleFailure = ExplorerReducer.reduce(
            state: &state,
            action: .directoryLoadFailed(path: "/other", message: "Permission denied")
        )
        XCTAssertEqual(staleFailure, [])
        XCTAssertEqual(state.visibleEntries.map(\.name), ["sub", "a.txt"])
        XCTAssertNil(state.statusMessage)
        XCTAssertFalse(state.statusIsError)
    }

    func testFilterUpdateConfirmAndCancelRestoration() {
        let entries = [
            makeEntry("ExplorerReducer.swift"),
            makeEntry("FuzzyMatcher.swift"),
            makeEntry("Keymap.swift"),
        ]
        var state = loadedState(entries: entries)

        _ = ExplorerReducer.reduce(state: &state, action: .openFilter)
        XCTAssertEqual(state.mode, .filter(query: ""))

        let filterEffects = ExplorerReducer.reduce(state: &state, action: .updateFilter("fm"))
        XCTAssertEqual(state.mode, .filter(query: "fm"))
        XCTAssertEqual(state.visibleEntries.map(\.name), ["FuzzyMatcher.swift"])
        XCTAssertEqual(state.selectedEntry?.name, "FuzzyMatcher.swift")
        XCTAssertEqual(filterEffects, [.loadPreview(entries[1])])

        let cancelEffects = ExplorerReducer.reduce(state: &state, action: .cancelFilter)
        XCTAssertEqual(state.mode, .normal)
        XCTAssertEqual(state.visibleEntries.count, 3)
        XCTAssertEqual(state.selectedEntry?.name, "FuzzyMatcher.swift")
        XCTAssertEqual(cancelEffects, [.loadPreview(entries[1])])

        _ = ExplorerReducer.reduce(state: &state, action: .updateFilter("km"))
        XCTAssertEqual(state.selectedEntry?.name, "Keymap.swift")
        _ = ExplorerReducer.reduce(state: &state, action: .confirmFilter)
        XCTAssertEqual(state.mode, .normal)
        XCTAssertEqual(state.visibleEntries.count, 3)
        XCTAssertEqual(state.selectedEntry?.name, "Keymap.swift")
    }

    func testViewAndSortTogglesPreserveSelection() {
        let entries = [
            makeEntry(".secret", size: 1, isHidden: true),
            makeEntry("alpha.txt", size: 300),
            makeEntry("beta.txt", size: 100),
        ]
        var state = loadedState(entries: entries)
        _ = ExplorerReducer.reduce(state: &state, action: .moveSelection(1))
        XCTAssertEqual(state.selectedEntry?.name, "beta.txt")

        _ = ExplorerReducer.reduce(state: &state, action: .toggleHidden)
        XCTAssertTrue(state.showHidden)
        XCTAssertEqual(state.visibleEntries.map(\.name), [".secret", "alpha.txt", "beta.txt"])
        XCTAssertEqual(state.selectedEntry?.name, "beta.txt")

        _ = ExplorerReducer.reduce(state: &state, action: .cycleSortKey) // .size
        XCTAssertEqual(state.sortOptions.key, .size)
        XCTAssertEqual(state.visibleEntries.map(\.name), [".secret", "beta.txt", "alpha.txt"])
        XCTAssertEqual(state.selectedEntry?.name, "beta.txt")

        _ = ExplorerReducer.reduce(state: &state, action: .toggleSortDirection) // descending
        XCTAssertFalse(state.sortOptions.ascending)
        XCTAssertEqual(state.visibleEntries.map(\.name), ["alpha.txt", "beta.txt", ".secret"])
        XCTAssertEqual(state.selectedEntry?.name, "beta.txt")
    }

    func testMarksYankCutAndPasteEffects() {
        let entries = [
            makeEntry("a.txt"),
            makeEntry("b.txt"),
            makeEntry("c.txt"),
        ]
        var state = loadedState(entries: entries)

        _ = ExplorerReducer.reduce(state: &state, action: .toggleMark) // mark a.txt
        _ = ExplorerReducer.reduce(state: &state, action: .moveSelection(2))
        _ = ExplorerReducer.reduce(state: &state, action: .toggleMark) // mark c.txt
        XCTAssertEqual(state.activeTargetPaths, ["/work/a.txt", "/work/c.txt"])

        let yankEffects = ExplorerReducer.reduce(state: &state, action: .yank)
        XCTAssertEqual(yankEffects, [.syncSystemClipboard(["/work/a.txt", "/work/c.txt"])])
        XCTAssertEqual(state.clipboard, ClipboardState(mode: .copy, paths: ["/work/a.txt", "/work/c.txt"]))
        XCTAssertTrue(state.markedPaths.isEmpty)

        let pasteCopy = ExplorerReducer.reduce(state: &state, action: .paste)
        XCTAssertEqual(pasteCopy, [.copyPaths(["/work/a.txt", "/work/c.txt"], destinationDirectory: "/work")])
        XCTAssertNotNil(state.clipboard)

        let cutEffects = ExplorerReducer.reduce(state: &state, action: .cut)
        XCTAssertEqual(cutEffects, [.syncSystemClipboard(["/work/c.txt"])])
        XCTAssertEqual(state.clipboard, ClipboardState(mode: .cut, paths: ["/work/c.txt"]))

        let sameDirPaste = ExplorerReducer.reduce(state: &state, action: .paste)
        XCTAssertEqual(sameDirPaste, [])
        XCTAssertEqual(state.clipboard, ClipboardState(mode: .cut, paths: ["/work/c.txt"]))

        _ = ExplorerReducer.reduce(state: &state, action: .jumpToPath("/dest"))
        let pasteMove = ExplorerReducer.reduce(state: &state, action: .paste)
        XCTAssertEqual(pasteMove, [.movePaths(["/work/c.txt"], destinationDirectory: "/dest")])
        XCTAssertEqual(state.clipboard, ClipboardState(mode: .cut, paths: ["/work/c.txt"]))

        _ = ExplorerReducer.reduce(state: &state, action: .operationFailed(message: "Move failed: Permission denied"))
        XCTAssertEqual(state.clipboard, ClipboardState(mode: .cut, paths: ["/work/c.txt"]))

        // Unrelated operation completion while no move is pending must not wipe the cut clipboard.
        _ = ExplorerReducer.reduce(state: &state, action: .operationCompleted(message: "Moved 1 item to Trash"))
        XCTAssertEqual(state.clipboard, ClipboardState(mode: .cut, paths: ["/work/c.txt"]))

        let retryMove = ExplorerReducer.reduce(state: &state, action: .paste)
        XCTAssertEqual(retryMove, [.movePaths(["/work/c.txt"], destinationDirectory: "/dest")])
        _ = ExplorerReducer.reduce(state: &state, action: .operationCompleted(message: "Moved 1 item"))
        XCTAssertNil(state.clipboard)
    }

    func testTwoStepTrashConfirmationAndDismissal() {
        let entries = [makeEntry("delete_me.txt")]
        var state = loadedState(entries: entries)

        // Confirming without requesting first is a no-op.
        XCTAssertEqual(ExplorerReducer.reduce(state: &state, action: .confirmTrash), [])

        let req = ExplorerReducer.reduce(state: &state, action: .requestTrash)
        XCTAssertEqual(req, [])
        XCTAssertEqual(state.mode, .confirmTrash(paths: ["/work/delete_me.txt"]))

        let dismissed = ExplorerReducer.reduce(state: &state, action: .dismissModal)
        XCTAssertEqual(dismissed, [])
        XCTAssertEqual(state.mode, .normal)

        _ = ExplorerReducer.reduce(state: &state, action: .requestTrash)
        let confirmed = ExplorerReducer.reduce(state: &state, action: .confirmTrash)
        XCTAssertEqual(state.mode, .normal)
        XCTAssertEqual(confirmed, [.trashPaths(["/work/delete_me.txt"])])
    }

    func testOperationCompletedAndQuit() {
        var state = loadedState(path: "/work/sub", entries: [])
        let opEffects = ExplorerReducer.reduce(state: &state, action: .operationCompleted(message: "Copied 1 item"))
        XCTAssertEqual(state.statusMessage, "Copied 1 item")
        XCTAssertEqual(opEffects, [.loadDirectory("/work/sub"), .loadParent("/work")])

        _ = ExplorerReducer.reduce(state: &state, action: .quit)
        XCTAssertTrue(state.shouldQuit)
    }

    func testEnterSelectedNavigatesIntoDirectorySymlinksAndOpensPackageOrFileSymlinks() {
        let dirSymlink = FileEntry(
            name: "tmp",
            fullPath: "/tmp",
            kind: .symlink,
            isSymlink: true,
            symlinkTarget: "private/tmp",
            symlinkTargetKind: .directory
        )
        let appSymlink = FileEntry(
            name: "demo-link",
            fullPath: "/demo-link",
            kind: .symlink,
            isSymlink: true,
            isPackage: true,
            symlinkTarget: "Applications/Demo.app",
            symlinkTargetKind: .directory
        )
        let fileSymlink = FileEntry(
            name: "notes-link",
            fullPath: "/notes-link",
            kind: .symlink,
            isSymlink: true,
            symlinkTarget: "etc/hosts",
            symlinkTargetKind: .file
        )
        let brokenSymlink = FileEntry(
            name: "broken-link",
            fullPath: "/broken-link",
            kind: .symlink,
            isSymlink: true,
            symlinkTarget: "missing",
            symlinkTargetKind: nil,
            isBrokenSymlink: true
        )

        XCTAssertTrue(dirSymlink.isNavigableDirectory)
        XCTAssertFalse(appSymlink.isNavigableDirectory)
        XCTAssertFalse(fileSymlink.isNavigableDirectory)
        XCTAssertFalse(brokenSymlink.isNavigableDirectory)

        var state = loadedState(
            path: "/",
            entries: [dirSymlink, appSymlink, fileSymlink, brokenSymlink]
        )

        XCTAssertEqual(state.selectedEntry?.name, "tmp")
        let enterDirLink = ExplorerReducer.reduce(state: &state, action: .enterSelected)
        XCTAssertEqual(state.currentPath, "/tmp")
        XCTAssertEqual(state.parentPath, "/")
        XCTAssertEqual(enterDirLink, [.loadDirectory("/tmp"), .loadParent("/"), .loadPreview(nil)])

        var appState = loadedState(path: "/", entries: [appSymlink])
        let enterAppLink = ExplorerReducer.reduce(state: &appState, action: .enterSelected)
        XCTAssertEqual(appState.currentPath, "/")
        XCTAssertEqual(enterAppLink, [.openFile("/demo-link")])

        var fileState = loadedState(path: "/", entries: [fileSymlink])
        let enterFileLink = ExplorerReducer.reduce(state: &fileState, action: .enterSelected)
        XCTAssertEqual(fileState.currentPath, "/")
        XCTAssertEqual(enterFileLink, [.openFile("/notes-link")])
    }

    func testJumpToPathEmitsLoadPreviewNilAndClearsErrorState() {
        var state = loadedState(path: "/work", entries: [makeEntry("a.txt")])
        state.statusMessage = "Copy failed"
        state.statusIsError = true

        let jumpEffects = ExplorerReducer.reduce(state: &state, action: .jumpToPath("/"))
        XCTAssertEqual(jumpEffects, [.loadDirectory("/"), .loadPreview(nil)])
        XCTAssertTrue(state.rawEntries.isEmpty)
        XCTAssertTrue(state.visibleEntries.isEmpty)
        XCTAssertNil(state.statusMessage)
        XCTAssertFalse(state.statusIsError)
    }

    func testViewAndSortTogglesSynchronizeParentEntries() {
        let parentRaw = [
            makeEntry(".config", in: "/Users/dev", kind: .directory, size: 0, isHidden: true),
            makeEntry("alpha.txt", in: "/Users/dev", kind: .file, size: 300),
            makeEntry("beta.txt", in: "/Users/dev", kind: .file, size: 100),
        ]
        let childRaw = [
            makeEntry(".env", in: "/Users/dev/.config", kind: .file, size: 10, isHidden: true),
            makeEntry("big.toml", in: "/Users/dev/.config", kind: .file, size: 500),
            makeEntry("small.toml", in: "/Users/dev/.config", kind: .file, size: 50),
        ]

        var state = ExplorerState(currentPath: "/Users/dev/.config")
        _ = ExplorerReducer.reduce(state: &state, action: .parentLoaded(path: "/Users/dev", entries: parentRaw))
        _ = ExplorerReducer.reduce(state: &state, action: .directoryLoaded(path: "/Users/dev/.config", entries: childRaw))

        XCTAssertEqual(state.parentEntries.map(\.name), ["alpha.txt", "beta.txt"])
        XCTAssertEqual(state.visibleEntries.map(\.name), ["big.toml", "small.toml"])

        _ = ExplorerReducer.reduce(state: &state, action: .toggleHidden)
        XCTAssertTrue(state.showHidden)
        XCTAssertEqual(state.parentEntries.map(\.name), [".config", "alpha.txt", "beta.txt"])
        XCTAssertEqual(state.visibleEntries.map(\.name), [".env", "big.toml", "small.toml"])

        _ = ExplorerReducer.reduce(state: &state, action: .cycleSortKey) // .size ascending
        XCTAssertEqual(state.sortOptions.key, .size)
        XCTAssertEqual(state.parentEntries.map(\.name), [".config", "beta.txt", "alpha.txt"])
        XCTAssertEqual(state.visibleEntries.map(\.name), [".env", "small.toml", "big.toml"])

        _ = ExplorerReducer.reduce(state: &state, action: .toggleSortDirection) // .size descending
        XCTAssertFalse(state.sortOptions.ascending)
        XCTAssertEqual(state.parentEntries.map(\.name), [".config", "alpha.txt", "beta.txt"])
        XCTAssertEqual(state.visibleEntries.map(\.name), ["big.toml", "small.toml", ".env"])
    }

    func testClearMarksAndEscapeInNormalModeClearCrossDirectoryMarks() {
        var state = loadedState(
            path: "/dirA",
            entries: [makeEntry("one.txt", in: "/dirA"), makeEntry("two.txt", in: "/dirA")]
        )
        _ = ExplorerReducer.reduce(state: &state, action: .toggleMark)
        _ = ExplorerReducer.reduce(state: &state, action: .jumpToPath("/dirB"))
        _ = ExplorerReducer.reduce(state: &state, action: .directoryLoaded(path: "/dirB", entries: [makeEntry("b.txt", in: "/dirB")]))
        XCTAssertEqual(state.markedPaths, ["/dirA/one.txt"])

        _ = ExplorerReducer.reduce(state: &state, action: .clearMarks)
        XCTAssertTrue(state.markedPaths.isEmpty)

        state.markedPaths = ["/dirA/one.txt", "/dirA/two.txt"]
        state.statusMessage = "Move failed"
        state.statusIsError = true

        // Esc in a modal dismisses only the modal without clearing marks.
        _ = ExplorerReducer.reduce(state: &state, action: .openHelp)
        _ = ExplorerReducer.reduce(state: &state, action: .dismissModal)
        XCTAssertEqual(state.mode, .normal)
        XCTAssertEqual(state.markedPaths.count, 2)

        // Esc in normal mode clears both status message and cross-directory marks.
        let escEffects = ExplorerReducer.reduce(state: &state, action: .dismissModal)
        XCTAssertEqual(escEffects, [])
        XCTAssertTrue(state.markedPaths.isEmpty)
        XCTAssertNil(state.statusMessage)
        XCTAssertFalse(state.statusIsError)
    }

    func testDirectoryLoadFailedClearsStaleEntriesAndSetsErrorSeverity() {
        let entries = [
            makeEntry("a.txt", in: "/work"),
            makeEntry("b.txt", in: "/work"),
            makeEntry("c.txt", in: "/work"),
        ]
        var state = loadedState(path: "/work", entries: entries, rows: 4)
        _ = ExplorerReducer.reduce(state: &state, action: .moveSelection(2))
        XCTAssertEqual(state.selectedIndex, 2)
        XCTAssertGreaterThan(state.scrollOffset, 0)

        let failEffects = ExplorerReducer.reduce(
            state: &state,
            action: .directoryLoadFailed(path: "/work", message: "Permission denied")
        )
        XCTAssertEqual(failEffects, [.loadPreview(nil)])
        XCTAssertTrue(state.rawEntries.isEmpty)
        XCTAssertTrue(state.visibleEntries.isEmpty)
        XCTAssertEqual(state.selectedIndex, 0)
        XCTAssertEqual(state.scrollOffset, 0)
        XCTAssertEqual(state.statusMessage, "Permission denied")
        XCTAssertTrue(state.statusIsError)

        _ = ExplorerReducer.reduce(state: &state, action: .operationFailed(message: "Copy failed"))
        XCTAssertEqual(state.statusMessage, "Copy failed")
        XCTAssertTrue(state.statusIsError)

        _ = ExplorerReducer.reduce(state: &state, action: .operationCompleted(message: "Copied 1 item"))
        XCTAssertEqual(state.statusMessage, "Copied 1 item")
        XCTAssertFalse(state.statusIsError)
    }
}
