import AppKit

@MainActor
final class DropZones {
    private let panel = NSPanel(
        contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
        backing: .buffered, defer: false
    )
    private let content = DropView()

    init() {
        panel.title = "Judesk 分区"
        panel.level = .floating
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenNone, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.contentView = content
    }

    func show(area: CGRect, frames: [CGRect], showsBorders: Bool) {
        if panel.frame != area { panel.setFrame(area, display: false) }
        content.update(frames: frames.map { $0.offsetBy(dx: -area.minX, dy: -area.minY) }, showsBorders: showsBorders)
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    func hide() {
        if panel.isVisible { panel.orderOut(nil) }
        endDrag()
    }

    func beginDrag() {
        content.isDragging = true
    }

    func endDrag() {
        content.isDragging = false
        content.highlighted = nil
    }

    func highlight(at point: CGPoint) {
        content.highlighted = slot(at: point)
    }

    func slot(at point: CGPoint) -> Int? {
        guard panel.isVisible, content.isDragging else { return nil }
        let local = content.convert(panel.convertPoint(fromScreen: point), from: nil)
        return content.dropSlot(at: local)
    }
}

@MainActor
private final class DropView: NSView {
    private var frames: [CGRect] = []
    private var showsBorders = false
    var isDragging = false {
        didSet { if oldValue != isDragging { needsDisplay = true } }
    }
    var highlighted: Int? {
        didSet { if oldValue != highlighted { needsDisplay = true } }
    }

    func dropSlot(at point: CGPoint) -> Int? {
        guard bounds.contains(point) else { return nil }
        return frames.firstIndex { $0.contains(point) }
    }

    func update(frames: [CGRect], showsBorders: Bool) {
        guard self.frames != frames || self.showsBorders != showsBorders else { return }
        self.frames = frames
        self.showsBorders = showsBorders
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        for (index, zone) in frames.enumerated() {
            guard !zone.intersection(bounds).isEmpty else { continue }
            let selected = highlighted == index
            let outline = NSBezierPath(rect: zone)
            if selected {
                NSColor.judeskMint.withAlphaComponent(0.19).setFill()
                outline.fill()
            }
            if showsBorders {
                outline.lineWidth = selected ? 5 : 3.5
                NSColor.black.withAlphaComponent(0.76).setStroke()
                outline.stroke()
                outline.lineWidth = selected ? 3 : 1.5
                NSColor.judeskMint.withAlphaComponent(selected || isDragging ? 1 : 0.75).setStroke()
                outline.stroke()
            }
        }
    }
}
