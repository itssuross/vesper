import VesperCore

public struct PreviewMetadata: Sendable, Equatable {
    public let typeIdentifier: String
    public let typeDescription: String
    public let byteSize: Int64
    public let permissions: UInt32
    public let symlinkTarget: String?

    public init(
        typeIdentifier: String,
        typeDescription: String,
        byteSize: Int64,
        permissions: UInt32,
        symlinkTarget: String? = nil
    ) {
        self.typeIdentifier = typeIdentifier
        self.typeDescription = typeDescription
        self.byteSize = byteSize
        self.permissions = permissions
        self.symlinkTarget = symlinkTarget
    }
}

public struct PreviewImage: Sendable, Equatable {
    public let pngBytes: [UInt8]
    public let pixelWidth: Int
    public let pixelHeight: Int

    public init(pngBytes: [UInt8], pixelWidth: Int, pixelHeight: Int) {
        self.pngBytes = pngBytes
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
    }
}

public enum PreviewContent: Sendable, Equatable {
    case empty
    case directory(entries: [FileEntry], totalCount: Int)
    case text(lines: [String], truncated: Bool)
    case hex(lines: [String], totalBytes: Int64, truncated: Bool)
    case image(PreviewImage, metadata: PreviewMetadata)
    case metadataOnly(PreviewMetadata)
    case error(String)
}

public struct PreviewRequest: Sendable, Equatable, Hashable {
    public let entry: FileEntry
    public let maxTextLines: Int
    public let maxTextBytes: Int
    public let maxPixelWidth: Int
    public let maxPixelHeight: Int
    public let allowGraphics: Bool
    public let showHidden: Bool
    public let sortOptions: SortOptions

    public init(
        entry: FileEntry,
        maxTextLines: Int = 200,
        maxTextBytes: Int = 65_536,
        maxPixelWidth: Int = 0,
        maxPixelHeight: Int = 0,
        allowGraphics: Bool = true,
        showHidden: Bool = false,
        sortOptions: SortOptions = .default
    ) {
        self.entry = entry
        self.maxTextLines = maxTextLines
        self.maxTextBytes = maxTextBytes
        self.maxPixelWidth = maxPixelWidth
        self.maxPixelHeight = maxPixelHeight
        self.allowGraphics = allowGraphics
        self.showHidden = showHidden
        self.sortOptions = sortOptions
    }
}

public struct PreviewResult: Sendable, Equatable {
    public let path: String
    public let kind: PreviewKind
    public let content: PreviewContent

    public init(path: String, kind: PreviewKind, content: PreviewContent) {
        self.path = path
        self.kind = kind
        self.content = content
    }
}
