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
    public let modifiedNanoseconds: Int32
    public let size: Int64
    public let image: PreviewImage

    public init(
        path: String,
        modifiedSeconds: Int64,
        modifiedNanoseconds: Int32 = 0,
        size: Int64,
        image: PreviewImage
    ) {
        self.path = path
        self.modifiedSeconds = modifiedSeconds
        self.modifiedNanoseconds = modifiedNanoseconds
        self.size = size
        self.image = image
    }
}

public struct PreviewGeometry: Sendable, Equatable {
    public let rect: PaneRect?
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let maxTextLines: Int

    public init(terminalSize: TerminalSize, previewRect: PaneRect? = nil) {
        let effectiveRect = previewRect ?? EffectExecutor.defaultPreviewImageRect(for: terminalSize)
        self.rect = effectiveRect
        if let rect = effectiveRect, !rect.isEmpty {
            let px = KittyGraphics.targetPixelSize(
                paneCols: rect.width,
                paneRows: rect.height,
                terminalSize: terminalSize
            )
            self.pixelWidth = px.width
            self.pixelHeight = px.height
            self.maxTextLines = max(40, min(250, rect.height + 16))
        } else {
            self.pixelWidth = 0
            self.pixelHeight = 0
            self.maxTextLines = max(40, min(250, Int(terminalSize.rows)))
        }
    }
}

public struct PreviewLoadedPayload: Sendable, Equatable {
    public let generation: UInt64
    public let path: String
    public let modifiedSeconds: Int64
    public let modifiedNanoseconds: Int32
    public let size: Int64
    public let result: PreviewResult

    public init(
        generation: UInt64,
        path: String,
        modifiedSeconds: Int64,
        modifiedNanoseconds: Int32,
        size: Int64,
        result: PreviewResult
    ) {
        self.generation = generation
        self.path = path
        self.modifiedSeconds = modifiedSeconds
        self.modifiedNanoseconds = modifiedNanoseconds
        self.size = size
        self.result = result
    }
}

public struct PreviewSessionState: Sendable, Equatable {
    public var model: PreviewPaneModel
    public var image: ActiveImagePayload?
    public var displayedPath: String?
    public var activeGeneration: UInt64
    public var lastGeometry: PreviewGeometry?

    public init(
        model: PreviewPaneModel = .empty,
        image: ActiveImagePayload? = nil,
        displayedPath: String? = nil,
        activeGeneration: UInt64 = 0,
        lastGeometry: PreviewGeometry? = nil
    ) {
        self.model = model
        self.image = image
        self.displayedPath = displayedPath
        self.activeGeneration = activeGeneration
        self.lastGeometry = lastGeometry
    }

    public mutating func prepareLoad(for entry: FileEntry?, terminalSize: TerminalSize) {
        lastGeometry = PreviewGeometry(terminalSize: terminalSize)
        if let entry {
            if displayedPath != entry.fullPath {
                displayedPath = entry.fullPath
                model = .loading
                image = nil
            }
        } else {
            displayedPath = nil
            model = .empty
            image = nil
        }
    }

    public mutating func handleResize(
        to newSize: TerminalSize,
        selectedEntry: FileEntry?
    ) -> Bool {
        let newGeometry = PreviewGeometry(terminalSize: newSize)
        let changed = (lastGeometry != newGeometry)
        lastGeometry = newGeometry
        guard changed, selectedEntry != nil else {
            return false
        }
        image = nil
        return true
    }

    @discardableResult
    public mutating func accept(
        _ payload: PreviewLoadedPayload,
        selectedEntry: FileEntry?
    ) -> Bool {
        guard payload.generation == activeGeneration,
              let selected = selectedEntry,
              ExplorerState.normalizePath(payload.path) == ExplorerState.normalizePath(selected.fullPath),
              payload.modifiedSeconds == selected.modifiedSeconds,
              payload.modifiedNanoseconds == selected.modifiedNanoseconds,
              payload.size == selected.size else {
            return false
        }

        let adapted = PreviewAdapter.adapt(payload.result, entryKind: selected.kind)
        displayedPath = selected.fullPath
        model = adapted.model
        if let adaptedImage = adapted.image {
            image = ActiveImagePayload(
                path: selected.fullPath,
                modifiedSeconds: payload.modifiedSeconds,
                modifiedNanoseconds: payload.modifiedNanoseconds,
                size: payload.size,
                image: adaptedImage
            )
        } else {
            image = nil
        }
        return true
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
            let lines = formatMetadataLines(
                metadata,
                kind: kind,
                omitSize: kind == .directory || result.kind == .directory
            )
            return AdaptedPreview(model: .metadata(lines: lines))

        case .error(let message):
            return AdaptedPreview(model: .error(message))
        }
    }

    public static func formatMetadataLines(
        _ metadata: PreviewMetadata,
        kind: EntryKind = .file,
        omitSize: Bool = false
    ) -> [String] {
        let effectiveKind: EntryKind = metadata.symlinkTarget != nil ? .symlink : kind
        let typeLabel = metadata.typeDescription.isEmpty ? metadata.typeIdentifier : metadata.typeDescription
        var lines = [
            "Type: \(typeLabel)",
        ]
        if !omitSize && kind != .directory {
            lines.append("Size: \(Formatting.formatByteSize(metadata.byteSize))")
        }
        lines.append("Mode: \(Formatting.formatPermissions(metadata.permissions, kind: effectiveKind))")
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
    public private(set) var renderedModifiedNanoseconds: Int32?
    public private(set) var renderedSize: Int64?
    public private(set) var renderedPixelWidth: Int?
    public private(set) var renderedPixelHeight: Int?
    public private(set) var renderedCellAspectRatio: Double?

    private var nextImageID: UInt32 = 1

    public init() {}

    public static func fittedPlacement(
        for image: PreviewImage,
        within placement: PaneRect,
        terminalSize: TerminalSize
    ) -> PaneRect {
        guard !placement.isEmpty else { return placement }
        let fitted = KittyGraphics.fittedCellSize(
            imagePixelWidth: image.pixelWidth,
            imagePixelHeight: image.pixelHeight,
            paneCols: placement.width,
            paneRows: placement.height,
            terminalSize: terminalSize
        )
        guard fitted.cols > 0, fitted.rows > 0 else {
            return PaneRect(x: placement.x, y: placement.y, width: 0, height: 0)
        }
        let offsetX = (placement.width - fitted.cols) / 2
        let offsetY = (placement.height - fitted.rows) / 2
        return PaneRect(
            x: placement.x + offsetX,
            y: placement.y + offsetY,
            width: fitted.cols,
            height: fitted.rows
        )
    }

    public mutating func update(
        candidate: ActiveImagePayload?,
        placement: PaneRect?,
        terminalSize: TerminalSize = TerminalSize(rows: 0, cols: 0),
        graphicsEnabled: Bool
    ) -> [UInt8] {
        guard graphicsEnabled,
              let candidate,
              let placement,
              !placement.isEmpty,
              !candidate.image.pngBytes.isEmpty else {
            return clearSequence()
        }

        let fitted = Self.fittedPlacement(
            for: candidate.image,
            within: placement,
            terminalSize: terminalSize
        )
        guard !fitted.isEmpty else {
            return clearSequence()
        }
        let cellAspectRatio = Self.effectiveCellAspectRatio(for: terminalSize)

        if activeImageID != nil,
           renderedPath == candidate.path,
           renderedPlacement == fitted,
           renderedModifiedSeconds == candidate.modifiedSeconds,
           renderedModifiedNanoseconds == candidate.modifiedNanoseconds,
           renderedSize == candidate.size,
           renderedPixelWidth == candidate.image.pixelWidth,
           renderedPixelHeight == candidate.image.pixelHeight,
           renderedCellAspectRatio == cellAspectRatio {
            return []
        }

        var out: [UInt8] = []
        if activeImageID != nil {
            out.append(contentsOf: KittyGraphics.deleteAllImages())
        }

        // Move cursor to 1-based (row, col) top-left of the fitted rect before transmitting Kitty APC.
        out.append(contentsOf: "\u{1B}[\(fitted.y + 1);\(fitted.x + 1)H".utf8)

        let imageID = allocateImageID()
        let encoded = KittyGraphics.encodePNG(
            candidate.image.pngBytes,
            imageID: imageID,
            cols: fitted.width,
            rows: fitted.height
        )
        out.append(contentsOf: encoded)

        activeImageID = imageID
        renderedPath = candidate.path
        renderedPlacement = fitted
        renderedModifiedSeconds = candidate.modifiedSeconds
        renderedModifiedNanoseconds = candidate.modifiedNanoseconds
        renderedSize = candidate.size
        renderedPixelWidth = candidate.image.pixelWidth
        renderedPixelHeight = candidate.image.pixelHeight
        renderedCellAspectRatio = cellAspectRatio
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
        renderedModifiedNanoseconds = nil
        renderedSize = nil
        renderedPixelWidth = nil
        renderedPixelHeight = nil
        renderedCellAspectRatio = nil
    }

    private static func effectiveCellAspectRatio(for terminalSize: TerminalSize) -> Double {
        let w = terminalSize.cellWidthPx
        let h = terminalSize.cellHeightPx
        return (w > 0 && h > 0) ? (w / h) : 0.5
    }

    private mutating func allocateImageID() -> UInt32 {
        let id = nextImageID
        nextImageID = (nextImageID == UInt32.max) ? 1 : (nextImageID + 1)
        return id
    }
}
