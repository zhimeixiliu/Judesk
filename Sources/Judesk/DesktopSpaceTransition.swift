import Foundation

struct DesktopWindowIdentity {
    let number: Int
    let pid: Int32
    let frame: CGRect
}

struct DesktopPresentation {
    let fullscreen: Bool
    let windows: [DesktopWindowIdentity]
}

struct DesktopSpaceTransition {
    enum Decision: Equatable {
        case wait, resume, pause
    }

    let anchors: [DesktopWindowIdentity]
    private var checkAfter: TimeInterval = 0
    private var deadline: TimeInterval = 0
    private var sawFullscreen = false

    init(anchors: [DesktopWindowIdentity], at time: TimeInterval) {
        self.anchors = anchors
        spaceChanged(at: time)
    }

    mutating func spaceChanged(at time: TimeInterval) {
        checkAfter = time + 0.4
        deadline = time + 1.3
    }

    mutating func observe(_ presentation: DesktopPresentation, at time: TimeInterval) -> Decision {
        if presentation.fullscreen {
            sawFullscreen = true
            deadline = time + 1.3
            return .wait
        }
        guard time >= checkAfter else { return .wait }
        let originalDesktop = anchors.contains { anchor in
            presentation.windows.contains { window in
                window.pid == anchor.pid &&
                    (window.number == anchor.number || (sawFullscreen && window.frame.matches(anchor.frame, tolerance: 5)))
            }
        }
        if originalDesktop || (anchors.isEmpty && sawFullscreen) {
            return .resume
        }
        return time >= deadline ? .pause : .wait
    }
}
