import Darwin
import XCTest
import VesperFS

final class ErrnoErrorTests: XCTestCase {
    func testDescriptionsAreNonEmpty() {
        let noEntry = ErrnoError(ENOENT)
        let accessDenied = ErrnoError(EACCES)

        XCTAssertFalse(noEntry.description.isEmpty)
        XCTAssertFalse(accessDenied.description.isEmpty)
        XCTAssertNotEqual(noEntry.description, accessDenied.description)
    }

    func testEquality() {
        XCTAssertEqual(ErrnoError(ENOENT), ErrnoError(ENOENT))
        XCTAssertNotEqual(ErrnoError(ENOENT), ErrnoError(EACCES))
        XCTAssertEqual(ErrnoError(EACCES).code, EACCES)
    }
}
