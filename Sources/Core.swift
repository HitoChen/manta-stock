import Foundation

struct Bar: Equatable {
    let date: String
    let o, c, h, l: Double
    var activity = TradingActivity()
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

struct MACDPoint {
    let diff: Double
    let dea: Double
    var histogram: Double { 2 * (diff - dea) }
}

func macdSeries(_ bars: [Bar]) -> [MACDPoint] {
    guard !bars.isEmpty else { return [] }
    var points = [MACDPoint]()
    points.reserveCapacity(bars.count)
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
        points.append(MACDPoint(diff: dif, dea: dea))
    }
    return points
}

// Chart and divergence analysis share the same EMA seed and parameters.
func macdHistogram(_ bars: [Bar]) -> [Double] {
    macdSeries(bars).map(\.histogram)
}

func volumeAverage(_ bars: [Bar], period: Int) -> [Double?] {
    precondition(period > 0)
    var sum = 0.0, count = 0
    return bars.indices.map { i in
        if let v = bars[i].activity.volume { sum += v; count += 1 }
        if i >= period, let v = bars[i - period].activity.volume { sum -= v; count -= 1 }
        return count == period ? sum / Double(period) : nil
    }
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
