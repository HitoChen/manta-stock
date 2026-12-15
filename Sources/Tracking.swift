import Foundation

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
