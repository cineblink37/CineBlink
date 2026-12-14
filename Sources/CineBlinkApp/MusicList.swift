import SwiftUI
import AppKit
import CineBlinkCore

// MARK: - Window

/// The music cue list in a window of its own (like the shot check): one row per music passage, with the columns of a cue sheet.
@MainActor
final class MusicListWindow: NSObject, NSWindowDelegate {
    static var current: MusicListWindow?
    let window: NSWindow
    private let app: AppModel

    static func show(app: AppModel) {
        if let c = current { c.window.makeKeyAndOrderFront(nil); return }
        let w = MusicListWindow(app: app)
        current = w
        w.window.makeKeyAndOrderFront(nil)
    }

    private init(app: AppModel) {
        self.app = app
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1240, height: 560),
                          styleMask: [.titled, .closable, .resizable, .miniaturizable],
                          backing: .buffered, defer: false)
        super.init()
        window.title = "Music list"
        window.identifier = NSUserInterfaceItemIdentifier("cineblink.musiclist")
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: MusicListView(app: app))
        window.minSize = NSSize(width: 760, height: 360)
        window.delegate = self
        window.center()
    }

    func windowWillClose(_ notification: Notification) {
        app.flushMusicTrack()
        if MusicListWindow.current === self { MusicListWindow.current = nil }
    }
}

// MARK: - View

struct MusicListView: View {
    @ObservedObject var app: AppModel
    @State private var programStartText = ""

    static let widths: [CGFloat] = [110, 110, 110, 170, 78, 110, 44, 110, 110, 118, 140]
    static let titles = ["PROGRAM TC IN", "PROGRAM TC OUT", "DURATION", "TRACK TITLE", "OST / SCORE", "COMPOSER", "TRACK", "PERFORMER", "LABEL", "TYPE OF WORK", "COMMENTS"]

    var body: some View {
        VStack(spacing: 0) {
            header.padding(12)
            Divider()
            ScrollViewReader { proxy in
            ScrollView([.horizontal, .vertical]) {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 6) {
                        Spacer().frame(width: 44)
                        ForEach(0..<Self.titles.count, id: \.self) { i in
                            Text(Self.titles[i]).font(.system(size: 10, weight: .bold)).foregroundStyle(.secondary)
                                .frame(width: Self.widths[i], alignment: .leading)
                        }
                    }
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    Divider()
                    ForEach($app.musicCues) { $cue in
                        MusicCueRow(cue: $cue, app: app).id(cue.id)
                        Divider().opacity(0.4)
                    }
                    if app.musicCues.isEmpty {
                        Text("No music cues. “Add Cue” makes one at the scrub position, “Detect Again” fills the list from the analysis.")
                            .foregroundStyle(.secondary).padding(16)
                    }
                }
            }
            .onChange(of: app.selectedCue) { id in if let id { withAnimation { proxy.scrollTo(id, anchor: .center) } } }
            .onAppear { if let id = app.selectedCue { DispatchQueue.main.async { proxy.scrollTo(id, anchor: .center) } } }
            }
            Divider()
            Text("Fill in the columns and press Return. Times are program timecode (film time plus the start below). The CSV export has exactly these columns. Your list is saved with the film.")
                .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).padding(10)
        }
        .onAppear { programStartText = app.tc(app.programStart) }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Text("\(app.musicCues.count) cues").font(.headline)
            Text("Film starts at").foregroundStyle(.secondary)
            TextField("00:00:00:00", text: $programStartText, onCommit: {
                if let s = app.parseTimecode(programStartText) { app.setProgramStart(s) }
                programStartText = app.tc(app.programStart)
            })
            .textFieldStyle(.roundedBorder).frame(width: 110)
            .help("The timecode of the first frame of the film in the cue sheet, for example 01:00:00:00")
            Spacer()
            Button("Add Cue") {
                let t = ScrubberWindow.current?.model.position ?? 0
                app.selectedCue = app.addMusicCue(start: t, end: t)
            }
            .help("Adds a cue that starts at the scrub position; type its out timecode in the list")
            Button("Detect Again…") {
                let a = NSAlert()
                a.messageText = "Make the list again from the analysis?"
                a.informativeText = "Everything you filled in and changed in this list is lost."
                a.addButton(withTitle: "Detect Again"); a.addButton(withTitle: "Cancel")
                if a.runModal() == .alertFirstButtonReturn { app.detectMusicAgain() }
            }
            Button("Export CSV") { app.exportMusicCSV() }
        }
    }
}

struct MusicCueRow: View {
    @Binding var cue: MusicCue
    @ObservedObject var app: AppModel
    @State private var tcIn = ""
    @State private var tcOut = ""

    private var w: [CGFloat] { MusicListView.widths }

    private func field(_ text: Binding<String>, _ i: Int, commit: @escaping () -> Void = {}) -> some View {
        TextField("", text: text, onCommit: commit).textFieldStyle(.roundedBorder).frame(width: w[i])
    }

    var body: some View {
        HStack(spacing: 6) {
            Button { app.selectedCue = cue.id; app.openScrubber(at: cue.start) } label: { Image(systemName: "play.rectangle") }
                .buttonStyle(.borderless).help("Open the scrub window at the start of this cue").frame(width: 19)
            Button { app.musicCues.removeAll { $0.id == cue.id } } label: { Image(systemName: "trash") }
                .buttonStyle(.borderless).help("Take this cue away").frame(width: 19)
            TextField("", text: $tcIn, onCommit: { commitTimes() }).textFieldStyle(.roundedBorder).frame(width: w[0])
            TextField("", text: $tcOut, onCommit: { commitTimes() }).textFieldStyle(.roundedBorder).frame(width: w[1])
            Text(cue.end > cue.start ? app.tc(cue.end - cue.start) : "").font(.system(.body, design: .monospaced)).foregroundStyle(.secondary).lineLimit(1).fixedSize().frame(width: w[2], alignment: .leading)
            field($cue.title, 3, commit: fillFromSameTitle)
            Picker("", selection: $cue.kind) { Text("").tag(""); Text("OST").tag("OST"); Text("SCORE").tag("SCORE") }
                .labelsHidden().frame(width: w[4])
            field($cue.composer, 5)
            field($cue.track, 6)
            field($cue.performer, 7)
            field($cue.label, 8)
            Picker("", selection: workBinding) {
                Text("").tag(""); Text("Existing work").tag("Existing work"); Text("Commissioned").tag("Commissioned")
            }.labelsHidden().frame(width: w[9])
            field($cue.comments, 10)
        }
        .padding(.horizontal, 12).padding(.vertical, 3)
        .background(RoundedRectangle(cornerRadius: 6).fill(app.selectedCue == cue.id ? Color.accentColor.opacity(0.12) : Color.clear))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.accentColor, lineWidth: app.selectedCue == cue.id ? 1.5 : 0))
        .padding(.horizontal, 4)
        .simultaneousGesture(TapGesture().onEnded { app.selectedCue = cue.id })
        .onAppear { showTimes() }
        .onChange(of: cue.start) { _ in showTimes() }
        .onChange(of: cue.end) { _ in showTimes() }
        .onChange(of: app.musicTrack?.programStart) { _ in showTimes() }
    }

    private var workBinding: Binding<String> {      // older lists used German words
        Binding(get: { cue.work == "Bestehendes Werk" ? "Existing work" : cue.work == "Auftragswerk" ? "Commissioned" : cue.work },
                set: { cue.work = $0 })
    }

    private func showTimes() {
        tcIn = app.tc(cue.start + app.programStart)
        tcOut = cue.end > cue.start ? app.tc(cue.end + app.programStart) : ""      // an open cue has no out yet
    }

    private func commitTimes() {
        guard let a = app.parseTimecode(tcIn) else { app.status = "Use timecodes like 01:12:30:00."; showTimes(); return }
        let s = a - app.programStart
        var e = s                                                  // no out timecode: the cue stays open
        if !tcOut.trimmingCharacters(in: .whitespaces).isEmpty {
            guard let b = app.parseTimecode(tcOut) else { app.status = "Use timecodes like 01:12:30:00."; showTimes(); return }
            e = b - app.programStart
            guard e > s else { app.status = "The end of a cue must be after its start."; showTimes(); return }
        }
        cue.start = max(0, s); cue.end = max(e, cue.start)
        DispatchQueue.main.async { app.musicCues.sort { $0.start < $1.start } }
    }

    /// The same title again (a track that comes back): take over what is known about it.
    private func fillFromSameTitle() {
        let t = cue.title.trimmingCharacters(in: .whitespaces).lowercased()
        guard !t.isEmpty, let other = app.musicCues.first(where: { $0.id != cue.id && $0.title.trimmingCharacters(in: .whitespaces).lowercased() == t && !$0.composer.isEmpty })
        else { return }
        if cue.kind.isEmpty { cue.kind = other.kind }
        if cue.composer.isEmpty { cue.composer = other.composer }
        if cue.track.isEmpty { cue.track = other.track }
        if cue.performer.isEmpty { cue.performer = other.performer }
        if cue.label.isEmpty { cue.label = other.label }
        if cue.work.isEmpty { cue.work = other.work }
    }
}
