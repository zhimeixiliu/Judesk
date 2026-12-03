import XCTest
@testable import Judesk

final class DesktopSpaceTransitionTests: XCTestCase {
    private let pane = DesktopWindowIdentity(number: 42, pid: 2, frame: CGRect(x: 0, y: 87, width: 1280, height: 910))

    func testFullscreenKeepsOriginalWorkspaceAndResumesWhenItsWindowsReturn() {
        var transition = DesktopSpaceTransition(anchors: [pane], at: 0)
        XCTAssertEqual(transition.observe(.init(fullscreen: false, windows: [pane]), at: 0.1), .wait)
        XCTAssertEqual(transition.observe(.init(fullscreen: true, windows: []), at: 0.8), .wait)
        XCTAssertEqual(transition.observe(.init(fullscreen: true, windows: []), at: 90), .wait)
        transition.spaceChanged(at: 91)
        XCTAssertEqual(transition.observe(.init(fullscreen: false, windows: []), at: 91.2), .wait)
        XCTAssertEqual(transition.observe(.init(fullscreen: false, windows: [pane]), at: 91.5), .resume)
    }

    func testRegularDesktopSwitchStillPausesManagement() {
        var transition = DesktopSpaceTransition(anchors: [pane], at: 0)
        let other = DesktopWindowIdentity(number: 43, pid: pane.pid, frame: pane.frame)
        XCTAssertEqual(transition.observe(.init(fullscreen: false, windows: [other]), at: 0.5), .wait)
        XCTAssertEqual(transition.observe(.init(fullscreen: false, windows: [other]), at: 1.5), .pause)
    }

    func testReturningFromFullscreenCanMatchARecreatedNativeWindow() {
        var transition = DesktopSpaceTransition(anchors: [pane], at: 0)
        XCTAssertEqual(transition.observe(.init(fullscreen: true, windows: []), at: 1), .wait)
        let recreated = DesktopWindowIdentity(number: 44, pid: pane.pid, frame: pane.frame.offsetBy(dx: 0, dy: -1))
        XCTAssertEqual(transition.observe(.init(fullscreen: false, windows: [recreated]), at: 2), .resume)
    }
}
