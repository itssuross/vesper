import Foundation
import VesperFS
import XCTest

final class SpotlightSearchTests: XCTestCase {
    func testEscapeQueryValueEscapesBackslashesAndQuotes() {
        XCTAssertEqual(SpotlightSearch.escapeQueryValue("plain"), "plain")
        XCTAssertEqual(SpotlightSearch.escapeQueryValue(#"a\b"c'd"#), #"a\\b\"c\'d"#)
        XCTAssertEqual(SpotlightSearch.escapeQueryValue(#"""#), #"\""#)
        XCTAssertEqual(SpotlightSearch.escapeQueryValue(#"\"#), #"\\"#)
    }

    func testBuildFilenamePredicateWrapsWildcardsAndEscapesInput() {
        XCTAssertEqual(
            SpotlightSearch.buildFilenamePredicate(matching: "Vesper"),
            #"kMDItemFSName == "*Vesper*"cd"#
        )
        XCTAssertEqual(
            SpotlightSearch.buildFilenamePredicate(matching: #"my "file"\name"#),
            #"kMDItemFSName == "*my \"file\"\\name*"cd"#
        )
    }

    func testEmptyQueryOrZeroLimitReturnsEmptyImmediately() async {
        let emptyQueryResults = await SpotlightSearch.search(query: "", scopePaths: ["/tmp"], maxResults: 10)
        XCTAssertTrue(emptyQueryResults.isEmpty)

        let zeroLimitResults = await SpotlightSearch.search(query: "swift", scopePaths: ["/tmp"], maxResults: 0)
        XCTAssertTrue(zeroLimitResults.isEmpty)
    }

    func testScopedSearchSmokeDoesNotCrashAndRespectsMaxResults() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("vesper-spotlight-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
        }

        let scope = dir.resolvingSymlinksInPath().path
        let results = await SpotlightSearch.search(query: "vesper-nonexistent-token", scopePaths: [scope], maxResults: 5)
        XCTAssertLessThanOrEqual(results.count, 5)
    }
}
