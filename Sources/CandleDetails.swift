import Foundation

/// Mainland volumes are in lots (手), HK volumes in shares. Amounts are
/// in the market's currency and turnover is already expressed in percent.
struct TradingActivity: Equatable {
    var volume: Double?
    var amount: Double?
    var turnover: Double?
    var afterVolume: Double?
    var afterAmount: Double?

    var estimatedTurnover = false

    func fillingGaps(from other: TradingActivity?) -> TradingActivity {
        guard let other else { return self }
        // Some sources round mainland volumes to whole lots. A larger
        // mismatch can indicate an incomplete quote or a different security.
        if let volume, let otherVolume = other.volume, abs(volume - otherVolume) > 1 { return self }
        var result = self
        result.volume = volume ?? other.volume
        result.amount = amount ?? other.amount
        if turnover == nil {
            result.turnover = other.turnover
            result.estimatedTurnover = other.estimatedTurnover
        }
        if afterVolume == nil || other.afterVolume == nil || afterVolume == other.afterVolume {
            result.afterVolume = afterVolume ?? other.afterVolume
            result.afterAmount = afterAmount ?? other.afterAmount
        }
        return result
    }

    static func number(_ value: Any?) -> Double? {
        guard let value, let d = Double(String(describing: value)), d.isFinite, d >= 0 else { return nil }
        return d
    }
}

struct CandleDetails {
    enum Tone { case neutral, up, down }
    struct Row {
        let label: String
        let text: String
        var tone: Tone = .neutral
    }

    static func compact(_ number: Double?, unit: String = "") -> String {
        guard let n = number, n.isFinite, n >= 0 else { return "—" }
        if n >= 1e8 { return String(format: "%.2f亿", n / 1e8) + unit }
        if n >= 1e4 { return String(format: "%.2f万", n / 1e4) + unit }
        return String(format: n == n.rounded() ? "%.0f" : "%.2f", n) + unit
    }

    static func rows(bar: Bar, previous: Double?, activity: TradingActivity?, hk: Bool, fund: Bool = false, period: KlinePeriod = .day) -> [Row] {
        let base = previous.flatMap { $0 > 0 ? $0 : nil }
        let digits = hk || fund ? 3 : 2
        func tone(_ price: Double) -> Tone {
            guard let base else { return .neutral }
            return price > base ? .up : price < base ? .down : .neutral
        }
        func price(_ title: String, _ p: Double) -> Row {
            Row(label: title, text: String(format: "%.*f", digits, p), tone: tone(p))
        }
        func percent(_ value: Double?) -> String {
            value.map { String(format: "%.2f%%", $0) } ?? "—"
        }
        let date = bar.date.replacingOccurrences(of: "-", with: "")
        let metrics = bar.activity.fillingGaps(from: activity)
        let afterHint = hk ? "不适用" : (period == .day ? nil : "仅日K")
        return [
            Row(label: "时间", text: date),
            price("开盘", bar.o), price("收盘", bar.c),
            price("最高", bar.h), price("最低", bar.l),
            Row(label: "涨幅", text: percent(base.map { (bar.c - $0) / $0 * 100 }), tone: tone(bar.c)),
            Row(label: "振幅", text: percent(base.map { (bar.h - bar.l) / $0 * 100 })),
            Row(label: "成交量", text: compact(metrics.volume, unit: hk ? "股" : "")),
            Row(label: "成交额", text: compact(metrics.amount, unit: hk ? "港元" : "")),
            Row(label: "换手率", text: (metrics.estimatedTurnover ? "≈" : "") + percent(metrics.turnover)),
            Row(label: "盘后量", text: afterHint ?? compact(metrics.afterVolume, unit: "手")),
            Row(label: "盘后额", text: afterHint ?? compact(metrics.afterAmount))
        ]
    }
}

// Only deserialize the JSON inside the expected callback. Never execute JSONP.
func parseTHSActivity(_ data: Data, ticker: String, segment: String, adjustment: String = "01") throws -> [String: TradingActivity] {
    let prefix = Data("quotebridge_v6_line_hs_\(ticker)_\(adjustment)_\(segment)(".utf8)
    guard data.starts(with: prefix), let end = data.lastIndex(of: 41), end > prefix.count,
          let object = try JSONSerialization.jsonObject(with: data[prefix.count..<end]) as? [String: Any]
    else { throw Failure.response }
    func date(_ raw: String) -> String? {
        guard raw.count == 8, raw.allSatisfy(\.isNumber) else { return nil }
        return "\(raw.prefix(4))-\(raw.dropFirst(4).prefix(2))-\(raw.suffix(2))"
    }
    if segment == "today" {
        guard let quote = object["hs_" + ticker] as? [String: Any],
              let raw = quote["1"] as? String, let day = date(raw) else { throw Failure.response }
        let shares = TradingActivity.number(quote["74"])
        let close = TradingActivity.number(quote["11"])
        let amount = shares.flatMap { volume in close.map { volume * $0 } }
        return [day: TradingActivity(volume: TradingActivity.number(quote["13"]).map { $0 / 100 },
                                      amount: TradingActivity.number(quote["19"]),
                                      turnover: TradingActivity.number(quote["1968584"]),
                                      afterVolume: shares.map { $0 / 100 }, afterAmount: amount)]
    }
    guard let lines = object["data"] as? String else { throw Failure.response }
    var result = [String: TradingActivity]()
    for line in lines.split(separator: ";") {
        let fields = line.split(separator: ",", omittingEmptySubsequences: false)
        guard fields.count >= 7, let day = date(String(fields[0])) else { continue }
        func value(_ i: Int) -> Double? {
            fields.indices.contains(i) ? TradingActivity.number(fields[i]) : nil
        }
        result[day] = TradingActivity(volume: value(5).map { $0 / 100 }, amount: value(6),
                                      turnover: value(7), afterVolume: value(9).map { $0 / 100 },
                                      afterAmount: value(9) == nil ? nil : value(10))
    }
    guard !result.isEmpty else { throw Failure.response }
    return result
}

enum ActivitySource: Hashable {
    case ths(String, adjustment: String = "01")
    case tencent
    case eastMoney

    func fetch(key: SeriesKey) async throws -> [String: TradingActivity] {
        let series: FeedSeries
        switch self {
        case let .ths(segment, adjustment):
            let ticker = String(key.code.dropFirst(2))
            guard let url = URL(string: "https://d.10jqka.com.cn/v6/line/hs_\(ticker)/\(adjustment)/\(segment).js") else { throw Failure.response }
            let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 4)
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw Failure.response }
            return try parseTHSActivity(data, ticker: ticker, segment: segment, adjustment: adjustment)
        case .tencent:
            series = try await fetchTencentHistory(key.code, period: key.period, count: 640, route: "newfqkline")
        case .eastMoney:
            series = try await fetchEastMoney(key.code, period: key.period, count: key.period.isIntraday ? 320 : 640)
        }
        return Dictionary(uniqueKeysWithValues: series.bars.map { ($0.date, $0.activity) })
    }
}

/// Cache each source separately. When the request completes, re-evaluate
/// the *current* pointer and only request sources that can fill another gap.
@MainActor
final class ActivityLoader {
    private var key: SeriesKey?
    private var jobs = [ActivitySource: Task<Void, Never>]()
    private var cache = [ActivitySource: (expires: Date, rows: [String: TradingActivity])]()
    private let fetch: (ActivitySource, SeriesKey) async throws -> [String: TradingActivity]
    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "Asia/Shanghai")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    init(fetch: @escaping (ActivitySource, SeriesKey) async throws -> [String: TradingActivity] = {
        try await $0.fetch(key: $1)
    }) {
        self.fetch = fetch
    }

    func select(_ newKey: SeriesKey?) {
        guard key != newKey else { return }
        for task in jobs.values { task.cancel() }
        jobs.removeAll()
        cache.removeAll()
        key = newKey
    }

    func load(bar: Bar, recent: Bool, redraw: @escaping () -> Void) -> TradingActivity {
        var result = bar.activity
        guard let key else { return result }
        let hk = key.code.hasPrefix("hk")
        if hk && key.period.isIntraday { return result } // East Money already supplied the main bars
        let now = Date()
        var sources = [ActivitySource]()
        if !hk && key.period == .day {
            if bar.date == Self.dayFormatter.string(from: now) {
                sources = [.ths("today")]
            } else {
                let year = String(bar.date.prefix(4))
                if recent { sources.append(.ths("last")) }
                sources.append(.ths(year))
                if !recent { sources.append(.ths(year, adjustment: "00")) }
            }
        }
        if !hk && !key.period.isIntraday { sources.append(.tencent) }
        sources.append(.eastMoney)
        for source in sources {
            let needsMetrics = result.amount == nil || result.turnover == nil
            if case .ths = source {
                if !needsMetrics && result.afterVolume != nil && result.afterAmount != nil { break }
            } else if !needsMetrics { break }

            if let entry = cache[source], entry.expires > now {
                result = result.fillingGaps(from: entry.rows[bar.date])
                continue
            }
            guard jobs[source] == nil else { break }
            let fetch = self.fetch
            jobs[source] = Task { [weak self] in
                let rows = (try? await fetch(source, key)) ?? [:]
                guard !Task.isCancelled, let self, self.key == key else { return }
                self.jobs[source] = nil
                let ttl: TimeInterval
                switch source {
                case .ths(let segment, _) where segment != "today": ttl = 3600
                default: ttl = key.period.isIntraday ? 15 : 60
                }
                // A failed endpoint must stay cooled down for the full chain
                // of slower fallbacks, including completion-triggered redraws.
                let expiry = Date().addingTimeInterval(rows.isEmpty ? 45 : ttl)
                self.cache[source] = (expiry, rows)
                redraw()
            }
            break
        }
        return result
    }
}
