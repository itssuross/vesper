import VesperCore
import VesperTerminal

public enum ModalRenderer {
    private static let helpBindings: [(key: String, description: String)] = [
        ("j / k", "Move down / up"),
        ("h / l", "Parent / enter directory"),
        ("gg / G", "Jump to top / bottom"),
        ("Ctrl+u / d", "Half-page up / down"),
        ("/", "Fuzzy filter"),
        (".", "Toggle hidden files"),
        ("s / S", "Cycle sort / reverse"),
        ("Space", "Toggle mark"),
        ("u / Esc", "Clear marks"),
        ("yy / dd / p", "Copy / cut / paste"),
        ("D", "Move to Trash"),
        ("o / O", "Open / reveal in Finder"),
        ("?", "Toggle help"),
        ("q", "Quit"),
    ]

    public static func renderHelpModal(
        buffer: inout ScreenBuffer,
        theme: Theme
    ) {
        guard buffer.cols >= 4, buffer.rows >= 3 else { return }

        let desiredWidth = 46
        let desiredHeight = helpBindings.count + 4
        let rect = centeredRect(
            cols: buffer.cols,
            rows: buffer.rows,
            desiredWidth: desiredWidth,
            desiredHeight: desiredHeight
        )

        PaneRenderer.drawBox(
            buffer: &buffer,
            rect: rect,
            title: "Keybindings",
            borderStyle: theme.modalBorder,
            titleStyle: theme.modalTitle,
            fillStyle: theme.modalFill
        )

        let innerX = rect.x + 2
        let innerWidth = rect.width - 4
        let innerHeight = rect.height - 2
        guard innerWidth > 0, innerHeight > 0 else { return }

        let showFooter = innerHeight >= 3
        let maxBindingRows = showFooter ? min(helpBindings.count, innerHeight - 2) : min(helpBindings.count, innerHeight)
        let keyColWidth = min(13, max(0, innerWidth / 2))

        for row in 0 ..< maxBindingRows {
            let entry = helpBindings[row]
            let y = rect.y + 1 + row
            if innerWidth >= 18 {
                let keyText = DisplayWidth.truncate(entry.key, maxColumns: keyColWidth)
                buffer.writeString(
                    x: innerX,
                    y: y,
                    maxWidth: keyColWidth,
                    text: keyText,
                    fg: theme.modalTitle.fg,
                    bg: theme.modalFill.bg,
                    attrs: theme.modalTitle.attrs
                )
                let descX = innerX + keyColWidth + 1
                let descWidth = innerWidth - keyColWidth - 1
                if descWidth > 0 {
                    let descText = DisplayWidth.truncate(entry.description, maxColumns: descWidth)
                    buffer.writeString(
                        x: descX,
                        y: y,
                        maxWidth: descWidth,
                        text: descText,
                        fg: theme.modalFill.fg,
                        bg: theme.modalFill.bg,
                        attrs: theme.modalFill.attrs
                    )
                }
            } else {
                let compact = DisplayWidth.truncate("\(entry.key) \(entry.description)", maxColumns: innerWidth)
                buffer.writeString(
                    x: innerX,
                    y: y,
                    maxWidth: innerWidth,
                    text: compact,
                    fg: theme.modalFill.fg,
                    bg: theme.modalFill.bg,
                    attrs: theme.modalFill.attrs
                )
            }
        }

        if showFooter {
            let footerY = rect.y + rect.height - 2
            let footer = DisplayWidth.truncate("Press ? or Esc to close", maxColumns: innerWidth)
            buffer.writeString(
                x: innerX,
                y: footerY,
                maxWidth: innerWidth,
                text: footer,
                fg: theme.previewMuted.fg,
                bg: theme.modalFill.bg,
                attrs: theme.previewMuted.attrs
            )
        }
    }

    public static func renderConfirmTrashModal(
        buffer: inout ScreenBuffer,
        paths: [String],
        currentPath: String? = nil,
        homeDirectory: String? = nil,
        theme: Theme
    ) {
        guard buffer.cols >= 4, buffer.rows >= 3 else { return }

        let normalizedCurrent = currentPath.map { ExplorerState.normalizePath($0) }
        let hasExternalTarget = normalizedCurrent != nil && paths.contains { raw in
            let normalized = ExplorerState.normalizePath(raw)
            return ExplorerState.parentDirectory(of: normalized) != normalizedCurrent
        }

        let maxPreviewItems = 5
        let shownPaths = Array(paths.prefix(maxPreviewItems))
        let overflowCount = max(0, paths.count - shownPaths.count)
        let itemRows = shownPaths.count + (overflowCount > 0 ? 1 : 0)

        let desiredWidth = hasExternalTarget ? 64 : 52
        // Top border + header + blank + items + blank + prompt + bottom border.
        let desiredHeight = max(7, itemRows + 6)
        let rect = centeredRect(
            cols: buffer.cols,
            rows: buffer.rows,
            desiredWidth: desiredWidth,
            desiredHeight: desiredHeight
        )

        PaneRenderer.drawBox(
            buffer: &buffer,
            rect: rect,
            title: "Move to Trash",
            borderStyle: theme.modalDanger,
            titleStyle: theme.modalDanger,
            fillStyle: theme.modalFill
        )

        let innerX = rect.x + 2
        let innerWidth = rect.width - 4
        let innerHeight = rect.height - 2
        guard innerWidth > 0, innerHeight > 0 else { return }

        let countLabel = paths.count == 1
            ? "Move 1 item to Trash?"
            : "Move \(paths.count) items to Trash?"
        let headerText = DisplayWidth.truncate(countLabel, maxColumns: innerWidth)
        buffer.writeString(
            x: innerX,
            y: rect.y + 1,
            maxWidth: innerWidth,
            text: headerText,
            fg: theme.modalDanger.fg,
            bg: theme.modalFill.bg,
            attrs: theme.modalDanger.attrs
        )

        let promptY = rect.y + rect.height - 2
        if innerHeight >= 2 {
            let prompt = DisplayWidth.truncate("[y] Move to Trash   [n/Esc] Cancel", maxColumns: innerWidth)
            buffer.writeString(
                x: innerX,
                y: promptY,
                maxWidth: innerWidth,
                text: prompt,
                fg: theme.modalTitle.fg,
                bg: theme.modalFill.bg,
                attrs: theme.modalTitle.attrs
            )
        }

        let listStartY = rect.y + 3
        let listEndY = promptY - 1
        guard listStartY < listEndY else { return }

        var y = listStartY
        for path in shownPaths {
            guard y < listEndY else { break }
            let normalized = ExplorerState.normalizePath(path)
            let isExternal = normalizedCurrent != nil
                && ExplorerState.parentDirectory(of: normalized) != normalizedCurrent
            let line: String
            if isExternal {
                let abbreviated = Formatting.abbreviateHomePath(
                    normalized,
                    homeDirectory: homeDirectory
                )
                let labelBudget = max(0, innerWidth - 2)
                let fitted = Formatting.middleTruncate(abbreviated, maxColumns: labelBudget)
                line = DisplayWidth.truncate("• \(fitted)", maxColumns: innerWidth)
            } else {
                let basename = ExplorerState.lastPathComponent(of: normalized) ?? path
                line = DisplayWidth.truncate("• \(basename)", maxColumns: innerWidth)
            }
            buffer.writeString(
                x: innerX,
                y: y,
                maxWidth: innerWidth,
                text: line,
                fg: theme.modalFill.fg,
                bg: theme.modalFill.bg,
                attrs: theme.modalFill.attrs
            )
            y += 1
        }

        if overflowCount > 0 && y < listEndY {
            let overflowLine = DisplayWidth.truncate("… and \(overflowCount) more", maxColumns: innerWidth)
            buffer.writeString(
                x: innerX,
                y: y,
                maxWidth: innerWidth,
                text: overflowLine,
                fg: theme.previewMuted.fg,
                bg: theme.modalFill.bg,
                attrs: theme.previewMuted.attrs
            )
        }
    }

    private static func centeredRect(
        cols: Int,
        rows: Int,
        desiredWidth: Int,
        desiredHeight: Int
    ) -> PaneRect {
        let maxWidth = max(2, cols - 2)
        let maxHeight = max(2, rows - 2)
        let width = min(desiredWidth, cols >= 6 ? maxWidth : cols)
        let height = min(desiredHeight, rows >= 5 ? maxHeight : rows)
        let x = max(0, (cols - width) / 2)
        let y = max(0, (rows - height) / 2)
        return PaneRect(x: x, y: y, width: width, height: height)
    }
}
