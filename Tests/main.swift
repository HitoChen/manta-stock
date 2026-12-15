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

// Regressions from Tencent's historical weekly/monthly qfq responses.
for (code, period, first) in [
    ("sz300450", KlinePeriod.week, ["2015-05-22", "-0.902", "-0.030", "-0.030", "-0.902"]),
    ("sz300450", .month, ["2015-05-29", "-0.902", "1.394", "1.394", "-0.902"]),
    ("sh600592", .month, ["2004-08-31", "0.110", "0.114", "0.229", "-0.071"])
] {
    let rows = [first, ["2026-12-15", "13", "14", "15", "12"]]
    let json = try JSONSerialization.data(withJSONObject: ["data": [code: [period.qfqKey: rows]]])
    let parsed = try parseSeries(json, code: code, period: period)
    precondition(parsed.adjusted && parsed.bars.count == 2 && parsed.bars.first!.l < 0)
    precondition(pens(parsed.bars).isEmpty)
    let raw = try JSONSerialization.data(withJSONObject: ["data": [code: [period.rawKey: rows]]])
    precondition((try? parseSeries(raw, code: code, period: period)) == nil)
}

for (value, expected) in [
    ("股票：先导智能（300450）", "sz300450"), ("龙溪股份600592", "sh600592"),
    ("sz300450", "sz300450"), ("600592.SH", "sh600592"), ("HK700", "hk00700"),
    ("00700.hk", "hk00700"), ("BJ:920001", "bj920001"), ("430047", "bj430047")
] {
    precondition(symbol(value) == expected, value)
}
for value in ["20261215", "13.300450", "300450.25", "x6005929", "HK00000"] {
    precondition(symbol(value) == nil, value)
}
print("PASS: nonpositive historical qfq, short series, ticker recognition")

// Optional offline replay of complete provider responses captured locally.
for file in CommandLine.arguments.dropFirst() {
    let url = URL(fileURLWithPath: file)
    let parts = url.deletingPathExtension().lastPathComponent.components(separatedBy: ",")
    let series = try parseSeries(Data(contentsOf: url), code: parts[0], period: KlinePeriod(rawValue: parts[1])!)
    for strict in [true, false] {
        let pivots = pens(series.bars, strict: strict)
        let z = zones(Array(pivots.dropLast()))
        let sig = signals(pivots, z, bars: series.bars)
        _ = liveAlert(bars: series.bars, pivots: pivots, zones: z, signals: sig)
    }
    print("PASS: \(url.lastPathComponent) \(series.bars.count) bars")
}

// Trackpad deltas arrive in points, not bars. Keep small movements and
// never turn diagonal movement into an accidental zoom.
do {
    var view = ChartViewport()
    view.update(total: 640)
    precondition(view.range == 540..<640)
    for _ in 0..<80 { view.scroll(x: 0.5, y: 0.1, width: 800) }
    precondition(view.range == 535..<635)
    view.scroll(x: 8, y: 25, width: 800)
    precondition(view.range == 534..<634)
    view.beginScroll()
    view.scroll(x: 0, y: 6, width: 800)
    view.scroll(x: 100, y: 1, width: 800)
    precondition(view.range == 534..<634)
    view.beginScroll()
    view.scroll(x: -100, y: 0, width: 800)
    precondition(view.distanceFromLatest == 0)
    view.zoom(factor: 0.6, anchor: 0.25)
    precondition(view.range == 550..<610)
    view.update(total: 641, keepingRightIndex: 609)
    precondition(view.range == 550..<610)
    view.latest()
    precondition(view.range == 581..<641)
    view.pan(points: 1e5, width: 800)
    precondition(view.range == 0..<60)
    view.zoom(factor: 20, anchor: 0.5)
    precondition(view.range == 0..<280)
    view.zoom(factor: 0.001, anchor: 0)
    precondition(view.range == 0..<25)
    view.reset()
    precondition(view.range == 541..<641)
    for _ in 0..<100 { view.zoom(factor: exp(-0.001), anchor: 1) }
    precondition(view.range.count == 90 && view.distanceFromLatest == 0)
    for n in [0, 1, 17, 25, 26, 200, 640] {
        view.update(total: n)
        view.reset()
        for i in 1...1000 {
            view.zoom(factor: exp(sin(Double(i)) * 0.1), anchor: 0.5)
            view.pan(points: cos(Double(i)) * 20, width: 740)
            precondition(view.range.lowerBound >= 0 && view.range.upperBound <= n)
            precondition(view.range.count >= min(n, 25) && view.range.count <= min(n, 280))
        }
    }
    print("PASS: smooth pan, direction lock, anchored zoom, historical refresh, latest, reset, series bounds")
}

// Match the reference day using actual same-date activity, independent of the viewport.
do {
    let sample = Data(#"quotebridge_v6_line_hs_300450_01_2026({"data":"20261030,29.16,31.45,29.16,30.45,72775863,2200473300.00,4.667,,55500.00,1689975;20261029,29.61,30.01,29.00,29.15,36018682,1060675960.00,2.310"})"#.utf8)
    let records = try parseTHSActivity(sample, ticker: "300450", segment: "2026")
    let day = Bar(date: "2026-10-30", o: 29.16, c: 30.45, h: 31.45, l: 29.16)
    let rows = CandleDetails.rows(bar: day, previous: 29.15, activity: records[day.date], hk: false)
    precondition(rows.map(\.text) == ["20261030", "29.16", "30.45", "31.45", "29.16", "4.46%", "7.86%",
                                     "72.78万", "22.00亿", "4.67%", "555手", "169.00万"])
    precondition(rows[1...5].allSatisfy { $0.tone == .up })
    precondition(records["2026-10-29"]?.afterVolume == nil)
    precondition((try? parseTHSActivity(sample, ticker: "600592", segment: "2026")) == nil)
    let unavailable = CandleDetails.rows(bar: day, previous: nil, activity: nil, hk: false)
    precondition(unavailable[5...].allSatisfy { $0.text == "—" })
    let today = Data(#"quotebridge_v6_line_hs_300450_01_today({"hs_300450":{"1":"20261215","11":"28.79","13":53843295,"19":"1539832300.00","74":"22500.00","1968584":"3.453"}})"#.utf8)
    let quote = try parseTHSActivity(today, ticker: "300450", segment: "today")["2026-12-15"]
    precondition(quote?.afterVolume == 225 && quote?.afterAmount == 647775 && quote?.turnover == 3.453)
    let em = Data(#"{"data":{"klines":["2026-12-15 09:35,27.8,28.79,29.06,27.72,538433,1539832291.97,4.78,2.67,0.75,3.45"]}}"#.utf8)
    let minute = try parseEastMoneySeries(em).bars[0]
    precondition(minute.activity.volume == 538433 && minute.activity.amount == 1539832291.97)
    let intraday = CandleDetails.rows(bar: minute, previous: 30, activity: nil, hk: true)
    precondition(intraday[0].text == "20261215 09:35" && intraday[2].tone == .down && intraday[9].text == "3.45%")
    print("PASS: 12 hover fields, date matching, volume units, missing values, price colors and intraday metrics")
}

do {
    var input = priceBars([10,11,12,13,14,15,16,17,18,19], width: 0)
    for i in input.indices { input[i].activity.volume = Double(i + 1) }
    let ma5 = volumeAverage(input, period: 5)
    let ma10 = volumeAverage(input, period: 10)
    precondition(ma5[3] == nil && ma5[4] == 3 && ma5[9] == 8 && ma10[9] == 5.5)
    input[3].activity.volume = nil
    precondition(volumeAverage(input, period: 5)[4] == nil && volumeAverage(input, period: 5)[8] == 7)
    let points = macdSeries(input)
    let diff = 2.0 / 13.0 - 2.0 / 27.0
    precondition(points[0].histogram == 0 && abs(points[1].diff - diff) < 1e-10)
    precondition(abs(points[1].dea - diff / 5) < 1e-10 && abs(points[1].histogram - 1.6 * diff) < 1e-10)
    precondition(macdHistogram(input) == points.map(\.histogram))
    precondition(macdSeries([]).isEmpty)
    print("PASS: MA5, MA10, missing volume, MACD(12,26,9), DIFF, DEA and Chan histogram parity")
}

// Tencent extended daily fields are %, 万元. Minute columns have other meanings.
do {
    let hk = Data(#"{"data":{"hk03690":{"day":[["2026-10-08","70.150","69.400","71.200","69.100","22673514.00",{},"0.41","158464.80","0.000","0.000"]]}}}"#.utf8)
    let day = try parseSeries(hk, code: "hk03690").bars[0]
    let rows = CandleDetails.rows(bar: day, previous: 70.15, activity: nil, hk: true)
    precondition(rows.suffix(5).map(\.text) == ["2267.35万股", "15.85亿港元", "0.41%", "不适用", "不适用"])
    let minute = Data(#"{"data":{"sz159278":{"m5":[["202610080935",1,1,1,1,123,{},"4","5"]]}}}"#.utf8)
    let m = try parseSeries(minute, code: "sz159278", period: .m5).bars[0]
    precondition(m.activity == TradingActivity(volume: 123))
    let raw = Data(#"quotebridge_v6_line_hs_159278_00_2026({"data":"20261008,0.899,0.900,0.858,0.864,129726200,113563147.000,6.351,,3400.000,2937.6"})"#.utf8)
    let trade = try parseTHSActivity(raw, ticker: "159278", segment: "2026", adjustment: "00")[day.date]!
    precondition(trade.afterAmount == 2937.6 && trade.afterVolume == 34 && trade.turnover == 6.351)
    precondition(day.activity.fillingGaps(from: trade) == day.activity)
    print("PASS: HK amount, turnover, after-hours applicability, THS lots and minute isolation")
}

do {
    func snapshot(hk: Bool, stamp: String, volume: String, cap: String = "3939.8381") throws -> Bar {
        let code = hk ? "hk03690" : "sh588080"
        var quote = Array(repeating: "", count: 71)
        quote[3] = hk ? "70.400" : "1.374"
        quote[30] = stamp
        quote[36] = volume
        quote[38] = hk ? "0" : "6.56"
        quote[44] = cap
        quote[57] = "609133.5335"
        quote[58] = "135.1054"
        quote[59] = "9833"
        quote[70] = "5596360975.00"
        let row = hk ? ["2026-12-15","71.3","70.4","71.4","69.7","23911008","","0","168124.98"] :
                       ["2026-12-15","1.35","1.37","1.39","1.35","44469991"]
        let item: [String: Any] = ["day": [row], "qt": [code: quote]]
        let data = try JSONSerialization.data(withJSONObject: ["data": [code: item]])
        return try parseSeries(data, code: code).bars[0]
    }
    let hk = try snapshot(hk: true, stamp: "2026/12/15 15:46:18", volume: "23911008")
    precondition(CandleDetails.rows(bar: hk, previous: nil, activity: nil, hk: true)[9].text == "≈0.43%")
    let invalid = try snapshot(hk: true, stamp: "2026/12/15 15:46:18", volume: "23911008", cap: "1")
    precondition(invalid.activity.turnover == nil)
    let etf = try snapshot(hk: false, stamp: "20261215154600", volume: "44469991")
    precondition(etf.activity.turnover == 6.56 && etf.activity.afterVolume == 9833 && etf.c == 1.37)
    let old = try snapshot(hk: false, stamp: "20261214154600", volume: "44469991")
    let diff = try snapshot(hk: false, stamp: "20261215154600", volume: "44000000")
    precondition(old.activity.afterVolume == nil && diff.activity.amount == nil)
    print("PASS: live ETF snapshot, HK estimate, cap, timestamp and volume guards")
}
