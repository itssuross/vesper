import XCTest
import VesperCore

final class SortOrderTests: XCTestCase {
    private func makeEntry(
        _ name: String,
        kind: EntryKind = .file,
        size: Int64 = 0,
        modifiedSeconds: Int64 = 0,
        modifiedNanoseconds: Int32 = 0,
        isHidden: Bool = false,
        isPackage: Bool = false
    ) -> FileEntry {
        FileEntry(
            name: name,
            fullPath: "/tmp/\(name)",
            kind: kind,
            size: size,
            modifiedSeconds: modifiedSeconds,
            modifiedNanoseconds: modifiedNanoseconds,
            isHidden: isHidden,
            isPackage: isPackage
        )
    }

    func testFileEntryComputedProperties() {
        XCTAssertEqual(makeEntry("notes.TXT").fileExtension, "txt")
        XCTAssertEqual(makeEntry("archive.tar.GZ").fileExtension, "gz")
        XCTAssertEqual(makeEntry(".bashrc", isHidden: true).fileExtension, "")
        XCTAssertEqual(makeEntry(".config.json", isHidden: true).fileExtension, "json")
        XCTAssertEqual(makeEntry("README").fileExtension, "")
        XCTAssertEqual(makeEntry("trailing.").fileExtension, "")
        XCTAssertEqual(makeEntry("conf.d", kind: .directory).fileExtension, "")

        XCTAssertTrue(makeEntry("folder", kind: .directory).isNavigableDirectory)
        XCTAssertFalse(makeEntry("Vesper.app", kind: .directory, isPackage: true).isNavigableDirectory)
        XCTAssertFalse(makeEntry("file.txt", kind: .file).isNavigableDirectory)
    }

    func testHiddenFiltering() {
        let entries = [
            makeEntry(".env", isHidden: true),
            makeEntry("alpha.txt"),
            makeEntry(".git", kind: .directory, isHidden: true),
            makeEntry("src", kind: .directory),
        ]

        let withoutHidden = SortOptions.default.apply(to: entries, showHidden: false)
        XCTAssertEqual(withoutHidden.map(\.name), ["src", "alpha.txt"])

        let withHidden = SortOptions.default.apply(to: entries, showHidden: true)
        XCTAssertEqual(withHidden.map(\.name), [".git", "src", ".env", "alpha.txt"])
    }

    func testDirectoriesFirstAndPackageGrouping() {
        let entries = [
            makeEntry("zebra.txt"),
            makeEntry("beta", kind: .directory),
            makeEntry("Alpha.app", kind: .directory, isPackage: true),
            makeEntry("alpha", kind: .directory),
        ]

        let dirsFirst = SortOptions.default.apply(to: entries, showHidden: true)
        XCTAssertEqual(dirsFirst.map(\.name), ["alpha", "beta", "Alpha.app", "zebra.txt"])

        let mixed = SortOptions(key: .name, ascending: true, directoriesFirst: false, caseSensitive: false)
            .apply(to: entries, showHidden: true)
        XCTAssertEqual(mixed.map(\.name), ["alpha", "Alpha.app", "beta", "zebra.txt"])
    }

    func testNaturalNameOrderingAndCaseSensitivity() {
        let entries = [
            makeEntry("file10.txt"),
            makeEntry("file2.txt"),
            makeEntry("file1.txt"),
            makeEntry("Beta.txt"),
            makeEntry("alpha.txt"),
        ]

        let insensitive = SortOptions(key: .name, ascending: true, directoriesFirst: false, caseSensitive: false)
            .apply(to: entries, showHidden: true)
        XCTAssertEqual(insensitive.map(\.name), ["alpha.txt", "Beta.txt", "file1.txt", "file2.txt", "file10.txt"])

        let sensitive = SortOptions(key: .name, ascending: true, directoriesFirst: false, caseSensitive: true)
            .apply(to: entries, showHidden: true)
        XCTAssertEqual(sensitive.map(\.name), ["Beta.txt", "alpha.txt", "file1.txt", "file2.txt", "file10.txt"])
    }

    func testSortBySizeAscendingDescendingAndTieBreak() {
        let entries = [
            makeEntry("b.bin", size: 200),
            makeEntry("a.bin", size: 200),
            makeEntry("small.bin", size: 50),
            makeEntry("large.bin", size: 500),
        ]

        let asc = SortOptions(key: .size, ascending: true, directoriesFirst: false)
            .apply(to: entries, showHidden: true)
        XCTAssertEqual(asc.map(\.name), ["small.bin", "a.bin", "b.bin", "large.bin"])

        let desc = SortOptions(key: .size, ascending: false, directoriesFirst: false)
            .apply(to: entries, showHidden: true)
        XCTAssertEqual(desc.map(\.name), ["large.bin", "a.bin", "b.bin", "small.bin"])
    }

    func testSortByModifiedWithNanosecondPrecision() {
        let entries = [
            makeEntry("second", modifiedSeconds: 1000, modifiedNanoseconds: 500),
            makeEntry("first", modifiedSeconds: 1000, modifiedNanoseconds: 100),
            makeEntry("newest", modifiedSeconds: 2000, modifiedNanoseconds: 0),
        ]

        let asc = SortOptions(key: .modified, ascending: true, directoriesFirst: false)
            .apply(to: entries, showHidden: true)
        XCTAssertEqual(asc.map(\.name), ["first", "second", "newest"])

        let desc = SortOptions(key: .modified, ascending: false, directoriesFirst: false)
            .apply(to: entries, showHidden: true)
        XCTAssertEqual(desc.map(\.name), ["newest", "second", "first"])
    }

    func testSortByExtension() {
        let entries = [
            makeEntry("main.swift"),
            makeEntry("README"),
            makeEntry("notes.md"),
            makeEntry("app.SWIFT"),
        ]

        let sorted = SortOptions(key: .extension, ascending: true, directoriesFirst: false)
            .apply(to: entries, showHidden: true)
        XCTAssertEqual(sorted.map(\.name), ["README", "notes.md", "app.SWIFT", "main.swift"])
    }

    func testDeterministicCaseTieBreak() {
        let entries = [
            makeEntry("readme"),
            makeEntry("README"),
        ]

        let sorted = SortOptions.default.apply(to: entries, showHidden: true)
        XCTAssertEqual(sorted.map(\.name), ["README", "readme"])
    }
}
