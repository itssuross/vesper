public struct CellAttributes: OptionSet, BitwiseCopyable, Sendable, Equatable {
    public let rawValue: UInt16

    public init(rawValue: UInt16) {
        self.rawValue = rawValue
    }

    public static let bold          = CellAttributes(rawValue: 1 << 0)
    public static let dim           = CellAttributes(rawValue: 1 << 1)
    public static let italic        = CellAttributes(rawValue: 1 << 2)
    public static let underline     = CellAttributes(rawValue: 1 << 3)
    public static let reverse       = CellAttributes(rawValue: 1 << 4)
    public static let strikethrough = CellAttributes(rawValue: 1 << 5)
}

public enum TerminalColor: Sendable, Equatable {
    case `default`
    case ansi(UInt8)
    case rgb(UInt8, UInt8, UInt8)

    public var packed: UInt32 {
        switch self {
        case .default:
            return 0
        case .rgb(let r, let g, let b):
            return (UInt32(r) << 24) | (UInt32(g) << 16) | (UInt32(b) << 8) | 1
        case .ansi(let index):
            return (UInt32(index) << 8) | 2
        }
    }

    public init(packed: UInt32) {
        switch packed & 0xFF {
        case 1:
            let r = UInt8((packed >> 24) & 0xFF)
            let g = UInt8((packed >> 16) & 0xFF)
            let b = UInt8((packed >> 8) & 0xFF)
            self = .rgb(r, g, b)
        case 2:
            let index = UInt8((packed >> 8) & 0xFF)
            self = .ansi(index)
        default:
            self = .default
        }
    }

    public static func unpack(_ packed: UInt32) -> TerminalColor {
        TerminalColor(packed: packed)
    }
}

// 32-byte L1-aligned layout (2 cells per 64-byte Apple Silicon cache line):
// [0..15] utf8, [16] utf8Len, [17] width, [18..19] attrs,
// [20..23] fgPacked, [24..27] bgPacked, [28..31] hyperlinkID.
public struct Cell: Equatable, BitwiseCopyable, Sendable {
    public static let maxInlineUTF8Bytes = 16

    public var utf8: InlineArray<16, UInt8>
    public var utf8Len: UInt8
    public var width: UInt8
    public var attrs: UInt16
    public var fgPacked: UInt32
    public var bgPacked: UInt32
    public var hyperlinkID: UInt32

    public init() {
        var bytes = InlineArray<16, UInt8>(repeating: 0)
        bytes[0] = 0x20
        self.utf8 = bytes
        self.utf8Len = 1
        self.width = 1
        self.attrs = 0
        self.fgPacked = 0
        self.bgPacked = 0
        self.hyperlinkID = 0
    }

    public init(
        utf8: InlineArray<16, UInt8>,
        utf8Len: UInt8,
        width: UInt8,
        attrs: UInt16,
        fgPacked: UInt32,
        bgPacked: UInt32,
        hyperlinkID: UInt32
    ) {
        self.utf8 = utf8
        self.utf8Len = utf8Len
        self.width = width
        self.attrs = attrs
        self.fgPacked = fgPacked
        self.bgPacked = bgPacked
        self.hyperlinkID = hyperlinkID
    }

    public var attributes: CellAttributes {
        CellAttributes(rawValue: attrs)
    }

    public var foreground: TerminalColor {
        TerminalColor(packed: fgPacked)
    }

    public var background: TerminalColor {
        TerminalColor(packed: bgPacked)
    }

    public static func blank(
        fg: TerminalColor = .default,
        bg: TerminalColor = .default
    ) -> Cell {
        var bytes = InlineArray<16, UInt8>(repeating: 0)
        bytes[0] = 0x20
        return Cell(
            utf8: bytes,
            utf8Len: 1,
            width: 1,
            attrs: 0,
            fgPacked: fg.packed,
            bgPacked: bg.packed,
            hyperlinkID: 0
        )
    }

    public static func continuation(bg: TerminalColor = .default) -> Cell {
        Cell(
            utf8: InlineArray<16, UInt8>(repeating: 0),
            utf8Len: 0,
            width: 0,
            attrs: 0,
            fgPacked: 0,
            bgPacked: bg.packed,
            hyperlinkID: 0
        )
    }

    public static func make(
        _ character: Character,
        width: UInt8 = 1,
        attrs: CellAttributes = [],
        fg: TerminalColor = .default,
        bg: TerminalColor = .default,
        hyperlinkID: UInt32 = 0
    ) -> Cell {
        var bytes = InlineArray<16, UInt8>(repeating: 0)
        var count = 0
        var overflow = false
        for byte in character.utf8 {
            if count == Self.maxInlineUTF8Bytes {
                overflow = true
                break
            }
            bytes[count] = byte
            count += 1
        }

        let finalWidth: UInt8
        let finalLen: UInt8
        if overflow {
            bytes = InlineArray<16, UInt8>(repeating: 0)
            bytes[0] = 0xEF
            bytes[1] = 0xBF
            bytes[2] = 0xBD
            finalLen = 3
            finalWidth = 1
        } else {
            finalLen = UInt8(count)
            finalWidth = width
        }

        return Cell(
            utf8: bytes,
            utf8Len: finalLen,
            width: finalWidth,
            attrs: attrs.rawValue,
            fgPacked: fg.packed,
            bgPacked: bg.packed,
            hyperlinkID: hyperlinkID
        )
    }

    public static func == (lhs: Cell, rhs: Cell) -> Bool {
        guard lhs.utf8Len == rhs.utf8Len,
              lhs.width == rhs.width,
              lhs.attrs == rhs.attrs,
              lhs.fgPacked == rhs.fgPacked,
              lhs.bgPacked == rhs.bgPacked,
              lhs.hyperlinkID == rhs.hyperlinkID
        else {
            return false
        }
        let len = Int(lhs.utf8Len)
        for i in 0..<len {
            if lhs.utf8[i] != rhs.utf8[i] {
                return false
            }
        }
        return true
    }
}
