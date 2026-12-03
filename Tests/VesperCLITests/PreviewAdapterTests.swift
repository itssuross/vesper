import XCTest
import VesperCLI
import VesperCore
import VesperPreview
import VesperTerminal
import VesperUI

final class PreviewAdapterTests: XCTestCase {
    func testAdaptCoversAllPreviewContentVariants() {
        let empty = PreviewAdapter.adapt(
            PreviewResult(path: "/tmp/empty", kind: .empty, content: .empty)
        )
        XCTAssertEqual(empty.model, .empty)
        XCTAssertNil(empty.image)

        let entry = FileEntry(name: "main.swift", fullPath: "/tmp/dir/main.swift", kind: .file, size: 120)
        let dir = PreviewAdapter.adapt(
            PreviewResult(path: "/tmp/dir", kind: .directory, content: .directory(entries: [entry], totalCount: 5))
        )
        XCTAssertEqual(dir.model, .directory(entries: [entry], totalCount: 5))
        XCTAssertNil(dir.image)

        let text = PreviewAdapter.adapt(
            PreviewResult(path: "/tmp/a.txt", kind: .text, content: .text(lines: ["hello"], truncated: true))
        )
        XCTAssertEqual(text.model, .text(lines: ["hello"], truncated: true))
        XCTAssertNil(text.image)

        let hex = PreviewAdapter.adapt(
            PreviewResult(path: "/tmp/a.bin", kind: .binary, content: .hex(lines: ["00000000  7f 45"], totalBytes: 4096, truncated: true))
        )
        XCTAssertEqual(hex.model, .hex(lines: ["00000000  7f 45"], totalBytes: 4096, truncated: true))
        XCTAssertNil(hex.image)

        let meta = PreviewMetadata(
            typeIdentifier: "public.zip-archive",
            typeDescription: "ZIP archive",
            byteSize: 2048,
            permissions: 0o644,
            symlinkTarget: "../real.zip"
        )
        let metaAdapted = PreviewAdapter.adapt(
            PreviewResult(path: "/tmp/link.zip", kind: .archive, content: .metadataOnly(meta))
        )
        XCTAssertEqual(
            metaAdapted.model,
            .metadata(lines: [
                "Type: ZIP archive",
                "Size: 2.0 K",
                "Mode: lrw-r--r--",
                "Target: ../real.zip",
            ])
        )
        XCTAssertNil(metaAdapted.image)

        let pngBytes: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        let previewImage = PreviewImage(pngBytes: pngBytes, pixelWidth: 320, pixelHeight: 240)
        let imgMeta = PreviewMetadata(
            typeIdentifier: "public.png",
            typeDescription: "PNG image",
            byteSize: 10_240,
            permissions: 0o644
        )
        let imgAdapted = PreviewAdapter.adapt(
            PreviewResult(path: "/tmp/pic.png", kind: .image, content: .image(previewImage, metadata: imgMeta))
        )
        XCTAssertEqual(imgAdapted.image, previewImage)
        XCTAssertEqual(
            imgAdapted.model,
            .image(
                pixelWidth: 320,
                pixelHeight: 240,
                metadataLines: [
                    "PNG image · 320×240 px · 10.0 K",
                    "-rw-r--r--",
                ]
            )
        )

        let err = PreviewAdapter.adapt(
            PreviewResult(path: "/tmp/bad", kind: .empty, content: .error("Permission denied"))
        )
        XCTAssertEqual(err.model, .error("Permission denied"))
        XCTAssertNil(err.image)
    }

    func testKittyImageLayerStateDiffTransitions() {
        var layer = KittyImageLayerState()
        let img = PreviewImage(pngBytes: [0x89, 0x50, 0x4E, 0x47], pixelWidth: 100, pixelHeight: 100)
        let candidate = ActiveImagePayload(
            path: "/tmp/pic.png",
            modifiedSeconds: 1_700_000_000,
            size: 1024,
            image: img
        )
        let rectA = PaneRect(x: 60, y: 1, width: 40, height: 20)
        let rectB = PaneRect(x: 50, y: 1, width: 50, height: 22)

        // 1. Initial transmit positions cursor (1-based) and emits Kitty PNG APC.
        let firstBytes = layer.update(candidate: candidate, placement: rectA, graphicsEnabled: true)
        let firstStr = String(decoding: firstBytes, as: UTF8.self)
        XCTAssertTrue(firstStr.hasPrefix("\u{1B}[2;61H"))
        XCTAssertTrue(firstStr.contains("\u{1B}_Ga=T,f=100,i=1,c=40,r=20,q=2,m=0;"))
        XCTAssertEqual(layer.activeImageID, 1)
        XCTAssertEqual(layer.renderedPath, "/tmp/pic.png")
        XCTAssertEqual(layer.renderedPlacement, rectA)

        // 2. Identical frame is a zero-byte no-op.
        let noopBytes = layer.update(candidate: candidate, placement: rectA, graphicsEnabled: true)
        XCTAssertTrue(noopBytes.isEmpty)
        XCTAssertEqual(layer.activeImageID, 1)

        // 3. Moved/resized placement deletes previous image and transmits with incremented ID.
        let movedBytes = layer.update(candidate: candidate, placement: rectB, graphicsEnabled: true)
        let movedStr = String(decoding: movedBytes, as: UTF8.self)
        let deleteAllStr = String(decoding: KittyGraphics.deleteAllImages(), as: UTF8.self)
        XCTAssertTrue(movedStr.hasPrefix(deleteAllStr))
        XCTAssertTrue(movedStr.contains("\u{1B}[2;51H"))
        XCTAssertTrue(movedStr.contains("i=2,c=50,r=22"))
        XCTAssertEqual(layer.activeImageID, 2)
        XCTAssertEqual(layer.renderedPlacement, rectB)

        // 4. Modal suppression (placement == nil) deletes active image and clears state.
        let modalBytes = layer.update(candidate: candidate, placement: nil, graphicsEnabled: true)
        XCTAssertEqual(modalBytes, KittyGraphics.deleteAllImages())
        XCTAssertNil(layer.activeImageID)
        XCTAssertNil(layer.renderedPath)
        XCTAssertNil(layer.renderedPlacement)

        // 5. Already-clear state emits nothing on repeated nil updates.
        XCTAssertTrue(layer.update(candidate: nil, placement: nil, graphicsEnabled: true).isEmpty)

        // 6. Re-display after modal dismiss transmits again with next ID, then non-image deletes it.
        let redisplay = layer.update(candidate: candidate, placement: rectB, graphicsEnabled: true)
        XCTAssertFalse(redisplay.isEmpty)
        XCTAssertEqual(layer.activeImageID, 3)

        let nonImageDelete = layer.update(candidate: nil, placement: rectB, graphicsEnabled: true)
        XCTAssertEqual(nonImageDelete, KittyGraphics.deleteAllImages())
        XCTAssertNil(layer.activeImageID)

        // 7. clearSequence emits deleteAll once when active, empty when already clear.
        _ = layer.update(candidate: candidate, placement: rectA, graphicsEnabled: true)
        XCTAssertEqual(layer.clearSequence(), KittyGraphics.deleteAllImages())
        XCTAssertTrue(layer.clearSequence().isEmpty)
    }
}
