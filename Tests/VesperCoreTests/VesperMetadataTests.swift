import XCTest
import VesperCore

final class VesperMetadataTests: XCTestCase {
    func testMetadataConstants() {
        XCTAssertEqual(VesperMetadata.name, "vesper")
        XCTAssertEqual(VesperMetadata.version, "0.1.0-dev")
        XCTAssertEqual(VesperMetadata.minimumMacOS, "26.0")
    }
}
