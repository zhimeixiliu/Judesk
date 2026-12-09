import AppKit
import ApplicationServices

struct RunningApp: Equatable {
    let pid: pid_t
    let name: String
    let hidden: Bool
}

struct DeskWindow: Equatable {
    let id: UUID
    let app: RunningApp
    let title: String
    let frame: CGRect
    let minimized: Bool
    let onScreen: Bool
    let supportsPlacement: Bool
    let windowNumber: Int?
}

struct WindowScan {
    let apps: [RunningApp]
    let windows: [DeskWindow]
    let visibleOrder: [UUID]
    let observedApps: Set<pid_t>
}

enum WindowScanScope {
    case allWindows, managedDesktop, presentation
}

enum WindowScanResult {
    case windows(WindowScan)
    case presentation(DesktopPresentation)
}

struct WindowPlacement {
    let id: UUID
    let frame: CGRect
    var detectsMinimumWidth = false
    var shelfTop: CGFloat?
    var screenBottom: CGFloat?
    var adaptsPosition = false
}

struct LayoutFailure: Error {
    let id: UUID
    let name: String
    let restoring: Bool
    var requiredWidth: CGFloat?

    var message: String {
        restoring ? "无法收起「\(name)」的窗口" : "「\(name)」无法放入这个分区"
    }
}

final class WindowAccess {
    private struct Entry {
        let id: UUID
        let element: AXUIElement
        let pid: pid_t
    }

    private struct State {
        let frame: CGRect
        let minimized: Bool
    }

    private struct VisibleWindow {
        let id: CGWindowID
        let pid: pid_t
        let frame: CGRect
        let level: Int

        var identity: DesktopWindowIdentity {
            DesktopWindowIdentity(number: Int(id), pid: pid, frame: frame)
        }
    }

    private let queue = DispatchQueue(label: "app.judesk.window-access", qos: .userInitiated)
    private var entries: [Entry] = []
    private var originals: [UUID: (Entry, State)] = [:]

    init() {
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.25)
    }

    func scan(
        _ apps: [RunningApp], on display: CGRect, foreground: pid_t?, scope: WindowScanScope,
        completion: @escaping (WindowScanResult) -> Void
    ) {
        queue.async {
            let screen = self.onScreenWindows()
            let normal = screen.filter { $0.level == 0 }
            let fullscreen = scope != .allWindows &&
                self.hasFullscreenWindow(on: display, foreground: foreground, windows: screen)
            let result: WindowScanResult
            if fullscreen || scope == .presentation {
                result = .presentation(DesktopPresentation(fullscreen: fullscreen, windows: normal.map(\.identity)))
            } else {
                result = .windows(self.readWindows(apps, on: display, visible: normal))
            }
            DispatchQueue.main.async { completion(result) }
        }
    }

    func apply(
        _ placements: [WindowPlacement],
        suppress: [UUID],
        replacing: Bool,
        completion: @escaping (Result<Void, LayoutFailure>) -> Void
    ) {
        queue.async {
            let result = self.updateWindows(placements, suppress: suppress, replacing: replacing)
            DispatchQueue.main.async { completion(result) }
        }
    }

    func protectShelf(
        _ shelf: CGRect, on display: CGRect, maximumHeight: CGFloat, from candidates: [DeskWindow],
        duringDrag: Bool, completion: @escaping () -> Void
    ) {
        queue.async {
            defer { DispatchQueue.main.async(execute: completion) }
            let onScreen = Dictionary(uniqueKeysWithValues: self.visibleWindows().map { (Int($0.id), $0) })
            for candidate in candidates {
                guard let number = candidate.windowNumber, let current = onScreen[number],
                      current.pid == candidate.app.pid, !current.frame.intersection(shelf).isEmpty,
                      !current.frame.insetBy(dx: -2, dy: -2).contains(display),
                      let entry = self.entries.first(where: { $0.id == candidate.id }),
                      self.attribute(entry.element, "AXFullScreen") as? Bool != true,
                      let before = self.state(entry.element), !before.minimized,
                      let target = before.frame.movedBelowShelf(shelf),
                      let (position, _) = self.frameValues(target) else { continue }
                let moved = AXUIElementSetAttributeValue(entry.element, kAXPositionAttribute as CFString, position)
                guard moved == .success || moved == .cannotComplete else { continue }
                if self.originals[entry.id] == nil { self.originals[entry.id] = (entry, before) }
                guard !duringDrag else { continue }

                if self.confirm({ self.state(entry.element)?.frame.minY ?? 0 >= shelf.maxY }) { continue }
                var fitted = target
                fitted.size.height = min(target.height, maximumHeight)
                _ = self.setFrame(entry.element, fitted, allowSmaller: true, adaptPosition: true)
                if let after = self.state(entry.element), after.frame.minY < shelf.maxY,
                   after.frame.height != before.frame.height {
                    _ = self.restore(entry, to: before)
                }
            }
        }
    }

    func restore(completion: @escaping (Int) -> Void) {
        queue.async {
            let remaining = self.restoreOriginals()
            DispatchQueue.main.async { completion(remaining) }
        }
    }

    func raise(_ id: UUID, after peers: [UUID], restoresMinimized: Bool, completion: @escaping (pid_t) -> Void) {
        queue.async {
            guard let entry = self.entries.first(where: { $0.id == id }) else { return }
            self.raiseInOrder(peers)
            if restoresMinimized { _ = self.setMinimized(entry.element, false) }
            let app = AXUIElementCreateApplication(entry.pid)
            AXUIElementSetAttributeValue(app, kAXFocusedWindowAttribute as CFString, entry.element)
            AXUIElementPerformAction(entry.element, kAXRaiseAction as CFString)
            DispatchQueue.main.async { completion(entry.pid) }
        }
    }

    func raiseWindows(_ ids: [UUID]) {
        guard !ids.isEmpty else { return }
        queue.async { self.raiseInOrder(ids) }
    }

    private func raiseInOrder(_ ids: [UUID]) {
        for id in ids {
            if let window = entries.first(where: { $0.id == id }) {
                AXUIElementPerformAction(window.element, kAXRaiseAction as CFString)
            }
        }
    }

    private func hasFullscreenWindow(on display: CGRect, foreground: pid_t?, windows: [VisibleWindow]) -> Bool {
        guard let foreground else { return false }
        let foregroundWindows = windows.filter { $0.pid == foreground && $0.frame.intersects(display) }
        guard !foregroundWindows.isEmpty else { return false }
        if foregroundWindows.contains(where: { $0.frame.insetBy(dx: -2, dy: -2).contains(display) }) { return true }
        let application = AXUIElementCreateApplication(foreground)
        AXUIElementSetMessagingTimeout(application, 0.15)
        guard let raw = attribute(application, kAXFocusedWindowAttribute),
              CFGetTypeID(raw) == AXUIElementGetTypeID() else { return false }
        let focused = raw as! AXUIElement
        return attribute(focused, "AXFullScreen") as? Bool == true
    }

    private func readWindows(_ apps: [RunningApp], on display: CGRect, visible: [VisibleWindow]) -> WindowScan {
        let livePIDs = Set(apps.map(\.pid))
        var next = entries.filter { livePIDs.contains($0.pid) }
        var observed: Set<pid_t> = []
        var result: [DeskWindow] = []
        var order: [(Int, UUID)] = []

        for app in apps {
            let application = AXUIElementCreateApplication(app.pid)
            AXUIElementSetMessagingTimeout(application, 0.15)
            var rawList: CFTypeRef?
            let status = AXUIElementCopyAttributeValue(application, kAXWindowsAttribute as CFString, &rawList)
            guard status == .success || status == .noValue || status == .attributeUnsupported else { continue }
            observed.insert(app.pid)
            next.removeAll { $0.pid == app.pid }
            for element in rawList as? [AXUIElement] ?? [] {
                let previous = entries.first { $0.pid == app.pid && CFEqual($0.element, element) }
                let entry = previous ?? Entry(id: UUID(), element: element, pid: app.pid)
                next.append(entry)
                let attributes = read(element, [
                    kAXRoleAttribute, kAXSubroleAttribute, "AXFullScreen", kAXTitleAttribute,
                    kAXPositionAttribute, kAXSizeAttribute, kAXMinimizedAttribute
                ])
                guard attributes.count == 7,
                      attributes[0] as? String == kAXWindowRole,
                      attributes[1] as? String == kAXStandardWindowSubrole,
                      attributes[2] as? Bool != true,
                      let frame = frame(position: attributes[4], size: attributes[5]),
                      let minimized = attributes[6] as? Bool,
                      frame.width > 0, frame.height > 0 else { continue }

                let center = CGPoint(x: frame.midX, y: frame.midY)
                let isManaged = originals[entry.id] != nil
                guard isManaged || display.contains(center) else { continue }
                let visibleIndex = app.hidden || minimized ? nil : visible.firstIndex {
                    $0.pid == app.pid && $0.frame.matches(frame, tolerance: 5)
                }
                guard isManaged || minimized || visibleIndex != nil else { continue }

                let supportsPlacement = isSettable(element, kAXPositionAttribute)
                    && isSettable(element, kAXSizeAttribute)
                    && isSettable(element, kAXMinimizedAttribute)
                result.append(DeskWindow(
                    id: entry.id, app: app, title: attributes[3] as? String ?? "",
                    frame: frame, minimized: minimized, onScreen: visibleIndex != nil,
                    supportsPlacement: supportsPlacement, windowNumber: visibleIndex.map { Int(visible[$0].id) }
                ))
                if let visibleIndex {
                    order.append((visibleIndex, entry.id))
                }
            }
        }
        entries = next
        originals = originals.filter { id, original in
            livePIDs.contains(original.0.pid) && (!observed.contains(original.0.pid) || next.contains { $0.id == id })
        }
        return WindowScan(apps: apps, windows: result, visibleOrder: order.sorted { $0.0 < $1.0 }.map(\.1), observedApps: observed)
    }

    private func updateWindows(
        _ placements: [WindowPlacement], suppress: [UUID], replacing: Bool
    ) -> Result<Void, LayoutFailure> {
        var changed: [(Entry, State)] = []
        var changedIDs: Set<UUID> = []
        let visibleBefore = replacing && !suppress.isEmpty ? visibleWindows() : []
        var minimizing: Set<CGWindowID> = []

        func change(_ id: UUID, placement: WindowPlacement?) -> LayoutFailure? {
            let target = placement?.frame
            let minimized = placement == nil
            var requiredWidth: CGFloat?
            func failure() -> LayoutFailure {
                let name = NSRunningApplication(processIdentifier: entries.first { $0.id == id }?.pid ?? 0)?
                    .localizedName ?? "应用"
                return LayoutFailure(id: id, name: name, restoring: minimized, requiredWidth: requiredWidth)
            }

            guard let entry = entries.first(where: { $0.id == id }) else {
                return minimized ? nil : failure()
            }
            guard let before = state(entry.element),
                  attribute(entry.element, "AXFullScreen") as? Bool != true else { return failure() }
            if before.minimized == minimized && (target.map { before.frame.matchesPlacement($0, tolerance: 1) } ?? true) {
                return nil
            }

            changed.append((entry, before))
            let changedSuccessfully: Bool
            if let target {
                if replacing, before.minimized {
                    prepareFrame(entry.element, target)
                }
                guard setMinimized(entry.element, false) else { return failure() }
                if replacing, before.minimized { waitUntilPresented(entry) }
                changedSuccessfully = setFrame(
                    entry.element, target, allowSmaller: true, adaptPosition: replacing || placement?.adaptsPosition == true,
                    shelfTop: placement?.shelfTop, screenBottom: placement?.screenBottom,
                    onWidthConstraint: placement?.detectsMinimumWidth == true ? { requiredWidth = $0 } : nil
                )
            } else {
                changedSuccessfully = setMinimized(entry.element, minimized)
                if replacing, changedSuccessfully {
                    minimizing.formUnion(visibleBefore.filter {
                        $0.pid == entry.pid && $0.frame.matches(before.frame, tolerance: 5)
                    }.map(\.id))
                }
            }
            guard changedSuccessfully else { return failure() }
            changedIDs.insert(id)
            return nil
        }

        let moves = placements.map { ($0.id, Optional($0)) }
        let hides = suppress.map { ($0, WindowPlacement?.none) }
        let operations = replacing ? hides + moves : moves + hides
        for (id, placement) in operations {
            if let failure = change(id, placement: placement) {
                for (entry, before) in changed.reversed() { rollback(entry, to: before) }
                if replacing {
                    let restored = changed.compactMap { entry, before in
                        before.minimized ? nil : (entry.pid, before.frame)
                    }
                    waitForTransition(showing: restored, hiding: [])
                }
                return .failure(failure)
            }
        }

        if replacing {
            let showing = placements.compactMap { placement in
                entries.first { $0.id == placement.id }.map { entry in
                    (entry.pid, state(entry.element)?.frame ?? placement.frame)
                }
            }
            waitForTransition(showing: showing, hiding: minimizing)
        }

        for (entry, before) in changed where changedIDs.contains(entry.id) && originals[entry.id] == nil {
            originals[entry.id] = (entry, before)
        }
        return .success(())
    }

    private func waitForTransition(showing: [(pid_t, CGRect)], hiding: Set<CGWindowID>) {
        guard !showing.isEmpty || !hiding.isEmpty else { return }
        var previous: [CGRect] = []
        var stable = 0
        for _ in 0..<24 {
            let visible = visibleWindows()
            let frames = showing.compactMap { pid, target in
                visible.first { window in
                    window.pid == pid && (window.frame.matchesPlacement(target) || window.frame.fitsInsidePlacement(target))
                }?.frame
            }
            if frames.count == showing.count && !visible.contains(where: { hiding.contains($0.id) }) {
                stable = frames == previous ? stable + 1 : 1
                if stable == 3 { return }
            } else {
                stable = 0
            }
            previous = frames
            Thread.sleep(forTimeInterval: 0.025)
        }
    }

    private func waitUntilPresented(_ entry: Entry) {
        var previous: CGRect?
        var stable = 0
        for _ in 0..<20 {
            let current = state(entry.element)?.frame
            if let current, visibleWindows().contains(where: { $0.pid == entry.pid && $0.frame.matches(current, tolerance: 5) }) {
                stable = current == previous ? stable + 1 : 1
                if stable == 3 { return }
            } else {
                stable = 0
            }
            previous = current
            Thread.sleep(forTimeInterval: 0.025)
        }
    }

    private func rollback(_ entry: Entry, to before: State) {
        guard !restore(entry, to: before), originals[entry.id] == nil else { return }
        originals[entry.id] = (entry, before)
    }

    private func restoreOriginals() -> Int {
        for _ in 0..<2 where !originals.isEmpty {
            originals = originals.filter { _, original in
                NSRunningApplication(processIdentifier: original.0.pid) != nil
                    && (attribute(original.0.element, "AXFullScreen") as? Bool == true
                        || !restore(original.0, to: original.1))
            }
        }
        return originals.count
    }

    private func restore(_ entry: Entry, to original: State) -> Bool {
        let element = entry.element
        guard let current = state(element) else {
            var role: CFTypeRef?
            return AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role) == .invalidUIElement
        }
        if current.frame.matchesPlacement(original.frame) {
            return setMinimized(element, original.minimized)
        }
        let moved = setMinimized(element, false) && setFrame(element, original.frame)
        let minimized = setMinimized(element, original.minimized)
        return moved && minimized
    }

    private func visibleWindows() -> [VisibleWindow] {
        onScreenWindows().filter { $0.level == 0 }
    }

    private func onScreenWindows() -> [VisibleWindow] {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        let windows = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] ?? []
        return windows.compactMap { window in
            guard let level = window[kCGWindowLayer as String] as? Int,
                  let id = window[kCGWindowNumber as String] as? CGWindowID,
                  let pid = window[kCGWindowOwnerPID as String] as? pid_t, pid != getpid(),
                  (window[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let bounds = window[kCGWindowBounds as String] as? [String: Any],
                  let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary) else { return nil }
            return VisibleWindow(id: id, pid: pid, frame: rect, level: level)
        }
    }

    private func read(_ element: AXUIElement, _ attributes: [String]) -> [Any] {
        var values: CFArray?
        let status = AXUIElementCopyMultipleAttributeValues(element, attributes as CFArray, [], &values)
        return status == .success ? (values as? [Any] ?? []) : []
    }

    private func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    private func isSettable(_ element: AXUIElement, _ name: String) -> Bool {
        var settable = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(element, name as CFString, &settable) == .success && settable.boolValue
    }

    private func state(_ element: AXUIElement) -> State? {
        let values = read(element, [kAXPositionAttribute, kAXSizeAttribute, kAXMinimizedAttribute])
        guard values.count == 3,
              let frame = frame(position: values[0], size: values[1]),
              let minimized = values[2] as? Bool else { return nil }
        return State(frame: frame, minimized: minimized)
    }

    private func frame(position: Any, size: Any) -> CGRect? {
        let rawPosition = position as CFTypeRef
        let rawSize = size as CFTypeRef
        guard CFGetTypeID(rawPosition) == AXValueGetTypeID(),
              CFGetTypeID(rawSize) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero
        var dimensions = CGSize.zero
        guard AXValueGetValue(rawPosition as! AXValue, .cgPoint, &point),
              AXValueGetValue(rawSize as! AXValue, .cgSize, &dimensions) else { return nil }
        return CGRect(origin: point, size: dimensions)
    }

    private func setMinimized(_ element: AXUIElement, _ minimized: Bool) -> Bool {
        if attribute(element, kAXMinimizedAttribute) as? Bool == minimized { return true }
        let value = minimized ? kCFBooleanTrue! : kCFBooleanFalse!
        let status = AXUIElementSetAttributeValue(element, kAXMinimizedAttribute as CFString, value)
        return (status == .success || status == .cannotComplete) && confirm {
            self.attribute(element, kAXMinimizedAttribute) as? Bool == minimized
        }
    }

    private func setFrame(
        _ element: AXUIElement, _ target: CGRect, allowSmaller: Bool = false, adaptPosition: Bool = false,
        shelfTop: CGFloat? = nil, screenBottom: CGFloat? = nil, onWidthConstraint: ((CGFloat) -> Void)? = nil
    ) -> Bool {
        let tolerance: CGFloat = allowSmaller ? 1 : 14
        var actual = state(element)?.frame
        if actual?.matchesPlacement(target, tolerance: tolerance) == true { return true }
        guard let (position, dimensions) = frameValues(target) else { return false }
        var resized = AXError.success
        var moved = AXError.success
        for _ in 0..<2 {
            if actual?.matchesPlacementSize(target, tolerance: tolerance) != true {
                resized = AXUIElementSetAttributeValue(element, kAXSizeAttribute as CFString, dimensions)
                _ = confirm {
                    actual = self.state(element)?.frame
                    return actual?.matchesPlacementSize(target, tolerance: tolerance) == true
                }
            }
            if actual?.matchesPlacement(target, tolerance: tolerance) == true { return true }
            if allowSmaller, let actual, actual.fitsInsidePlacement(target),
               abs(actual.minX - target.minX) <= 4, abs(actual.minY - target.minY) <= 4 { return true }
            moved = AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, position)
            if confirm({
                actual = self.state(element)?.frame
                return actual?.matchesPlacement(target, tolerance: tolerance) == true
            }) { return true }
        }
        if let onWidthConstraint, resized == .success, let actual, actual.width > target.width + 1 {
            onWidthConstraint(ceil(actual.width))
            return false
        }
        if allowSmaller, let actual,
           actual.matchesPlacement(target) || actual.fitsInsidePlacement(target) { return true }
        if let screenBottom, let actual, actual.fitsColumnWithExtraHeight(in: target, screenBottom: screenBottom) {
            return true
        }
        if adaptPosition, let actual, fitPinnedWindow(element, actual: actual, into: target, shelfTop: shelfTop) {
            return true
        }
        var pid: pid_t = 0
        AXUIElementGetPid(element, &pid)
        NSLog("Judesk AX frame mismatch for pid %d: target %@, actual %@, move %d, resize %d", pid,
              NSStringFromRect(target), actual.map(NSStringFromRect) ?? "unavailable", moved.rawValue, resized.rawValue)
        return false
    }

    private func fitPinnedWindow(
        _ element: AXUIElement, actual: CGRect, into target: CGRect, shelfTop: CGFloat?
    ) -> Bool {
        let shiftX = target.minX - actual.minX
        let shiftY = target.minY - actual.minY
        var insideOrigin = actual.origin
        let requested = CGPoint(x: target.minX + shiftX, y: target.minY + shiftY)
        if abs(shiftX) <= 150, abs(shiftY) <= 150,
           let corrected = movePinnedWindow(element, to: requested, from: actual) {
            if corrected.fitsInsidePlacement(target) { return true }
            insideOrigin = corrected.origin
            if actual.minY < target.minY - 4, corrected.minY > target.minY + 4 {
                var search = PositionSearch(between: target.minY, and: requested.y)
                var previous = corrected
                for _ in 0..<5 {
                    guard let y = search.next,
                          let measured = movePinnedWindow(
                            element, to: CGPoint(x: requested.x, y: y), from: previous
                          ) else { break }
                    if measured.fitsInsidePlacement(target) { return true }
                    if measured.minY >= target.minY - 4, measured.minY < insideOrigin.y {
                        insideOrigin = measured.origin
                    }
                    search.record(request: y, actual: measured.minY, target: target.minY)
                    previous = measured
                }
            }
        }

        if let remaining = target.remainingPlacement(from: insideOrigin),
           setFrame(element, remaining, allowSmaller: true),
           state(element)?.frame.fitsInsidePlacement(target) == true {
            return true
        }
        guard let shelfTop, let current = state(element)?.frame else { return false }
        if current.fitsBehindShelf(in: target, shelfTop: shelfTop) { return true }
        prepareFrame(element, target)
        return confirm { self.state(element)?.frame.fitsBehindShelf(in: target, shelfTop: shelfTop) == true }
    }

    private func movePinnedWindow(_ element: AXUIElement, to point: CGPoint, from before: CGRect) -> CGRect? {
        var point = point
        guard let position = AXValueCreate(.cgPoint, &point) else { return nil }
        let result = AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, position)
        guard result == .success || result == .cannotComplete else { return nil }
        var latest: CGRect?
        var stable = 0
        _ = confirm {
            guard let frame = self.state(element)?.frame else { return false }
            stable = frame == latest ? stable + 1 : 1
            latest = frame
            return stable >= 3 && (!frame.matches(before, tolerance: 1) || frame.origin == point)
        }
        return latest
    }

    private func prepareFrame(_ element: AXUIElement, _ target: CGRect) {
        guard let (position, dimensions) = frameValues(target) else { return }
        AXUIElementSetAttributeValue(element, kAXSizeAttribute as CFString, dimensions)
        AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, position)
    }

    private func frameValues(_ frame: CGRect) -> (AXValue, AXValue)? {
        var point = frame.origin
        var size = frame.size
        guard let position = AXValueCreate(.cgPoint, &point),
              let dimensions = AXValueCreate(.cgSize, &size) else { return nil }
        return (position, dimensions)
    }

    private func confirm(_ condition: () -> Bool) -> Bool {
        for attempt in 0..<8 {
            if condition() { return true }
            if attempt < 7 { Thread.sleep(forTimeInterval: 0.035) }
        }
        return false
    }
}

struct PositionSearch {
    private var lower: CGFloat
    private var upper: CGFloat

    init(between lower: CGFloat, and upper: CGFloat) {
        self.lower = lower
        self.upper = upper
    }

    var next: CGFloat? { upper - lower > 2 ? ((lower + upper) / 2).rounded() : nil }

    mutating func record(request: CGFloat, actual: CGFloat, target: CGFloat) {
        if actual < target - 4 {
            lower = request
        } else {
            upper = request
        }
    }
}

extension CGRect {
    private static let placementTolerance: CGFloat = 14

    func fitsInsidePlacement(_ slot: CGRect) -> Bool {
        !isEmpty && slot.insetBy(dx: -4, dy: -4).contains(self)
    }

    func fitsBehindShelf(in slot: CGRect, shelfTop: CGFloat) -> Bool {
        minX >= slot.minX - 4 && maxX <= slot.maxX + 4
            && minY >= shelfTop - 4 && minY < slot.minY - 4
            && maxY <= slot.maxY + 4 && maxY >= slot.minY + slot.height * 0.9
    }

    func fitsColumnWithExtraHeight(in slot: CGRect, screenBottom: CGFloat) -> Bool {
        abs(minX - slot.minX) <= 4 && abs(maxX - slot.maxX) <= 4 && abs(minY - slot.minY) <= 4
            && maxY > slot.maxY + 4 && maxY <= screenBottom + 4
    }

    func remainingPlacement(from point: CGPoint) -> CGRect? {
        let origin = CGPoint(x: max(point.x, minX), y: max(point.y, minY))
        let right = maxX - origin.x
        let bottom = maxY - origin.y
        guard right > 0, bottom > 0,
              origin.x > minX || origin.y > minY else { return nil }
        return CGRect(origin: origin, size: CGSize(width: right, height: bottom))
    }

    func matchesPlacement(_ other: CGRect, tolerance: CGFloat = Self.placementTolerance) -> Bool {
        matches(other, tolerance: tolerance)
            && abs(maxX - other.maxX) <= tolerance
            && abs(maxY - other.maxY) <= tolerance
    }

    func matchesPlacementSize(_ other: CGRect, tolerance: CGFloat) -> Bool {
        abs(width - other.width) <= tolerance && abs(height - other.height) <= tolerance
    }

    func matches(_ other: CGRect, tolerance: CGFloat) -> Bool {
        abs(minX - other.minX) <= tolerance && abs(minY - other.minY) <= tolerance
            && abs(width - other.width) <= tolerance && abs(height - other.height) <= tolerance
    }
}
