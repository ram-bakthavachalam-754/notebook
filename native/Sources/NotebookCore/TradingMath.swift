import Foundation

/// One trading day (or week) of prices.
public struct Candle: Sendable, Equatable {
    public var date: Date
    public var open: Double, high: Double, low: Double, close: Double, volume: Double
    public init(date: Date, open: Double, high: Double, low: Double, close: Double, volume: Double) {
        self.date = date; self.open = open; self.high = high; self.low = low; self.close = close; self.volume = volume
    }
}

/// The technical picture of one stock on its latest day.
public struct Indicators: Sendable, Equatable {
    public var price: Double
    public var sma20: Double, sma50: Double, sma200: Double?
    public var rsi14: Double, atr14: Double
    public var macd: Double, macdSignal: Double
    public var bollingerUpper: Double, bollingerLower: Double
    /// Today's volume against the 20-day average (1.0 is normal).
    public var volumeRatio: Double
    /// Shares traded a day, averaged over the 20 days before today.
    public var averageVolume: Double
    public var high52: Double, low52: Double
    /// The highest high and lowest low of the 20 days before today.
    public var high20: Double, low20: Double
    public var change5: Double, change20: Double
    public var macdHistogram: Double { macd - macdSignal }
    /// Plain values for the model's prompt and the screen.
    public var summary: [String:Any] {
        func r(_ v: Double) -> Double { (v * 100).rounded() / 100 }
        var out: [String:Any] = ["price":r(price), "sma20":r(sma20), "sma50":r(sma50), "rsi14":r(rsi14), "atr14":r(atr14), "macd":r(macd), "macdSignal":r(macdSignal),
                                 "bollingerUpper":r(bollingerUpper), "bollingerLower":r(bollingerLower), "volumeVs20DayAverage":r(volumeRatio), "averageVolume20d":averageVolume.rounded(), "high52w":r(high52), "low52w":r(low52),
                                 "changePercent5d":r(change5), "changePercent20d":r(change20)]
        if let sma200 { out["sma200"] = r(sma200) }
        return out
    }
}

/// A rule that fired, leaning bullish (positive weight) or bearish (negative),
/// or a caution that weakens ideas one way without favoring the other.
public struct TradeSignal: Sendable, Equatable {
    public var name: String
    public var weight: Int
    /// A stable name for the rule ("breakout", "pullback"), to keep score by.
    public var key: String
    /// +1 warns against bullish ideas, -1 against bearish ones, 0 for a rule.
    public var caution: Int
    public init(_ name: String, _ weight: Int, key: String = "", caution: Int = 0) { self.name = name; self.weight = weight; self.key = key; self.caution = caution }
    /// Setups carry the idea (weight 2 or more); the rest only add to one.
    public var isSetup: Bool { abs(weight) >= 2 }
}

/// The broad market (SPY): its trend and how far it has moved.
public struct MarketContext: Sendable, Equatable {
    public var uptrend: Bool, downtrend: Bool
    public var change60: Double
    public init(uptrend: Bool, downtrend: Bool, change60: Double) { self.uptrend = uptrend; self.downtrend = downtrend; self.change60 = change60 }
}

/// How a plan played out on the stock: its stop, its target or its time
/// limit, the price it ended at and the result in R (multiples of the risk:
/// +1.5 made one and a half times what the stop risked).
public struct TradeOutcome: Sendable, Equatable {
    public var result: String
    public var date: Date
    public var exit: Double
    public var r: Double
}

/// Trades, wins and R for a group of outcomes.
public struct TradeStats: Sendable, Equatable, Codable {
    public var trades = 0, wins = 0
    public var totalR = 0.0
    public init() {}
    public var averageR: Double { trades == 0 ? 0 : totalR / Double(trades) }
    public var winRate: Double { trades == 0 ? 0 : Double(wins) / Double(trades) }
    public mutating func add(_ r: Double) { trades += 1; totalR += r; if r > 0 { wins += 1 } }
}

/// One trade the rules would have taken in the past.
public struct BacktestTrade: Sendable, Equatable {
    public var date: Date
    public var bullish: Bool
    public var score: Int
    public var keys: [String]
    public var result: String
    public var r: Double
    /// The market's trend that day: "up", "down", "mixed" or "" without SPY.
    public var market: String = ""
}

/// Indicators, signal rules and position sizing. No network, no storage: the
/// app hands it prices and gets numbers back, so every rule is testable.
public enum TradingMath {
    public static func sma(_ values: [Double], _ period: Int) -> [Double?] {
        guard period > 0 else { return values.map { _ in nil } }
        var out = [Double?](repeating:nil, count:values.count), sum = 0.0
        for (i, v) in values.enumerated() {
            sum += v
            if i >= period { sum -= values[i - period] }
            if i >= period - 1 { out[i] = sum / Double(period) }
        }
        return out
    }
    /// Exponential average seeded with the simple average of the first period.
    public static func ema(_ values: [Double], _ period: Int) -> [Double?] {
        guard period > 0, values.count >= period else { return values.map { _ in nil } }
        var out = [Double?](repeating:nil, count:values.count)
        let k = 2 / Double(period + 1)
        var current = values[0..<period].reduce(0, +) / Double(period)
        out[period - 1] = current
        for i in period..<values.count { current = values[i] * k + current * (1 - k); out[i] = current }
        return out
    }
    /// Wilder's RSI.
    public static func rsi(_ closes: [Double], _ period: Int = 14) -> [Double?] {
        guard closes.count > period else { return closes.map { _ in nil } }
        var out = [Double?](repeating:nil, count:closes.count), gain = 0.0, loss = 0.0
        for i in 1...period { let d = closes[i] - closes[i - 1]; if d > 0 { gain += d } else { loss -= d } }
        gain /= Double(period); loss /= Double(period)
        func value() -> Double { loss == 0 ? 100 : 100 - 100 / (1 + gain / loss) }
        out[period] = value()
        for i in (period + 1)..<closes.count {
            let d = closes[i] - closes[i - 1]
            gain = (gain * Double(period - 1) + max(d, 0)) / Double(period)
            loss = (loss * Double(period - 1) + max(-d, 0)) / Double(period)
            out[i] = value()
        }
        return out
    }
    /// Wilder's average true range.
    public static func atr(_ candles: [Candle], _ period: Int = 14) -> [Double?] {
        guard candles.count > period else { return candles.map { _ in nil } }
        let ranges = candles.indices.map { i -> Double in
            let c = candles[i]
            guard i > 0 else { return c.high - c.low }
            let prev = candles[i - 1].close
            return max(c.high - c.low, abs(c.high - prev), abs(c.low - prev))
        }
        var out = [Double?](repeating:nil, count:candles.count)
        var current = ranges[1...period].reduce(0, +) / Double(period)
        out[period] = current
        for i in (period + 1)..<candles.count { current = (current * Double(period - 1) + ranges[i]) / Double(period); out[i] = current }
        return out
    }
    public static func macd(_ closes: [Double]) -> (line: [Double?], signal: [Double?]) {
        let fast = ema(closes, 12), slow = ema(closes, 26)
        let line = zip(fast, slow).map { f, s -> Double? in guard let f, let s else { return nil }; return f - s }
        let start = line.firstIndex { $0 != nil } ?? line.count
        let values = line[start...].compactMap { $0 }
        let signal = ema(values, 9)
        return (line, [Double?](repeating:nil, count:start) + signal)
    }

    /// The indicators on the last candle, or on an earlier one with `back`.
    /// Needs at least 60 days of history.
    public static func indicators(_ candles: [Candle], back: Int = 0) -> Indicators? {
        let candles = Array(candles.dropLast(back))
        guard candles.count >= 60 else { return nil }
        let closes = candles.map(\.close), n = candles.count - 1
        let sma20s = sma(closes, 20), sma50s = sma(closes, 50), sma200s = sma(closes, 200)
        let (line, signal) = macd(closes)
        guard let sma20 = sma20s[n], let sma50 = sma50s[n], let rsi = rsi(closes)[n], let atr = atr(candles)[n], let m = line[n], let s = signal[n] else { return nil }
        let last20 = closes[(n - 19)...n]
        let deviation = (last20.map { pow($0 - sma20, 2) }.reduce(0, +) / 20).squareRoot()
        let volumes = candles[(n - 20)..<n].map(\.volume), average = volumes.reduce(0, +) / Double(volumes.count)
        let year = candles.suffix(252), prior = candles[(n - 20)..<n]
        func change(_ days: Int) -> Double { closes[n - days] > 0 ? (closes[n] / closes[n - days] - 1) * 100 : 0 }
        return Indicators(price:closes[n], sma20:sma20, sma50:sma50, sma200:sma200s[n], rsi14:rsi, atr14:atr, macd:m, macdSignal:s,
                          bollingerUpper:sma20 + 2 * deviation, bollingerLower:sma20 - 2 * deviation,
                          volumeRatio:average > 0 ? candles[n].volume / average : 1, averageVolume:average,
                          high52:year.map(\.high).max() ?? closes[n], low52:year.map(\.low).min() ?? closes[n],
                          high20:prior.map(\.high).max() ?? closes[n], low20:prior.map(\.low).min() ?? closes[n],
                          change5:change(5), change20:change(20))
    }

    /// The market's trend from SPY's candles.
    public static func market(_ candles: [Candle]) -> MarketContext? {
        guard let ind = indicators(candles), let sma200 = ind.sma200, candles.count > 60 else { return nil }
        let closes = candles.map(\.close), n = closes.count - 1
        return MarketContext(uptrend:ind.price > sma200 && ind.sma50 > sma200, downtrend:ind.price < sma200,
                             change60:closes[n - 60] > 0 ? (closes[n] / closes[n - 60] - 1) * 100 : 0)
    }

    /// The rules that fire today, each kept only because it made money when
    /// tested (see BacktestReportTests), plus cautions: facts worth weighing
    /// that don't change the score (they cost money as score penalties).
    /// Crossovers look back a few days so a signal from yesterday's close
    /// still counts this morning.
    public static func signals(_ candles: [Candle], market: MarketContext? = nil) -> [TradeSignal] {
        guard let now = indicators(candles) else { return [] }
        let earlier = (1...3).compactMap { indicators(candles, back:$0) }
        let closes = candles.map(\.close), n = closes.count - 1
        var out: [TradeSignal] = []
        let up = now.sma200.map { now.price > now.sma50 && now.sma50 > $0 } ?? false
        let down = now.sma200.map { now.price < now.sma50 && now.sma50 < $0 } ?? false
        let atr = max(now.atr14, 0.0001)
        if up { out.append(.init("Uptrend: price above the 50-day, 50-day above the 200-day", 1, key:"uptrend")) }
        if down { out.append(.init("Downtrend: price below the 50-day, 50-day below the 200-day", -1, key:"downtrend")) }
        if let sma200 = now.sma200, let last = earlier.last, let old200 = last.sma200 {
            if last.sma50 <= old200, now.sma50 > sma200 { out.append(.init("Golden cross: the 50-day moved above the 200-day", 2, key:"goldenCross")) }
            if last.sma50 >= old200, now.sma50 < sma200 { out.append(.init("Death cross: the 50-day moved below the 200-day", -2, key:"deathCross")) }
        }
        if earlier.contains(where: { $0.macd <= $0.macdSignal }), now.macd > now.macdSignal { out.append(.init("MACD crossed above its signal line", 1, key:"macdUp")) }
        if earlier.contains(where: { $0.macd >= $0.macdSignal }), now.macd < now.macdSignal { out.append(.init("MACD crossed below its signal line", -1, key:"macdDown")) }
        if now.rsi14 < 30 { out.append(.init("RSI \(Int(now.rsi14)): oversold", 1, key:"oversold")) }
        else if earlier.contains(where: { $0.rsi14 < 30 }) { out.append(.init("RSI recovered from oversold (now \(Int(now.rsi14)))", 2, key:"oversoldBounce")) }
        if now.rsi14 > 75 { out.append(.init("RSI \(Int(now.rsi14)): overbought", -1, key:"overbought")) }
        if now.price > now.high20, now.volumeRatio >= 1.5 {
            out.append(.init("Breakout above the 20-day high on \(String(format:"%.1f", now.volumeRatio))× volume", 2, key:"breakout"))
            if now.price >= now.high52 * 0.97 { out.append(.init("At a 52-week high", 1, key:"newHigh")) }
        }
        if now.price < now.low20, now.volumeRatio >= 1.5 { out.append(.init("Breakdown below the 20-day low on \(String(format:"%.1f", now.volumeRatio))× volume", -2, key:"breakdown")) }
        if let sma200 = now.sma200, now.price > sma200, now.sma20 > now.sma50, abs(now.price - now.sma20) <= atr, (38...52).contains(now.rsi14) {
            out.append(.init("Pullback to the 20-day average in an uptrend", 1, key:"pullback"))
        }
        if now.price < now.bollingerLower { out.append(.init("Closed below the lower Bollinger band", 1, key:"belowBollinger")) }
        if now.price > now.bollingerUpper, now.rsi14 > 70 { out.append(.init("Stretched above the upper Bollinger band", -1, key:"aboveBollinger")) }
        // Strength against the market over three months.
        if let market, n >= 60, closes[n - 60] > 0 {
            let lead = (closes[n] / closes[n - 60] - 1) * 100 - market.change60
            if lead >= 10 { out.append(.init("Stronger than the market: \(String(format:"%+.0f", lead)) points over 3 months", 1, key:"strongerThanMarket")) }
            if lead <= -10 { out.append(.init("Weaker than the market: \(String(format:"%+.0f", lead)) points over 3 months", -1, key:"weakerThanMarket")) }
        }
        // Cautions, for the model and the screen.
        let stretch = (now.price - now.sma20) / atr, today = n > 0 ? (closes[n] - closes[n - 1]) / atr : 0
        if stretch > 2.5 { out.append(.init("Stretched \(String(format:"%.1f", stretch)) ATRs above the 20-day: the move may be mostly made", 0, key:"stretchedUp", caution:1)) }
        if stretch < -2.5 { out.append(.init("Stretched \(String(format:"%.1f", -stretch)) ATRs below the 20-day: the drop may be mostly made", 0, key:"stretchedDown", caution:-1)) }
        if today <= -2, now.volumeRatio >= 3 { out.append(.init("Possible selling climax: a big drop on \(String(format:"%.1f", now.volumeRatio))× volume often bounces", 0, key:"sellingClimax", caution:-1)) }
        if today >= 2, now.volumeRatio >= 3, now.rsi14 > 75 { out.append(.init("Possible blow-off: a big jump on \(String(format:"%.1f", now.volumeRatio))× volume while overbought", 0, key:"blowOff", caution:1)) }
        if let market {
            if market.downtrend { out.append(.init("The market (SPY) is below its 200-day average", 0, key:"marketDown", caution:1)) }
            if market.uptrend { out.append(.init("The market (SPY) is in an uptrend: bearish ideas fight it", 0, key:"marketUp", caution:-1)) }
        }
        return out
    }
    /// Rules add up; `disabled` rules (ones that lost money when tested)
    /// count for nothing. Cautions don't count.
    public static func score(_ signals: [TradeSignal], disabled: Set<String> = []) -> Int {
        signals.filter { !disabled.contains($0.key) }.reduce(0) { $0 + $1.weight }
    }

    /// Default levels for a trade on the underlying: the stop one and a half
    /// ATRs away, the target four and a half (risking 1 to make 3). Tested on
    /// five years of prices, this made about 60% more per trade than a stop at
    /// two ATRs and a target at three: winners were being cut short.
    public static func levels(price: Double, atr: Double, bullish: Bool) -> (stop: Double, target: Double) {
        bullish ? (price - 1.5 * atr, price + 4.5 * atr) : (price + 1.5 * atr, price - 4.5 * atr)
    }
    /// Whether a stop and target make sense for the direction: on the right
    /// sides of the price, the stop within 0.5–5 ATRs and the reward at least twice the risk.
    public static func sensible(price: Double, atr: Double, stop: Double, target: Double, bullish: Bool) -> Bool {
        let risk = bullish ? price - stop : stop - price, reward = bullish ? target - price : price - target
        return risk >= 0.5 * atr && risk <= 5 * atr && reward >= 2 * risk
    }
    /// Shares to buy: lose at most `riskPercent` of the budget if the stop is
    /// hit, spend at most `maxPositionPercent` of it, and never more than the cash.
    public static func shares(budget: Double, cash: Double, riskPercent: Double, maxPositionPercent: Double, price: Double, stop: Double) -> Int {
        let perShare = price - stop
        guard price > 0, perShare > 0 else { return 0 }
        let byRisk = budget * riskPercent / 100 / perShare, bySize = budget * maxPositionPercent / 100 / price, byCash = cash / price
        return max(0, Int(min(byRisk, bySize, byCash).rounded(.down)))
    }
    /// Contracts to buy when the whole debit can be lost: at most
    /// `maxOptionPercent` of the budget, and never more than the cash.
    public static func contracts(budget: Double, cash: Double, maxOptionPercent: Double, debit: Double) -> Int {
        let cost = debit * 100
        guard cost > 0 else { return 0 }
        return max(0, Int(min(budget * maxOptionPercent / 100, cash).rounded(.down) / cost))
    }

    // MARK: Outcomes and testing
    /// Walks daily bars after an entry until the stop or target is touched.
    /// A bar that touches both counts as the stop, and a gap past either fills
    /// at the open, so results lean conservative. nil if neither was reached.
    static func walk(_ bars: ArraySlice<Candle>, entry: Double, stop initial: Double, target: Double, bullish: Bool, breakevenAt: Double? = nil) -> (result: String, index: Int, exit: Double)? {
        var stop = initial
        let risk = abs(entry - initial)
        for i in bars.indices {
            let c = bars[i]
            // The stop moves to the entry from the bar after one R is reached.
            defer { if let breakevenAt, (bullish ? c.high - entry : entry - c.low) >= breakevenAt * risk { stop = bullish ? max(stop, entry) : min(stop, entry) } }
            if bullish {
                if c.open <= stop { return ("stop", i, c.open) }
                if c.low <= stop { return ("stop", i, stop) }
                if c.open >= target { return ("target", i, c.open) }
                if c.high >= target { return ("target", i, target) }
            } else {
                if c.open >= stop { return ("stop", i, c.open) }
                if c.high >= stop { return ("stop", i, stop) }
                if c.open <= target { return ("target", i, c.open) }
                if c.low <= target { return ("target", i, target) }
            }
        }
        return nil
    }
    static func r(entry: Double, stop: Double, exit: Double, bullish: Bool) -> Double {
        let risk = abs(entry - stop)
        guard risk > 0 else { return 0 }
        return (bullish ? exit - entry : entry - exit) / risk
    }
    /// How a plan made at `start` played out on the bars after that day:
    /// its stop, its target, or its time limit (the close of `lastDay`, a day
    /// starting at that date). nil while it's still running.
    public static func outcome(_ candles: [Candle], after start: Date, entry: Double, stop: Double, target: Double, bullish: Bool, lastDay: Date) -> TradeOutcome? {
        guard entry > 0, stop != entry else { return nil }
        let after = candles.filter { $0.date > start }
        let inTime = after.filter { $0.date < lastDay.addingTimeInterval(86400) }
        if let hit = walk(inTime[...], entry:entry, stop:stop, target:target, bullish:bullish) {
            return TradeOutcome(result:hit.result, date:inTime[hit.index].date, exit:hit.exit, r:r(entry:entry, stop:stop, exit:hit.exit, bullish:bullish))
        }
        // Past the last day: out at its close.
        guard after.count > inTime.count || (after.last.map { $0.date >= lastDay } ?? false), let last = inTime.last else { return nil }
        return TradeOutcome(result:"time", date:last.date, exit:last.close, r:r(entry:entry, stop:stop, exit:last.close, bullish:bullish))
    }
    /// The trades these rules would have taken on past prices: on each day
    /// with a setup and a score of at least `minScore`, enter at the close
    /// with the stop and target `stopATR` and `targetATR` away, out at either
    /// or after `holdDays` bars; one trade at a time. `market` is SPY's
    /// candles over the same days. `breakevenAt` (in R) moves the stop to the
    /// entry; `stallExit` leaves at half time with under a quarter R. Neither
    /// helped when tested, so the app uses neither.
    public static func backtest(_ candles: [Candle], market: [Candle]? = nil, minScore: Int = 2, holdDays: Int = 20, stopATR: Double = 1.5, targetATR: Double = 4.5,
                                breakevenAt: Double? = nil, stallExit: Bool = false,
                                signalRules: (([Candle], MarketContext?) -> [TradeSignal])? = nil) -> [BacktestTrade] {
        guard candles.count > 262 else { return [] }
        var trades: [BacktestTrade] = [], i = 260, m = 0
        while i < candles.count - 1 {
            // Enough history for the 200-day and the 52-week range, no more (for speed).
            let past = Array(candles[max(0, i - 299)...i])
            var context: MarketContext?
            if let market {
                while m + 1 < market.count, market[m + 1].date <= candles[i].date { m += 1 }
                if market[m].date <= candles[i].date { context = Self.market(Array(market[max(0, m - 299)...m])) }
            }
            let signals = signalRules?(past, context) ?? signals(past, market:context), score = score(signals)
            guard abs(score) >= minScore, let ind = indicators(past) else { i += 1; continue }
            let bullish = score > 0, entry = candles[i].close
            let levels = bullish ? (stop:entry - stopATR * ind.atr14, target:entry + targetATR * ind.atr14) : (stop:entry + stopATR * ind.atr14, target:entry - targetATR * ind.atr14)
            let end = i + holdDays
            guard end < candles.count else { break }
            var last = end
            // Going nowhere at half time: out at that close.
            if stallExit {
                let half = i + holdDays / 2
                if walk(candles[(i + 1)...half], entry:entry, stop:levels.stop, target:levels.target, bullish:bullish, breakevenAt:breakevenAt) == nil,
                   stalled(entry:entry, initialStop:levels.stop, price:candles[half].close, bullish:bullish, daysHeld:holdDays / 2, holdDays:holdDays) { last = half }
            }
            let hit = walk(candles[(i + 1)...last], entry:entry, stop:levels.stop, target:levels.target, bullish:bullish, breakevenAt:breakevenAt)
            let exit = hit?.exit ?? candles[last].close, out = hit?.index ?? last
            trades.append(BacktestTrade(date:candles[i].date, bullish:bullish, score:score, keys:signals.filter { $0.caution == 0 && ($0.weight > 0) == bullish }.map(\.key),
                                        result:hit?.result ?? "time", r:r(entry:entry, stop:levels.stop, exit:exit, bullish:bullish),
                                        market:context.map { $0.uptrend ? "up" : $0.downtrend ? "down" : "mixed" } ?? ""))
            i = out + 1
        }
        return trades
    }
    /// Results by rule, with "all" for every trade.
    public static func stats(_ trades: [BacktestTrade]) -> [String:TradeStats] {
        var out: [String:TradeStats] = ["all":TradeStats()]
        for t in trades {
            out["all"]!.add(t.r)
            for key in Set(t.keys) { out[key, default:TradeStats()].add(t.r) }
        }
        return out
    }
    /// Rules that lost money over enough tested trades, to stop counting.
    public static func losers(_ stats: [String:TradeStats], minTrades: Int = 30) -> Set<String> {
        Set(stats.filter { $0.key != "all" && $0.value.trades >= minTrades && $0.value.averageR < -0.05 }.keys)
    }

    // MARK: Plans
    /// The correlation of two stocks' daily returns over their last `days`
    /// days (1: they move together), or nil without enough history.
    public static func correlation(_ a: [Candle], _ b: [Candle], days: Int = 60) -> Double? {
        guard a.count > days, b.count > days else { return nil }
        func returns(_ c: [Candle]) -> [Double] { let s = c.suffix(days + 1).map(\.close); return zip(s.dropFirst(), s).map { $1 > 0 ? $0 / $1 - 1 : 0 } }
        let x = returns(a), y = returns(b)
        let mx = x.reduce(0, +) / Double(days), my = y.reduce(0, +) / Double(days)
        var sxy = 0.0, sxx = 0.0, syy = 0.0
        for (u, v) in zip(x, y) { sxy += (u - mx) * (v - my); sxx += (u - mx) * (u - mx); syy += (v - my) * (v - my) }
        guard sxx > 0, syy > 0 else { return nil }
        return sxy / (sxx * syy).squareRoot()
    }
    /// The option expiration for a swing trade: the first five to twelve
    /// weeks out, long enough to hold through the plan and leave before the
    /// last weeks of fast decay. Earnings don't move it: trades leave before them.
    public static func expiration(_ dates: [Date], now: Date = Date()) -> Date? {
        dates.sorted().first { let days = $0.timeIntervalSince(now) / 86400; return days >= 35 && days <= 84 }
    }
    /// Whether a held trade is going nowhere: half its time used and less
    /// than a quarter R gained.
    public static func stalled(entry: Double, initialStop: Double, price: Double, bullish: Bool, daysHeld: Int, holdDays: Int) -> Bool {
        let risk = abs(entry - initialStop)
        return risk > 0 && holdDays > 0 && daysHeld * 2 >= holdDays && (bullish ? price - entry : entry - price) < 0.25 * risk
    }
}
