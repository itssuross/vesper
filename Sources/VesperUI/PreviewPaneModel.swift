import VesperCore

public enum PreviewPaneModel: Sendable, Equatable {
    case empty
    case loading
    case directory(entries: [FileEntry], totalCount: Int)
    case text(lines: [String], truncated: Bool)
    case hex(lines: [String], totalBytes: Int64, truncated: Bool)
    case image(pixelWidth: Int, pixelHeight: Int, metadataLines: [String])
    case metadata(lines: [String])
    case error(String)
}

public struct PaneRect: Sendable, Equatable {
    public let x: Int
    public let y: Int
    public let width: Int
    public let height: Int

    public init(x: Int, y: Int, width: Int, height: Int) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public var isEmpty: Bool {
        width <= 0 || height <= 0
    }
}

public struct RenderOutput: Sendable, Equatable {
    public let layout: ColumnLayout
    public let imagePlacement: PaneRect?

    public init(layout: ColumnLayout, imagePlacement: PaneRect?) {
        self.layout = layout
        self.imagePlacement = imagePlacement
    }
}
