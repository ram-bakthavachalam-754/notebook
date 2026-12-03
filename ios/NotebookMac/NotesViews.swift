import SwiftUI
import NotebookCore

extension NotebookItem {
    var pinned: Bool { raw["pinned"] as? Bool ?? false }
    var tags: [String] { raw["tags"] as? [String] ?? [] }
    var modified: String { raw["modifiedAt"] as? String ?? raw["createdAt"] as? String ?? "" }
    var displayTitle: String { title.trimmingCharacters(in:.whitespaces).isEmpty ? "Untitled" : title }
}

private let isoParser: ISO8601DateFormatter = { let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f }()
private let isoPlainParser = ISO8601DateFormatter()
func notebookDate(_ value: String) -> Date? { isoParser.date(from:value) ?? isoPlainParser.date(from:value) }

struct NotesList: View {
    @ObservedObject var model: NotebookModel
    @Binding var selection: String?
    @Binding var newNote: NotebookItem?
    /// Only notes with this tag are listed, when set.
    @Binding var tag: String?
    @State private var query = ""
    /// The notebook already lists notes newest first; pinned ones go on top.
    private func filtered() -> [NotebookItem] {
        let q = query.trimmingCharacters(in:.whitespaces)
        let tagged = tag.map { tag in model.notes.filter { $0.tags.contains(tag) } } ?? model.notes
        let matching = q.isEmpty ? tagged : tagged.filter { $0.title.localizedCaseInsensitiveContains(q) || $0.preview.localizedCaseInsensitiveContains(q) || $0.tags.contains { $0.localizedCaseInsensitiveContains(q) } }
        return matching.filter(\.pinned) + matching.filter { !$0.pinned }
    }
    private var subtitle: String {
        let count = tag == nil ? model.notes.count : filtered().count
        let line = count == 1 ? "1 note" : "\(count) notes"
        return tag.map { "#\($0) · \(line)" } ?? line
    }
    var body: some View {
        let notes = filtered()
        let counts = tagCounts(model.notes.map(\.tags))
        List(selection:$selection) {
            if let newNote, query.isEmpty, tag == nil || newNote.tags.contains(tag!), !model.notes.contains(where:{ $0.id == newNote.id }) { NoteRow(item:newNote, placeholder:"New note").tag(newNote.id) }
            let mine = notes.filter { !$0.sharedWithMe }, pinned = mine.filter(\.pinned)
            if pinned.isEmpty { ForEach(mine) { NoteRow(item:$0).tag($0.id) } }
            else {
                Section("Pinned") { ForEach(pinned) { NoteRow(item:$0).tag($0.id) } }
                Section("Notes") { ForEach(mine.filter { !$0.pinned }) { NoteRow(item:$0).tag($0.id) } }
            }
            let shared = notes.filter(\.sharedWithMe)
            if !shared.isEmpty { Section("Shared with You") { ForEach(shared) { NoteRow(item:$0).tag($0.id) } } }
        }
        .overlay { if !model.loaded { PlaceholderRows() } else if model.notes.isEmpty && newNote == nil { ContentUnavailableView("No notes yet", systemImage:"note.text", description:Text("Press ⌘N to write one.")) } else if notes.isEmpty && !query.isEmpty { ContentUnavailableView.search(text:query) } else if notes.isEmpty, let tag { ContentUnavailableView("No notes tagged “\(tag)”", systemImage:"number") } }
        .safeAreaInset(edge:.top, spacing:0) { if !counts.isEmpty { TagFilterBar(counts:counts, selection:$tag) } }
        // A tag no note uses any more stops filtering the list.
        .onChange(of:counts.map(\.tag)) { _, tags in if let tag, !tags.contains(tag) { self.tag = nil } }
        // Rows in sections otherwise stay one line tall.
        .environment(\.defaultMinListRowHeight, 64)
        .searchable(text:$query, prompt:"Search notes")
        .navigationTitle("Notes")
        .navigationSubtitle(subtitle)
        .navigationSplitViewColumnWidth(min:240, ideal:300)
        .toolbar {
            if KidApps.templates(model.agent.policy) {
                Menu {
                    Button("Blank Note") { NotificationCenter.default.post(name:.notebookNewNote, object:nil) }
                    Divider()
                    ForEach(NoteTemplate.all) { template in
                        Button { NotificationCenter.default.post(name:.notebookNewNote, object:template.name) } label: { Label("\(template.name): \(template.detail)", systemImage:template.icon) }
                    }
                } label: { Label("New Note", systemImage:"square.and.pencil") } primaryAction: { NotificationCenter.default.post(name:.notebookNewNote, object:nil) }
                .help("New note (⌘N), or start from a template")
            } else {
                Button { NotificationCenter.default.post(name:.notebookNewNote, object:nil) } label: { Label("New Note", systemImage:"square.and.pencil") }.help("New note (⌘N)")
            }
        }
    }
}

struct NoteRow: View {
    let item: NotebookItem
    var placeholder: String? = nil
    var body: some View {
        VStack(alignment:.leading, spacing:3) {
            HStack(spacing:5) {
                Text(placeholder ?? item.displayTitle).font(.system(.body, weight:.semibold)).lineLimit(1)
                if item.conflict || item.versions > 1 { Image(systemName:"square.on.square").font(.caption2).foregroundStyle(.orange).help("Another version was kept") }
                if item.share != nil { Image(systemName:"person.2.fill").font(.caption2).foregroundStyle(.secondary).help(item.sharedWithMe ? "Shared with you" : "Shared") }
            }
            (Text(notebookDate(item.modified).map { NoteRow.shortDate($0) + "  " } ?? "").foregroundStyle(.primary.opacity(0.75)) + Text(item.preview.isEmpty ? "No additional text" : item.preview))
                .font(.callout).foregroundStyle(.secondary).lineLimit(2, reservesSpace:true)
            if !item.tags.isEmpty {
                Text(item.tags.map { "#" + $0 }.joined(separator:"  ")).font(.caption).foregroundStyle(Color.accentColor).lineLimit(1)
            }
        }
        .padding(.vertical, 5)
    }
}

extension NoteRow {
    /// Like Notes: the time today, the weekday this week, otherwise the date.
    static func shortDate(_ date: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return date.formatted(date:.omitted, time:.shortened) }
        if calendar.isDateInYesterday(date) { return "Yesterday" }
        if let days = calendar.dateComponents([.day], from:date, to:Date()).day, days < 7 { return date.formatted(.dateTime.weekday(.wide)) }
        return date.formatted(date:.numeric, time:.omitted)
    }
}

struct NoteDetail: View {
    @ObservedObject var model: NotebookModel
    @StateObject private var draft: NotebookDraft
    @State private var media: [String:String] = [:]
    @State private var command: NoteEditorCommand?
    @State private var tags: String
    @State private var confirmDelete = false
    @State private var confirmResolve = false
    @State private var resolved = false
    @State private var sharingSheet = false
    @ObservedObject private var sharing: SharingModel
    private let onSaved: () -> Void
    private let onDiscard: () -> Void
    private let onTag: (String) -> Void
    init(model: NotebookModel, item: NotebookItem, onSaved: @escaping () -> Void, onDiscard: @escaping () -> Void, onTag: @escaping (String) -> Void = { _ in }) {
        self.model = model; self.onSaved = onSaved; self.onDiscard = onDiscard; self.onTag = onTag
        // Start from the note's own tags so leaving early can never save them as empty.
        _tags = State(initialValue:item.tags.joined(separator:", "))
        _draft = StateObject(wrappedValue:NotebookDraft(item:item, kind:"notes", store:model.store(for:item)))
        sharing = model.sharing
    }
    private var item: NotebookItem { draft.item }
    private var shareInfo: ShareInfo? { sharing.share(item.share) }
    private var readOnly: Bool { item.readOnly }
    var body: some View {
        VStack(alignment:.leading, spacing:0) {
            if (item.conflict || item.versions > 1) && !resolved {
                HStack {
                    Image(systemName:"square.on.square")
                    Text("This note was changed in two places, so both versions were kept.")
                    Spacer()
                    Button("Keep This Version") { confirmResolve = true }
                }
                .font(.callout).padding(.horizontal, MacStyle.pagePadding).padding(.vertical, 8).background(.orange.opacity(0.12))
            }
            if let shareInfo {
                Label(shareLine(shareInfo), systemImage:"person.2").font(.callout).foregroundStyle(.secondary).padding(.horizontal, MacStyle.pagePadding).padding(.top, 14)
            }
            if let date = notebookDate(item.modified) {
                Text(date.formatted(.dateTime.month(.wide).day().year().hour().minute()))
                    .font(.caption).foregroundStyle(.tertiary).frame(maxWidth:.infinity).padding(.top, 14)
            }
            TextField("Untitled", text:Binding(get:{ item.title }, set:{ draft.change("title", $0) }))
                .textFieldStyle(.plain).font(MacStyle.contentTitleFont).padding(.horizontal, MacStyle.pagePadding).padding(.top, 10).disabled(readOnly)
            TagField(tags:$tags, suggestions:tagCounts(model.notes.map(\.tags)).map(\.tag), onOpen:onTag, onCommit:commitTags)
                .padding(.horizontal, MacStyle.pagePadding).padding(.top, 8).disabled(readOnly)
            NoteEditor(html:item.content, media:media, command:$command, editable:!readOnly) { draft.change("content", $0) }
        }
        .toolbar { toolbar }
        .navigationTitle(item.displayTitle)
        .navigationSubtitle(readOnly ? "View only" : draft.status)
        .task { media = await model.media(for:item.content, in:item) }
        .sheet(isPresented:$sharingSheet) {
            ShareSheet(sharing:sharing, kind:"note", title:item.displayTitle, existing:item.share) { _ in
                await draft.flush()
                return await sharing.shareNote(draft.item)
            } onStopped: { onDiscard() }
        }
        .onAppear { draft.onSaved = onSaved }
        .onDisappear { commitTags(); Task { await draft.flush() } }
        .confirmationDialog(shareInfo?.owner == false ? "Leave “\(item.displayTitle)”?" : "Delete “\(item.displayTitle)”?", isPresented:$confirmDelete) {
            Button(shareInfo?.owner == false ? "Leave" : "Delete", role:.destructive) {
                Task {
                    await draft.flush()
                    // A note that was never saved has nothing to delete.
                    if draft.item.raw["_syncHeads"] == nil { onDiscard() } else { model.delete(draft.item, kind:"notes") }
                }
            }
        } message: { Text(deleteMessage) }
        .confirmationDialog("Keep this version and replace the others?", isPresented:$confirmResolve) {
            Button("Keep This Version") { Task { await draft.resolve(); if !draft.failed { resolved = true } } }
        } message: { Text("The other versions stay in the history but disappear from the list.") }
    }
    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
            ToolbarItemGroup {
                Button { sharingSheet = true } label: { Label("Share", systemImage:shareInfo == nil ? "person.crop.circle.badge.plus" : "person.2.fill") }
                    .help(shareInfo.map(shareLine) ?? "Share this note").disabled(draft.item.raw["_syncHeads"] == nil || !sharing.canShare("note"))
            }
            groupGap
            ToolbarItemGroup {
                Button { command = .bold } label: { Label("Bold", systemImage:"bold") }.help("Bold (⌘B)").disabled(readOnly)
                Button { command = .italic } label: { Label("Italic", systemImage:"italic") }.help("Italic (⌘I)").disabled(readOnly)
                Button { command = .heading } label: { Label("Heading", systemImage:"textformat.size") }.help("Heading").disabled(readOnly)
                Button { command = .bulletList } label: { Label("Bulleted List", systemImage:"list.bullet") }.help("Bulleted list").disabled(readOnly)
                Button { command = .numberedList } label: { Label("Numbered List", systemImage:"list.number") }.help("Numbered list").disabled(readOnly)
            }
            groupGap
            ToolbarItemGroup {
                Button { MacTeleprompter.shared.start(title:item.displayTitle, html:item.content) } label: { Label("Teleprompter", systemImage:"play.rectangle") }
                    .help("Read this note from a panel at the top of the screen, near the camera; Notebook hides until you're done (⇧⌘T)").keyboardShortcut("t", modifiers:[.command, .shift])
            }
            groupGap
            ToolbarItem {
                Button { draft.change("pinned", !item.pinned) } label: { Label(item.pinned ? "Unpin" : "Pin", systemImage:item.pinned ? "pin.slash" : "pin") }.help(item.pinned ? "Unpin" : "Pin to the top").disabled(readOnly)
            }
            // Delete stands apart so it isn't pressed by a slip from Pin.
            groupGap
            ToolbarItem {
                Button(role:.destructive) { confirmDelete = true } label: { Label(shareInfo?.owner == false ? "Leave" : "Delete", systemImage:"trash") }.help(shareInfo?.owner == false ? "Remove this shared note from your notebook" : "Delete note")
            }
    }
    /// Keeps toolbar groups from running together into one capsule on macOS 26.
    @ToolbarContentBuilder private var groupGap: some ToolbarContent {
        if #available(macOS 26.0, *) { ToolbarSpacer(.fixed) }
    }
    private var deleteMessage: String {
        guard let shareInfo else { return "It's removed from this Mac and from your other devices when they sync." }
        return shareInfo.owner ? "It's shared, so this deletes it for everyone on it." : "It's removed from your notebook. \(shareInfo.ownerName.isEmpty ? "The owner" : shareInfo.ownerName) keeps it."
    }
    private func commitTags() {
        let values = tags.split(separator:",").map { $0.trimmingCharacters(in:.whitespaces) }.filter { !$0.isEmpty }
        if values != item.tags { draft.change("tags", values) }
    }
}

/// Every tag used by these items, most used first, with how many use it.
func tagCounts(_ lists: [[String]]) -> [(tag: String, count: Int)] {
    var counts: [String:Int] = [:]
    for tags in lists { for tag in Set(tags) { counts[tag, default:0] += 1 } }
    return counts.map { (tag:$0.key, count:$0.value) }.sorted { $0.count != $1.count ? $0.count > $1.count : $0.tag.localizedStandardCompare($1.tag) == .orderedAscending }
}

/// Chips above the notes list: All, then each tag with its count. Choosing
/// one lists only the notes with that tag.
struct TagFilterBar: View {
    let counts: [(tag: String, count: Int)]
    @Binding var selection: String?
    var body: some View {
        ScrollView(.horizontal, showsIndicators:false) {
            HStack(spacing:6) {
                chip("All", count:nil, selected:selection == nil) { selection = nil }
                ForEach(counts, id:\.tag) { item in
                    chip(item.tag, count:item.count, selected:selection == item.tag) { selection = selection == item.tag ? nil : item.tag }
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
        }
        .background(.bar)
        .overlay(alignment:.bottom) { Divider() }
    }
    private func chip(_ title: String, count: Int?, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action:action) {
            HStack(spacing:4) {
                if count != nil { Image(systemName:"number").font(.caption2.weight(.semibold)).opacity(0.7) }
                Text(title).lineLimit(1)
                if let count { Text("\(count)").foregroundStyle(selected ? .white.opacity(0.8) : .secondary).monospacedDigit() }
            }
            .font(.callout).padding(.horizontal, 9).frame(height:24)
            .foregroundStyle(selected ? Color.white : Color.primary)
            .background(selected ? Color.accentColor : Color.primary.opacity(0.07), in:Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(count.map { "Show the \($0 == 1 ? "note" : "\($0) notes") tagged “\(title)”" } ?? "Show all notes")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Tags as chips, each with a button to remove it, and a field to add more
/// (Return or a comma adds one; Delete in the empty field removes the last).
/// Tags already in use are offered while typing and from the + menu.
/// `tags` stays the comma-separated line the pages save from, and includes
/// whatever is still being typed, so leaving the page never drops it.
struct TagField: View {
    @Binding var tags: String
    let onCommit: () -> Void
    /// Tags already in use elsewhere, most used first.
    var suggestions: [String] = []
    /// Clicking a tag's name opens what else has it, when set.
    var onOpen: ((String) -> Void)? = nil
    @State private var chips: [String]
    @State private var draft = ""
    @Environment(\.isEnabled) private var enabled
    init(tags: Binding<String>, suggestions: [String] = [], onOpen: ((String) -> Void)? = nil, onCommit: @escaping () -> Void) {
        _tags = tags; self.onCommit = onCommit; self.suggestions = suggestions; self.onOpen = onOpen
        _chips = State(initialValue:Self.parse(tags.wrappedValue))
    }
    static func parse(_ text: String) -> [String] {
        text.split(separator:",").map { $0.trimmingCharacters(in:.whitespaces) }.filter { !$0.isEmpty }.reduce(into:[String]()) { if !$0.contains($1) { $0.append($1) } }
    }
    private var unused: [String] { suggestions.filter { tag in !chips.contains { $0.caseInsensitiveCompare(tag) == .orderedSame } } }
    /// Tags in use that start with (or else contain) what's being typed.
    private var matches: [String] {
        let typing = draft.trimmingCharacters(in:.whitespaces)
        guard !typing.isEmpty else { return [] }
        let prefix = unused.filter { $0.lowercased().hasPrefix(typing.lowercased()) && $0.caseInsensitiveCompare(typing) != .orderedSame }
        let inside = unused.filter { !$0.lowercased().hasPrefix(typing.lowercased()) && $0.localizedCaseInsensitiveContains(typing) }
        return Array((prefix + inside).prefix(5))
    }
    var body: some View {
        FlowLayout(spacing:6) {
            Image(systemName:"tag").font(.caption).foregroundStyle(.tertiary).frame(height:22).accessibilityHidden(true)
            ForEach(chips, id:\.self) { tag in
                HStack(spacing:4) {
                    if let onOpen {
                        Button { onOpen(tag) } label: { Text(tag).lineLimit(1) }.buttonStyle(.plain).help("Show the notes tagged “\(tag)”")
                    } else { Text(tag).lineLimit(1) }
                    if enabled {
                        Button { chips.removeAll { $0 == tag }; changed() } label: { Image(systemName:"xmark").font(.caption2.weight(.bold)) }
                            .buttonStyle(.plain).foregroundStyle(.secondary).help("Remove “\(tag)”").accessibilityLabel("Remove tag \(tag)")
                    }
                }
                .font(.callout).padding(.horizontal, 8).frame(height:22)
                .background(Color.primary.opacity(0.07), in:Capsule())
            }
            if enabled || chips.isEmpty {
                TextField(chips.isEmpty ? "Add tags" : "Add tag", text:$draft).textFieldStyle(.plain).font(.callout).frame(width:120, height:22)
                    .onSubmit(add)
                    .onChange(of:draft) { _, value in if value.contains(",") { add() } else { sync() } }
                    .onKeyPress(.delete) {
                        guard draft.isEmpty, !chips.isEmpty else { return .ignored }
                        chips.removeLast(); changed(); return .handled
                    }
                // Matching tags already in use, to pick instead of retyping.
                ForEach(matches, id:\.self) { tag in
                    Button { pick(tag) } label: {
                        Label(tag, systemImage:"plus").font(.callout).padding(.horizontal, 8).frame(height:22)
                            .overlay(Capsule().strokeBorder(Color.accentColor.opacity(0.5), style:StrokeStyle(lineWidth:1, dash:[3, 2])))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain).foregroundStyle(Color.accentColor).help("Add the tag “\(tag)”")
                }
            }
            if enabled && !unused.isEmpty {
                Menu {
                    ForEach(unused, id:\.self) { tag in Button(tag) { pick(tag) } }
                } label: { Image(systemName:"plus.circle") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().frame(height:22)
                .help("Add a tag you already use").accessibilityLabel("Add an existing tag")
            }
        }
    }
    private func sync() {
        let typing = draft.trimmingCharacters(in:.whitespaces)
        tags = (chips + (typing.isEmpty || chips.contains(typing) ? [] : [typing])).joined(separator:", ")
    }
    /// A tag typed in another case joins the one already in use ("Work" → "work").
    private func existing(_ tag: String) -> String {
        suggestions.first { $0.caseInsensitiveCompare(tag) == .orderedSame } ?? tag
    }
    private func add() {
        for tag in Self.parse(draft).map(existing) where !chips.contains(where:{ $0.caseInsensitiveCompare(tag) == .orderedSame }) { chips.append(tag) }
        draft = ""; changed()
    }
    private func pick(_ tag: String) {
        if !chips.contains(tag) { chips.append(tag) }
        draft = ""; changed()
    }
    private func changed() { sync(); onCommit() }
}
