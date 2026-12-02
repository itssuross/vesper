import XCTest
import VesperCore

final class FuzzyMatcherTests: XCTestCase {
    private func makeEntry(_ name: String) -> FileEntry {
        FileEntry(name: name, fullPath: "/tmp/\(name)", kind: .file)
    }

    func testEmptyQueryMatchesWithZeroScore() {
        let result = FuzzyMatcher.match(query: "", candidate: "README.md")
        XCTAssertEqual(result, FuzzyMatch(score: 0, matchedIndices: []))
    }

    func testNonMatchReturnsNil() {
        XCTAssertNil(FuzzyMatcher.match(query: "xyz", candidate: "vesper"))
        XCTAssertNil(FuzzyMatcher.match(query: "abcdef", candidate: "abc"))
        XCTAssertNil(FuzzyMatcher.match(query: "ba", candidate: "ab"))
    }

    func testCaseInsensitiveSubsequenceMatch() {
        let lower = FuzzyMatcher.match(query: "fm", candidate: "FuzzyMatcher.swift")
        let upper = FuzzyMatcher.match(query: "FM", candidate: "fuzzy_matcher.swift")

        XCTAssertEqual(lower?.matchedIndices, [0, 5])
        XCTAssertEqual(upper?.matchedIndices, [0, 6])
    }

    func testPrefixBeatsMidStringMatch() throws {
        let prefix = try XCTUnwrap(FuzzyMatcher.match(query: "core", candidate: "core_state.swift"))
        let mid = try XCTUnwrap(FuzzyMatcher.match(query: "core", candidate: "vespercore.swift"))

        XCTAssertGreaterThan(prefix.score, mid.score)
        XCTAssertEqual(prefix.matchedIndices, [0, 1, 2, 3])
    }

    func testBoundaryAndCamelCaseBeatScatteredMatch() throws {
        let separator = try XCTUnwrap(FuzzyMatcher.match(query: "er", candidate: "explorer_reducer"))
        let camel = try XCTUnwrap(FuzzyMatcher.match(query: "er", candidate: "ExplorerReducer"))
        let scattered = try XCTUnwrap(FuzzyMatcher.match(query: "er", candidate: "xexxxxxrxxxxxxxx"))

        XCTAssertGreaterThan(separator.score, scattered.score)
        XCTAssertGreaterThan(camel.score, scattered.score)
    }

    func testConsecutiveBeatsScatteredAlignment() throws {
        let consecutive = try XCTUnwrap(FuzzyMatcher.match(query: "bar", candidate: "xbarx"))
        let scattered = try XCTUnwrap(FuzzyMatcher.match(query: "bar", candidate: "bxaxr"))

        XCTAssertGreaterThan(consecutive.score, scattered.score)
        XCTAssertEqual(consecutive.matchedIndices, [1, 2, 3])
    }

    func testOptimalAlignmentPrefersBoundaryOverEarlierMidWord() throws {
        let match = try XCTUnwrap(FuzzyMatcher.match(query: "bar", candidate: "foobar_bar"))
        XCTAssertEqual(match.matchedIndices, [7, 8, 9])
    }

    func testFilterSortsByDescendingScoreWithDeterministicTieBreak() {
        let entries = [
            makeEntry("xfxxmxxx.txt"),
            makeEntry("fuzzy_matcher.swift"),
            makeEntry("fm.swift"),
            makeEntry("unrelated.txt"),
        ]

        let filtered = FuzzyMatcher.filter(query: "fm", entries: entries)
        XCTAssertEqual(filtered.map(\.entry.name), [
            "fm.swift",
            "fuzzy_matcher.swift",
            "xfxxmxxx.txt",
        ])

        let tieEntries = [makeEntry("b_app"), makeEntry("a_app")]
        let tied = FuzzyMatcher.filter(query: "app", entries: tieEntries)
        XCTAssertEqual(tied.map(\.entry.name), ["a_app", "b_app"])
    }
}
