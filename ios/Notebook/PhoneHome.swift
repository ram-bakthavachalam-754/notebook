import SwiftUI
import Charts
import NotebookCore

/// Where something on Home leads, pushed onto Home's own stack: an app that
/// isn't in the tab bar, a note or entry, a document or a story.
enum HomeRoute: Hashable {
    case section(String)
    case item(kind: String, NotebookItem)
    case document(String)
    case story(String)
    /// The app this leads into, so a locked app stays locked when reached from Home.
    var app: String {
        switch self {
        case .section(let id): id
        case .item(let kind, _): kind
        case .document: "documents"
        case .story: "news"
        }
    }
}

/// The tab Notebook opens on: a greeting, a question for the agent, a tile
/// for each app with what's newest in it, and a search across the notebook.
/// A tile's heading opens its app; a row opens that item.
struct PhoneHome: View {
    @ObservedObject var model: NotebookModel
    @ObservedObject var finance: FinanceModel
    let apps: [NotebookTab]
    let open: (String) -> Void
    let push: (HomeRoute) -> Void
    @Binding var settings: Bool
    @State private var query = ""
    @State private var question = ""
    @Environment(\.horizontalSizeClass) private var sizeClass
    private var kid: Bool { model.agent.kidMode }
    private var columns: [GridItem] { sizeClass == .regular ? [GridItem(.adaptive(minimum:300), spacing:14, alignment:.top)] : [GridItem(.flexible())] }
    var body: some View {
        ScrollView {
            VStack(alignment:.leading, spacing:0) {
                let q = query.trimmingCharacters(in:.whitespaces)
                if q.isEmpty { tiles } else { PhoneHomeSearch(model:model, query:q, apps:apps, open:open, push:push) }
            }
            .padding(.horizontal, NotebookStyle.pagePadding).padding(.bottom, 28)
            .frame(maxWidth:.infinity, alignment:.leading)
        }
        .background(Color.pageBackground)
        .searchable(text:$query, prompt:"Search Notebook")
        .navigationTitle("Home")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement:.topBarLeading) { Button { settings = true } label: { Image(systemName:"gearshape") }.accessibilityLabel("Settings and sync") } }
        .refreshable { await model.sync() }
    }
    @ViewBuilder private var tiles: some View {
        Text(Self.greeting()).font(NotebookStyle.titleFont).padding(.top, 6)
        Text(Date().formatted(.dateTime.weekday(.wide).month(.wide).day())).font(.title3).foregroundStyle(.secondary).padding(.top, 2)
        if apps.contains(where:{ $0.id == "agent" }) && !kid && model.canOpen("agent") { askBox.padding(.top, 18) }
        LazyVGrid(columns:columns, alignment:.leading, spacing:14) {
            ForEach(apps) { app in tile(app) }
        }
        .padding(.top, 18)
    }
    @ViewBuilder private func tile(_ app: NotebookTab) -> some View {
        if model.isLocked(app.id) {
            PhoneTile(app:app, open:open) {
                Label("Locked", systemImage:"lock.fill").font(.callout).foregroundStyle(.secondary).padding(.vertical, 4)
            }
        } else { unlockedTile(app) }
    }
    @ViewBuilder private func unlockedTile(_ app: NotebookTab) -> some View {
        switch app.id {
        case "notes": PhoneNotesTile(model:model, app:app, open:open, push:push)
        case "journal": PhoneJournalTile(model:model, app:app, open:open, push:push)
        case "finance": PhoneFinanceTile(finance:finance, app:app, open:open)
        case "news": PhoneNewsTile(news:model.news, app:app, open:open, push:push)
        case "links": PhoneLinksTile(links:model.links, app:app, open:open)
        case "documents": PhoneDocumentsTile(documents:model.documents, app:app, open:open, push:push)
        case "agent": PhoneAgentTile(agent:model.agent, app:app, open:open)
        case "money": PhoneMoneyTile(money:model.money, app:app, open:open)
        case "focus": PhoneFocusTile(focus:model.focus, app:app, open:open)
        default: EmptyView()
        }
    }
    /// A question asked here starts a new conversation. It can read the
    /// notebook but not change it; edits are allowed from the Agent tab.
    private var askBox: some View {
        HStack(spacing:10) {
            Image(systemName:"sparkles").foregroundStyle(.purple)
            TextField("Ask about your notebook…", text:$question).submitLabel(.send).onSubmit(ask)
            Button(action:ask) { Image(systemName:"arrow.up.circle.fill").font(.title2) }
                .buttonStyle(.plain).foregroundStyle(question.trimmingCharacters(in:.whitespaces).isEmpty ? Color.secondary : Color.accentColor)
                .accessibilityLabel("Ask")
        }
        .padding(.horizontal, 14).padding(.vertical, 11)
        .background(Color.homeTile, in:RoundedRectangle(cornerRadius:NotebookStyle.cardRadius, style:.continuous))
    }
    private func ask() {
        let text = question.trimmingCharacters(in:.whitespacesAndNewlines)
        let agent = model.agent
        // Without a model connected, the Agent tab says how to connect one.
        guard !text.isEmpty, !agent.busy, agent.hasKey || agent.config["provider"] == "compatible" else { open("agent"); return }
        question = ""; agent.newChat(); agent.send(text, allowWrites:false); open("agent")
    }
    static func greeting(_ date: Date = Date()) -> String {
        switch Calendar.current.component(.hour, from:date) {
        case 5..<12: "Good morning"
        case 12..<17: "Good afternoon"
        default: "Good evening"
        }
    }
}

/// A Home tile: the app's icon and name (a button that opens it), a short
/// line at the trailing edge, and the app's newest content below.
struct PhoneTile<Content: View>: View {
    let app: NotebookTab
    var meta: String = ""
    let open: (String) -> Void
    @ViewBuilder var content: () -> Content
    var body: some View {
        VStack(alignment:.leading, spacing:8) {
            Button { open(app.id) } label: {
                HStack(spacing:8) {
                    Image(systemName:app.icon).font(.system(size:13, weight:.semibold)).foregroundStyle(.white)
                        .frame(width:26, height:26).background(app.tint.gradient, in:RoundedRectangle(cornerRadius:NotebookStyle.controlRadius, style:.continuous))
                    Text(app.title).font(.headline).foregroundStyle(.primary)
                    Spacer(minLength:8)
                    Text(meta).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    Image(systemName:"chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityLabel(app.title).accessibilityHint(meta)
            content()
        }
        .padding(14)
        .frame(maxWidth:.infinity, alignment:.topLeading)
        .background(Color.homeTile, in:RoundedRectangle(cornerRadius:NotebookStyle.cardRadius, style:.continuous))
    }
}

/// One line in a tile: a title, a quiet detail at the trailing edge.
struct PhoneRow: View {
    let title: String
    var detail: String = ""
    var tint: Color = .secondary
    let action: () -> Void
    var body: some View {
        Button(action:action) {
            HStack(spacing:8) {
                Text(title).lineLimit(1).truncationMode(.tail).foregroundStyle(.primary)
                Spacer(minLength:8)
                if !detail.isEmpty { Text(detail).font(.caption).foregroundStyle(tint).lineLimit(1).layoutPriority(1) }
            }
            .padding(.vertical, 6).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// What a tile says when its app is empty.
private struct PhoneEmpty: View {
    let text: String
    var body: some View { Text(text).font(.callout).foregroundStyle(.secondary).padding(.vertical, 4) }
}

private struct PhoneNotesTile: View {
    @ObservedObject var model: NotebookModel
    let app: NotebookTab
    let open: (String) -> Void
    let push: (HomeRoute) -> Void
    var body: some View {
        PhoneTile(app:app, meta:model.notes.count == 1 ? "1 note" : "\(model.notes.count) notes", open:open) {
            if model.notes.isEmpty { PhoneEmpty(text:model.loaded ? "No notes yet." : "Loading…") }
            ForEach(model.notes.prefix(4)) { note in
                PhoneRow(title:note.displayTitle, detail:notebookDate(note.modified).map(shortNoteDate) ?? "") { push(.item(kind:"notes", note)) }
            }
        }
    }
}

private struct PhoneJournalTile: View {
    @ObservedObject var model: NotebookModel
    let app: NotebookTab
    let open: (String) -> Void
    let push: (HomeRoute) -> Void
    private var wroteToday: Bool { model.journal.contains { $0.entryDate.map(Calendar.current.isDateInToday) ?? false } }
    var body: some View {
        PhoneTile(app:app, meta:model.journal.count == 1 ? "1 entry" : "\(model.journal.count) entries", open:open) {
            if !wroteToday && model.loaded {
                Button { push(.item(kind:"journal", model.newItem(kind:"journal"))) } label: { Label("Write about today", systemImage:"square.and.pencil").padding(.vertical, 6) }
                    .buttonStyle(.plain).foregroundStyle(Color.accentColor)
            }
            ForEach(model.journal.prefix(wroteToday ? 4 : 3)) { entry in
                PhoneRow(title:(entry.entryDate.map { $0.formatted(.dateTime.weekday(.abbreviated).day()) + "  " } ?? "") + (entry.preview.isEmpty ? "No text" : entry.preview),
                         detail:entry.mood.label, tint:entry.mood.tint) { push(.item(kind:"journal", entry)) }
            }
        }
    }
}

private struct PhoneFinanceTile: View {
    @ObservedObject var finance: FinanceModel
    let app: NotebookTab
    let open: (String) -> Void
    var body: some View {
        let accounts = finance.rows("accounts").count, history = finance.valueHistory()
        PhoneTile(app:app, meta:accounts == 1 ? "1 account" : "\(accounts) accounts", open:open) {
            if accounts == 0 { PhoneEmpty(text:finance.loaded ? "Add an account to see your holdings here." : "Loading…") }
            else {
                HStack(alignment:.firstTextBaseline) {
                    Text(AmountPrivacy.amount(finance.total("totalValue") - finance.total("realEstateValue"))).font(.title.weight(.semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
                    Spacer()
                    HideAmountsButton().labelStyle(.iconOnly).foregroundStyle(.secondary)
                }
                if finance.fullyPriced {
                    let change = finance.total("totalDayChange")
                    Text("\(AmountPrivacy.shared.hidden ? "" : AmountPrivacy.signed(change) + " ")(\((finance.total("totalDayChangePercent") / 100).formatted(.percent.precision(.fractionLength(2))))) today")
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

private struct PhoneNewsTile: View {
    @ObservedObject var news: NewsModel
    let app: NotebookTab
    let open: (String) -> Void
    let push: (HomeRoute) -> Void
    var body: some View {
        let stories = news.latest
        PhoneTile(app:app, meta:news.fetchedAt.map { "Updated " + $0.formatted(date:.omitted, time:.shortened) } ?? "", open:open) {
            if stories.isEmpty { PhoneEmpty(text:news.topics.isEmpty && news.loaded ? "Follow a few topics to see headlines here." : news.loading || !news.loaded ? "Getting headlines…" : "No headlines right now.") }
            ForEach(stories.prefix(4)) { story in PhoneRow(title:story.title, detail:story.byline) { push(.story(story.url)) } }
        }
        .task { news.reload(); await news.refresh() }
    }
}

private struct PhoneLinksTile: View {
    @ObservedObject var links: LinksModel
    let app: NotebookTab
    let open: (String) -> Void
    var body: some View {
        PhoneTile(app:app, meta:links.links.count == 1 ? "1 link" : "\(links.links.count) links", open:open) {
            if links.links.isEmpty { PhoneEmpty(text:"Share a link to Notebook to save it.") }
            ForEach(links.links.prefix(4)) { link in
                PhoneRow(title:link.title, detail:link.site) { if let url = URL(string:link.url) { UIApplication.shared.open(url) } }
            }
        }
    }
}

private struct PhoneDocumentsTile: View {
    @ObservedObject var documents: DocumentsModel
    let app: NotebookTab
    let open: (String) -> Void
    let push: (HomeRoute) -> Void
    var body: some View {
        let items = documents.documents
        PhoneTile(app:app, meta:items.count == 1 ? "1 document" : "\(items.count) documents", open:open) {
            if items.isEmpty { PhoneEmpty(text:documents.loaded ? "Add files to search and ask about them." : "Loading…") }
            ForEach(items.prefix(4)) { item in PhoneRow(title:item.name, detail:item.kindLabel) { push(.document(item.id)) } }
        }
    }
}

private struct PhoneAgentTile: View {
    @ObservedObject var agent: AgentModel
    let app: NotebookTab
    let open: (String) -> Void
    var body: some View {
        let kid = agent.kidMode
        PhoneTile(app:app, meta:agent.threads.isEmpty ? "" : agent.threads.count == 1 ? "1 conversation" : "\(agent.threads.count) conversations", open:open) {
            if agent.threads.isEmpty { PhoneEmpty(text:kid ? "Ask about anything you wonder about." : "Ask about your notes, journal, finances and documents.") }
            ForEach(agent.threads.prefix(4)) { thread in PhoneRow(title:thread.title) { agent.select(thread.id); open(app.id) } }
        }
    }
}

private struct PhoneMoneyTile: View {
    @ObservedObject var money: MoneyModel
    let app: NotebookTab
    let open: (String) -> Void
    var body: some View {
        PhoneTile(app:app, meta:money.goals.count == 1 ? "1 goal" : "\(money.goals.count) goals", open:open) {
            if money.goals.isEmpty { PhoneEmpty(text:"Add something to save for.") }
            ForEach(money.goals.prefix(4)) { goal in
                PhoneRow(title:goal.name, detail:"\(KidApps.money(goal.saved)) of \(KidApps.money(goal.target))", tint:goal.done ? .green : .secondary) { open(app.id) }
            }
        }
    }
}

/// Home's search: notes, journal entries, links and documents that match,
/// each opening where it lives.
private struct PhoneHomeSearch: View {
    @ObservedObject var model: NotebookModel
    let query: String
    let apps: [NotebookTab]
    let open: (String) -> Void
    let push: (HomeRoute) -> Void
    private func has(_ text: String) -> Bool { text.localizedCaseInsensitiveContains(query) }
    private func shows(_ id: String) -> Bool { apps.contains { $0.id == id } && model.canOpen(id) }
    var body: some View {
        let notes = shows("notes") ? model.notes.filter { has($0.title) || has($0.preview) || $0.tags.contains(where:has) } : []
        let entries = shows("journal") ? model.journal.filter { has($0.preview) || $0.tags.contains(where:has) } : []
        let links = shows("links") ? model.links.links.filter { has($0.title) || has($0.site) || has($0.note) || $0.tags.contains(where:has) } : []
        let documents = shows("documents") ? model.documents.documents.filter { has($0.name) || has($0.notes) || has($0.text) || $0.tags.contains(where:has) } : []
        if notes.isEmpty && entries.isEmpty && links.isEmpty && documents.isEmpty {
            ContentUnavailableView.search(text:query).frame(maxWidth:.infinity).padding(.top, 60)
        } else {
            VStack(alignment:.leading, spacing:20) {
                group("notes", notes.count) { ForEach(notes.prefix(12)) { note in PhoneRow(title:note.displayTitle, detail:notebookDate(note.modified).map(shortNoteDate) ?? "") { push(.item(kind:"notes", note)) } } }
                group("journal", entries.count) { ForEach(entries.prefix(12)) { entry in PhoneRow(title:entry.preview.isEmpty ? "No text" : entry.preview, detail:entry.entryDate?.formatted(date:.abbreviated, time:.omitted) ?? "") { push(.item(kind:"journal", entry)) } } }
                group("links", links.count) { ForEach(links.prefix(12)) { link in PhoneRow(title:link.title, detail:link.site) { if let url = URL(string:link.url) { UIApplication.shared.open(url) } } } }
                group("documents", documents.count) { ForEach(documents.prefix(12)) { item in PhoneRow(title:item.name, detail:item.kindLabel) { push(.document(item.id)) } } }
            }
            .padding(.top, 12)
        }
    }
    @ViewBuilder private func group<Rows: View>(_ id: String, _ count: Int, @ViewBuilder rows: () -> Rows) -> some View {
        if count > 0, let app = apps.first(where:{ $0.id == id }) {
            VStack(alignment:.leading, spacing:6) {
                HStack(spacing:6) {
                    Image(systemName:app.icon).foregroundStyle(app.tint)
                    Text(app.title).font(.headline)
                    Text(count > 12 ? "12 of \(count)" : "\(count)").font(.caption).foregroundStyle(.secondary)
                }
                VStack(alignment:.leading, spacing:0) { rows() }.padding(.horizontal, 14).padding(.vertical, 6)
                    .background(Color.homeTile, in:RoundedRectangle(cornerRadius:NotebookStyle.cardRadius, style:.continuous))
            }
        }
    }
}
