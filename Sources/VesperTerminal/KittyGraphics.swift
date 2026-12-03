public enum KittyGraphics {
    // 3072 raw bytes encode to exactly 4096 Base64 ASCII bytes (protocol max per chunk, multiple of 4).
    private static let maxRawChunkBytes = 3072

    private static let base64Table: InlineArray<64, UInt8> = [
        0x41, 0x42, 0x43, 0x44, 0x45, 0x46, 0x47, 0x48,
        0x49, 0x4A, 0x4B, 0x4C, 0x4D, 0x4E, 0x4F, 0x50,
        0x51, 0x52, 0x53, 0x54, 0x55, 0x56, 0x57, 0x58,
        0x59, 0x5A, 0x61, 0x62, 0x63, 0x64, 0x65, 0x66,
        0x67, 0x68, 0x69, 0x6A, 0x6B, 0x6C, 0x6D, 0x6E,
        0x6F, 0x70, 0x71, 0x72, 0x73, 0x74, 0x75, 0x76,
        0x77, 0x78, 0x79, 0x7A, 0x30, 0x31, 0x32, 0x33,
        0x34, 0x35, 0x36, 0x37, 0x38, 0x39, 0x2B, 0x2F,
    ]

    public static func encodePNG(
        _ pngBytes: [UInt8],
        imageID: UInt32,
        cols: Int,
        rows: Int
    ) -> [UInt8] {
        guard !pngBytes.isEmpty, cols > 0, rows > 0 else { return [] }
        return encodeChunked(
            payload: pngBytes,
            firstHeaderPrefix: { out, more in
                appendLiteral("\u{1B}_Ga=T,f=100,i=", to: &out)
                appendDecimal(UInt64(imageID), to: &out)
                appendLiteral(",c=", to: &out)
                appendDecimal(UInt64(cols), to: &out)
                appendLiteral(",r=", to: &out)
                appendDecimal(UInt64(rows), to: &out)
                appendLiteral(",C=1,q=2,m=", to: &out)
                out.append(more ? 0x31 : 0x30)
                out.append(0x3B)
            }
        )
    }

    public static func encodeRGBA(
        _ rgbaBytes: [UInt8],
        width: Int,
        height: Int,
        imageID: UInt32,
        cols: Int,
        rows: Int
    ) -> [UInt8] {
        guard !rgbaBytes.isEmpty, width > 0, height > 0, cols > 0, rows > 0 else { return [] }
        return encodeChunked(
            payload: rgbaBytes,
            firstHeaderPrefix: { out, more in
                appendLiteral("\u{1B}_Ga=T,f=32,s=", to: &out)
                appendDecimal(UInt64(width), to: &out)
                appendLiteral(",v=", to: &out)
                appendDecimal(UInt64(height), to: &out)
                appendLiteral(",i=", to: &out)
                appendDecimal(UInt64(imageID), to: &out)
                appendLiteral(",c=", to: &out)
                appendDecimal(UInt64(cols), to: &out)
                appendLiteral(",r=", to: &out)
                appendDecimal(UInt64(rows), to: &out)
                appendLiteral(",C=1,q=2,m=", to: &out)
                out.append(more ? 0x31 : 0x30)
                out.append(0x3B)
            }
        )
    }

    public static func deleteImage(id: UInt32) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(32)
        appendLiteral("\u{1B}_Ga=d,d=I,i=", to: &out)
        appendDecimal(UInt64(id), to: &out)
        appendLiteral(",q=2\u{1B}\\", to: &out)
        return out
    }

    public static func deleteAllImages() -> [UInt8] {
        Array("\u{1B}_Ga=d,d=A,q=2\u{1B}\\".utf8)
    }

    public static func targetPixelSize(
        paneCols: Int,
        paneRows: Int,
        terminalSize: TerminalSize
    ) -> (width: Int, height: Int) {
        let cellW = terminalSize.cellWidthPx
        let cellH = terminalSize.cellHeightPx
        guard paneCols > 0, paneRows > 0, cellW > 0, cellH > 0 else {
            return (0, 0)
        }
        let width = max(1, Int((Double(paneCols) * cellW).rounded()))
        let height = max(1, Int((Double(paneRows) * cellH).rounded()))
        return (width, height)
    }

    public static func fittedCellSize(
        imagePixelWidth: Int,
        imagePixelHeight: Int,
        paneCols: Int,
        paneRows: Int,
        terminalSize: TerminalSize
    ) -> (cols: Int, rows: Int) {
        guard paneCols > 0, paneRows > 0 else {
            return (0, 0)
        }
        guard imagePixelWidth > 0, imagePixelHeight > 0 else {
            return (paneCols, paneRows)
        }

        let rawCellW = terminalSize.cellWidthPx
        let rawCellH = terminalSize.cellHeightPx
        // Fall back to a 1:2 monospace cell aspect ratio when TIOCGWINSZ pixel metrics are absent.
        let hasPixelMetrics = rawCellW > 0 && rawCellH > 0
        let cellW = hasPixelMetrics ? rawCellW : 1.0
        let cellH = hasPixelMetrics ? rawCellH : 2.0

        let panePxW = Double(paneCols) * cellW
        let panePxH = Double(paneRows) * cellH
        let imgW = Double(imagePixelWidth)
        let imgH = Double(imagePixelHeight)

        let scale = min(panePxW / imgW, panePxH / imgH)
        let fittedCols = min(paneCols, max(1, Int(((imgW * scale) / cellW).rounded())))
        let fittedRows = min(paneRows, max(1, Int(((imgH * scale) / cellH).rounded())))
        return (fittedCols, fittedRows)
    }

    public static func encodeBase64(_ input: [UInt8]) -> [UInt8] {
        guard !input.isEmpty else { return [] }
        var out: [UInt8] = []
        out.reserveCapacity(((input.count + 2) / 3) * 4)
        appendBase64(input[0..<input.count], to: &out)
        return out
    }

    private static func encodeChunked(
        payload: [UInt8],
        firstHeaderPrefix: (inout [UInt8], Bool) -> Void
    ) -> [UInt8] {
        let b64Len = ((payload.count + 2) / 3) * 4
        let chunkCount = (payload.count + maxRawChunkBytes - 1) / maxRawChunkBytes
        var out: [UInt8] = []
        out.reserveCapacity(b64Len + chunkCount * 64)

        var offset = 0
        var first = true
        while offset < payload.count {
            let end = min(offset + maxRawChunkBytes, payload.count)
            let more = end < payload.count
            if first {
                firstHeaderPrefix(&out, more)
                first = false
            } else {
                appendLiteral("\u{1B}_Gm=", to: &out)
                out.append(more ? 0x31 : 0x30)
                out.append(0x3B)
            }
            appendBase64(payload[offset..<end], to: &out)
            out.append(0x1B)
            out.append(0x5C)
            offset = end
        }
        return out
    }

    private static func appendBase64(_ slice: ArraySlice<UInt8>, to out: inout [UInt8]) {
        let table = base64Table
        var i = slice.startIndex
        let end = slice.endIndex

        while i + 3 <= end {
            let b0 = UInt32(slice[i])
            let b1 = UInt32(slice[i + 1])
            let b2 = UInt32(slice[i + 2])
            let triple = (b0 << 16) | (b1 << 8) | b2
            out.append(table[Int((triple >> 18) & 0x3F)])
            out.append(table[Int((triple >> 12) & 0x3F)])
            out.append(table[Int((triple >> 6) & 0x3F)])
            out.append(table[Int(triple & 0x3F)])
            i += 3
        }

        let rem = end - i
        if rem == 1 {
            let b0 = UInt32(slice[i])
            out.append(table[Int(b0 >> 2)])
            out.append(table[Int((b0 & 0x03) << 4)])
            out.append(0x3D)
            out.append(0x3D)
        } else if rem == 2 {
            let b0 = UInt32(slice[i])
            let b1 = UInt32(slice[i + 1])
            out.append(table[Int(b0 >> 2)])
            out.append(table[Int(((b0 & 0x03) << 4) | (b1 >> 4))])
            out.append(table[Int((b1 & 0x0F) << 2)])
            out.append(0x3D)
        }
    }

    @inline(__always)
    private static func appendLiteral(_ string: StaticString, to out: inout [UInt8]) {
        string.withUTF8Buffer { buf in
            out.append(contentsOf: buf)
        }
    }

    @inline(__always)
    private static func appendDecimal(_ value: UInt64, to out: inout [UInt8]) {
        if value < 10 {
            out.append(UInt8(48 + value))
            return
        }
        var digits = InlineArray<20, UInt8>(repeating: 0)
        var v = value
        var count = 0
        while v > 0 {
            digits[count] = UInt8(48 + (v % 10))
            v /= 10
            count += 1
        }
        for i in stride(from: count - 1, through: 0, by: -1) {
            out.append(digits[i])
        }
    }
}
