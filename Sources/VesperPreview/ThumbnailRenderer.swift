import CoreGraphics
import Foundation
import ImageIO
import QuickLookThumbnailing
import UniformTypeIdentifiers

public enum ThumbnailError: Error, Sendable, Equatable {
    case invalidDimensions
    case decodeFailed
    case encodingFailed
}

public enum ThumbnailRenderer {
    public static func render(
        path: String,
        isImage: Bool,
        maxPixelWidth: Int,
        maxPixelHeight: Int
    ) async throws -> PreviewImage {
        guard maxPixelWidth > 0, maxPixelHeight > 0 else {
            throw ThumbnailError.invalidDimensions
        }

        try Task.checkCancellation()

        let url = URL(fileURLWithPath: path)

        if isImage, let cgImage = decodeImageIOThumbnail(
            url: url,
            maxPixelWidth: maxPixelWidth,
            maxPixelHeight: maxPixelHeight
        ) {
            try Task.checkCancellation()
            return try encodePNG(cgImage)
        }

        try Task.checkCancellation()

        let cgImage = try await renderQuickLookThumbnail(
            url: url,
            maxPixelWidth: maxPixelWidth,
            maxPixelHeight: maxPixelHeight
        )

        try Task.checkCancellation()

        return try encodePNG(cgImage)
    }

    private static func decodeImageIOThumbnail(
        url: URL,
        maxPixelWidth: Int,
        maxPixelHeight: Int
    ) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return nil
        }

        let initialMaxDimension = max(maxPixelWidth, maxPixelHeight)
        guard let initial = createImageIOThumbnail(from: source, maxPixelSize: initialMaxDimension) else {
            return nil
        }

        if initial.width <= maxPixelWidth && initial.height <= maxPixelHeight {
            return initial
        }

        let scale = min(
            Double(maxPixelWidth) / Double(initial.width),
            Double(maxPixelHeight) / Double(initial.height)
        )
        let constrainedMax = max(1, Int((Double(max(initial.width, initial.height)) * scale).rounded(.down)))
        if let fitted = createImageIOThumbnail(from: source, maxPixelSize: constrainedMax),
           fitted.width <= maxPixelWidth,
           fitted.height <= maxPixelHeight
        {
            return fitted
        }

        return initial
    }

    private static func createImageIOThumbnail(from source: CGImageSource, maxPixelSize: Int) -> CGImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    private static func renderQuickLookThumbnail(
        url: URL,
        maxPixelWidth: Int,
        maxPixelHeight: Int
    ) async throws -> CGImage {
        let request = QLThumbnailGenerator.Request(
            fileAt: url,
            size: CGSize(width: maxPixelWidth, height: maxPixelHeight),
            scale: 1.0,
            representationTypes: .thumbnail
        )
        request.iconMode = false

        // Extract immutable Sendable CGImage immediately so non-Sendable QLThumbnailRepresentation never escapes.
        let representation = try await QLThumbnailGenerator.shared.generateBestRepresentation(for: request)
        return representation.cgImage
    }

    private static func encodePNG(_ cgImage: CGImage) throws -> PreviewImage {
        guard let mutableData = CFDataCreateMutable(kCFAllocatorDefault, 0),
              let destination = CGImageDestinationCreateWithData(
                  mutableData,
                  UTType.png.identifier as CFString,
                  1,
                  nil
              )
        else {
            throw ThumbnailError.encodingFailed
        }

        CGImageDestinationAddImage(destination, cgImage, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw ThumbnailError.encodingFailed
        }

        let length = CFDataGetLength(mutableData)
        guard length > 0, let bytePtr = CFDataGetBytePtr(mutableData) else {
            throw ThumbnailError.encodingFailed
        }

        let bytes = Array(UnsafeBufferPointer(start: bytePtr, count: length))
        return PreviewImage(
            pngBytes: bytes,
            pixelWidth: cgImage.width,
            pixelHeight: cgImage.height
        )
    }
}
