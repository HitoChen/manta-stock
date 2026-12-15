import Cocoa

struct ChartLayout {
    let price, volumeHeader, volume, macdHeader, macd: CGRect
    let area: CGRect

    init(area: CGRect, showVolume: Bool, showMACD: Bool) {
        self.area = area
        let header: CGFloat = 20
        let panel = max(32, (area.height * 0.22).rounded() - header)
        let v = showVolume ? panel : 0
        let m = showMACD ? panel : 0
        func rect(_ top: CGFloat, _ height: CGFloat) -> CGRect {
            CGRect(x: area.minX, y: top, width: area.width, height: height)
        }
        price = rect(area.minY, max(40, area.height - 2 * header - v - m))
        volumeHeader = rect(price.maxY, header)
        volume = rect(volumeHeader.maxY, v)
        macdHeader = rect(volume.maxY, header)
        macd = rect(macdHeader.maxY, m)
    }

    func contains(_ p: CGPoint) -> Bool {
        price.contains(p) || volume.contains(p) || macd.contains(p)
    }
}

struct IndicatorSeries {
    let ma5, ma10: [Double?]
    let macd: [MACDPoint]

    init(_ bars: [Bar]) {
        ma5 = volumeAverage(bars, period: 5)
        ma10 = volumeAverage(bars, period: 10)
        macd = macdSeries(bars)
    }
}

extension ChanChartView {
    func drawIndicators(_ layout: ChartLayout, range: Range<Int>, selected: Int,
                        step: CGFloat, x: (Int) -> CGFloat) {
        let red = NSColor(srgbRed: 0.93, green: 0.24, blue: 0.28, alpha: 1)
        let green = NSColor(srgbRed: 0.12, green: 0.68, blue: 0.41, alpha: 1)
        let orange = NSColor.systemOrange
        let blue = NSColor.systemBlue
        let font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        let axisFont = NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .regular)
        func header(_ rect: CGRect, expanded: Bool, info: [(String, NSColor)]) {
            let band = CGRect(x: 0, y: rect.minY, width: bounds.width, height: rect.height)
            NSColor.labelColor.withAlphaComponent(0.065).setFill()
            band.fill()
            let arrow = NSBezierPath()
            for (n, p) in [(-4.0,-2.0),(0.0,2.0),(4.0,-2.0)].enumerated() {
                let point = CGPoint(x: rect.minX + 5 + (expanded ? p.0 : p.1), y: rect.midY + (expanded ? p.1 : p.0))
                if n == 0 { arrow.move(to: point) } else { arrow.line(to: point) }
            }
            NSColor.secondaryLabelColor.setStroke()
            arrow.lineWidth = 1.4
            arrow.stroke()
            var left = rect.minX + 16
            for (text, color) in info {
                let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
                let size = (text as NSString).size(withAttributes: attrs)
                (text as NSString).draw(at: CGPoint(x: left, y: (rect.midY - size.height / 2).rounded()), withAttributes: attrs)
                left += size.width + 12
            }
        }
        func grid(_ rect: CGRect, y: CGFloat, label: String, zero: Bool = false) {
            NSColor.separatorColor.withAlphaComponent(zero ? 0.85 : 0.38).setFill()
            CGRect(x: rect.minX, y: y, width: rect.width, height: 0.6).fill()
            let origin = CGPoint(x: rect.maxX + 5, y: min(rect.maxY - 12, max(rect.minY, y - 6)))
            (label as NSString).draw(at: origin, withAttributes: [.font: axisFont, .foregroundColor: NSColor.secondaryLabelColor])
        }
        func line(_ color: NSColor, y: (Int) -> CGFloat?) {
            let path = NSBezierPath()
            var connected = false
            for i in range {
                guard let value = y(i) else { connected = false; continue }
                let pt = CGPoint(x: x(i), y: value)
                if connected { path.line(to: pt) } else { path.move(to: pt) }
                connected = true
            }
            color.setStroke()
            path.lineWidth = 1.15
            path.lineJoinStyle = .round
            path.stroke()
        }
        let v = layout.volume
        let bar = bars[selected]
        let unit = code.hasPrefix("hk") ? "股" : "手"
        header(layout.volumeHeader, expanded: !v.isEmpty, info: [
            ("成交量", .labelColor),
            ("总量 " + CandleDetails.compact(bar.activity.volume, unit: unit), bar.isBullish ? red : green),
            ("MA5 " + CandleDetails.compact(indicators.ma5[selected]), orange),
            ("MA10 " + CandleDetails.compact(indicators.ma10[selected]), blue)
        ])
        if !v.isEmpty {
            var peak = 1.0
            for i in range {
                peak = max(peak, bars[i].activity.volume ?? 0, indicators.ma5[i] ?? 0, indicators.ma10[i] ?? 0)
            }
            func height(_ value: Double) -> CGFloat { (v.height - 4) * value / peak }
            grid(v, y: v.minY + 2, label: CandleDetails.compact(peak))
            if v.height > 50 { grid(v, y: v.midY, label: CandleDetails.compact(peak / 2)) }
            let w = max(1, min(14, step * 0.68))
            for i in range {
                guard let amount = bars[i].activity.volume, amount > 0 else { continue }
                let h = max(0.5, height(amount))
                (bars[i].isBullish ? red : green).setFill()
                CGRect(x: x(i) - w / 2, y: v.maxY - h, width: w, height: h).fill()
            }
            line(orange) { indicators.ma5[$0].map { v.maxY - height($0) } }
            line(blue) { indicators.ma10[$0].map { v.maxY - height($0) } }
        }

        let m = layout.macd
        let points = indicators.macd
        let point = points[selected]
        func number(_ value: Double) -> String { String(format: "%.*f", priceDigits, value) }
        header(layout.macdHeader, expanded: !m.isEmpty, info: [
            ("MACD (12,26,9)", .labelColor),
            ("MACD " + number(point.histogram), point.histogram >= 0 ? red : green),
            ("DIFF " + number(point.diff), orange), ("DEA " + number(point.dea), blue)
        ])
        guard !m.isEmpty else { return }
        var low = 0.0, high = 0.0
        for p in points[range] {
            low = min(low, p.diff, p.dea, p.histogram)
            high = max(high, p.diff, p.dea, p.histogram)
        }
        if low == high { low = -0.001; high = 0.001 }
        func y(_ value: Double) -> CGFloat { m.minY + 3 + (high - value) / (high - low) * (m.height - 6) }
        let zero = y(0)
        if zero - m.minY > 17 { grid(m, y: y(high), label: number(high)) }
        grid(m, y: zero, label: "0", zero: true)
        if m.maxY - zero > 17 { grid(m, y: y(low), label: number(low)) }
        let w = min(1.6, max(0.8, step * 0.18))
        for i in range {
            let h = points[i].histogram
            (h >= 0 ? red : green).setFill()
            CGRect(x: x(i) - w / 2, y: min(zero, y(h)), width: w, height: abs(y(h) - zero)).fill()
        }
        line(orange) { y(points[$0].diff) }
        line(blue) { y(points[$0].dea) }
        guard m.height >= 58 else { return }
        var previousLabel = CGRect.null
        for i in range where i > 0 {
            let old = points[i - 1].histogram, now = points[i].histogram
            guard (old < 0 && now >= 0) || (old > 0 && now <= 0) else { continue }
            let up = old < 0
            let origin = CGPoint(x: min(m.maxX - 30, max(m.minX + 2, x(i) - 14)),
                                 y: min(m.maxY - 17, max(m.minY + 2, y(points[i].dea) + (up ? 4 : -18))))
            let box = CGRect(origin: origin, size: CGSize(width: 30, height: 16))
            guard !previousLabel.intersects(box) else { continue }
            drawPill(up ? "金叉" : "死叉", at: origin,
                     bg: (up ? red : green).withAlphaComponent(0.80), fg: .white, fontSize: 9, clampRect: m)
            previousLabel = box
        }
    }
}
