public enum DisplayWidth {
    public static func cellWidth(of character: Character) -> Int {
        if let ascii = character.asciiValue {
            return (ascii >= 0x20 && ascii <= 0x7E) ? 1 : 0
        }
        if character.isASCII {
            return 0
        }

        let scalars = character.unicodeScalars
        var hasVS15 = false
        var hasVS16 = false
        var hasZWJ = false
        var hasKeycap = false
        var hasEmoji = false
        var regionalIndicatorCount = 0
        var baseScalar: Unicode.Scalar?

        for scalar in scalars {
            let v = scalar.value
            if v == 0xFE0E {
                hasVS15 = true
                continue
            }
            if v == 0xFE0F {
                hasVS16 = true
                continue
            }
            if v == 0x200D {
                hasZWJ = true
                continue
            }
            if v == 0x20E3 {
                hasKeycap = true
                continue
            }
            if v >= 0x1F1E6 && v <= 0x1F1FF {
                regionalIndicatorCount += 1
            }
            if scalar.properties.isEmoji {
                hasEmoji = true
            }
            if baseScalar == nil && !isZeroWidthScalar(scalar) {
                baseScalar = scalar
            }
        }

        let width: Int
        if regionalIndicatorCount >= 2 {
            width = 2
        } else if hasZWJ && hasEmoji {
            width = 2
        } else if hasKeycap {
            width = 2
        } else if let base = baseScalar {
            if hasVS16 && base.properties.isEmoji {
                width = 2
            } else if !hasVS15 && base.properties.isEmojiPresentation {
                width = 2
            } else if isEastAsianWide(base.value) {
                width = 2
            } else {
                width = 1
            }
        } else {
            return 0
        }

        // Cell stores up to 16 UTF-8 bytes inline and falls back to 1-column U+FFFD on overflow.
        if width == 2 && character.utf8.count > Cell.maxInlineUTF8Bytes {
            return 1
        }
        return width
    }

    public static func displayWidth(of text: String) -> Int {
        var isAllASCII = true
        var asciiWidth = 0
        for byte in text.utf8 {
            if byte >= 0x80 {
                isAllASCII = false
                break
            }
            if byte >= 0x20 && byte <= 0x7E {
                asciiWidth += 1
            }
        }
        if isAllASCII {
            return asciiWidth
        }

        var total = 0
        for ch in text {
            total += cellWidth(of: ch)
        }
        return total
    }

    public static func truncate(
        _ text: String,
        maxColumns: Int,
        ellipsis: Character = "…"
    ) -> String {
        guard maxColumns > 0 else { return "" }
        if displayWidth(of: text) <= maxColumns {
            return text
        }

        let ellipsisWidth = cellWidth(of: ellipsis)
        if ellipsisWidth > maxColumns {
            var out = ""
            var used = 0
            for ch in text {
                let w = cellWidth(of: ch)
                if used + w > maxColumns { break }
                out.append(ch)
                used += w
            }
            return out
        }

        let budget = maxColumns - ellipsisWidth
        var out = ""
        out.reserveCapacity(min(text.utf8.count, maxColumns * 4))
        var used = 0
        for ch in text {
            let w = cellWidth(of: ch)
            if used + w > budget { break }
            out.append(ch)
            used += w
        }
        out.append(ellipsis)
        return out
    }

    private static func isZeroWidthScalar(_ scalar: Unicode.Scalar) -> Bool {
        let v = scalar.value
        if v < 0x20 || (v >= 0x7F && v <= 0x9F) {
            return true
        }
        if (v >= 0x1160 && v <= 0x11FF) || (v >= 0xD7B0 && v <= 0xD7FF) {
            return true
        }
        if scalar.properties.isDefaultIgnorableCodePoint {
            return true
        }
        switch scalar.properties.generalCategory {
        case .nonspacingMark, .enclosingMark, .format, .control:
            return true
        default:
            return false
        }
    }

    private static func isEastAsianWide(_ v: UInt32) -> Bool {
        if v < 0x1100 { return false }
        switch v {
        case 0x1100...0x115F,
             0x2329...0x232A,
             0x2E80...0x303E,
             0x3040...0x3247,
             0x3250...0x4DBF,
             0x4E00...0xA4CF,
             0xA960...0xA97F,
             0xAC00...0xD7A3,
             0xF900...0xFAFF,
             0xFE10...0xFE19,
             0xFE30...0xFE6F,
             0xFF00...0xFF60,
             0xFFE0...0xFFE6,
             0x16FE0...0x16FFF,
             0x17000...0x187FF,
             0x18800...0x18AFF,
             0x18B00...0x18CFF,
             0x18D00...0x18D7F,
             0x1AFF0...0x1B2FF,
             0x1F200...0x1F2FF,
             0x20000...0x2FFFD,
             0x30000...0x3FFFD:
            return true
        default:
            return false
        }
    }
}
