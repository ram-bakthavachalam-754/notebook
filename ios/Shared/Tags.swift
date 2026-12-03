import SwiftUI

extension NotebookItem {
    var pinned: Bool { raw["pinned"] as? Bool ?? false }
    var tags: [String] { raw["tags"] as? [String] ?? [] }
    var modified: String { raw["modifiedAt"] as? String ?? raw["createdAt"] as? String ?? "" }
    var displayTitle: String { title.trimmingCharacters(in:.whitespaces).isEmpty ? "Untitled" : title }
}

private let isoParser: ISO8601DateFormatter = { let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f }()
private let isoPlainParser = ISO8601DateFormatter()
func notebookDate(_ value: String) -> Date? { isoParser.date(from:value) ?? isoPlainParser.date(from:value) }
/// Like Notes: the time today, the weekday this week, otherwise the date.
func shortNoteDate(_ date: Date) -> String {
    let calendar = Calendar.current
    if calendar.isDateInToday(date) { return date.formatted(date:.omitted, time:.shortened) }
    if calendar.isDateInYesterday(date) { return "Yesterday" }
    if let days = calendar.dateComponents([.day], from:date, to:Date()).day, days < 7 { return date.formatted(.dateTime.weekday(.wide)) }
    return date.formatted(date:.numeric, time:.omitted)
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
    /// Over a list on the Mac it has a bar background and a line under it;
    /// as a row in an iPhone list it has neither.
    var framed = true
    var body: some View {
        if framed {
            chips.background(.bar).overlay(alignment:.bottom) { Divider() }
        } else { chips }
    }
    private var chips: some View {
        ScrollView(.horizontal, showsIndicators:false) {
            HStack(spacing:6) {
                chip("All", count:nil, selected:selection == nil) { selection = nil }
                ForEach(counts, id:\.tag) { item in
                    chip(item.tag, count:item.count, selected:selection == item.tag) { selection = selection == item.tag ? nil : item.tag }
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
        }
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
                #if os(macOS)
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().frame(height:22)
                #else
                .frame(height:22)
                #endif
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
