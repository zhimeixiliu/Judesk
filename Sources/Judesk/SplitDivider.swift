import AppKit

@MainActor
final class SplitDivider {
    enum Order: Equatable {
        case above(Int), below(Int), back
    }

    private let panel = NSPanel(
        contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
        backing: .buffered, defer: false
    )
    private let handle = DividerHandle()
    var onStart: (() -> Bool)? {
        get { handle.onStart }
        set { handle.onStart = newValue }
    }
    var onMove: ((CGFloat) -> Void)? {
        get { handle.onMove }
        set { handle.onMove = newValue }
    }
    var onEnd: (() -> Void)? {
        get { handle.onEnd }
        set { handle.onEnd = newValue }
    }

    init() {
        panel.title = "Judesk 二栏分隔线"
        panel.level = .normal
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenNone, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.contentView = handle
    }

    nonisolated static func frame(at x: CGFloat, spanning area: CGRect) -> CGRect {
        CGRect(x: x - 6, y: area.minY, width: 12, height: area.height)
    }

    nonisolated static func order(among windows: [DeskWindow], panes: Set<UUID>, divider: CGRect) -> Order {
        guard let front = windows.firstIndex(where: { panes.contains($0.id) }),
              let anchor = windows[front].windowNumber else { return .back }
        let covered = windows[front].frame.insetBy(dx: -2, dy: -4)
        if let back = windows.lastIndex(where: { panes.contains($0.id) }), back > front,
           let overlapping = windows[(front + 1)..<back].first(where: {
               let overlap = $0.frame.intersection(divider)
               return !overlap.isEmpty && !covered.contains(overlap)
           }),
           let number = overlapping.windowNumber {
            return .below(number)
        }
        return .above(anchor)
    }

    func show(at x: CGFloat, spanning area: CGRect, order: Order) {
        let frame = Self.frame(at: x, spanning: area)
        if frame != panel.frame { panel.setFrame(frame, display: true) }
        switch order {
        case let .above(number): panel.order(.above, relativeTo: number)
        case let .below(number): panel.order(.below, relativeTo: number)
        case .back: panel.order(.below, relativeTo: 0)
        }
    }

    func cancelDrag() {
        handle.cancelDrag()
    }

    func hide() {
        cancelDrag()
        if panel.isVisible { panel.orderOut(nil) }
    }
}

@MainActor
private final class DividerHandle: NSView {
    var onStart: (() -> Bool)?
    var onMove: ((CGFloat) -> Void)?
    var onEnd: (() -> Void)?
    private var grabOffset: CGFloat?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .resizeLeftRight)
    }

    override func mouseDown(with event: NSEvent) {
        guard let window, onStart?() == true else { return }
        grabOffset = window.convertPoint(toScreen: event.locationInWindow).x - window.frame.midX
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let grabOffset else { return }
        onMove?(NSEvent.mouseLocation.x - grabOffset)
    }

    override func mouseUp(with event: NSEvent) {
        guard let grabOffset else { return }
        onMove?(NSEvent.mouseLocation.x - grabOffset)
        cancelDrag()
        onEnd?()
    }

    func cancelDrag() {
        grabOffset = nil
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.02).setFill()
        dirtyRect.fill()
        if grabOffset != nil {
            NSColor.judeskMint.withAlphaComponent(0.65).setFill()
            NSBezierPath(rect: CGRect(x: bounds.midX - 0.5, y: bounds.minY, width: 1, height: bounds.height)).fill()
        }
        let grip = CGRect(x: bounds.midX - 2, y: bounds.midY - 20, width: 4, height: 40)
        NSColor.black.withAlphaComponent(0.68).setFill()
        NSBezierPath(roundedRect: grip.insetBy(dx: -1, dy: -1), xRadius: 3, yRadius: 3).fill()
        NSColor.judeskMint.withAlphaComponent(0.85).setFill()
        NSBezierPath(roundedRect: grip, xRadius: 2, yRadius: 2).fill()
    }
}
