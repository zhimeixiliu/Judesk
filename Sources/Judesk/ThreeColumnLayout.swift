import Foundation

struct ColumnRatios: Equatable {
    static let equal = ColumnRatios([1, 1, 1])!
    let weights: [Double]

    init?(_ weights: [Double]) {
        guard weights.count == 3, weights.allSatisfy({ $0.isFinite && $0 > 0 }),
              let largest = weights.max() else { return nil }
        let scaled = weights.map { $0 / largest }
        guard scaled.allSatisfy({ $0 > 0 }) else { return nil }
        self.weights = scaled
    }

    init?(text: String) {
        let parts = text.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        self.init(parts.compactMap { Double($0.trimmingCharacters(in: .whitespaces)) })
    }

    var text: String {
        if self == .equal { return "1 : 1 : 1" }
        let total = weights.reduce(0, +)
        return weights.map { String(format: "%.10g", $0 * 100 / total) }.joined(separator: " : ")
    }

    func frames(in area: CGRect) -> [CGRect] {
        let total = weights.reduce(0, +)
        let first = min(max(floor(area.width * weights[0] / total + 1e-9), 1), area.width - 2)
        let second = min(max(floor(area.width * (weights[0] + weights[1]) / total + 1e-9), first + 1), area.width - 1)
        let edges = [0, first, second, area.width]
        return zip(edges, edges.dropFirst()).map { left, right in
            CGRect(x: area.minX + left, y: area.minY, width: right - left, height: area.height)
        }
    }

    func resizingDivider(_ index: Int, to x: CGFloat, in viewport: ThreeColumnViewport,
                         minimumWidths: [CGFloat]) -> ColumnRatios {
        var widths = frames(in: viewport.area).map(\.width)
        let left = viewport.frames[index]
        let right = index + 1
        let requested = (x - left.minX).rounded()
        guard requested != left.width else { return self }

        let minimumPane = min(160, floor(viewport.area.width / 3))
        let minimumLeft = min(widths[index], max(minimumPane, ceil(minimumWidths[index])))
        let minimumRight = min(widths[right], max(minimumPane, ceil(minimumWidths[right])))
        let total = widths[index] + widths[right]
        let adjusted = min(max(requested, minimumLeft), total - minimumRight)
        guard adjusted != widths[index], max(adjusted, minimumWidths[index]) != left.width else { return self }

        widths[index] = adjusted
        widths[right] = total - adjusted
        return ColumnRatios(widths.map { Double($0) }) ?? self
    }
}

struct ThreeColumnViewport: Equatable {
    let area: CGRect
    let frames: [CGRect]
    let offset: CGFloat

    init(
        area: CGRect, ratios: ColumnRatios, minimumWidths: [CGFloat], previousOffset: CGFloat = 0,
        revealing focus: Int? = nil, alignToBase: Bool = false
    ) {
        self.area = area
        let base = ratios.frames(in: area)
        var nextX = area.minX
        let strip = zip(base, minimumWidths).map { frame, minimum in
            let column = CGRect(x: nextX, y: frame.minY, width: max(frame.width, minimum), height: frame.height)
            nextX = column.maxX
            return column
        }

        var offset = previousOffset
        if let focus {
            let target = strip[focus]
            if alignToBase {
                offset = (target.midX - base[focus].midX).rounded()
            }
            if target.width <= area.width {
                offset = min(max(offset, target.maxX - area.maxX), target.minX - area.minX)
            }
        }
        let clampedOffset = min(max(0, offset), max(0, nextX - area.maxX))
        self.offset = clampedOffset
        frames = strip.map { $0.offsetBy(dx: -clampedOffset, dy: 0) }
    }
}
