import VesperCore
import VesperTerminal

public enum PaneRenderer {
    public static func fillRect(
        buffer: inout ScreenBuffer,
        rect: PaneRect,
        style: TextStyle
    ) {
        let clamped = clamp(rect, cols: buffer.cols, rows: buffer.rows)
        guard !clamped.isEmpty else { return }

        let blank = Cell.make(" ", width: 1, attrs: style.attrs, fg: style.fg, bg: style.bg)
        for y in clamped.y ..< (clamped.y + clamped.height) {
            for x in clamped.x ..< (clamped.x + clamped.width) {
                buffer.setCell(x: x, y: y, blank)
            }
        }
    }

    public static func drawVerticalDivider(
        buffer: inout ScreenBuffer,
        x: Int,
        y: Int,
        height: Int,
        style: TextStyle
    ) {
        guard x >= 0, x < buffer.cols, height > 0 else { return }
        let startY = max(0, y)
        let endY = min(buffer.rows, y + height)
        guard startY < endY else { return }

        let divider = Cell.make("│", width: 1, attrs: style.attrs, fg: style.fg, bg: style.bg)
        for row in startY ..< endY {
            buffer.setCell(x: x, y: row, divider)
        }
    }

    public static func drawBox(
        buffer: inout ScreenBuffer,
        rect: PaneRect,
        title: String?,
        borderStyle: TextStyle,
        titleStyle: TextStyle,
        fillStyle: TextStyle
    ) {
        let clamped = clamp(rect, cols: buffer.cols, rows: buffer.rows)
        guard !clamped.isEmpty else { return }

        fillRect(buffer: &buffer, rect: clamped, style: fillStyle)
        guard clamped.width >= 2, clamped.height >= 2 else { return }

        let left = clamped.x
        let right = clamped.x + clamped.width - 1
        let top = clamped.y
        let bottom = clamped.y + clamped.height - 1

        let topLeft = Cell.make("╭", width: 1, attrs: borderStyle.attrs, fg: borderStyle.fg, bg: borderStyle.bg)
        let topRight = Cell.make("╮", width: 1, attrs: borderStyle.attrs, fg: borderStyle.fg, bg: borderStyle.bg)
        let bottomLeft = Cell.make("╰", width: 1, attrs: borderStyle.attrs, fg: borderStyle.fg, bg: borderStyle.bg)
        let bottomRight = Cell.make("╯", width: 1, attrs: borderStyle.attrs, fg: borderStyle.fg, bg: borderStyle.bg)
        let horizontal = Cell.make("─", width: 1, attrs: borderStyle.attrs, fg: borderStyle.fg, bg: borderStyle.bg)
        let vertical = Cell.make("│", width: 1, attrs: borderStyle.attrs, fg: borderStyle.fg, bg: borderStyle.bg)

        buffer.setCell(x: left, y: top, topLeft)
        buffer.setCell(x: right, y: top, topRight)
        buffer.setCell(x: left, y: bottom, bottomLeft)
        buffer.setCell(x: right, y: bottom, bottomRight)

        if right > left + 1 {
            for x in (left + 1) ..< right {
                buffer.setCell(x: x, y: top, horizontal)
                buffer.setCell(x: x, y: bottom, horizontal)
            }
        }

        if bottom > top + 1 {
            for y in (top + 1) ..< bottom {
                buffer.setCell(x: left, y: y, vertical)
                buffer.setCell(x: right, y: y, vertical)
            }
        }

        if let title, !title.isEmpty, clamped.width >= 6 {
            let maxTitleCols = clamped.width - 4
            let truncated = DisplayWidth.truncate(title, maxColumns: maxTitleCols)
            let decorated = " \(truncated) "
            buffer.writeString(
                x: left + 1,
                y: top,
                maxWidth: clamped.width - 2,
                text: decorated,
                fg: titleStyle.fg,
                bg: titleStyle.bg,
                attrs: titleStyle.attrs
            )
        }
    }

    public static func renderDirectoryColumn(
        buffer: inout ScreenBuffer,
        rect: PaneRect,
        entries: [FileEntry],
        selectedIndex: Int?,
        scrollOffset: Int,
        markedPaths: Set<String>,
        isActive: Bool,
        theme: Theme,
        icons: IconSet,
        filterQuery: String = ""
    ) {
        let clamped = clamp(rect, cols: buffer.cols, rows: buffer.rows)
        guard !clamped.isEmpty else { return }

        fillRect(buffer: &buffer, rect: clamped, style: theme.base)

        if entries.isEmpty {
            if isActive && clamped.width >= 7 {
                buffer.writeString(
                    x: clamped.x + (clamped.width >= 9 ? 1 : 0),
                    y: clamped.y,
                    maxWidth: clamped.width,
                    text: "(empty)",
                    fg: theme.previewMuted.fg,
                    bg: theme.previewMuted.bg,
                    attrs: theme.previewMuted.attrs
                )
            }
            return
        }

        let safeScroll = max(0, scrollOffset)
        for row in 0 ..< clamped.height {
            let entryIndex = safeScroll + row
            guard entryIndex < entries.count else { break }

            let entry = entries[entryIndex]
            let y = clamped.y + row
            let isSelected = (selectedIndex == entryIndex)
            let isMarked = markedPaths.contains(entry.fullPath)

            let baseEntryStyle = style(for: entry, theme: theme)
            let rowStyle: TextStyle
            if isSelected {
                rowStyle = isActive ? theme.selected : theme.parentSelected
                fillRect(
                    buffer: &buffer,
                    rect: PaneRect(x: clamped.x, y: y, width: clamped.width, height: 1),
                    style: rowStyle
                )
            } else {
                rowStyle = baseEntryStyle
            }

            var cursorX = clamped.x
            let rowEnd = clamped.x + clamped.width

            if clamped.width >= 4 {
                let markText = isMarked ? icons.markIndicator : " "
                let markStyle: TextStyle
                if isMarked && !isSelected {
                    markStyle = theme.marked
                } else if isMarked && isSelected {
                    markStyle = TextStyle(
                        fg: theme.marked.fg,
                        bg: rowStyle.bg,
                        attrs: rowStyle.attrs.union(theme.marked.attrs)
                    )
                } else {
                    markStyle = rowStyle
                }
                let w = buffer.writeString(
                    x: cursorX,
                    y: y,
                    maxWidth: rowEnd - cursorX,
                    text: markText,
                    fg: markStyle.fg,
                    bg: markStyle.bg,
                    attrs: markStyle.attrs
                )
                cursorX += max(1, w)
            }

            if rowEnd - cursorX >= 6 {
                let glyph = icons.glyph(for: entry)
                let glyphWidth = DisplayWidth.displayWidth(of: glyph)
                if glyphWidth > 0 && cursorX + glyphWidth + 1 < rowEnd {
                    let written = buffer.writeString(
                        x: cursorX,
                        y: y,
                        maxWidth: rowEnd - cursorX,
                        text: glyph,
                        fg: rowStyle.fg,
                        bg: rowStyle.bg,
                        attrs: rowStyle.attrs
                    )
                    cursorX += written
                    if cursorX < rowEnd {
                        cursorX += buffer.writeString(
                            x: cursorX,
                            y: y,
                            maxWidth: 1,
                            text: " ",
                            fg: rowStyle.fg,
                            bg: rowStyle.bg,
                            attrs: rowStyle.attrs
                        )
                    }
                }
            }

            let rightPad = clamped.width >= 8 ? 1 : 0
            let contentEnd = rowEnd - rightPad

            let rightLabel: String?
            if entry.isNavigableDirectory {
                rightLabel = "/"
            } else if entry.kind == .file {
                rightLabel = Formatting.formatByteSize(entry.size)
            } else {
                rightLabel = nil
            }

            var nameEnd = contentEnd
            if let label = rightLabel {
                let labelWidth = DisplayWidth.displayWidth(of: label)
                let minNameCols = 6
                // Reserve right-side metadata only when the entry name still has readable room.
                if (contentEnd - cursorX) >= (labelWidth + 1 + minNameCols) {
                    let labelX = contentEnd - labelWidth
                    let labelStyle = isSelected ? rowStyle : theme.previewMuted
                    buffer.writeString(
                        x: labelX,
                        y: y,
                        maxWidth: labelWidth,
                        text: label,
                        fg: labelStyle.fg,
                        bg: labelStyle.bg,
                        attrs: labelStyle.attrs
                    )
                    nameEnd = labelX - 1
                }
            }

            let nameBudget = nameEnd - cursorX
            guard nameBudget > 0 else { continue }

            if isActive && !filterQuery.isEmpty,
               let match = FuzzyMatcher.match(query: filterQuery, candidate: entry.name),
               !match.matchedIndices.isEmpty {
                let highlightStyle = isSelected
                    ? TextStyle(
                        fg: theme.matchHighlight.fg,
                        bg: rowStyle.bg,
                        attrs: rowStyle.attrs.union(theme.matchHighlight.attrs)
                    )
                    : theme.matchHighlight
                writeHighlightedName(
                    buffer: &buffer,
                    x: cursorX,
                    y: y,
                    maxWidth: nameBudget,
                    name: entry.name,
                    matchedIndices: Set(match.matchedIndices),
                    normalStyle: rowStyle,
                    highlightStyle: highlightStyle,
                    ellipsis: icons.ellipsis
                )
            } else {
                let truncated = DisplayWidth.truncate(
                    entry.name,
                    maxColumns: nameBudget,
                    ellipsis: icons.ellipsis
                )
                buffer.writeString(
                    x: cursorX,
                    y: y,
                    maxWidth: nameBudget,
                    text: truncated,
                    fg: rowStyle.fg,
                    bg: rowStyle.bg,
                    attrs: rowStyle.attrs
                )
            }
        }
    }

    public static func renderPreviewPane(
        buffer: inout ScreenBuffer,
        rect: PaneRect,
        model: PreviewPaneModel,
        theme: Theme,
        icons: IconSet
    ) -> PaneRect? {
        let clamped = clamp(rect, cols: buffer.cols, rows: buffer.rows)
        guard !clamped.isEmpty else { return nil }

        fillRect(buffer: &buffer, rect: clamped, style: theme.base)

        let padX = clamped.width >= 4 ? 1 : 0
        let innerX = clamped.x + padX
        let innerWidth = clamped.width - padX * 2
        guard innerWidth > 0 else { return nil }

        switch model {
        case .empty:
            writePreviewLine(
                buffer: &buffer,
                x: innerX,
                y: clamped.y,
                maxWidth: innerWidth,
                text: "(no preview)",
                style: theme.previewMuted,
                ellipsis: icons.ellipsis
            )
            return nil

        case .loading:
            writePreviewLine(
                buffer: &buffer,
                x: innerX,
                y: clamped.y,
                maxWidth: innerWidth,
                text: "Loading preview…",
                style: theme.previewMuted,
                ellipsis: icons.ellipsis
            )
            return nil

        case .directory(let entries, let totalCount):
            if entries.isEmpty && totalCount == 0 {
                writePreviewLine(
                    buffer: &buffer,
                    x: innerX,
                    y: clamped.y,
                    maxWidth: innerWidth,
                    text: "(empty directory)",
                    style: theme.previewMuted,
                    ellipsis: icons.ellipsis
                )
                return nil
            }

            let effectiveTotal = max(totalCount, entries.count)
            let needsOverflowRow = (effectiveTotal > clamped.height) || (effectiveTotal > entries.count)
            let maxItemRows = (needsOverflowRow && clamped.height >= 2)
                ? min(entries.count, clamped.height - 1)
                : min(entries.count, clamped.height)

            for row in 0 ..< maxItemRows {
                let entry = entries[row]
                let glyph = icons.glyph(for: entry)
                let suffix = entry.isNavigableDirectory ? "/" : ""
                let line = "\(glyph) \(entry.name)\(suffix)"
                writePreviewLine(
                    buffer: &buffer,
                    x: innerX,
                    y: clamped.y + row,
                    maxWidth: innerWidth,
                    text: line,
                    style: style(for: entry, theme: theme),
                    ellipsis: icons.ellipsis
                )
            }

            let remaining = effectiveTotal - maxItemRows
            if remaining > 0 && maxItemRows < clamped.height {
                writePreviewLine(
                    buffer: &buffer,
                    x: innerX,
                    y: clamped.y + maxItemRows,
                    maxWidth: innerWidth,
                    text: "… \(remaining) more",
                    style: theme.previewMuted,
                    ellipsis: icons.ellipsis
                )
            }
            return nil

        case .text(let lines, let truncated):
            let reserveFooter = truncated && clamped.height >= 2 && lines.count >= clamped.height
            let visibleLineCount = reserveFooter ? (clamped.height - 1) : min(lines.count, clamped.height)
            for row in 0 ..< visibleLineCount {
                writePreviewLine(
                    buffer: &buffer,
                    x: innerX,
                    y: clamped.y + row,
                    maxWidth: innerWidth,
                    text: lines[row],
                    style: theme.previewText,
                    ellipsis: icons.ellipsis
                )
            }
            if truncated && visibleLineCount < clamped.height {
                writePreviewLine(
                    buffer: &buffer,
                    x: innerX,
                    y: clamped.y + visibleLineCount,
                    maxWidth: innerWidth,
                    text: "[truncated]",
                    style: theme.previewMuted,
                    ellipsis: icons.ellipsis
                )
            }
            return nil

        case .hex(let lines, let totalBytes, let truncated):
            let reserveFooter = clamped.height >= 2 && lines.count >= clamped.height
            let visibleLineCount = reserveFooter ? (clamped.height - 1) : min(lines.count, clamped.height)
            for row in 0 ..< visibleLineCount {
                writePreviewLine(
                    buffer: &buffer,
                    x: innerX,
                    y: clamped.y + row,
                    maxWidth: innerWidth,
                    text: lines[row],
                    style: theme.previewText,
                    ellipsis: icons.ellipsis
                )
            }
            if visibleLineCount < clamped.height {
                let suffix = truncated ? " (truncated)" : ""
                let footer = "Binary · \(Formatting.formatByteSize(totalBytes))\(suffix)"
                writePreviewLine(
                    buffer: &buffer,
                    x: innerX,
                    y: clamped.y + visibleLineCount,
                    maxWidth: innerWidth,
                    text: footer,
                    style: theme.previewMuted,
                    ellipsis: icons.ellipsis
                )
            }
            return nil

        case .image(let pixelWidth, let pixelHeight, let metadataLines):
            let captions: [String]
            if metadataLines.isEmpty {
                captions = ["\(pixelWidth)×\(pixelHeight) px"]
            } else {
                captions = Array(metadataLines.prefix(2))
            }

            let imageHeight: Int
            if clamped.height >= 4 {
                let captionRows = min(2, captions.count)
                imageHeight = clamped.height - captionRows
                for i in 0 ..< captionRows {
                    writePreviewLine(
                        buffer: &buffer,
                        x: innerX,
                        y: clamped.y + imageHeight + i,
                        maxWidth: innerWidth,
                        text: captions[i],
                        style: theme.previewMuted,
                        ellipsis: icons.ellipsis
                    )
                }
            } else {
                imageHeight = clamped.height
            }

            guard innerWidth >= 2, imageHeight >= 2 else {
                return nil
            }
            return PaneRect(x: innerX, y: clamped.y, width: innerWidth, height: imageHeight)

        case .metadata(let lines):
            let count = min(lines.count, clamped.height)
            for row in 0 ..< count {
                writePreviewLine(
                    buffer: &buffer,
                    x: innerX,
                    y: clamped.y + row,
                    maxWidth: innerWidth,
                    text: lines[row],
                    style: theme.previewMuted,
                    ellipsis: icons.ellipsis
                )
            }
            return nil

        case .error(let message):
            writePreviewLine(
                buffer: &buffer,
                x: innerX,
                y: clamped.y,
                maxWidth: innerWidth,
                text: message,
                style: theme.statusError,
                ellipsis: icons.ellipsis
            )
            return nil
        }
    }

    private static func style(for entry: FileEntry, theme: Theme) -> TextStyle {
        if entry.isSymlink || entry.kind == .symlink {
            return theme.symlink
        }
        if entry.kind == .directory {
            return theme.directory
        }
        if (entry.permissions & 0o111) != 0 {
            return theme.executable
        }
        if entry.isHidden {
            return theme.hidden
        }
        return theme.file
    }

    private static func writePreviewLine(
        buffer: inout ScreenBuffer,
        x: Int,
        y: Int,
        maxWidth: Int,
        text: String,
        style: TextStyle,
        ellipsis: Character
    ) {
        let truncated = DisplayWidth.truncate(text, maxColumns: maxWidth, ellipsis: ellipsis)
        buffer.writeString(
            x: x,
            y: y,
            maxWidth: maxWidth,
            text: truncated,
            fg: style.fg,
            bg: style.bg,
            attrs: style.attrs
        )
    }

    private static func writeHighlightedName(
        buffer: inout ScreenBuffer,
        x: Int,
        y: Int,
        maxWidth: Int,
        name: String,
        matchedIndices: Set<Int>,
        normalStyle: TextStyle,
        highlightStyle: TextStyle,
        ellipsis: Character
    ) {
        guard maxWidth > 0 else { return }
        let totalWidth = DisplayWidth.displayWidth(of: name)
        let needsTruncation = totalWidth > maxWidth
        let ellipsisWidth = DisplayWidth.cellWidth(of: ellipsis)
        let budget = needsTruncation ? max(0, maxWidth - ellipsisWidth) : maxWidth

        var cursorX = x
        var used = 0
        for (idx, ch) in name.enumerated() {
            let w = DisplayWidth.cellWidth(of: ch)
            if w == 0 { continue }

            let cellStyle = matchedIndices.contains(idx) ? highlightStyle : normalStyle
            let cell = Cell.make(
                ch,
                width: UInt8(w),
                attrs: cellStyle.attrs,
                fg: cellStyle.fg,
                bg: cellStyle.bg
            )
            let actualWidth = Int(cell.width)
            if actualWidth == 0 { continue }
            if used + actualWidth > budget { break }

            buffer.setCell(x: cursorX, y: y, cell)
            if actualWidth == 2 {
                buffer.setCell(x: cursorX + 1, y: y, Cell.continuation(bg: cellStyle.bg))
            }
            cursorX += actualWidth
            used += actualWidth
        }

        if needsTruncation {
            let cell = Cell.make(
                ellipsis,
                width: UInt8(ellipsisWidth),
                attrs: normalStyle.attrs,
                fg: normalStyle.fg,
                bg: normalStyle.bg
            )
            let actualEllipsisWidth = Int(cell.width)
            if actualEllipsisWidth > 0 && used + actualEllipsisWidth <= maxWidth {
                buffer.setCell(x: cursorX, y: y, cell)
                if actualEllipsisWidth == 2 {
                    buffer.setCell(x: cursorX + 1, y: y, Cell.continuation(bg: normalStyle.bg))
                }
            }
        }
    }

    private static func clamp(_ rect: PaneRect, cols: Int, rows: Int) -> PaneRect {
        guard !rect.isEmpty, cols > 0, rows > 0 else {
            return PaneRect(x: 0, y: 0, width: 0, height: 0)
        }
        let x0 = max(0, rect.x)
        let y0 = max(0, rect.y)
        let x1 = min(cols, rect.x + rect.width)
        let y1 = min(rows, rect.y + rect.height)
        guard x1 > x0, y1 > y0 else {
            return PaneRect(x: 0, y: 0, width: 0, height: 0)
        }
        return PaneRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }
}
