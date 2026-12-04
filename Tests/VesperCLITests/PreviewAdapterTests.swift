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
        let expectedFittedB = PaneRect(x: 53, y: 1, width: 44, height: 22)
        let termSize = TerminalSize(rows: 40, cols: 120, xPixel: 1200, yPixel: 800)

        // 1. Initial transmit positions cursor (1-based) and emits Kitty PNG APC with C=1.
        let firstBytes = layer.update(
            candidate: candidate,
            placement: rectA,
            terminalSize: termSize,
            graphicsEnabled: true
        )
        let firstStr = String(decoding: firstBytes, as: UTF8.self)
        XCTAssertTrue(firstStr.hasPrefix("\u{1B}[2;61H"))
        XCTAssertTrue(firstStr.contains("\u{1B}_Ga=T,f=100,i=1,c=40,r=20,C=1,q=2,m=0;"))
        XCTAssertEqual(layer.activeImageID, 1)
        XCTAssertEqual(layer.renderedPath, "/tmp/pic.png")
        XCTAssertEqual(layer.renderedPlacement, rectA)

        // 2. Identical frame is a zero-byte no-op.
        let noopBytes = layer.update(
            candidate: candidate,
            placement: rectA,
            terminalSize: termSize,
            graphicsEnabled: true
        )
        XCTAssertTrue(noopBytes.isEmpty)
        XCTAssertEqual(layer.activeImageID, 1)

        // 3. Moved/resized placement deletes previous image and transmits centered fitted rect with incremented ID.
        let movedBytes = layer.update(
            candidate: candidate,
            placement: rectB,
            terminalSize: termSize,
            graphicsEnabled: true
        )
        let movedStr = String(decoding: movedBytes, as: UTF8.self)
        let deleteAllStr = String(decoding: KittyGraphics.deleteAllImages(), as: UTF8.self)
        XCTAssertTrue(movedStr.hasPrefix(deleteAllStr))
        XCTAssertTrue(movedStr.contains("\u{1B}[2;54H"))
        XCTAssertTrue(movedStr.contains("i=2,c=44,r=22,C=1"))
        XCTAssertEqual(layer.activeImageID, 2)
        XCTAssertEqual(layer.renderedPlacement, expectedFittedB)

        // 4. Modal suppression (placement == nil) deletes active image and clears state.
        let modalBytes = layer.update(
            candidate: candidate,
            placement: nil,
            terminalSize: termSize,
            graphicsEnabled: true
        )
        XCTAssertEqual(modalBytes, KittyGraphics.deleteAllImages())
        XCTAssertNil(layer.activeImageID)
        XCTAssertNil(layer.renderedPath)
        XCTAssertNil(layer.renderedPlacement)

        // 5. Already-clear state emits nothing on repeated nil updates.
        XCTAssertTrue(layer.update(candidate: nil, placement: nil, terminalSize: termSize, graphicsEnabled: true).isEmpty)

        // 6. Re-display after modal dismiss transmits again with next ID, then non-image deletes it.
        let redisplay = layer.update(
            candidate: candidate,
            placement: rectB,
            terminalSize: termSize,
            graphicsEnabled: true
        )
        XCTAssertFalse(redisplay.isEmpty)
        XCTAssertEqual(layer.activeImageID, 3)

        let nonImageDelete = layer.update(
            candidate: nil,
            placement: rectB,
            terminalSize: termSize,
            graphicsEnabled: true
        )
        XCTAssertEqual(nonImageDelete, KittyGraphics.deleteAllImages())
        XCTAssertNil(layer.activeImageID)

        // 7. clearSequence emits deleteAll once when active, empty when already clear.
        _ = layer.update(
            candidate: candidate,
            placement: rectA,
            terminalSize: termSize,
            graphicsEnabled: true
        )
        XCTAssertEqual(layer.clearSequence(), KittyGraphics.deleteAllImages())
        XCTAssertTrue(layer.clearSequence().isEmpty)
    }

    func testKittyImageLayerAspectRatioFittingAndCellRatioInvalidation() {
        let pane = PaneRect(x: 60, y: 1, width: 50, height: 30)
        let termSize = TerminalSize(rows: 40, cols: 120, xPixel: 1200, yPixel: 800)
        var layer = KittyImageLayerState()

        // Wide 16:9 (400x225 px) fits into 50x14 centered vertically at y = 1 + (30 - 14)/2 = 9.
        let wide = ActiveImagePayload(
            path: "/tmp/wide.png",
            modifiedSeconds: 1,
            size: 100,
            image: PreviewImage(pngBytes: [0x89, 0x50, 0x4E, 0x47], pixelWidth: 400, pixelHeight: 225)
        )
        let wideOut = String(
            decoding: layer.update(candidate: wide, placement: pane, terminalSize: termSize, graphicsEnabled: true),
            as: UTF8.self
        )
        XCTAssertEqual(layer.renderedPlacement, PaneRect(x: 60, y: 9, width: 50, height: 14))
        XCTAssertTrue(wideOut.contains("\u{1B}[10;61H"))
        XCTAssertTrue(wideOut.contains("c=50,r=14,C=1"))

        // Tall 1:2 (200x400 px) fits into 30x30 centered horizontally at x = 60 + (50 - 30)/2 = 70.
        let tall = ActiveImagePayload(
            path: "/tmp/tall.png",
            modifiedSeconds: 2,
            size: 100,
            image: PreviewImage(pngBytes: [0x89, 0x50, 0x4E, 0x47], pixelWidth: 200, pixelHeight: 400)
        )
        let tallOut = String(
            decoding: layer.update(candidate: tall, placement: pane, terminalSize: termSize, graphicsEnabled: true),
            as: UTF8.self
        )
        XCTAssertEqual(layer.renderedPlacement, PaneRect(x: 70, y: 1, width: 30, height: 30))
        XCTAssertTrue(tallOut.contains("\u{1B}[2;71H"))
        XCTAssertTrue(tallOut.contains("c=30,r=30,C=1"))

        // Square 1:1 (300x300 px) fits into 50x25 centered vertically at y = 1 + (30 - 25)/2 = 3.
        let square = ActiveImagePayload(
            path: "/tmp/square.png",
            modifiedSeconds: 3,
            size: 100,
            image: PreviewImage(pngBytes: [0x89, 0x50, 0x4E, 0x47], pixelWidth: 300, pixelHeight: 300)
        )
        let squareOut = String(
            decoding: layer.update(candidate: square, placement: pane, terminalSize: termSize, graphicsEnabled: true),
            as: UTF8.self
        )
        XCTAssertEqual(layer.renderedPlacement, PaneRect(x: 60, y: 3, width: 50, height: 25))
        XCTAssertTrue(squareOut.contains("\u{1B}[4;61H"))
        XCTAssertTrue(squareOut.contains("c=50,r=25,C=1"))

        // Changing terminal cell pixel aspect ratio (10x20 -> 10x10 square cells) forces re-transmit.
        let squareCellTerm = TerminalSize(rows: 40, cols: 120, xPixel: 1200, yPixel: 400)
        let ratioChangedOut = String(
            decoding: layer.update(candidate: square, placement: pane, terminalSize: squareCellTerm, graphicsEnabled: true),
            as: UTF8.self
        )
        XCTAssertFalse(ratioChangedOut.isEmpty)
        XCTAssertEqual(layer.renderedPlacement, PaneRect(x: 70, y: 1, width: 30, height: 30))
        XCTAssertTrue(ratioChangedOut.contains("c=30,r=30,C=1"))

        // Unavailable pixel dimensions fall back cleanly to 1:2 cell aspect ratio.
        let noPixelTerm = TerminalSize(rows: 40, cols: 120, xPixel: 0, yPixel: 0)
        let fallbackOut = String(
            decoding: layer.update(candidate: wide, placement: pane, terminalSize: noPixelTerm, graphicsEnabled: true),
            as: UTF8.self
        )
        XCTAssertEqual(layer.renderedPlacement, PaneRect(x: 60, y: 9, width: 50, height: 14))
        XCTAssertTrue(fallbackOut.contains("c=50,r=14,C=1"))
    }

    func testPackageMetadataOmitsZeroByteSize() {
        let appMeta = PreviewMetadata(
            typeIdentifier: "com.apple.application-bundle",
            typeDescription: "Application",
            byteSize: 0,
            permissions: 0o755
        )
        let adaptedApp = PreviewAdapter.adapt(
            PreviewResult(path: "/Applications/Demo.app", kind: .directory, content: .metadataOnly(appMeta)),
            entryKind: .directory
        )
        XCTAssertEqual(
            adaptedApp.model,
            .metadata(lines: [
                "Type: Application",
                "Mode: drwxr-xr-x",
            ])
        )

        let symlinkMeta = PreviewMetadata(
            typeIdentifier: "com.apple.application-bundle",
            typeDescription: "Application",
            byteSize: 0,
            permissions: 0o755,
            symlinkTarget: "/Applications/Demo.app"
        )
        let adaptedSymlink = PreviewAdapter.adapt(
            PreviewResult(path: "/tmp/DemoLink.app", kind: .directory, content: .metadataOnly(symlinkMeta)),
            entryKind: .symlink
        )
        XCTAssertEqual(
            adaptedSymlink.model,
            .metadata(lines: [
                "Type: Application",
                "Mode: lrwxr-xr-x",
                "Target: /Applications/Demo.app",
            ])
        )
    }

    func testPreviewSessionStateDiscardsStaleGenerationsAndTracksResizeGeometry() {
        let entry = FileEntry(
            name: "photo.png",
            fullPath: "/tmp/photo.png",
            kind: .file,
            size: 512,
            modifiedSeconds: 1_700_000_000,
            modifiedNanoseconds: 42
        )
        let imgMeta = PreviewMetadata(
            typeIdentifier: "public.png",
            typeDescription: "PNG image",
            byteSize: 512,
            permissions: 0o644
        )
        let image = PreviewImage(pngBytes: [0x89, 0x50, 0x4E, 0x47], pixelWidth: 200, pixelHeight: 150)
        let imageResult = PreviewResult(path: entry.fullPath, kind: .image, content: .image(image, metadata: imgMeta))
        let metaResult = PreviewResult(path: entry.fullPath, kind: .image, content: .metadataOnly(imgMeta))

        let wide = TerminalSize(rows: 30, cols: 120, xPixel: 1200, yPixel: 600)
        let narrow = TerminalSize(rows: 24, cols: 35, xPixel: 350, yPixel: 480)

        var session = PreviewSessionState(lastGeometry: PreviewGeometry(terminalSize: wide))
        session.prepareLoad(for: entry, terminalSize: wide)
        session.activeGeneration = 2

        let staleGen = PreviewLoadedPayload(
            generation: 1,
            path: entry.fullPath,
            modifiedSeconds: entry.modifiedSeconds,
            modifiedNanoseconds: entry.modifiedNanoseconds,
            size: entry.size,
            result: imageResult
        )
        XCTAssertFalse(session.accept(staleGen, selectedEntry: entry))

        let staleNano = PreviewLoadedPayload(
            generation: 2,
            path: entry.fullPath,
            modifiedSeconds: entry.modifiedSeconds,
            modifiedNanoseconds: 99,
            size: entry.size,
            result: imageResult
        )
        XCTAssertFalse(session.accept(staleNano, selectedEntry: entry))

        let staleSize = PreviewLoadedPayload(
            generation: 2,
            path: entry.fullPath,
            modifiedSeconds: entry.modifiedSeconds,
            modifiedNanoseconds: entry.modifiedNanoseconds,
            size: 999,
            result: imageResult
        )
        XCTAssertFalse(session.accept(staleSize, selectedEntry: entry))

        let fresh = PreviewLoadedPayload(
            generation: 2,
            path: entry.fullPath,
            modifiedSeconds: entry.modifiedSeconds,
            modifiedNanoseconds: entry.modifiedNanoseconds,
            size: entry.size,
            result: imageResult
        )
        XCTAssertTrue(session.accept(fresh, selectedEntry: entry))
        XCTAssertNotNil(session.image)

        // Duplicate resize with identical geometry does not trigger redundant reload.
        XCTAssertFalse(session.handleResize(to: wide, selectedEntry: entry))
        XCTAssertNotNil(session.image)

        // Wide -> narrow (< 40 cols) clears image and triggers reload; narrow -> wide triggers reload even when image is nil.
        XCTAssertTrue(session.handleResize(to: narrow, selectedEntry: entry))
        XCTAssertNil(session.image)
        session.activeGeneration = 3
        XCTAssertTrue(
            session.accept(
                PreviewLoadedPayload(
                    generation: 3,
                    path: entry.fullPath,
                    modifiedSeconds: entry.modifiedSeconds,
                    modifiedNanoseconds: entry.modifiedNanoseconds,
                    size: entry.size,
                    result: metaResult
                ),
                selectedEntry: entry
            )
        )
        XCTAssertNil(session.image)

        XCTAssertTrue(session.handleResize(to: wide, selectedEntry: entry))
        session.activeGeneration = 4
        XCTAssertTrue(
            session.accept(
                PreviewLoadedPayload(
                    generation: 4,
                    path: entry.fullPath,
                    modifiedSeconds: entry.modifiedSeconds,
                    modifiedNanoseconds: entry.modifiedNanoseconds,
                    size: entry.size,
                    result: imageResult
                ),
                selectedEntry: entry
            )
        )
        XCTAssertNotNil(session.image)

        session.prepareLoad(for: nil, terminalSize: wide)
        XCTAssertEqual(session.model, .empty)
        XCTAssertNil(session.image)
        XCTAssertNil(session.displayedPath)
    }
}
