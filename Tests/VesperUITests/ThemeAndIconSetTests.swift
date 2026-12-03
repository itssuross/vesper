import XCTest
import VesperCore
import VesperTerminal
import VesperUI

final class ThemeAndIconSetTests: XCTestCase {
    func testNativeThemeUsesDefaultTerminalColors() {
        let native = Theme.native
        XCTAssertEqual(native.base.fg, .default)
        XCTAssertEqual(native.base.bg, .default)
        XCTAssertEqual(native.file.fg, .default)
        XCTAssertEqual(native.file.bg, .default)
        XCTAssertEqual(native.directory.fg, .ansi(4))
        XCTAssertEqual(native.symlink.fg, .ansi(6))
        XCTAssertEqual(native.executable.fg, .ansi(2))
        XCTAssertEqual(native.marked.fg, .ansi(3))
        XCTAssertEqual(native.statusError.fg, .ansi(1))
        XCTAssertEqual(native.modalDanger.fg, .ansi(1))
        XCTAssertTrue(native.selected.attrs.contains(.reverse))
        XCTAssertTrue(native.selected.attrs.contains(.bold))
        XCTAssertTrue(native.border.attrs.contains(.dim))
        XCTAssertTrue(native.hidden.attrs.contains(.dim))
        XCTAssertTrue(native.previewMuted.attrs.contains(.dim))
    }

    func testTokyoNightPresetUsesTrueColor() {
        let theme = Theme.tokyoNight
        if case .rgb = theme.base.bg {} else {
            XCTFail("Expected RGB background in Tokyo Night preset")
        }
        if case .rgb = theme.directory.fg {} else {
            XCTFail("Expected RGB directory color in Tokyo Night preset")
        }
        XCTAssertNotEqual(theme, Theme.native)
    }

    func testRecommendedIconSetFollowsCapabilities() {
        XCTAssertEqual(IconSet.recommended(for: .ghostty), .nerdFont)
        XCTAssertEqual(IconSet.recommended(for: .standard), .unicode)

        let keyboardOnly = TerminalCapabilities(
            trueColor: true,
            synchronizedOutput: false,
            kittyKeyboard: true,
            kittyGraphics: false,
            osc8Hyperlinks: false,
            osc52Clipboard: false
        )
        XCTAssertEqual(IconSet.recommended(for: keyboardOnly), .nerdFont)
    }

    func testIconLookupAcrossEntryKindsAndExtensions() {
        let dir = FileEntry(name: "Sources", fullPath: "/Sources", kind: .directory)
        let pkg = FileEntry(name: "Vesper.app", fullPath: "/Vesper.app", kind: .directory, isPackage: true)
        let link = FileEntry(name: "latest", fullPath: "/latest", kind: .symlink, isSymlink: true)
        let swiftFile = FileEntry(name: "App.swift", fullPath: "/App.swift", kind: .file)
        let rustFile = FileEntry(name: "lib.rs", fullPath: "/lib.rs", kind: .file)
        let cFile = FileEntry(name: "bridge.c", fullPath: "/bridge.c", kind: .file)
        let mdFile = FileEntry(name: "README.md", fullPath: "/README.md", kind: .file)
        let jsonFile = FileEntry(name: "config.json", fullPath: "/config.json", kind: .file)
        let shFile = FileEntry(name: "build.sh", fullPath: "/build.sh", kind: .file, permissions: 0o755)
        let imgFile = FileEntry(name: "icon.png", fullPath: "/icon.png", kind: .file)
        let pdfFile = FileEntry(name: "spec.pdf", fullPath: "/spec.pdf", kind: .file)
        let zipFile = FileEntry(name: "release.zip", fullPath: "/release.zip", kind: .file)
        let execFile = FileEntry(name: "vesper", fullPath: "/vesper", kind: .file, permissions: 0o755)
        let plainFile = FileEntry(name: "notes.txt", fullPath: "/notes.txt", kind: .file)

        let nf = IconSet.nerdFont
        XCTAssertEqual(nf.glyph(for: dir), nf.directory)
        XCTAssertEqual(nf.glyph(for: pkg), nf.package)
        XCTAssertEqual(nf.glyph(for: link), nf.symlink)
        XCTAssertEqual(nf.glyph(for: swiftFile), nf.swift)
        XCTAssertEqual(nf.glyph(for: rustFile), nf.rust)
        XCTAssertEqual(nf.glyph(for: cFile), nf.cFamily)
        XCTAssertEqual(nf.glyph(for: mdFile), nf.markdown)
        XCTAssertEqual(nf.glyph(for: jsonFile), nf.data)
        XCTAssertEqual(nf.glyph(for: shFile), nf.shell)
        XCTAssertEqual(nf.glyph(for: imgFile), nf.image)
        XCTAssertEqual(nf.glyph(for: pdfFile), nf.pdf)
        XCTAssertEqual(nf.glyph(for: zipFile), nf.archive)
        XCTAssertEqual(nf.glyph(for: execFile), nf.executable)
        XCTAssertEqual(nf.glyph(for: plainFile), nf.file)

        let ascii = IconSet.ascii
        XCTAssertEqual(ascii.glyph(for: dir), "d")
        XCTAssertEqual(ascii.glyph(for: pkg), "p")
        XCTAssertEqual(ascii.glyph(for: link), "@")
        XCTAssertEqual(ascii.glyph(for: execFile), "*")
        XCTAssertEqual(ascii.glyph(for: plainFile), "-")
    }
}
