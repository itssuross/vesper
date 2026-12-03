import XCTest
import VesperCore
import VesperTerminal
import VesperUI

final class FormattingTests: XCTestCase {
    func testFormatByteSizeAcrossUnits() {
        XCTAssertEqual(Formatting.formatByteSize(-100), "0 B")
        XCTAssertEqual(Formatting.formatByteSize(0), "0 B")
        XCTAssertEqual(Formatting.formatByteSize(512), "512 B")
        XCTAssertEqual(Formatting.formatByteSize(1023), "1023 B")
        XCTAssertEqual(Formatting.formatByteSize(1024), "1.0 K")
        XCTAssertEqual(Formatting.formatByteSize(1434), "1.4 K")
        XCTAssertEqual(Formatting.formatByteSize(13_421_773), "12.8 M")
        XCTAssertEqual(Formatting.formatByteSize(4_509_715_661), "4.2 G")
        XCTAssertEqual(Formatting.formatByteSize(1_209_462_790_554), "1.1 T")
    }

    func testFormatPermissionsForKindsAndModes() {
        XCTAssertEqual(Formatting.formatPermissions(0o755, kind: .directory), "drwxr-xr-x")
        XCTAssertEqual(Formatting.formatPermissions(0o644, kind: .file), "-rw-r--r--")
        XCTAssertEqual(Formatting.formatPermissions(0o777, kind: .symlink), "lrwxrwxrwx")
        XCTAssertEqual(Formatting.formatPermissions(0o755, kind: .file), "-rwxr-xr-x")
        XCTAssertEqual(Formatting.formatPermissions(0o4755, kind: .file), "-rwsr-xr-x")
        XCTAssertEqual(Formatting.formatPermissions(0o1777, kind: .directory), "drwxrwxrwt")
        XCTAssertEqual(Formatting.formatPermissions(0o600, kind: .socket), "srw-------")
        XCTAssertEqual(Formatting.formatPermissions(0o640, kind: .fifo), "prw-r-----")
    }

    func testAbbreviateHomePathBoundaries() {
        XCTAssertEqual(
            Formatting.abbreviateHomePath("/Users/foo", homeDirectory: "/Users/foo"),
            "~"
        )
        XCTAssertEqual(
            Formatting.abbreviateHomePath("/Users/foo/Developer/vesper", homeDirectory: "/Users/foo"),
            "~/Developer/vesper"
        )
        XCTAssertEqual(
            Formatting.abbreviateHomePath("/Users/foo/Developer/vesper", homeDirectory: "/Users/foo/"),
            "~/Developer/vesper"
        )
        XCTAssertEqual(
            Formatting.abbreviateHomePath("/Users/foo2/Developer", homeDirectory: "/Users/foo"),
            "/Users/foo2/Developer"
        )
        XCTAssertEqual(
            Formatting.abbreviateHomePath("/Users/foo/file", homeDirectory: nil),
            "/Users/foo/file"
        )
        XCTAssertEqual(
            Formatting.abbreviateHomePath("/etc/hosts", homeDirectory: "/"),
            "/etc/hosts"
        )
    }

    func testMiddleTruncateASCIIAndCJKWidthBounds() {
        XCTAssertEqual(Formatting.middleTruncate("short.txt", maxColumns: 20), "short.txt")
        XCTAssertEqual(Formatting.middleTruncate("anything", maxColumns: 0), "")

        let asciiPath = "/Users/developer/Projects/vesper/Sources/VesperUI/ExplorerView.swift"
        let truncatedASCII = Formatting.middleTruncate(asciiPath, maxColumns: 24)
        XCTAssertLessThanOrEqual(DisplayWidth.displayWidth(of: truncatedASCII), 24)
        XCTAssertTrue(truncatedASCII.contains("…"))
        XCTAssertTrue(truncatedASCII.hasPrefix("/Users"))
        XCTAssertTrue(truncatedASCII.hasSuffix("swift"))

        let cjkName = "日本語の非常に長いファイル名テスト.swift"
        for limit in 0 ... 20 {
            let truncated = Formatting.middleTruncate(cjkName, maxColumns: limit)
            XCTAssertLessThanOrEqual(
                DisplayWidth.displayWidth(of: truncated),
                limit,
                "Exceeded maxColumns=\(limit) with '\(truncated)'"
            )
        }
    }
}
