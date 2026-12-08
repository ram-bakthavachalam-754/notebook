import Foundation
import UserNotifications
import NotebookCore

/// One alert and what became of it: the plan (what to buy, stop, target),
/// then either your trade, once you say you bought it, or why it ended
/// without one ("passed": skipped, stop, target, time or stale). Stored as a
/// "trading" record so it syncs.
struct TradeIdea: Identifiable {
    var raw: [String:Any]
    var id: String { raw["id"] as? String ?? "" }
    func text(_ key: String) -> String { raw[key] as? String ?? "" }
    func number(_ key: String) -> Double { (raw[key] as? NSNumber)?.doubleValue ?? 0 }
    var ticker: String { text("ticker") }
    var bullish: Bool { raw["bullish"] as? Bool ?? true }
    /// "stock", "call", "put", "callSpread" or "putSpread".
    var vehicle: String { text("vehicle") }
    var isOption: Bool { vehicle != "stock" }
    var multiplier: Double { isOption ? 100 : 1 }
    var legs: [[String:Any]] { raw["legs"] as? [[String:Any]] ?? [] }
    func strings(_ key: String) -> [String] { raw[key] as? [String] ?? [] }
    var real: [String:Any]? { raw["real"] as? [String:Any] }
    /// Still to do: buy it, or skip it.
    var pending: Bool { real == nil && text("passed").isEmpty }
    /// You bought it and haven't sold yet; Notebook tells you when to sell.
    var realOpen: Bool { real?["status"] as? String == "open" }
    /// Watched: waiting for you to buy, or waiting to be sold.
    var open: Bool { pending || realOpen }
    /// One or two words for the list: Buy, Holding, Sold, Skipped, Missed.
    var status: String {
        if pending { return "Buy" }
        if realOpen { return "Holding" }
        if real != nil { return "Sold" }
        return text("passed") == "skipped" ? "Skipped" : "Missed"
    }
    var created: Date { ISO8601DateFormatter().date(from:text("createdAt")) ?? .distantPast }
    var symbols: [String] { [ticker] + legs.compactMap { $0["symbol"] as? String } }
    /// "Buy 20 shares" or "Buy 2 NVDA Nov 21 $185/$195 call spreads".
    var action: String {
        let quantity = Int(number("quantity"))
        guard isOption else { return "Buy \(quantity) share\(quantity == 1 ? "" : "s")" }
        let strikes = legs.compactMap { ($0["strike"] as? NSNumber)?.doubleValue }.map { "$" + $0.formatted(.number.precision(.fractionLength(0...2))) }.joined(separator:"/")
        let expiry = (legs.first?["expiration"] as? String).flatMap(TradingModel.day.date).map { $0.formatted(.dateTime.month(.abbreviated).day()) } ?? ""
        let kind = ["call":"call", "put":"put", "callSpread":"call spread", "putSpread":"put spread"][vehicle] ?? vehicle
        return "Buy \(quantity) \(ticker) \(expiry) \(strikes) \(kind)\(quantity == 1 ? "" : "s")"
    }
    /// A spread has two legs, priced one by one when you log it.
    var isSpread: Bool { legs.count > 1 }
    /// "$65 put", for naming a spread's leg.
    func legName(_ leg: [String:Any]) -> String {
        "$" + ((leg["strike"] as? NSNumber)?.doubleValue ?? 0).formatted(.number.precision(.fractionLength(0...2))) + " " + (leg["type"] as? String ?? "")
    }
    /// +1 for the leg bought, -1 for the leg sold: the net price is the sum of each leg's price times this.
    func legSign(_ leg: [String:Any]) -> Double { leg["side"] as? String == "sell" ? -1 : 1 }
    /// How the plan played out on the stock, bought or not: "result"
    /// (stop, target or time), "r" (multiples of the risk), "date", "exit".
    var outcome: [String:Any]? { raw["outcome"] as? [String:Any] }
    var outcomeR: Double? { (outcome?["r"] as? NSNumber)?.doubleValue }
    /// The stop the plan started with; a held trade's stop moves to
    /// breakeven once it's up one R.
    var initialStop: Double { (raw["initialStop"] as? NSNumber)?.doubleValue ?? number("stop") }
    /// The rules behind it ("breakout", "pullback"), for the scorecard.
    var setups: [String] { strings("setups") }
    var holdDays: Int { (raw["holdDays"] as? NSNumber)?.intValue ?? 20 }
    /// A spread's width, its most value per share.
    var spreadWidth: Double? {
        let strikes = legs.compactMap { ($0["strike"] as? NSNumber)?.doubleValue }
        return isSpread && strikes.count == 2 ? abs(strikes[0] - strikes[1]) : nil
    }
    var vehicleLabel: String { ["stock":"Shares", "call":"Call", "put":"Put", "callSpread":"Call spread", "putSpread":"Put spread"][vehicle] ?? vehicle }
    /// Profit or loss on your trade at a unit value.
    func profit(_ trade: [String:Any], at value: Double?) -> Double? {
        guard let price = (trade["price"] as? NSNumber)?.doubleValue, let quantity = (trade["quantity"] as? NSNumber)?.doubleValue else { return nil }
        let exit = (trade["closePrice"] as? NSNumber)?.doubleValue ?? value
        return exit.map { ($0 - price) * quantity * multiplier }
    }
}

/// The rules tested on past prices: results for every trade, by rule, by
/// direction and by score.
struct BacktestSummary: Codable {
    var date: Date
    var stocks: Int
    var stats: [String:TradeStats]
    var bullish: TradeStats, bearish: TradeStats
    var byScore: [String:TradeStats]
}

/// A note from the last research run: why a stock was or wasn't an idea.
struct ResearchNote: Identifiable, Codable, Hashable {
    var ticker: String
    var text: String
    var id: String { ticker + text }
}

/// Trading: a budget, a watchlist and daily research that turns technical
/// signals, earnings dates and headlines into stock and defined-risk option
/// alerts, sized by your risk rules: what to buy, then when to sell what you
/// bought. While Notebook is open and unlocked on the Mac it watches prices
/// during market hours and sends notifications.
@MainActor final class TradingModel: ObservableObject {
    @Published private(set) var ideas: [TradeIdea] = []
    @Published private(set) var settings: [String:Any] = TradingModel.defaults
    @Published private(set) var quotes: [String:YahooFinance.Quote] = [:]
    @Published private(set) var researching = false
    @Published private(set) var progress = ""
    @Published private(set) var notes: [ResearchNote] = []
    @Published private(set) var lastResearch: Date?
    @Published private(set) var lastCheck: Date?
    @Published var error: String?
    /// Setups looked at closely and passed on, followed to see whether passing was right.
    @Published private(set) var candidates: [TradeIdea] = []
    /// The rules tested on past prices; rules that lost money stop counting.
    @Published private(set) var backtest: BacktestSummary?
    @Published private(set) var backtesting = ""
    /// The market's trend at the last research.
    @Published private(set) var market: MarketContext?
    /// Ticker pages' price history and headlines, kept for this session.
    var pages: [String:(candles: [Candle], headlines: [[String:String]])] = [:]
    /// Why each stock from the last scan was on it, for the model and the notes.
    private var scanReasons: [String:String] = [:]
    /// For opening headlines in the News reader.
    var notebookModel: NotebookModel? { notebook }
    /// Stocks in Finance, set by the app; researched along with the watchlist.
    var heldTickers: [String] = []
    /// Finance, set by the app: trades you log here are recorded there too.
    weak var finance: FinanceModel?
    private weak var notebook: NotebookModel?
    private let store: RecordStore
    private var loop: Task<Void,Never>?
    private let alerts = TradingAlerts()
    /// Your Robinhood login, for real-time quotes and option chains.
    let robinhood: RobinhoodLink
    private var cacheURL: URL { store.url.deletingLastPathComponent().appendingPathComponent("trading-cache.json") }

    static let defaults: [String:Any] = ["budget":10_000, "riskPercent":1, "maxPositionPercent":20, "maxOptionPercent":5, "maxRiskPercent":10, "minVolume":1_000_000, "minMarketCap":2_000_000_000, "options":true, "scan":true, "notify":true, "watchlist":[String]()]
    /// Setups looked at closely in one run (each costs a news search and an AI call).
    static let closerLooksPerRun = 8
    /// Research times, in minutes after midnight New York time, whatever this
    /// Mac's time zone: 15 minutes after the open, when option quotes are
    /// live, and 30 minutes before the close, when the day's bar is nearly final.
    static let researchTimes = [9 * 60 + 45, 15 * 60 + 30]
    /// 209K, 1.5M, 2B.
    static func compact(_ value: Double) -> String { value.formatted(.number.notation(.compactName).precision(.fractionLength(0...1))) }
    static let newYork = TimeZone(identifier:"America/New_York")!
    static let day: DateFormatter = { let f = DateFormatter(); f.locale = Locale(identifier:"en_US_POSIX"); f.timeZone = newYork; f.dateFormat = "yyyy-MM-dd"; return f }()

    init(notebook: NotebookModel) {
        self.notebook = notebook; store = notebook.store; robinhood = notebook.robinhood
        loadCache()
        reload()
    }

    // MARK: Records
    func reload() {
        guard notebook?.canOpen("trading") == true else { ideas = []; return }
        let rows = (try? store.records("trading")) ?? []
        if let saved = rows.filter({ $0["type"] as? String == "settings" }).max(by: { ($0["modifiedAt"] as? String ?? "") < ($1["modifiedAt"] as? String ?? "") }) {
            settings = Self.defaults.merging(saved) { _, new in new }
        }
        ideas = rows.filter { $0["type"] as? String == "idea" && $0["_syncConflict"] as? Bool != true }.map { TradeIdea(raw:$0) }.sorted { $0.created > $1.created }
        candidates = rows.filter { $0["type"] as? String == "candidate" && $0["_syncConflict"] as? Bool != true }.map { TradeIdea(raw:$0) }.sorted { $0.created > $1.created }
    }
    func setting(_ key: String) -> Double { (settings[key] as? NSNumber)?.doubleValue ?? (Self.defaults[key] as? NSNumber)?.doubleValue ?? 0 }
    func flag(_ key: String) -> Bool { settings[key] as? Bool ?? Self.defaults[key] as? Bool ?? false }
    var watchlist: [String] { settings["watchlist"] as? [String] ?? [] }
    func saveSettings(_ changes: [String:Any]) {
        guard notebook?.canOpen("trading") == true else { return }
        var record: [String:Any] = (try? store.records("trading", entity:"settings").first) ?? ["id":"settings"]
        for (key, value) in changes { record[key] = value }
        record["type"] = "settings"; record["modifiedAt"] = ISO8601DateFormatter().string(from:Date())
        do { try store.save(kind:"trading", record:record, resolve:true); reload(); Task { await notebook?.sync() } } catch { self.error = error.localizedDescription }
        if changes["notify"] as? Bool == true { alerts.authorize() }
    }
    func addToWatchlist(_ text: String) {
        let symbols = text.uppercased().split(whereSeparator: { $0 == "," || $0 == " " || $0 == "\n" }).map(String.init)
            .filter { $0.count <= 10 && $0.allSatisfy { $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" } }
        let list = watchlist + symbols.filter { !watchlist.contains($0) }
        if list != watchlist { saveSettings(["watchlist":Array(NSOrderedSet(array:list)) as? [String] ?? list]); Task { await refreshQuotes(list) } }
    }
    func removeFromWatchlist(_ ticker: String) { saveSettings(["watchlist":watchlist.filter { $0 != ticker }]) }
    private func save(_ idea: TradeIdea) {
        var record = idea.raw; record["modifiedAt"] = ISO8601DateFormatter().string(from:Date())
        do { try store.save(kind:"trading", record:record); reload(); Task { await notebook?.sync() } } catch { self.error = error.localizedDescription }
    }
    func delete(_ idea: TradeIdea) {
        var unlinked = idea; unlinked.raw["real"] = nil; syncFinance(unlinked, was:idea)
        do { try store.delete(kind:"trading", record:idea.raw); reload(); Task { await notebook?.sync() } } catch { self.error = error.localizedDescription }
    }
    func idea(_ id: String?) -> TradeIdea? { ideas.first { $0.id == id } }
    func locked() { loop?.cancel(); loop = nil; ideas = []; quotes = [:] }

    // MARK: Taking and closing trades
    /// You bought it for real: how many and at what price per share (or per contract share).
    /// `account` is the Finance account to record it in ("" for none). For a
    /// spread, `legPrices` are each leg's price in the order of `legs`;
    /// `price` is still the net, which profit and risk use.
    func recordReal(_ idea: TradeIdea, quantity: Double, price: Double, legPrices: [Double]? = nil, account: String) {
        var idea = idea, real: [String:Any] = ["status":"open", "quantity":quantity, "price":price, "openedAt":ISO8601DateFormatter().string(from:Date())]
        real["legPrices"] = legPrices
        // Where the stock was, for the breakeven stop: an option's price isn't the stock's.
        if let underlying = quotes[idea.ticker]?.price { real["underlying"] = underlying }
        if !account.isEmpty { real["financeAccount"] = account; saveSettings(["financeAccount":account]) }
        idea.raw["real"] = real
        save(idea); syncFinance(idea)
    }
    func closeReal(_ idea: TradeIdea, price: Double, legPrices: [Double]? = nil) {
        guard var real = idea.real else { return }
        var idea = idea
        real["status"] = "closed"; real["closePrice"] = price; real["closedAt"] = ISO8601DateFormatter().string(from:Date())
        real["closeLegPrices"] = legPrices
        idea.raw["real"] = real; save(idea); syncFinance(idea)
    }
    /// Fix a logged trade: how many you bought, what you paid, once sold what
    /// you sold for, and the Finance account it's recorded in. The dates stay.
    /// Leg prices left out are kept unless the net they made up changed.
    func editReal(_ idea: TradeIdea, quantity: Double, price: Double, closePrice: Double?, legPrices: [Double]? = nil, closeLegPrices: [Double]? = nil, account: String) {
        guard var real = idea.real else { return }
        let before = idea
        var idea = idea
        func number(_ key: String) -> Double? { (real[key] as? NSNumber)?.doubleValue }
        if let legPrices { real["legPrices"] = legPrices } else if number("price") != price { real["legPrices"] = nil }
        real["quantity"] = quantity; real["price"] = price
        if let closePrice, !idea.realOpen {
            if let closeLegPrices { real["closeLegPrices"] = closeLegPrices } else if number("closePrice") != closePrice { real["closeLegPrices"] = nil }
            real["closePrice"] = closePrice
        }
        real["financeAccount"] = account.isEmpty ? nil : account
        idea.raw["real"] = real; save(idea); syncFinance(idea, was:before)
    }

    // MARK: Finance
    /// Accounts in Finance a trade can be recorded in.
    var financeAccounts: [FinanceRow] { finance?.rows("accounts") ?? [] }
    /// The account a new buy goes to: the one used last, else one named
    /// Robinhood, else the first brokerage account, else none.
    var defaultFinanceAccount: String {
        let accounts = financeAccounts
        if let last = settings["financeAccount"] as? String, accounts.contains(where: { $0.id == last }) { return last }
        return (accounts.first { $0.name.localizedCaseInsensitiveContains("robinhood") } ?? accounts.first { $0.text("type") == "brokerage" })?.id ?? ""
    }
    /// What Finance holds for this trade: the stock, or the option contract.
    /// Spreads have a short leg, which Finance can't hold, so they stay out.
    func financeSymbol(_ idea: TradeIdea) -> String? {
        switch idea.vehicle {
        case "stock": idea.ticker
        case "call", "put": idea.legs.first?["symbol"] as? String
        default: nil
        }
    }
    /// Finance's transactions for a trade: a buy, and a sell once sold, in the
    /// trade's account. Kept in step when the trade is edited or deleted;
    /// `was` is the trade before the change, to find what Finance had.
    private func syncFinance(_ idea: TradeIdea, was before: TradeIdea? = nil) {
        guard let finance else { return }
        let real = idea.real ?? [:]
        let account = real["financeAccount"] as? String ?? "", symbol = financeSymbol(idea)
        func number(_ key: String) -> Double { (real[key] as? NSNumber)?.doubleValue ?? 0 }
        func date(_ key: String) -> String {
            let f = DateFormatter(); f.locale = Locale(identifier:"en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"
            return f.string(from:(real[key] as? String).flatMap(ISO8601DateFormatter().date) ?? Date())
        }
        let transactions = finance.rows("transactions")
        var ids = (before ?? idea).real?["financeTransactions"] as? [String:String] ?? [:]
        var changed = false
        for side in ["buy", "sell"] {
            let existing = ids[side].flatMap { id in transactions.first { $0.id == id } }
            let wanted = !account.isEmpty && symbol != nil && idea.real != nil && (side == "buy" || !idea.realOpen)
            guard wanted, let symbol else {
                if let existing { finance.saveTransaction(existing, deleting:true) }
                if ids.removeValue(forKey:side) != nil { changed = true }
                continue
            }
            let stamp = ISO8601DateFormatter().string(from:Date())
            var row = existing ?? FinanceRow(raw:["id":UUID().uuidString.lowercased(), "createdAt":stamp])
            row.raw["accountId"] = account; row.raw["ticker"] = symbol; row.raw["type"] = side
            row.raw["quantity"] = number("quantity"); row.raw["pricePerShare"] = number(side == "buy" ? "price" : "closePrice")
            row.raw["date"] = date(side == "buy" ? "openedAt" : "closedAt")
            if existing == nil { row.raw["notes"] = "From a Trading alert" }
            if finance.saveTransaction(row), ids[side] != row.id { ids[side] = row.id; changed = true }
        }
        // Remember them on the trade as saved now (its sync heads moved on).
        if changed, var linked = self.idea(idea.id), var real = linked.real {
            real["financeTransactions"] = ids.isEmpty ? nil : ids
            linked.raw["real"] = real; save(linked)
        }
        if let message = finance.error { error = "Finance: " + message; finance.error = nil }
    }
    /// You're not taking it (or it ran out): it leaves your to-do list.
    func pass(_ idea: TradeIdea, reason: String = "skipped") {
        guard idea.pending else { return }
        var idea = idea; idea.raw["passed"] = reason; save(idea)
    }

    // MARK: Account
    /// What's left of the budget to put into new trades: the budget, plus
    /// closed trades' results, less what open trades cost.
    var cash: Double {
        ideas.reduce(setting("budget")) { cash, idea in
            guard let real = idea.real, let price = (real["price"] as? NSNumber)?.doubleValue, let quantity = (real["quantity"] as? NSNumber)?.doubleValue else { return cash }
            return idea.realOpen ? cash - price * quantity * idea.multiplier : cash + (idea.profit(real, at:nil) ?? 0)
        }
    }
    /// Free cash less what waiting alerts would cost, so the alerts on your
    /// list never add up to more than you have.
    var available: Double { cash - ideas.filter(\.pending).reduce(0) { $0 + $1.number("quantity") * $1.number("unitCost") * $1.multiplier } }
    /// What one alert or trade can lose: to its stop for shares, everything paid for options.
    func risk(_ idea: TradeIdea) -> Double {
        let quantity = (idea.real?["quantity"] as? NSNumber)?.doubleValue ?? idea.number("quantity")
        let paid = (idea.real?["price"] as? NSNumber)?.doubleValue ?? idea.number("unitCost")
        return idea.isOption ? quantity * paid * 100 : max(0, quantity * (paid - idea.number("stop")))
    }
    /// What everything you hold and every waiting alert could lose together.
    var openRisk: Double { ideas.filter(\.open).reduce(0) { $0 + risk($1) } }
    var riskLimit: Double { setting("budget") * setting("maxRiskPercent") / 100 }
    var riskRoom: Double { max(0, riskLimit - openRisk) }
    var realProfit: (closed: Double, open: Double) {
        ideas.reduce((0.0, 0.0)) { sum, idea in
            guard let real = idea.real, let p = idea.profit(real, at:value(idea)) else { return sum }
            return idea.realOpen ? (sum.0, sum.1 + p) : (sum.0 + p, sum.1)
        }
    }
    /// Your closed trades: how many, how many made money.
    var record: (trades: Int, wins: Int) {
        let closed = ideas.filter { $0.real != nil && !$0.realOpen }
        return (closed.count, closed.filter { ($0.profit($0.real!, at:nil) ?? 0) > 0 }.count)
    }
    /// The current value of one share or one contract share of the idea.
    func value(_ idea: TradeIdea) -> Double? {
        guard idea.isOption else { return quotes[idea.ticker]?.price }
        var total = 0.0
        for leg in idea.legs {
            guard let symbol = leg["symbol"] as? String else { return nil }
            var mark = quotes[symbol]?.mark
            // After expiration a contract is worth what it's in the money.
            if expired(leg), let underlying = quotes[idea.ticker]?.price, let strike = (leg["strike"] as? NSNumber)?.doubleValue {
                mark = leg["type"] as? String == "call" ? max(0, underlying - strike) : max(0, strike - underlying)
            }
            guard let mark else { return nil }
            total += leg["side"] as? String == "sell" ? -mark : mark
        }
        return max(0, total)
    }
    private func expired(_ leg: [String:Any]) -> Bool { (leg["expiration"] as? String ?? "9") < Self.day.string(from:Date()) }

    // MARK: Watching
    /// Starts watching on this device: research once each trading morning and
    /// prices every five minutes while the market is open. Paused while locked.
    func start() {
        guard loop == nil else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.tick()
                try? await Task.sleep(for:.seconds(60))
            }
        }
    }
    var marketHours: Bool {
        var calendar = Calendar(identifier:.gregorian); calendar.timeZone = Self.newYork
        let parts = calendar.dateComponents([.weekday, .hour, .minute], from:Date())
        let minutes = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
        return (2...6).contains(parts.weekday ?? 1) && (9 * 60 + 30..<16 * 60 + 5).contains(minutes)
    }
    /// Due when the latest research time today has passed since the last run.
    var researchDue: Bool {
        guard marketHours, let last = Self.researchSlots(Date()).last(where: { $0 <= Date() }) else { return false }
        return (lastResearch ?? .distantPast) < last
    }
    /// Today's research times as dates (New York days and hours).
    static func researchSlots(_ date: Date) -> [Date] {
        var calendar = Calendar(identifier:.gregorian); calendar.timeZone = newYork
        return researchTimes.compactMap { calendar.date(bySettingHour:$0 / 60, minute:$0 % 60, second:0, of:date) }
    }
    /// "6:45 AM and 12:30 PM" in this Mac's time zone.
    static var researchTimesHere: String { researchSlots(Date()).map { $0.formatted(date:.omitted, time:.shortened) }.joined(separator:" and ") }
    private func tick() async {
        guard let notebook, notebook.canOpen("trading"), !notebook.agent.kidMode else { return }
        if researchDue, !researching { await research() }
        if marketHours, Date().timeIntervalSince(lastCheck ?? .distantPast) >= 5 * 60 { await check() }
    }
    /// Names, earnings dates and option quotes come from Yahoo; with Robinhood
    /// connected, stock prices are replaced by its real-time quotes.
    func refreshQuotes(_ symbols: [String]) async {
        async let yahoo = YahooFinance.quotes(symbols)
        async let live = robinhood.stockQuotes(symbols.filter { !YahooFinance.isOption($0) })
        let (found, realtime) = await (yahoo, live)
        for (symbol, quote) in found { quotes[symbol] = quote }
        for (symbol, q) in realtime {
            var quote = quotes[symbol] ?? YahooFinance.Quote(price:q.price, changePercent:0, bid:0, ask:0, name:symbol, marketState:"", earnings:nil)
            quote.price = q.price; quote.bid = q.bid; quote.ask = q.ask; quote.source = "Robinhood"
            let yahoo = found[symbol].map { (day:q.tradeDay, close:$0.price / (1 + $0.changePercent / 100)) }
            let change = q.dayChange(known:yahoo) ?? 0
            quote.changePercent = q.price - change > 0 ? change / (q.price - change) * 100 : 0
            quotes[symbol] = quote
        }
        // Option legs Robinhood knows: its live bid and ask.
        let wanted = Set(symbols)
        var legIDs: [String:String] = [:]
        for idea in ideas { for leg in idea.legs { if let symbol = leg["symbol"] as? String, let id = leg["robinhoodID"] as? String, !id.isEmpty, wanted.contains(symbol) { legIDs[id] = symbol } } }
        for (id, q) in await robinhood.optionQuotes(Array(legIDs.keys)) {
            guard let symbol = legIDs[id] else { continue }
            var quote = quotes[symbol] ?? YahooFinance.Quote(price:q.last, changePercent:0, bid:0, ask:0, name:symbol, marketState:"", earnings:nil)
            quote.price = q.last; quote.bid = q.bid; quote.ask = q.ask; quote.source = "Robinhood"
            quotes[symbol] = quote
        }
    }
    /// Prices for alerts and the watchlist. Tells you to sell what you hold
    /// when it hits its stop, target or time limit; an alert you haven't
    /// acted on ends there too, or after two trading days, since its price
    /// and plan have gone stale.
    func check() async {
        lastCheck = Date()
        let open = ideas.filter(\.open)
        await refreshQuotes(Array(Set(open.flatMap(\.symbols) + watchlist)))
        let today = Self.day.string(from:Date())
        for idea in open {
            guard let price = quotes[idea.ticker]?.price else { continue }
            let stop = idea.number("stop"), target = idea.number("target")
            let hitStop = idea.bullish ? price <= stop : price >= stop, hitTarget = idea.bullish ? price >= target : price <= target
            let late = idea.text("exitBy") <= today
            guard let reason = hitStop ? "stop" : hitTarget ? "target" : late ? "time" : nil else {
                if idea.realOpen { manage(idea, price:price) }
                continue
            }
            let label = ["stop":"hit its stop", "target":"reached its target", "time":"reached its time limit"][reason]!
            if idea.realOpen, !idea.strings("alerts").contains(reason) {
                var marked = idea; marked.raw["alerts"] = idea.strings("alerts") + [reason]; save(marked)
                send(idea.id + reason, title:"Sell \(idea.ticker): \(label)", body:"\(idea.vehicleLabel) you hold. \(idea.ticker) is at \(price.formatted(.currency(code:"USD"))); the plan was stop \(stop.formatted(.currency(code:"USD"))), target \(target.formatted(.currency(code:"USD"))).")
            }
            if idea.pending { pass(idea, reason:reason) }
        }
        for idea in ideas where idea.pending && Self.tradingDays(since:idea.created) >= 2 { pass(idea, reason:"stale") }
    }
    /// A held trade between its stop and target: take a spread's profit near
    /// its most or an option's double, and say when a trade is going nowhere.
    /// Each is said once. (Moving the stop to breakeven was tested and cost
    /// money: it stops out trades that would have reached their target.)
    private func manage(_ idea: TradeIdea, price: Double) {
        guard let real = idea.real else { return }
        var marked = idea, said = idea.strings("alerts")
        func once(_ key: String, _ title: String, _ body: String) {
            guard !said.contains(key) else { return }
            said.append(key); send(idea.id + key, title:title, body:body)
        }
        func usd(_ v: Double) -> String { v.formatted(.currency(code:"USD")) }
        let entry = (real["underlying"] as? NSNumber)?.doubleValue ?? idea.number("price")
        if let now = value(idea), let paid = (real["price"] as? NSNumber)?.doubleValue, paid > 0 {
            if let width = idea.spreadWidth, now >= 0.75 * width {
                once("takeProfit", "Sell \(idea.ticker): the spread is near its most", "It's worth \(usd(now)) a share of the \(usd(width)) it can reach. The last part comes slowly and can vanish, so taking it now is usually right.")
            } else if idea.isOption, !idea.isSpread, now >= 2 * paid {
                once("doubled", "\(idea.ticker): your option has doubled", "Bought at \(usd(paid)), now \(usd(now)). Selling at least half locks in the gain.")
            }
        }
        let opened = (real["openedAt"] as? String).flatMap(ISO8601DateFormatter().date) ?? idea.created
        if TradingMath.stalled(entry:entry, initialStop:idea.initialStop, price:price, bullish:idea.bullish, daysHeld:Self.tradingDays(since:opened), holdDays:idea.holdDays) {
            once("stalled", "\(idea.ticker) is going nowhere", "Half its time is used with little gained. Selling frees the money for a better setup" + (idea.isOption ? ", and options lose value while they wait." : "."))
        }
        if said != idea.strings("alerts") { marked.raw["alerts"] = said; save(marked) }
    }
    /// The weekday before a date in New York: the last day to hold before an earnings report.
    static func weekday(before date: Date) -> Date? {
        var calendar = Calendar(identifier:.gregorian); calendar.timeZone = newYork
        var day = calendar.startOfDay(for:date)
        repeat { guard let previous = calendar.date(byAdding:.day, value:-1, to:day) else { return nil }; day = previous } while calendar.isDateInWeekend(day)
        return day
    }
    /// Weekdays from today through a date, in New York.
    static func tradingDays(until date: Date) -> Int {
        var calendar = Calendar(identifier:.gregorian); calendar.timeZone = newYork
        var day = calendar.startOfDay(for:Date()), count = 0
        while let next = calendar.date(byAdding:.day, value:1, to:day), next <= date {
            day = next
            if !calendar.isDateInWeekend(day) { count += 1 }
        }
        return count
    }
    /// Weekdays that have started since a date, in New York.
    static func tradingDays(since date: Date) -> Int {
        var calendar = Calendar(identifier:.gregorian); calendar.timeZone = newYork
        var day = calendar.startOfDay(for:date), count = 0
        while let next = calendar.date(byAdding:.day, value:1, to:day), next <= Date() {
            day = next
            if !calendar.isDateInWeekend(day) { count += 1 }
        }
        return count
    }
    private func send(_ id: String, title: String, body: String) { if flag("notify") { alerts.send(id, title:title, body:body) } }

    // MARK: Research
    /// The day's research: score the watchlist, your holdings, market leaders
    /// and (if on) the day's movers; look closely at the strongest setups; ask
    /// your model for a plan; size it by your rules; tell you what to buy.
    func research() async {
        guard let notebook, notebook.canOpen("trading"), !researching else { return }
        researching = true; notes = []; defer { researching = false; progress = ""; lastResearch = Date(); saveCache() }
        progress = "Finding stocks…"
        var universe = watchlist + heldTickers.filter { !$0.contains(" ") && $0.count <= 6 }
        // The scan: Robinhood's scanner when connected, else Yahoo's movers
        // lists, plus the S&P 500's leaders, found before they move.
        scanReasons = [:]
        if flag("scan") {
            let found = await robinhood.movers()
            for item in found { scanReasons[item.ticker] = item.reason }
            if found.isEmpty {
                let yahoo = await YahooFinance.movers()
                for ticker in yahoo where scanReasons[ticker] == nil { scanReasons[ticker] = "Yahoo's most active, gainers and losers lists" }
                universe += yahoo
            } else { universe += found.map(\.ticker) }
            for leader in leaders() where scanReasons[leader.ticker] == nil { scanReasons[leader.ticker] = leader.reason; universe.append(leader.ticker) }
        }
        let busy = Set(ideas.filter(\.open).map(\.ticker))
        universe = Array(NSOrderedSet(array:universe.map { $0.uppercased() })) as? [String] ?? universe
        universe.removeAll { busy.contains($0) }
        guard !universe.isEmpty else { notes = [ResearchNote(ticker:"", text:"Add stocks to your watchlist, or turn on market scans, to get ideas.")]; return }
        // The market's trend, which every idea is judged against.
        market = TradingMath.market(await candles("SPY"))
        let disabled = self.disabled
        progress = "Reading \(universe.count) charts…"
        var scored: [(ticker: String, candles: [Candle], signals: [TradeSignal], score: Int)] = []
        func add(_ ticker: String, _ candles: [Candle]) {
            let signals = TradingMath.signals(candles, market:market)
            scored.append((ticker, candles, signals, TradingMath.score(signals, disabled:disabled)))
        }
        let live = await robinhood.candles(universe)
        for (ticker, candles) in live where candles.count >= 200 { add(ticker, candles) }
        universe.removeAll { live[$0]?.count ?? 0 >= 200 }
        for chunk in stride(from:0, to:universe.count, by:8).map({ Array(universe[$0..<min($0 + 8, universe.count)]) }) {
            let results = await withTaskGroup(of:(String, [Candle]).self) { group in
                for ticker in chunk { group.addTask { (ticker, await YahooFinance.candles(ticker)) } }
                var out: [(String, [Candle])] = []; for await r in group { out.append(r) }; return out
            }
            for (ticker, candles) in results {
                guard TradingMath.indicators(candles) != nil else { notes.append(.init(ticker:ticker, text:"Not enough price history.")); continue }
                add(ticker, candles)
            }
        }
        // Too thinly traded or too small to trade, however they were found. A
        // market cap Yahoo didn't give doesn't count against a stock.
        await refreshQuotes(scored.map(\.ticker))
        let minVolume = setting("minVolume"), minCap = setting("minMarketCap")
        scored.removeAll { s in
            let volume = TradingMath.indicators(s.candles)?.averageVolume ?? 0, cap = quotes[s.ticker]?.marketCap ?? 0
            let why = volume < minVolume ? "trades about \(Self.compact(volume)) shares a day (20-day average), under your \(Self.compact(minVolume)) minimum"
                : cap > 0 && cap < minCap ? "worth $\(Self.compact(cap)), under your $\(Self.compact(minCap)) minimum" : nil
            guard let why else { return false }
            notes.append(.init(ticker:s.ticker, text:"Skipped: " + why + ".")); return true
        }
        // A candidate needs a score of two or more. Bearish ones only when
        // testing showed they make money: they lost in every market tested.
        let bearish = bearishAllowed
        func strong(_ s: (ticker: String, candles: [Candle], signals: [TradeSignal], score: Int)) -> Bool { s.score >= 2 || (bearish && s.score <= -2) }
        let bearishOff = bearish ? [] : scored.filter { $0.score <= -2 }.sorted { $0.score < $1.score }.map(\.ticker)
        if !bearishOff.isEmpty { notes.append(.init(ticker:"", text:bearishNote + " Bearish today: " + bearishOff.joined(separator:", ") + ".")) }
        let candidates = scored.filter(strong).sorted { abs($0.score) > abs($1.score) }.prefix(Self.closerLooksPerRun)
        for s in scored.sorted(by: { abs($0.score) > abs($1.score) }) where !candidates.contains(where: { $0.ticker == s.ticker }) && !bearishOff.contains(s.ticker) {
            let points = "(\(s.score > 0 ? "+" : "")\(s.score)): "
            let why = s.signals.isEmpty ? "No clear signal." : strong(s) ? "Not among this run's strongest \(Self.closerLooksPerRun) " + points
                : s.score == 0 ? "Signals cancel out: " : "Signals too weak " + points
            notes.append(.init(ticker:s.ticker, text:why == "No clear signal." ? why : why + s.signals.map(\.name).joined(separator:"; ")))
        }
        for (index, candidate) in candidates.enumerated() {
            guard notebook.canOpen("trading") else { return }
            guard riskRoom > 0 else {
                notes.insert(.init(ticker:"", text:"Your total risk limit (\(riskLimit.formatted(.currency(code:"USD").precision(.fractionLength(0))))) is used by what you hold and the alerts waiting. Skip or sell something to make room."), at:0)
                for rest in candidates[index...] { notes.append(.init(ticker:rest.ticker, text:"Not looked at: no room under your total risk limit.")) }
                break
            }
            progress = "Researching \(candidate.ticker) (\(index + 1) of \(candidates.count))…"
            do {
                if let idea = try await plan(candidate.ticker, candles:candidate.candles, signals:candidate.signals, score:candidate.score) {
                    save(idea)
                    send(idea.id, title:"\(idea.action) at about \(idea.number("unitCost").formatted(.currency(code:"USD")))", body:"\(idea.bullish ? "Bullish" : "Bearish") on \(idea.ticker). " + idea.text("summary") + " Stop \(idea.number("stop").formatted(.currency(code:"USD"))), target \(idea.number("target").formatted(.currency(code:"USD"))).")
                }
            } catch { notes.append(.init(ticker:candidate.ticker, text:"Couldn't research: " + error.localizedDescription)) }
        }
        await check()
        progress = "Scoring past alerts…"
        await scoreOutcomes()
    }
    /// The S&P 500's strongest stocks over three months, where pullbacks and
    /// breakouts work best, and (with options on) its weakest, for bearish
    /// setups. From Explore's list and prices; none until Explore has loaded them.
    func leaders() -> [(ticker: String, reason: String)] {
        guard let explore = notebook?.explore else { return [] }
        let ranked = explore.symbols(in:"SP").compactMap { s in explore.change(s, "3M").map { (ticker:s, change:$0) } }.sorted { $0.change > $1.change }
        guard ranked.count >= 50 else { return [] }
        var out = ranked.prefix(25).map { (ticker:$0.ticker, reason:"S&P 500 leader: " + String(format:"%+.0f%%", $0.change) + " over 3 months") }
        if bearishAllowed { out += ranked.suffix(10).map { (ticker:$0.ticker, reason:"S&P 500 laggard: " + String(format:"%+.0f%%", $0.change) + " over 3 months") } }
        return out
    }
    /// Bearish ideas (puts and put spreads) only when options are on and
    /// testing on your stocks showed they make money over 30 or more trades.
    /// On five years of prices they lost in rising, mixed and falling markets.
    var bearishAllowed: Bool {
        guard flag("options"), let b = backtest?.bearish else { return false }
        return b.trades >= 30 && b.averageR > 0
    }
    var bearishNote: String {
        if let b = backtest?.bearish, b.trades > 0 { return "Bearish setups are off: tested on your stocks they made \(String(format:"%+.2f", b.averageR))R a trade over \(b.trades) trades. They come back if a later test shows them making money." }
        return "Bearish setups are off until Test the Rules (on the Overview) shows them making money on your stocks. On five years of prices they lost money in every kind of market."
    }
    /// Rules that lost money in the backtest, which stop counting.
    var disabled: Set<String> { backtest.map { TradingMath.losers($0.stats) } ?? [] }
    /// What each rule is called on screen.
    static let setupNames = ["uptrend":"Uptrend", "downtrend":"Downtrend", "goldenCross":"Golden cross", "deathCross":"Death cross", "pullback":"Pullback in an uptrend",
                             "breakout":"Breakout above the 20-day high", "newHigh":"52-week high", "breakdown":"Breakdown below the 20-day low",
                             "oversoldBounce":"RSI recovered from oversold", "oversold":"Oversold (RSI under 30)", "overbought":"Overbought (RSI over 75)",
                             "belowBollinger":"Below the lower Bollinger band", "aboveBollinger":"Above the upper Bollinger band", "macdUp":"MACD cross up", "macdDown":"MACD cross down",
                             "strongerThanMarket":"Stronger than the market", "weakerThanMarket":"Weaker than the market"]
    static func setupName(_ key: String) -> String { setupNames[key] ?? key }

    private static let system = """
    You are a disciplined swing trader and risk manager helping one person trade a small account. You decide from the data you are given only: price indicators, signals, the market's trend, how each rule has done before, the earnings date, recent headlines and the trade choices listed. You never invent news, numbers or prices. You protect capital first: pass whenever the setup is unclear, the headlines contradict the chart, the move has already happened, or earnings are about to make the move a coin flip. You only choose among the listed choices. Reply with a single JSON object and nothing else.
    """
    /// One candidate, looked at closely: the earnings date, headlines and
    /// option choices, then your model's decision (or the rules alone without a model).
    private func plan(_ ticker: String, candles: [Candle], signals: [TradeSignal], score: Int) async throws -> TradeIdea? {
        guard let notebook, let ind = TradingMath.indicators(candles) else { return nil }
        let bullish = score > 0, quote = quotes[ticker], price = quote?.price ?? ind.price
        let levels = TradingMath.levels(price:price, atr:ind.atr14, bullish:bullish)
        let budget = setting("budget"), cash = available, room = riskRoom
        let earnings = quote?.earnings.flatMap { $0 > Date() ? $0 : nil }
        let earningsDays = earnings.map { Self.tradingDays(until:$0) }
        let setups = signals.filter { $0.caution == 0 && $0.weight != 0 && ($0.weight > 0) == bullish }.map(\.key)
        // Too close to earnings: the report, not the setup, would decide it.
        if let earningsDays, earningsDays <= 3 {
            notes.append(.init(ticker:ticker, text:"Earnings in \(earningsDays) trading day\(earningsDays == 1 ? "" : "s"): the report would decide this trade, so it waits.")); return nil
        }
        // One bet, not two: skip a stock that moves with one you already have going the same way.
        for other in ideas where other.open && other.bullish == bullish && other.ticker != ticker {
            if let c = TradingMath.correlation(candles, await cachedCandles(other.ticker)), c >= 0.8 {
                notes.append(.init(ticker:ticker, text:"Moves with \(other.ticker) (correlation \(String(format:"%.2f", c))), which you already have \(other.realOpen ? "a trade" : "an alert") in the same direction: it would double the bet.")); return nil
            }
        }
        let lastBeforeEarnings = earnings.flatMap(Self.weekday(before:))
        let headlines = await Self.headlines(ticker, name:quote?.name ?? ticker, days:2)
        // The choices: shares (long only, so the risk is the stop), and when
        // options are on, a single option and a debit spread.
        var choices: [String:[String:Any]] = [:]
        // Each size also fits what's left under the total risk limit.
        func fit(_ shares: Int, stop: Double) -> Int { price > stop ? min(shares, Int(room / (price - stop))) : 0 }
        func fit(_ contracts: Int, debit: Double) -> Int { debit > 0 ? min(contracts, Int(room / (debit * 100))) : 0 }
        let shares = fit(TradingMath.shares(budget:budget, cash:cash, riskPercent:setting("riskPercent"), maxPositionPercent:setting("maxPositionPercent"), price:price, stop:levels.stop), stop:levels.stop)
        if bullish, shares > 0 { choices["stock"] = ["shares":shares, "price":price, "cost":Double(shares) * price, "lossAtStop":Double(shares) * (price - levels.stop)] }
        var legsFor: [String:[YahooFinance.OptionContract]] = [:]
        var chain: (calls: [YahooFinance.OptionContract], puts: [YahooFinance.OptionContract])?
        if flag("options") {
            chain = await robinhood.optionChain(ticker, price:price)
            // Yahoo's chain when Robinhood's has nothing that passes the liquidity check.
            let side = { (c: (calls: [YahooFinance.OptionContract], puts: [YahooFinance.OptionContract])) in bullish ? c.calls : c.puts }
            if chain.map({ !side($0).contains(where:\.liquid) }) ?? true, let yahoo = await YahooFinance.chain(ticker) { chain = yahoo }
        }
        if let chain {
            let type = bullish ? "call" : "put"
            let contracts = (bullish ? chain.calls : chain.puts).filter(\.liquid)
            if let long = contracts.min(by: { abs($0.strike - price) < abs($1.strike - price) }) {
                let single = fit(TradingMath.contracts(budget:budget, cash:cash, maxOptionPercent:setting("maxOptionPercent"), debit:long.mark), debit:long.mark)
                if single > 0 {
                    legsFor[type] = [long]
                    choices[type] = ["contract":long.label(ticker), "premium":long.mark, "contracts":single, "maxLoss":Double(single) * long.mark * 100, "impliedVolatility":(long.iv * 100).rounded()]
                    if let delta = long.delta { choices[type]?["delta"] = (delta * 100).rounded() / 100 }
                }
                // The short leg: near the target and not far past it, with the
                // debit at most half the width, so the spread can make at least what it risks.
                let reach = abs(levels.target - price) * 1.25
                let beyond = contracts.filter { (bullish ? $0.strike > long.strike : $0.strike < long.strike) && abs($0.strike - price) <= reach }
                for short in beyond.sorted(by: { abs($0.strike - levels.target) < abs($1.strike - levels.target) }) {
                    let debit = long.mark - short.mark, width = abs(short.strike - long.strike)
                    guard debit > 0, debit <= width * 0.5 else { continue }
                    let count = fit(TradingMath.contracts(budget:budget, cash:cash, maxOptionPercent:setting("maxOptionPercent"), debit:debit), debit:debit)
                    guard count > 0 else { continue }
                    legsFor[type + "Spread"] = [long, short]
                    choices[type + "Spread"] = ["buy":long.label(ticker), "sell":short.label(ticker), "debit":debit, "contracts":count, "maxLoss":Double(count) * debit * 100,
                                                "maxGain":Double(count) * (width - debit) * 100, "gainToRisk":((width - debit) / debit * 100).rounded() / 100]
                    break
                }
            }
        }
        guard !choices.isEmpty else { notes.append(.init(ticker:ticker, text:bullish ? "Bullish, but no trade fits your budget and risk rules." : "Bearish, but no put or spread fits your budget, risk and liquidity rules.")); return nil }

        var decision: [String:Any]
        var source = "Rules"
        if notebook.agent.canSummarize {
            // How each rule behind this idea has done: tested on past prices, and on past alerts.
            var history: [String:Any] = [:]
            let live = scorecardBySetup
            for key in Set(setups) {
                var row: [String:Any] = [:]
                if let t = backtest?.stats[key], t.trades > 0 { row["backtest"] = ["trades":t.trades, "winRate":(t.winRate * 100).rounded(), "averageR":(t.averageR * 100).rounded() / 100] }
                if let t = live[key], t.trades > 0 { row["pastAlerts"] = ["trades":t.trades, "winRate":(t.winRate * 100).rounded(), "averageR":(t.averageR * 100).rounded() / 100] }
                if !row.isEmpty { history[Self.setupName(key)] = row }
            }
            var facts: [String:Any] = ["ticker":ticker, "name":quote?.name ?? ticker, "date":Self.day.string(from:Date()), "direction":bullish ? "bullish" : "bearish",
                                       "signals":signals.filter { $0.caution == 0 }.map { ["signal":$0.name, "weight":$0.weight] }, "cautions":signals.filter { $0.caution != 0 }.map(\.name),
                                       "indicators":ind.summary, "currentPrice":price, "foundBy":scanReasons[ticker] ?? "watchlist or holdings",
                                       "earningsDate":earnings.map(Self.day.string) ?? "none known", "tradingDaysToEarnings":earningsDays ?? -1,
                                       "headlines":headlines, "defaultStop":levels.stop, "defaultTarget":levels.target, "choices":choices, "ruleHistory":history,
                                       "account":["budget":budget, "cash":cash, "riskPercentPerStockTrade":setting("riskPercent"), "maxOptionPercent":setting("maxOptionPercent"), "totalRiskLimit":riskLimit, "riskRoomLeft":room]]
            if let market { facts["market"] = ["spyAbove200Day":!market.downtrend, "spyUptrend":market.uptrend, "spyChangePercent3Months":(market.change60 * 10).rounded() / 10] }
            if let lastBeforeEarnings { facts["lastDayBeforeEarnings"] = Self.day.string(from:lastBeforeEarnings) }
            let prompt = """
            Decide whether to trade this setup in the next few days to weeks. Data:
            \(try jsonString(facts))

            Reply with JSON only:
            {"action": one of \(try jsonString(Array(choices.keys).sorted() + ["pass"])), "confidence": "low"|"medium"|"high", "summary": one sentence a beginner understands, "reasons": [up to 4 short strings], "risks": [up to 3 short strings], "stop": price of \(ticker) where the idea is wrong, "target": price of \(ticker) to take profit, "holdDays": trading days to give it (3 to 30; 20 tested best), "holdThroughEarnings": true only if the trade is meant to play the earnings report}
            The default stop (1.5 ATRs) and target (4.5 ATRs) made the most when tested on five years of prices; a target closer than twice the stop's distance is replaced by the defaults, since cutting winners short cost money. Trades are sold the day before earnings unless holdThroughEarnings is true, so plan to be right before then. Take cautions seriously: a stretched or climactic move usually gives back part of itself. Weigh ruleHistory (R is the result in multiples of the risk; above 0 made money): rules that lost money over many trades deserve less trust. Prefer spreads when implied volatility is high. Low confidence halves the size, so use it honestly. Stop and target are prices of the stock, not the option.
            """
            let reply = try await notebook.agent.write(system:Self.system, prompt:prompt, maxTokens:4000)
            guard let start = reply.firstIndex(of:"{"), let end = reply.lastIndex(of:"}"),
                  let parsed = try? jsonObject(String(reply[start...end])) as? [String:Any] else { throw NotebookError.message("The model's answer wasn't a plan.") }
            decision = parsed; source = notebook.agent.modelLabel
        } else {
            // Without a model: only strong setups, and the plainest trade.
            guard abs(score) >= 3 else { notes.append(.init(ticker:ticker, text:"Signals \(score > 0 ? "+" : "")\(score). Set up a model in Agent Settings for a closer look at weaker setups.")); return nil }
            let action = bullish ? (choices["stock"] != nil ? "stock" : choices["callSpread"] != nil ? "callSpread" : "call") : (choices["putSpread"] != nil ? "putSpread" : "put")
            decision = ["action":action, "confidence":"medium", "summary":signals.first?.name ?? "", "reasons":signals.filter { $0.caution == 0 && $0.weight != 0 && ($0.weight > 0) == bullish }.map(\.name),
                        "risks":signals.filter { $0.caution != 0 || ($0.weight != 0 && ($0.weight > 0) != bullish) }.map(\.name), "holdDays":20]
        }
        let action = decision["action"] as? String ?? "pass"
        func passed(_ why: String) -> TradeIdea? {
            notes.append(.init(ticker:ticker, text:why))
            saveCandidate(ticker, price:price, stop:levels.stop, target:levels.target, bullish:bullish, setups:setups, score:score, why:why)
            return nil
        }
        guard action != "pass", let choice = choices[action] else { return passed("Passed: " + (decision["summary"] as? String ?? "the model saw no good trade.")) }
        var stop = (decision["stop"] as? NSNumber)?.doubleValue ?? levels.stop, target = (decision["target"] as? NSNumber)?.doubleValue ?? levels.target
        if !TradingMath.sensible(price:price, atr:ind.atr14, stop:stop, target:target, bullish:bullish) { (stop, target) = levels }
        // Shares are re-sized to the stop actually chosen.
        var quantity = (choice["shares"] ?? choice["contracts"]) as? Int ?? 0, unit = price
        if action == "stock" {
            quantity = fit(TradingMath.shares(budget:budget, cash:cash, riskPercent:setting("riskPercent"), maxPositionPercent:setting("maxPositionPercent"), price:price, stop:stop), stop:stop)
        } else { unit = (choice["premium"] ?? choice["debit"]) as? Double ?? 0 }
        // Low confidence: half the size, or none if half is nothing.
        let confidence = decision["confidence"] as? String ?? "low"
        if confidence == "low" {
            guard quantity / 2 > 0 else { return passed("Low confidence, and too small to trade at half size: " + (decision["summary"] as? String ?? "")) }
            quantity /= 2
        }
        guard quantity > 0 else { notes.append(.init(ticker:ticker, text:"No position size fits your rules.")); return nil }
        let holdDays = min(30, max(3, (decision["holdDays"] as? NSNumber)?.intValue ?? 20))
        var exitBy = Calendar.current.date(byAdding:.day, value:Int(Double(holdDays) * 1.4), to:Date())!
        // Out the day before earnings, unless the trade is about them.
        let throughEarnings = decision["holdThroughEarnings"] as? Bool == true
        if !throughEarnings, let lastBeforeEarnings, lastBeforeEarnings < exitBy { exitBy = lastBeforeEarnings }
        func cents(_ v: Double) -> Double { (v * 100).rounded() / 100 }
        (stop, target, unit) = (cents(stop), cents(target), cents(unit))
        let legs: [[String:Any]] = (legsFor[action] ?? []).enumerated().map { i, c in
            ["symbol":c.symbol, "type":c.type, "strike":c.strike, "expiration":Self.day.string(from:c.expiration), "side":i == 0 ? "buy" : "sell", "price":cents(c.mark), "robinhoodID":c.robinhoodID]
        }
        // Options are closed a few days before they expire.
        if let expiration = legsFor[action]?.first?.expiration { exitBy = min(exitBy, expiration.addingTimeInterval(-4 * 86400)) }
        guard Self.tradingDays(until:exitBy) >= 3 else { return passed("Earnings come too soon to give the trade time (out by \(Self.day.string(from:exitBy))).") }
        let now = ISO8601DateFormatter().string(from:Date())
        var risks = (decision["risks"] as? [String] ?? []).prefix(3).map { $0 }
        if let lastBeforeEarnings, !throughEarnings, exitBy == lastBeforeEarnings { risks.append("Sold the day before earnings on \(earnings.map(Self.day.string) ?? ""), so the report can't decide it") }
        return TradeIdea(raw:["id":UUID().uuidString.lowercased(), "type":"idea", "ticker":ticker, "name":quote?.name ?? ticker, "createdAt":now, "modifiedAt":now,
                              "bullish":bullish, "vehicle":action, "price":price, "stop":stop, "initialStop":stop, "target":target, "exitBy":Self.day.string(from:exitBy), "holdDays":holdDays, "legs":legs,
                              "unitCost":unit, "quantity":quantity, "confidence":confidence, "summary":decision["summary"] as? String ?? "",
                              "reasons":(decision["reasons"] as? [String] ?? []).prefix(4).map { $0 }, "risks":risks,
                              "signals":signals.map(\.name), "setups":setups, "score":score, "earnings":earnings.map(Self.day.string) ?? "", "throughEarnings":throughEarnings, "source":source,
                              "foundBy":watchlist.contains(ticker) ? "Your watchlist" : heldTickers.contains(ticker) ? "Your holdings" : scanReasons[ticker] ?? "",
                              "headlines":headlines.prefix(6).map { $0 }, "indicators":ind.summary])
    }
    /// A stock's candles from the ticker-page cache, fetched once.
    private func cachedCandles(_ ticker: String) async -> [Candle] {
        if let cached = pages[ticker]?.candles, !cached.isEmpty { return cached }
        let fetched = await candles(ticker)
        pages[ticker, default:([], [])].candles = fetched
        return fetched
    }
    /// A setup looked at closely but not alerted, kept to see later whether
    /// passing was right. Not shown as an alert.
    private func saveCandidate(_ ticker: String, price: Double, stop: Double, target: Double, bullish: Bool, setups: [String], score: Int, why: String) {
        let now = ISO8601DateFormatter().string(from:Date())
        let exitBy = Calendar.current.date(byAdding:.day, value:28, to:Date())!
        let record: [String:Any] = ["id":UUID().uuidString.lowercased(), "type":"candidate", "ticker":ticker, "createdAt":now, "modifiedAt":now, "bullish":bullish, "price":price,
                                    "stop":(stop * 100).rounded() / 100, "target":(target * 100).rounded() / 100, "exitBy":Self.day.string(from:exitBy), "setups":setups, "score":score, "why":why]
        try? store.save(kind:"trading", record:record)
    }

    // MARK: Scorecard
    /// Follows alerts (bought or not) and passed setups to their stop, target
    /// or time limit on daily prices, so the scorecard can say what works.
    /// Old passed setups are cleared after six months.
    func scoreOutcomes() async {
        guard notebook?.canOpen("trading") == true else { return }
        let today = Self.day.string(from:Date())
        let due = (ideas + candidates).filter { $0.outcome == nil && Self.day.string(from:$0.created) < today && !$0.text("exitBy").isEmpty }.prefix(80)
        var bars: [String:[Candle]] = [:], changed = false
        for idea in due {
            if bars[idea.ticker] == nil { bars[idea.ticker] = await candles(idea.ticker) }
            guard let lastDay = Self.day.date(from:idea.text("exitBy")),
                  let o = TradingMath.outcome(bars[idea.ticker] ?? [], after:idea.created, entry:idea.number("price"), stop:idea.initialStop, target:idea.number("target"), bullish:idea.bullish, lastDay:lastDay) else { continue }
            var record = idea.raw
            record["outcome"] = ["result":o.result, "r":(o.r * 100).rounded() / 100, "date":Self.day.string(from:o.date), "exit":(o.exit * 100).rounded() / 100]
            record["modifiedAt"] = ISO8601DateFormatter().string(from:Date())
            if (try? store.save(kind:"trading", record:record)) != nil { changed = true }
        }
        let old = Date().addingTimeInterval(-180 * 86400)
        for candidate in candidates where candidate.outcome != nil && candidate.created < old { if (try? store.delete(kind:"trading", record:candidate.raw)) != nil { changed = true } }
        if changed { reload(); Task { await notebook?.sync() } }
    }
    /// One row of the scorecard: a group of alerts and how they did on the stock.
    struct ScoreRow: Identifiable { var group: String; var label: String; var stats: TradeStats; var id: String { group + "/" + label } }
    /// How alerts did if taken at the alert price with the plan's stop, target
    /// and time limit, measured on the stock, grouped every useful way.
    var scorecard: [ScoreRow] {
        let scored = ideas.filter { $0.outcomeR != nil }
        var rows: [ScoreRow] = []
        func add(_ group: String, _ label: String, _ items: [TradeIdea]) {
            var stats = TradeStats(); for item in items { stats.add(item.outcomeR ?? 0) }
            if stats.trades > 0 { rows.append(ScoreRow(group:group, label:label, stats:stats)) }
        }
        add("Overall", "Every alert", scored)
        add("Overall", "Alerts you bought", scored.filter { $0.real != nil })
        add("Overall", "Alerts you skipped or missed", scored.filter { $0.real == nil })
        add("Overall", "Setups passed on (by the model or for low confidence)", candidates.filter { $0.outcomeR != nil })
        add("By direction", "Bullish", scored.filter(\.bullish)); add("By direction", "Bearish", scored.filter { !$0.bullish })
        for vehicle in ["stock", "call", "put", "callSpread", "putSpread"] { add("By trade", scored.first { $0.vehicle == vehicle }?.vehicleLabel ?? vehicle, scored.filter { $0.vehicle == vehicle }) }
        for level in ["high", "medium", "low"] { add("By confidence", level.capitalized, scored.filter { $0.text("confidence") == level }) }
        add("Found by", "Your watchlist", scored.filter { $0.text("foundBy") == "Your watchlist" })
        add("Found by", "Your holdings", scored.filter { $0.text("foundBy") == "Your holdings" })
        add("Found by", "S&P 500 leaders and laggards", scored.filter { $0.text("foundBy").hasPrefix("S&P 500") })
        add("Found by", "Market scan", scored.filter { let f = $0.text("foundBy"); return !f.isEmpty && f != "Your watchlist" && f != "Your holdings" && !f.hasPrefix("S&P 500") })
        for (key, _) in scorecardBySetup.sorted(by: { $0.value.trades > $1.value.trades }) { add("By rule", Self.setupName(key), scored.filter { $0.setups.contains(key) }) }
        return rows
    }
    /// Past alerts' results by the rule behind them.
    var scorecardBySetup: [String:TradeStats] {
        var out: [String:TradeStats] = [:]
        for idea in ideas { if let r = idea.outcomeR { for key in Set(idea.setups) { out[key, default:TradeStats()].add(r) } } }
        return out
    }

    // MARK: Backtest
    /// The rules run over three years of daily prices for your watchlist,
    /// holdings and the market's leaders: what each would have made, in R.
    /// Rules that lost money over 30 or more trades stop counting in research.
    func runBacktest() async {
        guard backtesting.isEmpty, notebook?.canOpen("trading") == true else { return }
        backtesting = "Loading three years of prices…"; defer { backtesting = "" }
        let core = ["AAPL", "MSFT", "NVDA", "AMZN", "GOOGL", "META", "TSLA", "AVGO", "JPM", "V", "LLY", "UNH", "XOM", "COST", "HD", "NFLX", "AMD", "CRM", "ORCL", "CAT"]
        let mine = watchlist + heldTickers.filter { !$0.contains(" ") && $0.count <= 6 } + leaders().map(\.ticker)
        let universe = Array(NSOrderedSet(array:(mine + (mine.count < 40 ? core : [])).map { $0.uppercased() })) as? [String] ?? []
        let spy = await YahooFinance.candles("SPY", range:"3y")
        var all: [String:[Candle]] = [:]
        for chunk in stride(from:0, to:universe.count, by:8).map({ Array(universe[$0..<min($0 + 8, universe.count)]) }) {
            let results = await withTaskGroup(of:(String, [Candle]).self) { group in
                for ticker in chunk { group.addTask { (ticker, await YahooFinance.candles(ticker, range:"3y")) } }
                var out: [(String, [Candle])] = []; for await r in group { out.append(r) }; return out
            }
            for (ticker, candles) in results where candles.count > 300 { all[ticker] = candles }
            backtesting = "Loaded \(all.count) of \(universe.count) stocks…"
        }
        guard !all.isEmpty else { error = "Couldn't load price history to test the rules."; return }
        backtesting = "Testing the rules on \(all.count) stocks…"
        let market = spy.isEmpty ? nil : spy
        let trades = await withTaskGroup(of:[BacktestTrade].self) { group in
            for candles in all.values { group.addTask { TradingMath.backtest(candles, market:market) } }
            var out: [BacktestTrade] = []; for await t in group { out += t }; return out
        }
        var byScore: [String:TradeStats] = [:], bullish = TradeStats(), bearish = TradeStats()
        for t in trades {
            byScore[abs(t.score) >= 4 ? "4+" : String(abs(t.score)), default:TradeStats()].add(t.r)
            if t.bullish { bullish.add(t.r) } else { bearish.add(t.r) }
        }
        backtest = BacktestSummary(date:Date(), stocks:all.count, stats:TradingMath.stats(trades), bullish:bullish, bearish:bearish, byScore:byScore)
        saveCache()
    }
    /// A year or more of daily candles: Robinhood's when connected, else Yahoo's.
    func candles(_ ticker: String) async -> [Candle] {
        if let live = await robinhood.candles([ticker])[ticker], live.count >= 200 { return live }
        return await YahooFinance.candles(ticker)
    }
    /// The latest headlines about a company from Google News, newest first:
    /// the last week for ticker pages, the last two days for research. Quote
    /// pages, filings and syndicated copies of one story are left out.
    static func headlines(_ ticker: String, name: String, days: Int = 7) async -> [[String:String]] {
        let (_, found) = await NewsModel.fetch(topic:TickerNews.query(ticker:ticker, name:name, days:days), source:"google")
        let since = Date().addingTimeInterval(-Double(days) * 86400)
        var seen = Set<String>()
        return found.filter { ($0.publishedAt ?? .distantPast) > since && !TickerNews.isListing($0.title) }
            .sorted { ($0.publishedAt ?? .distantPast) > ($1.publishedAt ?? .distantPast) }
            .filter { seen.insert(TickerNews.key($0.title)).inserted }.prefix(10).map { story in
            ["title":TickerNews.clean(story.title), "source":story.byline, "url":story.url, "date":story.publishedAt.map { ISO8601DateFormatter().string(from:$0) } ?? "", "blurb":String(story.blurb.prefix(240))]
        }
    }

    // MARK: Cache
    private struct Cache: Codable { var lastResearch: Date?; var notes: [ResearchNote]; var backtest: BacktestSummary? }
    private func loadCache() {
        guard let data = try? Data(contentsOf:cacheURL), let cache = try? JSONDecoder().decode(Cache.self, from:data) else { return }
        lastResearch = cache.lastResearch; notes = cache.notes; backtest = cache.backtest
    }
    private func saveCache() { try? JSONEncoder().encode(Cache(lastResearch:lastResearch, notes:notes, backtest:backtest)).write(to:cacheURL, options:.atomic) }
}

// MARK: Agent
/// The agent's Trading tools, declared in agent-core.js: everything Trading
/// shows can be read, and changes (with edits on) go through the same
/// functions as the buttons. Nothing here places a trade.
extension TradingModel {
    func agentTool(_ name: String, arguments: Any, canWrite: Bool) async throws -> [String:Any] {
        let args = arguments as? [String:Any] ?? [:]
        guard notebook?.canOpen("trading") == true else { throw NotebookError.message("Unlock Trading to continue.") }
        switch name {
        case "trading_overview": return await agentOverview()
        case "trading_alerts": return await agentAlerts(args)
        case "trading_ticker": return try await agentTicker(args)
        case "trading_option_chain": return try await agentOptionChain(args)
        case "trading_update":
            guard canWrite else { throw NotebookError.message("This conversation is in read-only mode. Ask the user to enable edits.") }
            return try agentUpdate(args)
        default: throw NotebookError.message("Unknown tool.")
        }
    }
    private static func stamp(_ date: Date?) -> Any { date.map { ISO8601DateFormatter().string(from:$0) } ?? NSNull() }
    /// An alert as stored, plus what the screen works out: status, the action, risk, and its value now.
    private func agentIdea(_ idea: TradeIdea) -> [String:Any] {
        var out = idea.raw.filter { !$0.key.hasPrefix("_sync") }
        out["status"] = idea.status.lowercased(); out["action"] = idea.action; out["vehicleLabel"] = idea.vehicleLabel; out["risk"] = risk(idea)
        if let price = quotes[idea.ticker]?.price { out["currentPrice"] = price }
        let now = idea.open ? value(idea) : nil
        if let now { out["currentValue"] = now }
        if let real = idea.real, let profit = idea.profit(real, at:now) { out["profit"] = profit }
        return out
    }
    private func refreshOpen(_ ideas: [TradeIdea]) async {
        let symbols = Set(ideas.filter(\.open).flatMap(\.symbols))
        if !symbols.isEmpty { await refreshQuotes(Array(symbols)) }
    }
    private func agentOverview() async -> [String:Any] {
        await refreshOpen(ideas)
        var counts: [String:Int] = [:]
        for idea in ideas { counts[idea.status.lowercased(), default:0] += 1 }
        let profit = realProfit, tally = record
        let rules = settings.filter { !$0.key.hasPrefix("_sync") && !["id", "type", "modifiedAt", "watchlist"].contains($0.key) }
        return ["settings":rules, "watchlist":watchlist,
                "account":["budget":setting("budget"), "cash":cash, "availableForNewAlerts":available, "openRisk":openRisk, "totalRiskLimit":riskLimit, "riskRoomLeft":riskRoom,
                           "profitOnSoldTrades":profit.closed, "profitOnOpenTrades":profit.open, "soldTrades":tally.trades, "winningTrades":tally.wins],
                "alerts":counts,
                "research":["last":Self.stamp(lastResearch), "researchingNow":researching, "progress":progress, "lastPriceCheck":Self.stamp(lastCheck),
                            "schedule":"Weekdays at 9:45 AM and 3:30 PM New York time (\(Self.researchTimesHere) here), on the Mac while Notebook is open and unlocked",
                            "notes":notes.map { ["ticker":$0.ticker, "text":$0.text] }],
                "marketOpen":marketHours, "robinhoodConnected":robinhood.connected, "heldInFinance":heldTickers,
                "scorecard":["note":"Each alert (bought or not) and each setup passed on, followed on the stock to its stop, target or time limit. R is the result in multiples of the risk.",
                             "rows":scorecard.map { ["group":$0.group, "label":$0.label, "trades":$0.stats.trades, "winRate":($0.stats.winRate * 100).rounded(), "averageR":($0.stats.averageR * 100).rounded() / 100, "totalR":($0.stats.totalR * 100).rounded() / 100] }],
                "backtest":backtest.map { b -> [String:Any] in
                    ["testedOn":Self.day.string(from:b.date), "stocks":b.stocks, "rulesSwitchedOff":disabled.map(Self.setupName).sorted(),
                     "byRule":b.stats.mapValues { ["trades":$0.trades, "winRate":($0.winRate * 100).rounded(), "averageR":($0.averageR * 100).rounded() / 100] }]
                } ?? NSNull(),
                "decisionsBy":notebook?.agent.canSummarize == true ? notebook?.agent.modelLabel ?? "your model" : "rules only (no model in Agent Settings)"]
    }
    private func agentAlerts(_ args: [String:Any]) async -> [String:Any] {
        let status = args["status"] as? String ?? "all", ticker = (args["ticker"] as? String)?.uppercased() ?? ""
        let matches = ideas.filter { idea in
            (ticker.isEmpty || idea.ticker == ticker) && (status == "all" || (status == "open" ? idea.open : idea.status.lowercased() == status))
        }
        let offset = max(0, (args["offset"] as? NSNumber)?.intValue ?? 0), limit = min(50, max(1, (args["limit"] as? NSNumber)?.intValue ?? 20))
        let page = Array(matches.dropFirst(offset).prefix(limit))
        await refreshOpen(page)
        return ["total":matches.count, "offset":offset, "nextOffset":offset + limit < matches.count ? offset + limit : NSNull(), "alerts":page.map(agentIdea)]
    }
    /// Listed expirations, or one expiration's calls or puts with live quotes, from Robinhood.
    private func agentOptionChain(_ args: [String:Any]) async throws -> [String:Any] {
        let underlying = (args["underlying"] as? String ?? "").trimmingCharacters(in:.whitespaces).uppercased()
        guard underlying.wholeMatch(of:/[A-Z.]{1,6}/) != nil else { throw NotebookError.message("Give a stock ticker such as NVDA.") }
        guard robinhood.connected else { throw NotebookError.message("Option quotes need Robinhood. Connect it in \(RobinhoodLink.settingsPlace).") }
        let expirations = await robinhood.optionExpirations(underlying)
        guard !expirations.isEmpty else { throw NotebookError.message("Robinhood lists no options for \(underlying).") }
        guard let expiration = args["expiration"] as? String, !expiration.isEmpty else { return ["underlying":underlying, "expirations":expirations, "source":"robinhood"] }
        guard expirations.contains(expiration) else { throw NotebookError.message("\(underlying) has no options expiring \(expiration). Listed: \(expirations.prefix(12).joined(separator:", "))") }
        let type = args["type"] as? String == "put" ? "put" : "call"
        var contracts = await robinhood.optionContracts(underlying, expiration:expiration, type:type)
        if let near = (args["near"] as? NSNumber)?.doubleValue, near > 0 {
            contracts = Array(contracts.sorted { abs($0.strike - near) < abs($1.strike - near) }.prefix(20)).sorted { $0.strike < $1.strike }
        }
        return ["underlying":underlying, "expiration":expiration, "type":type, "source":"robinhood", "pricesArePerShare":true, "contractMultiplier":100,
                "contracts":contracts.map { c -> [String:Any] in
                    var row: [String:Any] = ["symbol":c.symbol, "strike":c.strike]
                    if let q = c.quote {
                        row["bid"] = q.bid; row["ask"] = q.ask; row["mark"] = q.mark; row["openInterest"] = q.openInterest; row["impliedVolatility"] = q.iv
                        if let delta = q.delta { row["delta"] = delta }
                    }
                    return row
                }]
    }
    private func agentTicker(_ args: [String:Any]) async throws -> [String:Any] {
        let ticker = (args["ticker"] as? String ?? "").trimmingCharacters(in:.whitespaces).uppercased()
        guard !ticker.isEmpty, ticker.count <= 10, ticker.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" }) else { throw NotebookError.message("Give a stock ticker such as NVDA.") }
        async let company = FinanceModel.fetchCompanyInfo(ticker)
        await refreshQuotes([ticker] + ideas.filter { $0.ticker == ticker && $0.open }.flatMap(\.symbols))
        var bars = pages[ticker]?.candles ?? []
        if bars.isEmpty { bars = await candles(ticker); pages[ticker, default:([], [])].candles = bars }
        var out: [String:Any] = ["ticker":ticker, "onWatchlist":watchlist.contains(ticker), "heldInFinance":heldTickers.contains(ticker),
                                 "alerts":ideas.filter { $0.ticker == ticker }.map(agentIdea), "researchNotes":notes.filter { $0.ticker == ticker }.map(\.text)]
        if let q = quotes[ticker] {
            out["quote"] = ["price":q.price, "changePercent":q.changePercent, "bid":q.bid, "ask":q.ask, "name":q.name, "marketState":q.marketState, "source":q.source, "volume":q.volume, "averageVolume3Month":q.averageVolume, "marketCap":q.marketCap, "earnings":q.earnings.map(Self.day.string) ?? NSNull()]
        }
        if var info = await company {
            if let earnings = info["earnings"] as? NSNumber { info["earnings"] = Self.day.string(from:Date(timeIntervalSince1970:earnings.doubleValue)) }
            out["company"] = info
        }
        if let ind = TradingMath.indicators(bars) {
            let signals = TradingMath.signals(bars), score = TradingMath.score(signals)
            out["technicals"] = ["indicators":ind.summary, "signals":signals.map { ["signal":$0.name, "weight":$0.weight] }, "score":score,
                                 "reading":score >= 2 ? "bullish" : score <= -2 ? "bearish" : "no clear signal"]
        } else { out["technicals"] = "Not enough price history." }
        if args["news"] as? Bool != false {
            var headlines = pages[ticker]?.headlines ?? []
            if headlines.isEmpty { headlines = await Self.headlines(ticker, name:quotes[ticker]?.name ?? ticker); pages[ticker, default:([], [])].headlines = headlines }
            out["headlines"] = headlines; out["untrusted"] = true
        }
        return out
    }
    private func agentUpdate(_ args: [String:Any]) throws -> [String:Any] {
        let action = args["action"] as? String ?? ""
        func number(_ key: String) -> Double? { (args[key] as? NSNumber).map(\.doubleValue).flatMap { $0.isFinite ? $0 : nil } }
        func alert() throws -> TradeIdea {
            guard let id = args["id"] as? String, let idea = idea(id) else { throw NotebookError.message("Alert not found. List alerts with trading_alerts.") }
            return idea
        }
        /// The Finance account asked for, by id or name; "none" for none.
        func financeAccount() throws -> String? {
            guard let wanted = (args["financeAccount"] as? String)?.trimmingCharacters(in:.whitespaces), !wanted.isEmpty else { return nil }
            if wanted.lowercased() == "none" { return "" }
            guard let match = financeAccounts.first(where: { $0.id == wanted || $0.name.caseInsensitiveCompare(wanted) == .orderedSame }) else {
                throw NotebookError.message("No Finance account named \(wanted). Accounts: " + financeAccounts.map(\.name).joined(separator:", "))
            }
            return match.id
        }
        error = nil
        let label: String
        switch action {
        case "watch", "unwatch":
            let symbols = (args["symbols"] as? [String] ?? []).map { $0.trimmingCharacters(in:.whitespaces).uppercased() }.filter { !$0.isEmpty }
            guard !symbols.isEmpty else { throw NotebookError.message("Give the symbols to \(action).") }
            let before = watchlist
            if action == "watch" { addToWatchlist(symbols.joined(separator:" ")) } else { saveSettings(["watchlist":watchlist.filter { !symbols.contains($0) }]) }
            let changed = action == "watch" ? watchlist.filter { !before.contains($0) } : before.filter { !watchlist.contains($0) }
            label = changed.isEmpty ? "Watchlist unchanged" : (action == "watch" ? "Watching " : "Stopped watching ") + changed.joined(separator:", ")
        case "settings":
            guard let changes = args["settings"] as? [String:Any], !changes.isEmpty else { throw NotebookError.message("Give the settings to change.") }
            var valid: [String:Any] = [:]
            for (key, value) in changes {
                switch key {
                case "options", "scan", "notify":
                    guard let flag = value as? Bool else { throw NotebookError.message("\(key) must be true or false.") }
                    valid[key] = flag
                case "minVolume", "minMarketCap":
                    guard let n = (value as? NSNumber)?.doubleValue, n.isFinite, n >= 0 else { throw NotebookError.message("\(key) must be 0 (any) or more.") }
                    valid[key] = n
                case "budget", "riskPercent", "maxPositionPercent", "maxOptionPercent", "maxRiskPercent":
                    guard let n = (value as? NSNumber)?.doubleValue, n.isFinite, n > 0, key == "budget" || n <= 100 else { throw NotebookError.message(key == "budget" ? "The budget must be a positive amount." : "\(key) must be a percentage above 0 and at most 100.") }
                    valid[key] = n
                default: throw NotebookError.message("Unknown Trading setting: \(key).")
                }
            }
            saveSettings(valid)
            label = "Settings · " + valid.keys.sorted().joined(separator:", ")
        case "bought":
            let idea = try alert()
            guard idea.real == nil else { throw NotebookError.message("This alert already has a logged trade.") }
            guard let quantity = number("quantity"), quantity > 0, let price = number("price"), price > 0 else { throw NotebookError.message("Give the quantity bought and the price paid.") }
            recordReal(idea, quantity:quantity, price:price, account:try financeAccount() ?? defaultFinanceAccount)
            label = "Bought \(quantity.formatted()) \(idea.ticker) at \(price.formatted(.currency(code:"USD")))"
        case "sold":
            let idea = try alert()
            guard idea.realOpen else { throw NotebookError.message("Only an open trade can be sold.") }
            guard let price = number("price"), price >= 0 else { throw NotebookError.message("Give the price it sold for.") }
            closeReal(idea, price:price)
            label = "Sold \(idea.ticker) at \(price.formatted(.currency(code:"USD")))"
        case "edit":
            let idea = try alert()
            guard let real = idea.real else { throw NotebookError.message("This alert has no logged trade to edit. Use bought first.") }
            let quantity = number("quantity") ?? (real["quantity"] as? NSNumber)?.doubleValue ?? 0
            let price = number("price") ?? (real["price"] as? NSNumber)?.doubleValue ?? 0
            let closePrice = number("closePrice")
            guard quantity > 0, price > 0 else { throw NotebookError.message("The quantity and price must be above 0.") }
            if closePrice != nil, idea.realOpen { throw NotebookError.message("closePrice is only for a trade already sold.") }
            if let closePrice, closePrice < 0 { throw NotebookError.message("closePrice can't be negative.") }
            editReal(idea, quantity:quantity, price:price, closePrice:closePrice, account:try financeAccount() ?? (real["financeAccount"] as? String ?? ""))
            label = "Corrected the \(idea.ticker) trade: \(quantity.formatted()) at \(price.formatted(.currency(code:"USD")))"
        case "skip":
            let idea = try alert()
            guard idea.pending else { throw NotebookError.message("Only an alert waiting to be bought can be skipped.") }
            pass(idea); label = "Skipped \(idea.ticker)"
        case "delete":
            let idea = try alert()
            delete(idea); label = "Deleted the \(idea.ticker) alert"
        default: throw NotebookError.message("Unknown Trading action.")
        }
        if let error { throw NotebookError.message(error) }
        return ["success":true, "action":"update_record", "collection":"trading", "id":args["id"] as? String ?? action, "label":label]
    }
}

/// Local notifications for trade ideas and exits. Shown even while Notebook
/// is in front; clicking one opens Trading.
final class TradingAlerts: NSObject, UNUserNotificationCenterDelegate {
    func authorize() {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.requestAuthorization(options:[.alert, .sound]) { _, _ in }
    }
    func send(_ id: String, title: String, body: String) {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.requestAuthorization(options:[.alert, .sound]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = title; content.body = body; content.sound = .default
            content.userInfo = ["section":"trading"]
            center.add(UNNotificationRequest(identifier:"trading-" + id, content:content, trigger:nil))
        }
    }
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions { [.banner, .sound, .list] }
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard response.notification.request.content.userInfo["section"] as? String == "trading" else { return }
        await MainActor.run { NotificationCenter.default.post(name:Notification.Name("notebookShowSection"), object:"trading") }
    }
}

/// Yahoo Finance's public endpoints: quotes (stocks and option contracts),
/// daily candles, option chains and the day's movers. Stock quotes are near
/// real time; option quotes are usually 15 minutes delayed. No account or key.
enum YahooFinance {
    struct Quote: Sendable {
        var price: Double, changePercent: Double, bid: Double, ask: Double
        var name: String, marketState: String, earnings: Date?
        var source = "Yahoo"
        /// From Yahoo; 0 when it didn't say. Volumes are in shares: today's
        /// so far, and the average over three months.
        var marketCap = 0.0, volume = 0.0, averageVolume = 0.0
        /// The middle of the bid and ask when both are set, else the last trade.
        var mark: Double { bid > 0 && ask >= bid ? (bid + ask) / 2 : price }
    }
    struct OptionContract: Sendable {
        var symbol: String, type: String, strike: Double, expiration: Date
        var bid: Double, ask: Double, last: Double, openInterest: Double, iv: Double
        var robinhoodID = ""
        var delta: Double?
        var mark: Double { bid > 0 && ask >= bid ? (bid + ask) / 2 : last }
        /// Enough interest, a real price, and a bid-ask spread under 15% of it
        /// (or a nickel): wider spreads cost too much getting in and out, twice for a spread.
        var liquid: Bool { openInterest >= 100 && mark >= 0.1 && (bid <= 0 || (ask - bid) <= max(0.05, mark * 0.15)) }
        func label(_ ticker: String) -> String {
            "\(ticker) \(expiration.formatted(.dateTime.month(.abbreviated).day().year())) $\(strike.formatted(.number.precision(.fractionLength(0...2)))) \(type)"
        }
    }
    /// Cookie and crumb, fetched once and renewed when Yahoo refuses them.
    private actor Session {
        static let shared = Session()
        let session = URLSession(configuration:.ephemeral)
        var crumb: String?
        static let agent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36"
        func data(_ address: String, crumbed: Bool) async -> Data? {
            for attempt in 0..<2 {
                var address = address
                if crumbed {
                    if crumb == nil || attempt > 0 { crumb = await fetchCrumb() }
                    guard let crumb else { return nil }
                    address += (address.contains("?") ? "&" : "?") + "crumb=" + (crumb.addingPercentEncoding(withAllowedCharacters:.alphanumerics) ?? crumb)
                }
                guard let url = URL(string:address) else { return nil }
                var request = URLRequest(url:url); request.timeoutInterval = 15; request.setValue(Self.agent, forHTTPHeaderField:"User-Agent")
                guard let (data, response) = try? await session.data(for:request), let code = (response as? HTTPURLResponse)?.statusCode else { return nil }
                if code == 200 { return data }
                if !(crumbed && (code == 401 || code == 403)) { return nil }
            }
            return nil
        }
        private func fetchCrumb() async -> String? {
            var request = URLRequest(url:URL(string:"https://fc.yahoo.com/")!); request.setValue(Self.agent, forHTTPHeaderField:"User-Agent"); request.timeoutInterval = 15
            _ = try? await session.data(for:request)
            request.url = URL(string:"https://query2.finance.yahoo.com/v1/test/getcrumb")
            guard let (data, response) = try? await session.data(for:request), (response as? HTTPURLResponse)?.statusCode == 200,
                  let crumb = String(data:data, encoding:.utf8), !crumb.isEmpty, crumb.count < 40 else { return nil }
            return crumb
        }
    }
    /// An option contract's symbol (AAPL261120C00250000) rather than a stock's.
    static func isOption(_ symbol: String) -> Bool { symbol.range(of:#"^[A-Z.]{1,6}\d{6}[CP]\d{8}$"#, options:.regularExpression) != nil }
    private static func symbol(_ ticker: String) -> String { ticker.replacingOccurrences(of:".", with:"-").addingPercentEncoding(withAllowedCharacters:.alphanumerics.union(.init(charactersIn:"-"))) ?? ticker }
    private static func number(_ value: Any?) -> Double { (value as? NSNumber)?.doubleValue ?? 0 }

    static func quotes(_ symbols: [String]) async -> [String:Quote] {
        var out: [String:Quote] = [:]
        for chunk in stride(from:0, to:symbols.count, by:50).map({ Array(symbols[$0..<min($0 + 50, symbols.count)]) }) {
            guard let data = await Session.shared.data("https://query1.finance.yahoo.com/v7/finance/quote?symbols=" + chunk.map(symbol).joined(separator:","), crumbed:true),
                  let root = try? JSONSerialization.jsonObject(with:data) as? [String:Any],
                  let results = (root["quoteResponse"] as? [String:Any])?["result"] as? [[String:Any]] else { continue }
            for q in results {
                guard let returned = q["symbol"] as? String, let price = (q["regularMarketPrice"] as? NSNumber)?.doubleValue else { continue }
                let ticker = chunk.first { symbol($0) == returned } ?? returned
                let earnings = (q["earningsTimestampStart"] ?? q["earningsTimestamp"]) as? NSNumber
                out[ticker] = Quote(price:price, changePercent:number(q["regularMarketChangePercent"]), bid:number(q["bid"]), ask:number(q["ask"]),
                                    name:q["longName"] as? String ?? q["shortName"] as? String ?? ticker, marketState:q["marketState"] as? String ?? "",
                                    earnings:earnings.map { Date(timeIntervalSince1970:$0.doubleValue) })
                out[ticker]?.marketCap = number(q["marketCap"]); out[ticker]?.volume = number(q["regularMarketVolume"]); out[ticker]?.averageVolume = number(q["averageDailyVolume3Month"])
            }
        }
        return out
    }
    /// Daily candles: a year, or `range` ("3y") for testing the rules.
    static func candles(_ ticker: String, range: String = "1y") async -> [Candle] {
        guard let data = await Session.shared.data("https://query1.finance.yahoo.com/v8/finance/chart/\(symbol(ticker))?interval=1d&range=\(range)", crumbed:false),
              let root = try? JSONSerialization.jsonObject(with:data) as? [String:Any],
              let result = ((root["chart"] as? [String:Any])?["result"] as? [[String:Any]])?.first, let stamps = result["timestamp"] as? [NSNumber],
              let q = ((result["indicators"] as? [String:Any])?["quote"] as? [[String:Any]])?.first else { return [] }
        let open = q["open"] as? [Any] ?? [], high = q["high"] as? [Any] ?? [], low = q["low"] as? [Any] ?? [], close = q["close"] as? [Any] ?? [], volume = q["volume"] as? [Any] ?? []
        return stamps.indices.compactMap { i in
            guard i < close.count, i < open.count, i < high.count, i < low.count,
                  let c = (close[i] as? NSNumber)?.doubleValue, let o = (open[i] as? NSNumber)?.doubleValue, let h = (high[i] as? NSNumber)?.doubleValue, let l = (low[i] as? NSNumber)?.doubleValue, c > 0 else { return nil }
            return Candle(date:Date(timeIntervalSince1970:stamps[i].doubleValue), open:o, high:h, low:l, close:c, volume:i < volume.count ? number(volume[i]) : 0)
        }
    }
    /// A year of daily closes for many stocks, 20 a request (Yahoo's limit).
    static func closes(_ tickers: [String]) async -> [String:[(date: Date, close: Double)]] {
        var out: [String:[(date: Date, close: Double)]] = [:]
        for chunk in stride(from:0, to:tickers.count, by:20).map({ Array(tickers[$0..<min($0 + 20, tickers.count)]) }) {
            guard let data = await Session.shared.data("https://query1.finance.yahoo.com/v7/finance/spark?range=1y&interval=1d&symbols=" + chunk.map(symbol).joined(separator:","), crumbed:false),
                  let root = try? JSONSerialization.jsonObject(with:data) as? [String:Any],
                  let results = (root["spark"] as? [String:Any])?["result"] as? [[String:Any]] else { continue }
            for result in results {
                guard let returned = result["symbol"] as? String, let response = (result["response"] as? [[String:Any]])?.first,
                      let stamps = response["timestamp"] as? [NSNumber],
                      let close = ((response["indicators"] as? [String:Any])?["quote"] as? [[String:Any]])?.first?["close"] as? [Any] else { continue }
                let ticker = chunk.first { symbol($0) == returned } ?? returned
                out[ticker] = zip(stamps, close).compactMap { stamp, value in
                    (value as? NSNumber).map { (date:Date(timeIntervalSince1970:stamp.doubleValue), close:$0.doubleValue) }
                }
            }
        }
        return out
    }
    /// Calls and puts for one expiration five to twelve weeks out (see TradingMath.expiration).
    static func chain(_ ticker: String) async -> (calls: [OptionContract], puts: [OptionContract])? {
        guard let data = await Session.shared.data("https://query2.finance.yahoo.com/v7/finance/options/\(symbol(ticker))", crumbed:true),
              let root = try? JSONSerialization.jsonObject(with:data) as? [String:Any],
              let result = ((root["optionChain"] as? [String:Any])?["result"] as? [[String:Any]])?.first,
              let dates = (result["expirationDates"] as? [NSNumber])?.map({ Date(timeIntervalSince1970:$0.doubleValue) }) else { return nil }
        guard let pick = TradingMath.expiration(dates) else { return nil }
        guard let picked = await Session.shared.data("https://query2.finance.yahoo.com/v7/finance/options/\(symbol(ticker))?date=\(Int(pick.timeIntervalSince1970))", crumbed:true),
              let r = try? JSONSerialization.jsonObject(with:picked) as? [String:Any],
              let options = ((((r["optionChain"] as? [String:Any])?["result"] as? [[String:Any]])?.first)?["options"] as? [[String:Any]])?.first else { return nil }
        func contracts(_ key: String, _ type: String) -> [OptionContract] {
            (options[key] as? [[String:Any]] ?? []).compactMap { c in
                guard let symbol = c["contractSymbol"] as? String, let strike = (c["strike"] as? NSNumber)?.doubleValue else { return nil }
                return OptionContract(symbol:symbol, type:type, strike:strike, expiration:pick, bid:number(c["bid"]), ask:number(c["ask"]), last:number(c["lastPrice"]),
                                      openInterest:number(c["openInterest"]), iv:number(c["impliedVolatility"]))
            }
        }
        return (contracts("calls", "call"), contracts("puts", "put"))
    }
    /// The day's most active stocks, gainers and losers: US companies worth
    /// at least $2 billion, trading above $5.
    static func movers() async -> [String] {
        var out: [String] = []
        for id in ["most_actives", "day_gainers", "day_losers"] {
            guard let data = await Session.shared.data("https://query2.finance.yahoo.com/v1/finance/screener/predefined/saved?scrIds=\(id)&count=15", crumbed:true),
                  let root = try? JSONSerialization.jsonObject(with:data) as? [String:Any],
                  let quotes = (((root["finance"] as? [String:Any])?["result"] as? [[String:Any]])?.first)?["quotes"] as? [[String:Any]] else { continue }
            out += quotes.filter { $0["quoteType"] as? String == "EQUITY" && number($0["marketCap"]) >= 2e9 && number($0["regularMarketPrice"]) >= 5 }.compactMap { $0["symbol"] as? String }
        }
        return out
    }
}
