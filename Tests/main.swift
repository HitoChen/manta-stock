import Foundation

// CZSC inclusion and raw-index tracking.
func priceBars(_ prices: [Double], width: Double = 1) -> [Bar] {
    prices.enumerated().map { Bar(date: String($0.offset), h: $0.element + width, l: $0.element) }
}

do {
    func merge(_ ranges: [(Double, Double)]) -> [NewBar] {
        var merged = [NewBar]()
        for (i, pair) in ranges.enumerated() {
            NewBar.append(Bar(date: String(i), h: pair.0, l: pair.1), at: i, to: &merged)
        }
        return merged
    }
    let up = merge([(5, 2), (9, 4), (8, 6)])
    precondition(up.count == 2 && up[1].h == 9 && up[1].l == 6 && up[1].index == 1)
    let down = merge([(12, 8), (9, 4), (10, 3), (8, 3)])
    precondition(down.count == 2 && down[1].h == 8 && down[1].l == 3)
    precondition(down[1].index == 3 && down[1].raw == 1...3)
    precondition(merge([(8, 2), (8, 4), (7, 5)]).count == 3)

    // A plateau prevents an intervening fractal. Test check_fxs directly
    // on unmerged windows, including a weaker third candidate.
    for sign in [1.0, -1.0] {
        let values = [2.0, 6, 3, 3, 8, 4, 4, 7, 2, 5]
        let input = values.enumerated().map { i, x in
            NewBar(h: sign * x + 1, l: sign * x, index: i, raw: i...i)
        }
        let fxs = FX.detect(in: input[...])
        precondition(fxs.map(\.center) == [4, 8] && fxs[0].top == (sign > 0))
    }
    let outside = [(5.0, 2.0), (8, 1), (6, 3)].enumerated().map { i, x in
        NewBar(h: x.0, l: x.1, index: i, raw: i...i)
    }
    precondition(FX.detect(in: outside[...]).isEmpty)
}

do {
    precondition(pens(priceBars([3, 1, 7, 5])).isEmpty)
    // The candidate top [3, 8] is inside the starting bottom [1, 10].
    let contained = [(11.0, 2.0), (10, 1), (12, 2), (6, 1.5), (8, 3), (7, 2)].enumerated().map { i, pair in
        NewBar(h: pair.0, l: pair.1, index: i, raw: i...i)
    }
    let endpoints = [FX(center: 1, bar: contained[1], top: false),
                     FX(center: 4, bar: contained[4], top: true)]
    precondition(BI.check(from: endpoints[0], candidates: endpoints, bars: contained, strict: false) == nil)
    let five = priceBars([3, 1, 4, 7, 5])
    let expected = [Pivot(i: 1, p: 1, top: false), Pivot(i: 3, p: 8, top: true)]
    precondition(pens(five) == expected && pens(five, strict: true).isEmpty)
    precondition(pens(priceBars([3, 1, 4, 4, 7, 5]), strict: true).isEmpty)
    let seven = priceBars([3, 1, 4, 4, 4, 7, 5])
    precondition(pens(seven, strict: true) == [expected[0], Pivot(i: 5, p: 8, top: true)])
    for width in [6.0, 7.0] {
        let overlap = priceBars([3, 1, 2, 4, 6, 7, 5], width: width)
        precondition(pens(overlap).count == 2 && pens(overlap, strict: true).isEmpty)
    }
    for sign in [1.0, -1.0] {
        let path = priceBars([3.0, 1, 4, 7, 5, 9, 6, 2, 4].map { 20 + sign * $0 })
        precondition(pens(Array(path.prefix(6))).isEmpty)
        precondition(pens(Array(path.prefix(7))).map(\.i) == [1, 5])
        precondition(pens(path).map(\.i) == [1, 5, 7])
    }
}

// Equal or larger departure amplitude isolates MACD area divergence.
// Mirror the entire series to verify both buy and sell paths.
do {
    for buy in [true, false] {
        func price(_ x: Double) -> Double { buy ? x : 50 - x }
        let pivots = [30.0, 18, 22, 19, 21, 8, 17, 12].enumerated().map { i, x in
            Pivot(i: i * 5, p: price(x), top: (i % 2 == 0) == buy)
        }
        let z = zones(pivots)
        precondition(z.count == 1 && z[0].endPivot == 5)
        precondition(signals(pivots, z).map(\.kind) == [buy ? .s3 : .b3])
        let closes = (0...35).map { i in price(i == 0 ? 30 : i < 25 ? 18 : 8) }
        let result = signals(pivots, z, bars: priceBars(closes, width: 0))
        precondition(result.map(\.kind) == (buy ? [.b1, .s3, .b2] : [.s1, .b3, .s2]))
        precondition(result.map(\.i) == [25, 30, 35])
    }
}

// 1. Original synthetic bars (no OHLC differentiation)
var bars = [Bar]()
for i in 0..<140 {
    let mid = 100 + sin(Double(i) * 0.33) * 7 + cos(Double(i * i) * 0.4) * 2
    bars.append(Bar(date: String(i), h: mid + 1, l: mid - 1))
}
let p = pens(bars)
let pStrict = pens(bars, strict: true)
precondition(p.count > 5 && !zones(p).isEmpty)
precondition(pStrict.count >= 4)

// Verify non-overlapping consecutive zones
let zs = zones(p)
for k in 1..<zs.count {
    precondition(zs[k].startPivot >= zs[k - 1].endPivot)
}

// 2. Signals test (一买 / 二买 / 三买)
do {
    let mockPivots = [
        Pivot(i: 0, p: 10, top: false),
        Pivot(i: 5, p: 20, top: true),
        Pivot(i: 10, p: 14, top: false),
        Pivot(i: 15, p: 19, top: true),
        Pivot(i: 20, p: 15, top: false),
        Pivot(i: 25, p: 25, top: true),   // depart above ZG=19
        Pivot(i: 30, p: 21, top: false)   // pullback stays above ZG=19 -> 三买
    ]
    let z = zones(mockPivots)
    precondition(z.count == 1 && z[0].low == 14 && z[0].high == 19)
    let sigs = signals(mockPivots, z)
    precondition(sigs.contains { $0.kind == .b3 && $0.i == 30 })

    // 一买 + 二买 scenario: big down enter (30->18, amp=12), zone [19,22], smaller down leave (20->15, amp=5) -> 一买, rebound 15->19, pullback 19->16 (>15) -> 二买
    let b1b2Pivots = [
        Pivot(i: 0, p: 30, top: true),
        Pivot(i: 5, p: 18, top: false),   // startPivot = 1 (enter amp = 12)
        Pivot(i: 10, p: 22, top: true),
        Pivot(i: 15, p: 19, top: false),
        Pivot(i: 20, p: 21, top: true),
        Pivot(i: 25, p: 15, top: false),  // leave below ZD=19, amp=6 < 12 -> 一买
        Pivot(i: 30, p: 19, top: true),
        Pivot(i: 35, p: 16, top: false)   // pullback > 15 -> 二买
    ]
    let z2 = zones(b1b2Pivots)
    let sigs2 = signals(b1b2Pivots, z2)
    precondition(sigs2.contains { $0.kind == .b1 && $0.i == 25 })
    precondition(sigs2.contains { $0.kind == .b2 && $0.i == 35 })
}

// 4. Feed parsing tests (qfqday vs day fallback, stock name, A/H/BJ codes)
for (code, expectedName) in [("sh600519", "贵州茅台"), ("hk00700", "腾讯控股"), ("bj430047", "诺思兰德")] {
    let rows = (1...25).map { [String(format: "2026-11-%02d", $0), "7", "8", "9", "6"] }
    let data = try JSONSerialization.data(withJSONObject: ["data": [code: ["qfqday": rows, "qt": [code: ["1", expectedName, code]]]]])
    let series = try parseSeries(data, code: code)
    precondition(series.name == expectedName && series.adjusted && series.bars.count == 25 && series.bars[0].h == 9 && series.bars[0].l == 6 && series.bars[0].o == 7 && series.bars[0].c == 8)

    let rawData = try JSONSerialization.data(withJSONObject: ["data": [code: ["day": rows]]])
    let rawSeries = try parseSeries(rawData, code: code)
    precondition(!rawSeries.adjusted && rawSeries.bars.count == 25)
}

// 5. Intraday feed parsing (Tencent m30 + EastMoney HK m30) & real-time liveAlert tests
do {
    let m30Rows = (10...25).map { [String(format: "20261215%02d00", $0), "10", "11", "12", "9"] }
    let m30Data = try JSONSerialization.data(withJSONObject: ["data": ["sh600519": ["m30": m30Rows, "qt": ["sh600519": ["1", "贵州茅台"]]]]])
    let m30Series = try parseSeries(m30Data, code: "sh600519", period: .m30)
    precondition(m30Series.name == "贵州茅台" && m30Series.bars.count == 16 && m30Series.bars[0].date == "2026-12-15 10:00")

    let emLines = (10...25).map { String(format: "2026-12-15 %02d:00,83.0,83.5,84.0,82.5,1000", $0) }
    let emData = try JSONSerialization.data(withJSONObject: ["data": ["name": "阿里巴巴-W", "klines": emLines]])
    let emSeries = try parseEastMoneySeries(emData)
    precondition(emSeries.name == "阿里巴巴-W" && emSeries.adjusted && emSeries.bars.count == 16)

    // Real-time 潜在三买 alert: price pulling back near ZG=19 after breaking up to 24
    let alertPivots = [
        Pivot(i: 0, p: 10, top: false),
        Pivot(i: 5, p: 20, top: true),
        Pivot(i: 10, p: 14, top: false),
        Pivot(i: 15, p: 19, top: true),
        Pivot(i: 20, p: 24, top: true)
    ]
    let alertZones = [Zone(first: 0, end: 15, low: 14, high: 19, dd: 10, gg: 20, startPivot: 0, endPivot: 3)]
    let alertBars = (0...22).map { Bar(date: "2026-12-\(String(format: "%02d", $0 + 1))", o: 19.5, c: 19.3, h: 19.8, l: 19.1) }
    let al = liveAlert(bars: alertBars, pivots: alertPivots, zones: alertZones, signals: [])
    precondition(al?.tone == .buy && al?.tag == "潜在三买", "Expected 潜在三买 live alert, got \(String(describing: al))")
}

print("PASS: CZSC inclusion/fractals/strokes, zones, six MACD signals, liveAlert, A/H/BJ daily & intraday feed parsing")
