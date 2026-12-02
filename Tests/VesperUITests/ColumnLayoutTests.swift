import XCTest
import VesperUI

final class ColumnLayoutTests: XCTestCase {
    func testThreeColumnSplitAt120Cols() {
        let layout = ColumnLayout(cols: 120)
        XCTAssertGreaterThan(layout.parent, 0)
        XCTAssertGreaterThan(layout.current, 0)
        XCTAssertGreaterThan(layout.preview, 0)
        XCTAssertEqual(layout.totalWidth, 120)
        XCTAssertEqual(layout, ColumnLayout(parent: 20, current: 40, preview: 60))
    }

    func testTwoColumnCollapseAtNarrowWidths() {
        for cols in [40, 60, 79] {
            let layout = ColumnLayout(cols: cols)
            XCTAssertEqual(layout.parent, 0)
            XCTAssertGreaterThan(layout.current, 0)
            XCTAssertGreaterThan(layout.preview, 0)
            XCTAssertEqual(layout.totalWidth, cols)
        }
    }

    func testOneColumnFloorWithoutOverflow() {
        for cols in [1, 15, 39] {
            let layout = ColumnLayout(cols: cols)
            XCTAssertEqual(layout.parent, 0)
            XCTAssertEqual(layout.current, cols)
            XCTAssertEqual(layout.preview, 0)
            XCTAssertLessThanOrEqual(layout.totalWidth, cols)
        }

        let zeroLayout = ColumnLayout(cols: 0)
        XCTAssertEqual(zeroLayout, ColumnLayout(parent: 0, current: 0, preview: 0))

        let negativeLayout = ColumnLayout(cols: -10)
        XCTAssertEqual(negativeLayout, ColumnLayout(parent: 0, current: 0, preview: 0))
    }
}
