import SwiftUI
import NotebookCore

/// A website's own icon, for a saved link or a company's page. Each site is
/// asked once, through the agent's safe web reader (public addresses only, no
/// cookies), and the picture is kept on this Mac; a site with none is asked
/// again after a week.
@MainActor final class SiteIcons: ObservableObject {
    static let shared = SiteIcons()
    @Published private(set) var images: [String:NSImage] = [:]
    private var asked: Set<String> = []
    private let web = AgentWebTransport()
    private let folder: URL = {
        // A test library keeps its icons with it; otherwise they're a cache.
        if let root = ProcessInfo.processInfo.environment["NOTEBOOK_DATA_ROOT"], !root.isEmpty { return URL(fileURLWithPath:root).appendingPathComponent("site-icons") }
        return FileManager.default.urls(for:.cachesDirectory, in:.userDomainMask)[0].appendingPathComponent("Notebook/site-icons")
    }()
    /// The host as a file name: only what a public host name can contain.
    static func key(_ host: String) -> String {
        String(host.lowercased().unicodeScalars.filter { CharacterSet(charactersIn:"abcdefghijklmnopqrstuvwxyz0123456789.-").contains($0) }.prefix(120))
    }
    func image(_ host: String) -> NSImage? { images[Self.key(host)] }
    func load(_ host: String) {
        let key = Self.key(host)
        guard key.contains("."), !key.hasPrefix("."), images[key] == nil, asked.insert(key).inserted else { return }
        let file = folder.appendingPathComponent(key), none = folder.appendingPathComponent(key + ".none"), web = web
        Task {
            if let data = try? Data(contentsOf:file), let image = NSImage(data:data) { images[key] = image; return }
            if let checked = (try? none.resourceValues(forKeys:[.contentModificationDateKey]))?.contentModificationDate, Date().timeIntervalSince(checked) < 7 * 86400 { return }
            try? FileManager.default.createDirectory(at:folder, withIntermediateDirectories:true)
            // The large icon sites publish for phones, else the classic small one.
            for path in ["/apple-touch-icon.png", "/favicon.ico"] {
                guard let data = try? await web.readImage("https://" + key + path, maxBytes:400_000), let image = NSImage(data:data), image.size.width >= 8 else { continue }
                try? data.write(to:file, options:.atomic); images[key] = image; return
            }
            try? Data().write(to:none)
        }
    }
}

/// A site's icon on a white tile, or a letter until there is one. `fetch` off
/// never contacts the site: it shows an icon only if one is already kept.
struct SiteIcon: View {
    let host: String
    let name: String
    var size: CGFloat = 34
    var fetch = true
    @ObservedObject private var icons = SiteIcons.shared
    var body: some View {
        Group {
            if let image = icons.image(host) {
                Image(nsImage:image).resizable().interpolation(.high).scaledToFit().padding(size * 0.1)
                    .frame(width:size, height:size).background(Color.white, in:RoundedRectangle(cornerRadius:size * 0.28, style:.continuous))
                    .clipShape(RoundedRectangle(cornerRadius:size * 0.28, style:.continuous))
                    .overlay(RoundedRectangle(cornerRadius:size * 0.28, style:.continuous).strokeBorder(Color.cardStroke))
                    .accessibilityHidden(true)
            } else {
                Monogram(text:name, tint:Monogram.tint(for:name), size:size)
            }
        }
        .task(id:host) { if fetch { icons.load(host) } }
    }
}
