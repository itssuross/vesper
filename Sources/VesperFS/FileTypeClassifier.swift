import Foundation
import UniformTypeIdentifiers

public struct FileTypeInfo: Sendable, Equatable {
    public let identifier: String
    public let localizedDescription: String
    public let isImage: Bool
    public let isPDF: Bool
    public let isSourceCode: Bool
    public let isText: Bool
    public let isArchive: Bool
    public let isPackage: Bool

    public init(
        identifier: String,
        localizedDescription: String,
        isImage: Bool,
        isPDF: Bool,
        isSourceCode: Bool,
        isText: Bool,
        isArchive: Bool,
        isPackage: Bool
    ) {
        self.identifier = identifier
        self.localizedDescription = localizedDescription
        self.isImage = isImage
        self.isPDF = isPDF
        self.isSourceCode = isSourceCode
        self.isText = isText
        self.isArchive = isArchive
        self.isPackage = isPackage
    }
}

public enum FileTypeClassifier {
    public static func classify(filenameExtension: String) -> FileTypeInfo {
        let cleaned = stripLeadingDot(filenameExtension)
        // Use tagClass lookup with conformingTo: nil so directory-backed packages (.app, .bundle) are not filtered out by UTType(filenameExtension:)'s default conformingTo: .data.
        guard !cleaned.isEmpty,
              let type = UTType(tag: cleaned, tagClass: .filenameExtension, conformingTo: nil)
        else {
            return makeInfo(from: .data)
        }
        return makeInfo(from: type)
    }

    public static func isPackageExtension(_ ext: String) -> Bool {
        let cleaned = stripLeadingDot(ext)
        guard !cleaned.isEmpty,
              let type = UTType(tag: cleaned, tagClass: .filenameExtension, conformingTo: .package)
        else {
            return false
        }
        return !type.isDynamic && type.conforms(to: .package)
    }

    public static func classify(url: URL) -> FileTypeInfo {
        let ext = url.pathExtension
        if !ext.isEmpty,
           let type = UTType(tag: ext, tagClass: .filenameExtension, conformingTo: nil),
           !type.isDynamic
        {
            return makeInfo(from: type)
        }
        if let values = try? url.resourceValues(forKeys: [.contentTypeKey]),
           let contentType = values.contentType
        {
            return makeInfo(from: contentType)
        }
        if !ext.isEmpty,
           let type = UTType(tag: ext, tagClass: .filenameExtension, conformingTo: nil)
        {
            return makeInfo(from: type)
        }
        return makeInfo(from: .data)
    }

    private static func stripLeadingDot(_ ext: String) -> String {
        if ext.hasPrefix(".") {
            return String(ext.dropFirst())
        }
        return ext
    }

    private static func makeInfo(from type: UTType) -> FileTypeInfo {
        FileTypeInfo(
            identifier: type.identifier,
            localizedDescription: type.localizedDescription ?? type.identifier,
            isImage: type.conforms(to: .image),
            isPDF: type.conforms(to: .pdf),
            isSourceCode: type.conforms(to: .sourceCode),
            isText: type.conforms(to: .text),
            isArchive: type.conforms(to: .archive),
            isPackage: type.conforms(to: .package)
        )
    }
}
