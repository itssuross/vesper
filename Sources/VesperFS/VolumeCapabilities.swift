import Foundation

public struct VolumeCapabilities: Sendable, Equatable {
    public let supportsCloning: Bool
    public let isLocal: Bool
    public let isReadOnly: Bool

    public init(supportsCloning: Bool, isLocal: Bool, isReadOnly: Bool) {
        self.supportsCloning = supportsCloning
        self.isLocal = isLocal
        self.isReadOnly = isReadOnly
    }
}

public enum VolumeInspector {
    public static func capabilities(for url: URL) throws -> VolumeCapabilities {
        let keys: Set<URLResourceKey> = [
            .volumeSupportsFileCloningKey,
            .volumeIsLocalKey,
            .volumeIsReadOnlyKey,
        ]
        let values = try url.resourceValues(forKeys: keys)
        return VolumeCapabilities(
            supportsCloning: values.volumeSupportsFileCloning ?? false,
            isLocal: values.volumeIsLocal ?? false,
            isReadOnly: values.volumeIsReadOnly ?? false
        )
    }

    public static func resolveAlias(at url: URL) throws -> URL? {
        // isAliasFileKey is true for both Finder aliases and symlinks on macOS.
        let values = try url.resourceValues(forKeys: [.isAliasFileKey, .isSymbolicLinkKey])
        guard values.isAliasFile == true, values.isSymbolicLink == false else {
            return nil
        }
        return try URL(resolvingAliasFileAt: url, options: [.withoutUI, .withoutMounting])
    }
}
