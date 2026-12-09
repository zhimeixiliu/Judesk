import Foundation

enum DesktopLayout: Int, CaseIterable {
    case two = 2
    case three = 3

    var names: [String] {
        switch self {
        case .two: ["左栏", "右栏"]
        case .three: ["左栏", "中栏", "右栏"]
        }
    }

    static func workArea(in visibleFrame: CGRect, below shelf: CGRect) -> CGRect? {
        let height = min(shelf.minY, visibleFrame.maxY) - visibleFrame.minY
        guard visibleFrame.width >= 320, height >= 200 else { return nil }
        return CGRect(x: visibleFrame.minX, y: visibleFrame.minY, width: visibleFrame.width, height: height)
    }

    func frames(in area: CGRect, leftRatio: CGFloat = 0.5) -> [CGRect] {
        let dividers = (1..<rawValue).map { index in
            let ratio = self == .two ? leftRatio : CGFloat(index) / CGFloat(rawValue)
            return area.minX + floor(area.width * ratio + 1e-9)
        }
        let edges = [area.minX] + dividers + [area.maxX]
        return zip(edges, edges.dropFirst()).map { left, right in
            CGRect(x: left, y: area.minY, width: right - left, height: area.height)
        }
    }

    func dropSlot(at point: CGPoint, in area: CGRect) -> Int? {
        Self.slot(at: point, in: area, frames: frames(in: area))
    }

    static func slot(at point: CGPoint, in area: CGRect, frames: [CGRect]) -> Int? {
        guard area.contains(point) else { return nil }
        return frames.firstIndex { $0.contains(point) }
    }
}

enum SplitDividerGeometry {
    static func leftWidth(
        for ratio: CGFloat, in width: CGFloat, minimumLeft: CGFloat = 0, minimumRight: CGFloat = 0
    ) -> CGFloat? {
        let minimumPane = min(160, floor(width / 2))
        let lower = max(minimumPane, ceil(minimumLeft))
        let upper = floor(width - max(minimumPane, ceil(minimumRight)))
        guard lower <= upper else { return nil }
        return min(max(floor(ratio * width + 1e-9), lower), upper)
    }
}

extension CGRect {
    func movedBelowShelf(_ shelf: CGRect) -> CGRect? {
        guard !intersection(shelf).isEmpty else { return nil }
        return offsetBy(dx: 0, dy: ceil(shelf.maxY) - minY)
    }
}

struct DisplayState: Equatable {
    struct Display: Equatable {
        let id: UInt32?
        let frame: CGRect
        let scale: CGFloat
    }

    enum LayoutAction: Equatable {
        case keep, reflow, pause
    }

    let displays: [Display]
    let workArea: CGRect?

    func action(after previous: DisplayState, layout: DesktopLayout) -> LayoutAction {
        guard workArea != nil else { return .pause }
        if displays != previous.displays {
            return layout == .two ? .pause : .reflow
        }
        return workArea == previous.workArea ? .keep : .reflow
    }
}

struct WindowChoice: Equatable {
    let id: UUID
    let app: Int32
}

struct AutomaticWindowPool {
    let fillOrder: [UUID]
    let visibleToPark: [UUID]

    init(
        layout: DesktopLayout, visible: [UUID], parked: [UUID], startupWindows: Set<UUID>?,
        replaced: Set<UUID> = [], floating: Set<UUID> = []
    ) {
        let excluded = replaced.union(floating)
        let candidates = visible.filter { !excluded.contains($0) }
        switch layout {
        case .two:
            visibleToPark = startupWindows.map { initial in candidates.filter(initial.contains) } ?? []
        case .three:
            visibleToPark = candidates
        }
        let visibleIDs = Set(visible)
        fillOrder = visibleToPark + parked.filter { !visibleIDs.contains($0) && !excluded.contains($0) }
    }
}

struct SlotAssignments: Equatable {
    private(set) var ids: [UUID?]

    init(count: Int) {
        ids = Array(repeating: nil, count: count)
    }

    mutating func resize(to count: Int) {
        ids = Array(ids.prefix(count)) + Array(repeating: nil, count: max(0, count - ids.count))
    }

    mutating func retain(_ available: Set<UUID>) {
        ids = ids.map { id in id.flatMap { available.contains($0) ? $0 : nil } }
    }

    mutating func place(_ id: UUID, into index: Int) {
        guard ids.indices.contains(index), ids[index] != id else { return }
        if let source = ids.firstIndex(of: id) {
            ids[source] = nil
        }
        ids[index] = id
    }

    func floatingWindowsFromAssignedApps(in windows: [WindowChoice]) -> Set<UUID> {
        let assigned = Set(ids.compactMap { $0 })
        let managedApps = Set(windows.lazy.filter { assigned.contains($0.id) }.map(\.app))
        return Set(windows.lazy.filter { !assigned.contains($0.id) && managedApps.contains($0.app) }.map(\.id))
    }

    mutating func fill(from candidates: [WindowChoice], preferred: [WindowChoice] = []) {
        let selected = Set(ids.compactMap { $0 })
        var apps = Set((candidates + preferred).filter { selected.contains($0.id) }.map(\.app))
        var remaining = candidates.filter { !selected.contains($0.id) }
        for index in ids.indices where ids[index] == nil {
            guard !remaining.isEmpty else { break }
            let next = remaining.remove(at: remaining.firstIndex { !apps.contains($0.app) } ?? 0)
            ids[index] = next.id
            apps.insert(next.app)
        }
    }
}

struct SlotNavigation {
    private enum Column {
        case left, middle, right

        init(slot: Int, layout: DesktopLayout) {
            self = slot == 0 ? .left : (slot == layout.rawValue - 1 ? .right : .middle)
        }

        func slot(in layout: DesktopLayout) -> Int? {
            switch self {
            case .left: 0
            case .middle: layout == .three ? 1 : nil
            case .right: layout.rawValue - 1
            }
        }
    }

    private var remembered: [UUID: Column] = [:]
    private var current = Column.left

    mutating func select(_ slot: Int, in layout: DesktopLayout) {
        current = Column(slot: slot, layout: layout)
    }

    mutating func record(_ assignments: SlotAssignments, in layout: DesktopLayout) {
        for (slot, id) in assignments.ids.enumerated() {
            if let id { remembered[id] = Column(slot: slot, layout: layout) }
        }
    }

    mutating func retain(_ available: Set<UUID>) {
        remembered = remembered.filter { available.contains($0.key) }
    }

    func destination(for id: UUID?, in layout: DesktopLayout) -> Int {
        id.flatMap { remembered[$0]?.slot(in: layout) } ?? current.slot(in: layout) ?? 0
    }
}
