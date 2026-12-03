import VesperCore
import VesperPreview
import VesperTerminal
import VesperUI

public struct AdaptedPreview: Sendable, Equatable {
    public let model: PreviewPaneModel
    public let image: PreviewImage?

    public init(model: PreviewPaneModel, image: PreviewImage? = nil) {
        self.model = model
        self.image = image
    }
}

public struct ActiveImagePayload: Sendable, Equatable {
    public let path: String
    public let modifiedSeconds: Int64
    public let size: Int64
    public let image: PreviewImage

    public init(
        path: String,
        modifiedSeconds: Int64,
        size: Int64,
        image: PreviewImage
    ) {
        self.path = path
        self.modifiedSeconds = modifiedSeconds
        self.size = size
        self.image = image
    }
}

public enum PreviewAdapter {
    public static func adapt(
        _ result: PreviewResult,
        entryKind: EntryKind? = nil
    ) -> AdaptedPreview {
        switch result.content {
        case .empty:
            return AdaptedPreview(model: .empty)

        case .directory(let entries, let totalCount):
            return AdaptedPreview(model: .directory(entries: entries, totalCount: totalCount))

        case .text(let lines, let truncated):
            return AdaptedPreview(model: .text(lines: lines, truncated: truncated))

        case .hex(let lines, let totalBytes, let truncated):
            return AdaptedPreview(model: .hex(lines: lines, totalBytes: totalBytes, truncated: truncated))

        case .image(let image, let metadata):
            let kind = resolveKind(resultKind: result.kind, metadata: metadata, override: entryKind)
            let captions = formatImageCaptions(image: image, metadata: metadata, kind: kind)
            return AdaptedPreview(
                model: .image(
                    pixelWidth: image.pixelWidth,
                    pixelHeight: image.pixelHeight,
                    metadataLines: captions
                ),
                image: image
            )

        case .metadataOnly(let metadata):
            let kind = resolveKind(resultKind: result.kind, metadata: metadata, override: entryKind)
            let lines = formatMetadataLines(metadata, kind: kind)
            return AdaptedPreview(model: .metadata(lines: lines))

        case .error(let message):
            return AdaptedPreview(model: .error(message))
        }
    }

    public static func formatMetadataLines(
        _ metadata: PreviewMetadata,
        kind: EntryKind = .file
    ) -> [String] {
        let effectiveKind: EntryKind = metadata.symlinkTarget != nil ? .symlink : kind
        let typeLabel = metadata.typeDescription.isEmpty ? metadata.typeIdentifier : metadata.typeDescription
        var lines = [
            "Type: \(typeLabel)",
            "Size: \(Formatting.formatByteSize(metadata.byteSize))",
            "Mode: \(Formatting.formatPermissions(metadata.permissions, kind: effectiveKind))",
        ]
        if let target = metadata.symlinkTarget, !target.isEmpty {
            lines.append("Target: \(target)")
        }
        return lines
    }

    private static func formatImageCaptions(
        image: PreviewImage,
        metadata: PreviewMetadata,
        kind: EntryKind
    ) -> [String] {
        let typeLabel = metadata.typeDescription.isEmpty ? metadata.typeIdentifier : metadata.typeDescription
        let summary = "\(typeLabel) · \(image.pixelWidth)×\(image.pixelHeight) px · \(Formatting.formatByteSize(metadata.byteSize))"
        let effectiveKind: EntryKind = metadata.symlinkTarget != nil ? .symlink : kind
        let perms = Formatting.formatPermissions(metadata.permissions, kind: effectiveKind)
        if let target = metadata.symlinkTarget, !target.isEmpty {
            return [summary, "\(perms) → \(target)"]
        }
        return [summary, perms]
    }

    private static func resolveKind(
        resultKind: PreviewKind,
        metadata: PreviewMetadata,
        override: EntryKind?
    ) -> EntryKind {
        if let override {
            return override
        }
        if metadata.symlinkTarget != nil {
            return .symlink
        }
        if resultKind == .directory {
            return .directory
        }
        switch metadata.typeIdentifier {
        case "public.unix-socket":
            return .socket
        case "public.fifo":
            return .fifo
        case "public.block-device":
            return .blockDevice
        case "public.character-device":
            return .charDevice
        default:
            return .file
        }
    }
}

public struct KittyImageLayerState: Sendable, Equatable {
    public private(set) var activeImageID: UInt32?
    public private(set) var renderedPath: String?
    public private(set) var renderedPlacement: PaneRect?
    public private(set) var renderedModifiedSeconds: Int64?
    public private(set) var renderedSize: Int64?

    private var nextImageID: UInt32 = 1

    public init() {}

    public mutating func update(
        candidate: ActiveImagePayload?,
        placement: PaneRect?,
        graphicsEnabled: Bool
    ) -> [UInt8] {
        guard graphicsEnabled,
              let candidate,
              let placement,
              !placement.isEmpty,
              !candidate.image.pngBytes.isEmpty else {
            return clearSequence()
        }

        if activeImageID != nil,
           renderedPath == candidate.path,
           renderedPlacement == placement,
           renderedModifiedSeconds == candidate.modifiedSeconds,
           renderedSize == candidate.size {
            return []
        }

        var out: [UInt8] = []
        if activeImageID != nil {
            out.append(contentsOf: KittyGraphics.deleteAllImages())
        }

        // Move cursor to 1-based (row, col) top-left of the image rect before transmitting Kitty APC.
        out.append(contentsOf: "\u{1B}[\(placement.y + 1);\(placement.x + 1)H".utf8)

        let imageID = allocateImageID()
        let encoded = KittyGraphics.encodePNG(
            candidate.image.pngBytes,
            imageID: imageID,
            cols: placement.width,
            rows: placement.height
        )
        out.append(contentsOf: encoded)

        activeImageID = imageID
        renderedPath = candidate.path
        renderedPlacement = placement
        renderedModifiedSeconds = candidate.modifiedSeconds
        renderedSize = candidate.size
        return out
    }

    public mutating func clearSequence() -> [UInt8] {
        let hadActive = activeImageID != nil
        reset()
        return hadActive ? KittyGraphics.deleteAllImages() : []
    }

    public mutating func reset() {
        activeImageID = nil
        renderedPath = nil
        renderedPlacement = nil
        renderedModifiedSeconds = nil
        renderedSize = nil
    }

    private mutating func allocateImageID() -> UInt32 {
        let id = nextImageID
        nextImageID = (nextImageID == UInt32.max) ? 1 : (nextImageID + 1)
        return id
    }
}
