import VesperCore
import VesperTerminal

public enum Formatting {
    public static func formatByteSize(_ bytes: Int64) -> String {
        let clamped = max(Int64(0), bytes)
        if clamped < 1024 {
            return "\(clamped) B"
        }

        let units = ["K", "M", "G", "T"]
        var value = Double(clamped) / 1024.0
        var unitIndex = 0

        while unitIndex < units.count - 1 {
            let roundedTenths = Int64((value * 10.0).rounded())
            if roundedTenths < 10240 {
                break
            }
            value /= 1024.0
            unitIndex += 1
        }

        let tenths = Int64((value * 10.0).rounded())
        let whole = tenths / 10
        let fraction = tenths % 10
        return "\(whole).\(fraction) \(units[unitIndex])"
    }

    public static func formatPermissions(_ mode: UInt32, kind: EntryKind) -> String {
        var out = ""
        out.reserveCapacity(10)

        switch kind {
        case .directory:
            out.append("d")
        case .symlink:
            out.append("l")
        case .socket:
            out.append("s")
        case .fifo:
            out.append("p")
        case .blockDevice:
            out.append("b")
        case .charDevice:
            out.append("c")
        case .file, .unknown:
            out.append("-")
        }

        out.append((mode & 0o400) != 0 ? "r" : "-")
        out.append((mode & 0o200) != 0 ? "w" : "-")
        if (mode & 0o4000) != 0 {
            out.append((mode & 0o100) != 0 ? "s" : "S")
        } else {
            out.append((mode & 0o100) != 0 ? "x" : "-")
        }

        out.append((mode & 0o040) != 0 ? "r" : "-")
        out.append((mode & 0o020) != 0 ? "w" : "-")
        if (mode & 0o2000) != 0 {
            out.append((mode & 0o010) != 0 ? "s" : "S")
        } else {
            out.append((mode & 0o010) != 0 ? "x" : "-")
        }

        out.append((mode & 0o004) != 0 ? "r" : "-")
        out.append((mode & 0o002) != 0 ? "w" : "-")
        if (mode & 0o1000) != 0 {
            out.append((mode & 0o001) != 0 ? "t" : "T")
        } else {
            out.append((mode & 0o001) != 0 ? "x" : "-")
        }

        return out
    }

    public static func abbreviateHomePath(_ path: String, homeDirectory: String?) -> String {
        guard var home = homeDirectory, !home.isEmpty else {
            return path
        }
        while home.count > 1 && home.hasSuffix("/") {
            home.removeLast()
        }
        guard home != "/" else {
            return path
        }
        if path == home {
            return "~"
        }
        if path.hasPrefix(home) {
            let boundary = path.index(path.startIndex, offsetBy: home.count)
            if boundary < path.endIndex && path[boundary] == "/" {
                return "~" + path[boundary...]
            }
        }
        return path
    }

    public static func middleTruncate(
        _ text: String,
        maxColumns: Int,
        ellipsis: Character = "…"
    ) -> String {
        guard maxColumns > 0 else { return "" }
        if DisplayWidth.displayWidth(of: text) <= maxColumns {
            return text
        }

        let ellipsisWidth = DisplayWidth.cellWidth(of: ellipsis)
        if maxColumns <= ellipsisWidth {
            return DisplayWidth.truncate(text, maxColumns: maxColumns, ellipsis: ellipsis)
        }

        let available = maxColumns - ellipsisWidth
        let headTarget = available / 2
        let chars = Array(text)

        var head = ""
        var headUsed = 0
        var headCount = 0
        for ch in chars {
            let w = DisplayWidth.cellWidth(of: ch)
            if headUsed + w > headTarget {
                break
            }
            head.append(ch)
            headUsed += w
            headCount += 1
        }

        let tailTarget = available - headUsed
        var tailChars: [Character] = []
        var tailUsed = 0
        var idx = chars.count - 1
        while idx >= headCount {
            let ch = chars[idx]
            let w = DisplayWidth.cellWidth(of: ch)
            if tailUsed + w > tailTarget {
                break
            }
            tailChars.append(ch)
            tailUsed += w
            idx -= 1
        }

        var result = head
        result.append(ellipsis)
        for ch in tailChars.reversed() {
            result.append(ch)
        }
        return result
    }
}
