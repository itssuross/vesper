import XCTest
import VesperCLI
import VesperTerminal
import VesperUI

final class CLIOptionsTests: XCTestCase {
    func testDefaultsToCurrentDirectory() throws {
        let command = try CLIOptions.parse(
            arguments: [],
            currentDirectory: "/Users/dev/vesper",
            homeDirectory: "/Users/dev"
        )

        XCTAssertEqual(
            command,
            .run(
                CLIConfig(
                    startPath: "/Users/dev/vesper",
                    cwdFile: nil,
                    disableGraphics: false,
                    theme: .native,
                    icons: .auto,
                    showHidden: false
                )
            )
        )
    }

    func testPositionalPathHomeExpansionAndRelativeResolution() throws {
        let homeOnly = try CLIOptions.parse(
            arguments: ["~"],
            currentDirectory: "/tmp",
            homeDirectory: "/Users/dev"
        )
        XCTAssertEqual(homeOnly, .run(CLIConfig(startPath: "/Users/dev")))

        let homeSub = try CLIOptions.parse(
            arguments: ["~/Projects/../Documents/notes"],
            currentDirectory: "/tmp",
            homeDirectory: "/Users/dev"
        )
        XCTAssertEqual(homeSub, .run(CLIConfig(startPath: "/Users/dev/Documents/notes")))

        let relative = try CLIOptions.parse(
            arguments: ["../sibling/dir"],
            currentDirectory: "/Users/dev/vesper",
            homeDirectory: "/Users/dev"
        )
        XCTAssertEqual(relative, .run(CLIConfig(startPath: "/Users/dev/sibling/dir")))
    }

    func testAllFlagsAndEqualsSyntax() throws {
        let command = try CLIOptions.parse(
            arguments: [
                "--cwd-file", "~/tmp/cwd.txt",
                "--no-graphics",
                "--theme=tokyo-night",
                "--icons", "ascii",
                "-a",
                "Sources",
            ],
            currentDirectory: "/Users/dev/vesper",
            homeDirectory: "/Users/dev"
        )

        XCTAssertEqual(
            command,
            .run(
                CLIConfig(
                    startPath: "/Users/dev/vesper/Sources",
                    cwdFile: "/Users/dev/tmp/cwd.txt",
                    disableGraphics: true,
                    theme: .tokyoNight,
                    icons: .ascii,
                    showHidden: true
                )
            )
        )

        XCTAssertEqual(ThemeChoice.native.theme, Theme.native)
        XCTAssertEqual(ThemeChoice.tokyoNight.theme, Theme.tokyoNight)
        XCTAssertEqual(IconChoice.auto.resolve(for: .ghostty), IconSet.nerdFont)
        XCTAssertEqual(IconChoice.auto.resolve(for: .standard), IconSet.unicode)
        XCTAssertEqual(IconChoice.nerd.resolve(for: .standard), IconSet.nerdFont)
        XCTAssertEqual(IconChoice.unicode.resolve(for: .ghostty), IconSet.unicode)
        XCTAssertEqual(IconChoice.ascii.resolve(for: .ghostty), IconSet.ascii)
    }

    func testVersionAndHelpShortAndLongFlags() throws {
        XCTAssertEqual(
            try CLIOptions.parse(arguments: ["-v"], currentDirectory: "/", homeDirectory: nil),
            .version
        )
        XCTAssertEqual(
            try CLIOptions.parse(arguments: ["--version"], currentDirectory: "/", homeDirectory: nil),
            .version
        )
        XCTAssertEqual(
            try CLIOptions.parse(arguments: ["-h"], currentDirectory: "/", homeDirectory: nil),
            .help
        )
        XCTAssertEqual(
            try CLIOptions.parse(arguments: ["--help"], currentDirectory: "/", homeDirectory: nil),
            .help
        )
        XCTAssertTrue(CLIOptions.usageText.contains("--cwd-file"))
        XCTAssertTrue(CLIOptions.usageText.contains("--no-graphics"))
        XCTAssertTrue(CLIOptions.usageText.contains("--show-hidden"))
    }

    func testEndOfFlagsSeparatorAllowsDashPrefixedPath() throws {
        let command = try CLIOptions.parse(
            arguments: ["--show-hidden", "--", "-v"],
            currentDirectory: "/Users/dev/work",
            homeDirectory: "/Users/dev"
        )

        XCTAssertEqual(
            command,
            .run(CLIConfig(startPath: "/Users/dev/work/-v", showHidden: true))
        )
    }

    func testParseErrors() {
        XCTAssertThrowsError(
            try CLIOptions.parse(arguments: ["--unknown"], currentDirectory: "/", homeDirectory: nil)
        ) { error in
            XCTAssertEqual(error as? CLIParseError, .unknownOption("--unknown"))
        }

        XCTAssertThrowsError(
            try CLIOptions.parse(arguments: ["--cwd-file"], currentDirectory: "/", homeDirectory: nil)
        ) { error in
            XCTAssertEqual(error as? CLIParseError, .missingValue("--cwd-file"))
        }

        XCTAssertThrowsError(
            try CLIOptions.parse(arguments: ["--theme"], currentDirectory: "/", homeDirectory: nil)
        ) { error in
            XCTAssertEqual(error as? CLIParseError, .missingValue("--theme"))
        }

        XCTAssertThrowsError(
            try CLIOptions.parse(arguments: ["--icons"], currentDirectory: "/", homeDirectory: nil)
        ) { error in
            XCTAssertEqual(error as? CLIParseError, .missingValue("--icons"))
        }

        XCTAssertThrowsError(
            try CLIOptions.parse(arguments: ["--theme", "solarized"], currentDirectory: "/", homeDirectory: nil)
        ) { error in
            XCTAssertEqual(
                error as? CLIParseError,
                .invalidValue(option: "--theme", value: "solarized", expected: "native, tokyo-night")
            )
        }

        XCTAssertThrowsError(
            try CLIOptions.parse(arguments: ["--icons=emoji"], currentDirectory: "/", homeDirectory: nil)
        ) { error in
            XCTAssertEqual(
                error as? CLIParseError,
                .invalidValue(option: "--icons", value: "emoji", expected: "auto, nerd, unicode, ascii")
            )
        }

        XCTAssertThrowsError(
            try CLIOptions.parse(arguments: ["dirA", "dirB"], currentDirectory: "/", homeDirectory: nil)
        ) { error in
            XCTAssertEqual(error as? CLIParseError, .unexpectedArgument("dirB"))
        }
    }
}
