import AppKit
import ApplicationServices

@MainActor
final class JudeskController: NSObject, NSApplicationDelegate {
    private enum Mode {
        case paused, active, restoring
    }

    private struct OpeningApplication {
        let token: UUID
        var pid: pid_t
        let name: String
        let slot: Int
        let deadline: Date
    }

    private enum OverflowHandling {
        case fitVisiblePart, minimize
    }

    private struct ThreeColumnSplit {
        let divider: Int
        let ratios: ColumnRatios
        let viewport: ThreeColumnViewport
    }

    private enum DropDestination {
        case slot(Int), point(CGPoint)
    }

    private let access = WindowAccess()
    private let shelf = WindowShelf()
    private let dropZones = DropZones()
    private let splitDividers = [SplitDivider(), SplitDivider()]
    private var statusItem: NSStatusItem?
    private var statusAction: NSMenuItem?
    private var restoreAction: NSMenuItem?
    private var timer: Timer?
    private var observers: [NSObjectProtocol] = []
    private var mouseMonitor: Any?
    private var externalDrag = false
    private var protectingShelf = false
    private var lastDragProtection: TimeInterval = -.infinity
    private var layout: DesktopLayout = .two
    private var twoColumnRatio: CGFloat = 0.5
    private var activeDivider: Int?
    private var draggingSplit: Bool { activeDivider != nil }
    private var threeColumnSplit: ThreeColumnSplit?
    private var pendingSplit: ApplyReason?
    private var displayState: DisplayState?
    private var appliedArea: CGRect?
    private var columnRatios = ColumnRatios.equal
    private var minimumWidths: [UUID: CGFloat] = [:]
    private var viewport: ThreeColumnViewport?
    private var overflowHandling: [UUID: OverflowHandling] = [:]
    private var viewportHidden: Set<UUID> = []
    private var viewportFocus: UUID?
    private var showsZoneBorders = false
    private var assignments = SlotAssignments(count: DesktopLayout.two.rawValue)
    private var navigation = SlotNavigation()
    private var observedFocus: UUID?
    private var apps: [RunningApp] = []
    private var windows: [DeskWindow] = []
    private var visibleOrder: [UUID] = []
    private var parked: [UUID] = []
    private var twoColumnStartupWindows: Set<UUID>?
    private var replaced: Set<UUID> = []
    private var rejected: Set<UUID> = []
    private var mode = Mode.paused
    private var spaceTransition: DesktopSpaceTransition?
    private var generation = 0
    private var scanning = false
    private var applying = false
    private var dragging = false
    private var lastDragPoint: CGPoint?
    private var pendingRestore = 0
    private var opening: OpeningApplication?
    private var queuedDrop: (ShelfTarget, DropDestination)?
    private var queuedReveal: UUID?
    private var editingRatios = false
    private var message: String?
    private var showShelf = true

    func applicationDidFinishLaunching(_ notification: Notification) {
        layout = DesktopLayout(rawValue: UserDefaults.standard.integer(forKey: "desktopLayout")) ?? .two
        let savedSplit = UserDefaults.standard.double(forKey: "twoColumnRatio")
        if savedSplit > 0, savedSplit < 1 { twoColumnRatio = savedSplit }
        if let weights = UserDefaults.standard.array(forKey: "threeColumnRatios") as? [Double],
           let ratios = ColumnRatios(weights) {
            columnRatios = ratios
        }
        showsZoneBorders = UserDefaults.standard.bool(forKey: "showsZoneBorders")
        assignments = SlotAssignments(count: layout.rawValue)
        shelf.onSelectLayout = { [weak self] in self?.selectLayout($0) }
        shelf.onStartDrag = { [weak self] target in self?.beginDrop(target) ?? false }
        shelf.onMoveDrag = { [weak self] point in self?.moveDrop(at: point) }
        shelf.onEndDrag = { [weak self] target, point in
            guard let self, self.dragging else { return }
            self.endDrop()
            self.drop(target, into: .point(point))
        }
        shelf.onClickTarget = { [weak self] target in self?.clickTarget(target) }
        shelf.onTargetMenu = { [weak self] target in self?.targetMenu(for: target) }
        for (index, divider) in splitDividers.enumerated() {
            divider.onStart = { [weak self] in self?.beginSplit(at: index) ?? false }
            divider.onMove = { [weak self] x in self?.moveSplit(to: x) }
            divider.onEnd = { [weak self] in self?.endSplit() }
        }
        configureMenu()
        displayState = currentDisplayState()

        let workspace = NSWorkspace.shared.notificationCenter
        observers.append(workspace.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.activeSpaceChanged() }
        })
        observers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.displayChanged() }
        })
        observers.append(workspace.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.shouldProtectShelf else { return }
                self.refresh()
            }
        })
        mouseMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]
        ) { [weak self] event in
            MainActor.assumeIsolated {
                self?.handleExternalMouse(event)
            }
        }

        timer = Timer(timeInterval: 0.8, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        if let timer { RunLoop.main.add(timer, forMode: .common) }
        render()
        refresh()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        timer?.invalidate()
        if let mouseMonitor { NSEvent.removeMonitor(mouseMonitor) }
        generation += 1
        mode = .restoring
        splitDividers.forEach { $0.hide() }
        dropZones.hide()
        access.restore { failures in
            if failures > 0 {
                NSLog("Judesk could not fully restore %d windows before quitting.", failures)
            }
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    private var display: NSScreen? { NSScreen.screens.first }

    private var area: CGRect? {
        guard let screen = display else { return nil }
        let visible = screen.visibleFrame
        return DesktopLayout.workArea(in: visible, below: WindowShelf.frame(in: visible))
    }

    private func toAccessibility(_ frame: CGRect) -> CGRect {
        CGRect(x: frame.minX, y: (display?.frame.maxY ?? frame.maxY) - frame.maxY,
               width: frame.width, height: frame.height)
    }

    private func currentDisplayState() -> DisplayState {
        let screens = NSScreen.screens
        let displays = screens.map { screen in
            DisplayState.Display(
                id: (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value,
                frame: screen.frame, scale: screen.backingScaleFactor
            )
        }
        // Only the first screen has a meaningful position in the list.
        let ordered = Array(displays.prefix(1)) + displays.dropFirst().sorted { ($0.id ?? 0) < ($1.id ?? 0) }
        let workArea = screens.first.flatMap { screen in
            let visible = screen.visibleFrame
            return DesktopLayout.workArea(in: visible, below: WindowShelf.frame(in: visible))
        }
        return DisplayState(displays: ordered, workArea: workArea)
    }

    private func configureMenu() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "rectangle.split.2x1", accessibilityDescription: "Judesk")
        item.button?.toolTip = "Judesk"
        item.button?.setAccessibilityLabel("Judesk")
        let menu = NSMenu()
        let action = NSMenuItem(title: "开始管理桌面", action: #selector(toggleWorkspace), keyEquivalent: "")
        action.target = self
        menu.addItem(action)
        let restore = NSMenuItem(title: "重试恢复原窗口", action: #selector(retryRestore), keyEquivalent: "")
        restore.target = self
        menu.addItem(restore)
        let visibility = NSMenuItem(title: "显示或隐藏应用栏", action: #selector(toggleShelf), keyEquivalent: "")
        visibility.target = self
        menu.addItem(visibility)

        let settings = NSMenuItem(title: "设置", action: nil, keyEquivalent: "")
        let preferences = NSMenu(title: "设置")
        let equalColumns = NSMenuItem(title: "双栏归中", action: #selector(centerTwoColumns), keyEquivalent: "")
        equalColumns.target = self
        equalColumns.toolTip = "切换到等宽的左右双栏"
        preferences.addItem(equalColumns)
        let borders = NSMenuItem(title: "显示窗口区框线", action: #selector(toggleZoneBorders(_:)), keyEquivalent: "")
        borders.target = self
        borders.state = showsZoneBorders ? .on : .off
        preferences.addItem(borders)
        let ratios = NSMenuItem(title: "三栏比例…", action: #selector(editColumnRatios), keyEquivalent: "")
        ratios.target = self
        preferences.addItem(ratios)
        settings.submenu = preferences
        menu.addItem(settings)

        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "退出 Judesk", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        item.menu = menu
        statusItem = item
        statusAction = action
        restoreAction = restore
    }

    @objc private func toggleZoneBorders(_ item: NSMenuItem) {
        showsZoneBorders.toggle()
        UserDefaults.standard.set(showsZoneBorders, forKey: "showsZoneBorders")
        item.state = showsZoneBorders ? .on : .off
        render()
    }

    @objc private func centerTwoColumns() {
        selectLayout(.two, reason: .centerSplit)
    }

    @objc private func editColumnRatios() {
        guard !dragging, !draggingSplit, !applying, opening == nil, mode != .restoring, spaceTransition == nil else { return }
        editingRatios = true
        defer { editingRatios = false }
        let currentText = columnRatios.text
        let field = NSTextField(string: currentText)
        field.frame.size = NSSize(width: 240, height: 24)
        field.placeholderString = "30 : 40 : 30"
        let alert = NSAlert()
        alert.messageText = "三栏比例"
        alert.informativeText = "输入左栏、中栏、右栏的三个正数，以冒号分隔。"
        alert.accessoryView = field
        alert.addButton(withTitle: "保存")
        alert.addButton(withTitle: "取消")
        alert.window.initialFirstResponder = field

        NSApp.activate()
        while alert.runModal() == .alertFirstButtonReturn {
            let input = field.stringValue.replacingOccurrences(of: "：", with: ":")
            guard input != currentText else { return }
            guard let ratios = ColumnRatios(text: input) else {
                alert.informativeText = "请输入三个用冒号分隔的正数，例如 30 : 40 : 30。"
                continue
            }
            guard ratios != columnRatios else { return }
            if mode == .active, layout == .three, let area {
                apply(assignments, layout: .three, in: area, reason: .ratios(ratios))
            } else {
                storeColumnRatios(ratios)
            }
            return
        }
    }

    private func storeColumnRatios(_ ratios: ColumnRatios) {
        columnRatios = ratios
        UserDefaults.standard.set(ratios.weights, forKey: "threeColumnRatios")
    }

    @objc private func toggleShelf() {
        showShelf.toggle()
        if showShelf {
            render()
        } else {
            shelf.hide()
        }
    }

    @objc private func toggleWorkspace() {
        switch mode {
        case .restoring:
            return
        case .active:
            pause()
        case .paused:
            guard AXIsProcessTrusted() else {
                let prompt = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
                _ = AXIsProcessTrustedWithOptions([prompt: true] as CFDictionary)
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                    NSWorkspace.shared.open(url)
                }
                message = nil
                render()
                return
            }
            guard area != nil else { return }
            generation += 1
            mode = .active
            displayState = currentDisplayState()
            if appliedArea == nil {
                assignments = SlotAssignments(count: layout.rawValue)
                navigation = SlotNavigation()
                parked = []
                twoColumnStartupWindows = nil
                replaced = []
                rejected = []
            }
            observedFocus = nil
            message = nil
            render()
            refresh()
        }
    }

    @objc private func retryRestore() {
        if mode == .paused, pendingRestore > 0 { pauseAndRestore() }
    }

    private func desktopChanged(_ description: String) {
        endDrop()
        if mode == .active {
            pauseAndRestore(reason: description)
        } else {
            render()
        }
    }

    private func activeSpaceChanged() {
        guard mode == .active else {
            render()
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        if spaceTransition == nil {
            suspendForSpaceChange(at: now)
        } else {
            spaceTransition?.spaceChanged(at: now)
        }
        refresh()
    }

    private func suspendForSpaceChange(at time: TimeInterval) {
        let visible = windows.compactMap { window -> (UUID, DesktopWindowIdentity)? in
            guard let number = window.windowNumber else { return nil }
            return (window.id, DesktopWindowIdentity(number: number, pid: window.app.pid, frame: window.frame))
        }
        let assigned = visible.filter { assignments.ids.contains($0.0) }.map { $0.1 }
        let anchors = assigned.isEmpty ? visible.map { $0.1 } : assigned
        spaceTransition = DesktopSpaceTransition(anchors: anchors, at: time)
        externalDrag = false
        opening = nil
        queuedDrop = nil
        queuedReveal = nil
        cancelSplit()
        endDrop()
        render()
    }

    private func updatePresentation(_ presentation: DesktopPresentation) {
        guard mode == .active else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if presentation.fullscreen, spaceTransition == nil { suspendForSpaceChange(at: now) }
        switch spaceTransition?.observe(presentation, at: now) {
        case .resume:
            spaceTransition = nil
            displayState = currentDisplayState()
            render()
            refresh()
        case .pause:
            pauseAndRestore(reason: "已暂停 · macOS 桌面已切换")
        default:
            break
        }
    }

    private func displayChanged() {
        let current = currentDisplayState()
        let action = displayState.map { current.action(after: $0, layout: layout) } ?? .keep
        let sameDisplays = displayState?.displays == current.displays
        displayState = current
        guard mode == .active else {
            render()
            return
        }
        if spaceTransition != nil, sameDisplays { return }
        switch action {
        case .keep:
            return
        case .reflow:
            cancelSplit()
            endDrop()
            refresh()
        case .pause:
            desktopChanged("已暂停 · 屏幕配置已变化")
        }
    }

    private func cancelManagementActions() {
        generation += 1
        externalDrag = false
        spaceTransition = nil
        opening = nil
        queuedDrop = nil
        queuedReveal = nil
        message = nil
        cancelSplit()
        endDrop()
    }

    private func pause() {
        mode = .paused
        cancelManagementActions()
        render()
        refresh()
    }

    private func pauseAndRestore(reason: String? = nil) {
        guard mode != .restoring else { return }
        mode = .restoring
        cancelManagementActions()
        let request = generation
        render()
        access.restore { [weak self] failures in
            guard let self, self.generation == request else { return }
            self.mode = .paused
            self.appliedArea = nil
            self.assignments = SlotAssignments(count: self.layout.rawValue)
            self.parked = []
            self.twoColumnStartupWindows = nil
            self.replaced = []
            self.rejected = []
            self.minimumWidths = [:]
            self.viewport = nil
            self.overflowHandling = [:]
            self.viewportHidden = []
            self.viewportFocus = nil
            self.pendingRestore = failures
            self.message = failures == 0 ? reason : "有 \(failures) 个窗口尚未恢复"
            self.render()
            self.refresh()
        }
    }

    private func selectLayout(_ choice: DesktopLayout, reason: ApplyReason = .layoutChange) {
        let centering = reason.centersSplit
        guard choice != layout || centering, !applying, !dragging, !draggingSplit, !editingRatios,
              opening == nil, queuedDrop == nil, mode != .restoring, spaceTransition == nil else { return }
        if mode == .active {
            guard let area else { return }
            var proposed = assignments
            if choice != layout {
                proposed.resize(to: choice.rawValue)
                if !centering { rejected = [] }
                fill(&proposed)
            }
            apply(proposed, layout: choice, in: area, reason: reason)
        } else {
            if choice != layout { appliedArea = nil }
            commitLayout(choice)
            assignments.resize(to: choice.rawValue)
            if centering { storeTwoColumnRatio(0.5) }
            render()
        }
    }

    private func storeTwoColumnRatio(_ ratio: CGFloat) {
        guard ratio != twoColumnRatio else { return }
        twoColumnRatio = ratio
        UserDefaults.standard.set(Double(ratio), forKey: "twoColumnRatio")
    }

    private func commitLayout(_ choice: DesktopLayout) {
        layout = choice
        UserDefaults.standard.set(choice.rawValue, forKey: "desktopLayout")
    }

    private func refresh() {
        guard mode != .restoring, !scanning, !applying, !dragging, !draggingSplit, !editingRatios else { return }
        guard AXIsProcessTrusted() else {
            if mode == .active { pauseAndRestore(reason: "辅助功能权限已关闭") } else { render() }
            return
        }
        guard let screen = display else {
            if mode == .active { pauseAndRestore(reason: "已暂停 · 屏幕配置已变化") } else { render() }
            return
        }

        let scope: WindowScanScope = if spaceTransition != nil {
            .presentation
        } else {
            mode == .active ? .managedDesktop : .allWindows
        }
        let workspace = NSWorkspace.shared
        let candidates = scope == .presentation ? [] : workspace.runningApplications.compactMap { app -> RunningApp? in
            guard app.activationPolicy == .regular, !app.isTerminated, app.processIdentifier != getpid(),
                  app.bundleIdentifier?.lowercased().contains("kiwidesk") != true else { return nil }
            return RunningApp(pid: app.processIdentifier, name: app.localizedName ?? "应用", hidden: app.isHidden)
        }.sorted { lhs, rhs in
            lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
        let request = generation
        scanning = true
        access.scan(candidates, on: toAccessibility(screen.frame),
                    foreground: workspace.frontmostApplication?.processIdentifier, scope: scope) { [weak self] result in
            guard let self else { return }
            self.scanning = false
            guard self.generation == request, self.mode != .restoring else { return }
            switch result {
            case let .windows(scan):
                if self.spaceTransition == nil { self.update(scan) }
            case let .presentation(presentation):
                self.updatePresentation(presentation)
            }
        }
    }

    private func update(_ result: WindowScan) {
        let pids = Set(result.apps.map(\.pid))
        let stale = windows.filter { pids.contains($0.app.pid) && !result.observedApps.contains($0.app.pid) }
        let known = Set(result.windows.map(\.id) + stale.map(\.id))
        apps = result.apps
        windows = result.windows + stale
        visibleOrder = result.visibleOrder
        navigation.retain(known)
        parked.removeAll { !known.contains($0) }
        if layout == .two {
            let restored = Set(result.windows.lazy.filter { !$0.minimized }.map(\.id))
            parked.removeAll(where: restored.contains)
        }
        replaced.formIntersection(known)
        rejected.formIntersection(known)
        minimumWidths = minimumWidths.filter { known.contains($0.key) }
        guard mode == .active, !dragging, !draggingSplit, !applying, !editingRatios, let area else {
            render()
            return
        }
        updateFocusedSlot()
        if let opening {
            let candidate = visibleOrder.first { id in
                result.windows.contains { $0.id == id && $0.app.pid == opening.pid && $0.supportsPlacement }
            }
            if let candidate {
                self.opening = nil
                place(candidate, into: opening.slot)
            } else if Date() >= opening.deadline {
                self.opening = nil
                message = "「\(opening.name)」没有在当前桌面打开可用窗口"
                render()
            }
            return
        }

        let available = Set(result.windows.filter {
            (!$0.minimized || viewportHidden.contains($0.id)) && !$0.app.hidden && !rejected.contains($0.id)
        }
            .map(\.id) + stale.map(\.id))
        var proposed = assignments
        proposed.retain(available)
        if layout == .two, appliedArea == nil, twoColumnStartupWindows == nil {
            twoColumnStartupWindows = Set(visibleOrder)
        }
        let floating = floatingWindowsFromAssignedApps
        let pool = AutomaticWindowPool(
            layout: layout, visible: visibleOrder, parked: parked, startupWindows: twoColumnStartupWindows,
            replaced: replaced, floating: floating
        )
        fill(&proposed, order: pool.fillOrder)
        apply(proposed, layout: layout, in: area, reason: .automatic(visibleToPark: pool.visibleToPark))
        protectFloatingWindows(among: result.windows, duringDrag: externalDrag)
    }

    private var floatingWindowsFromAssignedApps: Set<UUID> {
        let candidates = windows.lazy.filter { $0.onScreen || self.assignments.ids.contains($0.id) }
            .map { WindowChoice(id: $0.id, app: $0.app.pid) }
        return assignments.floatingWindowsFromAssignedApps(in: Array(candidates))
    }

    private var shouldProtectShelf: Bool {
        mode == .active && layout == .two && appliedArea != nil && showShelf &&
            spaceTransition == nil && !dragging && !draggingSplit && opening == nil
    }

    private func handleExternalMouse(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown:
            externalDrag = false
            let point = event.window?.convertPoint(toScreen: event.locationInWindow) ?? event.locationInWindow
            selectSlot(at: point)
        case .leftMouseDragged:
            guard shouldProtectShelf else { return }
            externalDrag = true
            let now = ProcessInfo.processInfo.systemUptime
            guard now - lastDragProtection >= 0.06,
                  let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return }
            lastDragProtection = now
            protectFloatingWindows(among: windows.filter { $0.app.pid == pid }, duringDrag: true)
        case .leftMouseUp:
            guard externalDrag else { return }
            externalDrag = false
            refresh()
        default:
            break
        }
    }

    private func protectFloatingWindows(among candidates: [DeskWindow], duringDrag: Bool) {
        guard shouldProtectShelf, !applying, !protectingShelf, let screen = display, let area else { return }
        let shelf = toAccessibility(WindowShelf.frame(in: screen.visibleFrame))
        let candidates = candidates.filter { window in
            window.onScreen && !assignments.ids.contains(window.id) &&
                (duringDrag || window.frame.movedBelowShelf(shelf) != nil)
        }
        guard !candidates.isEmpty else { return }
        protectingShelf = true
        access.protectShelf(shelf, on: toAccessibility(screen.frame), maximumHeight: floor(area.height),
                            from: candidates, duringDrag: duringDrag) { [weak self] in
            self?.protectingShelf = false
        }
    }

    private func fill(_ slots: inout SlotAssignments, order: [UUID]? = nil) {
        let byID = Dictionary(uniqueKeysWithValues: windows.map { ($0.id, $0) })
        let floating = order == nil ? floatingWindowsFromAssignedApps : []
        let order = order ?? (visibleOrder + parked.filter { !visibleOrder.contains($0) })
        let all = windows.map { WindowChoice(id: $0.id, app: $0.app.pid) }
        let choices = order.compactMap { id -> WindowChoice? in
            guard let window = byID[id], window.supportsPlacement, !window.app.hidden,
                  !rejected.contains(id), !replaced.contains(id), !floating.contains(id) else { return nil }
            return WindowChoice(id: id, app: window.app.pid)
        }
        slots.fill(from: choices, preferred: all)
    }

    private enum ApplyReason {
        case automatic(visibleToPark: [UUID])
        case layoutChange, drop(UUID), reveal(UUID), ratios(ColumnRatios)
        case splitResize(CGFloat), threeSplitResize(ThreeColumnSplit, x: CGFloat), centerSplit

        var centersSplit: Bool {
            if case .centerSplit = self { return true }
            return false
        }

        var requestedSplit: CGFloat? {
            if case let .splitResize(ratio) = self { return ratio }
            return nil
        }

        var resizesThreeColumns: Bool {
            if case .threeSplitResize = self { return true }
            return false
        }

        var focusedWindow: UUID? {
            switch self {
            case let .drop(id), let .reveal(id): id
            default: nil
            }
        }

        var incomingWindow: UUID? {
            if case let .drop(id) = self { return id }
            return nil
        }
    }

    private struct LayoutAttempt {
        var widths: [UUID: CGFloat] = [:]
        var overflow: [UUID: OverflowHandling] = [:]
        var measured: Set<UUID> = []

        func columnWidths(for slots: SlotAssignments, in area: CGRect) -> [CGFloat] {
            slots.ids.map { id in id.flatMap { widths[$0] }.map { min($0, area.width) } ?? 0 }
        }
    }

    private struct Arrangement {
        let frames: [CGRect]
        var viewport: ThreeColumnViewport?
        var hidden: Set<UUID> = []
        var fitted: Set<UUID> = []
    }

    private func arrange(
        _ slots: SlotAssignments, layout choice: DesktopLayout, in area: CGRect,
        ratios: ColumnRatios, splitRatio: CGFloat, reason: ApplyReason, attempt: LayoutAttempt
    ) -> Arrangement {
        guard choice == .three else { return Arrangement(frames: twoColumnFrames(in: area, ratio: splitRatio)) }
        let widths = attempt.columnWidths(for: slots, in: area)
        let focus = reason.resizesThreeColumns ? nil :
            (reason.focusedWindow ?? viewportFocus).flatMap { slots.ids.firstIndex(of: $0) }
        let alignToBase = ratios != columnRatios || viewport?.area != area
        let offset: CGFloat
        if case let .threeSplitResize(split, _) = reason { offset = split.viewport.offset } else { offset = viewport?.offset ?? 0 }
        let plan = ThreeColumnViewport(area: area, ratios: ratios, minimumWidths: widths,
                                       previousOffset: offset, revealing: focus,
                                       alignToBase: alignToBase)
        var result = Arrangement(frames: plan.frames, viewport: plan)
        let neighboringScreens = NSScreen.screens.dropFirst().map(\.frame)
        for (index, id) in slots.ids.enumerated() {
            guard let id else { continue }
            let frame = plan.frames[index]
            let visible = frame.intersection(area)
            if visible.isEmpty || attempt.overflow[id] == .minimize || (attempt.widths[id] ?? 0) > area.width {
                result.hidden.insert(id)
            } else if attempt.overflow[id] == .fitVisiblePart ||
                      neighboringScreens.contains(where: { !frame.intersection($0).isEmpty }) {
                if visible.width < (attempt.widths[id] ?? 0) {
                    result.hidden.insert(id)
                } else {
                    result.fitted.insert(id)
                }
            }
        }
        return result
    }

    private func apply(
        _ proposed: SlotAssignments, layout choice: DesktopLayout, in area: CGRect,
        reason: ApplyReason, retry: LayoutAttempt? = nil
    ) {
        guard spaceTransition == nil else { return }
        let byID = Dictionary(uniqueKeysWithValues: windows.map { ($0.id, $0) })
        let selected = Set(proposed.ids.compactMap { $0 })
        let incoming = reason.incomingWindow
        let focused = reason.focusedWindow
        var attempt = retry ?? LayoutAttempt(widths: minimumWidths)
        if retry == nil, let incoming, !assignments.ids.contains(incoming) || proposed == assignments {
            attempt.widths.removeValue(forKey: incoming)
        }
        let ratios: ColumnRatios
        switch reason {
        case let .ratios(newRatios):
            ratios = newRatios
        case let .threeSplitResize(split, x):
            guard split.viewport.area == area else { return }
            ratios = split.ratios.resizingDivider(split.divider, to: x, in: split.viewport,
                                                 minimumWidths: attempt.columnWidths(for: proposed, in: area))
            if ratios == columnRatios, retry == nil { return }
        default:
            ratios = columnRatios
        }
        let splitResize = reason.requestedSplit != nil || reason.centersSplit
        let adaptingDrop = choice == .two && incoming != nil
        let requestedSplit = reason.requestedSplit ?? (adaptingDrop ? twoColumnRatio : nil)
        var splitRatio: CGFloat = reason.centersSplit ? 0.5 : twoColumnRatio
        if let requested = requestedSplit {
            guard let width = allowedSplitWidth(requested, in: area, slots: proposed, minimums: attempt.widths) else {
                message = "两栏的最小宽度超过屏幕可用宽度"
                render()
                return
            }
            splitRatio = width / area.width
        }
        var arrangement = arrange(proposed, layout: choice, in: area, ratios: ratios, splitRatio: splitRatio,
                                  reason: reason, attempt: attempt)
        if retry == nil, case .automatic = reason, arrangement.viewport == viewport, proposed == assignments {
            attempt.overflow = overflowHandling
            arrangement = arrange(proposed, layout: choice, in: area, ratios: ratios, splitRatio: splitRatio,
                                  reason: reason, attempt: attempt)
        }
        if let focused, (attempt.widths[focused] ?? 0) > area.width {
            message = "「\(byID[focused]?.app.name ?? "应用")」的最小窗口宽度超过当前显示器"
            render()
            return
        }
        let shelfTop = choice == .two && showShelf
            ? display.map { toAccessibility(WindowShelf.frame(in: $0.visibleFrame)).minY }
            : nil
        let screenBottom = choice == .three ? display.map { toAccessibility($0.frame).maxY } : nil
        let splitChanged = choice == .two && arrangement.frames != twoColumnFrames(in: area)
        let reflowsSplit = splitResize || (adaptingDrop && splitChanged)
        let sameSplit = splitResize && layout == .two && appliedArea == area && !splitChanged
        let resizingThree = reason.resizesThreeColumns
        let previousFrames = resizingThree ? workspaceFrames(in: area).map(toAccessibility) : []
        let previousWidths = Dictionary(uniqueKeysWithValues: zip(proposed.ids, previousFrames).compactMap { id, frame in
            id.map { ($0, frame.width) }
        })
        let placements = proposed.ids.enumerated().compactMap { index, id -> WindowPlacement? in
            guard !sameSplit, let id, let window = byID[id], !arrangement.hidden.contains(id) else { return nil }
            if adaptingDrop, !reflowsSplit, incoming != id { return nil }
            let frame = arrangement.frames[index]
            let goal = toAccessibility(arrangement.fitted.contains(id) ? frame.intersection(area) : frame)
            if resizingThree, !window.minimized, !viewportHidden.contains(id), previousFrames[index] == goal {
                return nil
            }
            if !reflowsSplit && !resizingThree && !window.minimized {
                if window.frame.matchesPlacement(goal, tolerance: 1) { return nil }
                if assignments.ids[index] == id, appliedArea == area, arrangement.viewport == viewport {
                    let inColumn = window.frame.fitsInsidePlacement(goal) ||
                        screenBottom.map { window.frame.fitsColumnWithExtraHeight(in: goal, screenBottom: $0) } == true
                    switch reason {
                    case .automatic where inColumn || window.frame.matchesPlacement(goal) ||
                        shelfTop.map({ window.frame.fitsBehindShelf(in: goal, shelfTop: $0) }) == true:
                        return nil
                    case let .drop(incoming) where choice == .three && incoming != id && inColumn:
                        return nil
                    default:
                        break
                    }
                }
            }
            return WindowPlacement(
                id: id, frame: goal, detectsMinimumWidth: choice == .three || splitResize || adaptingDrop,
                shelfTop: shelfTop, screenBottom: screenBottom,
                adaptsPosition: reflowsSplit || resizingThree || (choice == .two && appliedArea != nil &&
                                                                 appliedArea != area && assignments.ids.contains(id))
            )
        }.sorted { lhs, rhs in
            if reflowsSplit {
                return splitRatio > twoColumnRatio ? lhs.frame.minX > rhs.frame.minX : lhs.frame.minX < rhs.frame.minX
            }
            if let lhsWidth = previousWidths[lhs.id], let rhsWidth = previousWidths[rhs.id] {
                let lhsGrowth = lhs.frame.width - lhsWidth
                let rhsGrowth = rhs.frame.width - rhsWidth
                return lhsGrowth < rhsGrowth
            }
            return lhs.id == focused && rhs.id != focused
        }

        let formerOccupants = assignments.ids.compactMap { $0 }.filter { !selected.contains($0) }
        let formerFrames = formerOccupants.compactMap { byID[$0]?.frame }
        let coveringPeers = placements.filter { placement in
            incoming != nil && placement.id != incoming &&
            formerFrames.contains { $0.intersects(placement.frame.insetBy(dx: 4, dy: 4)) }
        }.map(\.id)
        let growingWindows = reflowsSplit && layout == .two
            ? windowsCoveringReplacedWindows(placements, in: area, byID: byID) : []
        let displaced: [UUID]
        switch reason {
        case let .automatic(visibleToPark):
            displaced = visibleToPark.filter { id in
                !selected.contains(id) && !rejected.contains(id) && byID[id]?.supportsPlacement == true
            }
        case .drop, .splitResize, .threeSplitResize:
            displaced = []
        case .layoutChange, .reveal, .ratios, .centerSplit:
            displaced = formerOccupants
        }
        let suppress = displaced + arrangement.hidden.filter { byID[$0]?.minimized == false }

        let request = generation
        let finish: (Result<Void, LayoutFailure>) -> Void = { [weak self] result in
            guard let self else { return }
            self.applying = false
            guard self.generation == request, self.mode == .active else { return }
            defer {
                if self.dragging, let point = self.lastDragPoint {
                    self.moveDrop(at: point)
                }
                self.drainSplit()
                self.drainDrop()
            }
            switch result {
            case .success:
                if choice != self.layout {
                    if let focus = self.observedFocus, let slot = proposed.ids.firstIndex(of: focus) {
                        self.navigation.select(slot, in: choice)
                    }
                    self.observedFocus = nil
                    self.commitLayout(choice)
                }
                if ratios != self.columnRatios { self.storeColumnRatios(ratios) }
                if reflowsSplit {
                    self.storeTwoColumnRatio(splitRatio)
                    self.message = nil
                    self.access.raiseWindows(growingWindows)
                }
                self.assignments = proposed
                self.navigation.record(proposed, in: choice)
                self.appliedArea = area
                self.twoColumnStartupWindows = nil
                self.viewport = arrangement.viewport
                self.viewportHidden = arrangement.hidden
                self.overflowHandling = attempt.overflow.filter { selected.contains($0.key) }
                self.minimumWidths = attempt.widths.filter { selected.contains($0.key) }
                self.viewportFocus = choice == .three && !resizingThree ? (focused ?? self.viewportFocus) : nil
                self.parked.removeAll { selected.contains($0) || suppress.contains($0) }
                self.parked.insert(contentsOf: displaced, at: 0)
                if let incoming {
                    self.replaced.formUnion(formerOccupants)
                    self.replaced.remove(incoming)
                }
                if let focused {
                    self.message = nil
                    self.focus(focused, after: coveringPeers)
                }
                if case .ratios = reason { self.message = nil }
                if resizingThree { self.message = nil }
            case let .failure(failure):
                guard self.spaceTransition == nil else { return }
                if let requested = requestedSplit, let minimum = failure.requiredWidth,
                   !failure.restoring, AXIsProcessTrusted() {
                    var next = attempt
                    if minimum > (next.widths[failure.id] ?? 0), next.measured.insert(failure.id).inserted {
                        next.widths[failure.id] = minimum
                        guard self.allowedSplitWidth(requested, in: area, slots: proposed,
                                                     minimums: next.widths) != nil else {
                            self.message = "两栏的最小宽度超过屏幕可用宽度"
                            self.render()
                            return
                        }
                        self.apply(proposed, layout: choice, in: area, reason: reason, retry: next)
                        return
                    }
                }
                if choice == .three, !failure.restoring, AXIsProcessTrusted(),
                   let slot = proposed.ids.firstIndex(of: failure.id) {
                    let frame = arrangement.frames[slot]
                    var next = attempt
                    if let width = failure.requiredWidth, width > frame.width, width <= area.width,
                       next.measured.insert(failure.id).inserted {
                        next.widths[failure.id] = width
                        next.overflow = [:]
                        self.apply(proposed, layout: choice, in: area, reason: reason, retry: next)
                        return
                    }
                    if failure.id != focused, !area.contains(frame) {
                        next.overflow[failure.id] = arrangement.fitted.contains(failure.id) ? .minimize : .fitVisiblePart
                        self.apply(proposed, layout: choice, in: area, reason: reason, retry: next)
                        return
                    }
                    if let width = failure.requiredWidth, width > area.width {
                        if case .automatic = reason, self.assignments.ids.contains(failure.id) {
                            next.widths[failure.id] = width
                            self.apply(proposed, layout: choice, in: area, reason: reason, retry: next)
                            return
                        }
                        self.message = "「\(failure.name)」的最小窗口宽度超过当前显示器"
                    } else {
                        self.message = failure.message
                    }
                } else if reason.centersSplit, failure.requiredWidth != nil {
                    self.message = "「\(failure.name)」的最小宽度超过半屏，无法等宽"
                } else {
                    self.message = failure.message
                }
                switch reason {
                case .automatic:
                    self.rejected.insert(failure.id)
                case .layoutChange where !failure.restoring && AXIsProcessTrusted():
                    if self.rejected.insert(failure.id).inserted {
                        var fallback = proposed
                        fallback.retain(Set(selected.subtracting([failure.id])))
                        self.fill(&fallback)
                        self.apply(fallback, layout: choice, in: area, reason: .layoutChange)
                        return
                    }
                default:
                    break
                }
            }
            self.render()
        }

        if placements.isEmpty && suppress.isEmpty {
            finish(.success(()))
        } else {
            applying = true
            access.apply(placements, suppress: suppress, replacing: incoming != nil, completion: finish)
            render()
        }
    }

    private func canUse(_ target: ShelfTarget, forPlacement: Bool) -> Bool {
        guard mode != .restoring, spaceTransition == nil, !forPlacement || mode == .active else { return false }
        switch target {
        case let .window(id):
            return windows.contains { $0.id == id && !$0.app.hidden && (!forPlacement || $0.supportsPlacement) }
        case let .application(pid):
            return apps.contains { $0.pid == pid }
        }
    }

    private func drop(_ target: ShelfTarget, into destination: DropDestination) {
        guard canUse(target, forPlacement: true) else { return }
        if applying || pendingSplit != nil {
            queuedDrop = (target, destination)
            return
        }
        let slot: Int
        switch destination {
        case let .slot(index): slot = index
        case let .point(point):
            guard let area, let index = DesktopLayout.slot(at: point, in: area, frames: workspaceFrames(in: area)) else { return }
            slot = index
        }
        guard assignments.ids.indices.contains(slot) else { return }
        opening = nil
        switch target {
        case let .window(id): place(id, into: slot)
        case let .application(pid): openApplication(pid, into: slot)
        }
    }

    private func drainDrop() {
        guard !applying, !dragging, !draggingSplit, pendingSplit == nil, opening == nil else { return }
        if let (target, destination) = queuedDrop {
            queuedDrop = nil
            drop(target, into: destination)
        } else if let id = queuedReveal {
            queuedReveal = nil
            reveal(id)
        }
    }

    private func openApplication(_ pid: pid_t, into slot: Int? = nil) {
        guard let app = NSRunningApplication(processIdentifier: pid), let url = app.bundleURL else {
            message = "无法打开此应用的窗口"
            render()
            return
        }
        let name = app.localizedName ?? "应用"
        let placement = slot.map {
            OpeningApplication(token: UUID(), pid: pid, name: name, slot: $0, deadline: Date().addingTimeInterval(6))
        }
        if let placement {
            opening = placement
            message = "正在打开「\(name)」…"
            render()
        }
        if app.isHidden { app.unhide() }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = placement == nil
        let request = generation
        NSWorkspace.shared.openApplication(at: url, configuration: configuration) { [weak self] application, error in
            let newPID = application?.processIdentifier
            DispatchQueue.main.async {
                guard let self, self.generation == request, self.opening?.token == placement?.token else { return }
                if let newPID, error == nil {
                    self.opening?.pid = newPID
                    self.refresh()
                } else {
                    self.opening = nil
                    self.message = "无法打开「\(name)」的窗口"
                    self.render()
                }
            }
        }
    }

    private func place(_ id: UUID, into slot: Int) {
        guard canUse(.window(id), forPlacement: true), assignments.ids.indices.contains(slot), let area else { return }
        var proposed = assignments
        proposed.place(id, into: slot)
        rejected.remove(id)
        apply(proposed, layout: layout, in: area, reason: .drop(id))
    }

    private func clickTarget(_ target: ShelfTarget) {
        guard canUse(target, forPlacement: mode == .active) else { return }
        if mode == .paused {
            switch target {
            case let .window(id): focus(id)
            case let .application(pid): openApplication(pid)
            }
            return
        }
        let id: UUID?
        switch target {
        case let .window(window):
            if assignments.ids.contains(window) {
                reveal(window)
                return
            }
            id = window
        case .application:
            id = nil
        }
        drop(target, into: .slot(navigation.destination(for: id, in: layout)))
    }

    private func targetMenu(for target: ShelfTarget) -> NSMenu? {
        guard canUse(target, forPlacement: false) else { return nil }
        let pid: pid_t? = switch target {
        case let .window(id): windows.first { $0.id == id }?.app.pid
        case let .application(pid): pid
        }
        guard let pid, let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else { return nil }
        let menu = NSMenu()
        if canUse(target, forPlacement: true) {
            for (index, name) in layout.names.enumerated() {
                let item = NSMenuItem(title: "放到\(name)", action: #selector(placeFromMenu(_:)), keyEquivalent: "")
                item.target = self
                item.tag = index
                item.representedObject = target
                menu.addItem(item)
            }
            menu.addItem(.separator())
        }
        let quit = NSMenuItem(title: "退出 \(app.localizedName ?? "应用")", action: #selector(quitFromMenu(_:)), keyEquivalent: "")
        quit.target = self
        quit.representedObject = app
        menu.addItem(quit)
        return menu
    }

    @objc private func placeFromMenu(_ item: NSMenuItem) {
        guard let target = item.representedObject as? ShelfTarget else { return }
        drop(target, into: .slot(item.tag))
    }

    @objc private func quitFromMenu(_ item: NSMenuItem) {
        guard let app = item.representedObject as? NSRunningApplication, !app.isTerminated else { return }
        if !app.terminate(), !app.isTerminated {
            message = "无法退出「\(app.localizedName ?? "应用")」"
            render()
        }
    }

    private func focus(_ id: UUID, after peers: [UUID] = []) {
        guard mode != .restoring, spaceTransition == nil else { return }
        if mode == .active, let slot = assignments.ids.firstIndex(of: id) { navigation.select(slot, in: layout) }
        let request = generation
        access.raise(id, after: peers, restoresMinimized: mode == .paused) { [weak self] pid in
            guard let self, self.generation == request, self.spaceTransition == nil else { return }
            NSRunningApplication(processIdentifier: pid)?.activate(options: [])
        }
    }

    private func selectSlot(at point: CGPoint) {
        guard mode == .active, spaceTransition == nil, !dragging, let area,
              let slot = DesktopLayout.slot(at: point, in: area, frames: workspaceFrames(in: area)) else { return }
        navigation.select(slot, in: layout)
    }

    private func updateFocusedSlot() {
        let foreground = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let foregroundWindows = Set(windows.lazy.filter { $0.app.pid == foreground }.map(\.id))
        let frontmost = visibleOrder.first(where: foregroundWindows.contains)
        guard frontmost != observedFocus else { return }
        if let frontmost, let slot = assignments.ids.firstIndex(of: frontmost) {
            observedFocus = frontmost
            navigation.select(slot, in: layout)
        } else {
            observedFocus = nil
        }
    }

    private func workspaceFrames(in area: CGRect) -> [CGRect] {
        guard layout == .three else { return twoColumnFrames(in: area) }
        if let viewport, viewport.area == area { return viewport.frames }
        return columnRatios.frames(in: area)
    }

    private func windowsCoveringReplacedWindows(
        _ placements: [WindowPlacement], in area: CGRect, byID: [UUID: DeskWindow]
    ) -> [UUID] {
        guard let firstPane = visibleOrder.firstIndex(where: { assignments.ids.contains($0) }) else { return [] }
        let previous = twoColumnFrames(in: area).map(toAccessibility)
        return placements.compactMap { placement in
            guard let slot = assignments.ids.firstIndex(of: placement.id),
                  placement.frame.width > previous[slot].width,
                  let rank = visibleOrder.firstIndex(of: placement.id), rank > firstPane else { return nil }
            let coversPrevious = visibleOrder[(firstPane + 1)..<rank].contains { id in
                replaced.contains(id) && byID[id].map {
                    !$0.frame.intersects(previous[slot].insetBy(dx: 4, dy: 4)) &&
                    $0.frame.intersects(placement.frame.insetBy(dx: 4, dy: 4))
                } == true
            }
            return coversPrevious ? placement.id : nil
        }
    }

    private func twoColumnFrames(in area: CGRect, ratio: CGFloat? = nil) -> [CGRect] {
        let width = SplitDividerGeometry.leftWidth(for: ratio ?? twoColumnRatio, in: area.width) ?? area.width / 2
        return DesktopLayout.two.frames(in: area, leftRatio: width / area.width)
    }

    private func allowedSplitWidth(
        _ ratio: CGFloat, in area: CGRect, slots: SlotAssignments, minimums: [UUID: CGFloat]
    ) -> CGFloat? {
        let left = slots.ids[0].flatMap { minimums[$0] } ?? 0
        let right = slots.ids[1].flatMap { minimums[$0] } ?? 0
        return SplitDividerGeometry.leftWidth(for: ratio, in: area.width, minimumLeft: left, minimumRight: right)
    }

    private func beginSplit(at index: Int) -> Bool {
        guard mode == .active, spaceTransition == nil, index < layout.rawValue - 1,
              let area, appliedArea == area, !applying, !dragging, !draggingSplit,
              !editingRatios, opening == nil else { return false }
        if layout == .three {
            guard let viewport, viewport.area == area else { return false }
            threeColumnSplit = ThreeColumnSplit(divider: index, ratios: columnRatios, viewport: viewport)
        }
        activeDivider = index
        return true
    }

    private func moveSplit(to x: CGFloat) {
        guard draggingSplit, let area else { return }
        pendingSplit = threeColumnSplit.map { .threeSplitResize($0, x: x) } ?? .splitResize((x - area.minX) / area.width)
        drainSplit()
    }

    private func drainSplit() {
        guard mode == .active, !applying, let reason = pendingSplit, let area else { return }
        pendingSplit = nil
        apply(assignments, layout: layout, in: area, reason: reason)
    }

    private func endSplit() {
        activeDivider = nil
        threeColumnSplit = nil
        drainSplit()
        refresh()
    }

    private func cancelSplit() {
        activeDivider = nil
        threeColumnSplit = nil
        pendingSplit = nil
        splitDividers.forEach { $0.cancelDrag() }
    }

    private func reveal(_ id: UUID) {
        guard mode == .active, let slot = assignments.ids.firstIndex(of: id) else { return }
        guard layout == .three, let area else {
            focus(id)
            return
        }
        if applying || opening != nil {
            queuedReveal = id
        } else if let viewport, viewport.area == area, area.contains(viewport.frames[slot]), !viewportHidden.contains(id) {
            viewportFocus = id
            focus(id)
        } else {
            apply(assignments, layout: .three, in: area, reason: .reveal(id))
        }
    }

    private func beginDrop(_ target: ShelfTarget) -> Bool {
        guard canUse(target, forPlacement: true), area != nil, !draggingSplit else { return false }
        opening = nil
        message = nil
        dragging = true
        dropZones.beginDrag()
        return true
    }

    private func moveDrop(at point: CGPoint) {
        lastDragPoint = point
        dropZones.highlight(at: point)
    }

    private func endDrop() {
        dropZones.endDrag()
        dragging = false
        lastDragPoint = nil
        DispatchQueue.main.async { [weak self] in
            self?.drainDrop()
            self?.render()
        }
    }

    private func render() {
        let trusted = AXIsProcessTrusted()
        let description: String
        switch mode {
        case .restoring: description = "正在恢复原窗口…"
        case .paused: description = message ?? (trusted ? "桌面管理已暂停" : "需要辅助功能权限")
        case .active:
            let count = assignments.ids.compactMap { $0 }.count
            description = message ?? (applying ? "正在调整窗口…" : "\(count)/\(layout.rawValue) 个分区已使用")
        }
        let action: String
        switch mode {
        case .active: action = "暂停管理"
        case .restoring: action = "恢复中"
        case .paused: action = trusted ? "开始管理" : "授予权限"
        }
        statusAction?.title = action
        statusAction?.isEnabled = mode != .restoring
        restoreAction?.isHidden = mode != .paused || pendingRestore == 0 || !trusted
        if spaceTransition != nil {
            dropZones.hide()
            splitDividers.forEach { $0.hide() }
            shelf.hide()
            return
        }
        if mode == .active, let area {
            let frames = workspaceFrames(in: area)
            dropZones.show(area: area, frames: frames, showsBorders: showsZoneBorders)
            let byID = Dictionary(uniqueKeysWithValues: windows.map { ($0.id, $0) })
            let ordered = visibleOrder.compactMap { byID[$0] }
            for (index, divider) in splitDividers.enumerated() {
                guard frames.indices.contains(index + 1),
                      area.minX < frames[index].maxX, frames[index].maxX < area.maxX else {
                    if activeDivider == index { cancelSplit() }
                    divider.hide()
                    continue
                }
                let x = frames[index].maxX
                let frame = toAccessibility(SplitDivider.frame(at: x, spanning: area))
                let panes = Set(assignments.ids[index...index + 1].compactMap { $0 })
                let order = SplitDivider.order(among: ordered, panes: panes, divider: frame)
                divider.show(at: x, spanning: area, order: order)
            }
        } else {
            dropZones.hide()
            splitDividers.forEach { $0.hide() }
        }
        guard showShelf, let display, !dragging else { return }
        shelf.show(on: display.visibleFrame)
        shelf.update(
            apps: apps, windows: windows, assignments: assignments, layout: layout,
            status: description, allowsPlacement: mode == .active, allowsSwitching: trusted && mode != .restoring,
            updating: applying || opening != nil || mode == .restoring, trusted: trusted
        )
    }
}
