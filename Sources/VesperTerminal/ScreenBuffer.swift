import Darwin

public struct ScreenBuffer: ~Copyable {
    public private(set) var cols: Int
    public private(set) var rows: Int
    private var front: [Cell]
    private var back: [Cell]
    private var outBuf: [UInt8]
    private var needsFullRedraw: Bool

    public init(cols: Int, rows: Int) {
        let safeCols = max(0, cols)
        let safeRows = max(0, rows)
        self.cols = safeCols
        self.rows = safeRows
        let count = safeCols * safeRows
        self.front = [Cell](repeating: Cell.blank(), count: count)
        self.back = [Cell](repeating: Cell.blank(), count: count)
        self.outBuf = []
        self.outBuf.reserveCapacity(max(count * 24, 4096))
        self.needsFullRedraw = true
    }

    public mutating func resize(cols: Int, rows: Int) {
        let safeCols = max(0, cols)
        let safeRows = max(0, rows)
        self.cols = safeCols
        self.rows = safeRows
        let count = safeCols * safeRows
        self.front = [Cell](repeating: Cell.blank(), count: count)
        self.back = [Cell](repeating: Cell.blank(), count: count)
        if outBuf.capacity < count * 24 {
            outBuf.reserveCapacity(count * 24)
        }
        self.needsFullRedraw = true
    }

    public mutating func clear(fg: TerminalColor = .default, bg: TerminalColor = .default) {
        let blank = Cell.blank(fg: fg, bg: bg)
        var span = back.mutableSpan
        for i in 0..<span.count {
            span[i] = blank
        }
    }

    public mutating func invalidate() {
        needsFullRedraw = true
    }

    public func cell(x: Int, y: Int) -> Cell? {
        guard x >= 0, x < cols, y >= 0, y < rows else { return nil }
        return back[y * cols + x]
    }

    public mutating func withRow(_ y: Int, _ body: (inout MutableSpan<Cell>) -> Void) {
        guard y >= 0, y < rows, cols > 0 else { return }
        var span = back.mutableSpan
        var rowSpan = span._mutatingExtracting(y * cols ..< (y + 1) * cols)
        body(&rowSpan)
    }

    public mutating func setCell(x: Int, y: Int, _ cell: Cell) {
        guard x >= 0, x < cols, y >= 0, y < rows else { return }
        let idx = y * cols + x
        let existing = back[idx]

        // Prevent orphaned wide glyph halves when overwriting part of a 2-column cluster.
        if cell.width != 0, existing.width == 0, x > 0, back[idx - 1].width == 2 {
            back[idx - 1] = Cell.blank(bg: back[idx - 1].background)
        }
        if cell.width != 2, existing.width == 2, x + 1 < cols, back[idx + 1].width == 0 {
            back[idx + 1] = Cell.blank(bg: back[idx + 1].background)
        }

        back[idx] = cell
    }

    @discardableResult
    public mutating func writeString(
        x: Int,
        y: Int,
        maxWidth: Int,
        text: String,
        fg: TerminalColor = .default,
        bg: TerminalColor = .default,
        attrs: CellAttributes = []
    ) -> Int {
        guard y >= 0, y < rows, x >= 0, x < cols, maxWidth > 0 else { return 0 }
        let limit = min(cols, x + maxWidth)
        var cursorX = x

        for ch in text {
            let w = DisplayWidth.cellWidth(of: ch)
            if w == 0 { continue }

            let cell = Cell.make(ch, width: UInt8(w), attrs: attrs, fg: fg, bg: bg)
            let actualWidth = Int(cell.width)
            if actualWidth == 0 { continue }
            if cursorX + actualWidth > limit { break }

            setCell(x: cursorX, y: y, cell)
            if actualWidth == 2 {
                setCell(x: cursorX + 1, y: y, Cell.continuation(bg: bg))
            }
            cursorX += actualWidth
        }

        return cursorX - x
    }

    public mutating func renderDiff(capabilities: TerminalCapabilities = .ghostty) -> [UInt8] {
        buildDiff(capabilities: capabilities)
        return outBuf
    }

    public mutating func flush(
        fd: Int32 = STDOUT_FILENO,
        capabilities: TerminalCapabilities = .ghostty
    ) {
        buildDiff(capabilities: capabilities)
        guard !outBuf.isEmpty else { return }

        outBuf.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var written = 0
            while written < raw.count {
                let n = Darwin.write(fd, base.advanced(by: written), raw.count - written)
                if n > 0 {
                    written += n
                } else {
                    let err = Darwin.errno
                    if err == EINTR {
                        continue
                    }
                    if err == EAGAIN || err == EWOULDBLOCK {
                        var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                        let ready = poll(&pfd, 1, -1)
                        if ready < 0 && Darwin.errno != EINTR {
                            break
                        }
                        if ready > 0 && (pfd.revents & Int16(POLLERR | POLLHUP | POLLNVAL)) != 0 {
                            break
                        }
                        continue
                    }
                    break
                }
            }
        }
    }

    private mutating func buildDiff(capabilities: TerminalCapabilities) {
        outBuf.removeAll(keepingCapacity: true)
        guard cols > 0, rows > 0 else {
            needsFullRedraw = false
            return
        }

        let forceAll = needsFullRedraw
        var hasChanges = false
        var cursorX = -1
        var cursorY = -1
        var activeAttrs: UInt16 = 0
        var activeFg: UInt32 = 0
        var activeBg: UInt32 = 0

        let backSpan = back.span
        var frontSpan = front.mutableSpan

        for y in 0..<rows {
            let rowStart = y * cols
            for x in 0..<cols {
                let idx = rowStart + x
                let cell = backSpan[idx]

                if !forceAll && cell == frontSpan[idx] {
                    continue
                }

                // Sync dirty cell into front so front always mirrors exact terminal state.
                frontSpan[idx] = cell

                if cell.width == 0 {
                    continue
                }

                if !hasChanges {
                    hasChanges = true
                    if capabilities.synchronizedOutput {
                        Self.appendBytes(Self.syncStart, to: &outBuf)
                    }
                    if forceAll {
                        Self.appendBytes(Self.sgrReset, to: &outBuf)
                    }
                }

                if cursorY != y || cursorX != x {
                    Self.appendCUP(row: y + 1, col: x + 1, to: &outBuf)
                    cursorY = y
                    cursorX = x
                }

                if cell.attrs != activeAttrs || cell.fgPacked != activeFg || cell.bgPacked != activeBg {
                    Self.appendSGR(
                        attrs: cell.attrs,
                        fgPacked: cell.fgPacked,
                        bgPacked: cell.bgPacked,
                        activeAttrs: &activeAttrs,
                        activeFg: &activeFg,
                        activeBg: &activeBg,
                        trueColor: capabilities.trueColor,
                        to: &outBuf
                    )
                }

                if cell.width == 2 && x + 1 >= cols {
                    outBuf.append(0x20)
                    cursorX = x + 1
                } else {
                    let len = Int(cell.utf8Len)
                    if len > 0 {
                        let bytes = cell.utf8.span
                        for i in 0..<len {
                            outBuf.append(bytes[i])
                        }
                    } else {
                        outBuf.append(0x20)
                    }
                    cursorX = x + (cell.width == 2 ? 2 : 1)
                }
            }
        }

        needsFullRedraw = false

        if hasChanges {
            if activeAttrs != 0 || activeFg != 0 || activeBg != 0 {
                Self.appendBytes(Self.sgrReset, to: &outBuf)
            }
            if capabilities.synchronizedOutput {
                Self.appendBytes(Self.syncEnd, to: &outBuf)
            }
        }
    }

    private static let syncStart: [UInt8] = [0x1B, 0x5B, 0x3F, 0x32, 0x30, 0x32, 0x36, 0x68]
    private static let syncEnd: [UInt8] = [0x1B, 0x5B, 0x3F, 0x32, 0x30, 0x32, 0x36, 0x6C]
    private static let sgrReset: [UInt8] = [0x1B, 0x5B, 0x30, 0x6D]

    @inline(__always)
    private static func appendBytes(_ bytes: [UInt8], to buf: inout [UInt8]) {
        buf.append(contentsOf: bytes)
    }

    @inline(__always)
    private static func appendCUP(row: Int, col: Int, to buf: inout [UInt8]) {
        buf.append(0x1B)
        buf.append(0x5B)
        appendDecimal(row, to: &buf)
        buf.append(0x3B)
        appendDecimal(col, to: &buf)
        buf.append(0x48)
    }

    private static func appendSGR(
        attrs: UInt16,
        fgPacked: UInt32,
        bgPacked: UInt32,
        activeAttrs: inout UInt16,
        activeFg: inout UInt32,
        activeBg: inout UInt32,
        trueColor: Bool,
        to buf: inout [UInt8]
    ) {
        let needReset = (activeAttrs & ~attrs) != 0
        buf.append(0x1B)
        buf.append(0x5B)
        var firstParam = true

        @inline(__always)
        func emitSep() {
            if firstParam {
                firstParam = false
            } else {
                buf.append(0x3B)
            }
        }

        if needReset {
            emitSep()
            buf.append(0x30)
            activeAttrs = 0
            activeFg = 0
            activeBg = 0
        }

        let addedAttrs = attrs & ~activeAttrs
        if addedAttrs != 0 {
            if (addedAttrs & CellAttributes.bold.rawValue) != 0 {
                emitSep(); buf.append(0x31)
            }
            if (addedAttrs & CellAttributes.dim.rawValue) != 0 {
                emitSep(); buf.append(0x32)
            }
            if (addedAttrs & CellAttributes.italic.rawValue) != 0 {
                emitSep(); buf.append(0x33)
            }
            if (addedAttrs & CellAttributes.underline.rawValue) != 0 {
                emitSep(); buf.append(0x34)
            }
            if (addedAttrs & CellAttributes.reverse.rawValue) != 0 {
                emitSep(); buf.append(0x37)
            }
            if (addedAttrs & CellAttributes.strikethrough.rawValue) != 0 {
                emitSep(); buf.append(0x39)
            }
        }

        if fgPacked != activeFg {
            emitSep()
            appendColor(packed: fgPacked, isBackground: false, trueColor: trueColor, to: &buf)
        }

        if bgPacked != activeBg {
            emitSep()
            appendColor(packed: bgPacked, isBackground: true, trueColor: trueColor, to: &buf)
        }

        buf.append(0x6D)
        activeAttrs = attrs
        activeFg = fgPacked
        activeBg = bgPacked
    }

    private static func appendColor(
        packed: UInt32,
        isBackground: Bool,
        trueColor: Bool,
        to buf: inout [UInt8]
    ) {
        let tag = packed & 0xFF
        switch tag {
        case 0:
            appendDecimal(isBackground ? 49 : 39, to: &buf)
        case 2:
            let idx = Int((packed >> 8) & 0xFF)
            if idx < 8 {
                appendDecimal((isBackground ? 40 : 30) + idx, to: &buf)
            } else if idx < 16 {
                appendDecimal((isBackground ? 100 : 90) + (idx - 8), to: &buf)
            } else {
                appendDecimal(isBackground ? 48 : 38, to: &buf)
                buf.append(0x3B)
                buf.append(0x35)
                buf.append(0x3B)
                appendDecimal(idx, to: &buf)
            }
        case 1:
            let r = Int((packed >> 24) & 0xFF)
            let g = Int((packed >> 16) & 0xFF)
            let b = Int((packed >> 8) & 0xFF)
            if trueColor {
                appendDecimal(isBackground ? 48 : 38, to: &buf)
                buf.append(0x3B)
                buf.append(0x32)
                buf.append(0x3B)
                appendDecimal(r, to: &buf)
                buf.append(0x3B)
                appendDecimal(g, to: &buf)
                buf.append(0x3B)
                appendDecimal(b, to: &buf)
            } else {
                let idx = rgbToANSI256(r: r, g: g, b: b)
                appendDecimal(isBackground ? 48 : 38, to: &buf)
                buf.append(0x3B)
                buf.append(0x35)
                buf.append(0x3B)
                appendDecimal(idx, to: &buf)
            }
        default:
            appendDecimal(isBackground ? 49 : 39, to: &buf)
        }
    }

    private static func rgbToANSI256(r: Int, g: Int, b: Int) -> Int {
        if r == g && g == b {
            if r < 8 { return 16 }
            if r > 248 { return 231 }
            return 232 + ((r - 8) * 24) / 247
        }
        let r6 = (r * 5) / 255
        let g6 = (g * 5) / 255
        let b6 = (b * 5) / 255
        return 16 + 36 * r6 + 6 * g6 + b6
    }

    @inline(__always)
    private static func appendDecimal(_ value: Int, to buf: inout [UInt8]) {
        if value < 10 {
            buf.append(UInt8(48 + value))
            return
        }
        if value < 100 {
            buf.append(UInt8(48 + value / 10))
            buf.append(UInt8(48 + value % 10))
            return
        }
        var digits = InlineArray<10, UInt8>(repeating: 0)
        var v = value
        var count = 0
        while v > 0 {
            digits[count] = UInt8(48 + (v % 10))
            v /= 10
            count += 1
        }
        for i in stride(from: count - 1, through: 0, by: -1) {
            buf.append(digits[i])
        }
    }
}
