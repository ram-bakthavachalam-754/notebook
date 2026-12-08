import SwiftUI
import Charts
import NotebookCore

/// Where a Home tile or search result leads.
struct HomeActions {
    var open: (MacSection) -> Void
    var note: (String) -> Void
    var entry: (String) -> Void
    var document: (String) -> Void
    var story: (String) -> Void
    var trade: (String) -> Void
    var thread: (String) -> Void
    var focus: () -> Void
    var newEntry: () -> Void
}

/// The page Notebook opens on: a tile for each section with what's newest in
/// it, in place of a sidebar. A tile's heading opens the section; a row opens
/// that item.
struct MacHome: View {
    @ObservedObject var model: NotebookModel
    @ObservedObject var finance: FinanceModel
    let sections: [MacSection]
    let actions: HomeActions
    @State private var query = ""
    @State private var question = ""
    private var kid: Bool { model.agent.kidMode }
    private let columns = [GridItem(.adaptive(minimum:300), spacing:14, alignment:.top)]
    var body: some View {
        ScrollView {
            VStack(alignment:.leading, spacing:0) {
                let q = query.trimmingCharacters(in:.whitespaces)
                if q.isEmpty { tiles } else { HomeSearchResults(model:model, query:q, sections:sections.filter { model.canOpen($0.rawValue) }, actions:actions) }
            }
            .padding(.horizontal, NotebookStyle.pagePadding).padding(.vertical, 26)
            .frame(maxWidth:.infinity, alignment:.leading)
        }
        .background(Color(nsColor:.windowBackgroundColor))
        .searchable(text:$query, prompt:"Search Notebook")
        .navigationTitle("Notebook")
    }
    @ViewBuilder private var tiles: some View {
        Text(Self.greeting()).font(NotebookStyle.titleFont)
        Text(Date().formatted(.dateTime.weekday(.wide).month(.wide).day())).font(.title3).foregroundStyle(.secondary).padding(.top, 2)
        if sections.contains(.agent) && !kid && model.canOpen("agent") { askBox.padding(.top, 20) }
        LazyVGrid(columns:columns, alignment:.leading, spacing:14) {
            ForEach(sections) { section in tile(section) }
        }
        .padding(.top, 20)
    }
    @ViewBuilder private func tile(_ section: MacSection) -> some View {
        if model.isLocked(section.rawValue) {
            HomeTile(section:section, title:kid && section == .agent ? "Ask" : nil, open:{ actions.open(section) }) {
                Label("Locked", systemImage:"lock.fill").font(.callout).foregroundStyle(.secondary).padding(.vertical, 4)
            }
        } else { unlockedTile(section) }
    }
    @ViewBuilder private func unlockedTile(_ section: MacSection) -> some View {
        switch section {
        case .notes: NotesTile(model:model, actions:actions)
        case .journal: JournalTile(model:model, actions:actions)
        case .finance: FinanceTile(finance:finance, actions:actions)
        case .trading: TradingTile(trading:model.trading, actions:actions)
        case .explore: ExploreTile(explore:model.explore, actions:actions)
        case .news: NewsTile(news:model.news, actions:actions)
        case .links: LinksTile(links:model.links, actions:actions)
        case .documents: DocumentsTile(documents:model.documents, actions:actions)
        case .agent: AgentTile(agent:model.agent, actions:actions)
        case .money: MoneyTile(money:model.money, actions:actions)
        case .focus: FocusTile(focus:model.focus, actions:actions)
        }
    }
    /// A question typed here starts a new conversation. It can read the
    /// notebook but not change it; edits are allowed from the Agent page.
    private var askBox: some View {
        HStack(spacing:10) {
            Image(systemName:"sparkles").foregroundStyle(MacSection.agent.tint)
            TextField("Ask about your notes, journal, finances or documents…", text:$question).textFieldStyle(.plain).font(.title3).onSubmit(ask)
            Button(action:ask) { Image(systemName:"arrow.up.circle.fill").font(.title2) }
                .buttonStyle(.plain).foregroundStyle(question.trimmingCharacters(in:.whitespaces).isEmpty ? Color.secondary : Color.accentColor)
                .help("Ask").accessibilityLabel("Ask")
        }
        .padding(.horizontal, 14).padding(.vertical, 11)
        .background(Color.homeTile, in:RoundedRectangle(cornerRadius:NotebookStyle.cardRadius, style:.continuous))
        .overlay(RoundedRectangle(cornerRadius:NotebookStyle.cardRadius, style:.continuous).strokeBorder(Color.cardStroke))
    }
    private func ask() {
        let text = question.trimmingCharacters(in:.whitespacesAndNewlines)
        let agent = model.agent
        // Without a model connected, the Agent page says how to connect one.
        guard !text.isEmpty, !agent.busy, agent.hasKey || agent.config["provider"] == "compatible" else { actions.open(.agent); return }
        question = ""; agent.newChat(); agent.send(text, allowWrites:false); actions.open(.agent)
    }
    static func greeting(_ date: Date = Date()) -> String {
        switch Calendar.current.component(.hour, from:date) {
        case 5..<12: "Good morning"
        case 12..<17: "Good afternoon"
        default: "Good evening"
        }
    }
}

/// A Home tile: the section's icon and name (a button that opens it), a short
/// line at the trailing edge, and the section's newest content below.
struct HomeTile<Content: View>: View {
    let section: MacSection
    var title: String? = nil
    var meta: String = ""
    let open: () -> Void
    @ViewBuilder var content: () -> Content
    @State private var hovering = false
    var body: some View {
        VStack(alignment:.leading, spacing:8) {
            Button(action:open) {
                HStack(spacing:8) {
                    Image(systemName:section.icon).font(.system(size:13, weight:.semibold)).foregroundStyle(.white)
                        .frame(width:26, height:26).background(section.tint.gradient, in:RoundedRectangle(cornerRadius:NotebookStyle.controlRadius, style:.continuous))
                    Text(title ?? section.title).font(.headline)
                    Spacer(minLength:8)
                    Text(meta).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    Image(systemName:"chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).help("Open \(title ?? section.title)")
            content()
            Spacer(minLength:0)
        }
        .padding(14)
        .frame(maxWidth:.infinity, minHeight:176, alignment:.topLeading)
        .background(Color.homeTile, in:RoundedRectangle(cornerRadius:NotebookStyle.cardRadius, style:.continuous))
        .overlay(RoundedRectangle(cornerRadius:NotebookStyle.cardRadius, style:.continuous).strokeBorder(hovering ? Color.primary.opacity(0.18) : Color.cardStroke))
        .contentShape(RoundedRectangle(cornerRadius:NotebookStyle.cardRadius, style:.continuous))
        .onTapGesture(perform:open)
        .onHover { hovering = $0 }
    }
}

/// One line in a tile: a title, a quiet detail at the trailing edge.
struct HomeRow: View {
    let title: String
    var detail: String = ""
    var tint: Color = .secondary
    let action: () -> Void
    @State private var hovering = false
    var body: some View {
        Button(action:action) {
            HStack(spacing:8) {
                Text(title).lineLimit(1).truncationMode(.tail)
                Spacer(minLength:8)
                if !detail.isEmpty { Text(detail).font(.caption).foregroundStyle(tint).lineLimit(1).layoutPriority(1) }
            }
            .padding(.vertical, 4).padding(.horizontal, 6)
            .background(hovering ? Color.primary.opacity(0.06) : .clear, in:RoundedRectangle(cornerRadius:NotebookStyle.controlRadius, style:.continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).padding(.horizontal, -6)
        .onHover { hovering = $0 }
    }
}

/// What a tile says when its section is empty.
private struct HomeEmpty: View {
    let text: String
    var body: some View { Text(text).font(.callout).foregroundStyle(.secondary).padding(.vertical, 4) }
}

private struct NotesTile: View {
    @ObservedObject var model: NotebookModel
    let actions: HomeActions
    var body: some View {
        HomeTile(section:.notes, meta:model.notes.count == 1 ? "1 note" : "\(model.notes.count) notes", open:{ actions.open(.notes) }) {
            if model.notes.isEmpty { HomeEmpty(text:model.loaded ? "No notes yet. Press ⌘N to write one." : "Loading…") }
            ForEach(model.notes.prefix(4)) { note in
                HomeRow(title:note.displayTitle, detail:notebookDate(note.modified).map(NoteRow.shortDate) ?? "") { actions.note(note.id) }
            }
        }
    }
}

private struct JournalTile: View {
    @ObservedObject var model: NotebookModel
    let actions: HomeActions
    private var wroteToday: Bool { model.journal.contains { $0.entryDate.map(Calendar.current.isDateInToday) ?? false } }
    var body: some View {
        HomeTile(section:.journal, meta:model.journal.count == 1 ? "1 entry" : "\(model.journal.count) entries", open:{ actions.open(.journal) }) {
            if !wroteToday && model.loaded { HomeRow(title:"Write about today", detail:"⇧⌘N", tint:Color.secondary, action:actions.newEntry).foregroundStyle(Color.accentColor) }
            ForEach(model.journal.prefix(wroteToday ? 4 : 3)) { entry in
                HomeRow(title:(entry.entryDate.map { $0.formatted(.dateTime.weekday(.abbreviated).day()) + "  " } ?? "") + (entry.preview.isEmpty ? "No text" : entry.preview),
                        detail:entry.mood.label, tint:entry.mood.tint) { actions.entry(entry.id) }
            }
        }
    }
}

private struct FinanceTile: View {
    @ObservedObject var finance: FinanceModel
    let actions: HomeActions
    var body: some View {
        let accounts = finance.rows("accounts").count, history = finance.valueHistory()
        HomeTile(section:.finance, meta:accounts == 1 ? "1 account" : "\(accounts) accounts", open:{ actions.open(.finance) }) {
            if accounts == 0 { HomeEmpty(text:finance.loaded ? "Add an account to see your holdings here." : "Loading…") }
            else {
                Text(AmountPrivacy.amount(finance.total("totalValue") - finance.total("realEstateValue"))).font(.title.weight(.semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
                if finance.fullyPriced {
                    let change = finance.total("totalDayChange")
                    Text("\(AmountPrivacy.shared.hidden ? "" : (change >= 0 ? "+" : "") + finance.money(change) + " ")(\((finance.total("totalDayChangePercent") / 100).formatted(.percent.precision(.fractionLength(2))))) today")
                        .font(.callout).monospacedDigit().foregroundStyle(Color.gain(change))
                } else { Text("Waiting for prices").font(.callout).foregroundStyle(.secondary) }
                if history.count > 1 {
                    let low = history.map(\.value).min() ?? 0, high = history.map(\.value).max() ?? 1
                    Chart(history, id:\.date) { LineMark(x:.value("Date", $0.date), y:.value("Value", $0.value)).interpolationMethod(.monotone).foregroundStyle(Color.green) }
                        .chartXAxis(.hidden).chartYAxis(.hidden).chartYScale(domain:low...max(high, low + 1))
                        .frame(height:44).accessibilityLabel("Value over time")
                }
            }
        }
    }
}

private struct TradingTile: View {
    @ObservedObject var trading: TradingModel
    let actions: HomeActions
    var body: some View {
        let waiting = trading.ideas.filter(\.pending)
        HomeTile(section:.trading, meta:waiting.isEmpty ? "" : waiting.count == 1 ? "1 alert" : "\(waiting.count) alerts", open:{ actions.open(.trading) }) {
            if waiting.isEmpty { HomeEmpty(text:"No alerts waiting.") }
            ForEach(waiting.prefix(3)) { idea in HomeRow(title:"\(idea.ticker) · \(idea.vehicleLabel)", detail:"To buy", tint:.teal) { actions.trade(idea.id) } }
            Spacer(minLength:0)
            Text("\(AmountPrivacy.amount(trading.available)) available · market \(trading.marketHours ? "open" : "closed")").font(.caption).foregroundStyle(.secondary)
        }
    }
}

private struct ExploreTile: View {
    @ObservedObject var explore: ExploreModel
    let actions: HomeActions
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        // Unclassified has no code; it isn't a sector to show here.
        let sectors = explore.tree().filter { !$0.code.isEmpty }
        HomeTile(section:.explore, meta:ExploreModel.info(explore.list).short, open:{ actions.open(.explore) }) {
            if sectors.isEmpty { HomeEmpty(text:"Open Explore to load the lists and prices.") }
            else {
                LazyVGrid(columns:Array(repeating:GridItem(.flexible(), spacing:4), count:4), spacing:4) {
                    ForEach(sectors.prefix(12)) { sector in
                        let change = explore.change(of:sector.symbols, "1D")
                        VStack(alignment:.leading, spacing:1) {
                            Text(sector.name).font(.caption2.weight(.semibold)).lineLimit(1)
                            Text(change.map { ($0 / 100).formatted(.percent.precision(.fractionLength(1)).sign(strategy:.always())) } ?? "–").font(.caption2).monospacedDigit()
                        }
                        .foregroundStyle(.white).padding(5).frame(maxWidth:.infinity, alignment:.leading)
                        .background(exploreHeat(change, "1D", dark:scheme == .dark), in:RoundedRectangle(cornerRadius:NotebookStyle.controlRadius, style:.continuous))
                        .help(sector.name)
                    }
                }
                .allowsHitTesting(false)
            }
        }
    }
}

private struct NewsTile: View {
    @ObservedObject var news: NewsModel
    let actions: HomeActions
    var body: some View {
        let stories = news.latest
        HomeTile(section:.news, meta:news.fetchedAt.map { "Updated " + $0.formatted(date:.omitted, time:.shortened) } ?? "", open:{ actions.open(.news) }) {
            if stories.isEmpty { HomeEmpty(text:news.topics.isEmpty && news.loaded ? "Follow a few topics to see headlines here." : news.loading || !news.loaded ? "Getting headlines…" : "No headlines right now.") }
            ForEach(stories.prefix(4)) { story in HomeRow(title:story.title, detail:story.byline) { actions.story(story.url) } }
        }
        // The same half-hourly refresh the News page does when it opens.
        .task { news.reload(); await news.refresh() }
    }
}

private struct LinksTile: View {
    @ObservedObject var links: LinksModel
    let actions: HomeActions
    var body: some View {
        HomeTile(section:.links, meta:links.links.count == 1 ? "1 link" : "\(links.links.count) links", open:{ actions.open(.links) }) {
            if links.links.isEmpty { HomeEmpty(text:"Paste or drop a link in Links to save it.") }
            ForEach(links.links.prefix(4)) { link in HomeRow(title:link.title, detail:link.site) { actions.open(.links) } }
        }
    }
}

private struct DocumentsTile: View {
    @ObservedObject var documents: DocumentsModel
    let actions: HomeActions
    var body: some View {
        let items = documents.documents
        HomeTile(section:.documents, meta:items.count == 1 ? "1 document" : "\(items.count) documents", open:{ actions.open(.documents) }) {
            if items.isEmpty { HomeEmpty(text:documents.loaded ? "Add files to search and ask about them." : "Loading…") }
            ForEach(items.prefix(4)) { item in HomeRow(title:item.name, detail:item.kindLabel) { actions.document(item.id) } }
        }
    }
}

private struct AgentTile: View {
    @ObservedObject var agent: AgentModel
    let actions: HomeActions
    var body: some View {
        let kid = agent.kidMode
        HomeTile(section:.agent, title:kid ? "Ask" : nil, meta:agent.threads.isEmpty ? "" : agent.threads.count == 1 ? "1 conversation" : "\(agent.threads.count) conversations", open:{ actions.open(.agent) }) {
            if agent.threads.isEmpty { HomeEmpty(text:kid ? "Ask about anything you wonder about." : "Ask about your notes, journal, finances and documents.") }
            ForEach(agent.threads.prefix(4)) { thread in HomeRow(title:thread.title) { actions.thread(thread.id) } }
        }
    }
}

private struct MoneyTile: View {
    @ObservedObject var money: MoneyModel
    let actions: HomeActions
    var body: some View {
        HomeTile(section:.money, meta:money.goals.count == 1 ? "1 goal" : "\(money.goals.count) goals", open:{ actions.open(.money) }) {
            if money.goals.isEmpty { HomeEmpty(text:"Add something to save for.") }
            ForEach(money.goals.prefix(4)) { goal in
                HomeRow(title:goal.name, detail:"\(goal.saved.formatted(.currency(code:"USD"))) of \(goal.target.formatted(.currency(code:"USD")))", tint:goal.done ? .green : .secondary) { actions.open(.money) }
            }
        }
    }
}

/// Focus on Home: the running timer, or today's total and the latest sessions.
private struct FocusTile: View {
    @ObservedObject var focus: FocusModel
    let actions: HomeActions
    var body: some View {
        let today = focus.today
        HomeTile(section:.focus, meta:today.isEmpty ? "" : "\(FocusStats.duration(FocusStats.total(today))) today", open:actions.focus) {
            if focus.phase != .idle {
                TimelineView(.periodic(from:.now, by:1)) { context in
                    HStack(spacing:12) {
                        FocusRing(progress:focus.progress(at:context.date), tint:focus.phase == .rest ? .restTint : .focusTint, lineWidth:4).frame(width:34, height:34)
                        VStack(alignment:.leading, spacing:1) {
                            Text(FocusStats.clock(focus.remaining(at:context.date))).font(.title2.weight(.medium)).monospacedDigit()
                            Text(focus.phase == .rest ? "Break" : focus.paused ? "Paused · \(focus.task)" : focus.task).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    .padding(.vertical, 4)
                }
            } else if focus.sessions.isEmpty {
                HomeEmpty(text:"Name a task and start a focus session.")
            }
            ForEach(focus.sessions.prefix(focus.phase == .idle ? 4 : 2)) { session in
                HomeRow(title:session.task, detail:FocusStats.duration(session.focused)) { actions.focus() }
            }
        }
    }
}

/// Home's search: notes, journal entries, links and documents that match,
/// each opening where it lives.
private struct HomeSearchResults: View {
    @ObservedObject var model: NotebookModel
    let query: String
    let sections: [MacSection]
    let actions: HomeActions
    private func has(_ text: String) -> Bool { text.localizedCaseInsensitiveContains(query) }
    var body: some View {
        let notes = sections.contains(.notes) ? model.notes.filter { has($0.title) || has($0.preview) || $0.tags.contains(where:has) } : []
        let entries = sections.contains(.journal) ? model.journal.filter { has($0.preview) || $0.tags.contains(where:has) } : []
        let links = sections.contains(.links) ? model.links.links.filter { has($0.title) || has($0.site) || has($0.note) || $0.tags.contains(where:has) } : []
        let documents = sections.contains(.documents) ? model.documents.documents.filter { has($0.name) || has($0.notes) || has($0.text) || $0.tags.contains(where:has) } : []
        if notes.isEmpty && entries.isEmpty && links.isEmpty && documents.isEmpty {
            ContentUnavailableView.search(text:query).frame(maxWidth:.infinity).padding(.top, 80)
        } else {
            VStack(alignment:.leading, spacing:22) {
                group(.notes, notes.count) { ForEach(notes.prefix(12)) { note in HomeRow(title:note.displayTitle, detail:notebookDate(note.modified).map(NoteRow.shortDate) ?? "") { actions.note(note.id) } } }
                group(.journal, entries.count) { ForEach(entries.prefix(12)) { entry in HomeRow(title:entry.preview.isEmpty ? "No text" : entry.preview, detail:entry.entryDate?.formatted(date:.abbreviated, time:.omitted) ?? "") { actions.entry(entry.id) } } }
                group(.links, links.count) { ForEach(links.prefix(12)) { link in HomeRow(title:link.title, detail:link.site) { actions.open(.links) } } }
                group(.documents, documents.count) { ForEach(documents.prefix(12)) { item in HomeRow(title:item.name, detail:item.kindLabel) { actions.document(item.id) } } }
            }
        }
    }
    @ViewBuilder private func group<Rows: View>(_ section: MacSection, _ count: Int, @ViewBuilder rows: () -> Rows) -> some View {
        if count > 0 {
            VStack(alignment:.leading, spacing:6) {
                HStack(spacing:6) {
                    Image(systemName:section.icon).foregroundStyle(section.tint)
                    Text(section.title).font(.headline)
                    Text(count > 12 ? "12 of \(count)" : "\(count)").font(.caption).foregroundStyle(.secondary)
                }
                VStack(alignment:.leading, spacing:0) { rows() }.card(padding:12)
            }
        }
    }
}
