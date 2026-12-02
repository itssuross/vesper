import AppKit
import Foundation

public enum DesktopIntegration {
    public static func openFile(at url: URL, activate: Bool = true) async throws {
        let config = NSWorkspace.OpenConfiguration()
        config.activates = activate
        _ = try await NSWorkspace.shared.open(url, configuration: config)
    }

    public static func openFile(at url: URL, withApplicationAt appURL: URL, activate: Bool = true) async throws {
        let config = NSWorkspace.OpenConfiguration()
        config.activates = activate
        _ = try await NSWorkspace.shared.open([url], withApplicationAt: appURL, configuration: config)
    }

    public static func revealInFinder(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    public static func copyFileURLsToPasteboard(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects(urls as [NSURL])
    }

    public static func copyTextToPasteboard(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    public static func readFileURLsFromPasteboard() -> [URL] {
        // Explicit on-demand read only; avoids background polling under macOS 26 pasteboard privacy.
        let pasteboard = NSPasteboard.general
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        return (pasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL]) ?? []
    }
}
