import SwiftUI
import PhotosUI

/// One app in the tab bar, with its color on Home.
struct NotebookTab: Identifiable {
    let id: String; let title: String; let icon: String
    var tint: Color { ["notes":Color.orange, "journal":.pink, "finance":.green, "news":.red, "links":.blue, "documents":.indigo, "agent":.purple, "money":.green, "focus":.focusTint][id] ?? .accentColor }
}

private struct NotebookHostedKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    /// True when an app is pushed inside Home's stack rather than
    /// being a tab of its own.
    var notebookHosted: Bool { get { self[NotebookHostedKey.self] } set { self[NotebookHostedKey.self] = newValue } }
}
/// Each app is its own NavigationStack in its tab. Opened from Home the app
/// is pushed onto Home's stack instead: stacks don't nest (the system's More
/// tab showed what that does: the back button in a document left the app).
struct NotebookStack<Content: View>: View {
    @Environment(\.notebookHosted) private var hosted
    @ViewBuilder let content: Content
    var body: some View {
        if hosted { content } else { NavigationStack { content } }
    }
}

struct NotebookRoot: View {
    @ObservedObject var model: NotebookModel
    @Environment(\.scenePhase) var phase
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var settings = false
    @StateObject private var finance: FinanceModel
    @State private var homePath: [HomeRoute] = []
    init(model: NotebookModel) {
        self.model = model
        _finance = StateObject(wrappedValue:FinanceModel(store:model.store, shares:model.shareLibrary, authorized:{ [weak model] in model?.canOpen("finance") == true }))
    }
    /// The last hundred tab choices, most recent last. The bar is ordered by
    /// how often each app appears here, so it follows how the notebook is used.
    @AppStorage("notebook-tab-usage") private var usageLog = ""
    @State private var selection = ""
    @State private var ranking: [String] = []
    private static let testing = ProcessInfo.processInfo.arguments.contains("--ui-testing")
    /// How many apps fit in the iPhone tab bar after Home; the rest open from Home.
    private static let barSlots = 4
    /// A child's policy decides which apps appear; adults see everything.
    private func shows(_ app: String) -> Bool {
        guard model.agent.kidMode else { return true }
        let apps = model.agent.policy?["apps"] as? [String:[String:Any]] ?? [:]
        return apps[app]?["on"] as? Bool ?? (app == "agent")
    }
    /// The apps this person can open, in the order they're introduced.
    private var apps: [NotebookTab] {
        let kid = model.agent.kidMode
        var list: [NotebookTab] = []
        if shows("notes") { list.append(.init(id:"notes",title:"Notes",icon:"note.text")) }
        if shows("journal") { list.append(.init(id:"journal",title:"Journal",icon:"book.closed")) }
        if shows("focus") { list.append(.init(id:"focus",title:"Focus",icon:"timer")) }
        if !kid { list.append(.init(id:"finance",title:"Finance",icon:"chart.line.uptrend.xyaxis")) }
        if !kid { list.append(.init(id:"news",title:"News",icon:"newspaper")) }
        if shows("links") { list.append(.init(id:"links",title:"Links",icon:"link")) }
        if !kid || shows("agent") { list.append(.init(id:"agent",title:kid ? "Ask" : "Agent",icon:"sparkles")) }
        if shows("documents") { list.append(.init(id:"documents",title:"Documents",icon:"doc.text")) }
        if kid && shows("money") { list.append(.init(id:"money",title:"Money",icon:"dollarsign.circle")) }
        return list
    }
    /// The apps by use, most used first; apps never chosen keep their
    /// introduction order after the rest.
    private var ordered: [NotebookTab] {
        let apps = apps
        return ranking.compactMap { id in apps.first { $0.id == id } } + apps.filter { !ranking.contains($0.id) }
    }
    private var bar: [NotebookTab] { sizeClass == .regular ? ordered : Array(ordered.prefix(Self.barSlots)) }
    private var usage: [String] {
        if Self.testing, let seeded = ProcessInfo.processInfo.environment["NOTEBOOK_TEST_TAB_USAGE"] { return seeded.split(separator:",").map(String.init) }
        return Self.testing ? [] : usageLog.split(separator:",").map(String.init)
    }
    private func rank() -> [String] {
        var counts: [String:Int] = [:]
        for id in usage { counts[id, default:0] += 1 }
        return apps.enumerated().sorted { a, b in
            let (ca, cb) = (counts[a.element.id] ?? 0, counts[b.element.id] ?? 0)
            return ca != cb ? ca > cb : a.offset < b.offset
        }.map(\.element.id)
    }
    /// Reorders the bar from the usage so far. Done while the app is out of
    /// sight, so tabs never move under a finger, and skipped when it would
    /// take the app in use out of the bar.
    private func reorder() {
        let next = rank()
        let visible = sizeClass == .regular ? next : Array(next.prefix(Self.barSlots))
        guard selection.isEmpty || selection == "home" || visible.contains(selection) else { return }
        ranking = next
    }
    private func used(_ id: String) {
        guard !Self.testing else { return }
        usageLog = (usage + [id]).suffix(100).joined(separator:",")
    }
    private func label(_ app: NotebookTab) -> some View { Label(app.title,systemImage:app.icon) }
    /// An app, or what stands in for it while it's locked.
    @ViewBuilder private func content(_ id: String) -> some View {
        if model.isLocked(id), let app = apps.first(where:{ $0.id == id }) {
            NotebookStack { AppLockedView(model:model, title:app.title, icon:app.icon, tint:app.tint).navigationTitle(app.title) }
        } else { unlockedContent(id) }
    }
    @ViewBuilder private func unlockedContent(_ id: String) -> some View {
        switch id {
        case "notes": NotebookList(model:model,kind:"notes",settings:$settings)
        case "journal": NotebookList(model:model,kind:"journal",settings:$settings)
        case "finance": NotebookFinance(notebook:model, model:finance)
        case "news": NotebookNews(notebook:model)
        case "links": NotebookLinks(notebook:model)
        case "agent": if model.agent.kidMode { NotebookStack { KidAsk(agent:model.agent,documents:model.documents) } } else { NotebookAgent(notebook:model) }
        case "documents": NotebookDocuments(notebook:model)
        case "focus": NotebookFocus(notebook:model)
        case "money": NotebookStack { KidMoney(money:model.money,allowance:KidApps.allowance(model.agent.policy)) }
        default: EmptyView()
        }
    }
    private var home: some View {
        NavigationStack(path:$homePath) {
            PhoneHome(model:model, finance:finance, apps:ordered, open:open, push:{ homePath.append($0) }, settings:$settings)
                .navigationDestination(for:HomeRoute.self) { route in destination(route) }
        }
    }
    /// An app from Home: its tab when it has one, otherwise pushed onto Home.
    private func open(_ id: String) {
        if bar.contains(where:{ $0.id == id }) { selection = id }
        else { homePath.append(.section(id)) }
    }
    @ViewBuilder private func destination(_ route: HomeRoute) -> some View {
        if model.isLocked(route.app) { content(route.app).environment(\.notebookHosted,true) } else { unlockedDestination(route) }
    }
    @ViewBuilder private func unlockedDestination(_ route: HomeRoute) -> some View {
        switch route {
        case .section(let id): content(id).environment(\.notebookHosted,true)
        case .item(let kind, let item): NotebookEditor(model:model, kind:kind, item:(kind == "notes" ? model.notes : model.journal).first { $0.id == item.id } ?? item)
        case .document(let id):
            if let item = model.documents.documents.first(where:{ $0.id == id }) { DocumentDetail(model:model.documents, item:item) }
        case .story(let url):
            if let story = model.news.latest.first(where:{ $0.url == url }) ?? model.news.saved.first(where:{ $0.url == url }) { NewsReader(news:model.news, agent:model.agent, story:story) }
        }
    }
    var body: some View {
        ZStack {
            TabView(selection:$selection) {
                home.tabItem { Label("Home",systemImage:"house") }.tag("home")
                ForEach(bar) { app in content(app.id).tabItem { label(app) }.tag(app.id) }
            }
            .sheet(isPresented:$settings) { NotebookSettings(model:model) }
            if !model.appOpen || (phase != .active && model.lockEnabled) {
                Color.pageBackground.ignoresSafeArea()
                VStack(spacing:22) {
                    Image(systemName:"lock.shield").font(.system(size:46,weight:.light)).foregroundStyle(.secondary)
                    Text("A little privacy.").font(.largeTitle.weight(.bold))
                    Text("Your notes, journal, and finances, just for you.").foregroundStyle(.secondary)
                    Button("Unlock Notebook") { Task { await model.unlock() } }.buttonStyle(.borderedProminent).tint(.notebookBlue)
                }.padding(30)
            }
        }
        .onAppear { if ranking.isEmpty { reorder(); selection = "home" } }
        #if DEBUG
        // Screenshots: --seed-demo fills the empty test library, --tab <id> opens a tab,
        // --hide-amounts turns Hide Amounts on.
        .onAppear {
            let args = ProcessInfo.processInfo.arguments
            if args.contains("--seed-demo"), args.contains("--ui-testing") { DemoSeed.seed(model:model, finance:finance) }
            if let i = args.firstIndex(of:"--tab"), i + 1 < args.count { selection = args[i + 1] }
            if args.contains("--hide-amounts") { AmountPrivacy.shared.hidden = true }
            // --open-note / --open-entry <id>: open it on Home's stack once the notebook loads.
            for (flag, kind) in [("--open-note", "notes"), ("--open-entry", "journal")] {
                if let i = args.firstIndex(of:flag), i + 1 < args.count {
                    let id = args[i + 1]
                    Task { while !model.loaded { try? await Task.sleep(for:.milliseconds(100)) }; if let item = (kind == "notes" ? model.notes : model.journal).first(where:{ $0.id == id }) { homePath = [.item(kind:kind, item)] } }
                }
            }
        }
        #endif
        .onChange(of:selection) { previous, id in if !previous.isEmpty && id != "home" { used(id) } }
        .onChange(of:homePath) { old, path in if path.count > old.count, case .section(let id) = path.last { used(id) } }
        .task { model.startPolling(); await model.links.importInbox() }
        .onChange(of:model.unlocked) { _, unlocked in if unlocked { Task { await model.links.importInbox() } } }
        .onChange(of:phase) { _, phase in
            if phase == .active { model.startPolling(); Task { await model.links.importInbox() } }
            else if phase == .background { settings = false; model.background(); reorder() }
        }
        .alert("Notebook",isPresented:Binding(get:{ model.error != nil },set:{ if !$0 { model.error = nil } })) { Button("OK") { model.error = nil } } message: { Text(model.error ?? "") }
        .alert("Shared with you",isPresented:Binding(get:{ model.appOpen && !model.sharing.notices.isEmpty },set:{ if !$0 { model.sharing.dismissNotices() } })) { Button("OK") { model.sharing.dismissNotices() } } message: { Text(model.sharing.notices.joined(separator:"\n")) }
        .onChange(of:model.unlocked) { _, _ in NotebookSceneDelegate.attach(model) }
        .onAppear { NotebookSceneDelegate.attach(model) }
    }
}
struct NotebookList: View {
    @ObservedObject var model: NotebookModel
    let kind: String
    @Binding var settings: Bool
    @State private var query = ""
    @State private var selected: NotebookItem?
    @State private var deleting: NotebookItem?
    /// Only notes with this tag are listed, when set.
    @State private var tag: String?
    private var all: [NotebookItem] { kind == "notes" ? model.notes : model.journal }
    var items: [NotebookItem] {
        let tagged = tag.map { tag in all.filter { $0.tags.contains(tag) } } ?? all
        let matching = tagged.filter { query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) || $0.preview.localizedCaseInsensitiveContains(query) || $0.tags.contains { $0.localizedCaseInsensitiveContains(query) } }
        // Pinned notes stay on top, as on the Mac.
        return kind == "notes" ? matching.filter(\.pinned) + matching.filter { !$0.pinned } : matching
    }
    /// A new note made while a tag is chosen starts with that tag, so it stays in the list.
    private func newItem(_ template: NoteTemplate? = nil) -> NotebookItem {
        var item = model.newItem(kind:kind, template:template)
        if kind == "notes", let tag { item.raw["tags"] = [tag] }
        return item
    }
    var body: some View {
        let counts = kind == "notes" ? tagCounts(all.map(\.tags)) : []
        NotebookStack {
            List {
                // The tag bar scrolls with the list, like News' topics.
                if model.loaded && !counts.isEmpty {
                    TagFilterBar(counts:counts, selection:$tag, framed:false).listRowInsets(EdgeInsets()).listRowSeparator(.hidden)
                }
                if !model.loaded {
                    EmptyView()
                } else if items.isEmpty, let tag, query.isEmpty {
                    ContentUnavailableView("No notes tagged “\(tag)”", systemImage:"number").listRowBackground(Color.clear).listRowSeparator(.hidden)
                } else if items.isEmpty {
                    ContentUnavailableView {
                        Label(query.isEmpty ? (kind == "notes" ? "A place for your thoughts." : "Make a little room for today.") : "No matches",systemImage:kind == "notes" ? "note.text" : "book")
                    } description: {
                        Text(query.isEmpty ? "Start writing here, or connect your Mac to bring your notebook along." : "Try another word or phrase.")
                    } actions: {
                        if query.isEmpty { Button("Start writing") { selected = newItem() }; if !model.connected { Button("Connect your Mac") { settings = true } } }
                    }.listRowBackground(Color.clear).listRowSeparator(.hidden)
                } else {
                    Section {
                        ForEach(items.filter { !$0.sharedWithMe }) { item in
                            Button { selected = item } label: {
                                VStack(alignment:.leading,spacing:4) {
                                    HStack(spacing:6) {
                                        Text(kind == "notes" ? item.displayTitle : dateLabel(item)).font(.headline).foregroundStyle(.primary).lineLimit(1)
                                        Spacer()
                                        if kind == "journal" { Label(item.mood.label, systemImage:item.mood.symbol).font(.caption).foregroundStyle(item.mood.tint) }
                                        if item.conflict || item.versions > 1 { Image(systemName:"doc.on.doc").foregroundStyle(.orange).accessibilityLabel("Conflicting versions preserved") }
                                        if item.raw["pinned"] as? Bool == true { Image(systemName:"pin.fill").font(.caption).foregroundStyle(.secondary) }
                                        if item.share != nil { Image(systemName:"person.2.fill").font(.caption).foregroundStyle(.secondary).accessibilityLabel("Shared") }
                                    }
                                    (Text(kind == "notes" ? notebookDate(item.modified).map { shortNoteDate($0) + "  " } ?? "" : "").foregroundStyle(.primary.opacity(0.75)) + Text(item.preview.isEmpty ? "No additional text" : item.preview))
                                        .font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                                    if !item.tags.isEmpty { Text(item.tags.map { "#" + $0 }.joined(separator:"  ")).font(.caption).foregroundStyle(Color.accentColor).lineLimit(1) }
                                }.padding(.vertical,6).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .swipeActions { Button("Delete",role:.destructive) { deleting = item } }
                        }
                    } header: { Text((tag.map { "#\($0) · " } ?? "") + "\(items.count) \(kind == "notes" ? (items.count == 1 ? "note" : "notes") : (items.count == 1 ? "entry" : "entries"))").textCase(nil) }
                    let shared = items.filter(\.sharedWithMe)
                    if !shared.isEmpty {
                        Section("Shared with you") {
                            ForEach(shared) { item in
                                Button { selected = item } label: {
                                    VStack(alignment:.leading,spacing:5) {
                                        Text(item.title.isEmpty ? "Untitled" : item.title).font(.headline).foregroundStyle(.primary)
                                        Text(item.preview.isEmpty ? "No additional text" : item.preview).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                                        if let info = model.sharing.share(item.share) { Text(shareLine(info)).font(.caption).foregroundStyle(Color.accentColor) }
                                    }.padding(.vertical,7).contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .swipeActions { Button("Leave",role:.destructive) { deleting = item } }
                            }
                        }
                    }
                }
            }
            .listStyle(.plain)
            .overlay { if !model.loaded { PlaceholderRows() } }
            // A tag no note uses any more stops filtering the list.
            .onChange(of:counts.map(\.tag)) { _, tags in if let tag, !tags.contains(tag) { self.tag = nil } }
            .searchable(text:$query,prompt:kind == "notes" ? "Search notes" : "Search journal")
            .navigationTitle(kind == "notes" ? "Notes" : "Journal")
            .toolbar {
                ToolbarItem(placement:.topBarLeading) { Button { settings = true } label: { Image(systemName:"gearshape") }.accessibilityLabel("Settings and sync") }
                ToolbarItem(placement:.topBarTrailing) {
                    if kind == "notes" && KidApps.templates(model.agent.policy) {
                        Menu {
                            Button("Blank Note") { selected = newItem() }
                            ForEach(NoteTemplate.all) { template in
                                Button { selected = newItem(template) } label: { Label(template.name, systemImage:template.icon) }
                            }
                        } label: { Image(systemName:"square.and.pencil") } primaryAction: { selected = newItem() }
                        .accessibilityLabel("New note")
                    } else {
                        Button { selected = newItem() } label: { Image(systemName:"square.and.pencil") }.accessibilityLabel("New \(kind == "notes" ? "note" : "journal entry")")
                    }
                }
                ToolbarItem(placement:.bottomBar) { Text(model.syncing ? "Syncing…" : (model.connected ? model.syncMessage : "Saved on this device")).font(.caption2).foregroundStyle(.secondary).lineLimit(1) }
            }
            .refreshable { await model.sync() }
            .navigationDestination(item:$selected) { item in NotebookEditor(model:model,kind:kind,item:item) { tag = $0; selected = nil } }
            .confirmationDialog(deleting?.sharedWithMe == true ? "Leave this shared note?" : "Delete this \(kind == "notes" ? "note" : "entry")?",isPresented:Binding(get:{ deleting != nil },set:{ if !$0 { deleting = nil } }),titleVisibility:.visible) {
                Button(deleting?.sharedWithMe == true ? "Leave" : "Delete",role:.destructive) { if let deleting { model.delete(deleting,kind:kind) }; deleting = nil }
            } message: {
                if deleting?.sharedWithMe == true { Text("It's removed from your notebook. The owner keeps it.") }
                else if deleting?.share != nil { Text("It's shared, so this deletes it for everyone on it.") }
            }
        }
    }
    /// A journal day as the Mac shows it: Wednesday, December 2.
    func dateLabel(_ item: NotebookItem) -> String {
        item.entryDate?.formatted(.dateTime.weekday(.wide).month(.wide).day()) ?? String(item.date.prefix(10))
    }
}
extension NotebookItem: Hashable {
    static func == (lhs: Self,rhs: Self) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}
struct NotebookEditor: View {
    @ObservedObject var model: NotebookModel
    let kind: String
    @StateObject private var draft: NotebookDraft
    private var item: NotebookItem { draft.item }
    @State private var media: [String:String] = [:]
    @Environment(\.scenePhase) private var phase
    /// Tapping a tag on the page shows that tag's notes, when set.
    private let onTag: ((String) -> Void)?
    init(model: NotebookModel, kind: String, item: NotebookItem, onTag: ((String) -> Void)? = nil) {
        self.model=model; self.kind=kind; self.onTag=onTag
        _draft=StateObject(wrappedValue:NotebookDraft(item:item,kind:kind,store:model.store(for:item)))
        // Start from the item's own tags so leaving early can never save them as empty.
        _tags=State(initialValue:item.tags.joined(separator:", "))
    }
    @State private var sharingSheet = false
    @State private var teleprompter = false
    @State private var photo: PhotosPickerItem?
    @State private var editorCommand: NoteEditorCommand?
    @State private var tags: String
    @State private var choosingDate = false
    @State private var resolved = false
    @State private var resolveConfirmation = false

    var body: some View {
        VStack(spacing:0) {
            if (item.conflict || item.versions > 1) && !resolved {
                HStack { Text("Another version was kept so no writing is lost.").font(.caption); Spacer(); Button("Keep this version") { resolveConfirmation = true }.font(.caption).bold() }.padding().background(.orange.opacity(0.12))
            }
            if let info = model.sharing.share(item.share) {
                Label(shareLine(info), systemImage:"person.2").font(.caption).foregroundStyle(.secondary).frame(maxWidth:.infinity, alignment:.leading).padding(.horizontal,22).padding(.top,10)
            }
            if kind == "notes" {
                if let date = notebookDate(item.modified) {
                    Text(date.formatted(.dateTime.month(.wide).day().year().hour().minute())).font(.caption).foregroundStyle(.tertiary).frame(maxWidth:.infinity).padding(.top, 10)
                }
                TextField("Untitled",text:Binding(get:{ item.raw["title"] as? String ?? "" },set:{ draft.change("title",$0) }), axis:.vertical)
                    .font(Self.titleFont).padding(.horizontal, NotebookStyle.pagePadding).padding(.top, 8).disabled(item.readOnly)
            } else {
                // The day once, with a calendar button to change it, as on the Mac.
                HStack(alignment:.bottom) {
                    VStack(alignment:.leading, spacing:2) {
                        Text(item.entryDate?.formatted(.dateTime.weekday(.wide)) ?? "").font(.callout.weight(.medium)).foregroundStyle(item.mood.tint)
                        Text(item.entryDate?.formatted(.dateTime.month(.wide).day().year()) ?? "Undated").font(Self.titleFont)
                    }
                    Spacer()
                    Button { choosingDate = true } label: { Image(systemName:"calendar") }.accessibilityLabel("Change date")
                        .popover(isPresented:$choosingDate) {
                            DatePicker("Date", selection:Binding(get:{ item.entryDate ?? Date() }, set:{ draft.change("date", JournalDates.stored($0)) }), displayedComponents:.date)
                                .labelsHidden().datePickerStyle(.graphical).padding(12).presentationCompactAdaptation(.popover)
                        }
                    Menu {
                        Picker("Mood",selection:Binding(get:{ item.mood },set:{ draft.change("mood",$0.rawValue) })) {
                            ForEach(JournalMood.allCases) { Label($0.label, systemImage:$0.symbol).tag($0) }
                        }
                    } label: { Label(item.mood.label, systemImage:item.mood.symbol).font(.callout.weight(.medium)) }
                    .tint(item.mood.tint).accessibilityLabel("Mood, \(item.mood.label)")
                }
                .padding(.horizontal, NotebookStyle.pagePadding).padding(.top, 18).disabled(item.readOnly)
            }
            TagField(tags:$tags, suggestions:tagCounts((kind == "notes" ? model.notes : model.journal).map(\.tags)).map(\.tag), onOpen:onTag, onCommit:commitTags)
                .padding(.horizontal, NotebookStyle.pagePadding).padding(.top, 8).padding(.bottom, 4).disabled(item.readOnly)
            NoteEditor(html:item.content,media:media,command:$editorCommand,editable:!item.readOnly) { html in draft.change("content",html) }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if kind == "notes" {
                ToolbarItemGroup(placement:.topBarTrailing) {
                    Button { teleprompter = true } label: { Image(systemName:"play.rectangle") }.accessibilityLabel("Teleprompter")
                    if model.sharing.canShare("note") {
                        Button { sharingSheet = true } label: { Image(systemName:item.share == nil ? "person.crop.circle.badge.plus" : "person.2.fill") }
                            .accessibilityLabel("Share").disabled(item.raw["_syncHeads"] == nil)
                    }
                }
            }
            ToolbarItem(placement:.principal) { Text(item.readOnly ? "View only" : draft.status).font(.caption).foregroundStyle(draft.failed ? Color.red : Color.secondary).accessibilityIdentifier("editor-save-status") }
            if !item.readOnly { ToolbarItemGroup(placement:.bottomBar) {
                Button { editorCommand = .bold } label: { Image(systemName:"bold") }.accessibilityLabel("Bold")
                Button { editorCommand = .italic } label: { Image(systemName:"italic") }.accessibilityLabel("Italic")
                Button { editorCommand = .heading } label: { Image(systemName:"textformat.size") }.accessibilityLabel("Heading")
                Button { editorCommand = .bulletList } label: { Image(systemName:"list.bullet") }.accessibilityLabel("Bulleted list")
                Button { editorCommand = .numberedList } label: { Image(systemName:"list.number") }.accessibilityLabel("Numbered list")
                Spacer()
                PhotosPicker(selection:$photo,matching:.images) { Image(systemName:"photo") }.accessibilityLabel("Add photo")
            } }
        }
        .fullScreenCover(isPresented:$teleprompter) { TeleprompterScreen(script:TeleprompterScript(title:item.title, html:item.content)) }
        .sheet(isPresented:$sharingSheet) {
            ShareSheet(sharing:model.sharing, kind:"note", title:item.title.isEmpty ? "Untitled" : item.title, existing:item.share) { _ in
                await draft.flush()
                return await model.sharing.shareNote(draft.item)
            }
        }
        .onAppear { model.beginEditing() }
        .task { media = await model.media(for:item.content, in:item) }
        .onDisappear {
            commitTags()
            flushInBackground { model.endEditing() }
        }
        .onChange(of:phase) { _,phase in if phase != .active { commitTags(); flushInBackground() } }
        .onChange(of:photo) { _, value in
            Task {
                do {
                    // Saved as its own media record, like on the Mac; the note keeps a marker.
                    guard let value, let data = try await value.loadTransferable(type:Data.self) else { return }
                    let saved = try await model.addPhoto(data, for:item); media[saved.id] = saved.src; editorCommand = .insertMedia(id:saved.id, src:saved.src)
                    photo = nil
                } catch { model.error = error.localizedDescription }
            }
        }
        .confirmationDialog("Keep this version and replace the other versions?",isPresented:$resolveConfirmation,titleVisibility:.visible) {
            Button("Keep this version") { Task { await draft.resolve(); if !draft.failed { resolved=true } } }
        } message: { Text("Other versions stay in the revision history but disappear from the list.") }
    }
    /// What was written has a serif title, as on the Mac.
    static let titleFont = Font.system(.title, design:.serif).weight(.semibold)
    func commitTags() {
        let values = tags.split(separator:",").map { $0.trimmingCharacters(in:.whitespaces) }.filter { !$0.isEmpty }
        if values != (item.raw["tags"] as? [String] ?? []) { draft.change("tags",values) }
    }
    func flushInBackground(completion: @escaping @MainActor () -> Void = {}) {
        let task=UIApplication.shared.beginBackgroundTask(withName:"Save notebook draft")
        Task {
            await draft.flush(); completion()
            if task != .invalid { UIApplication.shared.endBackgroundTask(task) }
        }
    }
}
