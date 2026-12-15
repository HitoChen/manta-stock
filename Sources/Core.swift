import Foundation

struct Bar: Equatable {
    let date: String
    let o, c, h, l: Double
    init(date: String, o: Double, c: Double, h: Double, l: Double) {
        self.date = date
        self.o = o
        self.c = c
        self.h = h
        self.l = l
    }
    init(date: String, h: Double, l: Double) {
        let mid = (h + l) / 2
        self.init(date: date, o: mid, c: mid, h: h, l: l)
    }
    var isDoji: Bool { abs(c - o) < max(1e-6, (h - l) * 0.01) }
    var isBullish: Bool { c >= o }
}

struct Pivot: Equatable {
    let i: Int
    let p: Double
    let top: Bool
}

// Adapted from waditu/czsc d650a1f, crates/czsc-core/src/analyze/{utils,mod}.rs
// Copyright 2025 zengbin93, Apache-2.0. Local policies: five bars, extreme
// same-mark replacement, and optional strict raw span / price separation.
struct NewBar {
    let h, l: Double
    let index: Int
    let raw: ClosedRange<Int>

    // Feed rows are chronological and unique, so a range retains all source
    // bars without copying OHLC arrays during inclusion or stroke rollback.
    static func append(_ bar: Bar, at i: Int, to merged: inout [NewBar]) {
        let n = merged.count
        if n >= 2 {
            let a = merged[n - 2], b = merged[n - 1]
            let included = (b.h >= bar.h && b.l <= bar.l) || (b.h <= bar.h && b.l >= bar.l)
            if a.h != b.h && included {
                let up = a.h < b.h
                let keepIndex = up ? b.h > bar.h : b.l < bar.l
                merged[n - 1] = NewBar(
                    h: up ? max(b.h, bar.h) : min(b.h, bar.h),
                    l: up ? max(b.l, bar.l) : min(b.l, bar.l),
                    index: keepIndex ? b.index : i, raw: b.raw.lowerBound...i
                )
                return
            }
        }
        merged.append(NewBar(h: bar.h, l: bar.l, index: i, raw: i...i))
    }
}

struct FX {
    let center: Int
    let bar: NewBar
    let top: Bool
    var price: Double { top ? bar.h : bar.l }
    var pivot: Pivot { Pivot(i: bar.index, p: price, top: top) }

    func moreExtreme(than other: FX) -> Bool {
        top ? price > other.price : price < other.price
    }

    static func detect(in bars: ArraySlice<NewBar>) -> [FX] {
        guard bars.count >= 3 else { return [] }
        var result = [FX]()
        for i in (bars.startIndex + 1)..<(bars.endIndex - 1) {
            let a = bars[i - 1], b = bars[i], c = bars[i + 1]
            let top = b.h > max(a.h, c.h) && b.l > max(a.l, c.l)
            let bottom = b.h < min(a.h, c.h) && b.l < min(a.l, c.l)
            guard top || bottom else { continue }
            let fx = FX(center: i, bar: b, top: top)
            if let last = result.last, last.top == top {
                guard fx.moreExtreme(than: last) else { continue }
                result.removeLast()
            }
            result.append(fx)
        }
        return result
    }
}

struct BI {
    let start, end: FX

    static func check(from a: FX, candidates: [FX], bars: [NewBar], strict: Bool) -> BI? {
        var best: FX?
        for fx in candidates where fx.center > a.center && fx.top != a.top {
            guard fx.moreExtreme(than: a) else { continue }
            if let current = best, !fx.moreExtreme(than: current) { continue }
            best = fx
        }
        guard let b = best else { return nil }
        // check_bi counts both outer wings, and tests containment only after
        // selecting the extreme opposite fractal (first wins a tie).
        let left = a.center - 1, right = b.center + 1
        guard right - left + 1 >= 5 else { return nil }
        let high = a.top ? a.bar : b.bar
        let low = a.top ? b.bar : a.bar
        guard !(high.h > low.h && high.l < low.l),
              !(low.h > high.h && low.l < high.l) else { return nil }
        if strict {
            let span = bars[right].raw.upperBound - bars[left].raw.lowerBound + 1
            guard span >= 7, high.l > low.h else { return nil }
        }
        return BI(start: a, end: b)
    }

    func broken(by bar: NewBar) -> Bool {
        end.top ? bar.h > max(start.bar.h, end.bar.h) : bar.l < min(start.bar.l, end.bar.l)
    }
}

func pens(_ bars: [Bar], strict: Bool = false) -> [Pivot] {
    var merged = [NewBar]()
    var strokes = [BI]()
    var pending = 0
    for (i, bar) in bars.enumerated() {
        NewBar.append(bar, at: i, to: &merged)
        let firstStroke = strokes.isEmpty
        let fxs = FX.detect(in: merged[pending...])
        if var start = fxs.first {
            if firstStroke {
                for fx in fxs where fx.top == start.top {
                    if fx.moreExtreme(than: start) || fx.price == start.price { start = fx }
                }
                pending = start.center - 1
            }
            if let bi = BI.check(from: start, candidates: fxs, bars: merged, strict: strict) {
                strokes.append(bi)
                pending = bi.end.center - 1
            }
        }
        // The shared merged array retains the old stroke's prefix. Rewind to
        // its left wing and wait for the new extreme's confirming right bar.
        if !firstStroke, let last = strokes.last, last.broken(by: merged[merged.count - 1]) {
            pending = last.start.center - 1
            strokes.removeLast()
        }
    }
    guard let first = strokes.first else { return [] }
    return [first.start.pivot] + strokes.map { $0.end.pivot }
}

struct Zone: Equatable {
    var first, end: Int
    let low, high: Double    // ZD, ZG
    let dd, gg: Double       // lowest / highest point in zone
    let startPivot: Int
    let endPivot: Int
}

func zones(_ p: [Pivot]) -> [Zone] {
    var result = [Zone]()
    var i = 0
    while i + 3 < p.count {
        let a = p[i...(i + 3)].map(\.p)
        let low = max(min(a[0], a[1]), min(a[1], a[2]), min(a[2], a[3]))
        let high = min(max(a[0], a[1]), max(a[1], a[2]), max(a[2], a[3]))
        if high <= low {
            i += 1
            continue
        }
        var j = i + 3
        var dd = a.min() ?? low
        var gg = a.max() ?? high
        while j + 1 < p.count && max(p[j].p, p[j + 1].p) > low && min(p[j].p, p[j + 1].p) < high {
            j += 1
            dd = min(dd, p[j].p)
            gg = max(gg, p[j].p)
        }
        result.append(Zone(
            first: p[i].i,
            end: p[j].i,
            low: low,
            high: high,
            dd: dd,
            gg: gg,
            startPivot: i,
            endPivot: j
        ))
        i = j
    }
    return result
}

enum SignalKind: String, Equatable {
    case b1 = "一买"
    case b2 = "二买"
    case b3 = "三买"
    case s1 = "一卖"
    case s2 = "二卖"
    case s3 = "三卖"
}

struct Signal: Equatable {
    let i: Int
    let p: Double
    let kind: SignalKind
    let isBuy: Bool
}

// Standard MACD histogram (2 * (DIF - DEA)) for Chan divergence area comparison.
func macdHistogram(_ bars: [Bar]) -> [Double] {
    guard !bars.isEmpty else { return [] }
    var hist = [Double](repeating: 0, count: bars.count)
    var ema12 = bars[0].c
    var ema26 = bars[0].c
    var dea = 0.0
    let k12 = 2.0 / 13.0
    let k26 = 2.0 / 27.0
    let k9 = 2.0 / 10.0
    for i in 0..<bars.count {
        let close = bars[i].c
        ema12 = ema12 + (close - ema12) * k12
        ema26 = ema26 + (close - ema26) * k26
        let dif = ema12 - ema26
        dea = dea + (dif - dea) * k9
        hist[i] = 2.0 * (dif - dea)
    }
    return hist
}

private func strokeForce(_ bars: [Bar], _ hist: [Double], from: Pivot, to: Pivot) -> (amp: Double, macdArea: Double) {
    let amp = abs(to.p - from.p)
    guard !hist.isEmpty else { return (amp, amp) }
    let lo = max(0, min(from.i, to.i))
    let hi = min(hist.count - 1, max(from.i, to.i))
    var area = 0.0
    let wantPos = to.p >= from.p
    if lo <= hi {
        for idx in lo...hi {
            let h = hist[idx]
            if wantPos ? (h > 0) : (h < 0) {
                area += abs(h)
            }
        }
    }
    return (amp, area)
}

// Chan buy/sell signals (一买/二买/三买/一卖/二卖/三卖) derived from zones, strokes, and MACD divergence.
func signals(_ pivots: [Pivot], _ zoneList: [Zone], bars: [Bar] = []) -> [Signal] {
    guard pivots.count >= 5, !zoneList.isEmpty else { return [] }
    let hist = macdHistogram(bars)
    var out = [Signal]()
    var seen = Set<String>()

    func emit(_ p: Pivot, _ kind: SignalKind, _ isBuy: Bool) {
        let key = "\(p.i)-\(kind.rawValue)"
        if seen.insert(key).inserted {
            out.append(Signal(i: p.i, p: p.p, kind: kind, isBuy: isBuy))
        }
    }

    for z in zoneList {
        // Locate the first pivot that departs [z.low, z.high] at or right after z.endPivot.
        var departIdx: Int?
        for cand in [z.endPivot, z.endPivot + 1] where cand > 0 && cand < pivots.count {
            let pt = pivots[cand]
            if (!pt.top && pt.p < z.low) || (pt.top && pt.p > z.high) {
                departIdx = cand
                break
            }
        }
        guard let dIdx = departIdx else { continue }
        let departFrom = pivots[dIdx - 1]
        let departTo = pivots[dIdx]

        // 1. 一买 / 一卖: leaving stroke shows amplitude or MACD area divergence vs entering stroke.
        let enterFrom: Pivot?
        let enterTo: Pivot?
        if z.startPivot > 0 {
            enterFrom = pivots[z.startPivot - 1]
            enterTo = pivots[z.startPivot]
        } else if pivots.count >= 2 && (pivots[1].top == departTo.top) {
            enterFrom = pivots[0]
            enterTo = pivots[1]
        } else {
            enterFrom = nil
            enterTo = nil
        }

        if let ef = enterFrom, let et = enterTo {
            let enter = strokeForce(bars, hist, from: ef, to: et)
            let leave = strokeForce(bars, hist, from: departFrom, to: departTo)
            let ampDiverge = enter.amp > 0 && leave.amp < enter.amp * 0.92
            let macdDiverge = enter.macdArea > 0 && leave.macdArea < enter.macdArea * 0.92
            let isDivergence = !bars.isEmpty ? (macdDiverge || ampDiverge) : ampDiverge

            if isDivergence {
                if !departTo.top && departTo.p < z.low {
                    emit(departTo, .b1, true)
                    // 2. 二买: pullback after 一买 does not break below 一买 low.
                    let b2Idx = dIdx + 2
                    if b2Idx < pivots.count {
                        let b2 = pivots[b2Idx]
                        if !b2.top && b2.p > departTo.p {
                            emit(b2, .b2, true)
                        }
                    }
                } else if departTo.top && departTo.p > z.high {
                    emit(departTo, .s1, false)
                    // 2. 二卖: rebound after 一卖 does not break above 一卖 high.
                    let s2Idx = dIdx + 2
                    if s2Idx < pivots.count {
                        let s2 = pivots[s2Idx]
                        if s2.top && s2.p < departTo.p {
                            emit(s2, .s2, false)
                        }
                    }
                }
            }
        }

        // 3. 三买 / 三卖: pullback after leaving zone does not re-enter [ZD, ZG].
        let pullbackIdx = dIdx + 1
        if pullbackIdx < pivots.count {
            let pb = pivots[pullbackIdx]
            if departTo.top && departTo.p > z.high && !pb.top && pb.p > z.high {
                emit(pb, .b3, true)
            } else if !departTo.top && departTo.p < z.low && pb.top && pb.p < z.low {
                emit(pb, .s3, false)
            }
        }
    }
    return out.sorted { $0.i < $1.i }
}

enum LiveAlertTone: Equatable {
    case buy
    case sell
    case neutral
}

struct LiveAlert: Equatable {
    let tone: LiveAlertTone
    let tag: String
    let message: String
}

/// Real-time (non-lagging) intraday alert based on the current bar, unconfirmed dashed stroke,
/// and latest zone's ZG/ZD key levels.
func liveAlert(bars: [Bar], pivots: [Pivot], zones zoneList: [Zone], signals signalList: [Signal]) -> LiveAlert? {
    guard let lastBar = bars.last, pivots.count >= 2 else { return nil }
    let price = lastBar.c
    let lastPivot = pivots[pivots.count - 1]
    let prevPivot = pivots[pivots.count - 2]
    let hist = macdHistogram(bars)

    if let z = zoneList.last {
        let zg = z.high
        let zd = z.low
        let band = max(zg - zd, price * 0.01)

        // 1. 潜在三买: recent peak broke above ZG and current price pulls back near ZG without breaking it.
        if lastPivot.top && lastPivot.p > zg && price <= lastPivot.p {
            if price >= zg * 0.992 && (price <= zg * 1.035 || lastBar.l <= zg + band * 0.25) {
                return LiveAlert(
                    tone: .buy,
                    tag: "潜在三买",
                    message: String(format: "现价 %.2f 回踩中枢上沿 ZG(%.2f) 附近，守住不破可观察次级别止跌", price, zg)
                )
            }
        }

        // 2. 潜在三卖: recent trough broke below ZD and current price rebounds near ZD without reclaiming it.
        if !lastPivot.top && lastPivot.p < zd && price >= lastPivot.p {
            if price <= zd * 1.008 && (price >= zd * 0.965 || lastBar.h >= zd - band * 0.25) {
                return LiveAlert(
                    tone: .sell,
                    tag: "潜在三卖",
                    message: String(format: "现价 %.2f 反抽中枢下沿 ZD(%.2f) 附近，遇阻回落需警惕", price, zd)
                )
            }
        }

        // 3. 潜在一买 / 一卖: live unconfirmed departure below ZD or above ZG showing real-time divergence.
        let enterFrom: Pivot?
        let enterTo: Pivot?
        if z.startPivot > 0 {
            enterFrom = pivots[z.startPivot - 1]
            enterTo = pivots[z.startPivot]
        } else if pivots.count >= 2 {
            enterFrom = pivots[0]
            enterTo = pivots[1]
        } else {
            enterFrom = nil
            enterTo = nil
        }

        if let ef = enterFrom, let et = enterTo {
            let enter = strokeForce(bars, hist, from: ef, to: et)
            let liveFrom = lastPivot.i >= bars.count - 3 ? prevPivot : lastPivot
            let liveTo = Pivot(i: bars.count - 1, p: price, top: price >= liveFrom.p)
            let leave = strokeForce(bars, hist, from: liveFrom, to: liveTo)
            let diverge = (enter.macdArea > 0 && leave.macdArea < enter.macdArea * 0.90) ||
                          (enter.amp > 0 && leave.amp < enter.amp * 0.90)

            if price < zd && !liveTo.top && !et.top && diverge {
                return LiveAlert(
                    tone: .buy,
                    tag: "潜在一买",
                    message: String(format: "现价 %.2f 跌破 ZD(%.2f) 且实时力度背驰（未确认，建议切 5分/30分 区间套观察）", price, zd)
                )
            }
            if price > zg && liveTo.top && et.top && diverge {
                return LiveAlert(
                    tone: .sell,
                    tag: "潜在一卖",
                    message: String(format: "现价 %.2f 突破 ZG(%.2f) 且实时力度背驰（未确认，建议切 5分/30分 观察高点压力）", price, zg)
                )
            }
        }
    }

    // 4. 潜在二买 / 二卖: after a recent 一买/一卖, current price pulls back / rebounds near the critical extreme.
    if let recentSig = signalList.last, bars.count - 1 - recentSig.i <= 45 {
        if recentSig.kind == .b1 && price > recentSig.p && price <= recentSig.p * 1.08 && lastPivot.top {
            return LiveAlert(
                tone: .buy,
                tag: "潜在二买",
                message: String(format: "现价 %.2f 回踩未破一买低点(%.2f)，观察次级别底分型", price, recentSig.p)
            )
        }
        if recentSig.kind == .s1 && price < recentSig.p && price >= recentSig.p * 0.92 && !lastPivot.top {
            return LiveAlert(
                tone: .sell,
                tag: "潜在二卖",
                message: String(format: "现价 %.2f 反抽未破一卖高点(%.2f)，注意减仓风险", price, recentSig.p)
            )
        }
    }

    // 5. Fallback neutral key-level status relative to latest zone ZG/ZD.
    if let z = zoneList.last {
        if price > z.high {
            return LiveAlert(
                tone: .neutral,
                tag: "中枢上方",
                message: String(format: "现价 %.2f 位于最新中枢上方 · 关键支撑 ZG %.2f / 下沿 ZD %.2f", price, z.high, z.low)
            )
        } else if price < z.low {
            return LiveAlert(
                tone: .neutral,
                tag: "中枢下方",
                message: String(format: "现价 %.2f 位于最新中枢下方 · 关键压力 ZD %.2f / 上沿 ZG %.2f", price, z.low, z.high)
            )
        } else {
            return LiveAlert(
                tone: .neutral,
                tag: "中枢震荡",
                message: String(format: "现价 %.2f 处于中枢区间内 · 下沿 ZD %.2f ~ 上沿 ZG %.2f", price, z.low, z.high)
            )
        }
    }

    return nil
}

enum CandleColor: Int, Equatable {
    case unknown = 0
    case red = 1
    case green = 2
}

struct Sample: Equatable {
    let x: Double
    let top: Double
    let bottom: Double
    let y: Double
    let color: CandleColor
    let slot: Int

    init(x: Double, top: Double, bottom: Double, color: CandleColor = .unknown, slot: Int = 0) {
        self.x = x
        self.top = top
        self.bottom = bottom
        self.y = (top + bottom) / 2
        self.color = color
        self.slot = slot
    }

    init(x: Double, y: Double, color: CandleColor = .unknown, slot: Int = 0) {
        self.init(x: x, top: y, bottom: y, color: color, slot: slot)
    }
}

struct CandleDiagnostics: Equatable {
    let cols: Int
    let groups: Int
    let maxGroupWidth: Int
    let centers: Int
    let matched: Int
    let dx: Double
}

struct Fit: Equatable {
    let start, dx, base, scale, score: Double
    let colorMatch: Double
    let matchedStartIndex: Int
    let matchedCount: Int
    func x(_ index: Int) -> Double { start + Double(index) * dx }
    func y(_ price: Double) -> Double { base - scale * price }
}

struct AlignDiagnostics: Equatable {
    let bestR: Double
    let secondR: Double
    let bestColor: Double
    let slotSpan: Int
    let barsCount: Int
    let candidates: Int
}

// Match grid-aligned candle centers & high/low bounds to historical bars.
// Screen y grows downwards. Tolerates missing candles via Sample.slot. Rejects ambiguous shifts.
func align(_ samples: [Sample], _ bars: [Bar]) -> Fit? {
    alignWithDiagnostics(samples, bars).fit
}

func alignWithDiagnostics(_ samples: [Sample], _ bars: [Bar]) -> (fit: Fit?, diag: AlignDiagnostics) {
    let primary = alignSubset(samples, bars)
    if primary.fit != nil || samples.count <= 45 {
        return primary
    }
    // Fallback: try the rightmost 45 matched candles in case older left-side bars had noise or drift.
    let tail = Array(samples.suffix(45))
    let secondary = alignSubset(tail, bars)
    if secondary.fit != nil {
        return secondary
    }
    return secondary.diag.bestR > primary.diag.bestR ? secondary : primary
}

private func alignSubset(_ samples: [Sample], _ bars: [Bar]) -> (fit: Fit?, diag: AlignDiagnostics) {
    let n = samples.count
    let empty = AlignDiagnostics(bestR: 0, secondR: 0, bestColor: 0, slotSpan: 0, barsCount: bars.count, candidates: 0)
    guard n >= 20 else { return (nil, empty) }
    let baseSlot = samples[0].slot
    let lastSlot = samples[n - 1].slot
    let slotSpan = lastSlot - baseSlot
    guard slotSpan >= n - 1, slotSpan < bars.count else {
        return (nil, AlignDiagnostics(bestR: 0, secondR: 0, bestColor: 0, slotSpan: slotSpan, barsCount: bars.count, candidates: 0))
    }
    let dx = (samples[n - 1].x - samples[0].x) / Double(slotSpan)
    guard dx >= 4 else { return (nil, empty) }

    let ys = samples.map(\.y)
    let my = ys.reduce(0, +) / Double(n)
    let yy = ys.reduce(0) { $0 + ($1 - my) * ($1 - my) }
    guard yy > Double(n) * 100 else { return (nil, empty) }

    // Check if samples have meaningful vertical span (top < bottom) for high/low regression.
    let hasSpan = samples.filter { $0.bottom - $0.top >= 2 }.count >= n / 2
    var myHL = 0.0
    var yyHL = 0.0
    if hasSpan {
        let sumHL = samples.reduce(0.0) { $0 + $1.top + $1.bottom }
        myHL = sumHL / Double(2 * n)
        yyHL = samples.reduce(0.0) { acc, s in
            let dt = s.top - myHL
            let db = s.bottom - myHL
            return acc + dt * dt + db * db
        }
    }

    // Check if bars carry real OHLC color info and samples carry color info.
    let nonDojiBars = bars.filter { !$0.isDoji }.count
    let coloredSamples = samples.filter { $0.color != .unknown }.count
    let useColor = nonDojiBars >= bars.count / 2 && coloredSamples >= n / 2

    let relSlots = samples.map { $0.slot - baseSlot }
    var fits = [Fit]()
    var maxRawR = 0.0
    var maxRawColor = 0.0
    for k in 0..<(bars.count - slotSpan) {
        // 1. Midpoint correlation
        var sum = 0.0, sq = 0.0, cov = 0.0
        for j in 0..<n {
            let b = bars[k + relSlots[j]]
            let v = (b.h + b.l) / 2
            sum += v
            sq += v * v
            cov += v * (my - ys[j])
        }
        let xx = sq - sum * sum / Double(n)
        guard xx > 0, cov > 0 else { continue }
        let rMid = cov / sqrt(xx * yy)
        if rMid > maxRawR { maxRawR = rMid }
        guard rMid > 0.88 else { continue }

        var chosenR = rMid
        var chosenScale = cov / xx
        var chosenBase = my + chosenScale * sum / Double(n)

        // 2. High/Low joint regression when vertical spans are available
        if hasSpan && yyHL > Double(2 * n) * 50 {
            var sumHL = 0.0, sqHL = 0.0, covHL = 0.0
            for j in 0..<n {
                let b = bars[k + relSlots[j]]
                let s = samples[j]
                sumHL += b.h + b.l
                sqHL += b.h * b.h + b.l * b.l
                covHL += b.h * (myHL - s.top) + b.l * (myHL - s.bottom)
            }
            let xxHL = sqHL - sumHL * sumHL / Double(2 * n)
            if xxHL > 0 && covHL > 0 {
                let rHL = covHL / sqrt(xxHL * yyHL)
                if rHL >= rMid - 0.004 && rHL > 0.90 {
                    chosenR = max(rMid, rHL)
                    chosenScale = covHL / xxHL
                    chosenBase = myHL + chosenScale * sumHL / Double(2 * n)
                }
            }
        }

        // 3. Color consistency check when real OHLC data is present
        var colorRate = 1.0
        if useColor {
            var matches = 0
            var total = 0
            for j in 0..<n {
                let b = bars[k + relSlots[j]]
                let s = samples[j]
                if b.isDoji || s.color == .unknown { continue }
                total += 1
                if (b.isBullish && s.color == .red) || (!b.isBullish && s.color == .green) {
                    matches += 1
                }
            }
            if total >= 10 {
                colorRate = Double(matches) / Double(total)
                if chosenR >= maxRawR - 0.01 { maxRawColor = max(maxRawColor, colorRate) }
                if colorRate < 0.60 { continue }
            }
        }

        if chosenR > 0.90 {
            let combinedScore = useColor ? (chosenR * 0.985 + colorRate * 0.015) : chosenR
            fits.append(Fit(
                start: samples[0].x - Double(k) * dx,
                dx: dx,
                base: chosenBase,
                scale: chosenScale,
                score: min(1.0, combinedScore),
                colorMatch: colorRate,
                matchedStartIndex: k,
                matchedCount: n
            ))
        }
    }

    fits.sort { $0.score > $1.score }
    let bestScore = fits.first?.score ?? maxRawR
    let secondScore = fits.count > 1 ? fits[1].score : 0
    let bestCol = fits.first?.colorMatch ?? maxRawColor
    let diag = AlignDiagnostics(
        bestR: bestScore,
        secondR: secondScore,
        bestColor: bestCol,
        slotSpan: slotSpan,
        barsCount: bars.count,
        candidates: fits.count
    )

    guard let best = fits.first else { return (nil, diag) }
    let margin = fits.count == 1 ? 1.0 : (best.score - fits[1].score)
    let strictPass = best.score > 0.985 && margin > 0.003
    let colorPass = useColor && n >= 25 && best.score > 0.950 && best.colorMatch >= 0.72 && margin > 0.012
    guard strictPass || colorPass else {
        return (nil, diag)
    }
    return (best, diag)
}

private struct ColSample {
    let x: Double
    let top: Double
    let bottom: Double
    let color: CandleColor
    let count: Int
}

func candles(_ pixels: [UInt8], _ w: Int, _ h: Int) -> [Sample] {
    candlesWithDiagnostics(pixels, w, h).samples
}

func candlesWithDiagnostics(_ pixels: [UInt8], _ w: Int, _ h: Int) -> (samples: [Sample], diag: CandleDiagnostics) {
    let emptyDiag = CandleDiagnostics(cols: 0, groups: 0, maxGroupWidth: 0, centers: 0, matched: 0, dx: 0)
    guard w > 60, h > 60 else { return ([], emptyDiag) }
    var cols = [ColSample]()
    cols.reserveCapacity(w / 2)

    let minSingleRun = h >= 500 ? 7 : 5
    let hollowGap = max(12, h / 7)

    for x in 1..<(w - 1) {
        var redRuns = [(Int, Int)]()
        var greenRuns = [(Int, Int)]()
        var curColor = 0
        var runStart = 0
        var runEnd = -10

        func flushRun() {
            if curColor == 1 {
                redRuns.append((runStart, runEnd))
            } else if curColor == 2 {
                greenRuns.append((runStart, runEnd))
            }
        }

        for y in 1..<(h - 1) {
            let i = (y * w + x) * 4
            let r = Int(pixels[i]), g = Int(pixels[i + 1]), b = Int(pixels[i + 2])
            let c: Int
            if r > 140 && r > g + 55 && r > b + 45 && abs(g - b) < 42 {
                c = 1
            } else if g > 95 && g > r + 40 && g > b + 15 {
                c = 2
            } else {
                c = 0
            }
            if c == 0 { continue }
            if c == curColor && y - runEnd <= 2 {
                runEnd = y
            } else {
                flushRun()
                curColor = c
                runStart = y
                runEnd = y
            }
        }
        flushRun()

        func bestClusterInfo(_ runs: [(Int, Int)]) -> (top: Int, bottom: Int, count: Int, runCount: Int)? {
            guard !runs.isEmpty else { return nil }
            var clusters = [[(Int, Int)]]()
            for run in runs {
                let runLen = run.1 - run.0 + 1
                if var lastCluster = clusters.last, let prev = lastCluster.last {
                    let prevLen = prev.1 - prev.0 + 1
                    let gap = run.0 - prev.1
                    let allowedGap = (prevLen <= 4 && runLen <= 4) ? hollowGap : 6
                    if gap <= allowedGap {
                        lastCluster.append(run)
                        clusters[clusters.count - 1] = lastCluster
                        continue
                    }
                }
                clusters.append([run])
            }
            // Reject single thin horizontal line runs (e.g. MA/BOLL lines crossing empty gaps),
            // while keeping tall solid candles/wicks (>= minSingleRun) and multi-run hollow candles.
            let validClusters = clusters.filter { c in
                let span = c.last!.1 - c.first!.0 + 1
                if c.count >= 2 && span >= minSingleRun { return true }
                return span >= minSingleRun
            }
            guard let best = validClusters.max(by: { a, b in
                let countA = a.reduce(0) { $0 + ($1.1 - $1.0 + 1) }
                let countB = b.reduce(0) { $0 + ($1.1 - $1.0 + 1) }
                if countA != countB { return countA < countB }
                return (a.last!.1 - a.first!.0) < (b.last!.1 - b.first!.0)
            }) else { return nil }
            let count = best.reduce(0) { $0 + ($1.1 - $1.0 + 1) }
            return (best.first!.0, best.last!.1, count, best.count)
        }

        let redInfo = bestClusterInfo(redRuns)
        let greenInfo = bestClusterInfo(greenRuns)

        let chosen: (color: CandleColor, top: Int, bottom: Int, count: Int)?
        switch (redInfo, greenInfo) {
        case let (r?, g?):
            let rSpan = r.bottom - r.top
            let gSpan = g.bottom - g.top
            if rSpan > gSpan * 2 && g.count <= minSingleRun + 2 {
                chosen = (.red, r.top, r.bottom, r.count)
            } else if gSpan > rSpan * 2 && r.count <= minSingleRun + 2 {
                chosen = (.green, g.top, g.bottom, g.count)
            } else if r.count >= g.count {
                chosen = (.red, r.top, r.bottom, r.count)
            } else {
                chosen = (.green, g.top, g.bottom, g.count)
            }
        case let (r?, nil):
            chosen = (.red, r.top, r.bottom, r.count)
        case let (nil, g?):
            chosen = (.green, g.top, g.bottom, g.count)
        case (nil, nil):
            chosen = nil
        }

        if let ch = chosen, ch.count >= 2 && (ch.bottom - ch.top) >= 2 {
            cols.append(ColSample(
                x: Double(x),
                top: Double(ch.top),
                bottom: Double(ch.bottom),
                color: ch.color,
                count: ch.count
            ))
        }
    }

    // Group horizontally adjacent same-color columns into individual candles.
    var rawGroups = [[ColSample]]()
    for v in cols {
        if let prev = rawGroups.last?.last, v.x == prev.x + 1, v.color == prev.color {
            rawGroups[rawGroups.count - 1].append(v)
        } else {
            rawGroups.append([v])
        }
    }
    let maxRawW = rawGroups.map(\.count).max() ?? 0

    // If a sloped/thick colored MA line still bridged candles into a wide strip (>28px),
    // drop thinner bridge columns relative to the strip's peak height.
    var groups = [[ColSample]]()
    for g in rawGroups {
        if g.count <= 28 {
            groups.append(g)
        } else {
            let maxCount = g.map(\.count).max() ?? 1
            let cut = max(minSingleRun, maxCount / 4)
            var sub = [ColSample]()
            for col in g {
                let isBridge = (col.bottom - col.top) <= Double(cut) && col.count <= cut
                if isBridge {
                    if !sub.isEmpty { groups.append(sub); sub.removeAll(keepingCapacity: true) }
                } else {
                    if let prev = sub.last, col.x > prev.x + 1 {
                        groups.append(sub); sub.removeAll(keepingCapacity: true)
                    }
                    sub.append(col)
                }
            }
            if !sub.isEmpty { groups.append(sub) }
        }
    }

    let centers: [Sample] = groups.compactMap { g in
        guard let first = g.first, let last = g.last, g.count <= 45 else { return nil }
        let cx = (first.x + last.x) / 2.0
        let top = g.map(\.top).min() ?? first.top
        let bottom = g.map(\.bottom).max() ?? first.bottom
        var redVotes = 0, greenVotes = 0
        for col in g {
            if col.color == .red { redVotes += col.count }
            else if col.color == .green { greenVotes += col.count }
        }
        let color: CandleColor = redVotes == greenVotes ? .unknown : (redVotes > greenVotes ? .red : .green)
        return Sample(x: cx, top: top, bottom: bottom, color: color)
    }

    guard centers.count >= 3 else {
        let d = CandleDiagnostics(cols: cols.count, groups: groups.count, maxGroupWidth: maxRawW, centers: centers.count, matched: centers.count, dx: 0)
        return (centers, d)
    }

    // Find dominant horizontal candle spacing dx from adjacent center deltas.
    var deltas = [Double]()
    deltas.reserveCapacity(centers.count)
    for i in 1..<centers.count {
        let d = centers[i].x - centers[i - 1].x
        if d >= 4.0 && d <= 80.0 {
            deltas.append(d)
        }
    }
    guard !deltas.isEmpty else {
        let d = CandleDiagnostics(cols: cols.count, groups: groups.count, maxGroupWidth: maxRawW, centers: centers.count, matched: 0, dx: 0)
        return ([], d)
    }

    let sortedDeltas = deltas.sorted()
    var bestDx = sortedDeltas[sortedDeltas.count / 2]
    var bestSupport = 0
    for d in sortedDeltas {
        let tol = max(1.1, d * 0.08)
        var sum = 0.0
        var cnt = 0
        for other in sortedDeltas where abs(other - d) <= tol {
            sum += other
            cnt += 1
        }
        if cnt > bestSupport {
            bestSupport = cnt
            bestDx = sum / Double(cnt)
        }
    }

    // Snap centers to integer grid slots using 3-pass least-squares (x0, dx) refinement
    // so fractional pixel pitch (e.g. 7.37px) never drifts by 1 bar over 100+ candles.
    func linearFitGrid(_ pts: [(slot: Int, x: Double)]) -> (x0: Double, dx: Double)? {
        guard pts.count >= 3 else { return nil }
        let n = Double(pts.count)
        let ms = pts.reduce(0.0) { $0 + Double($1.slot) } / n
        let mx = pts.reduce(0.0) { $0 + $1.x } / n
        var sss = 0.0, ssx = 0.0
        for p in pts {
            let ds = Double(p.slot) - ms
            sss += ds * ds
            ssx += ds * (p.x - mx)
        }
        guard sss > 0 else { return nil }
        let dx = ssx / sss
        guard dx >= 4.0 && dx <= 85.0 else { return nil }
        let x0 = mx - dx * ms
        return (x0, dx)
    }

    var bestGrid = [Sample]()
    var finalDx = bestDx
    let stepAnchor = max(1, centers.count / 20)
    for aIdx in stride(from: 0, to: centers.count, by: stepAnchor) {
        var x0 = centers[aIdx].x
        var dx = bestDx

        // 3 progressive passes: local -> medium -> full width
        let radii: [Double] = [dx * 16.0, dx * 45.0, Double(w)]
        var slotMap = [Int: (sample: Sample, err: Double)]()
        for radius in radii {
            let tol = max(1.6, dx * 0.16)
            slotMap.removeAll(keepingCapacity: true)
            for c in centers where abs(c.x - x0) <= radius {
                let exactSlot = (c.x - x0) / dx
                let slot = Int(exactSlot.rounded())
                let err = abs(c.x - (x0 + Double(slot) * dx))
                if err <= tol {
                    if let existing = slotMap[slot], existing.err <= err { continue }
                    slotMap[slot] = (c, err)
                }
            }
            let fitPts = slotMap.map { (slot: $0.key, x: $0.value.sample.x) }
            if let refined = linearFitGrid(fitPts) {
                x0 = refined.x0
                dx = refined.dx
            }
        }

        let ordered = slotMap.keys.sorted()
        guard ordered.count > bestGrid.count else { continue }

        // Keep longest contiguous cluster allowing internal gaps up to 6 missing bars.
        var cur = [Sample]()
        var prevSlot = Int.min
        for slot in ordered {
            if prevSlot != Int.min && slot - prevSlot > 6 {
                if cur.count > bestGrid.count {
                    bestGrid = cur
                    finalDx = dx
                }
                cur.removeAll(keepingCapacity: true)
            }
            let s = slotMap[slot]!.sample
            cur.append(Sample(x: s.x, top: s.top, bottom: s.bottom, color: s.color, slot: slot))
            prevSlot = slot
        }
        if cur.count > bestGrid.count {
            bestGrid = cur
            finalDx = dx
        }
    }

    // Normalize slots to start at 0
    if let firstSlot = bestGrid.first?.slot, firstSlot != 0 {
        bestGrid = bestGrid.map { Sample(x: $0.x, top: $0.top, bottom: $0.bottom, color: $0.color, slot: $0.slot - firstSlot) }
    }

    let diag = CandleDiagnostics(
        cols: cols.count,
        groups: groups.count,
        maxGroupWidth: maxRawW,
        centers: centers.count,
        matched: bestGrid.count,
        dx: finalDx
    )
    return (bestGrid, diag)
}
