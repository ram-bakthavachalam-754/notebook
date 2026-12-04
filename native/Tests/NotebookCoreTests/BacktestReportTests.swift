import XCTest
@testable import NotebookCore

/// Runs the rules over real prices saved as Yahoo chart JSON (one file per
/// ticker, SPY.json for the market) in BACKTEST_DIR, and prints the results.
/// Skipped unless BACKTEST_DIR is set: a tool for tuning, not a check.
final class BacktestReportTests: XCTestCase {
    static func load(_ url: URL) -> [Candle] {
        guard let data = try? Data(contentsOf:url), let root = try? JSONSerialization.jsonObject(with:data) as? [String:Any],
              let result = ((root["chart"] as? [String:Any])?["result"] as? [[String:Any]])?.first, let stamps = result["timestamp"] as? [NSNumber],
              let q = ((result["indicators"] as? [String:Any])?["quote"] as? [[String:Any]])?.first else { return [] }
        func n(_ key: String, _ i: Int) -> Double? { ((q[key] as? [Any])?[i] as? NSNumber)?.doubleValue }
        return stamps.indices.compactMap { i in
            guard let c = n("close", i), let o = n("open", i), let h = n("high", i), let l = n("low", i), c > 0 else { return nil }
            return Candle(date:Date(timeIntervalSince1970:stamps[i].doubleValue), open:o, high:h, low:l, close:c, volume:n("volume", i) ?? 0)
        }
    }

    /// The rules before setups and cautions, for comparison.
    static func legacy(_ candles: [Candle]) -> [TradeSignal] {
        guard let now = TradingMath.indicators(candles) else { return [] }
        let earlier = (1...3).compactMap { TradingMath.indicators(candles, back:$0) }
        var out: [TradeSignal] = []
        if let sma200 = now.sma200 {
            if now.price > now.sma50, now.sma50 > sma200 { out.append(.init("Uptrend: price above the 50-day, 50-day above the 200-day", 1)) }
            if now.price < now.sma50, now.sma50 < sma200 { out.append(.init("Downtrend: price below the 50-day, 50-day below the 200-day", -1)) }
            if let last = earlier.last, let old200 = last.sma200 {
                if last.sma50 <= old200, now.sma50 > sma200 { out.append(.init("Golden cross: the 50-day moved above the 200-day", 2)) }
                if last.sma50 >= old200, now.sma50 < sma200 { out.append(.init("Death cross: the 50-day moved below the 200-day", -2)) }
            }
        }
        if earlier.contains(where: { $0.macd <= $0.macdSignal }), now.macd > now.macdSignal { out.append(.init("MACD crossed above its signal line", 1)) }
        if earlier.contains(where: { $0.macd >= $0.macdSignal }), now.macd < now.macdSignal { out.append(.init("MACD crossed below its signal line", -1)) }
        if now.rsi14 < 30 { out.append(.init("RSI \(Int(now.rsi14)): oversold", 1)) }
        else if earlier.contains(where: { $0.rsi14 < 30 }) { out.append(.init("RSI recovered from oversold (now \(Int(now.rsi14)))", 2)) }
        if now.rsi14 > 75 { out.append(.init("RSI \(Int(now.rsi14)): overbought", -1)) }
        if now.price > now.high20, now.volumeRatio >= 1.5 { out.append(.init("Breakout above the 20-day high on \(String(format:"%.1f", now.volumeRatio))× volume", 2)) }
        if now.price < now.low20, now.volumeRatio >= 1.5 { out.append(.init("Breakdown below the 20-day low on \(String(format:"%.1f", now.volumeRatio))× volume", -2)) }
        if let sma200 = now.sma200, now.price > sma200, now.sma20 > now.sma50, abs(now.price - now.sma20) <= now.atr14, (38...52).contains(now.rsi14) {
            out.append(.init("Pullback to the 20-day average in an uptrend", 1))
        }
        if now.price < now.bollingerLower { out.append(.init("Closed below the lower Bollinger band", 1)) }
        if now.price > now.bollingerUpper, now.rsi14 > 70 { out.append(.init("Stretched above the upper Bollinger band", -1)) }
        return out
    }

    func testReport() throws {
        guard let dir = ProcessInfo.processInfo.environment["BACKTEST_DIR"] else { throw XCTSkip("Set BACKTEST_DIR to run") }
        let files = try FileManager.default.contentsOfDirectory(at:URL(fileURLWithPath:dir), includingPropertiesForKeys:nil).filter { $0.pathExtension == "json" }
        let spy = files.first { $0.lastPathComponent == "SPY.json" }.map(Self.load)
        let all = files.filter { $0.lastPathComponent != "SPY.json" }.map(Self.load).filter { $0.count > 300 }
        func run(stop: Double = 1.5, target: Double = 4.5, hold: Int = 20, legacy: Bool = false) -> [BacktestTrade] {
            all.flatMap { TradingMath.backtest($0, market:spy, holdDays:hold, stopATR:stop, targetATR:target, signalRules:legacy ? { c, _ in Self.legacy(c) } : nil) }
        }
        func summary(_ label: String, _ t: [BacktestTrade]) -> String {
            var s = TradeStats(); t.forEach { s.add($0.r) }
            return label.padding(toLength:34, withPad:" ", startingAt:0) + String(format:"%5d  %4.0f%%  %+.3fR  %+7.1fR", s.trades, s.winRate * 100, s.averageR, s.totalR)
        }
        var grid: [String] = []
        let legacyTrades = run(legacy:true)
        grid.append(summary("OLD rules, all", legacyTrades)); grid.append(summary("OLD rules, bullish", legacyTrades.filter(\.bullish))); grid.append(summary("OLD rules, bearish", legacyTrades.filter { !$0.bullish }))
        for (stop, target, hold) in [(2.0, 3.0, 15), (2, 4, 20), (1.5, 3, 15), (2, 5, 25), (3, 4.5, 20), (1.5, 4.5, 20)] {
            let t = run(stop:stop, target:target, hold:hold)
            grid.append(summary("stop \(stop) target \(target) hold \(hold) bull", t.filter(\.bullish)))
            grid.append(summary("stop \(stop) target \(target) hold \(hold) bear", t.filter { !$0.bullish }))
        }
        let trades = run()
        for regime in ["up", "mixed", "down"] {
            grid.append(summary("market \(regime): bullish", trades.filter { $0.bullish && $0.market == regime }))
            grid.append(summary("market \(regime): bearish", trades.filter { !$0.bullish && $0.market == regime }))
        }
        for (stop, target, hold) in [(1.5, 4.5, 20), (2.0, 5.0, 20), (2.0, 6.0, 25), (1.5, 6.0, 25), (1.0, 4.0, 20)] {
            grid.append(summary("EXIT stop \(stop) target \(target) hold \(hold) bull", run(stop:stop, target:target, hold:hold).filter(\.bullish)))
        }
        func managed(_ label: String, breakeven: Double?, stall: Bool) {
            grid.append(summary("MGMT " + label, all.flatMap { TradingMath.backtest($0, market:spy, holdDays:20, stopATR:1.5, targetATR:4.5, breakevenAt:breakeven, stallExit:stall) }.filter(\.bullish)))
        }
        managed("none", breakeven:nil, stall:false); managed("breakeven at 1R", breakeven:1, stall:false); managed("breakeven at 2R", breakeven:2, stall:false); managed("stall exit", breakeven:nil, stall:true)
        let base = run(stop:1.5, target:4.5, hold:20).filter(\.bullish)
        for (k, v) in TradingMath.stats(base).sorted(by: { $0.value.trades > $1.value.trades }) { grid.append(String(format:"SIG %@  %5d  %4.0f%%  %+.3fR", k.padding(toLength:20, withPad:" ", startingAt:0), v.trades, v.winRate * 100, v.averageR)) }
        print(grid.joined(separator:"\n"))
        func line(_ label: String, _ s: TradeStats) -> String { label.padding(toLength:28, withPad:" ", startingAt:0) + String(format:"%5d  %4.0f%%  %+.3fR  %+7.1fR", s.trades, s.winRate * 100, s.averageR, s.totalR) }
        var out = ["rule                        trades   won   avg      total"]
        let stats = TradingMath.stats(trades)
        for (k, v) in stats.sorted(by: { $0.value.trades > $1.value.trades }) { out.append(line(k, v)) }
        var bull = TradeStats(), bear = TradeStats(), score: [Int:TradeStats] = [:]
        for t in trades { if t.bullish { bull.add(t.r) } else { bear.add(t.r) }; score[min(abs(t.score), 5), default:TradeStats()].add(t.r) }
        out.append(line("bullish", bull)); out.append(line("bearish", bear))
        for (k, v) in score.sorted(by: { $0.key < $1.key }) { out.append(line("score \(k)", v)) }
        out.append("switched off: \(TradingMath.losers(stats).sorted())")
        print(out.joined(separator:"\n"))
    }
}
