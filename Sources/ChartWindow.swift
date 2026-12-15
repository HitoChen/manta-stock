import Cocoa

final class ChanChartView: NSView {
    var code: String = ""
    var stockName: String = ""
    var period: KlinePeriod = .day
    var adjusted: Bool = true
    var bars = [Bar]() {
        didSet {
            clampViewport()
            needsDisplay = true
        }
    }
    var pivots = [Pivot]() { didSet { needsDisplay = true } }
    var zoneList = [Zone]() { didSet { needsDisplay = true } }
    var signalList = [Signal]() { didSet { needsDisplay = true } }

    var showZones = true { didSet { needsDisplay = true } }
    var showLabels = true { didSet { needsDisplay = true } }
    var statusMessage: String? { didSet { needsDisplay = true } }

    // Viewport state: index of rightmost visible bar + number of visible bars
    private var visibleCount: Int = 100
    private var rightOffset: Int = 0 // 0 = latest bar on right edge
    private var hoverPoint: CGPoint?
    private var dragStartX: CGFloat?
    private var dragStartOffset: Int = 0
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

    func resetViewport() {
        visibleCount = 100
        rightOffset = 0
        clampViewport()
        needsDisplay = true
    }

    func zoom(factor: Double) {
        let next = Int((Double(visibleCount) * factor).rounded())
        visibleCount = min(max(25, next), max(25, min(280, bars.count)))
        clampViewport()
        needsDisplay = true
    }

    private func clampViewport() {
        guard !bars.isEmpty else { rightOffset = 0; return }
        let maxCount = max(25, min(280, bars.count))
        visibleCount = min(max(25, visibleCount), maxCount)
        let maxOffset = max(0, bars.count - visibleCount)
        rightOffset = min(max(0, rightOffset), maxOffset)
    }

    private var visibleRange: Range<Int> {
        guard !bars.isEmpty else { return 0..<0 }
        let end = max(1, bars.count - rightOffset)
        let start = max(0, end - visibleCount)
        return start..<end
    }

    override func mouseMoved(with event: NSEvent) {
        hoverPoint = convert(event.locationInWindow, from: nil)
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        hoverPoint = nil
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            resetViewport()
            return
        }
        dragStartX = convert(event.locationInWindow, from: nil).x
        dragStartOffset = rightOffset
    }

    override func mouseDragged(with event: NSEvent) {
        guard let startX = dragStartX, !bars.isEmpty else { return }
        let curX = convert(event.locationInWindow, from: nil).x
        let plotW = max(1, bounds.width - padLeft - padRight)
        let dx = plotW / CGFloat(max(1, visibleRange.count))
        let deltaBars = Int(((curX - startX) / max(1, dx)).rounded())
        rightOffset = dragStartOffset + deltaBars
        clampViewport()
        hoverPoint = convert(event.locationInWindow, from: nil)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        dragStartX = nil
    }

    override func scrollWheel(with event: NSEvent) {
        if abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) && abs(event.scrollingDeltaX) > 1 {
            let step = Int((event.scrollingDeltaX / 6.0).rounded())
            rightOffset += step
            clampViewport()
            needsDisplay = true
        } else if abs(event.scrollingDeltaY) > 0.5 {
            let factor = event.scrollingDeltaY > 0 ? 0.90 : 1.12
            zoom(factor: factor)
        }
    }

    private func drawPill(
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

    override func draw(_ dirtyRect: NSRect) {
        NSColor.textBackgroundColor.setFill()
        bounds.fill()

        let plot = CGRect(
            x: padLeft,
            y: padTop,
            width: max(40, bounds.width - padLeft - padRight),
            height: max(40, bounds.height - padTop - padBottom)
        )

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

            let label = String(format: "%.2f", p) as NSString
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
            ns.draw(at: CGPoint(x: drawX, y: plot.maxY + 4), withAttributes: axisAttrs)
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
                    drawPill(String(format: "ZG %.2f", z.high), at: CGPoint(x: lx, y: clipped.minY - 15), bg: NSColor.systemOrange.withAlphaComponent(0.82), fg: .white, fontSize: 8.5, clampRect: plot)
                    drawPill(String(format: "ZD %.2f", z.low), at: CGPoint(x: lx, y: clipped.maxY + 2), bg: NSColor.systemOrange.withAlphaComponent(0.82), fg: .white, fontSize: 8.5, clampRect: plot)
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
                        String(format: "%@ %.2f", tag, price),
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
        for i in 1..<pivots.count {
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
                    String(format: "%.2f", p.p),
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
                let yOff: CGFloat = item.isBuy ? 20 : -33
                let halfW = CGFloat(text.count) * 5.5 + 4
                drawPill(text, at: CGPoint(x: x - halfW, y: y + yOff), bg: bg, fg: .white, fontSize: 10.0, clampRect: plot)
            }
        }

        // 7. Crosshair & Top HUD Bar
        var hudIdx = range.upperBound - 1
        if let hp = hoverPoint, plot.contains(hp) {
            let rel = Int(((hp.x - plot.minX) / max(1, stepX)).rounded(.down))
            let clampedIdx = min(max(range.lowerBound, range.lowerBound + rel), range.upperBound - 1)
            hudIdx = clampedIdx
            let snapX = xOf(clampedIdx)

            let cross = NSBezierPath()
            cross.move(to: CGPoint(x: snapX, y: plot.minY))
            cross.line(to: CGPoint(x: snapX, y: plot.maxY))
            cross.move(to: CGPoint(x: plot.minX, y: hp.y))
            cross.line(to: CGPoint(x: plot.maxX, y: hp.y))
            cross.setLineDash([3, 3], count: 2, phase: 0)
            NSColor.secondaryLabelColor.withAlphaComponent(0.65).setStroke()
            cross.lineWidth = 0.8
            cross.stroke()

            let hoverPrice = priceOf(hp.y)
            drawPill(
                String(format: "%.2f", hoverPrice),
                at: CGPoint(x: plot.maxX + 2, y: hp.y - 8),
                bg: NSColor.controlAccentColor,
                fg: .white,
                fontSize: 9.5,
                clampRect: bounds
            )
        }

        // Top HUD line (OHLC of hovered or latest bar)
        let hb = bars[hudIdx]
        let prevClose = hudIdx > 0 ? bars[hudIdx - 1].c : hb.o
        let pct = prevClose > 0 ? (hb.c - prevClose) / prevClose * 100.0 : 0.0
        let adjText = adjusted ? "前复权" : "未复权"
        let displayTitle = stockName.isEmpty ? code.uppercased() : "\(stockName) \(code.uppercased())"
        let hudText = String(
            format: "%@ %@(%@)  %@  开:%.2f  高:%.2f  低:%.2f  收:%.2f (%+.2f%%)  · 滚轮缩放/拖拽平移",
            displayTitle, period.label, adjText, hb.date, hb.o, hb.h, hb.l, hb.c, pct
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
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 920, height: 500),
            styleMask: [.titled, .closable, .resizable, .miniaturizable, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.title = "MantaStock · 缠论悬浮窗"
        panel.isFloatingPanel = savedPinned
        panel.level = savedPinned ? .statusBar : .normal
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.minSize = NSSize(width: 680, height: 340)
        panel.isReleasedWhenClosed = false
        panel.center()
        super.init(window: panel)
        buildUI(in: panel)
        pinBtn.state = savedPinned ? .on : .off
        pinBtn.toolTip = "勾选：始终置顶不被其他窗口覆盖；取消：可被其他窗口覆盖"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func buildUI(in win: NSWindow) {
        let root = NSView()
        root.translatesAutoresizingMaskIntoConstraints = false
        win.contentView = root

        titleLabel.font = .monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
        titleLabel.lineBreakMode = .byTruncatingTail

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
            chartView.bottomAnchor.constraint(equalTo: root.bottomAnchor)
        ])
    }

    func show() {
        if isPinned {
            window?.level = .statusBar
        }
        window?.orderFrontRegardless()
    }

    func ensureOnTopIfPinned() {
        guard isPinned, window?.isVisible == true else { return }
        window?.level = .statusBar
        window?.orderFrontRegardless()
    }

    func updateHeader(_ text: String) {
        titleLabel.stringValue = text
    }

    func setStatus(_ message: String) {
        chartView.statusMessage = message
        if chartView.bars.isEmpty {
            titleLabel.stringValue = message
        }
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
            titleLabel.stringValue = String(format: "%@  %.2f (%+.2f%%)", displayName, last.c, pct)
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
        if let panel = window as? NSPanel {
            panel.isFloatingPanel = pinned
            panel.level = pinned ? .statusBar : .normal
            if pinned {
                panel.orderFrontRegardless()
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
