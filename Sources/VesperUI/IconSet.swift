import VesperCore
import VesperTerminal

public struct IconSet: Sendable, Equatable {
    public let directory: String
    public let symlink: String
    public let package: String
    public let swift: String
    public let rust: String
    public let cFamily: String
    public let markdown: String
    public let data: String
    public let shell: String
    public let image: String
    public let pdf: String
    public let archive: String
    public let executable: String
    public let file: String
    public let markIndicator: String
    public let symlinkArrow: String
    public let ellipsis: Character

    public init(
        directory: String,
        symlink: String,
        package: String,
        swift: String,
        rust: String,
        cFamily: String,
        markdown: String,
        data: String,
        shell: String,
        image: String,
        pdf: String,
        archive: String,
        executable: String,
        file: String,
        markIndicator: String,
        symlinkArrow: String,
        ellipsis: Character
    ) {
        self.directory = directory
        self.symlink = symlink
        self.package = package
        self.swift = swift
        self.rust = rust
        self.cFamily = cFamily
        self.markdown = markdown
        self.data = data
        self.shell = shell
        self.image = image
        self.pdf = pdf
        self.archive = archive
        self.executable = executable
        self.file = file
        self.markIndicator = markIndicator
        self.symlinkArrow = symlinkArrow
        self.ellipsis = ellipsis
    }

    public func glyph(for entry: FileEntry) -> String {
        if entry.isSymlink || entry.kind == .symlink {
            return symlink
        }
        if entry.isPackage {
            return package
        }
        if entry.kind == .directory {
            return directory
        }

        switch entry.fileExtension {
        case "swift":
            return swift
        case "rs":
            return rust
        case "c", "h", "cc", "cpp", "cxx", "hpp", "m", "mm":
            return cFamily
        case "md", "markdown":
            return markdown
        case "json", "yaml", "yml", "toml", "xml", "plist":
            return data
        case "sh", "zsh", "bash", "fish":
            return shell
        case "png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "tiff", "tif", "bmp", "svg", "ico", "icns":
            return image
        case "pdf":
            return pdf
        case "zip", "tar", "gz", "tgz", "bz2", "xz", "7z", "rar", "dmg", "pkg", "zst":
            return archive
        default:
            if (entry.permissions & 0o111) != 0 {
                return executable
            }
            return file
        }
    }

    public static let nerdFont = IconSet(
        directory: "\u{F07B}",
        symlink: "\u{F481}",
        package: "\u{F487}",
        swift: "\u{E755}",
        rust: "\u{E7A8}",
        cFamily: "\u{E61E}",
        markdown: "\u{E73E}",
        data: "\u{E60B}",
        shell: "\u{F489}",
        image: "\u{F1C5}",
        pdf: "\u{F1C1}",
        archive: "\u{F1C6}",
        executable: "\u{F013}",
        file: "\u{F15B}",
        markIndicator: "●",
        symlinkArrow: "→",
        ellipsis: "…"
    )

    public static let unicode = IconSet(
        directory: "▸",
        symlink: "↪",
        package: "◆",
        swift: "◇",
        rust: "◇",
        cFamily: "◇",
        markdown: "≡",
        data: "≡",
        shell: "❯",
        image: "▣",
        pdf: "▤",
        archive: "▦",
        executable: "★",
        file: "·",
        markIndicator: "●",
        symlinkArrow: "→",
        ellipsis: "…"
    )

    public static let ascii = IconSet(
        directory: "d",
        symlink: "@",
        package: "p",
        swift: "-",
        rust: "-",
        cFamily: "-",
        markdown: "-",
        data: "-",
        shell: "*",
        image: "-",
        pdf: "-",
        archive: "-",
        executable: "*",
        file: "-",
        markIndicator: "*",
        symlinkArrow: "->",
        ellipsis: "."
    )

    public static func recommended(for capabilities: TerminalCapabilities) -> IconSet {
        if capabilities.kittyGraphics || capabilities.kittyKeyboard {
            return .nerdFont
        }
        return .unicode
    }
}
