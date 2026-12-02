import Foundation
import VesperFS
import XCTest

final class FileTypeClassifierTests: XCTestCase {
    func testExtensionClassificationCoversCoreFileCategories() {
        let swiftInfo = FileTypeClassifier.classify(filenameExtension: "swift")
        XCTAssertTrue(swiftInfo.isSourceCode)
        XCTAssertTrue(swiftInfo.isText)
        XCTAssertFalse(swiftInfo.isImage)
        XCTAssertFalse(swiftInfo.isPDF)
        XCTAssertFalse(swiftInfo.isArchive)
        XCTAssertFalse(swiftInfo.isPackage)
        XCTAssertFalse(swiftInfo.identifier.isEmpty)
        XCTAssertFalse(swiftInfo.localizedDescription.isEmpty)

        let pngInfo = FileTypeClassifier.classify(filenameExtension: ".png")
        XCTAssertTrue(pngInfo.isImage)
        XCTAssertFalse(pngInfo.isPDF)
        XCTAssertFalse(pngInfo.isText)

        let pdfInfo = FileTypeClassifier.classify(filenameExtension: "pdf")
        XCTAssertTrue(pdfInfo.isPDF)
        XCTAssertFalse(pdfInfo.isImage)

        let zipInfo = FileTypeClassifier.classify(filenameExtension: "zip")
        XCTAssertTrue(zipInfo.isArchive)
        XCTAssertFalse(zipInfo.isText)

        let appInfo = FileTypeClassifier.classify(filenameExtension: "app")
        XCTAssertTrue(appInfo.isPackage)
        XCTAssertTrue(FileTypeClassifier.isPackageExtension("app"))
        XCTAssertTrue(FileTypeClassifier.isPackageExtension(".app"))
        XCTAssertFalse(FileTypeClassifier.isPackageExtension("swift"))
        XCTAssertFalse(FileTypeClassifier.isPackageExtension(""))
    }

    func testURLClassificationHandlesExtensionlessFilesAndDirectories() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("vesper-uttype-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
        }

        let extensionlessFile = dir.appendingPathComponent("Makefile")
        try Data("all:\n\techo ok\n".utf8).write(to: extensionlessFile)

        let fileInfo = FileTypeClassifier.classify(url: extensionlessFile)
        XCTAssertFalse(fileInfo.identifier.isEmpty)
        XCTAssertFalse(fileInfo.isImage)
        XCTAssertFalse(fileInfo.isPackage)

        let dirInfo = FileTypeClassifier.classify(url: dir)
        XCTAssertEqual(dirInfo.identifier, "public.folder")
        XCTAssertFalse(dirInfo.isPackage)
    }
}
