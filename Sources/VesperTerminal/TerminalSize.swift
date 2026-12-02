import Darwin

public struct TerminalSize: Sendable, Equatable {
    public let rows: UInt16
    public let cols: UInt16
    public let xPixel: UInt16
    public let yPixel: UInt16

    public init(rows: UInt16, cols: UInt16, xPixel: UInt16 = 0, yPixel: UInt16 = 0) {
        self.rows = rows
        self.cols = cols
        self.xPixel = xPixel
        self.yPixel = yPixel
    }

    public var cellWidthPx: Double {
        guard cols > 0, xPixel > 0 else { return 0 }
        return Double(xPixel) / Double(cols)
    }

    public var cellHeightPx: Double {
        guard rows > 0, yPixel > 0 else { return 0 }
        return Double(yPixel) / Double(rows)
    }

    public static func current(fd: Int32 = STDOUT_FILENO) -> TerminalSize? {
        var ws = winsize()
        // TIOCGWINSZ expands to an unsigned long C macro; pass UInt explicitly for arm64 ioctl.
        guard ioctl(fd, UInt(TIOCGWINSZ), &ws) == 0, ws.ws_col > 0, ws.ws_row > 0 else {
            return nil
        }
        return TerminalSize(
            rows: ws.ws_row,
            cols: ws.ws_col,
            xPixel: ws.ws_xpixel,
            yPixel: ws.ws_ypixel
        )
    }
}
