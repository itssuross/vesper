import VesperCore
import VesperTerminal

public struct RenderContext: Sendable, Equatable {
    public let state: ExplorerState
    public let preview: PreviewPaneModel
    public let theme: Theme
    public let icons: IconSet
    public let homeDirectory: String?
    public let pendingKeys: String

    public init(
        state: ExplorerState,
        preview: PreviewPaneModel = .empty,
        theme: Theme = .native,
        icons: IconSet = .unicode,
        homeDirectory: String? = nil,
        pendingKeys: String = ""
    ) {
        self.state = state
        self.preview = preview
        self.theme = theme
        self.icons = icons
        self.homeDirectory = homeDirectory
        self.pendingKeys = pendingKeys
    }
}

public enum ExplorerView {
    public static func render(
        into buffer: inout ScreenBuffer,
        context: RenderContext
    ) -> RenderOutput {
        let theme = context.theme
        buffer.clear(fg: theme.base.fg, bg: theme.base.bg)

        let cols = buffer.cols
        let rows = buffer.rows
        guard cols >= 4, rows >= 3 else {
            return RenderOutput(layout: ColumnLayout(cols: cols), imagePlacement: nil)
        }

        let rawLayout = ColumnLayout(cols: cols)
        let layout = adjustForDividers(rawLayout)

        renderHeader(buffer: &buffer, context: context)

        let bodyY = 1
        let bodyHeight = rows - 2
        var cursorX = 0

        if layout.parent > 0 {
            let parentRect = PaneRect(x: cursorX, y: bodyY, width: layout.parent, height: bodyHeight)
            let parentSelected = parentSelectedIndex(for: context.state)
            let parentScroll = scrollOffset(
                for: parentSelected,
                totalCount: context.state.parentEntries.count,
                viewportHeight: bodyHeight
            )
            PaneRenderer.renderDirectoryColumn(
                buffer: &buffer,
                rect: parentRect,
                entries: context.state.parentEntries,
                selectedIndex: parentSelected,
                scrollOffset: parentScroll,
                markedPaths: context.state.markedPaths,
                isActive: false,
                theme: theme,
                icons: context.icons
            )
            cursorX += layout.parent

            PaneRenderer.drawVerticalDivider(
                buffer: &buffer,
                x: cursorX,
                y: bodyY,
                height: bodyHeight,
                style: theme.border
            )
            cursorX += 1
        }

        let filterQuery: String
        if case .filter(let query) = context.state.mode {
            filterQuery = query
        } else {
            filterQuery = ""
        }

        if layout.current > 0 {
            let currentRect = PaneRect(x: cursorX, y: bodyY, width: layout.current, height: bodyHeight)
            let selectedIdx: Int? = context.state.visibleEntries.isEmpty ? nil : context.state.selectedIndex
            PaneRenderer.renderDirectoryColumn(
                buffer: &buffer,
                rect: currentRect,
                entries: context.state.visibleEntries,
                selectedIndex: selectedIdx,
                scrollOffset: context.state.scrollOffset,
                markedPaths: context.state.markedPaths,
                isActive: true,
                theme: theme,
                icons: context.icons,
                filterQuery: filterQuery
            )
            cursorX += layout.current
        }

        var imagePlacement: PaneRect? = nil
        if layout.preview > 0 {
            PaneRenderer.drawVerticalDivider(
                buffer: &buffer,
                x: cursorX,
                y: bodyY,
                height: bodyHeight,
                style: theme.border
            )
            cursorX += 1

            let previewRect = PaneRect(x: cursorX, y: bodyY, width: layout.preview, height: bodyHeight)
            imagePlacement = PaneRenderer.renderPreviewPane(
                buffer: &buffer,
                rect: previewRect,
                model: context.preview,
                theme: theme,
                icons: context.icons
            )
        }

        renderBottomBar(buffer: &buffer, context: context)

        switch context.state.mode {
        case .help:
            ModalRenderer.renderHelpModal(buffer: &buffer, theme: theme)
            // Suppress Kitty Graphics placement while a modal covers the preview pane.
            imagePlacement = nil
        case .confirmTrash(let paths):
            ModalRenderer.renderConfirmTrashModal(
                buffer: &buffer,
                paths: paths,
                currentPath: context.state.currentPath,
                homeDirectory: context.homeDirectory,
                theme: theme
            )
            imagePlacement = nil
        case .normal, .filter:
            break
        }

        return RenderOutput(layout: layout, imagePlacement: imagePlacement)
    }

    private static func adjustForDividers(_ raw: ColumnLayout) -> ColumnLayout {
        if raw.parent > 0 && raw.preview > 0 {
            // 3-column layout requires 2 divider columns so parent + 1 + current + 1 + preview == cols.
            return ColumnLayout(
                parent: max(1, raw.parent - 1),
                current: max(1, raw.current - 1),
                preview: raw.preview
            )
        }
        if raw.parent == 0 && raw.preview > 0 {
            // 2-column layout requires 1 divider column so current + 1 + preview == cols.
            return ColumnLayout(
                parent: 0,
                current: raw.current,
                preview: max(1, raw.preview - 1)
            )
        }
        return raw
    }

    private static func parentSelectedIndex(for state: ExplorerState) -> Int? {
        guard let currentName = ExplorerState.lastPathComponent(of: state.currentPath) else {
            return nil
        }
        return state.parentEntries.firstIndex { $0.name == currentName }
    }

    private static func scrollOffset(
        for selectedIndex: Int?,
        totalCount: Int,
        viewportHeight: Int
    ) -> Int {
        guard let selectedIndex, viewportHeight > 0, totalCount > viewportHeight else {
            return 0
        }
        let maxScroll = totalCount - viewportHeight
        let centered = selectedIndex - (viewportHeight / 2)
        return min(max(0, centered), maxScroll)
    }

    private static func renderHeader(
        buffer: inout ScreenBuffer,
        context: RenderContext
    ) {
        let cols = buffer.cols
        let theme = context.theme
        let state = context.state

        PaneRenderer.fillRect(
            buffer: &buffer,
            rect: PaneRect(x: 0, y: 0, width: cols, height: 1),
            style: theme.header
        )

        var badges: [(text: String, style: TextStyle)] = []
        if !state.markedPaths.isEmpty {
            let markStyle = TextStyle(
                fg: theme.marked.fg,
                bg: theme.header.bg,
                attrs: theme.header.attrs.union(theme.marked.attrs)
            )
            badges.append(("M:\(state.markedPaths.count)", markStyle))
        }
        if state.showHidden {
            badges.append(("H", theme.headerBadge))
        }
        badges.append((sortBadge(state.sortOptions), theme.headerBadge))

        var rightWidth = 0
        for (idx, badge) in badges.enumerated() {
            if idx > 0 { rightWidth += 1 }
            rightWidth += DisplayWidth.displayWidth(of: badge.text)
        }

        let pad = cols >= 12 ? 1 : 0
        let rightReserved = (rightWidth + pad * 2 + 2 < cols) ? (rightWidth + pad) : 0
        if rightReserved > 0 {
            var x = cols - rightReserved
            for (idx, badge) in badges.enumerated() {
                if idx > 0 { x += 1 }
                let w = buffer.writeString(
                    x: x,
                    y: 0,
                    maxWidth: cols - x,
                    text: badge.text,
                    fg: badge.style.fg,
                    bg: badge.style.bg,
                    attrs: badge.style.attrs
                )
                x += w
            }
        }

        let leftBudget = max(0, cols - pad - rightReserved - (rightReserved > 0 ? 1 : 0))
        guard leftBudget > 0 else { return }

        let basePath = Formatting.abbreviateHomePath(
            state.currentPath,
            homeDirectory: context.homeDirectory
        )
        let fullDisplayPath: String
        if let selected = state.selectedEntry {
            if basePath == "/" {
                fullDisplayPath = "/\(selected.name)"
            } else {
                fullDisplayPath = "\(basePath)/\(selected.name)"
            }
        } else {
            fullDisplayPath = basePath
        }

        let truncatedPath = Formatting.middleTruncate(
            fullDisplayPath,
            maxColumns: leftBudget,
            ellipsis: context.icons.ellipsis
        )
        buffer.writeString(
            x: pad,
            y: 0,
            maxWidth: leftBudget,
            text: truncatedPath,
            fg: theme.header.fg,
            bg: theme.header.bg,
            attrs: theme.header.attrs
        )
    }

    private static func renderBottomBar(
        buffer: inout ScreenBuffer,
        context: RenderContext
    ) {
        let cols = buffer.cols
        let y = buffer.rows - 1
        let theme = context.theme
        let state = context.state

        PaneRenderer.fillRect(
            buffer: &buffer,
            rect: PaneRect(x: 0, y: y, width: cols, height: 1),
            style: theme.statusBar
        )

        let pad = cols >= 12 ? 1 : 0

        if case .filter(let query) = state.mode {
            let countText = "\(state.visibleEntries.count)/\(state.rawEntries.count)"
            let countWidth = DisplayWidth.displayWidth(of: countText)
            let rightReserved = (countWidth + pad * 2 + 4 < cols) ? (countWidth + pad) : 0
            if rightReserved > 0 {
                buffer.writeString(
                    x: cols - rightReserved,
                    y: y,
                    maxWidth: countWidth,
                    text: countText,
                    fg: theme.statusBadge.fg,
                    bg: theme.statusBadge.bg,
                    attrs: theme.statusBadge.attrs
                )
            }

            let leftBudget = max(0, cols - pad - rightReserved - (rightReserved > 0 ? 1 : 0))
            if leftBudget > 0 {
                let prompt = DisplayWidth.truncate(
                    "/\(query)_",
                    maxColumns: leftBudget,
                    ellipsis: context.icons.ellipsis
                )
                buffer.writeString(
                    x: pad,
                    y: y,
                    maxWidth: leftBudget,
                    text: prompt,
                    fg: theme.filterPrompt.fg,
                    bg: theme.filterPrompt.bg,
                    attrs: theme.filterPrompt.attrs
                )
            }
            return
        }

        var rightSegments: [(text: String, style: TextStyle)] = []
        if !context.pendingKeys.isEmpty {
            rightSegments.append((context.pendingKeys, theme.filterPrompt))
        }
        if let clip = state.clipboard, !clip.paths.isEmpty {
            let label = clip.mode == .copy ? "YANK:\(clip.paths.count)" : "CUT:\(clip.paths.count)"
            rightSegments.append((label, theme.statusBadge))
        }
        let indexText = state.visibleEntries.isEmpty
            ? "0/0"
            : "\(state.selectedIndex + 1)/\(state.visibleEntries.count)"
        rightSegments.append((indexText, theme.statusBar))

        var rightWidth = 0
        for (idx, seg) in rightSegments.enumerated() {
            if idx > 0 { rightWidth += 2 }
            rightWidth += DisplayWidth.displayWidth(of: seg.text)
        }

        let rightReserved = (rightWidth + pad * 2 + 2 < cols) ? (rightWidth + pad) : 0
        if rightReserved > 0 {
            var x = cols - rightReserved
            for (idx, seg) in rightSegments.enumerated() {
                if idx > 0 { x += 2 }
                let w = buffer.writeString(
                    x: x,
                    y: y,
                    maxWidth: cols - x,
                    text: seg.text,
                    fg: seg.style.fg,
                    bg: seg.style.bg,
                    attrs: seg.style.attrs
                )
                x += w
            }
        }

        let leftBudget = max(0, cols - pad - rightReserved - (rightReserved > 0 ? 1 : 0))
        guard leftBudget > 0 else { return }

        let entryInfo: String?
        if let selected = state.selectedEntry {
            let perms = Formatting.formatPermissions(selected.permissions, kind: selected.kind)
            if selected.kind == .directory {
                if selected.isNavigableDirectory, case .directory(_, let totalCount) = context.preview {
                    let itemLabel = totalCount == 1 ? "item" : "items"
                    entryInfo = "\(perms)  \(totalCount) \(itemLabel)"
                } else {
                    entryInfo = perms
                }
            } else {
                let size = Formatting.formatByteSize(selected.size)
                entryInfo = "\(perms) \(size)"
            }
        } else {
            entryInfo = nil
        }

        if state.statusIsError, let message = state.statusMessage, !message.isEmpty {
            let messageWidth = DisplayWidth.displayWidth(of: message)
            if let entryInfo, !entryInfo.isEmpty {
                let infoWidth = DisplayWidth.displayWidth(of: entryInfo)
                if infoWidth + 2 + messageWidth <= leftBudget {
                    let written = buffer.writeString(
                        x: pad,
                        y: y,
                        maxWidth: leftBudget,
                        text: entryInfo,
                        fg: theme.statusBar.fg,
                        bg: theme.statusBar.bg,
                        attrs: theme.statusBar.attrs
                    )
                    let errorX = pad + written + 2
                    let errorBudget = max(0, pad + leftBudget - errorX)
                    if errorBudget > 0 {
                        buffer.writeString(
                            x: errorX,
                            y: y,
                            maxWidth: errorBudget,
                            text: message,
                            fg: theme.statusError.fg,
                            bg: theme.statusError.bg,
                            attrs: theme.statusError.attrs
                        )
                    }
                    return
                }
            }

            let truncatedError = DisplayWidth.truncate(
                message,
                maxColumns: leftBudget,
                ellipsis: context.icons.ellipsis
            )
            buffer.writeString(
                x: pad,
                y: y,
                maxWidth: leftBudget,
                text: truncatedError,
                fg: theme.statusError.fg,
                bg: theme.statusError.bg,
                attrs: theme.statusError.attrs
            )
            return
        }

        var leftParts: [String] = []
        if let entryInfo, !entryInfo.isEmpty {
            leftParts.append(entryInfo)
        }
        if let message = state.statusMessage, !message.isEmpty {
            leftParts.append(message)
        }

        let leftText = leftParts.joined(separator: "  ")
        guard !leftText.isEmpty else { return }

        let truncated = DisplayWidth.truncate(
            leftText,
            maxColumns: leftBudget,
            ellipsis: context.icons.ellipsis
        )
        buffer.writeString(
            x: pad,
            y: y,
            maxWidth: leftBudget,
            text: truncated,
            fg: theme.statusBar.fg,
            bg: theme.statusBar.bg,
            attrs: theme.statusBar.attrs
        )
    }

    private static func sortBadge(_ options: SortOptions) -> String {
        let name: String
        switch options.key {
        case .name:
            name = "name"
        case .size:
            name = "size"
        case .modified:
            name = "date"
        case .extension:
            name = "ext"
        }
        let arrow = options.ascending ? "↑" : "↓"
        return "\(name) \(arrow)"
    }
}
