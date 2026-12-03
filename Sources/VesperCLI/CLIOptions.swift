import VesperCore
import VesperTerminal
import VesperUI

public enum ThemeChoice: String, Sendable, Equatable {
    case native = "native"
    case tokyoNight = "tokyo-night"

    public var theme: Theme {
        switch self {
        case .native:
            return .native
        case .tokyoNight:
            return .tokyoNight
        }
    }
}

public enum IconChoice: String, Sendable, Equatable {
    case auto = "auto"
    case nerd = "nerd"
    case unicode = "unicode"
    case ascii = "ascii"

    public func resolve(for capabilities: TerminalCapabilities) -> IconSet {
        switch self {
        case .auto:
            return IconSet.recommended(for: capabilities)
        case .nerd:
            return .nerdFont
        case .unicode:
            return .unicode
        case .ascii:
            return .ascii
        }
    }
}

public struct CLIConfig: Sendable, Equatable {
    public let startPath: String
    public let cwdFile: String?
    public let disableGraphics: Bool
    public let theme: ThemeChoice
    public let icons: IconChoice
    public let showHidden: Bool

    public init(
        startPath: String,
        cwdFile: String? = nil,
        disableGraphics: Bool = false,
        theme: ThemeChoice = .native,
        icons: IconChoice = .auto,
        showHidden: Bool = false
    ) {
        self.startPath = startPath
        self.cwdFile = cwdFile
        self.disableGraphics = disableGraphics
        self.theme = theme
        self.icons = icons
        self.showHidden = showHidden
    }
}

public enum CLICommand: Sendable, Equatable {
    case run(CLIConfig)
    case version
    case help
}

public enum CLIParseError: Error, Sendable, Equatable, CustomStringConvertible {
    case unknownOption(String)
    case missingValue(String)
    case invalidValue(option: String, value: String, expected: String)
    case unexpectedArgument(String)

    public var description: String {
        switch self {
        case .unknownOption(let option):
            return "Unknown option: \(option)"
        case .missingValue(let option):
            return "Missing value for option: \(option)"
        case .invalidValue(let option, let value, let expected):
            return "Invalid value '\(value)' for \(option) (expected: \(expected))"
        case .unexpectedArgument(let arg):
            return "Unexpected positional argument: \(arg)"
        }
    }
}

public enum CLIOptions {
    public static let usageText: String = """
    Usage: \(VesperMetadata.name) [options] [path]

    Native macOS terminal file explorer.

    Options:
      --cwd-file <path>              Write the last visited directory to <path> on exit
      --no-graphics                  Disable Kitty Graphics image previews
      --theme <native|tokyo-night>   Color theme (default: native)
      --icons <auto|nerd|unicode|ascii>
                                     Icon preset (default: auto)
      -a, --show-hidden              Show hidden files on startup
      -v, --version                  Print version information
      -h, --help                     Show this help message
    """

    public static func parse(
        arguments: [String],
        currentDirectory: String,
        homeDirectory: String?
    ) throws(CLIParseError) -> CLICommand {
        var positionalPath: String?
        var cwdFile: String?
        var disableGraphics = false
        var theme: ThemeChoice = .native
        var icons: IconChoice = .auto
        var showHidden = false
        var endOfFlags = false

        var index = 0
        while index < arguments.count {
            let arg = arguments[index]
            index += 1

            if !endOfFlags {
                if arg == "--" {
                    endOfFlags = true
                    continue
                }
                if arg == "-h" || arg == "--help" {
                    return .help
                }
                if arg == "-v" || arg == "--version" {
                    return .version
                }
                if arg == "-a" || arg == "--show-hidden" {
                    showHidden = true
                    continue
                }
                if arg == "--no-graphics" {
                    disableGraphics = true
                    continue
                }
                if arg == "--cwd-file" {
                    guard index < arguments.count else {
                        throw .missingValue("--cwd-file")
                    }
                    let raw = arguments[index]
                    index += 1
                    guard !raw.isEmpty else {
                        throw .missingValue("--cwd-file")
                    }
                    cwdFile = resolvePath(raw, currentDirectory: currentDirectory, homeDirectory: homeDirectory)
                    continue
                }
                if arg.hasPrefix("--cwd-file=") {
                    let raw = String(arg.dropFirst("--cwd-file=".count))
                    guard !raw.isEmpty else {
                        throw .missingValue("--cwd-file")
                    }
                    cwdFile = resolvePath(raw, currentDirectory: currentDirectory, homeDirectory: homeDirectory)
                    continue
                }
                if arg == "--theme" {
                    guard index < arguments.count else {
                        throw .missingValue("--theme")
                    }
                    let raw = arguments[index]
                    index += 1
                    guard let parsed = ThemeChoice(rawValue: raw) else {
                        throw .invalidValue(option: "--theme", value: raw, expected: "native, tokyo-night")
                    }
                    theme = parsed
                    continue
                }
                if arg.hasPrefix("--theme=") {
                    let raw = String(arg.dropFirst("--theme=".count))
                    guard let parsed = ThemeChoice(rawValue: raw) else {
                        throw .invalidValue(option: "--theme", value: raw, expected: "native, tokyo-night")
                    }
                    theme = parsed
                    continue
                }
                if arg == "--icons" {
                    guard index < arguments.count else {
                        throw .missingValue("--icons")
                    }
                    let raw = arguments[index]
                    index += 1
                    guard let parsed = IconChoice(rawValue: raw) else {
                        throw .invalidValue(option: "--icons", value: raw, expected: "auto, nerd, unicode, ascii")
                    }
                    icons = parsed
                    continue
                }
                if arg.hasPrefix("--icons=") {
                    let raw = String(arg.dropFirst("--icons=".count))
                    guard let parsed = IconChoice(rawValue: raw) else {
                        throw .invalidValue(option: "--icons", value: raw, expected: "auto, nerd, unicode, ascii")
                    }
                    icons = parsed
                    continue
                }
                if arg.hasPrefix("-") && arg != "-" {
                    throw .unknownOption(arg)
                }
            }

            if positionalPath != nil {
                throw .unexpectedArgument(arg)
            }
            positionalPath = arg
        }

        let resolvedStart: String
        if let positionalPath {
            resolvedStart = resolvePath(
                positionalPath,
                currentDirectory: currentDirectory,
                homeDirectory: homeDirectory
            )
        } else {
            resolvedStart = ExplorerState.normalizePath(currentDirectory)
        }

        return .run(
            CLIConfig(
                startPath: resolvedStart,
                cwdFile: cwdFile,
                disableGraphics: disableGraphics,
                theme: theme,
                icons: icons,
                showHidden: showHidden
            )
        )
    }

    public static func resolvePath(
        _ rawPath: String,
        currentDirectory: String,
        homeDirectory: String?
    ) -> String {
        let expanded: String
        if rawPath == "~", let home = homeDirectory, !home.isEmpty {
            expanded = home
        } else if rawPath.hasPrefix("~/"), let home = homeDirectory, !home.isEmpty {
            let suffix = rawPath.dropFirst(2)
            expanded = home.hasSuffix("/") ? "\(home)\(suffix)" : "\(home)/\(suffix)"
        } else {
            expanded = rawPath
        }

        if expanded.hasPrefix("/") {
            return ExplorerState.normalizePath(expanded)
        }

        let base = currentDirectory.isEmpty ? "/" : currentDirectory
        let combined = base.hasSuffix("/") ? "\(base)\(expanded)" : "\(base)/\(expanded)"
        return ExplorerState.normalizePath(combined)
    }
}
