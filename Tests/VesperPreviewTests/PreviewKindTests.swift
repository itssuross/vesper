import XCTest
import VesperPreview

final class PreviewKindTests: XCTestCase {
    func testAllCasesAreDistinct() {
        let kinds: [PreviewKind] = [
            .directory,
            .text,
            .image,
            .pdf,
            .archive,
            .binary,
            .empty,
        ]

        for i in kinds.indices {
            XCTAssertEqual(kinds[i], kinds[i])
            for j in kinds.indices where i != j {
                XCTAssertNotEqual(kinds[i], kinds[j])
            }
        }
    }
}
