import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
import VesperPreview

final class ThumbnailRendererTests: XCTestCase {
    private static let pngSignature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]

    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("vesper-thumb-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    func testRendersPNGWithinPixelBounds() async throws {
        let pngURL = tempDir.appendingPathComponent("sample.png")
        try createTestPNG(at: pngURL, width: 320, height: 160)

        let image = try await ThumbnailRenderer.render(
            path: pngURL.path,
            isImage: true,
            maxPixelWidth: 120,
            maxPixelHeight: 120
        )

        XCTAssertGreaterThan(image.pngBytes.count, Self.pngSignature.count)
        XCTAssertEqual(Array(image.pngBytes.prefix(8)), Self.pngSignature)
        XCTAssertGreaterThan(image.pixelWidth, 0)
        XCTAssertGreaterThan(image.pixelHeight, 0)
        XCTAssertLessThanOrEqual(image.pixelWidth, 120)
        XCTAssertLessThanOrEqual(image.pixelHeight, 120)
    }

    func testRendersPDFViaQuickLookWithinPixelBounds() async throws {
        let pdfURL = tempDir.appendingPathComponent("sample.pdf")
        try createTestPDF(at: pdfURL, width: 400, height: 300)

        let image = try await ThumbnailRenderer.render(
            path: pdfURL.path,
            isImage: false,
            maxPixelWidth: 160,
            maxPixelHeight: 160
        )

        XCTAssertGreaterThan(image.pngBytes.count, Self.pngSignature.count)
        XCTAssertEqual(Array(image.pngBytes.prefix(8)), Self.pngSignature)
        XCTAssertGreaterThan(image.pixelWidth, 0)
        XCTAssertGreaterThan(image.pixelHeight, 0)
        XCTAssertLessThanOrEqual(image.pixelWidth, 160)
        XCTAssertLessThanOrEqual(image.pixelHeight, 160)
    }

    func testRejectsZeroDimensions() async {
        let pngURL = tempDir.appendingPathComponent("unused.png")
        do {
            _ = try await ThumbnailRenderer.render(
                path: pngURL.path,
                isImage: true,
                maxPixelWidth: 0,
                maxPixelHeight: 100
            )
            XCTFail("Expected invalidDimensions error")
        } catch let error as ThumbnailError {
            XCTAssertEqual(error, .invalidDimensions)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    private func createTestPNG(at url: URL, width: Int, height: Int) throws {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            throw ThumbnailError.encodingFailed
        }

        context.setFillColor(red: 0.2, green: 0.5, blue: 0.85, alpha: 1.0)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))

        guard let cgImage = context.makeImage(),
              let destination = CGImageDestinationCreateWithURL(
                  url as CFURL,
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
    }

    private func createTestPDF(at url: URL, width: CGFloat, height: CGFloat) throws {
        var mediaBox = CGRect(x: 0, y: 0, width: width, height: height)
        guard let pdfContext = CGContext(url as CFURL, mediaBox: &mediaBox, nil) else {
            throw ThumbnailError.encodingFailed
        }

        pdfContext.beginPDFPage(nil)
        pdfContext.setFillColor(red: 0.95, green: 0.95, blue: 0.98, alpha: 1.0)
        pdfContext.fill(mediaBox)
        pdfContext.setFillColor(red: 0.15, green: 0.35, blue: 0.7, alpha: 1.0)
        pdfContext.fill(CGRect(x: 40, y: 40, width: width - 80, height: height - 80))
        pdfContext.endPDFPage()
        pdfContext.closePDF()
    }
}
