import SwiftUI
import AppKit
import CineBlinkCore

/// The film credits in a window of its own (a click on the title opens it): type them in, or look them up online.
@MainActor
final class CreditsWindow: NSObject, NSWindowDelegate {
    static var current: CreditsWindow?
    let window: NSWindow

    static func show(app: AppModel) {
        if let c = current { c.window.makeKeyAndOrderFront(nil); return }
        let w = CreditsWindow(app: app)
        current = w
        w.window.makeKeyAndOrderFront(nil)
    }

    private init(app: AppModel) {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 660, height: 520),
                          styleMask: [.titled, .closable, .miniaturizable],
                          backing: .buffered, defer: false)
        super.init()
        window.title = "Film credits"
        window.identifier = NSUserInterfaceItemIdentifier("cineblink.credits")
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: CreditsView(app: app))
        window.delegate = self
        window.center()
    }

    func windowWillClose(_ notification: Notification) {
        if CreditsWindow.current === self { CreditsWindow.current = nil }
    }
}

struct CreditsView: View {
    @ObservedObject var app: AppModel

    private func row(_ title: String, _ text: Binding<String>, _ prompt: String = "") -> some View {
        HStack {
            Text(title.uppercased()).font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary).frame(width: 74, alignment: .leading)
            TextField(prompt, text: text).textFieldStyle(.roundedBorder)
        }
    }

    private var posterColumn: some View {
        VStack(spacing: 8) {
            if let img = app.posterImage {
                PosterView(image: img, width: 160)
            } else {
                RoundedRectangle(cornerRadius: 3).fill(Color(white: 0.18))
                    .frame(width: 160, height: 240)
                    .overlay(Text(app.credits.posters.isEmpty ? "No poster yet\n“Look up online” fetches it" : "Loading…")
                        .font(.caption).multilineTextAlignment(.center).foregroundStyle(.secondary).padding(8))
            }
            if app.credits.posters.count > 1 {
                let i = (app.credits.posters.firstIndex(of: app.credits.posterPath) ?? 0) + 1
                HStack(spacing: 10) {
                    Button { app.stepPoster(-1) } label: { Image(systemName: "chevron.left") }
                    Text("\(i) / \(app.credits.posters.count)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    Button { app.stepPoster(1) } label: { Image(systemName: "chevron.right") }
                }
                .help("The other posters TMDB knows for this film")
            }
        }
        .frame(width: 160)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 20) {
            posterColumn
            fields
        }
        .padding(18)
        .frame(width: 660, alignment: .topLeading)
        .onAppear { app.reloadPoster() }
    }

    private var fields: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("TITLE").font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary).frame(width: 74, alignment: .leading)
                TextField("", text: $app.credits.title).textFieldStyle(.roundedBorder)
                TextField("Year", text: $app.credits.year).textFieldStyle(.roundedBorder).frame(width: 64)
            }
            row("Director", $app.credits.director)
            row("DOP", $app.credits.dop)
            row("Editor", $app.credits.editor)
            row("Composer", $app.credits.composer)
            row("Lenses", $app.credits.lenses, "type them in")
            HStack {
                Button(app.lookingUp ? "Looking up…" : "Look up online") { app.lookUpCredits() }
                    .disabled(app.lookingUp || app.credits.title.isEmpty)
                    .help("Asks TMDB (else Wikidata) for year, director, DOP, editor, composer and the posters. Only title and year are sent.")
                Button("Search lenses on Google") {
                    let q = ("\"" + app.credits.title + "\" " + app.credits.year + " film camera lenses cinematographer")
                        .addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
                    if let u = URL(string: "https://www.google.com/search?q=" + q) { NSWorkspace.shared.open(u) }
                }
                .disabled(app.credits.title.isEmpty)
                Button("Find lenses on IMDb") {
                    let q = (app.credits.title + " " + app.credits.year).addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
                    if let u = URL(string: "https://www.imdb.com/find/?s=tt&q=" + q) { NSWorkspace.shared.open(u) }
                }
                .disabled(app.credits.title.isEmpty)
            }
            TMDBNotice()
            Toggle("Print credits on the PDF", isOn: $app.printCredits)
            Text(app.status).font(.caption).foregroundStyle(.secondary).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            Text("You can also change the credits later in Settings ▸ Edit Film Credits.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
