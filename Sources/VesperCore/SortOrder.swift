public enum SortKey: Sendable, Equatable, Hashable, CaseIterable {
    case name
    case size
    case modified
    case `extension`
}

public struct SortOptions: Sendable, Equatable, Hashable {
    public var key: SortKey
    public var ascending: Bool
    public var directoriesFirst: Bool
    public var caseSensitive: Bool

    public static let `default` = SortOptions(
        key: .name,
        ascending: true,
        directoriesFirst: true,
        caseSensitive: false
    )

    public init(
        key: SortKey = .name,
        ascending: Bool = true,
        directoriesFirst: Bool = true,
        caseSensitive: Bool = false
    ) {
        self.key = key
        self.ascending = ascending
        self.directoriesFirst = directoriesFirst
        self.caseSensitive = caseSensitive
    }

    public func apply(to entries: [FileEntry], showHidden: Bool) -> [FileEntry] {
        let filtered = showHidden ? entries : entries.filter { !$0.isHidden }
        return filtered.sorted { lhs, rhs in
            if directoriesFirst && lhs.isNavigableDirectory != rhs.isNavigableDirectory {
                return lhs.isNavigableDirectory
            }

            let primary = comparePrimary(lhs, rhs)
            if primary != 0 {
                return ascending ? (primary < 0) : (primary > 0)
            }

            let tie = compareNames(lhs.name, rhs.name, caseSensitive: caseSensitive)
            if tie != 0 {
                return tie < 0
            }

            return compareUTF8(lhs.fullPath, rhs.fullPath) < 0
        }
    }

    private func comparePrimary(_ lhs: FileEntry, _ rhs: FileEntry) -> Int {
        switch key {
        case .name:
            return compareNames(lhs.name, rhs.name, caseSensitive: caseSensitive)
        case .size:
            if lhs.size != rhs.size {
                return lhs.size < rhs.size ? -1 : 1
            }
            return 0
        case .modified:
            if lhs.modifiedSeconds != rhs.modifiedSeconds {
                return lhs.modifiedSeconds < rhs.modifiedSeconds ? -1 : 1
            }
            if lhs.modifiedNanoseconds != rhs.modifiedNanoseconds {
                return lhs.modifiedNanoseconds < rhs.modifiedNanoseconds ? -1 : 1
            }
            return 0
        case .extension:
            return compareNames(lhs.fileExtension, rhs.fileExtension, caseSensitive: false)
        }
    }

    private func compareNames(_ lhs: String, _ rhs: String, caseSensitive: Bool) -> Int {
        let natural = naturalCompare(lhs, rhs, caseSensitive: caseSensitive)
        if natural != 0 {
            return natural
        }
        return compareUTF8(lhs, rhs)
    }

    private func naturalCompare(_ lhs: String, _ rhs: String, caseSensitive: Bool) -> Int {
        let lScalars = lhs.unicodeScalars
        let rScalars = rhs.unicodeScalars
        var li = lScalars.startIndex
        var ri = rScalars.startIndex

        while li < lScalars.endIndex && ri < rScalars.endIndex {
            let ls = lScalars[li]
            let rs = rScalars[ri]

            if isASCIIDigit(ls) && isASCIIDigit(rs) {
                let lStart = li
                while li < lScalars.endIndex && isASCIIDigit(lScalars[li]) {
                    li = lScalars.index(after: li)
                }
                let rStart = ri
                while ri < rScalars.endIndex && isASCIIDigit(rScalars[ri]) {
                    ri = rScalars.index(after: ri)
                }

                let numCmp = compareDigitRuns(
                    lScalars, lStart..<li,
                    rScalars, rStart..<ri
                )
                if numCmp != 0 {
                    return numCmp
                }
                continue
            }

            let lc = normalizeScalar(ls, caseSensitive: caseSensitive)
            let rc = normalizeScalar(rs, caseSensitive: caseSensitive)
            if lc != rc {
                return lc < rc ? -1 : 1
            }

            li = lScalars.index(after: li)
            ri = rScalars.index(after: ri)
        }

        if li == lScalars.endIndex && ri == rScalars.endIndex {
            return 0
        }
        return li == lScalars.endIndex ? -1 : 1
    }

    private func compareDigitRuns(
        _ lScalars: String.UnicodeScalarView,
        _ lRange: Range<String.UnicodeScalarView.Index>,
        _ rScalars: String.UnicodeScalarView,
        _ rRange: Range<String.UnicodeScalarView.Index>
    ) -> Int {
        var li = lRange.lowerBound
        while li < lRange.upperBound && lScalars[li].value == 48 {
            li = lScalars.index(after: li)
        }
        var ri = rRange.lowerBound
        while ri < rRange.upperBound && rScalars[ri].value == 48 {
            ri = rScalars.index(after: ri)
        }

        let lCount = lScalars.distance(from: li, to: lRange.upperBound)
        let rCount = rScalars.distance(from: ri, to: rRange.upperBound)
        if lCount != rCount {
            return lCount < rCount ? -1 : 1
        }

        while li < lRange.upperBound && ri < rRange.upperBound {
            let lv = lScalars[li].value
            let rv = rScalars[ri].value
            if lv != rv {
                return lv < rv ? -1 : 1
            }
            li = lScalars.index(after: li)
            ri = rScalars.index(after: ri)
        }

        return 0
    }

    private func isASCIIDigit(_ scalar: Unicode.Scalar) -> Bool {
        scalar.value >= 48 && scalar.value <= 57
    }

    private func normalizeScalar(_ scalar: Unicode.Scalar, caseSensitive: Bool) -> UInt32 {
        if caseSensitive {
            return scalar.value
        }
        if scalar.value >= 65 && scalar.value <= 90 {
            return scalar.value + 32
        }
        if scalar.value >= 128 {
            let lowered = String(scalar).lowercased()
            if let first = lowered.unicodeScalars.first {
                return first.value
            }
        }
        return scalar.value
    }

    private func compareUTF8(_ lhs: String, _ rhs: String) -> Int {
        var li = lhs.utf8.startIndex
        var ri = rhs.utf8.startIndex
        while li < lhs.utf8.endIndex && ri < rhs.utf8.endIndex {
            let lb = lhs.utf8[li]
            let rb = rhs.utf8[ri]
            if lb != rb {
                return lb < rb ? -1 : 1
            }
            li = lhs.utf8.index(after: li)
            ri = rhs.utf8.index(after: ri)
        }
        if li == lhs.utf8.endIndex && ri == rhs.utf8.endIndex {
            return 0
        }
        return li == lhs.utf8.endIndex ? -1 : 1
    }
}
