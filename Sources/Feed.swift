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
    var stockName = ""
    if let qt = item["qt"] as? [String: [Any]],
       let info = qt[code],
       info.count > 1,
       let rawName = info[1] as? String {
        stockName = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    let adjusted: Bool
    let rows: [[Any]]
    if let qfq = item[period.qfqKey] as? [[Any]] {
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
              h >= l, l > 0,
              o.isFinite, c.isFinite, h.isFinite, l.isFinite else {
            throw Failure.response
        }
        result.append(Bar(date: date, o: o, c: c, h: h, l: l))
    }
    guard result.count >= 10 else { throw Failure.response }
    return FeedSeries(name: stockName, bars: result, adjusted: adjusted)
}

func parseEastMoneySeries(_ data: Data) throws -> FeedSeries {
    guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
          let inner = obj["data"] as? [String: Any],
          let lines = inner["klines"] as? [String] else {
        throw Failure.response
    }
    let stockName = (inner["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    var result = [Bar]()
    result.reserveCapacity(lines.count)
    for line in lines {
        let parts = line.split(separator: ",")
        guard parts.count >= 5 else { continue }
        let date = String(parts[0])
        guard date > (result.last?.date ?? ""),
              let o = Double(parts[1]),
              let c = Double(parts[2]),
              let h = Double(parts[3]),
              let l = Double(parts[4]),
              h >= l, l > 0,
              o.isFinite, c.isFinite, h.isFinite, l.isFinite else {
            continue
        }
        result.append(Bar(date: date, o: o, c: c, h: h, l: l))
    }
    guard result.count >= 10 else { throw Failure.response }
    return FeedSeries(name: stockName, bars: result, adjusted: true)
}

func parse(_ data: Data, code: String) throws -> [Bar] {
    try parseSeries(data, code: code, period: .day).bars
}

func fetchSeries(_ code: String, period: KlinePeriod = .day, count: Int = 640) async throws -> FeedSeries {
    if period.isIntraday {
        let barCount = min(count, 320)
        if code.hasPrefix("hk") {
            let num = String(code.dropFirst(2))
            guard let url = URL(string: "https://push2his.eastmoney.com/api/qt/stock/kline/get?secid=116.\(num)&fields1=f1,f2,f3,f4,f5,f6&fields2=f51,f52,f53,f54,f55,f56&klt=\(period.eastmoneyKlt)&fqt=1&end=20500101&lmt=\(barCount)") else {
                throw Failure.response
            }
            let (data, res) = try await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 7))
            guard (res as? HTTPURLResponse)?.statusCode == 200 else { throw Failure.response }
            return try parseEastMoneySeries(data)
        } else {
            guard let url = URL(string: "https://ifzq.gtimg.cn/appstock/app/kline/mkline?param=\(code),\(period.rawValue),,\(barCount)") else {
                throw Failure.response
            }
            let (data, res) = try await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 7))
            guard (res as? HTTPURLResponse)?.statusCode == 200 else { throw Failure.response }
            return try parseSeries(data, code: code, period: period)
        }
    }

    let route = code.hasPrefix("hk") ? "hkfqkline" : "fqkline"
    guard let url = URL(string: "https://web.ifzq.gtimg.cn/appstock/app/\(route)/get?param=\(code),\(period.rawValue),,,\(count),qfq") else {
        throw Failure.response
    }
    let (data, res) = try await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 7))
    guard (res as? HTTPURLResponse)?.statusCode == 200 else { throw Failure.response }
    return try parseSeries(data, code: code, period: period)
}

func fetch(_ code: String) async throws -> [Bar] {
    try await fetchSeries(code, period: .day).bars
}
