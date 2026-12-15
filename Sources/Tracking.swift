import Foundation

// Accept attached names, punctuation, market prefixes and exchange suffixes.
// Never take six digits out of a longer identifier or decimal price.
private let tickerPattern = try! NSRegularExpression(
    pattern: #"(?i)(?<![a-z0-9])(?<![0-9]\.)(?:(hk|sh|sz|bj)[. :：-]*)?([0-9]{1,6})(?:\.(hk|sh|sz|bj))?(?![a-z0-9]|\.[0-9])"#
)

func symbol(_ text: String) -> String? {
    let string = text as NSString
    for match in tickerPattern.matches(in: text, range: NSRange(location: 0, length: string.length)) {
        func group(_ i: Int) -> String {
            let range = match.range(at: i)
            return range.location == NSNotFound ? "" : string.substring(with: range).lowercased()
        }
        let digits = group(2)
        let market = group(1).isEmpty ? group(3) : group(1)
        if market == "hk", digits.count <= 5, let n = Int(digits), n > 0 {
            return String(format: "hk%05d", n)
        }
        guard digits.count == 6, let first = digits.first else { continue }
        if ["sh", "sz", "bj"].contains(market) { return market + digits }
        guard market.isEmpty else { continue }
        if "65".contains(first) { return "sh" + digits }
        if "031".contains(first) { return "sz" + digits }
        if "84".contains(first) || digits.hasPrefix("920") { return "bj" + digits }
    }
    return nil
}

struct SeriesKey: Hashable {
    let code: String
    let period: KlinePeriod
}

/// Polling selection must never wait for HTTP. Only the active task can
/// publish or update the cache, including after an A → B → A switch.
@MainActor
final class SeriesLoader {
    enum Event {
        case loading(SeriesKey, clear: Bool)
        case ready(SeriesKey, FeedSeries)
        case failed(SeriesKey, delay: Int, error: Error)
    }

    private let fetcher: (SeriesKey) async throws -> FeedSeries
    private let now: () -> Date
    private var cache = [SeriesKey: (time: Date, series: FeedSeries)]()
    private var active: SeriesKey?
    private var task: Task<Void, Never>?
    private var retryAt = Date.distantPast
    private var retryDelay = 2
    var onEvent: ((Event) -> Void)?

    init(now: @escaping () -> Date = Date.init,
         fetcher: @escaping (SeriesKey) async throws -> FeedSeries = {
             try await fetchSeries($0.code, period: $0.period)
         }) {
        self.now = now
        self.fetcher = fetcher
    }

    func stop() {
        task?.cancel()
        task = nil
        active = nil
        retryAt = .distantPast
        retryDelay = 2
    }

    func select(_ key: SeriesKey, force: Bool = false) {
        let changed = active != key
        if force { cache[key] = nil }
        if changed || force {
            stop()
            active = key
        }
        guard task == nil, now() >= retryAt else { return }
        let ttl: TimeInterval = key.period.isIntraday ? 15 : 60
        if !force, let entry = cache[key], now().timeIntervalSince(entry.time) < ttl {
            if changed { onEvent?(.ready(key, entry.series)) }
            return
        }
        onEvent?(.loading(key, clear: changed))
        let fetch = fetcher
        task = Task { [weak self] in
            do {
                let series = try await fetch(key)
                guard let self, !Task.isCancelled else { return }
                self.task = nil
                self.retryAt = .distantPast
                self.retryDelay = 2
                self.cache[key] = (self.now(), series)
                self.onEvent?(.ready(key, series))
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.task = nil
                let delay = self.retryDelay
                self.retryAt = self.now().addingTimeInterval(Double(delay))
                self.retryDelay = min(delay * 2, 15)
                self.onEvent?(.failed(key, delay: delay, error: error))
            }
        }
    }
}
