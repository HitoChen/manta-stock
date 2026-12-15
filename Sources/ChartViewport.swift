import Foundation

/// Keep fractional bars across events. Round only when choosing what to draw.
struct ChartViewport {
    private(set) var total = 0
    private var span = 100.0
    private var offset = 0.0
    private var scrollDirection: Direction?
    private var pendingX = 0.0
    private var pendingY = 0.0
    private enum Direction { case horizontal, vertical }

    var range: Range<Int> {
        let end = total - Int(offset.rounded())
        return max(0, end - Int(span.rounded()))..<end
    }

    var distanceFromLatest: Int { total - range.upperBound }

    mutating func update(total: Int, keepingRightIndex index: Int? = nil) {
        self.total = total
        if total == 0 { reset(); return }
        span = min(span, Double(total))
        if let index { offset = Double(total - index - 1) }
        clamp()
    }

    mutating func reset() {
        span = total == 0 ? 100 : Double(min(100, total))
        latest()
    }

    mutating func latest() {
        offset = 0
        beginScroll()
    }

    /// Anchor is measured from the left of the plot. Keep that date in place.
    mutating func zoom(factor: Double, anchor: Double) {
        guard total > 0, factor.isFinite, factor > 0 else { return }
        let old = span
        span = min(Double(min(280, total)), max(25, span * factor))
        offset += (old - span) * (1 - min(1, max(0, anchor)))
        clamp()
    }

    mutating func pan(points: Double, width: Double) {
        guard width > 0, points.isFinite else { return }
        offset += points * Double(range.count) / width
        clamp()
    }

    mutating func beginScroll() {
        scrollDirection = nil
        pendingX = 0
        pendingY = 0
    }

    /// Resolve direction once per gesture, including its inertial tail.
    mutating func scroll(x: Double, y: Double, width: Double) {
        if scrollDirection == nil {
            pendingX += x
            pendingY += y
            guard max(abs(pendingX), abs(pendingY)) >= 3 else { return }
            scrollDirection = abs(pendingX) >= abs(pendingY) ? .horizontal : .vertical
            if scrollDirection == .horizontal { pan(points: pendingX, width: width) }
        } else if scrollDirection == .horizontal {
            pan(points: x, width: width)
        }
    }

    private mutating func clamp() {
        offset = min(max(0, offset), max(0, Double(total) - span))
    }
}
