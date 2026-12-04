import XCTest
@testable import NotebookCore

final class TradingMathTests: XCTestCase {
    func candles(_ closes: [Double], volume: (Int) -> Double = { _ in 1_000_000 }) -> [Candle] {
        closes.enumerated().map { i, c in Candle(date:Date(timeIntervalSince1970:Double(i) * 86400), open:c, high:c + 1, low:c - 1, close:c, volume:volume(i)) }
    }

    func testAverages() {
        XCTAssertEqual(TradingMath.sma([1, 2, 3, 4, 5], 3).compactMap { $0 }, [2, 3, 4])
        let ema = TradingMath.ema([1, 2, 3, 4, 5], 3)
        XCTAssertNil(ema[1]); XCTAssertEqual(ema[2], 2); XCTAssertEqual(ema[3], 3); XCTAssertEqual(ema[4], 4)
    }

    func testRSI() {
        let rising = (0..<30).map { Double($0) }
        XCTAssertEqual(TradingMath.rsi(rising).last!, 100)
        let falling = rising.reversed().map { $0 }
        XCTAssertEqual(TradingMath.rsi(falling).last!!, 0, accuracy:0.001)
        // Equal ups and downs sit at 50.
        let zigzag = (0..<40).map { $0 % 2 == 0 ? 10.0 : 11.0 }
        XCTAssertEqual(TradingMath.rsi(zigzag).last!!, 50, accuracy:5)
    }

    func testATRIsTheDailyRange() {
        let flat = candles(Array(repeating:100, count:30))
        XCTAssertEqual(TradingMath.atr(flat).last!!, 2, accuracy:0.0001)
    }

    func testAverageVolumeIsTheTwentyDaysBeforeToday() {
        // 209K a day for the last 20 days, and a spike today that mustn't count.
        let bars = candles(Array(repeating:100, count:80), volume:{ $0 == 79 ? 5_000_000 : $0 >= 59 ? 209_000 : 2_000_000 })
        XCTAssertEqual(TradingMath.indicators(bars)!.averageVolume, 209_000, accuracy:0.5)
    }

    func testIndicatorsNeedHistory() {
        XCTAssertNil(TradingMath.indicators(candles(Array(repeating:10, count:59))))
        let ind = TradingMath.indicators(candles((0..<260).map { 50 + Double($0) * 0.5 }))!
        XCTAssertEqual(ind.price, 179.5)
        XCTAssertNotNil(ind.sma200)
        XCTAssertGreaterThan(ind.sma20, ind.sma50)
        XCTAssertGreaterThan(ind.change20, 0)
    }

    func testUptrendAndBreakout() {
        // A steady rise, a pause, then a jump through the range on triple volume.
        var closes = (0..<230).map { 50 + Double($0) * 0.4 }
        closes += Array(repeating:closes.last!, count:25)
        closes.append(closes.last! + 6)
        let signals = TradingMath.signals(candles(closes) { $0 == closes.count - 1 ? 3_000_000 : 1_000_000 })
        XCTAssertTrue(signals.contains { $0.name.hasPrefix("Uptrend") })
        XCTAssertTrue(signals.contains { $0.name.hasPrefix("Breakout") })
        XCTAssertGreaterThan(TradingMath.score(signals), 0)
    }

    func testDowntrendIsBearish() {
        let closes = (0..<260).map { 200 - Double($0) * 0.5 }
        let signals = TradingMath.signals(candles(closes))
        XCTAssertTrue(signals.contains { $0.name.hasPrefix("Downtrend") })
        XCTAssertLessThan(TradingMath.score(signals.filter { !$0.name.hasPrefix("RSI") && !$0.name.contains("Bollinger") }), 0)
    }

    func testLevelsAndSensible() {
        let long = TradingMath.levels(price:100, atr:2, bullish:true)
        XCTAssertEqual(long.stop, 97); XCTAssertEqual(long.target, 109)
        XCTAssertTrue(TradingMath.sensible(price:100, atr:2, stop:97, target:109, bullish:true))
        XCTAssertFalse(TradingMath.sensible(price:100, atr:2, stop:101, target:106, bullish:true), "stop above the price")
        XCTAssertFalse(TradingMath.sensible(price:100, atr:2, stop:96, target:106, bullish:true), "reward under twice the risk")
        XCTAssertFalse(TradingMath.sensible(price:100, atr:2, stop:80, target:150, bullish:true), "stop ten ATRs away")
        let short = TradingMath.levels(price:100, atr:2, bullish:false)
        XCTAssertTrue(TradingMath.sensible(price:100, atr:2, stop:short.stop, target:short.target, bullish:false))
    }

    func testSizing() {
        // $10k, 1% risk = $100; $4 to the stop = 25 shares; 20% cap = $2,000 = 20 shares.
        XCTAssertEqual(TradingMath.shares(budget:10_000, cash:10_000, riskPercent:1, maxPositionPercent:20, price:100, stop:96), 20)
        XCTAssertEqual(TradingMath.shares(budget:10_000, cash:10_000, riskPercent:1, maxPositionPercent:50, price:100, stop:96), 25)
        XCTAssertEqual(TradingMath.shares(budget:10_000, cash:500, riskPercent:1, maxPositionPercent:50, price:100, stop:96), 5)
        XCTAssertEqual(TradingMath.shares(budget:10_000, cash:10_000, riskPercent:1, maxPositionPercent:20, price:100, stop:100), 0)
        // 5% of $10k = $500: two contracts at $2.40, none at $6.
        XCTAssertEqual(TradingMath.contracts(budget:10_000, cash:10_000, maxOptionPercent:5, debit:2.4), 2)
        XCTAssertEqual(TradingMath.contracts(budget:10_000, cash:10_000, maxOptionPercent:5, debit:6), 0)
        XCTAssertEqual(TradingMath.contracts(budget:10_000, cash:300, maxOptionPercent:5, debit:1), 3)
    }

    func testScoreSkipsCautionsAndSwitchedOffRules() {
        let bull = [TradeSignal("Uptrend", 1, key:"uptrend"), TradeSignal("Breakout", 2, key:"breakout")]
        XCTAssertEqual(TradingMath.score(bull), 3)
        XCTAssertEqual(TradingMath.score(bull + [TradeSignal("Stretched", 0, key:"stretchedUp", caution:1)]), 3, "cautions inform, they don't score")
        XCTAssertEqual(TradingMath.score(bull, disabled:["breakout"]), 1)
    }

    func testSellingClimaxWarnsAgainstShorting() {
        // A long slide, then a big drop on five times the volume.
        var closes = (0..<260).map { 200 - Double($0) * 0.3 }
        closes.append(closes.last! - 9)
        let signals = TradingMath.signals(candles(closes) { $0 == closes.count - 1 ? 5_000_000 : 1_000_000 })
        XCTAssertTrue(signals.contains { $0.key == "sellingClimax" && $0.caution == -1 })
    }

    func testMarketContext() {
        let rising = candles((0..<260).map { 100 + Double($0) * 0.2 })
        let market = TradingMath.market(rising)!
        XCTAssertTrue(market.uptrend); XCTAssertFalse(market.downtrend)
        XCTAssertGreaterThan(market.change60, 0)
        // A stock falling while the market rises is weaker than it, and bearish ideas get a caution.
        let signals = TradingMath.signals(candles((0..<260).map { 200 - Double($0) * 0.3 }), market:market)
        XCTAssertTrue(signals.contains { $0.key == "weakerThanMarket" })
        XCTAssertTrue(signals.contains { $0.key == "marketUp" && $0.caution == -1 })
    }

    func testOutcome() {
        let start = Date(timeIntervalSince1970:0)
        func bar(_ day: Int, _ low: Double, _ high: Double, close: Double? = nil) -> Candle {
            Candle(date:Date(timeIntervalSince1970:Double(day) * 86400), open:(low + high) / 2, high:high, low:low, close:close ?? (low + high) / 2, volume:1)
        }
        let lastDay = Date(timeIntervalSince1970:10 * 86400)
        // Target first: +1.5R.
        let won = TradingMath.outcome([bar(1, 99, 101), bar(2, 100, 106.5)], after:start, entry:100, stop:96, target:106, bullish:true, lastDay:lastDay)!
        XCTAssertEqual(won.result, "target"); XCTAssertEqual(won.r, 1.5, accuracy:0.001)
        // A bar touching both counts as the stop.
        XCTAssertEqual(TradingMath.outcome([bar(1, 95, 107)], after:start, entry:100, stop:96, target:106, bullish:true, lastDay:lastDay)?.result, "stop")
        // A gap down past the stop fills at the open.
        let gap = Candle(date:Date(timeIntervalSince1970:86400), open:94, high:95, low:93, close:94, volume:1)
        XCTAssertEqual(TradingMath.outcome([gap], after:start, entry:100, stop:96, target:106, bullish:true, lastDay:lastDay)!.r, -1.5, accuracy:0.001)
        // Bearish: target below.
        XCTAssertEqual(TradingMath.outcome([bar(1, 93, 99)], after:start, entry:100, stop:104, target:94, bullish:false, lastDay:lastDay)?.result, "target")
        // Still running, then out at the last day's close.
        XCTAssertNil(TradingMath.outcome([bar(1, 99, 101)], after:start, entry:100, stop:96, target:106, bullish:true, lastDay:lastDay))
        let late = TradingMath.outcome([bar(1, 99, 101), bar(10, 101, 103, close:102), bar(11, 101, 103)], after:start, entry:100, stop:96, target:106, bullish:true, lastDay:lastDay)!
        XCTAssertEqual(late.result, "time"); XCTAssertEqual(late.r, 0.5, accuracy:0.001)
        // The alert's own day doesn't count.
        XCTAssertNil(TradingMath.outcome([bar(0, 90, 110)], after:start, entry:100, stop:96, target:106, bullish:true, lastDay:lastDay))
    }

    func testBacktestTakesOneTradeAtATime() {
        // A rising stock with regular pullbacks and breakouts.
        let closes = (0..<700).map { 50 + Double($0) * 0.15 + 4 * sin(Double($0) / 6) }
        let bars = candles(closes) { $0 % 13 == 0 ? 2_500_000 : 1_000_000 }
        let trades = TradingMath.backtest(bars)
        XCTAssertFalse(trades.isEmpty)
        XCTAssertTrue(zip(trades, trades.dropFirst()).allSatisfy { $0.date < $1.date })
        let stats = TradingMath.stats(trades)
        XCTAssertEqual(stats["all"]?.trades, trades.count)
        for t in trades { XCTAssertTrue(t.keys.allSatisfy { stats[$0] != nil }) }
        var losing = TradeStats(); for _ in 0..<40 { losing.add(-0.5) }
        var winning = TradeStats(); for _ in 0..<40 { winning.add(0.4) }
        var few = TradeStats(); few.add(-1)
        XCTAssertEqual(TradingMath.losers(["all":losing, "a":losing, "b":winning, "c":few]), ["a"])
    }

    func testCorrelationExpirationAndStall() {
        let a = candles((0..<80).map { 100 + Double($0 % 7) })
        XCTAssertEqual(TradingMath.correlation(a, a)!, 1, accuracy:0.0001)
        let mirror = candles((0..<80).map { 100 - Double($0 % 7) })
        XCTAssertLessThan(TradingMath.correlation(a, mirror)!, -0.9)
        XCTAssertNil(TradingMath.correlation(Array(a.prefix(30)), a))
        let now = Date(timeIntervalSince1970:0), day = 86400.0
        XCTAssertEqual(TradingMath.expiration([20, 35, 49].map { Date(timeIntervalSince1970:$0 * day) }, now:now), Date(timeIntervalSince1970:35 * day))
        XCTAssertNil(TradingMath.expiration([10, 90].map { Date(timeIntervalSince1970:$0 * day) }, now:now))
        XCTAssertTrue(TradingMath.stalled(entry:100, initialStop:96, price:100.5, bullish:true, daysHeld:8, holdDays:15))
        XCTAssertFalse(TradingMath.stalled(entry:100, initialStop:96, price:100.5, bullish:true, daysHeld:5, holdDays:15))
        XCTAssertFalse(TradingMath.stalled(entry:100, initialStop:96, price:102, bullish:true, daysHeld:8, holdDays:15))
    }
}
