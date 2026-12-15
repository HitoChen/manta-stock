import Foundation

@main
struct LoaderTests {
    @MainActor
    static func main() async {
        let a = SeriesKey(code: "sz300450", period: .week)
        let b = SeriesKey(code: "sh600592", period: .month)
        var now = Date()
        var pending = [CheckedContinuation<FeedSeries, Error>]()
        var ready = [Double]()
        var retries = [Int]()
        let loader = SeriesLoader(now: { now }) { _ in
            try await withCheckedThrowingContinuation { pending.append($0) }
        }
        loader.onEvent = { event in
            switch event {
            case let .ready(key, series):
                precondition(key == a)
                ready.append(series.bars[0].c)
            case let .failed(_, delay, _): retries.append(delay)
            case .loading: break
            }
        }
        func value(_ close: Double) -> FeedSeries {
            FeedSeries(name: "", bars: [Bar(date: "today", h: close, l: close)], adjusted: true)
        }
        func settle(_ done: () -> Bool) async {
            for _ in 0..<1000 {
                if done() { return }
                await Task.yield()
            }
            preconditionFailure("Expected loader event")
        }

        loader.select(a)
        loader.select(a)
        await settle { pending.count == 1 }
        loader.select(b)
        await settle { pending.count == 2 }
        loader.select(a)
        await settle { pending.count == 3 }
        pending[2].resume(returning: value(12))
        await settle { ready.count == 1 }
        pending[1].resume(throwing: Failure.response)
        pending[0].resume(returning: value(10))
        now.addTimeInterval(60)
        loader.select(a)
        await settle { pending.count == 4 }
        pending[3].resume(returning: value(13))
        await settle { ready.last == 13 }
        precondition(ready == [12, 13] && retries.isEmpty)

        loader.select(a, force: true)
        await settle { pending.count == 5 }
        pending[4].resume(throwing: Failure.response)
        await settle { retries == [2] }
        loader.select(a)
        await Task.yield()
        precondition(pending.count == 5)
        now.addTimeInterval(2)
        loader.select(a)
        await settle { pending.count == 6 }
        pending[5].resume(returning: value(14))
        await settle { ready.last == 14 }
        loader.stop()
        loader.select(a)
        precondition(ready == [12, 13, 14, 14])
        print("PASS: deduplication, A → B → A, updated same-length series, forced refresh, retry, resume")

        let date = "2024-10-08"
        var daily = Bar(date: date, h: 2, l: 1)
        daily.activity.volume = 100
        var calls = [ActivitySource]()
        let activity = ActivityLoader { source, _ in
            calls.append(source)
            switch source {
            case .ths("last", _): throw Failure.response
            case .ths: return [date: TradingActivity(volume: 100.2, amount: 12000, afterVolume: 2, afterAmount: 240)]
            case .tencent: return [date: TradingActivity(volume: 100, amount: 12001, turnover: 6.61)]
            case .eastMoney: preconditionFailure("Already complete")
            }
        }
        activity.select(SeriesKey(code: "sz159278", period: .day))
        var shown: TradingActivity?
        func hover() {
            shown = activity.load(bar: daily, recent: true, redraw: hover)
        }
        hover()
        hover()
        await settle { shown?.turnover != nil }
        hover()
        precondition(calls == [.ths("last"), .ths("2024"), .tencent])
        precondition(shown == TradingActivity(volume: 100, amount: 12000, turnover: 6.61, afterVolume: 2, afterAmount: 240))
        activity.select(SeriesKey(code: "hk03690", period: .day))
        daily.activity = TradingActivity(volume: 100, amount: 15000, turnover: 0.41)
        hover()
        await Task.yield()
        precondition(shown == daily.activity && calls.count == 3)
        print("PASS: failed source, partial fields, cache, market switch and no redundant HK request")
    }
}
