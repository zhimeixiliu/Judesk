import AppKit

enum ShelfTarget: Equatable {
    case window(UUID)
    case application(pid_t)
}

@MainActor
final class WindowShelf {
    var onSelectLayout: ((DesktopLayout) -> Void)?
    var onStartDrag: ((ShelfTarget) -> Bool)?
    var onMoveDrag: ((CGPoint) -> Void)?
    var onEndDrag: ((ShelfTarget, CGPoint) -> Void)?
    var onClickTarget: ((ShelfTarget) -> Void)?
    var onTargetMenu: ((ShelfTarget) -> NSMenu?)?

    private struct Item: Equatable {
        let pid: pid_t
        let target: ShelfTarget
        let app: String
        let caption: String
        let assigned: Bool
        let help: String?

        var isWindow: Bool {
            if case .window = target { return true }
            return false
        }
    }

    private let panel = NSPanel(
        contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
        backing: .buffered, defer: false
    )
    private let statusLabel = NSTextField(labelWithString: "")
    private let emptyLabel = NSTextField(labelWithString: "")
    private let scroll = ShelfScrollView()
    private let chips = NSStackView()
    private let layoutPicker = NSSegmentedControl(labels: ["2 栏", "3 栏"], trackingMode: .selectOne, target: nil, action: nil)
    private let actions = ShelfActions()
    private var items: [Item] = []
    private var trackingMouse = false

    init() {
        panel.title = "Judesk"
        panel.isFloatingPanel = true
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.normal.rawValue - 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenNone, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isMovable = false
        panel.hasShadow = true
        panel.isOpaque = false
        panel.backgroundColor = .clear

        let surface = NSVisualEffectView()
        surface.material = .hudWindow
        surface.state = .active
        surface.blendingMode = .behindWindow
        surface.appearance = NSAppearance(named: .darkAqua)
        surface.wantsLayer = true
        surface.layer?.cornerRadius = 15
        surface.layer?.masksToBounds = true
        panel.contentView = surface

        let logo = NSImageView(image: NSImage(systemSymbolName: "rectangle.split.2x1", accessibilityDescription: nil)!)
        logo.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 19, weight: .semibold)
        logo.contentTintColor = .judeskMint
        logo.widthAnchor.constraint(equalToConstant: 24).isActive = true

        let title = NSTextField(labelWithString: "Judesk")
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        title.textColor = .white
        statusLabel.font = .systemFont(ofSize: 10.5, weight: .medium)
        statusLabel.textColor = NSColor.white.withAlphaComponent(0.68)
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.toolTip = ""
        let wordmark = NSStackView(views: [title, statusLabel])
        wordmark.orientation = .vertical
        wordmark.alignment = .leading
        wordmark.spacing = 2
        wordmark.widthAnchor.constraint(equalToConstant: 148).isActive = true

        chips.orientation = .horizontal
        chips.alignment = .centerY
        chips.spacing = 6
        chips.edgeInsets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 4)
        chips.translatesAutoresizingMaskIntoConstraints = false
        scroll.drawsBackground = false
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.horizontalScrollElasticity = .none
        scroll.horizontalLineScroll = 48

        let document = NSView()
        document.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(chips)
        scroll.documentView = document
        NSLayoutConstraint.activate([
            document.heightAnchor.constraint(equalTo: scroll.contentView.heightAnchor),
            document.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            document.widthAnchor.constraint(equalTo: chips.widthAnchor),
            chips.leadingAnchor.constraint(equalTo: document.leadingAnchor),
            chips.centerYAnchor.constraint(equalTo: document.centerYAnchor)
        ])

        let viewport = NSView()
        viewport.setContentHuggingPriority(.defaultLow, for: .horizontal)
        emptyLabel.font = .systemFont(ofSize: 12, weight: .medium)
        emptyLabel.textColor = NSColor.white.withAlphaComponent(0.65)
        emptyLabel.lineBreakMode = .byTruncatingTail
        for child in [scroll, emptyLabel] {
            child.translatesAutoresizingMaskIntoConstraints = false
            viewport.addSubview(child)
        }
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: viewport.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: viewport.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: viewport.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: viewport.bottomAnchor),
            emptyLabel.leadingAnchor.constraint(equalTo: viewport.leadingAnchor),
            emptyLabel.trailingAnchor.constraint(lessThanOrEqualTo: viewport.trailingAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: viewport.centerYAnchor),
            viewport.heightAnchor.constraint(equalToConstant: 49)
        ])

        actions.changeLayout = { [weak self] in
            guard let self, let layout = DesktopLayout(rawValue: self.layoutPicker.selectedSegment + 2) else { return }
            self.onSelectLayout?(layout)
        }
        layoutPicker.segmentStyle = .rounded
        layoutPicker.target = actions
        layoutPicker.action = #selector(ShelfActions.change(_:))
        layoutPicker.setWidth(39, forSegment: 0)
        layoutPicker.setWidth(39, forSegment: 1)
        layoutPicker.setAccessibilityLabel("分区数量")

        let row = NSStackView(views: [logo, wordmark, viewport, layoutPicker])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 11
        row.translatesAutoresizingMaskIntoConstraints = false
        surface.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: 13),
            row.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -11),
            row.centerYAnchor.constraint(equalTo: surface.centerYAnchor),
            viewport.widthAnchor.constraint(greaterThanOrEqualToConstant: 15)
        ])
    }

    nonisolated static func frame(in screen: CGRect) -> CGRect {
        CGRect(x: screen.minX + 12, y: screen.maxY - 57, width: max(320, screen.width - 24), height: 51)
    }

    func show(on screen: CGRect) {
        let frame = Self.frame(in: screen)
        if panel.frame != frame { panel.setFrame(frame, display: true) }
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    func hide() {
        panel.orderOut(nil)
    }

    func update(
        apps: [RunningApp], windows: [DeskWindow], assignments: SlotAssignments,
        layout: DesktopLayout, status: String,
        allowsPlacement: Bool, allowsSwitching: Bool, updating: Bool, trusted: Bool
    ) {
        statusLabel.stringValue = status
        statusLabel.toolTip = status
        layoutPicker.selectedSegment = layout.rawValue - 2
        layoutPicker.isEnabled = !updating
        let grouped = Dictionary(grouping: windows, by: \.app.pid)
        let help: String? = if !allowsSwitching {
            nil
        } else if allowsPlacement {
            "单击显示窗口，拖到分区可替换，右键可分栏或退出应用"
        } else {
            "单击显示或打开窗口，右键可退出应用"
        }
        let appItems = apps.flatMap { app -> [Item] in
            let candidates = (grouped[app.pid] ?? []).filter {
                !$0.app.hidden && (!allowsPlacement || $0.supportsPlacement)
            }.sorted {
                if $0.title == $1.title { return $0.id.uuidString < $1.id.uuidString }
                return $0.title.localizedStandardCompare($1.title) == .orderedAscending
            }
            if candidates.isEmpty {
                return [Item(pid: app.pid, target: .application(app.pid), app: app.name,
                             caption: "打开窗口", assigned: false, help: help)]
            }
            return candidates.map { candidate in
                let index = assignments.ids.firstIndex(of: candidate.id)
                let label = index.map { layout.names[$0] }
                let detail = candidate.title.isEmpty ? nil : candidate.title
                let caption = [label, detail].compactMap { $0 }.joined(separator: " · ")
                return Item(pid: app.pid, target: .window(candidate.id), app: app.name,
                            caption: caption.isEmpty ? "窗口" : caption, assigned: index != nil,
                            help: help)
            }
        }
        let next = appItems.filter(\.isWindow) + appItems.filter { !$0.isWindow }
        emptyLabel.isHidden = !next.isEmpty
        emptyLabel.stringValue = trusted ? "打开应用窗口后即可添加" : "从菜单栏 Judesk 授予辅助功能权限"
        scroll.isHidden = next.isEmpty
        guard !trackingMouse, next != items else { return }
        items = next
        let previousOffset = scroll.contentView.bounds.origin.x
        for child in chips.arrangedSubviews {
            chips.removeArrangedSubview(child)
            child.removeFromSuperview()
        }
        for item in items {
            let icon = NSRunningApplication(processIdentifier: item.pid)?.icon
            let chip = WindowChip(
                target: item.target, isWindow: item.isWindow, name: item.app, caption: item.caption,
                icon: icon, assigned: item.assigned, help: item.help
            )
            chip.onTracking = { [weak self] tracking in self?.trackingMouse = tracking }
            chip.onBegin = { [weak self] target in self?.onStartDrag?(target) ?? false }
            chip.onMove = { [weak self] point in self?.onMoveDrag?(point) }
            chip.onEnd = { [weak self] target, point in self?.onEndDrag?(target, point) }
            chip.onPress = { [weak self] target in self?.onClickTarget?(target) }
            chip.onMenu = { [weak self] target in self?.onTargetMenu?(target) }
            chips.addArrangedSubview(chip)
        }
        scroll.layoutSubtreeIfNeeded()
        let maximumOffset = max(0, (scroll.documentView?.frame.width ?? 0) - scroll.contentView.bounds.width)
        scroll.contentView.scroll(to: NSPoint(x: min(maximumOffset, previousOffset), y: 0))
        scroll.reflectScrolledClipView(scroll.contentView)
    }
}

@MainActor
private final class ShelfScrollView: NSScrollView {
    override func scrollWheel(with event: NSEvent) {
        let vertical = event.scrollingDeltaY
        guard event.scrollingDeltaX == 0, vertical != 0 else {
            super.scrollWheel(with: event)
            return
        }

        let distance = event.hasPreciseScrollingDeltas ? vertical : vertical * horizontalLineScroll
        var proposed = contentView.bounds
        proposed.origin.x -= distance
        contentView.scroll(to: contentView.constrainBoundsRect(proposed).origin)
        reflectScrolledClipView(contentView)
    }
}

@MainActor
private final class ShelfActions: NSObject {
    var changeLayout: (() -> Void)?

    @objc func change(_ sender: Any?) { changeLayout?() }
}

@MainActor
private final class WindowChip: NSView {
    let target: ShelfTarget
    var onTracking: ((Bool) -> Void)?
    var onBegin: ((ShelfTarget) -> Bool)?
    var onMove: ((CGPoint) -> Void)?
    var onEnd: ((ShelfTarget, CGPoint) -> Void)?
    var onPress: ((ShelfTarget) -> Void)?
    var onMenu: ((ShelfTarget) -> NSMenu?)?

    private let enabled: Bool
    private var down: CGPoint?
    private var isDragging = false

    init(target: ShelfTarget, isWindow: Bool, name: String, caption: String, icon: NSImage?, assigned: Bool, help: String?) {
        self.target = target
        enabled = help != nil
        super.init(frame: .zero)

        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.borderWidth = 1
        layer?.backgroundColor = (assigned ? NSColor.judeskMint.withAlphaComponent(0.14) : NSColor.white.withAlphaComponent(0.07)).cgColor
        layer?.borderColor = (assigned ? NSColor.judeskMint.withAlphaComponent(0.52) : NSColor.white.withAlphaComponent(0.10)).cgColor

        let iconView = NSImageView(image: icon ?? NSImage(systemSymbolName: "macwindow", accessibilityDescription: nil)!)
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.widthAnchor.constraint(equalToConstant: 22).isActive = true
        iconView.heightAnchor.constraint(equalToConstant: 22).isActive = true
        iconView.alphaValue = enabled ? 1 : 0.55
        let title = NSTextField(labelWithString: name)
        title.font = .systemFont(ofSize: 11.5, weight: .semibold)
        title.textColor = .white.withAlphaComponent(enabled ? 0.95 : 0.65)
        title.lineBreakMode = .byTruncatingTail
        let detail = NSTextField(labelWithString: caption)
        detail.font = .systemFont(ofSize: 9.5, weight: .medium)
        detail.textColor = assigned ? .judeskMint : .white.withAlphaComponent(0.57)
        detail.lineBreakMode = .byTruncatingTail

        let labels = NSStackView(views: [title, detail])
        labels.orientation = .vertical
        labels.alignment = .leading
        labels.spacing = 0
        let content = NSStackView(views: [iconView, labels])
        content.orientation = .horizontal
        content.alignment = .centerY
        content.spacing = 7
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: isWindow ? 153 : 113),
            heightAnchor.constraint(equalToConstant: 37),
            content.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            content.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -7),
            content.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])

        toolTip = "\(name) · \(caption)" + (help.map { "\n\($0)" } ?? "")
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("\(name)，\(caption)")
        setAccessibilityEnabled(enabled)
        setAccessibilityHelp(help)
    }

    required init?(coder: NSCoder) { nil }

    override var acceptsFirstResponder: Bool { enabled }

    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func menu(for event: NSEvent) -> NSMenu? {
        enabled ? onMenu?(target) : nil
    }

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        onTracking?(true)
    }

    override func didCloseMenu(_ menu: NSMenu, with event: NSEvent?) {
        super.didCloseMenu(menu, with: event)
        onTracking?(false)
    }

    override func resetCursorRects() {
        if enabled { addCursorRect(bounds, cursor: .openHand) }
    }

    override func mouseDown(with event: NSEvent) {
        isDragging = false
        down = enabled ? event.locationInWindow : nil
        if down != nil { onTracking?(true) }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let down, let window else { return }
        let point = event.locationInWindow
        if !isDragging {
            guard hypot(point.x - down.x, point.y - down.y) >= 5 else { return }
            guard onBegin?(target) == true else {
                self.down = nil
                onTracking?(false)
                return
            }
            isDragging = true
        }
        onMove?(window.convertPoint(toScreen: point))
    }

    override func mouseUp(with event: NSEvent) {
        guard let down else { return }
        let point = event.locationInWindow
        let moved = hypot(point.x - down.x, point.y - down.y) >= 5
        let isDrop = isDragging || (moved && window != nil && onBegin?(target) == true)
        isDragging = false
        self.down = nil
        onTracking?(false)
        if isDrop, let window {
            onEnd?(target, window.convertPoint(toScreen: point))
        } else if !moved, bounds.contains(convert(point, from: nil)) {
            _ = accessibilityPerformPress()
        }
    }

    override func keyDown(with event: NSEvent) {
        if event.characters == " " || event.keyCode == 36 {
            _ = accessibilityPerformPress()
        } else {
            super.keyDown(with: event)
        }
    }

    override func accessibilityPerformPress() -> Bool {
        guard enabled else { return false }
        onPress?(target)
        return true
    }

}

extension NSColor {
    static let judeskMint = NSColor(srgbRed: 0.44, green: 0.91, blue: 0.76, alpha: 1)
}
