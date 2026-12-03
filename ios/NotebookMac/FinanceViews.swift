import SwiftUI
import Charts
import NotebookCore

/// "All accounts" or one account's id.
let allAccounts = "__all__"

private let accountTypes = ["brokerage", "401k", "ira", "roth_ira", "hsa", "cash", "other"]
private func typeLabel(_ type: String) -> String {
    ["brokerage":"Brokerage", "401k":"401(k)", "ira":"IRA", "roth_ira":"Roth IRA", "hsa":"HSA", "cash":"Cash", "other":"Other"][type] ?? type.replacingOccurrences(of:"_", with:" ").capitalized
}
private func typeIcon(_ type: String) -> String {
    ["brokerage":"chart.line.uptrend.xyaxis", "401k":"briefcase", "ira":"building.columns", "roth_ira":"building.columns", "hsa":"cross.case", "cash":"banknote"][type] ?? "wallet.bifold"
}
/// Balances, values, gains and cash: masked while Hide Amounts is on.
private func money(_ value: Double) -> String { AmountPrivacy.amount(value) }
private func signed(_ value: Double) -> String { AmountPrivacy.signed(value) }
/// A share price, which stays visible.
private func price(_ value: Double) -> String { value.formatted(.currency(code:"USD")) }
private func percent(_ value: Double) -> String { (value > 0 ? "+" : "") + (value / 100).formatted(.percent.precision(.fractionLength(2))) }

struct FinanceAccounts: View {
    @ObservedObject var finance: FinanceModel
    @ObservedObject var sharing: SharingModel
    @Binding var selection: String?
    private func detail(_ account: FinanceRow) -> String {
        let count = finance.scopedHoldings(account.id).count
        let label = typeLabel(account.text("type")), holdings = count == 0 ? "No holdings" : count == 1 ? "1 holding" : "\(count) holdings"
        let type = label.caseInsensitiveCompare(account.name) == .orderedSame ? holdings : label + " · " + holdings
        return sharing.share(kind:"account", entity:account.id) == nil ? type : type + " · Shared"
    }
    private func value(_ account: FinanceRow) -> Double { (finance.accountSummary(account.id)["totalValue"] as? NSNumber)?.doubleValue ?? 0 }
    var body: some View {
        let accounts = finance.rows("accounts").sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        List(selection:$selection) {
            AccountRow(name:"All Accounts", detail:"\(accounts.count) accounts", value:finance.total("totalValue") - finance.total("realEstateValue"), icon:"square.stack.3d.up.fill").tag(allAccounts)
            Section("Accounts") {
                ForEach(accounts) { account in
                    AccountRow(name:account.name, detail:detail(account), value:value(account), icon:typeIcon(account.text("type"))).tag(account.id)
                }
            }
            if !finance.sharedAccounts.isEmpty {
                Section("Shared with You") {
                    ForEach(finance.sharedAccounts) { shared in
                        AccountRow(name:shared.view["name"] as? String ?? shared.info.title, detail:"From \(shared.info.ownerName.isEmpty ? "someone" : shared.info.ownerName) · View only",
                                   value:SharedAccountView(info:shared.info, view:shared.view, price:finance.price).total, icon:"person.2").tag("shared:" + shared.id)
                    }
                }
            }
        }
        .overlay { if !finance.loaded { PlaceholderRows() } else if accounts.isEmpty { ContentUnavailableView("No accounts yet", systemImage:"building.columns", description:Text("Add an account to start tracking your holdings.")) } }
        // Rows in sections otherwise stay one line tall.
        .environment(\.defaultMinListRowHeight, 48)
        .navigationTitle("Finance")
        .navigationSubtitle(finance.refreshing ? "Updating prices…" : finance.robinhood?.connected == true ? "Live prices from Robinhood" : "")
        .navigationSplitViewColumnWidth(min:240, ideal:280)
        // Fetch prices on opening and keep them current while Finance is shown.
        // With Robinhood connected, real-time quotes every 15 seconds.
        .task { while !Task.isCancelled { await finance.refreshIfStale(); try? await Task.sleep(for:.seconds(finance.robinhood?.connected == true ? 15 : 60)) } }
    }
}

private struct AccountRow: View {
    let name: String, detail: String, value: Double, icon: String
    var body: some View {
        HStack(spacing:10) {
            Image(systemName:icon).font(.system(size:13, weight:.medium)).foregroundStyle(.green)
                .frame(width:28, height:28).background(Color.green.opacity(0.12), in:RoundedRectangle(cornerRadius:MacStyle.controlRadius, style:.continuous))
            VStack(alignment:.leading, spacing:1) { Text(name).font(.system(.body, weight:.semibold)).lineLimit(1); Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            Spacer(minLength:6)
            Text(money(value)).font(.callout.weight(.medium)).monospacedDigit()
        }
        .padding(.vertical, 4)
    }
}

/// Edits open as sheets: an account (nil id for new) or a transaction.
enum FinanceSheet: Identifiable {
    case account(FinanceRow), transaction(FinanceRow)
    var id: String { switch self { case .account(let r): "a-" + r.id; case .transaction(let r): "t-" + r.id } }
}

/// Holdings table columns; each header sorts by its column.
private enum HoldingSort: String { case symbol, shares, price, value, today, gain, gainPercent }

/// A holding's columns, for the table to show and sort by.
private extension FinanceRow {
    var holdingSymbol: String { text("ticker") }
    var holdingShares: Double { number("totalShares") }
    var holdingPrice: Double { number("currentPrice") }
    var holdingValue: Double { number("currentValue") }
    var holdingToday: Double { number("dayChange") }
    var holdingGain: Double { number("profitLoss") }
    var holdingGainPercent: Double { number("profitLossPercent") }
}

struct FinanceDetail: View {
    @ObservedObject var finance: FinanceModel
    var sharing: SharingModel? = nil
    let accountID: String
    @State private var sharingSheet = false
    var openAccount: (String) -> Void = { _ in }
    /// For ticker pages: Trading's alerts and watchlist (nil in kid mode).
    var trading: TradingModel?
    var openAlert: (String) -> Void = { _ in }
    @State private var sheet: FinanceSheet?
    @State private var ticker: String?
    @State private var showingAccounts = false
    @AppStorage("finance-holdings-sort") private var sortKey = HoldingSort.value.rawValue
    @AppStorage("finance-holdings-ascending") private var ascending = false
    @State private var deleting: FinanceRow?
    @State private var selectedHolding: FinanceRow.ID?
    @State private var holdingOrder: [KeyPathComparator<FinanceRow>] = []
    private var account: FinanceRow? { finance.rows("accounts").first { $0.id == accountID } }
    private var summary: [String:Any] { accountID == allAccounts ? finance.summary : finance.accountSummary(accountID) }
    private func number(_ key: String) -> Double { (summary[key] as? NSNumber)?.doubleValue ?? 0 }
    var body: some View {
        let holdings = sorted(accountID == allAccounts ? finance.holdings : finance.scopedHoldings(accountID))
        let transactions = finance.rows("transactions").filter { accountID == allAccounts || $0.text("accountId") == accountID }.sorted { $0.text("date") > $1.text("date") }
        let names = Dictionary(uniqueKeysWithValues:finance.rows("accounts").map { ($0.id, $0.name) })
        let priced = holdings.isEmpty || finance.fullyPriced
        ScrollView {
            VStack(alignment:.leading, spacing:24) {
                VStack(alignment:.leading, spacing:4) {
                    Text(account.map { typeLabel($0.text("type")) } ?? "\(finance.rows("accounts").count) accounts").font(.callout).foregroundStyle(.secondary)
                    Text(account?.name ?? "All Accounts").font(MacStyle.titleFont)
                    Text(money(number("totalValue") - number("realEstateValue"))).font(MacStyle.figureFont).monospacedDigit().padding(.top, 6)
                    if !priced { WarningLabel(text:"Some holdings have no current price yet, so totals leave them out. Refresh prices to update them.").padding(.top, 2) }
                }
                HStack(alignment:.top, spacing:12) {
                    StatTile(title:"Today", value:priced ? signed(number("totalDayChange")) : "—", detail:priced ? percent(number("totalDayChangePercent")) : "Waiting for prices", tint:priced ? .gain(number("totalDayChange")) : .secondary)
                    StatTile(title:"Total gain", value:priced ? signed(number("totalPL")) : "—", detail:priced ? percent(number("totalPLPercent")) : "Waiting for prices", tint:priced ? .gain(number("totalPL")) : .secondary)
                    Button { showingAccounts = true } label: {
                        StatTile(title:"Cash", value:money(number("cash")), detail:"Ready to invest")
                            .overlay(alignment:.topTrailing) { Image(systemName:"chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary).padding(14) }
                            .contentShape(Rectangle())
                    }
                        .buttonStyle(.plain).help("Show every account's value, cash and gains")
                    StatTile(title:"Holdings", value:"\(holdings.count)", detail:holdings.count == 1 ? "position" : "positions")
                }
                valueChart(finance.valueHistory(accountID == allAccounts ? nil : accountID))
                SectionBlock("Holdings") {
                    if holdings.isEmpty { Text("No holdings yet. Add a buy or an existing holding.").foregroundStyle(.secondary).card() }
                    else {
                        holdingsTable(holdings)
                    }
                }
                SectionBlock("Transactions") {
                    if transactions.isEmpty { Text("No transactions yet.").foregroundStyle(.secondary).card() }
                    else {
                        VStack(spacing:0) {
                            ForEach(Array(transactions.enumerated()), id:\.element.id) { index, t in
                                if index > 0 { Divider() }
                                TransactionRow(transaction:t, ticker:finance.displayTicker(t.text("ticker")), account:accountID == allAccounts ? names[t.text("accountId")] : nil,
                                               open:{ ticker = t.text("ticker") }, edit:{ sheet = .transaction(t) })
                                    .contextMenu { Button("Edit") { sheet = .transaction(t) }; Button("Delete", role:.destructive) { deleting = t } }
                            }
                        }
                        .card(padding:16)
                    }
                }
            }
            .pageColumn(1000)
        }
        .navigationDestination(item:$ticker) { TickerDetail(finance:finance, ticker:$0, openAccount:openAccount, trading:trading, openAlert:openAlert) }
        .navigationDestination(isPresented:$showingAccounts) { FinanceAccountsTable(finance:finance, openAccount:openAccount) }
        .navigationTitle(account?.name ?? "All Accounts")
        .navigationSubtitle(finance.notice ?? "")
        .toolbar { toolbar }
        .sheet(isPresented:$sharingSheet) { shareSheet }
        .sheet(item:$sheet) { item in
            switch item {
            case .account(let row): AccountEditor(finance:finance, row:row)
            case .transaction(let row): TransactionEditor(finance:finance, row:row)
            }
        }
        .confirmationDialog("Delete “\(deleting?.name ?? "")”?", isPresented:Binding(get:{ deleting != nil }, set:{ if !$0 { deleting = nil } }), presenting:deleting) { row in
            Button("Delete", role:.destructive) { finance.delete(row, field:row.raw["accountId"] == nil ? "accounts" : "transactions") }
        } message: { row in Text(row.raw["accountId"] == nil ? "This also removes the account's transactions. Your other accounts are kept." : "The account's cash is adjusted as if this transaction never happened.") }
    }
    /// Holdings as a table: click a heading to sort, drag its edge to resize.
    /// Double-click a row (or press Return) to open the stock's page.
    private func holdingsTable(_ holdings: [FinanceRow]) -> some View {
        Table(holdings, selection:$selectedHolding, sortOrder:$holdingOrder) {
            TableColumn("Symbol", value:\.holdingSymbol) { h in
                Button { ticker = h.holdingSymbol } label: {
                    HStack(spacing:8) {
                        Monogram(text:h.holdingSymbol, tint:Monogram.tint(for:h.holdingSymbol), size:20)
                        Text(finance.displayTicker(h.holdingSymbol)).fontWeight(.semibold)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain).help("Show \(h.holdingSymbol) details")
            }
            .width(min:110, ideal:150)
            TableColumn("Shares", value:\.holdingShares) { h in
                Text(AmountPrivacy.quantity(h.holdingShares)).monospacedDigit().foregroundStyle(.secondary)
            }
            .width(min:56, ideal:70).alignment(.trailing)
            TableColumn("Price", value:\.holdingPrice) { h in Text(h.holdingPrice > 0 ? price(h.holdingPrice) : "—").monospacedDigit() }
                .width(min:64, ideal:80).alignment(.trailing)
            TableColumn("Value", value:\.holdingValue) { h in Text(h.holdingPrice > 0 ? money(h.holdingValue) : "—").monospacedDigit().fontWeight(.medium) }
                .width(min:76, ideal:100).alignment(.trailing)
            TableColumn("Today", value:\.holdingToday) { h in
                Text(h.holdingPrice > 0 ? signed(h.holdingToday) : "—").monospacedDigit().foregroundStyle(h.holdingPrice > 0 ? Color.gain(h.holdingToday) : .secondary)
            }
            .width(min:70, ideal:90).alignment(.trailing)
            TableColumn("Gain/Loss", value:\.holdingGain) { h in
                Text(h.holdingPrice > 0 ? signed(h.holdingGain) : "—").monospacedDigit().foregroundStyle(h.holdingPrice > 0 ? Color.gain(h.holdingGain) : .secondary)
            }
            .width(min:76, ideal:100).alignment(.trailing)
            TableColumn("Gain %", value:\.holdingGainPercent) { h in
                Text(h.holdingPrice > 0 ? percent(h.holdingGainPercent) : "—").monospacedDigit().foregroundStyle(h.holdingPrice > 0 ? Color.gain(h.holdingGain) : .secondary)
            }
            .width(min:56, ideal:70).alignment(.trailing)
        }
        .contextMenu(forSelectionType:FinanceRow.ID.self) { ids in
            if let symbol = holdings.first(where: { ids.contains($0.id) })?.holdingSymbol {
                Button("Show \(finance.displayTicker(symbol))") { ticker = symbol }
                Button("Add Transaction…") { sheet = .transaction(FinanceRow(raw:accountID == allAccounts ? ["ticker":symbol] : ["ticker":symbol, "accountId":accountID])) }
            }
        } primaryAction: { ids in
            if let symbol = holdings.first(where: { ids.contains($0.id) })?.holdingSymbol { ticker = symbol }
        }
        .onAppear { holdingOrder = [Self.comparator(HoldingSort(rawValue:sortKey) ?? .value, ascending:ascending)] }
        .onChange(of:holdingOrder) { _, order in
            guard let first = order.first, let key = Self.sortColumns.first(where: { $0.path == first.keyPath })?.key else { return }
            sortKey = key.rawValue; ascending = first.order == .forward
        }
        .pageTable(rows:holdings.count)
    }
    private static let sortColumns: [(key: HoldingSort, path: PartialKeyPath<FinanceRow>)] = [
        (.symbol, \FinanceRow.holdingSymbol), (.shares, \FinanceRow.holdingShares), (.price, \FinanceRow.holdingPrice), (.value, \FinanceRow.holdingValue),
        (.today, \FinanceRow.holdingToday), (.gain, \FinanceRow.holdingGain), (.gainPercent, \FinanceRow.holdingGainPercent)]
    private static func comparator(_ key: HoldingSort, ascending: Bool) -> KeyPathComparator<FinanceRow> {
        let order: SortOrder = ascending ? .forward : .reverse
        switch key {
        case .symbol: return KeyPathComparator(\FinanceRow.holdingSymbol, order:order)
        case .shares: return KeyPathComparator(\FinanceRow.holdingShares, order:order)
        case .price: return KeyPathComparator(\FinanceRow.holdingPrice, order:order)
        case .value: return KeyPathComparator(\FinanceRow.holdingValue, order:order)
        case .today: return KeyPathComparator(\FinanceRow.holdingToday, order:order)
        case .gain: return KeyPathComparator(\FinanceRow.holdingGain, order:order)
        case .gainPercent: return KeyPathComparator(\FinanceRow.holdingGainPercent, order:order)
        }
    }
    /// The value in each daily snapshot. Finance saves one while it's open.
    @ViewBuilder private func valueChart(_ data: [(date: Date, value: Double)]) -> some View {
        if data.count == 1 { Label("A value chart appears here after a second day of snapshots.", systemImage:"chart.xyaxis.line").font(.callout).foregroundStyle(.secondary).card() }
        else if data.count > 1 {
            let up = (data.last?.value ?? 0) >= (data.first?.value ?? 0)
            let low = data.map(\.value).min() ?? 0, high = data.map(\.value).max() ?? 0
            let pad = max((high - low) * 0.08, 1)
            VStack(alignment:.leading, spacing:8) {
                HStack(alignment:.firstTextBaseline) {
                    Text("Value over time").font(.headline)
                    Spacer()
                    Text("\(signed((data.last?.value ?? 0) - (data.first?.value ?? 0))) since \(data[0].date.formatted(date:.abbreviated, time:.omitted))")
                        .font(.callout).monospacedDigit().foregroundStyle(up ? .green : .red)
                }
                Chart(data, id:\.date) { point in
                    AreaMark(x:.value("Date", point.date), yStart:.value("Low", low - pad), yEnd:.value("Value", point.value))
                        .foregroundStyle(LinearGradient(colors:[(up ? Color.green : .red).opacity(0.22), (up ? Color.green : .red).opacity(0)], startPoint:.top, endPoint:.bottom)).interpolationMethod(.monotone)
                    LineMark(x:.value("Date", point.date), y:.value("Value", point.value)).foregroundStyle(up ? Color.green : Color.red).lineStyle(StrokeStyle(lineWidth:2)).interpolationMethod(.monotone)
                }
                .chartYScale(domain:(low - pad)...(high + pad))
                .chartXAxis { AxisMarks(preset:.aligned, values:.automatic(desiredCount:4)) }
                .chartYAxis { AxisMarks(position:.trailing) { AxisGridLine(stroke:StrokeStyle(lineWidth:0.5, dash:[2, 3])); if !AmountPrivacy.shared.hidden { AxisValueLabel(format:.currency(code:"USD").precision(.fractionLength(0))) } } }
                .frame(height:200)
                .accessibilityLabel("Value over time")
            }
            .card()
        }
    }
    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItemGroup {
            Button { sheet = .account(FinanceRow(raw:[:])) } label: { Label("Add Account", systemImage:"plus.rectangle.on.folder") }.help("Add an account")
            Button { sheet = .transaction(FinanceRow(raw:accountID == allAccounts ? [:] : ["accountId":accountID])) } label: { Label("Add Transaction", systemImage:"plus") }
                .disabled(finance.rows("accounts").isEmpty).help("Add a buy, sell or existing holding")
            Button { Task { await finance.refreshPrices() } } label: { Label("Refresh Prices", systemImage:"arrow.clockwise") }.disabled(finance.refreshing).help("Refresh prices")
            HideAmountsButton()
        }
        if let account {
            ToolbarItemGroup {
                if let sharing {
                    let shared = sharing.share(kind:"account", entity:account.id)
                    Button { sharingSheet = true } label: { Label("Share", systemImage:shared == nil ? "person.crop.circle.badge.plus" : "person.2.fill") }.help(shared.map(shareLine) ?? "Share a view-only copy of this account")
                }
                Button { sheet = .account(account) } label: { Label("Edit Account", systemImage:"pencil") }.help("Edit account")
                Button(role:.destructive) { deleting = account } label: { Label("Delete Account", systemImage:"trash") }.help("Delete account")
            }
        }
    }
    @ViewBuilder private var shareSheet: some View {
        if let sharing, let account {
            ShareSheet(sharing:sharing, kind:"account", title:account.name, existing:sharing.share(kind:"account", entity:account.id)?.id) { level in
                guard let view = finance.accountView(account.id, level:level) else { return nil }
                return await sharing.shareAccount(account, level:level, view:view)
            }
        }
    }
    private func sorted(_ rows: [FinanceRow]) -> [FinanceRow] {
        let key = HoldingSort(rawValue:sortKey) ?? .value
        if key == .symbol {
            return rows.sorted { let order = $0.text("ticker").localizedStandardCompare($1.text("ticker")); return ascending ? order == .orderedAscending : order == .orderedDescending }
        }
        let field = ["shares":"totalShares", "price":"currentPrice", "value":"currentValue", "today":"dayChange", "gain":"profitLoss", "gainPercent":"profitLossPercent"][key.rawValue]!
        return rows.sorted { a, b in
            let x = a.number(field), y = b.number(field)
            return x == y ? a.text("ticker") < b.text("ticker") : ascending ? x < y : x > y
        }
    }
}

/// Accounts table columns; each header sorts by its column.
private enum AccountSort: String { case name, value, cash, gain, gainPercent, today, todayPercent }

/// Every account side by side: value, cash, gain/loss and today's change, with a totals row.
struct FinanceAccountsTable: View {
    @ObservedObject var finance: FinanceModel
    let openAccount: (String) -> Void
    @AppStorage("finance-accounts-sort") private var sortKey = AccountSort.value.rawValue
    @AppStorage("finance-accounts-ascending") private var ascending = false
    @State private var order: [KeyPathComparator<Line>] = []
    @State private var selection: String?
    private static let totalID = "total"
    private struct Line: Identifiable {
        let id: String, name: String, type: String, value: Double, cash: Double, gain: Double, gainPercent: Double, today: Double, todayPercent: Double, priced: Bool
        var total: Bool { id == FinanceAccountsTable.totalID }
    }
    private func line(_ account: FinanceRow) -> Line {
        let s = finance.accountSummary(account.id)
        func n(_ key: String) -> Double { (s[key] as? NSNumber)?.doubleValue ?? 0 }
        return Line(id:account.id, name:account.name, type:account.text("type"), value:n("totalValue") - n("realEstateValue"), cash:n("cash"), gain:n("totalPL"), gainPercent:n("totalPLPercent"),
                    today:n("totalDayChange"), todayPercent:n("totalDayChangePercent"), priced:finance.scopedHoldings(account.id).allSatisfy { $0.number("currentPrice") > 0 })
    }
    var body: some View {
        ScrollView { page.pageColumn(1000) }
            .navigationTitle("All Accounts")
    }
    /// The page without its scroll view.
    var page: some View {
        let lines = sorted(finance.rows("accounts").map(line))
        return VStack(alignment:.leading, spacing:24) {
            VStack(alignment:.leading, spacing:4) {
                Text("\(lines.count) accounts").font(.callout).foregroundStyle(.secondary)
                Text("All Accounts").font(MacStyle.titleFont)
            }
            if lines.isEmpty { Text("No accounts yet.").foregroundStyle(.secondary).card() }
            else { table(lines) }
        }
    }
    /// The accounts in the chosen order, then a Total row that stays last.
    private func table(_ lines: [Line]) -> some View {
        let total = Line(id:Self.totalID, name:"Total", type:"", value:finance.total("totalValue") - finance.total("realEstateValue"), cash:finance.total("cash"), gain:finance.total("totalPL"),
                         gainPercent:finance.total("totalPLPercent"), today:finance.total("totalDayChange"), todayPercent:finance.total("totalDayChangePercent"), priced:finance.fullyPriced)
        return Table(lines + [total], selection:$selection, sortOrder:$order) {
            TableColumn("Account", value:\.name) { l in
                if l.total { Text(l.name).fontWeight(.semibold).frame(height:20) }
                else {
                    Button { openAccount(l.id) } label: {
                        HStack(spacing:8) {
                            Text(l.name).fontWeight(.semibold).foregroundStyle(.link).lineLimit(1)
                            if typeLabel(l.type).caseInsensitiveCompare(l.name) != .orderedSame { Text(typeLabel(l.type)).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                        }
                        .frame(height:20).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).help("Open \(l.name)")
                }
            }
            .width(min:130, ideal:170)
            TableColumn("Total value", value:\.value) { l in Text(money(l.value)).monospacedDigit().fontWeight(l.total ? .semibold : .medium) }.width(min:80, ideal:100).alignment(.trailing)
            TableColumn("Cash", value:\.cash) { l in Text(money(l.cash)).monospacedDigit().fontWeight(l.total ? .semibold : .regular).foregroundStyle(l.total ? .primary : .secondary) }.width(min:70, ideal:90).alignment(.trailing)
            TableColumn("Gain/Loss", value:\.gain) { l in change(l.gain, known:l.priced).fontWeight(l.total ? .semibold : .regular) }.width(min:76, ideal:96).alignment(.trailing)
            TableColumn("Gain %", value:\.gainPercent) { l in
                Text(l.priced ? percent(l.gainPercent) : "—").monospacedDigit().fontWeight(l.total ? .semibold : .regular).foregroundStyle(l.priced ? Color.gain(l.gain) : .secondary)
            }
            .width(min:56, ideal:66).alignment(.trailing)
            TableColumn("Today", value:\.today) { l in change(l.today, known:l.priced).fontWeight(l.total ? .semibold : .regular) }.width(min:70, ideal:90).alignment(.trailing)
            TableColumn("Today %", value:\.todayPercent) { l in
                Text(l.priced ? percent(l.todayPercent) : "—").monospacedDigit().fontWeight(l.total ? .semibold : .regular).foregroundStyle(l.priced ? Color.gain(l.today) : .secondary)
            }
            .width(min:56, ideal:66).alignment(.trailing)
        }
        .contextMenu(forSelectionType:String.self) { ids in
            if let l = lines.first(where: { ids.contains($0.id) }) { Button("Open \(l.name)") { openAccount(l.id) } }
        } primaryAction: { ids in
            if let l = lines.first(where: { ids.contains($0.id) }) { openAccount(l.id) }
        }
        .onAppear { order = [Self.comparator(AccountSort(rawValue:sortKey) ?? .value, ascending:ascending)] }
        .onChange(of:order) { _, order in
            guard let first = order.first, let key = Self.sortColumns.first(where: { $0.path == first.keyPath })?.key else { return }
            sortKey = key.rawValue; ascending = first.order == .forward
        }
        .pageTable(rows:lines.count + 1)
    }
    private func change(_ value: Double, known: Bool) -> some View {
        Text(known ? signed(value) : "—").monospacedDigit().foregroundStyle(known ? Color.gain(value) : .secondary)
    }
    private static let sortColumns: [(key: AccountSort, path: PartialKeyPath<Line>)] = [
        (.name, \Line.name), (.value, \Line.value), (.cash, \Line.cash), (.gain, \Line.gain), (.gainPercent, \Line.gainPercent), (.today, \Line.today), (.todayPercent, \Line.todayPercent)]
    private static func comparator(_ key: AccountSort, ascending: Bool) -> KeyPathComparator<Line> {
        let order: SortOrder = ascending ? .forward : .reverse
        switch key {
        case .name: return KeyPathComparator(\Line.name, order:order)
        case .value: return KeyPathComparator(\Line.value, order:order)
        case .cash: return KeyPathComparator(\Line.cash, order:order)
        case .gain: return KeyPathComparator(\Line.gain, order:order)
        case .gainPercent: return KeyPathComparator(\Line.gainPercent, order:order)
        case .today: return KeyPathComparator(\Line.today, order:order)
        case .todayPercent: return KeyPathComparator(\Line.todayPercent, order:order)
        }
    }
    private func sorted(_ lines: [Line]) -> [Line] {
        let key = AccountSort(rawValue:sortKey) ?? .value
        if key == .name {
            return lines.sorted { let order = $0.name.localizedStandardCompare($1.name); return ascending ? order == .orderedAscending : order == .orderedDescending }
        }
        let field: (Line) -> Double = switch key { case .cash: \.cash; case .gain: \.gain; case .gainPercent: \.gainPercent; case .today: \.today; case .todayPercent: \.todayPercent; default: \.value }
        return lines.sorted { a, b in
            let x = field(a), y = field(b)
            return x == y ? a.name < b.name : ascending ? x < y : x > y
        }
    }
}

/// One buy, sell or existing holding in the list.
private struct TransactionRow: View {
    let transaction: FinanceRow
    let ticker: String
    let account: String?
    let open: () -> Void
    let edit: () -> Void
    @State private var hovering = false
    var body: some View {
        let t = transaction, kind = t.text("type")
        HStack(spacing:12) {
            Pill(text:kind == "holding" ? "Holding" : kind.capitalized, tint:kind == "buy" ? .green : kind == "sell" ? .red : .secondary).frame(width:62, alignment:.leading)
            Button(action:open) { Text(ticker).font(.body.weight(.semibold)) }.buttonStyle(.plain).frame(width:64, alignment:.leading)
            Text("\(AmountPrivacy.quantity(t.number("quantity"))) × \(price(t.number("pricePerShare")))").monospacedDigit()
            if let account { Text(account).foregroundStyle(.secondary).lineLimit(1) }
            Spacer(minLength:8)
            Text(JournalDates.date(t.text("date"))?.formatted(date:.abbreviated, time:.omitted) ?? String(t.text("date").prefix(10))).foregroundStyle(.secondary).monospacedDigit()
            Button(action:edit) { Image(systemName:"pencil") }.buttonStyle(.borderless).help("Edit").opacity(hovering ? 1 : 0)
        }
        .font(.callout).padding(.vertical, 9).contentShape(Rectangle())
        .onHover { hovering = $0 }
    }
}

struct AccountEditor: View {
    @ObservedObject var finance: FinanceModel
    let row: FinanceRow
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var type: String
    @State private var cash: String
    @State private var problem: String?
    init(finance: FinanceModel, row: FinanceRow) {
        self.finance = finance; self.row = row
        _name = State(initialValue:row.text("name")); _type = State(initialValue:row.text("type").isEmpty ? "brokerage" : row.text("type"))
        _cash = State(initialValue:row.raw["cashBalance"] == nil ? "" : String(row.number("cashBalance")))
    }
    var body: some View {
        EditorSheet(title:row.id.isEmpty ? "New Account" : "Edit Account", width:420, height:300) {
            Section {
                TextField("Name", text:$name, prompt:Text("Brokerage"))
                Picker("Type", selection:$type) { ForEach(accountTypes + (accountTypes.contains(type) ? [] : [type]), id:\.self) { Text(typeLabel($0)).tag($0) } }
                TextField("Cash balance", text:$cash, prompt:Text("0.00"))
            } footer: { if let problem { Text(problem).foregroundStyle(.red) } }
        } actions: {
            Spacer(); Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            Button(row.id.isEmpty ? "Add Account" : "Save") { save() }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
        }
    }
    private func save() {
        guard !name.trimmingCharacters(in:.whitespaces).isEmpty else { problem = "Enter a name."; return }
        let amount = cash.trimmingCharacters(in:.whitespaces).isEmpty ? 0 : Double(cash.replacingOccurrences(of:",", with:""))
        guard let amount, amount.isFinite else { problem = "Enter a cash balance, like 1250.00."; return }
        var updated = row
        updated.raw["name"] = name.trimmingCharacters(in:.whitespaces); updated.raw["type"] = type; updated.raw["cashBalance"] = amount
        if finance.save(updated, field:"accounts") { dismiss() }
    }
}

struct TransactionEditor: View {
    @ObservedObject var finance: FinanceModel
    let row: FinanceRow
    @Environment(\.dismiss) private var dismiss
    @State private var kind: String
    @State private var account: String
    @State private var ticker: String
    @State private var asset: String
    @State private var option: OptionDraft
    @State private var quantity: String
    @State private var price: String
    @State private var date: Date
    @State private var notes: String
    @State private var problem: String?
    init(finance: FinanceModel, row: FinanceRow) {
        self.finance = finance; self.row = row
        _kind = State(initialValue:row.text("type").isEmpty ? "buy" : row.text("type"))
        _account = State(initialValue:row.text("accountId").isEmpty ? (finance.rows("accounts").first?.id ?? "") : row.text("accountId"))
        _ticker = State(initialValue:row.text("ticker"))
        let meta = finance.optionMeta(row.text("ticker"))
        _asset = State(initialValue:meta == nil ? "stock" : "option")
        _option = State(initialValue:OptionDraft(meta))
        _quantity = State(initialValue:row.raw["quantity"] == nil ? "" : String(row.number("quantity")))
        _price = State(initialValue:row.raw["pricePerShare"] == nil ? "" : String(row.number("pricePerShare")))
        _date = State(initialValue:JournalDates.date(row.text("date")) ?? Date())
        _notes = State(initialValue:row.text("notes"))
    }
    var body: some View {
        EditorSheet(title:row.id.isEmpty ? "New Transaction" : "Edit Transaction", width:480, height:asset == "option" ? 640 : 520) {
            Section {
                Picker("Kind", selection:$kind) { Text("Buy").tag("buy"); Text("Sell").tag("sell"); Text("Existing holding").tag("holding") }.pickerStyle(.segmented)
                Picker("Account", selection:$account) { ForEach(finance.rows("accounts")) { Text($0.name).tag($0.id) } }
                Picker("Asset", selection:$asset) { Text("Stock").tag("stock"); Text("Option").tag("option") }.pickerStyle(.segmented)
            } footer: {
                Text(footer)
            }
            Section {
                if asset == "option" {
                    OptionContractFields(finance:finance, draft:$option, price:$price)
                } else {
                    TextField("Symbol", text:$ticker, prompt:Text("VTI"))
                }
                TextField(asset == "option" ? "Contracts" : "Shares", text:$quantity, prompt:Text(asset == "option" ? "1" : "10"))
                TextField(asset == "option" ? "Premium per share" : "Price per share", text:$price, prompt:Text(asset == "option" ? "3.20" : "250.00"))
                DatePicker("Date", selection:$date, displayedComponents:.date)
                TextField("Notes", text:$notes, prompt:Text("Optional"))
            } footer: { if let problem { Text(problem).foregroundStyle(.red) } }
        } actions: {
            if !row.id.isEmpty { Button("Delete", role:.destructive) { if finance.saveTransaction(row, deleting:true) { dismiss() } } }
            Spacer(); Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            Button(row.id.isEmpty ? "Add" : "Save") { save() }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
        }
    }
    private var footer: String {
        let cash = kind == "holding" ? "Records \(asset == "option" ? "contracts" : "shares") you already own. Cash isn't changed." : kind == "buy" ? "Takes the cost out of the account's cash." : "Adds the proceeds to the account's cash."
        guard asset == "option" else { return cash }
        let each = Double(price.replacingOccurrences(of:",", with:"")) ?? 0, count = Double(quantity.replacingOccurrences(of:",", with:"")) ?? 0
        let total = each > 0 && count > 0 ? " Here: \((each * count * 100).formatted(.currency(code:"USD")))." : ""
        return "\(kind == "sell" ? "Sell to close" : "Buy to open") a call or put. One contract covers 100 shares, so it costs the premium × 100.\(total) \(cash)"
    }
    private func save() {
        var symbol = ticker.trimmingCharacters(in:.whitespaces).uppercased()
        if asset == "option" { do { symbol = try option.symbol() } catch { problem = error.localizedDescription; return } }
        guard !symbol.isEmpty else { problem = "Enter a symbol, like VTI."; return }
        let unit = asset == "option" ? "contracts" : "shares"
        guard let shares = Double(quantity.replacingOccurrences(of:",", with:"")), shares > 0, shares.isFinite else { problem = "Enter how many \(unit)."; return }
        guard let each = Double(price.replacingOccurrences(of:",", with:"")), each > 0, each.isFinite else { problem = asset == "option" ? "Enter the premium per share, like 3.20." : "Enter the price per share."; return }
        guard !account.isEmpty else { problem = "Choose an account."; return }
        var updated = row
        updated.raw["type"] = kind; updated.raw["accountId"] = account; updated.raw["ticker"] = symbol
        updated.raw["quantity"] = shares; updated.raw["pricePerShare"] = each
        // A plain local date, as the iPhone and the original Mac app store it.
        let day = DateFormatter(); day.locale = Locale(identifier:"en_US_POSIX"); day.dateFormat = "yyyy-MM-dd"
        updated.raw["date"] = day.string(from:date); updated.raw["notes"] = notes
        if finance.saveTransaction(updated) { dismiss() }
    }
}

/// Shows or hides dollar amounts across Finance (also View ▸ Hide Amounts, ⇧⌘H).
struct HideAmountsButton: View {
    var body: some View {
        let hidden = AmountPrivacy.shared.hidden
        Button { AmountPrivacy.shared.hidden.toggle() } label: { Label(hidden ? "Show Amounts" : "Hide Amounts", systemImage:hidden ? "eye.slash" : "eye") }
            .help(hidden ? "Show dollar amounts (⇧⌘H)" : "Hide dollar amounts, for use in public; prices and percentages stay (⇧⌘H)")
    }
}
