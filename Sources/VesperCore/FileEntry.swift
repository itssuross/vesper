public enum EntryKind: Sendable, Equatable, Hashable {
    case file
    case directory
    case symlink
    case socket
    case fifo
    case blockDevice
    case charDevice
    case unknown
}

public struct FileEntry: Sendable, Equatable, Hashable, Identifiable {
    public var id: String { fullPath }

    public let name: String
    public let fullPath: String
    public let kind: EntryKind
    public let size: Int64
    public let modifiedSeconds: Int64
    public let modifiedNanoseconds: Int32
    public let permissions: UInt32
    public let isHidden: Bool
    public let isSymlink: Bool
    public let isPackage: Bool
    public let symlinkTarget: String?
    public let symlinkTargetKind: EntryKind?
    public let isBrokenSymlink: Bool

    public init(
        name: String,
        fullPath: String,
        kind: EntryKind,
        size: Int64 = 0,
        modifiedSeconds: Int64 = 0,
        modifiedNanoseconds: Int32 = 0,
        permissions: UInt32 = 0,
        isHidden: Bool = false,
        isSymlink: Bool = false,
        isPackage: Bool = false,
        symlinkTarget: String? = nil,
        symlinkTargetKind: EntryKind? = nil,
        isBrokenSymlink: Bool = false
    ) {
        self.name = name
        self.fullPath = fullPath
        self.kind = kind
        self.size = size
        self.modifiedSeconds = modifiedSeconds
        self.modifiedNanoseconds = modifiedNanoseconds
        self.permissions = permissions
        self.isHidden = isHidden
        self.isSymlink = isSymlink
        self.isPackage = isPackage
        self.symlinkTarget = symlinkTarget
        self.symlinkTargetKind = symlinkTargetKind
        self.isBrokenSymlink = isBrokenSymlink
    }

    public var isNavigableDirectory: Bool {
        guard !isPackage else { return false }
        if kind == .directory {
            return true
        }
        return kind == .symlink && symlinkTargetKind == .directory
    }

    public var fileExtension: String {
        guard kind != .directory else { return "" }
        guard let dotIndex = name.lastIndex(of: ".") else { return "" }
        if dotIndex == name.startIndex { return "" }
        let afterDot = name.index(after: dotIndex)
        if afterDot == name.endIndex { return "" }
        return name[afterDot...].lowercased()
    }
}
