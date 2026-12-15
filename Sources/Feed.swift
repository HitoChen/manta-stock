import Foundation

enum Failure: Error {
    case response
}

enum KlinePeriod: String, CaseIterable, Equatable {
    case m5 = "m5"
    case m30 = "m30"
    case m60 = "m60"
    case day = "day"
    case week = "week"
    case month = "month"

    var label: String {
        switch self {
        case .m5: return "5分"
        case .m30: return "30分"
        case .m60: return "60分"
        case .day: return "日K"
        case .week: return "周K"
        case .month: return "月K"
        }
    }

    var isIntraday: Bool {
        switch self {
        case .m5, .m30, .m60: return true
        case .day, .week, .month: return false
        }
    }

    var qfqKey: String { "qfq" + rawValue }
    var rawKey: String { rawValue }

    var eastmoneyKlt: Int {
        switch self {
        case .m5: return 5
        case .m30: return 30
        case .m60: return 60
        case .day: return 101
        case .week: return 102
        case .month: return 103
        }
    }
}

struct FeedSeries: Equatable {
    let name: String
    let bars: [Bar]
    let adjusted: Bool
}

private func normalizeDate(_ raw: String) -> String {
    // Tencent minute timestamps arrive as "202612151110" (12 digits) -> "2026-12-15 11:10"
    if raw.count == 12, raw.allSatisfy(\.isNumber) {
        let y = raw.prefix(4)
        let m = raw.dropFirst(4).prefix(2)
        let d = raw.dropFirst(6).prefix(2)
        let hh = raw.dropFirst(8).prefix(2)
        let mm = raw.dropFirst(10).prefix(2)
        return "\(y)-\(m)-\(d) \(hh):\(mm)"
    }
    return raw
}

func parseSeries(_ data: Data, code: String, period: KlinePeriod = .day) throws -> FeedSeries {
    guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
          let all = obj["data"] as? [String: [String: Any]],
          let item = all[code] else {
        throw Failure.response
    }
    let quote = (item["qt"] as? [String: [Any]])?[code] ?? []
    let stockName = quote.count > 1 ? (quote[1] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" : ""
    let adjusted: Bool
    let rows: [[Any]]
    if let qfq = item[period.qfqKey] as? [[Any]], !qfq.isEmpty {
        rows = qfq
        adjusted = true
    } else if let raw = item[period.rawKey] as? [[Any]] {
        rows = raw
        adjusted = period.isIntraday
    } else {
        throw Failure.response
    }

    var result = [Bar]()
    result.reserveCapacity(rows.count)
    for row in rows {
        guard row.count >= 5,
              let rawDate = row[0] as? String else {
            throw Failure.response
        }
        let date = normalizeDate(rawDate)
        guard date > (result.last?.date ?? ""),
              let o = Double(String(describing: row[1])),
              let c = Double(String(describing: row[2])),
              let h = Double(String(describing: row[3])),
              let l = Double(String(describing: row[4])),
              // Historical qfq prices can cross zero after cash adjustments.
              h >= l, (adjusted || l > 0),
              o.isFinite, c.isFinite, h.isFinite, l.isFinite else {
            throw Failure.response
        }
        var bar = Bar(date: date, o: o, c: c, h: h, l: l)
        if row.count > 5 { bar.activity.volume = TradingActivity.number(row[5]) }
        // hkfqkline and newfqkline append corporate actions, turnover (%) and
        // amount (10,000 currency units). mkline has a different layout.
        if !period.isIntraday && row.count >= 9 {
            let trading = (bar.activity.volume ?? 0) > 0
            if let rate = TradingActivity.number(row[7]), rate > 0 || !trading {
                bar.activity.turnover = rate
            }
            if let amount = TradingActivity.number(row[8]), amount > 0 || !trading {
                bar.activity.amount = amount * 10_000
            }
        }
        result.append(bar)
    }
    guard !result.isEmpty else { throw Failure.response }
    if period == .day {
        applyDailySnapshot(quote, hk: code.hasPrefix("hk"), to: &result[result.count - 1])
    }
    return FeedSeries(name: stockName, bars: result, adjusted: adjusted)
}

// A live quote belongs to the last daily candle only, never a historical
// candle or a whole week. Reject snapshots taken at a different volume.
private func applyDailySnapshot(_ quote: [Any], hk: Bool, to bar: inout Bar) {
    func value(_ i: Int) -> Double? {
        quote.indices.contains(i) ? TradingActivity.number(quote[i]) : nil
    }
    guard let volume = value(36), volume > 0, volume == bar.activity.volume,
          let timestamp = quote[30] as? String,
          timestamp.filter(\.isNumber).prefix(8) == bar.date.replacingOccurrences(of: "-", with: "") else { return }
    if hk {
        if let amount = value(37), amount > 0 { bar.activity.amount = amount }
        // Live HK rows often have zero placeholders. Only derive an estimate
        // when the free float agrees with the quoted tradable market cap.
        if bar.activity.turnover == nil, let shares = value(70), shares >= volume,
           let cap = value(44), cap > 0, let price = value(3), price == bar.c,
           abs(price * shares / 1e8 - cap) < max(0.0001, cap * 0.00001) {
            bar.activity.turnover = volume / shares * 100
            bar.activity.estimatedTurnover = true
        }
    } else {
        if let amount = value(57), amount > 0 { bar.activity.amount = amount * 10_000 }
        if let rate = value(38), rate > 0 { bar.activity.turnover = rate }
        // Mainland snapshot fields 58 and 59 are in 万元 and 手.
        // The old daily endpoint rounds some ETF closes to two decimals.
        if let amount = value(58), let lots = value(59), lots > 0, lots <= volume,
           let close = value(3), abs(close - bar.c) <= 0.005001,
           abs(amount * 10_000 - lots * 100 * close) <= 1 {
            bar.activity.afterVolume = lots
            bar.activity.afterAmount = amount * 10_000
        }
    }
}

func parseEastMoneySeries(_ data: Data, expectedCode: String? = nil) throws -> FeedSeries {
    guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
          let inner = obj["data"] as? [String: Any],
          expectedCode == nil || inner["code"] as? String == expectedCode,
          let lines = inner["klines"] as? [String] else {
        throw Failure.response
    }
    let stockName = (inner["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    var result = [Bar]()
    result.reserveCapacity(lines.count)
    for line in lines {
        let parts = line.split(separator: ",", omittingEmptySubsequences: false)
        guard parts.count >= 5 else { continue }
        let date = String(parts[0])
        guard date > (result.last?.date ?? ""),
              let o = Double(parts[1]),
              let c = Double(parts[2]),
              let h = Double(parts[3]),
              let l = Double(parts[4]),
              h >= l,
              o.isFinite, c.isFinite, h.isFinite, l.isFinite else {
            continue
        }
        var bar = Bar(date: date, o: o, c: c, h: h, l: l)
        if parts.count > 5 { bar.activity.volume = TradingActivity.number(parts[5]) }
        if parts.count > 6 { bar.activity.amount = TradingActivity.number(parts[6]) }
        if parts.count > 10 { bar.activity.turnover = TradingActivity.number(parts[10]) }
        result.append(bar)
    }
    guard !result.isEmpty else { throw Failure.response }
    return FeedSeries(name: stockName, bars: result, adjusted: true)
}

func parse(_ data: Data, code: String) throws -> [Bar] {
    try parseSeries(data, code: code, period: .day).bars
}

func fetchEastMoney(_ code: String, period: KlinePeriod, count: Int) async throws -> FeedSeries {
    let market = code.hasPrefix("hk") ? 116 : (code.hasPrefix("sh") ? 1 : 0)
    let num = String(code.dropFirst(2))
    guard let url = URL(string: "https://push2his.eastmoney.com/api/qt/stock/kline/get?secid=\(market).\(num)&fields1=f1,f2,f3,f4,f5,f6&fields2=f51,f52,f53,f54,f55,f56,f57,f58,f59,f60,f61&klt=\(period.eastmoneyKlt)&fqt=1&end=20500101&lmt=\(count)") else {
        throw Failure.response
    }
    let (data, res) = try await URLSession.shared.data(for: URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 7))
    guard (res as? HTTPURLResponse)?.statusCode == 200 else { throw Failure.response }
    return try parseEastMoneySeries(data, expectedCode: num)
}

func fetchSeries(_ code: String, period: KlinePeriod = .day, count: Int = 640) async throws -> FeedSeries {
    if period.isIntraday {
        let barCount = min(count, 320)
        if code.hasPrefix("hk") {
            return try await fetchEastMoney(code, period: period, count: barCount)
        } else {
            guard let url = URL(string: "https://ifzq.gtimg.cn/appstock/app/kline/mkline?param=\(code),\(period.rawValue),,\(barCount)") else {
                throw Failure.response
            }
            let (data, res) = try await URLSession.shared.data(for: URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 7))
            guard (res as? HTTPURLResponse)?.statusCode == 200 else { throw Failure.response }
            return try parseSeries(data, code: code, period: period)
        }
    }

    let route = code.hasPrefix("hk") ? "hkfqkline" : "fqkline"
    return try await fetchTencentHistory(code, period: period, count: count, route: route)
}

func fetchTencentHistory(_ code: String, period: KlinePeriod, count: Int, route: String) async throws -> FeedSeries {
    guard let url = URL(string: "https://web.ifzq.gtimg.cn/appstock/app/\(route)/get?param=\(code),\(period.rawValue),,,\(count),qfq") else {
        throw Failure.response
    }
    let (data, res) = try await URLSession.shared.data(for: URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 7))
    guard (res as? HTTPURLResponse)?.statusCode == 200 else { throw Failure.response }
    return try parseSeries(data, code: code, period: period)
}

func fetch(_ code: String) async throws -> [Bar] {
    try await fetchSeries(code, period: .day).bars
}
