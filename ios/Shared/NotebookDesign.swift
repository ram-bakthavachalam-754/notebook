import SwiftUI

/// Notebook's shared look on Mac, iPhone and iPad: page titles, cards, stat
/// tiles and small badges, so every section reads as one app.
enum NotebookStyle {
    #if os(macOS)
    static let pagePadding: CGFloat = 32
    #else
    static let pagePadding: CGFloat = 20
    #endif
    static let readableWidth: CGFloat = 860
    /// Three corner sizes: controls and small badges, tiles and pictures, cards.
    static let controlRadius: CGFloat = 7
    static let tileRadius: CGFloat = 10
    static let cardRadius: CGFloat = 14
    /// A table's heading row and each row, for sizing one inside a page.
    static let tableHeaderHeight: CGFloat = 36
    static let tableRowHeight: CGFloat = 28
    /// Page titles and headings are the system font, sized by text style.
    static let titleFont = Font.largeTitle.weight(.bold)
    static let headingFont = Font.title.weight(.semibold)
    /// The title of something written (a note, a journal day) is serif, like its text.
    static let contentTitleFont = Font.system(.largeTitle, design:.serif).weight(.semibold)
    /// Long text meant for reading (a note, the agent's replies) is a step above the system's body size.
    static let readingSize: CGFloat = 15
    static let readingFont = Font.system(size:readingSize)
    /// A page's headline number.
    static let figureFont = Font.system(size:34, weight:.semibold)
}

extension Color {
    /// Gains read green and losses red; nothing (zero, unknown) stays secondary.
    static func gain(_ value: Double) -> Color { value > 0 ? .green : value < 0 ? .red : .secondary }
    /// A quiet fill that sits a step above the window background in light and dark.
    static let cardFill = Color.primary.opacity(0.035)
    static let cardStroke = Color.primary.opacity(0.07)
    #if os(macOS)
    /// A tile sits a step above the page's background in light and dark.
    static let homeTile = Color(nsColor:.controlBackgroundColor)
    static let pageBackground = Color(nsColor:.windowBackgroundColor)
    #else
    static let homeTile = Color(uiColor:.secondarySystemGroupedBackground)
    static let pageBackground = Color(uiColor:.systemGroupedBackground)
    #endif
}

/// A large serif title with an optional line under it.
struct PageHeader<Accessory: View>: View {
    let title: String
    var subtitle: String? = nil
    @ViewBuilder var accessory: () -> Accessory
    var body: some View {
        HStack(alignment:.firstTextBaseline, spacing:16) {
            VStack(alignment:.leading, spacing:6) {
                Text(title).font(NotebookStyle.titleFont).textSelection(.enabled)
                if let subtitle, !subtitle.isEmpty { Text(subtitle).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false, vertical:true) }
            }
            Spacer(minLength:0)
            accessory()
        }
    }
}
extension PageHeader where Accessory == EmptyView {
    init(title: String, subtitle: String? = nil) { self.init(title:title, subtitle:subtitle) { EmptyView() } }
}

/// A rounded surface for grouping related content.
struct CardModifier: ViewModifier {
    var padding: CGFloat = 18
    func body(content: Content) -> some View {
        content
            .padding(padding)
            .frame(maxWidth:.infinity, alignment:.leading)
            .background(Color.cardFill, in:RoundedRectangle(cornerRadius:NotebookStyle.cardRadius, style:.continuous))
            .overlay(RoundedRectangle(cornerRadius:NotebookStyle.cardRadius, style:.continuous).strokeBorder(Color.cardStroke))
    }
}
/// A Back link over a page pushed onto a navigation stack, such as a ticker page. The stack's
/// own back button sits in the toolbar above the middle column, where it's easy to miss.
struct BackBarModifier: ViewModifier {
    @Environment(\.isPresented) private var isPresented
    @Environment(\.dismiss) private var dismiss
    func body(content: Content) -> some View {
        content.safeAreaInset(edge:.top, spacing:0) {
            if isPresented {
                HStack {
                    Button { dismiss() } label: { Label("Back", systemImage:"chevron.left").font(.callout.weight(.medium)) }
                        .buttonStyle(.plain).foregroundStyle(Color.accentColor).keyboardShortcut("[", modifiers:.command).help("Back (⌘[)")
                    Spacer()
                }
                .padding(.horizontal, NotebookStyle.pagePadding).padding(.vertical, 8).background(.background)
            }
        }
    }
}
extension View {
    func card(padding: CGFloat = 18) -> some View { modifier(CardModifier(padding:padding)) }
    func backBar() -> some View { modifier(BackBarModifier()) }
    /// A table that's part of a scrolling page: as tall as its rows, scrolled by the page.
    /// A table's rows are as tall as what's in them, so say how tall when it isn't the usual.
    func pageTable(rows: Int, rowHeight: CGFloat = NotebookStyle.tableRowHeight) -> some View {
        scrollDisabled(true)
            .frame(height:NotebookStyle.tableHeaderHeight + CGFloat(rows) * rowHeight)
            .clipShape(RoundedRectangle(cornerRadius:NotebookStyle.cardRadius, style:.continuous))
            .overlay(RoundedRectangle(cornerRadius:NotebookStyle.cardRadius, style:.continuous).strokeBorder(Color.cardStroke))
    }
    /// A page's content column: padded, readable width, pinned to the leading edge.
    func pageColumn(_ width: CGFloat = NotebookStyle.readableWidth) -> some View {
        padding(.horizontal, NotebookStyle.pagePadding).padding(.vertical, 28).frame(maxWidth:width, alignment:.leading).frame(maxWidth:.infinity, alignment:.leading)
    }
}

/// A titled group: a small heading over its content, with an optional trailing control.
struct SectionBlock<Content: View, Trailing: View>: View {
    let title: String
    @ViewBuilder var trailing: () -> Trailing
    @ViewBuilder var content: () -> Content
    var body: some View {
        VStack(alignment:.leading, spacing:10) {
            HStack(alignment:.firstTextBaseline) {
                Text(title).font(.headline)
                Spacer(minLength:0)
                trailing()
            }
            content()
        }
    }
}
extension SectionBlock where Trailing == EmptyView {
    init(_ title: String, @ViewBuilder content: @escaping () -> Content) { self.init(title:title, trailing:{ EmptyView() }, content:content) }
}

/// One headline number with a label above and a detail line below.
struct StatTile: View {
    let title: String
    let value: String
    var detail: String = ""
    var tint: Color = .primary
    var body: some View {
        VStack(alignment:.leading, spacing:5) {
            Text(title).font(.callout).foregroundStyle(.secondary)
            Text(value).font(.title.weight(.semibold)).monospacedDigit().foregroundStyle(tint)
                .lineLimit(1).minimumScaleFactor(0.6)
            if !detail.isEmpty { Text(detail).font(.caption).foregroundStyle(.secondary).monospacedDigit().lineLimit(2, reservesSpace:true) }
        }
        .frame(maxWidth:.infinity, alignment:.topLeading)
        .card(padding:14)
    }
}

/// A small tinted capsule for a status or a count.
struct Pill: View {
    let text: String
    var tint: Color = .secondary
    var body: some View {
        Text(text).font(.caption2.weight(.semibold)).foregroundStyle(tint)
            .padding(.horizontal, 7).padding(.vertical, 2)
            .background(tint.opacity(0.14), in:Capsule())
    }
}

/// A rounded square with a letter or symbol, for rows without a picture (a site, a ticker).
struct Monogram: View {
    let text: String
    var tint: Color = .accentColor
    var size: CGFloat = 30
    var body: some View {
        Text(String(text.prefix(1)).uppercased())
            .font(.system(size:size * 0.46, weight:.semibold))
            .foregroundStyle(tint)
            .frame(width:size, height:size)
            .background(tint.opacity(0.13), in:RoundedRectangle(cornerRadius:size * 0.28, style:.continuous))
    }
    /// A steady color per name, so the same site or ticker always looks the same.
    static func tint(for name: String) -> Color {
        let palette: [Color] = [.blue, .indigo, .purple, .pink, .orange, .teal, .green, .cyan, .mint, .brown]
        return palette[Int(name.unicodeScalars.reduce(UInt32(7)) { ($0 &* 31) &+ $1.value } % UInt32(palette.count))]
    }
}

/// A caution in a page: an orange symbol, with the words in the text color so they stay readable.
struct WarningLabel: View {
    let text: String
    var body: some View {
        Label { Text(text).foregroundStyle(.primary).fixedSize(horizontal:false, vertical:true) } icon: { Image(systemName:"exclamationmark.triangle.fill").foregroundStyle(.orange) }
            .font(.callout)
    }
}

/// Stands in for a list while it loads: grey rows the shape of what's coming,
/// so the page doesn't jump when the real ones arrive.
struct PlaceholderRows: View {
    var count = 7
    var body: some View {
        VStack(alignment:.leading, spacing:0) {
            ForEach(0..<count, id:\.self) { index in
                VStack(alignment:.leading, spacing:4) {
                    Text(index % 2 == 0 ? "A title of some length" : "A shorter title").font(.body.weight(.semibold))
                    Text("A line of text that stands in for the preview of this row").font(.callout).lineLimit(1)
                }
                .padding(.vertical, 10).padding(.horizontal, 18)
                Divider().padding(.leading, 18)
            }
            Spacer(minLength:0)
        }
        .redacted(reason:.placeholder)
        .frame(maxWidth:.infinity, maxHeight:.infinity, alignment:.topLeading)
        .background(.background)
        .accessibilityElement().accessibilityLabel("Loading")
    }
}

/// What the right-hand pane shows before anything is chosen.
struct EmptyDetail: View {
    let title: String
    let systemImage: String
    var message: String = ""
    var body: some View {
        ContentUnavailableView { Label(title, systemImage:systemImage) } description: { if !message.isEmpty { Text(message) } }
            .frame(maxWidth:.infinity, maxHeight:.infinity)
    }
}

/// A sheet for adding or editing something: a title, grouped fields, and the
/// buttons in a bar along the bottom, as in the system's own sheets.
struct EditorSheet<Fields: View, Actions: View>: View {
    let title: String
    var width: CGFloat = 440
    var height: CGFloat = 320
    @ViewBuilder var fields: () -> Fields
    @ViewBuilder var actions: () -> Actions
    var body: some View {
        VStack(spacing:0) {
            Text(title).font(.headline).padding(.top, 18).padding(.bottom, 2)
            Form { fields() }.formStyle(.grouped)
            Divider()
            HStack(spacing:10) { actions() }.padding(.horizontal, 20).padding(.vertical, 14)
        }
        .frame(width:width, height:height)
    }
}
