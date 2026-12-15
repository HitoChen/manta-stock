import Cocoa

final class ChanChartView: NSView {
    var code: String = ""
    var stockName: String = ""
    var period: KlinePeriod = .day
    var adjusted: Bool = true
    var bars = [Bar]() {
        didSet {
            // When inspecting history, keep the same dates through a feed refresh.
            var index: Int?
            if viewport.distanceFromLatest > 0, let right = viewport.range.last {
                let date = oldValue[right].date
                index = bars.firstIndex { $0.date >= date }
            }
            if oldValue.isEmpty != bars.isEmpty { window?.invalidateCursorRects(for: self) }
            indicators = IndicatorSeries(bars)
            details.select(bars.isEmpty ? nil : SeriesKey(code: code, period: period))
            viewport.update(total: bars.count, keepingRightIndex: index)
            viewportChanged()
        }
    }
    var pivots = [Pivot]() { didSet { needsDisplay = true } }
    var zoneList = [Zone]() { didSet { needsDisplay = true } }
    var signalList = [Signal]() { didSet { needsDisplay = true } }

    var showZones = true { didSet { needsDisplay = true } }
    var showLabels = true { didSet { needsDisplay = true } }
    var statusMessage: String? { didSet { needsDisplay = true } }

    private var viewport = ChartViewport()
    private var visibleRange: Range<Int> { viewport.range }
    private var plotWidth: CGFloat { max(1, bounds.width - padLeft - padRight) }
    private let details = ActivityLoader()
    private var hoverActivity: TradingActivity?
    private var hoverPoint: CGPoint?
    private(set) var indicators = IndicatorSeries([])
    private var showVolume = !UserDefaults.standard.bool(forKey: "MantaStock.volumeCollapsed")
    private var showMACD = !UserDefaults.standard.bool(forKey: "MantaStock.macdCollapsed")
    private var fund: Bool { code.hasPrefix("sh5") || code.hasPrefix("sz15") || code.hasPrefix("sz16") }
    var priceDigits: Int { fund || code.hasPrefix("hk") ? 3 : 2 }
    func priceLabel(_ value: Double) -> String { String(format: "%.*f", priceDigits, value) }
    private var layoutRects: ChartLayout {
        ChartLayout(area: plotRect, showVolume: showVolume, showMACD: showMACD)
    }
    private var plotRect: CGRect {
        CGRect(x: padLeft, y: padTop, width: max(40, plotWidth),
               height: max(40, bounds.height - padTop - padBottom))
    }
    private var hoverIndex: Int? {
        guard let point = hoverPoint, !visibleRange.isEmpty, layoutRects.contains(point) else { return nil }
        let fraction = (point.x - plotRect.minX) / plotRect.width
        return min(visibleRange.upperBound - 1, visibleRange.lowerBound + Int(fraction * CGFloat(visibleRange.count)))
    }

    private func updateHover() {
        if let index = hoverIndex {
            hoverActivity = details.load(bar: bars[index], recent: bars.count - index <= 140) { [weak self] in
                self?.updateHover()
            }
        } else {
            hoverActivity = nil
        }
        needsDisplay = true
    }

    private var dragX: CGFloat?
    private var pinchAnchor: Double?
    private var lastScrollTime: TimeInterval = 0
    private var ignoreMomentum = false
    var onViewportChanged: ((Range<Int>, Int) -> Void)?
    private var trackingArea: NSTrackingArea?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    private let padLeft: CGFloat = 10
    private let padRight: CGFloat = 62
    private let padTop: CGFloat = 28
    private let padBottom: CGFloat = 24

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let ta = trackingArea { removeTrackingArea(ta) }
        let ta = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(ta)
        trackingArea = ta
    }

    private func viewportChanged() {
        onViewportChanged?(visibleRange, viewport.distanceFromLatest)
        updateHover()
    }

    func resetViewport() {
        ignoreMomentum = true
        pinchAnchor = nil
        dragX = nil
        viewport.reset()
        viewportChanged()
    }

    func returnToLatest() {
        ignoreMomentum = true
        viewport.latest()
        viewportChanged()
    }

    func zoom(factor: Double, anchor: Double? = nil) {
        // Buttons keep the latest candle in view. Pinching targets the pointer.
        let defaultAnchor = viewport.distanceFromLatest == 0 ? 1.0 : 0.5
        viewport.zoom(factor: factor, anchor: anchor ?? defaultAnchor)
        viewportChanged()
    }

    private func anchor(at event: NSEvent) -> Double {
        (convert(event.locationInWindow, from: nil).x - padLeft) / plotWidth
    }

    override func magnify(with event: NSEvent) {
        ignoreMomentum = true
        if event.phase == .began || pinchAnchor == nil { pinchAnchor = anchor(at: event) }
        if event.magnification != 0 {
            zoom(factor: exp(-event.magnification), anchor: pinchAnchor)
        }
        if event.phase == .ended || event.phase == .cancelled { pinchAnchor = nil }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if hoverPoint != nil { updateHover() }
    }

    func setHoverPoint(_ point: CGPoint?) {
        hoverPoint = point
        updateHover()
    }

    override func mouseMoved(with event: NSEvent) {
        setHoverPoint(convert(event.locationInWindow, from: nil))
    }

    override func mouseEntered(with event: NSEvent) {
        mouseMoved(with: event)
    }

    override func mouseExited(with event: NSEvent) {
        setHoverPoint(nil)
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        guard !bars.isEmpty else { return }
        for rect in [layoutRects.volumeHeader, layoutRects.macdHeader] {
            addCursorRect(rect, cursor: .pointingHand)
        }
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let volume = layoutRects.volumeHeader.contains(point)
        if !bars.isEmpty && (volume || layoutRects.macdHeader.contains(point)) {
            guard event.clickCount == 1 else { return }
            if volume {
                showVolume.toggle()
                UserDefaults.standard.set(!showVolume, forKey: "MantaStock.volumeCollapsed")
            } else {
                showMACD.toggle()
                UserDefaults.standard.set(!showMACD, forKey: "MantaStock.macdCollapsed")
            }
            window?.invalidateCursorRects(for: self)
            hoverPoint = nil
            needsDisplay = true
            return
        }
        if event.clickCount == 2 {
            resetViewport()
            return
        }
        ignoreMomentum = true
        dragX = convert(event.locationInWindow, from: nil).x
    }

    override func mouseDragged(with event: NSEvent) {
        guard let dragX, !bars.isEmpty else { return }
        let point = convert(event.locationInWindow, from: nil)
        viewport.pan(points: point.x - dragX, width: plotWidth)
        self.dragX = point.x
        hoverPoint = point
        viewportChanged()
    }

    override func mouseUp(with event: NSEvent) {
        dragX = nil
    }

    override func scrollWheel(with event: NSEvent) {
        guard !bars.isEmpty, pinchAnchor == nil else { return }
        let x = event.scrollingDeltaX, y = event.scrollingDeltaY
        if event.hasPreciseScrollingDeltas || !event.phase.isEmpty || !event.momentumPhase.isEmpty {
            if !event.momentumPhase.isEmpty && ignoreMomentum { return }
            if event.momentumPhase.isEmpty {
                if event.phase == .began || event.phase == .mayBegin ||
                    (event.phase.isEmpty && event.timestamp - lastScrollTime > 0.2) {
                    viewport.beginScroll()
                }
                ignoreMomentum = false
            }
            lastScrollTime = event.timestamp
            let previous = visibleRange
            viewport.scroll(x: x, y: y, width: plotWidth)
            if visibleRange != previous { viewportChanged() }
        } else if abs(x) > abs(y) {
            viewport.pan(points: x * 12, width: plotWidth)
            viewportChanged()
        } else if y != 0 {
            zoom(factor: y > 0 ? 0.90 : 1 / 0.90, anchor: anchor(at: event))
        }
    }

    func drawPill(
        _ text: String,
        at origin: CGPoint,
        bg: NSColor,
        fg: NSColor,
        fontSize: CGFloat = 9.5,
        clampRect: CGRect
    ) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: fontSize, weight: .semibold),
            .foregroundColor: fg
        ]
        let ns = text as NSString
        let sz = ns.size(withAttributes: attrs)
        let px: CGFloat = 4, py: CGFloat = 1.5
        let w = sz.width + px * 2
        let h = sz.height + py * 2
        let x = min(max(clampRect.minX + 2, origin.x), max(clampRect.minX + 2, clampRect.maxX - w - 2))
        let y = min(max(clampRect.minY + 2, origin.y), max(clampRect.minY + 2, clampRect.maxY - h - 2))
        let rect = CGRect(x: x, y: y, width: w, height: h)
        bg.setFill()
        NSBezierPath(roundedRect: rect, xRadius: 3, yRadius: 3).fill()
        ns.draw(at: CGPoint(x: rect.minX + px, y: rect.minY + py), withAttributes: attrs)
    }

    private func drawDetails(at index: Int, crossX: CGFloat, plot: CGRect) {
        let bar = bars[index]
        let rows = CandleDetails.rows(bar: bar, previous: index > 0 ? bars[index - 1].c : nil,
                                      activity: hoverActivity, hk: code.hasPrefix("hk"), fund: fund, period: period)
        let columns = plot.height < 196 ? 2 : 1
        let perColumn = rows.count / columns
        let height = min(18, (plot.height - 10) / CGFloat(perColumn))
        let size = min(12, height - 2)
        let labelFont = NSFont.systemFont(ofSize: size, weight: .medium)
        let valueFont = NSFont.monospacedDigitSystemFont(ofSize: size, weight: .medium)
        let columnWidth: CGFloat = period.isIntraday ? 156 : (code.hasPrefix("hk") ? 146 : 136)
        let width = columnWidth * CGFloat(columns)
        let left = plot.minX + 2
        let x = crossX < left + width + 10 ? plot.maxX - width - 2 : left
        let box = CGRect(x: x, y: plot.minY + 1, width: width, height: height * CGFloat(perColumn) + 8)
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let bg = dark ? NSColor(srgbRed: 0.115, green: 0.13, blue: 0.15, alpha: 0.84)
                      : NSColor(srgbRed: 0.98, green: 0.985, blue: 0.99, alpha: 0.88)
        bg.setFill()
        NSBezierPath(roundedRect: box, xRadius: 3, yRadius: 3).fill()
        let neutral = NSColor.labelColor.withAlphaComponent(0.92)
        let up = dark ? NSColor(srgbRed: 1, green: 0.29, blue: 0.29, alpha: 1) : .systemRed
        let down = dark ? NSColor(srgbRed: 0.12, green: 0.8, blue: 0.49, alpha: 1)
                        : NSColor(srgbRed: 0.0, green: 0.51, blue: 0.28, alpha: 1)
        for (i, row) in rows.enumerated() {
            let color = row.tone == .up ? up : (row.tone == .down ? down : neutral)
            let columnX = box.minX + CGFloat(i / perColumn) * columnWidth
            let y = box.minY + 4 + CGFloat(i % perColumn) * height
            let label = row.label as NSString
            let text = row.text as NSString
            let attrs: [NSAttributedString.Key: Any] = [.font: valueFont, .foregroundColor: color]
            let sz = text.size(withAttributes: attrs)
            let textY = (y + (height - sz.height) / 2).rounded()
            label.draw(at: CGPoint(x: columnX + 6, y: textY),
                       withAttributes: [.font: labelFont, .foregroundColor: neutral])
            text.draw(at: CGPoint(x: columnX + columnWidth - 7 - sz.width, y: textY), withAttributes: attrs)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.textBackgroundColor.setFill()
        bounds.fill()

        let layout = layoutRects
        let plot = layout.price

        if bars.isEmpty {
            let msg = statusMessage ?? "切换同花顺股票，自动加载缠论 K 线…"
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 13.5, weight: .medium),
                .foregroundColor: NSColor.secondaryLabelColor
            ]
            let ns = msg as NSString
            let sz = ns.size(withAttributes: attrs)
            ns.draw(at: CGPoint(x: (bounds.width - sz.width) / 2, y: (bounds.height - sz.height) / 2), withAttributes: attrs)
            return
        }

        let range = visibleRange
        let count = range.count
        guard count > 0 else { return }

        var minP = Double.greatestFiniteMagnitude
        var maxP = -Double.greatestFiniteMagnitude
        for i in range {
            minP = min(minP, bars[i].l)
            maxP = max(maxP, bars[i].h)
        }
        let spanP = max(1e-4, maxP - minP)
        let padP = spanP * 0.08
        minP -= padP
        maxP += padP
        let totalP = maxP - minP

        let stepX = plot.width / CGFloat(count)
        func xOf(_ idx: Int) -> CGFloat {
            plot.minX + (CGFloat(idx - range.lowerBound) + 0.5) * stepX
        }
        func yOf(_ price: Double) -> CGFloat {
            plot.minY + CGFloat((maxP - price) / totalP) * plot.height
        }
        func priceOf(_ y: CGFloat) -> Double {
            maxP - Double((y - plot.minY) / plot.height) * totalP
        }

        // 1. Horizontal price grid + right-axis price labels
        let axisAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular),
            .foregroundColor: NSColor.secondaryLabelColor
        ]
        let gridSteps = 5
        for g in 0...gridSteps {
            let frac = CGFloat(g) / CGFloat(gridSteps)
            let y = plot.minY + frac * plot.height
            let p = maxP - Double(frac) * totalP

            let grid = NSBezierPath()
            grid.move(to: CGPoint(x: plot.minX, y: y))
            grid.line(to: CGPoint(x: plot.maxX, y: y))
            NSColor.separatorColor.withAlphaComponent(0.35).setStroke()
            grid.lineWidth = 0.6
            grid.stroke()

            let label = priceLabel(p) as NSString
            label.draw(at: CGPoint(x: plot.maxX + 6, y: y - 6), withAttributes: axisAttrs)
        }

        // Plot border
        NSColor.separatorColor.withAlphaComponent(0.6).setStroke()
        let border = NSBezierPath(rect: plot)
        border.lineWidth = 0.8
        border.stroke()

        // 2. Bottom date labels
        let labelCount = max(2, min(7, Int(plot.width / 115)))
        let strideIdx = max(1, count / labelCount)
        let hoverLabel: CGRect? = hoverIndex.map { i in
            let w = (bars[i].date as NSString).size(withAttributes: axisAttrs).width + 12
            let x = min(bounds.maxX - w - 2, max(2, xOf(i) - w / 2))
            return CGRect(x: x, y: layout.area.maxY + 3, width: w, height: 17)
        }
        var lastDrawnX: CGFloat = -100
        for offset in stride(from: 0, to: count, by: strideIdx) {
            let idx = range.lowerBound + offset
            let x = xOf(idx)
            guard x - lastDrawnX >= 68 else { continue }
            let dateStr = bars[idx].date
            let shortDate: String
            if period.isIntraday && dateStr.count >= 16 {
                shortDate = String(dateStr.dropFirst(5).prefix(11)) // "MM-DD HH:mm"
            } else {
                shortDate = dateStr.count >= 10 ? String(dateStr.prefix(10)) : dateStr
            }
            let ns = shortDate as NSString
            let sz = ns.size(withAttributes: axisAttrs)
            let drawX = min(max(plot.minX, x - sz.width / 2), plot.maxX - sz.width)
            if let hoverLabel, drawX < hoverLabel.maxX + 4 && drawX + sz.width > hoverLabel.minX - 4 { continue }
            ns.draw(at: CGPoint(x: drawX, y: layout.area.maxY + 4), withAttributes: axisAttrs)
            lastDrawnX = x
        }

        // 3. Draw Zones (中枢) behind candles + ZG/ZD extension lines for latest zone
        if showZones {
            for z in zoneList {
                guard z.end >= range.lowerBound && z.first < range.upperBound else { continue }
                let x0 = max(plot.minX, xOf(z.first))
                let x1 = min(plot.maxX, xOf(z.end))
                let yTop = yOf(z.high)
                let yBot = yOf(z.low)
                let rect = CGRect(x: x0, y: yTop, width: max(2, x1 - x0), height: max(2, yBot - yTop))
                let clipped = rect.intersection(plot)
                guard !clipped.isNull else { continue }

                NSColor.systemOrange.withAlphaComponent(0.14).setFill()
                NSBezierPath(rect: clipped).fill()
                NSColor.systemOrange.withAlphaComponent(0.85).setStroke()
                let zBorder = NSBezierPath(rect: clipped)
                zBorder.lineWidth = 1.0
                zBorder.stroke()

                if showLabels && clipped.width >= 30 {
                    let lx = clipped.maxX - 48
                    drawPill("ZG " + priceLabel(z.high), at: CGPoint(x: lx, y: clipped.minY - 15), bg: NSColor.systemOrange.withAlphaComponent(0.82), fg: .white, fontSize: 8.5, clampRect: plot)
                    drawPill("ZD " + priceLabel(z.low), at: CGPoint(x: lx, y: clipped.maxY + 2), bg: NSColor.systemOrange.withAlphaComponent(0.82), fg: .white, fontSize: 8.5, clampRect: plot)
                }
            }

            // Project latest zone's ZG / ZD horizontally to the right edge as real-time key levels.
            if let lastZ = zoneList.last {
                let startX = min(plot.maxX, max(plot.minX, xOf(lastZ.end)))
                for (price, tag) in [(lastZ.high, "ZG"), (lastZ.low, "ZD")] {
                    let y = yOf(price)
                    guard y >= plot.minY && y <= plot.maxY else { continue }
                    let ray = NSBezierPath()
                    ray.move(to: CGPoint(x: startX, y: y))
                    ray.line(to: CGPoint(x: plot.maxX, y: y))
                    ray.setLineDash([4, 3], count: 2, phase: 0)
                    NSColor.systemOrange.withAlphaComponent(0.65).setStroke()
                    ray.lineWidth = 1.0
                    ray.stroke()
                    drawPill(
                        tag + " " + priceLabel(price),
                        at: CGPoint(x: plot.maxX + 2, y: y - 7),
                        bg: NSColor.systemOrange.withAlphaComponent(0.85),
                        fg: .white,
                        fontSize: 8.5,
                        clampRect: bounds
                    )
                }
            }
        }

        // 4. Draw OHLC Candlesticks
        let redColor = NSColor(srgbRed: 0.90, green: 0.24, blue: 0.24, alpha: 1.0)
        let greenColor = NSColor(srgbRed: 0.14, green: 0.65, blue: 0.36, alpha: 1.0)
        let bodyW = max(1.5, min(14.0, stepX * 0.68))

        for idx in range {
            let b = bars[idx]
            let cx = xOf(idx)
            let yH = yOf(b.h)
            let yL = yOf(b.l)
            let yO = yOf(b.o)
            let yC = yOf(b.c)
            let topY = min(yO, yC)
            let botY = max(yO, yC)
            let bodyH = max(1.0, botY - topY)
            let color = b.isBullish ? redColor : greenColor

            color.setStroke()
            let wick = NSBezierPath()
            if b.isBullish && bodyW >= 3.0 && bodyH >= 2.0 {
                // Hollow red candle: upper wick + lower wick + stroked body
                wick.move(to: CGPoint(x: cx, y: yH))
                wick.line(to: CGPoint(x: cx, y: topY))
                wick.move(to: CGPoint(x: cx, y: botY))
                wick.line(to: CGPoint(x: cx, y: yL))
                wick.lineWidth = 1.0
                wick.stroke()

                let rect = CGRect(x: cx - bodyW / 2, y: topY, width: bodyW, height: bodyH)
                NSColor.textBackgroundColor.setFill()
                NSBezierPath(rect: rect).fill()
                let box = NSBezierPath(rect: rect)
                box.lineWidth = 1.1
                box.stroke()
            } else {
                wick.move(to: CGPoint(x: cx, y: yH))
                wick.line(to: CGPoint(x: cx, y: yL))
                wick.lineWidth = 1.0
                wick.stroke()

                let rect = CGRect(x: cx - bodyW / 2, y: topY, width: bodyW, height: bodyH)
                color.setFill()
                NSBezierPath(rect: rect).fill()
            }
        }

        // 5. Draw Chan Strokes (笔)
        let strokeColor = NSColor(srgbRed: 0.0, green: 0.62, blue: 0.80, alpha: 1.0)
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: plot).addClip()
        for i in pivots.indices.dropFirst() {
            let a = pivots[i - 1], b = pivots[i]
            if b.i < range.lowerBound - 1 || a.i > range.upperBound { continue }
            let line = NSBezierPath()
            line.move(to: CGPoint(x: xOf(a.i), y: yOf(a.p)))
            line.line(to: CGPoint(x: xOf(b.i), y: yOf(b.p)))
            if i == pivots.count - 1 {
                line.setLineDash([5, 3], count: 2, phase: 0)
            }
            strokeColor.setStroke()
            line.lineWidth = 1.8
            line.stroke()
        }
        NSGraphicsContext.restoreGraphicsState()

        // 6. Pivot price tags & Buy/Sell signals
        if showLabels {
            for p in pivots where range.contains(p.i) {
                let x = xOf(p.i)
                let y = yOf(p.p)
                let yOff: CGFloat = p.top ? -16 : 4
                drawPill(
                    priceLabel(p.p),
                    at: CGPoint(x: x - 18, y: y + yOff),
                    bg: NSColor.black.withAlphaComponent(0.68),
                    fg: .white,
                    fontSize: 8.5,
                    clampRect: plot
                )
            }

            // Group signals that land on the same pivot (e.g. 二买/三买) so badges never overlap.
            var grouped = [Int: (p: Double, isBuy: Bool, labels: [String])]()
            for sig in signalList where range.contains(sig.i) {
                if var existing = grouped[sig.i] {
                    if !existing.labels.contains(sig.kind.rawValue) {
                        existing.labels.append(sig.kind.rawValue)
                    }
                    grouped[sig.i] = existing
                } else {
                    grouped[sig.i] = (sig.p, sig.isBuy, [sig.kind.rawValue])
                }
            }
            let buyBg = NSColor(srgbRed: 0.85, green: 0.19, blue: 0.19, alpha: 0.94)
            let sellBg = NSColor(srgbRed: 0.11, green: 0.56, blue: 0.30, alpha: 0.94)
            for (idx, item) in grouped {
                let x = xOf(idx)
                let y = yOf(item.p)
                let text = item.labels.joined(separator: "/")
                let bg = item.isBuy ? buyBg : sellBg
                // At the plot edges put the signal on the opposite side of the price tag.
                let yOff: CGFloat = item.isBuy ? (y + 39 > plot.maxY ? -21 : 20)
                                             : (y - 35 < plot.minY ? 5 : -33)
                let halfW = CGFloat(text.count) * 5.5 + 4
                drawPill(text, at: CGPoint(x: x - halfW, y: y + yOff), bg: bg, fg: .white, fontSize: 10.0, clampRect: plot)
            }
        }

        // 7. Crosshair & Top HUD Bar
        let hudIdx = hoverIndex ?? range.upperBound - 1
        drawIndicators(layout, range: range, selected: hudIdx, step: stepX, x: xOf)
        if let hp = hoverPoint, let clampedIdx = hoverIndex {
            let snapX = xOf(clampedIdx)

            let cross = NSBezierPath()
            for rect in [plot, layout.volume, layout.macd] where !rect.isEmpty {
                cross.move(to: CGPoint(x: snapX, y: rect.minY))
                cross.line(to: CGPoint(x: snapX, y: rect.maxY))
            }
            cross.move(to: CGPoint(x: plot.minX, y: hp.y))
            cross.line(to: CGPoint(x: plot.maxX, y: hp.y))
            cross.setLineDash([3, 3], count: 2, phase: 0)
            NSColor.secondaryLabelColor.withAlphaComponent(0.65).setStroke()
            cross.lineWidth = 0.8
            cross.stroke()

            if plot.contains(hp) {
                drawPill(priceLabel(priceOf(hp.y)), at: CGPoint(x: plot.maxX + 2, y: hp.y - 8),
                         bg: NSColor.controlAccentColor, fg: .white, fontSize: 9.5, clampRect: bounds)
            }
            let date = bars[clampedIdx].date
            let dateWidth = (date as NSString).size(withAttributes: axisAttrs).width
            drawPill(date, at: CGPoint(x: snapX - dateWidth / 2 - 4, y: layout.area.maxY + 3),
                     bg: NSColor.controlAccentColor, fg: .white, fontSize: 10, clampRect: bounds)
            drawDetails(at: clampedIdx, crossX: snapX, plot: plot)
        }

        // Top HUD line (OHLC of hovered or latest bar)
        let hb = bars[hudIdx]
        let prevClose = hudIdx > 0 ? bars[hudIdx - 1].c : 0
        let changeText = prevClose > 0 ? String(format: "%+.2f%%", (hb.c - prevClose) / prevClose * 100) : "—"
        let adjText = adjusted ? "前复权" : "未复权"
        let displayTitle = stockName.isEmpty ? code.uppercased() : "\(stockName) \(code.uppercased())"
        let hudText = String(
            format: "%@ %@(%@)  %@  开:%@  高:%@  低:%@  收:%@ (%@)",
            displayTitle, period.label, adjText, hb.date, priceLabel(hb.o), priceLabel(hb.h), priceLabel(hb.l), priceLabel(hb.c), changeText
        )
        let hudAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .medium),
            .foregroundColor: NSColor.secondaryLabelColor
        ]
        (hudText as NSString).draw(at: CGPoint(x: padLeft + 2, y: 7), withAttributes: hudAttrs)
    }
}

@MainActor
final class ChartWindowController: NSWindowController {
    let chartView = ChanChartView()

    private let titleLabel = NSTextField(labelWithString: "等待同花顺股票…")
    private let periodSeg = NSSegmentedControl(labels: KlinePeriod.allCases.map(\.label), trackingMode: .selectOne, target: nil, action: nil)
    private let zoneBtn = NSButton(checkboxWithTitle: "中枢", target: nil, action: nil)
    private let labelBtn = NSButton(checkboxWithTitle: "买卖点", target: nil, action: nil)
    private let strictBtn = NSButton(checkboxWithTitle: "严格笔", target: nil, action: nil)
    private let pinBtn = NSButton(checkboxWithTitle: "置顶", target: nil, action: nil)
    private let moreBtn = NSButton(title: "⋯", target: nil, action: nil)

    private static let gestureTip = "双指捏合缩放   ·   左右滑动平移   ·   双击复位"
    private let hint = NSTextField(labelWithString: ChartWindowController.gestureTip)
    private var hintReset: Task<Void, Never>?
    private let rangeLabel = NSTextField(labelWithString: "")
    private let latestButton = NSButton(title: "回到最新", target: nil, action: nil)
    private let alertBox = NSBox()
    private let alertTagLabel = NSTextField(labelWithString: "")
    private let alertMsgLabel = NSTextField(labelWithString: "盘中预警：等待数据加载…")

    var onPeriodChanged: ((KlinePeriod) -> Void)?
    var onStrictChanged: ((Bool) -> Void)?
    var onMoreClicked: ((NSView) -> Void)?
    var onPinChanged: ((Bool) -> Void)?

    private static let alwaysOnTopKey = "MantaStock.alwaysOnTop"
    var isPinned: Bool {
        get { pinBtn.state == .on }
        set { setAlwaysOnTop(newValue, notify: false) }
    }

    init() {
        let savedPinned: Bool
        if UserDefaults.standard.object(forKey: Self.alwaysOnTopKey) != nil {
            savedPinned = UserDefaults.standard.bool(forKey: Self.alwaysOnTopKey)
        } else {
            savedPinned = true
        }
        let panel = Self.makeWindow(pinned: savedPinned, contentRect: NSRect(x: 0, y: 0, width: 960, height: 660))
        panel.center()
        super.init(window: panel)
        buildUI(in: panel)
        pinBtn.state = savedPinned ? .on : .off
        pinBtn.toolTip = "勾选：始终置顶不被其他窗口覆盖；取消：可被其他窗口覆盖"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    // A nonactivating panel keeps keyboard focus in 同花顺. A normal window
    // must participate in Mission Control and window cycling in its own Space.
    private static func makeWindow(pinned: Bool, contentRect: NSRect) -> NSWindow {
        let style: NSWindow.StyleMask = [.titled, .closable, .resizable, .miniaturizable]
        let win: NSWindow
        if pinned {
            let panel = NSPanel(contentRect: contentRect, styleMask: style.union(.nonactivatingPanel),
                                backing: .buffered, defer: false)
            panel.isFloatingPanel = true
            panel.hidesOnDeactivate = false
            panel.level = .floating
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
            win = panel
        } else {
            win = NSWindow(contentRect: contentRect, styleMask: style, backing: .buffered, defer: false)
            win.level = .normal
            win.collectionBehavior = [.managed, .participatesInCycle, .fullScreenNone, .moveToActiveSpace]
        }
        win.title = "MantaStock · 缠论悬浮窗"
        win.minSize = NSSize(width: 680, height: 420)
        win.isReleasedWhenClosed = false
        return win
    }

    private func buildUI(in win: NSWindow) {
        let root = NSView()
        root.translatesAutoresizingMaskIntoConstraints = false
        win.contentView = root

        titleLabel.font = .monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        periodSeg.selectedSegment = KlinePeriod.allCases.firstIndex(of: .day) ?? 3
        periodSeg.target = self
        periodSeg.action = #selector(periodAction)

        zoneBtn.state = .on
        zoneBtn.target = self
        zoneBtn.action = #selector(zoneAction)

        labelBtn.state = .on
        labelBtn.target = self
        labelBtn.action = #selector(labelAction)

        strictBtn.state = .off
        strictBtn.target = self
        strictBtn.action = #selector(strictAction)

        pinBtn.state = .on
        pinBtn.target = self
        pinBtn.action = #selector(pinAction)

        let zoomOutBtn = NSButton(title: "−", target: self, action: #selector(zoomOut))
        zoomOutBtn.bezelStyle = .rounded
        let zoomInBtn = NSButton(title: "+", target: self, action: #selector(zoomIn))
        zoomInBtn.bezelStyle = .rounded

        moreBtn.target = self
        moreBtn.action = #selector(moreAction)
        moreBtn.bezelStyle = .rounded
        moreBtn.toolTip = "菜单（刷新 / 权限引导 / 退出）"

        let toolbar = NSStackView(views: [
            titleLabel,
            NSView(),
            periodSeg,
            zoneBtn,
            labelBtn,
            strictBtn,
            pinBtn,
            zoomOutBtn,
            zoomInBtn,
            moreBtn
        ])
        toolbar.orientation = .horizontal
        toolbar.alignment = .centerY
        toolbar.spacing = 6
        toolbar.edgeInsets = NSEdgeInsets(top: 6, left: 10, bottom: 6, right: 10)
        toolbar.translatesAutoresizingMaskIntoConstraints = false

        let sep = NSBox()
        sep.boxType = .separator
        sep.translatesAutoresizingMaskIntoConstraints = false

        // Live real-time alert banner
        alertBox.boxType = .custom
        alertBox.borderWidth = 0
        alertBox.fillColor = NSColor.controlBackgroundColor
        alertBox.contentViewMargins = NSSize(width: 10, height: 3)
        alertBox.translatesAutoresizingMaskIntoConstraints = false

        alertTagLabel.font = .systemFont(ofSize: 11, weight: .bold)
        alertTagLabel.setContentHuggingPriority(.required, for: .horizontal)
        alertMsgLabel.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
        alertMsgLabel.lineBreakMode = .byTruncatingTail
        alertMsgLabel.textColor = .secondaryLabelColor

        let alertRow = NSStackView(views: [alertTagLabel, alertMsgLabel])
        alertRow.orientation = .horizontal
        alertRow.alignment = .centerY
        alertRow.spacing = 8
        alertRow.translatesAutoresizingMaskIntoConstraints = false
        alertBox.contentView?.addSubview(alertRow)
        if let cv = alertBox.contentView {
            NSLayoutConstraint.activate([
                alertRow.leadingAnchor.constraint(equalTo: cv.leadingAnchor),
                alertRow.trailingAnchor.constraint(equalTo: cv.trailingAnchor),
                alertRow.centerYAnchor.constraint(equalTo: cv.centerYAnchor)
            ])
        }

        let sep2 = NSBox()
        sep2.boxType = .separator
        sep2.translatesAutoresizingMaskIntoConstraints = false

        chartView.translatesAutoresizingMaskIntoConstraints = false
        chartView.onViewportChanged = { [weak self] range, distance in
            self?.updateRange(range, distance: distance)
        }
        hint.font = .systemFont(ofSize: 11)
        hint.textColor = .secondaryLabelColor
        hint.lineBreakMode = .byTruncatingTail
        hint.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        rangeLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        latestButton.bezelStyle = .rounded
        latestButton.controlSize = .small
        latestButton.target = self
        latestButton.action = #selector(returnToLatest)
        latestButton.toolTip = "保留缩放比例，回到最新一根 K 线"
        latestButton.isEnabled = false
        let footer = NSStackView(views: [hint, NSView(), rangeLabel, latestButton])
        footer.orientation = .horizontal
        footer.alignment = .centerY
        footer.spacing = 10
        footer.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(footer)

        root.addSubview(toolbar)
        root.addSubview(sep)
        root.addSubview(alertBox)
        root.addSubview(sep2)
        root.addSubview(chartView)

        NSLayoutConstraint.activate([
            toolbar.topAnchor.constraint(equalTo: root.topAnchor),
            toolbar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            toolbar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            toolbar.heightAnchor.constraint(equalToConstant: 38),

            sep.topAnchor.constraint(equalTo: toolbar.bottomAnchor),
            sep.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            sep.trailingAnchor.constraint(equalTo: root.trailingAnchor),

            alertBox.topAnchor.constraint(equalTo: sep.bottomAnchor),
            alertBox.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            alertBox.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            alertBox.heightAnchor.constraint(equalToConstant: 26),

            sep2.topAnchor.constraint(equalTo: alertBox.bottomAnchor),
            sep2.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            sep2.trailingAnchor.constraint(equalTo: root.trailingAnchor),

            chartView.topAnchor.constraint(equalTo: sep2.bottomAnchor),
            chartView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            chartView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            chartView.bottomAnchor.constraint(equalTo: footer.topAnchor),
            footer.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            footer.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -10),
            footer.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            footer.heightAnchor.constraint(equalToConstant: 30)
        ])
    }

    @objc private func returnToLatest() {
        chartView.returnToLatest()
    }

    private func updateRange(_ range: Range<Int>, distance: Int) {
        latestButton.isEnabled = distance > 0
        rangeLabel.textColor = distance == 0 ? .secondaryLabelColor : .controlAccentColor
        guard !range.isEmpty else { rangeLabel.stringValue = ""; return }
        let position = distance == 0 ? "最新" : (range.lowerBound == 0 ? "已到最早" : "距最新 \(distance) 根")
        rangeLabel.stringValue = "\(position)  ·  显示 \(range.count) 根"
    }

    func show(centerOnCurrentScreen: Bool = false) {
        guard let win = window else { return }
        if NSApp.isHidden { NSApp.unhide(nil) }
        if win.isMiniaturized { win.deminiaturize(nil) }
        let screens = NSScreen.screens
        let hasVisibleTitle = screens.contains { screen in
            let title = win.frame.divided(atDistance: 24, from: .maxYEdge).slice
            return screen.visibleFrame.intersection(title).width >= 80
        }
        if centerOnCurrentScreen || !hasVisibleTitle,
           let screen = screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main {
            let area = screen.visibleFrame
            let w = min(area.width, win.frame.width), h = min(area.height, win.frame.height)
            let frame = NSRect(x: (area.midX - w / 2).rounded(), y: (area.midY - h / 2).rounded(),
                               width: w, height: h)
            win.setFrame(frame, display: true)
            if centerOnCurrentScreen {
                hintReset?.cancel()
                hint.stringValue = "已在当前屏幕居中显示"
                hintReset = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(1.6))
                    guard !Task.isCancelled else { return }
                    self?.hint.stringValue = Self.gestureTip
                }
            }
        }
        if isPinned {
            win.orderFrontRegardless()
        } else {
            NSApp.activate()
            win.makeKeyAndOrderFront(nil)
        }
    }

    func ensureOnTopIfPinned() {
        guard !NSApp.isHidden, isPinned, window?.isVisible == true, window?.isMiniaturized == false else { return }
        window?.orderFrontRegardless()
    }

    func setStatus(_ message: String, clearChart: Bool = false) {
        if clearChart {
            chartView.bars = []
            chartView.pivots = []
            chartView.zoneList = []
            chartView.signalList = []
            window?.title = "MantaStock · 缠论悬浮窗"
        }
        guard clearChart || chartView.statusMessage != message else { return }
        chartView.statusMessage = message
        if chartView.bars.isEmpty { titleLabel.stringValue = message }
        alertBox.fillColor = NSColor.controlBackgroundColor
        alertTagLabel.stringValue = chartView.bars.isEmpty ? "跟随状态" : "保留上次行情"
        alertTagLabel.textColor = .secondaryLabelColor
        alertMsgLabel.stringValue = message
        alertMsgLabel.textColor = .labelColor
    }

    func render(
        code: String,
        name: String,
        period: KlinePeriod,
        adjusted: Bool,
        bars: [Bar],
        pivots: [Pivot],
        zones: [Zone],
        signals: [Signal],
        alert: LiveAlert?
    ) {
        let codeChanged = chartView.code != code || chartView.period != period
        chartView.code = code
        chartView.stockName = name
        chartView.period = period
        chartView.adjusted = adjusted
        chartView.statusMessage = nil
        chartView.bars = bars
        chartView.pivots = pivots
        chartView.zoneList = zones
        chartView.signalList = signals
        if codeChanged {
            chartView.resetViewport()
        }
        let displayName = name.isEmpty ? code.uppercased() : "\(name) \(code.uppercased())"
        if let last = bars.last {
            let prev = bars.count >= 2 ? bars[bars.count - 2].c : last.o
            let pct = prev > 0 ? (last.c - prev) / prev * 100.0 : 0.0
            titleLabel.stringValue = String(format: "%@  %@ (%+.2f%%)", displayName, chartView.priceLabel(last.c), pct)
        } else {
            titleLabel.stringValue = displayName
        }
        window?.title = "MantaStock · \(displayName) \(period.label)"
        updateAlertBanner(alert)
    }

    private func updateAlertBanner(_ alert: LiveAlert?) {
        guard let alert else {
            alertBox.fillColor = NSColor.controlBackgroundColor
            alertTagLabel.stringValue = "当下观察"
            alertTagLabel.textColor = .secondaryLabelColor
            alertMsgLabel.stringValue = "暂无中枢结构，可切换周期（如 30分 / 5分）查看次级别"
            alertMsgLabel.textColor = .secondaryLabelColor
            return
        }
        switch alert.tone {
        case .buy:
            alertBox.fillColor = NSColor.systemRed.withAlphaComponent(0.12)
            alertTagLabel.stringValue = "▲ \(alert.tag)"
            alertTagLabel.textColor = NSColor(srgbRed: 0.85, green: 0.19, blue: 0.19, alpha: 1.0)
            alertMsgLabel.textColor = .labelColor
        case .sell:
            alertBox.fillColor = NSColor.systemGreen.withAlphaComponent(0.12)
            alertTagLabel.stringValue = "▼ \(alert.tag)"
            alertTagLabel.textColor = NSColor(srgbRed: 0.11, green: 0.56, blue: 0.30, alpha: 1.0)
            alertMsgLabel.textColor = .labelColor
        case .neutral:
            alertBox.fillColor = NSColor.controlBackgroundColor
            alertTagLabel.stringValue = "● \(alert.tag)"
            alertTagLabel.textColor = .systemOrange
            alertMsgLabel.textColor = .secondaryLabelColor
        }
        alertMsgLabel.stringValue = alert.message
    }

    @objc private func periodAction() {
        let idx = periodSeg.selectedSegment
        guard idx >= 0 && idx < KlinePeriod.allCases.count else { return }
        onPeriodChanged?(KlinePeriod.allCases[idx])
    }

    @objc private func zoneAction() {
        chartView.showZones = (zoneBtn.state == .on)
    }

    @objc private func labelAction() {
        chartView.showLabels = (labelBtn.state == .on)
    }

    @objc private func strictAction() {
        onStrictChanged?(strictBtn.state == .on)
    }

    func setAlwaysOnTop(_ pinned: Bool, notify: Bool = true) {
        pinBtn.state = pinned ? .on : .off
        UserDefaults.standard.set(pinned, forKey: Self.alwaysOnTopKey)
        if let old = window, (old is NSPanel) != pinned {
            let visible = old.isVisible
            let minimized = old.isMiniaturized
            let next = Self.makeWindow(pinned: pinned, contentRect: old.contentRect(forFrameRect: old.frame))
            next.title = old.title
            let content = old.contentView
            old.contentView = nil
            next.contentView = content
            old.orderOut(nil)
            window = next
            old.close()
            if minimized {
                next.miniaturize(nil)
            } else if visible {
                show()
            }
        }
        if notify {
            onPinChanged?(pinned)
        }
    }

    @objc private func pinAction() {
        setAlwaysOnTop(pinBtn.state == .on, notify: true)
    }

    @objc private func moreAction() {
        onMoreClicked?(moreBtn)
    }

    @objc private func zoomIn() { chartView.zoom(factor: 0.80) }
    @objc private func zoomOut() { chartView.zoom(factor: 1.25) }
}
