import XCTest
import VesperCore
import VesperTerminal
import VesperUI

final class ExplorerViewTests: XCTestCase {
    private func sampleState(
        mode: ExplorerMode = .normal,
        cols: Int = 120,
        rows: Int = 30
    ) -> ExplorerState {
        let parentEntries = [
            FileEntry(name: "Documents", fullPath: "/Users/dev/Documents", kind: .directory, permissions: 0o755),
            FileEntry(name: "vesper", fullPath: "/Users/dev/vesper", kind: .directory, permissions: 0o755),
        ]
        let entries = [
            FileEntry(name: "Sources", fullPath: "/Users/dev/vesper/Sources", kind: .directory, permissions: 0o755),
            FileEntry(name: "README.md", fullPath: "/Users/dev/vesper/README.md", kind: .file, size: 2048, permissions: 0o644),
            FileEntry(name: "Package.swift", fullPath: "/Users/dev/vesper/Package.swift", kind: .file, size: 1536, permissions: 0o644),
        ]

        return ExplorerState(
            currentPath: "/Users/dev/vesper",
            parentEntries: parentEntries,
            rawEntries: entries,
            visibleEntries: entries,
            selectedIndex: 1,
            scrollOffset: 0,
            markedPaths: ["/Users/dev/vesper/Package.swift"],
            sortOptions: SortOptions(key: .name, ascending: true),
            showHidden: true,
            mode: mode,
            clipboard: ClipboardState(mode: .copy, paths: ["/Users/dev/vesper/README.md", "/Users/dev/vesper/Package.swift"]),
            statusMessage: "Copied 2 items",
            terminalCols: cols,
            terminalRows: rows
        )
    }

    private func renderANSI(
        cols: Int,
        rows: Int,
        context: RenderContext
    ) -> (ansi: String, output: RenderOutput) {
        var buffer = ScreenBuffer(cols: cols, rows: rows)
        let output = ExplorerView.render(into: &buffer, context: context)
        let bytes = buffer.renderDiff(capabilities: .ghostty)
        let ansi = String(decoding: bytes, as: UTF8.self)
        return (ansi, output)
    }

    func testThreeColumnSceneAt120x30() {
        let state = sampleState(mode: .normal, cols: 120, rows: 30)
        let preview = PreviewPaneModel.text(
            lines: ["# Vesper", "Native macOS terminal file explorer."],
            truncated: false
        )
        let context = RenderContext(
            state: state,
            preview: preview,
            theme: .native,
            icons: .unicode,
            homeDirectory: "/Users/dev",
            pendingKeys: "g"
        )

        let (ansi, output) = renderANSI(cols: 120, rows: 30, context: context)
        XCTAssertGreaterThan(output.layout.parent, 0)
        XCTAssertGreaterThan(output.layout.current, 0)
        XCTAssertGreaterThan(output.layout.preview, 0)
        XCTAssertEqual(output.layout.totalWidth + 2, 120)
        XCTAssertNil(output.imagePlacement)

        XCTAssertTrue(ansi.contains("~/vesper/README.md"))
        XCTAssertTrue(ansi.contains("M:1"))
        XCTAssertTrue(ansi.contains("name ↑"))
        XCTAssertTrue(ansi.contains("Documents"))
        XCTAssertTrue(ansi.contains("Package.swift"))
        XCTAssertTrue(ansi.contains("Native macOS terminal file explorer."))
        XCTAssertTrue(ansi.contains("-rw-r--r-- 2.0 K"))
        XCTAssertTrue(ansi.contains("Copied 2 items"))
        XCTAssertTrue(ansi.contains("YANK:2"))
        XCTAssertTrue(ansi.contains("2/3"))
    }

    func testTwoColumnSceneAt70x20() {
        let state = sampleState(mode: .normal, cols: 70, rows: 20)
        let preview = PreviewPaneModel.directory(
            entries: [
                FileEntry(name: "VesperUI", fullPath: "/Users/dev/vesper/Sources/VesperUI", kind: .directory),
            ],
            totalCount: 5
        )
        let context = RenderContext(state: state, preview: preview, homeDirectory: "/Users/dev")

        let (ansi, output) = renderANSI(cols: 70, rows: 20, context: context)
        XCTAssertEqual(output.layout.parent, 0)
        XCTAssertGreaterThan(output.layout.current, 0)
        XCTAssertGreaterThan(output.layout.preview, 0)
        XCTAssertEqual(output.layout.totalWidth + 1, 70)
        XCTAssertTrue(ansi.contains("README.md"))
        XCTAssertTrue(ansi.contains("VesperUI/"))
        XCTAssertTrue(ansi.contains("4 more"))
    }

    func testOneColumnAndTinyTerminalsDoNotCrash() {
        let state32 = sampleState(mode: .normal, cols: 32, rows: 12)
        let imagePreview = PreviewPaneModel.image(
            pixelWidth: 800,
            pixelHeight: 600,
            metadataLines: ["800×600 PNG"]
        )
        let (_, output32) = renderANSI(
            cols: 32,
            rows: 12,
            context: RenderContext(state: state32, preview: imagePreview)
        )
        XCTAssertEqual(output32.layout.parent, 0)
        XCTAssertEqual(output32.layout.current, 32)
        XCTAssertEqual(output32.layout.preview, 0)
        XCTAssertNil(output32.imagePlacement)

        let stateTiny = sampleState(mode: .help, cols: 4, rows: 3)
        let (_, outputTiny) = renderANSI(
            cols: 4,
            rows: 3,
            context: RenderContext(state: stateTiny, preview: imagePreview)
        )
        XCTAssertNil(outputTiny.imagePlacement)

        let (_, outputDegenerate) = renderANSI(
            cols: 2,
            rows: 2,
            context: RenderContext(state: stateTiny, preview: imagePreview)
        )
        XCTAssertNil(outputDegenerate.imagePlacement)
    }

    func testFilterPromptRendering() {
        var state = sampleState(mode: .filter(query: "read"), cols: 120, rows: 30)
        state.visibleEntries = [state.rawEntries[1]]
        state.selectedIndex = 0

        let (ansi, _) = renderANSI(
            cols: 120,
            rows: 30,
            context: RenderContext(state: state, preview: .empty)
        )
        XCTAssertTrue(ansi.contains("/read_"))
        XCTAssertTrue(ansi.contains("1/3"))
    }

    func testImagePlacementAndModalSuppression() {
        let imagePreview = PreviewPaneModel.image(
            pixelWidth: 1024,
            pixelHeight: 768,
            metadataLines: ["1024×768 PNG", "240.0 K"]
        )

        let normalState = sampleState(mode: .normal, cols: 120, rows: 30)
        let (normalANSI, normalOut) = renderANSI(
            cols: 120,
            rows: 30,
            context: RenderContext(state: normalState, preview: imagePreview)
        )
        guard let placement = normalOut.imagePlacement else {
            return XCTFail("Expected non-nil imagePlacement in 3-column normal mode")
        }
        XCTAssertGreaterThanOrEqual(placement.width, 2)
        XCTAssertGreaterThanOrEqual(placement.height, 2)
        XCTAssertEqual(placement.y, 1)
        XCTAssertTrue(normalANSI.contains("1024×768 PNG"))

        let helpState = sampleState(mode: .help, cols: 120, rows: 30)
        let (helpANSI, helpOut) = renderANSI(
            cols: 120,
            rows: 30,
            context: RenderContext(state: helpState, preview: imagePreview)
        )
        XCTAssertNil(helpOut.imagePlacement)
        XCTAssertTrue(helpANSI.contains("Keybindings"))
        XCTAssertTrue(helpANSI.contains("Ctrl+u / d"))
        XCTAssertTrue(helpANSI.contains("Move to Trash"))

        let trashPaths = (1 ... 7).map { "/Users/dev/vesper/item\($0).txt" }
        let trashState = sampleState(mode: .confirmTrash(paths: trashPaths), cols: 120, rows: 30)
        let (trashANSI, trashOut) = renderANSI(
            cols: 120,
            rows: 30,
            context: RenderContext(state: trashState, preview: imagePreview)
        )
        XCTAssertNil(trashOut.imagePlacement)
        XCTAssertTrue(trashANSI.contains("Move 7 items to Trash?"))
        XCTAssertTrue(trashANSI.contains("item1.txt"))
        XCTAssertTrue(trashANSI.contains("… and 2 more"))
        XCTAssertTrue(trashANSI.contains("[y] Move to Trash"))
    }

    func testHighlightedFilterMatchWithOverflowZWJFilename() {
        let zwjEntry = FileEntry(
            name: "👨‍👩‍👧‍👦_report.txt",
            fullPath: "/Users/dev/vesper/👨‍👩‍👧‍👦_report.txt",
            kind: .file,
            size: 512,
            permissions: 0o644
        )
        var state = sampleState(mode: .filter(query: "rep"), cols: 100, rows: 20)
        state.rawEntries = [zwjEntry]
        state.visibleEntries = [zwjEntry]
        state.selectedIndex = 0

        var buffer = ScreenBuffer(cols: 100, rows: 20)
        // Seed previous frame with 'Z' to catch any skipped column from an orphaned continuation cell.
        for y in 0..<20 {
            buffer.writeString(x: 0, y: y, maxWidth: 100, text: String(repeating: "Z", count: 100))
        }
        _ = buffer.renderDiff(capabilities: .ghostty)

        _ = ExplorerView.render(
            into: &buffer,
            context: RenderContext(state: state, preview: .empty, theme: .tokyoNight, icons: .ascii)
        )

        for y in 0..<buffer.rows {
            for x in 0..<buffer.cols {
                if buffer.cell(x: x, y: y)?.width == 0 {
                    XCTAssertTrue(
                        x > 0 && buffer.cell(x: x - 1, y: y)?.width == 2,
                        "Orphaned continuation cell at (\(x), \(y))"
                    )
                }
            }
        }

        let diff = String(decoding: buffer.renderDiff(capabilities: .ghostty), as: UTF8.self)
        XCTAssertTrue(diff.contains("\u{FFFD}_"))
        XCTAssertTrue(diff.contains("ort.txt"))
        XCTAssertFalse(diff.contains("ZZZZ"))
    }

    private func cellString(_ cell: Cell?) -> String {
        guard let cell, cell.utf8Len > 0 else { return "" }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(Int(cell.utf8Len))
        for i in 0 ..< Int(cell.utf8Len) {
            bytes.append(cell.utf8[i])
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    private func rowString(_ buffer: borrowing ScreenBuffer, y: Int) -> String {
        var out = ""
        for x in 0 ..< buffer.cols {
            out.append(cellString(buffer.cell(x: x, y: y)))
        }
        return out
    }

    func testDirectorySelectionOmitsZeroBytesInStatusBarAndPadsVerticalDividers() {
        var state = sampleState(mode: .normal, cols: 120, rows: 30)
        state.selectedIndex = 0 // "Sources" directory
        state.statusMessage = nil

        var emptyBuffer = ScreenBuffer(cols: 120, rows: 30)
        let output = ExplorerView.render(
            into: &emptyBuffer,
            context: RenderContext(state: state, preview: .empty, theme: .native, icons: .unicode)
        )
        let statusLine = rowString(emptyBuffer, y: 29)
        XCTAssertTrue(statusLine.contains("drwxr-xr-x"))
        XCTAssertFalse(statusLine.contains("0 B"))

        // Parent and current directory columns reserve 1 blank padding column before vertical dividers.
        let parentDividerX = output.layout.parent
        let currentDividerX = output.layout.parent + 1 + output.layout.current
        XCTAssertEqual(cellString(emptyBuffer.cell(x: parentDividerX, y: 1)), "│")
        XCTAssertEqual(cellString(emptyBuffer.cell(x: parentDividerX - 1, y: 1)), " ")
        XCTAssertEqual(cellString(emptyBuffer.cell(x: parentDividerX - 2, y: 1)), "/")
        XCTAssertEqual(cellString(emptyBuffer.cell(x: currentDividerX, y: 1)), "│")
        XCTAssertEqual(cellString(emptyBuffer.cell(x: currentDividerX - 1, y: 1)), " ")
        XCTAssertEqual(cellString(emptyBuffer.cell(x: currentDividerX - 2, y: 1)), "/")

        var countedBuffer = ScreenBuffer(cols: 120, rows: 30)
        let dirPreview = PreviewPaneModel.directory(entries: [], totalCount: 12)
        _ = ExplorerView.render(
            into: &countedBuffer,
            context: RenderContext(state: state, preview: dirPreview, theme: .native, icons: .unicode)
        )
        let countedStatus = rowString(countedBuffer, y: 29)
        XCTAssertTrue(countedStatus.contains("drwxr-xr-x  12 items"))
        XCTAssertFalse(countedStatus.contains("0 B"))
    }

    func testHelpModalDocumentsClearMarksAndTrashModalShowsCrossDirectoryPathContext() {
        let helpState = sampleState(mode: .help, cols: 120, rows: 30)
        let (helpANSI, _) = renderANSI(
            cols: 120,
            rows: 30,
            context: RenderContext(state: helpState, preview: .empty)
        )
        XCTAssertTrue(helpANSI.contains("u / Esc"))
        XCTAssertTrue(helpANSI.contains("Clear marks"))

        let mixedTargets = [
            "/Users/dev/dirA/secret.txt",
            "/Users/dev/vesper/README.md",
        ]
        let trashState = sampleState(mode: .confirmTrash(paths: mixedTargets), cols: 120, rows: 30)
        let (trashANSI, _) = renderANSI(
            cols: 120,
            rows: 30,
            context: RenderContext(state: trashState, preview: .empty, homeDirectory: "/Users/dev")
        )
        XCTAssertTrue(trashANSI.contains("~/dirA/secret.txt"))
        XCTAssertTrue(trashANSI.contains("• README.md"))
    }

    func testStatusBarErrorUsesStatusErrorStyleAndPrioritizesErrorOnNarrowScreens() {
        let errorText = "Copy failed: Permission denied"
        var narrowState = sampleState(mode: .normal, cols: 45, rows: 20)
        narrowState.clipboard = nil
        narrowState.statusMessage = errorText
        narrowState.statusIsError = true

        let theme = Theme.tokyoNight
        var narrowBuffer = ScreenBuffer(cols: 45, rows: 20)
        _ = ExplorerView.render(
            into: &narrowBuffer,
            context: RenderContext(state: narrowState, preview: .empty, theme: theme, icons: .unicode)
        )

        let narrowStatus = rowString(narrowBuffer, y: 19)
        XCTAssertTrue(narrowStatus.contains(errorText))
        XCTAssertFalse(narrowStatus.contains("-rw-r--r--"))

        let errorStart = 1 // pad = 1 for cols >= 12
        for offset in 0 ..< errorText.count {
            let cell = narrowBuffer.cell(x: errorStart + offset, y: 19)
            XCTAssertEqual(cell?.foreground, theme.statusError.fg)
            XCTAssertEqual(cell?.background, theme.statusError.bg)
            XCTAssertEqual(cell?.attributes, theme.statusError.attrs)
        }

        var wideState = sampleState(mode: .normal, cols: 120, rows: 30)
        wideState.statusMessage = errorText
        wideState.statusIsError = true

        var wideBuffer = ScreenBuffer(cols: 120, rows: 30)
        _ = ExplorerView.render(
            into: &wideBuffer,
            context: RenderContext(state: wideState, preview: .empty, theme: theme, icons: .unicode)
        )
        let wideStatus = rowString(wideBuffer, y: 29)
        XCTAssertTrue(wideStatus.contains("-rw-r--r-- 2.0 K"))
        XCTAssertTrue(wideStatus.contains(errorText))

        let permsCell = wideBuffer.cell(x: 1, y: 29)
        XCTAssertEqual(permsCell?.foreground, theme.statusBar.fg)
        if let errRange = wideStatus.range(of: errorText) {
            let errCol = wideStatus.distance(from: wideStatus.startIndex, to: errRange.lowerBound)
            let errCell = wideBuffer.cell(x: errCol, y: 29)
            XCTAssertEqual(errCell?.foreground, theme.statusError.fg)
            XCTAssertEqual(errCell?.attributes, theme.statusError.attrs)
        } else {
            XCTFail("Expected wide status bar to include error message")
        }
    }
}
