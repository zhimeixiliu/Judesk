import XCTest
@testable import Judesk

final class DesktopLayoutTests: XCTestCase {
    func testFloatingWindowOverlappingShelfMovesDownWithoutChangingSize() {
        let shelf = CGRect(x: 12, y: 36, width: 2536, height: 51)
        let window = CGRect(x: 980, y: 48, width: 1200, height: 810)
        XCTAssertEqual(window.movedBelowShelf(shelf), window.offsetBy(dx: 0, dy: 39))
    }

    func testFloatingWindowOutsideShelfIsLeftInPlace() {
        let shelf = CGRect(x: 12, y: 36, width: 2536, height: 51)
        XCTAssertNil(CGRect(x: 980, y: 87, width: 1200, height: 810).movedBelowShelf(shelf))
        XCTAssertNil(CGRect(x: 2600, y: 48, width: 1200, height: 810).movedBelowShelf(shelf))
    }

    func testTwoColumnDividerKeepsBothFramesJoinedAndFollowsTheDisplayWidth() {
        let wide = CGRect(x: 35, y: 95, width: 2560, height: 900)
        let narrow = CGRect(x: -20, y: 45, width: 1200, height: 750)
        for area in [wide, narrow] {
            let frames = DesktopLayout.two.frames(in: area, leftRatio: 0.625)
            XCTAssertEqual(frames[0].width, area.width * 0.625)
            XCTAssertEqual(frames[0].maxX, frames[1].minX)
            XCTAssertEqual(frames[0].union(frames[1]), area)
        }
    }

    func testTwoColumnDividerRespectsEachWindowsMinimumWidth() {
        XCTAssertEqual(SplitDividerGeometry.leftWidth(for: 0.2, in: 1600, minimumLeft: 650), 650)
        XCTAssertEqual(SplitDividerGeometry.leftWidth(for: 0.8, in: 1600, minimumRight: 900), 700)
        XCTAssertEqual(SplitDividerGeometry.leftWidth(for: 0, in: 1600), 160)
        XCTAssertNil(SplitDividerGeometry.leftWidth(for: 0.5, in: 1600, minimumLeft: 801, minimumRight: 800))
    }

    func testTwoColumnDropCanFitTheMeasuredWidthWithASharedDivider() throws {
        let area = CGRect(x: 0, y: 87, width: 2560, height: 919)
        let ratio = 909 / area.width
        let width = try XCTUnwrap(SplitDividerGeometry.leftWidth(for: ratio, in: area.width, minimumLeft: 960))
        let frames = DesktopLayout.two.frames(in: area, leftRatio: width / area.width)
        XCTAssertEqual(frames[0], CGRect(x: 0, y: 87, width: 960, height: 919))
        XCTAssertEqual(frames[1], CGRect(x: 960, y: 87, width: 1600, height: 919))
        XCTAssertNil(SplitDividerGeometry.leftWidth(for: ratio, in: area.width, minimumLeft: 960, minimumRight: 1601))
    }

    func testTwoColumnDividerStaysBehindOverlappingExternalWindows() {
        let app = RunningApp(pid: 1, name: "Test App", hidden: false)
        func window(_ number: Int, x: CGFloat, width: CGFloat) -> DeskWindow {
            DeskWindow(id: UUID(), app: app, title: "", frame: CGRect(x: x, y: 0, width: width, height: 600),
                       minimized: false, onScreen: true, supportsPlacement: true, windowNumber: number)
        }
        let left = window(10, x: 0, width: 800)
        let right = window(11, x: 800, width: 800)
        let floating = window(12, x: 400, width: 800)
        let covered = window(13, x: 0, width: 800)
        let panes: Set = [left.id, right.id]
        let divider = CGRect(x: 794, y: 0, width: 12, height: 600)
        XCTAssertEqual(SplitDivider.order(among: [floating, left, right], panes: panes, divider: divider), .above(10))
        XCTAssertEqual(SplitDivider.order(among: [left, floating, right], panes: panes, divider: divider), .below(12))
        XCTAssertEqual(SplitDivider.order(among: [left, covered, right], panes: panes, divider: divider), .above(10))
        XCTAssertEqual(SplitDivider.order(among: [floating], panes: panes, divider: divider), .back)
    }

    func testUnchangedScreenNotificationKeepsBothLayoutsActive() {
        let screen = DisplayState.Display(id: 1, frame: CGRect(x: 0, y: 0, width: 2560, height: 1024), scale: 2)
        let state = DisplayState(displays: [screen], workArea: CGRect(x: 0, y: 27, width: 2560, height: 910))
        for layout in DesktopLayout.allCases {
            XCTAssertEqual(state.action(after: state, layout: layout), .keep)
        }
    }

    func testDockAreaChangeReflowsBothLayouts() {
        let screen = DisplayState.Display(id: 1, frame: CGRect(x: 0, y: 0, width: 2560, height: 1024), scale: 2)
        let previous = DisplayState(displays: [screen], workArea: CGRect(x: 0, y: 27, width: 2560, height: 910))
        let current = DisplayState(displays: [screen], workArea: CGRect(x: 0, y: 4, width: 2560, height: 933))
        for layout in DesktopLayout.allCases {
            XCTAssertEqual(current.action(after: previous, layout: layout), .reflow)
        }
    }

    func testPhysicalScreenChangeKeepsExistingLayoutPolicy() {
        let frame = CGRect(x: 0, y: 0, width: 2560, height: 1024)
        let workArea = CGRect(x: 0, y: 27, width: 2560, height: 910)
        let original = DisplayState(displays: [.init(id: 1, frame: frame, scale: 2)], workArea: workArea)
        let replacement = DisplayState(displays: [.init(id: 2, frame: frame, scale: 2)], workArea: workArea)
        XCTAssertEqual(replacement.action(after: original, layout: .two), .pause)
        XCTAssertEqual(replacement.action(after: original, layout: .three), .reflow)
        let unavailable = DisplayState(displays: [], workArea: nil)
        XCTAssertEqual(unavailable.action(after: original, layout: .three), .pause)
    }

    func testPinnedWindowCanUseRemainingAreaBelowItsVerifiedOrigin() {
        let right = CGRect(x: 1285, y: 109, width: 1263, height: 876)
        XCTAssertEqual(
            right.remainingPlacement(from: CGPoint(x: 1285, y: 188)),
            CGRect(x: 1285, y: 188, width: 1263, height: 797)
        )
        XCTAssertNil(right.remainingPlacement(from: CGPoint(x: 1285, y: 30)))
        XCTAssertNil(right.remainingPlacement(from: CGPoint(x: 1285, y: 985)))
    }

    func testPinnedPositionSearchNarrowsAnOvershootingCorrection() {
        var search = PositionSearch(between: 87, and: 137)
        XCTAssertEqual(search.next, 112)
        search.record(request: 112, actual: 112, target: 87)
        XCTAssertEqual(search.next, 100)
        search.record(request: 100, actual: 37, target: 87)
        XCTAssertEqual(search.next, 106)
        search.record(request: 106, actual: 37, target: 87)
        XCTAssertEqual(search.next, 109)
    }

    func testPlacementMayUseShelfAsVerticalClearanceWithoutOverlappingOtherColumnOrDock() {
        let slot = CGRect(x: 1280, y: 87, width: 1280, height: 910)
        let pinned = CGRect(x: 1280, y: 37, width: 1280, height: 910)
        XCTAssertTrue(pinned.fitsBehindShelf(in: slot, shelfTop: 36))
        XCTAssertFalse(pinned.offsetBy(dx: -30, dy: 0).fitsBehindShelf(in: slot, shelfTop: 36))
        XCTAssertFalse(pinned.offsetBy(dx: 0, dy: -15).fitsBehindShelf(in: slot, shelfTop: 36))
        XCTAssertFalse(CGRect(x: 1280, y: 37, width: 1280, height: 980).fitsBehindShelf(in: slot, shelfTop: 36))
        XCTAssertFalse(CGRect(x: 1280, y: 37, width: 1280, height: 700).fitsBehindShelf(in: slot, shelfTop: 36))
    }

    func testWindowWithConstrainedHeightMustStillFitTheResizedColumnWidth() {
        let slot = CGRect(x: 723, y: 87, width: 1197, height: 919)
        let tall = CGRect(x: 723, y: 87, width: 1197, height: 976)
        let oldColumn = CGRect(x: 640, y: 87, width: 1280, height: 976)
        XCTAssertTrue(tall.fitsColumnWithExtraHeight(in: slot, screenBottom: 1080))
        XCTAssertFalse(oldColumn.fitsColumnWithExtraHeight(in: slot, screenBottom: 1080))
        XCTAssertFalse(tall.offsetBy(dx: 0, dy: -40).fitsColumnWithExtraHeight(in: slot, screenBottom: 1080))
        XCTAssertFalse(tall.fitsColumnWithExtraHeight(in: slot, screenBottom: 1040))
    }

    func testDropAcceptsTheWholePartitionAndResolvesSharedBoundaries() {
        let area = CGRect(x: 20, y: 70, width: 1000, height: 800)
        XCTAssertEqual(DesktopLayout.two.dropSlot(at: CGPoint(x: 20, y: 70), in: area), 0)
        XCTAssertEqual(DesktopLayout.two.dropSlot(at: CGPoint(x: 519, y: 90), in: area), 0)
        XCTAssertEqual(DesktopLayout.two.dropSlot(at: CGPoint(x: 520, y: 90), in: area), 1)
        XCTAssertEqual(DesktopLayout.three.dropSlot(at: CGPoint(x: 352, y: 469), in: area), 0)
        XCTAssertEqual(DesktopLayout.three.dropSlot(at: CGPoint(x: 353, y: 469), in: area), 1)
        XCTAssertEqual(DesktopLayout.three.dropSlot(at: CGPoint(x: 685, y: 470), in: area), 1)
        XCTAssertEqual(DesktopLayout.three.dropSlot(at: CGPoint(x: 686, y: 470), in: area), 2)
        XCTAssertEqual(DesktopLayout.three.dropSlot(at: CGPoint(x: 1019, y: 869), in: area), 2)
        XCTAssertEqual(DesktopLayout.three.dropSlot(at: CGPoint(x: 21, y: 869), in: area), 0)
        XCTAssertNil(DesktopLayout.three.dropSlot(at: CGPoint(x: 21, y: 69), in: area))
    }

    func testPlacementCanKeepAShorterAppWindowInsideItsSlot() {
        let right = CGRect(x: 1285, y: 109, width: 1263, height: 876)
        let enterpriseChat = CGRect(x: 1285, y: 109, width: 1263, height: 801)
        XCTAssertFalse(enterpriseChat.matchesPlacement(right))
        XCTAssertTrue(enterpriseChat.fitsInsidePlacement(right))
        XCTAssertFalse(enterpriseChat.offsetBy(dx: -20, dy: 0).fitsInsidePlacement(right))
        XCTAssertFalse(enterpriseChat.offsetBy(dx: 0, dy: 90).fitsInsidePlacement(right))
        XCTAssertFalse(CGRect.zero.fitsInsidePlacement(right))
    }

    func testPlacementAcceptsSmallSystemOffsetsButRejectsWindowsOutsideTheSlot() {
        let target = CGRect(x: 12, y: 109, width: 1263, height: 876)
        XCTAssertTrue(CGRect(x: 23, y: 113, width: 1263, height: 876).matchesPlacement(target))
        XCTAssertFalse(CGRect(x: 528, y: 90, width: 1263, height: 876).matchesPlacement(target))
        XCTAssertFalse(CGRect(x: 26, y: 109, width: 1277, height: 876).matchesPlacement(target))
    }

    func testWorkAreaTouchesAppShelfAndDockBoundary() throws {
        let visible = CGRect(x: 20, y: 71, width: 2535, height: 923)
        let shelf = WindowShelf.frame(in: visible)
        let area = try XCTUnwrap(DesktopLayout.workArea(in: visible, below: shelf))
        XCTAssertEqual(area, CGRect(x: 20, y: 71, width: 2535, height: 866))
        XCTAssertEqual(area.maxY, shelf.minY)
        XCTAssertEqual(area.minY, visible.minY)
    }

    func testBothLayoutsFillOffsetDisplayWithoutGapsOrOverlaps() {
        let area = CGRect(x: 20, y: 71, width: 2535, height: 923)
        for layout in DesktopLayout.allCases {
            let frames = layout.frames(in: area)
            XCTAssertEqual(frames.count, layout.rawValue)
            for (index, frame) in frames.enumerated() {
                XCTAssertTrue(area.contains(frame))
                XCTAssertTrue(frames.dropFirst(index + 1).allSatisfy { $0.intersection(frame).isEmpty })
            }
            XCTAssertEqual(frames[0].maxX, frames[1].minX)
            XCTAssertEqual(frames.reduce(CGRect.null) { $0.union($1) }, area)
            XCTAssertEqual(frames.reduce(0) { $0 + $1.width * $1.height }, area.width * area.height)
        }
        let two = DesktopLayout.two.frames(in: area)
        XCTAssertEqual(two.map(\.width), [1267, 1268])
        let three = DesktopLayout.three.frames(in: area)
        XCTAssertEqual(three.map(\.width), [845, 845, 845])
        XCTAssertEqual(three.map(\.height), [923, 923, 923])
        XCTAssertEqual(three[1].maxX, three[2].minX)
    }

    func testUnevenScreenWidthIsDistributedAcrossThreeHorizontalColumns() {
        let area = CGRect(x: -80, y: 83, width: 2560, height: 910)
        let three = DesktopLayout.three.frames(in: area)
        XCTAssertEqual(three.map(\.width), [853, 853, 854])
        XCTAssertEqual(three.map(\.minX), [-80, 773, 1626])
        XCTAssertEqual(three.map(\.minY), [83, 83, 83])
    }

    func testDropFromShelfReplacesOnlyTheTargetAndCanRestoreItsWindow() {
        let editor = UUID()
        let browser = UUID()
        let terminal = UUID()
        var slots = SlotAssignments(count: 2)
        slots.place(editor, into: 0)
        slots.place(browser, into: 1)
        slots.place(terminal, into: 1)
        XCTAssertEqual(slots.ids, [editor, terminal])
        slots.place(browser, into: 1)
        XCTAssertEqual(slots.ids, [editor, browser])
    }

    func testDragBetweenOccupiedSlotsClearsTheSourceAndReplacesTheTarget() {
        let editor = UUID()
        let browser = UUID()
        let terminal = UUID()
        var slots = SlotAssignments(count: 3)
        slots.place(editor, into: 0)
        slots.place(browser, into: 1)
        slots.place(terminal, into: 2)
        slots.place(editor, into: 2)
        XCTAssertEqual(slots.ids, [nil, browser, editor])
    }

    func testFillPrefersUnusedAppsAndKeepsExistingSlots() {
        let editor = WindowChoice(id: UUID(), app: 1)
        let otherEditor = WindowChoice(id: UUID(), app: 1)
        let browser = WindowChoice(id: UUID(), app: 2)
        let terminal = WindowChoice(id: UUID(), app: 3)
        var slots = SlotAssignments(count: 3)
        slots.place(editor.id, into: 0)
        slots.fill(from: [otherEditor, browser, terminal], preferred: [editor])
        XCTAssertEqual(slots.ids, [editor.id, browser.id, terminal.id])
        slots.retain([editor.id, terminal.id])
        slots.fill(from: [otherEditor], preferred: [editor, terminal])
        XCTAssertEqual(slots.ids, [editor.id, otherEditor.id, terminal.id])
        slots.resize(to: 2)
        XCTAssertEqual(slots.ids, [editor.id, otherEditor.id])
        slots.resize(to: 3)
        XCTAssertEqual(slots.ids, [editor.id, otherEditor.id, nil])
    }

    func testTwoColumnPollingLeavesNewAndReopenedWindowsFloating() {
        let left = UUID()
        let right = UUID()
        let openedFromDock = UUID()
        let reopenedFromDock = UUID()
        let stillParked = UUID()
        let pool = AutomaticWindowPool(
            layout: .two, visible: [reopenedFromDock, openedFromDock, left, right],
            parked: [reopenedFromDock, stillParked], startupWindows: nil
        )
        XCTAssertTrue(pool.visibleToPark.isEmpty)
        XCTAssertEqual(pool.fillOrder, [stillParked])

        let emptyParkedPool = AutomaticWindowPool(
            layout: .two, visible: [openedFromDock, left], parked: [], startupWindows: nil
        )
        XCTAssertTrue(emptyParkedPool.fillOrder.isEmpty)
    }

    func testTwoColumnStartupDoesNotParkWindowsOpenedDuringARetry() {
        let initialWindow = UUID()
        let openedAfterStartup = UUID()
        let pool = AutomaticWindowPool(
            layout: .two, visible: [openedAfterStartup, initialWindow], parked: [],
            startupWindows: [initialWindow]
        )
        XCTAssertEqual(pool.visibleToPark, [initialWindow])
        XCTAssertEqual(pool.fillOrder, [initialWindow])
    }

    func testThreeColumnPollingStillConsidersVisibleAndParkedWindows() {
        let visible = UUID()
        let parked = UUID()
        let pool = AutomaticWindowPool(
            layout: .three, visible: [visible], parked: [visible, parked], startupWindows: nil
        )
        XCTAssertEqual(pool.visibleToPark, [visible])
        XCTAssertEqual(pool.fillOrder, [visible, parked])
    }

    func testThreeColumnPollingLeavesImagePreviewFloatingAboveItsManagedApp() {
        let main = WindowChoice(id: UUID(), app: 42)
        let preview = WindowChoice(id: UUID(), app: main.app)
        let anotherApp = WindowChoice(id: UUID(), app: 43)
        let parked = WindowChoice(id: UUID(), app: main.app)
        var slots = SlotAssignments(count: 3)
        slots.place(main.id, into: 0)

        let floating = slots.floatingWindowsFromAssignedApps(in: [preview, main, anotherApp])
        XCTAssertEqual(floating, [preview.id])
        let pool = AutomaticWindowPool(layout: .three, visible: [preview.id, main.id, anotherApp.id],
                                       parked: [parked.id], startupWindows: nil, floating: floating)
        XCTAssertEqual(pool.visibleToPark, [main.id, anotherApp.id])
        XCTAssertEqual(pool.fillOrder, [main.id, anotherApp.id, parked.id])
    }

    func testPollingPreservesReplacedWindowsBehindTheCurrentOccupant() {
        let originalWindow = UUID()
        let replacement = UUID()
        for layout in DesktopLayout.allCases {
            let pool = AutomaticWindowPool(
                layout: layout, visible: [replacement, originalWindow], parked: [],
                startupWindows: [replacement, originalWindow], replaced: [originalWindow]
            )
            XCTAssertEqual(pool.visibleToPark, [replacement])
            XCTAssertEqual(pool.fillOrder, [replacement])
        }
    }

    func testWindowClickReturnsToPreviousColumnAfterBeingCovered() {
        let original = UUID()
        let replacement = UUID()
        var slots = SlotAssignments(count: 2)
        var navigation = SlotNavigation()
        slots.place(original, into: 1)
        navigation.record(slots, in: .two)
        slots.place(replacement, into: 1)
        navigation.record(slots, in: .two)
        navigation.select(0, in: .two)
        XCTAssertEqual(navigation.destination(for: original, in: .two), 1)
        XCTAssertEqual(navigation.destination(for: replacement, in: .two), 1)
    }

    func testUnknownWindowAndApplicationUseMostRecentlySelectedColumn() {
        let unknown = UUID()
        var navigation = SlotNavigation()
        XCTAssertEqual(navigation.destination(for: unknown, in: .two), 0)
        navigation.select(1, in: .two)
        XCTAssertEqual(navigation.destination(for: unknown, in: .two), 1)
        XCTAssertEqual(navigation.destination(for: nil, in: .two), 1)
        XCTAssertEqual(navigation.destination(for: unknown, in: .three), 2)
    }

    func testPlacementUpdatesRememberedColumnAndClosedWindowsLoseHistory() {
        let window = UUID()
        var slots = SlotAssignments(count: 3)
        var navigation = SlotNavigation()
        slots.place(window, into: 0)
        navigation.record(slots, in: .three)
        slots.place(window, into: 2)
        navigation.record(slots, in: .three)
        XCTAssertEqual(navigation.destination(for: window, in: .two), 1)
        navigation.retain([])
        XCTAssertEqual(navigation.destination(for: window, in: .two), 0)
    }
}
