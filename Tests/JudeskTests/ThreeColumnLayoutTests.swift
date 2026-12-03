import XCTest
@testable import Judesk

final class ThreeColumnLayoutTests: XCTestCase {
    private let area = CGRect(x: -80, y: 87, width: 2560, height: 908)

    func testRatiosApplyToDifferentDisplaysAndRejectInvalidInput() throws {
        let ratios = try XCTUnwrap(ColumnRatios(text: "30 : 40 : 30"))
        XCTAssertEqual(ColumnRatios(ratios.weights), ratios)
        XCTAssertEqual(ratios.frames(in: area).map(\.width), [768, 1024, 768])
        let otherDisplay = CGRect(x: 0, y: 45, width: 1440, height: 715)
        XCTAssertEqual(ratios.frames(in: otherDisplay).map(\.width), [432, 576, 432])
        XCTAssertEqual(ratios.frames(in: otherDisplay).reduce(.null) { $0.union($1) }, otherDisplay)
        XCTAssertEqual(ColumnRatios.equal.frames(in: area), DesktopLayout.three.frames(in: area))
        XCTAssertNil(ColumnRatios(text: "30 : 0 : 70"))
        XCTAssertNil(ColumnRatios(text: "30 : 40 : "))
        XCTAssertNil(ColumnRatios(text: "1 : inf : 3"))
    }

    func testWideMiddleWindowExpandsInBothDirectionsWithoutOverlap() {
        let plan = ThreeColumnViewport(area: area, ratios: .equal, minimumWidths: [0, 1056, 0],
                                       revealing: 1, alignToBase: true)
        let frames = plan.frames
        XCTAssertEqual(frames.map(\.width), [853, 1056, 854])
        XCTAssertEqual(frames[0].maxX, frames[1].minX)
        XCTAssertEqual(frames[1].maxX, frames[2].minX)
        XCTAssertTrue(area.contains(frames[1]))
        XCTAssertLessThan(frames[0].minX, area.minX)
        XCTAssertGreaterThan(frames[2].maxX, area.maxX)
        XCTAssertLessThanOrEqual(abs(frames[1].midX - DesktopLayout.three.frames(in: area)[1].midX), 1)
    }

    func testRevealPansBothWaysAndReplacingWideWindowClosesOverflow() {
        let right = ThreeColumnViewport(area: area, ratios: .equal, minimumWidths: [0, 0, 1056],
                                        revealing: 2, alignToBase: true)
        XCTAssertEqual(right.offset, 202)
        XCTAssertTrue(area.contains(right.frames[2]))
        XCTAssertLessThan(right.frames[0].minX, area.minX)

        let left = ThreeColumnViewport(area: area, ratios: .equal, minimumWidths: [0, 0, 1056],
                                       previousOffset: right.offset, revealing: 0)
        XCTAssertEqual(left.offset, 0)
        XCTAssertTrue(area.contains(left.frames[0]))
        XCTAssertGreaterThan(left.frames[2].maxX, area.maxX)

        let normal = ThreeColumnViewport(area: area, ratios: .equal, minimumWidths: [0, 0, 0],
                                         previousOffset: right.offset)
        XCTAssertEqual(normal.frames, DesktopLayout.three.frames(in: area))
    }
}
