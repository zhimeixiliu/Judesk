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

    func testDraggingEitherDividerChangesOnlyItsAdjacentColumns() {
        let ratios = ColumnRatios.equal
        let viewport = ThreeColumnViewport(area: area, ratios: ratios, minimumWidths: [0, 0, 0])
        let widths = viewport.frames.map(\.width)

        let left = ratios.resizingDivider(0, to: viewport.frames[0].maxX + 120, in: viewport,
                                         minimumWidths: [0, 0, 0])
        XCTAssertEqual(left.frames(in: area).map(\.width), [widths[0] + 120, widths[1] - 120, widths[2]])
        XCTAssertEqual(ColumnRatios(left.weights), left)
        let menuRatios = ColumnRatios(text: left.text)
        XCTAssertEqual(menuRatios?.frames(in: area), left.frames(in: area))

        let right = ratios.resizingDivider(1, to: viewport.frames[1].maxX - 130, in: viewport,
                                          minimumWidths: [0, 0, 0])
        XCTAssertEqual(right.frames(in: area).map(\.width), [widths[0], widths[1] - 130, widths[2] + 130])
        XCTAssertEqual(ratios.resizingDivider(1, to: viewport.frames[1].maxX, in: viewport,
                                              minimumWidths: [0, 0, 0]), ratios)
    }

    func testDraggedDividerHonorsMinimumWidthsInAPannedViewport() {
        let ratios = ColumnRatios.equal
        let minimums: [CGFloat] = [500, 620, 1056]
        let viewport = ThreeColumnViewport(area: area, ratios: ratios, minimumWidths: minimums,
                                           revealing: 2, alignToBase: true)
        let changed = ratios.resizingDivider(0, to: viewport.frames[0].maxX + 500, in: viewport,
                                            minimumWidths: minimums)
        let resized = ThreeColumnViewport(area: area, ratios: changed, minimumWidths: minimums,
                                          previousOffset: viewport.offset)
        XCTAssertEqual(resized.frames.map(\.width), [1086, 620, 1056])
        XCTAssertEqual(resized.offset, viewport.offset)
        XCTAssertEqual(resized.frames[0].maxX, viewport.frames[0].maxX + 233)
        XCTAssertEqual(resized.frames[1].maxX, viewport.frames[1].maxX)
        XCTAssertEqual(ratios.resizingDivider(1, to: viewport.frames[1].maxX + 100, in: viewport,
                                              minimumWidths: minimums), ratios)
    }

    func testDropInMovedBoundaryUsesResizedColumn() throws {
        let area = CGRect(x: 0, y: 87, width: 2560, height: 919)
        let ratios = try XCTUnwrap(ColumnRatios([1, 2, 1]))
        let minimums: [CGFloat] = [0, 0, 0]
        let original = ThreeColumnViewport(area: area, ratios: ratios, minimumWidths: minimums)
        let resizedRatios = ratios.resizingDivider(0, to: 723, in: original, minimumWidths: minimums)
        let resized = ThreeColumnViewport(area: area, ratios: resizedRatios, minimumWidths: minimums)
        let dropPoint = CGPoint(x: 680, y: 450)

        XCTAssertEqual(DesktopLayout.slot(at: dropPoint, in: area, frames: original.frames), 1)
        let slot = try XCTUnwrap(DesktopLayout.slot(at: dropPoint, in: area, frames: resized.frames))
        XCTAssertEqual(slot, 0)
        let replacement = ThreeColumnViewport(area: area, ratios: resizedRatios, minimumWidths: minimums,
                                               previousOffset: resized.offset, revealing: slot)
        XCTAssertEqual(replacement.frames[slot], CGRect(x: 0, y: 87, width: 723, height: 919))
    }

    func testReplacementKeepsPanningWhenResizedColumnIsAlreadyVisible() throws {
        let ratios = try XCTUnwrap(ColumnRatios([723, 1197, 640]))
        let minimums: [CGFloat] = [960, 0, 720]
        let resized = ThreeColumnViewport(area: area, ratios: ratios, minimumWidths: minimums, previousOffset: 230)
        let replacement = ThreeColumnViewport(area: area, ratios: ratios, minimumWidths: minimums,
                                               previousOffset: resized.offset, revealing: 1)
        XCTAssertEqual(replacement, resized)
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
