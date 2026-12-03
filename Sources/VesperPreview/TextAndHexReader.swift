import Darwin
import VesperFS

public enum TextAndHexReader {
    private static let binaryProbeLimit = 8_192

    public static func read(
        path: String,
        maxBytes: Int = 65_536,
        maxLines: Int = 200
    ) throws(ErrnoError) -> (kind: PreviewKind, content: PreviewContent) {
        var fd: Int32 = -1
        while true {
            fd = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
            if fd >= 0 { break }
            let err = errno
            if err == EINTR { continue }
            throw ErrnoError(err)
        }
        defer { close(fd) }

        var st = stat()
        guard fstat(fd, &st) == 0 else {
            throw ErrnoError(errno)
        }

        let fileType = st.st_mode & S_IFMT
        guard fileType == S_IFREG else {
            if fileType == S_IFDIR {
                throw ErrnoError(EISDIR)
            }
            throw ErrnoError(EINVAL)
        }

        let totalBytes = Int64(st.st_size)
        let byteLimit = max(0, maxBytes)
        let lineLimit = max(0, maxLines)

        if totalBytes == 0 {
            return (.empty, .empty)
        }

        if byteLimit == 0 {
            return (.text, .text(lines: [], truncated: true))
        }

        var buffer = [UInt8](repeating: 0, count: byteLimit)
        var totalRead = 0
        while totalRead < byteLimit {
            let n = buffer.withUnsafeMutableBytes { raw -> Int in
                guard let base = raw.baseAddress else { return 0 }
                return Darwin.read(fd, base.advanced(by: totalRead), byteLimit - totalRead)
            }
            if n > 0 {
                totalRead += n
            } else if n == 0 {
                break
            } else {
                let err = errno
                if err == EINTR { continue }
                if err == EAGAIN || err == EWOULDBLOCK { break }
                throw ErrnoError(err)
            }
        }

        if totalRead == 0 {
            return (.empty, .empty)
        }

        let slice = buffer[0..<totalRead]
        let byteTruncated = totalBytes > Int64(totalRead)

        if isBinary(slice) {
            let formatted = formatHex(slice, totalBytes: totalBytes, maxLines: lineLimit, byteTruncated: byteTruncated)
            return (.binary, formatted)
        }

        let decoded = String(decoding: slice, as: UTF8.self)
        let sanitized = sanitizeText(decoded)
        let (lines, lineTruncated) = splitLines(sanitized, maxLines: lineLimit)
        return (.text, .text(lines: lines, truncated: lineTruncated || byteTruncated))
    }

    static func isBinary(_ bytes: ArraySlice<UInt8>) -> Bool {
        let sampleCount = min(bytes.count, binaryProbeLimit)
        guard sampleCount > 0 else { return false }

        var controlCount = 0
        let end = bytes.startIndex + sampleCount
        var idx = bytes.startIndex
        while idx < end {
            let b = bytes[idx]
            if b == 0x00 {
                return true
            }
            if (b < 0x20 && b != 0x09 && b != 0x0A && b != 0x0D && b != 0x0C && b != 0x1B) || b == 0x7F {
                controlCount += 1
            }
            idx += 1
        }

        return controlCount * 10 > sampleCount
    }

    static func sanitizeText(_ raw: String) -> String {
        var result = ""
        result.reserveCapacity(raw.utf8.count)

        let scalars = raw.unicodeScalars
        var i = scalars.startIndex
        let end = scalars.endIndex

        while i < end {
            let s = scalars[i]
            let v = s.value

            if v == 0x1B {
                i = consumeEscapeSequence(scalars, from: i)
                continue
            }

            if v == 0x9B {
                i = consumeCSI(scalars, from: scalars.index(after: i))
                continue
            }

            if v == 0x9D {
                i = consumeOSC(scalars, from: scalars.index(after: i))
                continue
            }

            if v == 0x0D {
                result.append("\n")
                let next = scalars.index(after: i)
                if next < end && scalars[next].value == 0x0A {
                    i = scalars.index(after: next)
                } else {
                    i = next
                }
                continue
            }

            if v == 0x09 {
                result.append("    ")
                i = scalars.index(after: i)
                continue
            }

            if v == 0x0A {
                result.append("\n")
                i = scalars.index(after: i)
                continue
            }

            if v < 0x20 || v == 0x7F || (v >= 0x80 && v <= 0x9F) {
                i = scalars.index(after: i)
                continue
            }

            result.unicodeScalars.append(s)
            i = scalars.index(after: i)
        }

        return result
    }

    private static func consumeEscapeSequence(
        _ scalars: String.UnicodeScalarView,
        from escIndex: String.UnicodeScalarView.Index
    ) -> String.UnicodeScalarView.Index {
        let end = scalars.endIndex
        let next = scalars.index(after: escIndex)
        guard next < end else { return end }

        switch scalars[next].value {
        case 0x5B: // '[' CSI
            return consumeCSI(scalars, from: scalars.index(after: next))
        case 0x5D: // ']' OSC
            return consumeOSC(scalars, from: scalars.index(after: next))
        case 0x50, 0x58, 0x5E, 0x5F: // DCS, SOS, PM, APC
            return consumeStringTerminated(scalars, from: scalars.index(after: next))
        default:
            var cursor = next
            while cursor < end, scalars[cursor].value >= 0x20 && scalars[cursor].value <= 0x2F {
                cursor = scalars.index(after: cursor)
            }
            if cursor < end, scalars[cursor].value >= 0x30 && scalars[cursor].value <= 0x7E {
                return scalars.index(after: cursor)
            }
            return next
        }
    }

    private static func consumeCSI(
        _ scalars: String.UnicodeScalarView,
        from start: String.UnicodeScalarView.Index
    ) -> String.UnicodeScalarView.Index {
        let end = scalars.endIndex
        var cursor = start
        while cursor < end {
            let v = scalars[cursor].value
            if v >= 0x40 && v <= 0x7E {
                return scalars.index(after: cursor)
            }
            if v >= 0x20 && v <= 0x3F {
                cursor = scalars.index(after: cursor)
                continue
            }
            return cursor
        }
        return end
    }

    private static func consumeOSC(
        _ scalars: String.UnicodeScalarView,
        from start: String.UnicodeScalarView.Index
    ) -> String.UnicodeScalarView.Index {
        let end = scalars.endIndex
        var cursor = start
        while cursor < end {
            let v = scalars[cursor].value
            if v == 0x07 {
                return scalars.index(after: cursor)
            }
            if v == 0x1B {
                let afterEsc = scalars.index(after: cursor)
                if afterEsc < end && scalars[afterEsc].value == 0x5C {
                    return scalars.index(after: afterEsc)
                }
                return cursor
            }
            if v == 0x9C {
                return scalars.index(after: cursor)
            }
            cursor = scalars.index(after: cursor)
        }
        return end
    }

    private static func consumeStringTerminated(
        _ scalars: String.UnicodeScalarView,
        from start: String.UnicodeScalarView.Index
    ) -> String.UnicodeScalarView.Index {
        let end = scalars.endIndex
        var cursor = start
        while cursor < end {
            let v = scalars[cursor].value
            if v == 0x1B {
                let afterEsc = scalars.index(after: cursor)
                if afterEsc < end && scalars[afterEsc].value == 0x5C {
                    return scalars.index(after: afterEsc)
                }
                return cursor
            }
            if v == 0x9C {
                return scalars.index(after: cursor)
            }
            cursor = scalars.index(after: cursor)
        }
        return end
    }

    private static func splitLines(_ text: String, maxLines: Int) -> ([String], Bool) {
        guard maxLines > 0 else {
            return ([], !text.isEmpty)
        }
        guard !text.isEmpty else {
            return ([], false)
        }

        var lines: [String] = []
        lines.reserveCapacity(min(maxLines, 64))

        var start = text.startIndex
        var idx = start
        let end = text.endIndex

        while idx < end {
            if text[idx] == "\n" {
                if lines.count == maxLines {
                    return (lines, true)
                }
                lines.append(String(text[start..<idx]))
                idx = text.index(after: idx)
                start = idx
            } else {
                idx = text.index(after: idx)
            }
        }

        if start < end {
            if lines.count == maxLines {
                return (lines, true)
            }
            lines.append(String(text[start..<end]))
        }

        return (lines, false)
    }

    private static func formatHex(
        _ bytes: ArraySlice<UInt8>,
        totalBytes: Int64,
        maxLines: Int,
        byteTruncated: Bool
    ) -> PreviewContent {
        guard maxLines > 0 else {
            return .hex(lines: [], totalBytes: totalBytes, truncated: totalBytes > 0)
        }

        let hexDigits: [UInt8] = Array("0123456789abcdef".utf8)
        let bytesToFormat = min(bytes.count, maxLines * 16)
        let lineCount = (bytesToFormat + 15) / 16

        var lines: [String] = []
        lines.reserveCapacity(lineCount)

        for row in 0..<lineCount {
            let offset = row * 16
            let rowEnd = min(offset + 16, bytesToFormat)

            var out: [UInt8] = []
            out.reserveCapacity(78)

            for shift in stride(from: 28, through: 0, by: -4) {
                out.append(hexDigits[(offset >> shift) & 0xF])
            }
            out.append(0x20)
            out.append(0x20)

            for col in 0..<16 {
                if col == 8 {
                    out.append(0x20)
                }
                let index = offset + col
                if index < rowEnd {
                    let b = bytes[bytes.startIndex + index]
                    out.append(hexDigits[Int(b >> 4)])
                    out.append(hexDigits[Int(b & 0x0F)])
                } else {
                    out.append(0x20)
                    out.append(0x20)
                }
                if col < 15 {
                    out.append(0x20)
                }
            }

            out.append(0x20)
            out.append(0x20)
            out.append(0x7C) // '|'

            for index in offset..<rowEnd {
                let b = bytes[bytes.startIndex + index]
                out.append((b >= 0x20 && b <= 0x7E) ? b : 0x2E) // '.'
            }

            out.append(0x7C) // '|'
            lines.append(String(decoding: out, as: UTF8.self))
        }

        let truncated = byteTruncated || bytesToFormat < bytes.count || totalBytes > Int64(bytesToFormat)
        return .hex(lines: lines, totalBytes: totalBytes, truncated: truncated)
    }
}
