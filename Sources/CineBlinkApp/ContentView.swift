import SwiftUI
import CineBlinkCore
import AppKit

/// Hides the small window title ("CineBlink") in the title bar.
struct WindowTitleHider: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ view: NSView, context: Context) {
        DispatchQueue.main.async { view.window?.titleVisibility = .hidden }
    }
}

struct ContentView: View {
    @EnvironmentObject var model: AppModel
    @AppStorage("browserListFraction") private var browserListFraction = 0.44   // browser: share of the window taken by the shots
    @AppStorage("stripDetailWidth") private var stripDetailWidth = 390.0   // film strip: width of the (small) detail pane
    @State private var dragWidth: Double?
    @State private var dragStart: Double?

    var body: some View {
        VStack(spacing: 0) {
            Controls()
            Divider()
            ViewBar()
            Divider()
            GeometryReader { geo in
                let showDetail = model.viewMode != .favorites && model.selected != nil && (model.viewMode == .browser ? model.browserShowsDetail : model.stripShowsDetail)
                                let showStats = model.showStats && model.viewMode != .favorites
                let showRight = showDetail || showStats
                let isStrip = model.viewMode == .strip
                if showStats && model.statsExpanded {
                    ScrollView { StatsView(app: model).frame(maxWidth: 1400).frame(maxWidth: .infinity) }
                        .frame(maxWidth: .infinity, maxHeight: .infinity).background(Color(white: 0.11))
                } else {
                let wanted = isStrip ? geo.size.width - stripDetailWidth : geo.size.width * browserListFraction
                let listWidth = min(max(dragWidth ?? wanted, 320), max(320, geo.size.width - 300))
                HStack(spacing: 0) {
                    Group {
                        switch model.viewMode {
                        case .browser: CutGrid()
                        case .strip:
                            VStack(spacing: 0) {
                                FilmStripView()
                                Divider()
                                Text("Click = select a shot  ·  ⇧-click = select a range  ·  ⌘-click = add or remove single shots  ·  Space = mark / unmark for export  ·  Select ▾ = all / none")
                                    .font(.caption).foregroundStyle(.secondary)
                                    .lineLimit(1).truncationMode(.tail)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, 24).padding(.vertical, 6)
                            }
                        case .favorites: FavouritesView()
                        }
                    }
                    .frame(width: showRight ? listWidth : geo.size.width)
                    if showRight {
                        // a divider that can be dragged: the shots on the left, the detail on the right
                        Rectangle().fill(Color(white: 0.25)).frame(width: 1)
                            .overlay(Color.clear.frame(width: 11).contentShape(Rectangle())
                                .onHover { inside in if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() } }
                                .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                                    .onChanged { v in
                                        if dragStart == nil { dragStart = listWidth }
                                        dragWidth = (dragStart ?? listWidth) + v.translation.width
                                    }
                                    .onEnded { _ in
                                        let w = min(max(dragWidth ?? wanted, 320), max(320, geo.size.width - 300))
                                        if isStrip { stripDetailWidth = geo.size.width - w } else { browserListFraction = Double(w / max(geo.size.width, 1)) }
                                        dragWidth = nil; dragStart = nil
                                    }))
                        if showDetail {
                            Detail(showStats: showStats).frame(maxWidth: .infinity)     // the statistics sit below the pictures, in the same scroll
                        } else {
                            ScrollView { StatsView(app: model) }.frame(maxWidth: .infinity)
                        }
                    }
                }
                }
            }
            Divider()
            StatusBar()
        }
        .background(WindowTitleHider())
        .onAppear {
            model.checkTools()
            // a little later, so a film or project opened from Finder wins
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { model.reopenLast() }
        }
        .onOpenURL { model.handleOpenURL($0) }
        .sheet(isPresented: $model.needsSetup) { SetupView().environmentObject(model) }
        .onDrop(of: ["public.file-url"], isTargeted: nil) { providers in
            guard let p = providers.first else { return false }
            p.loadItem(forTypeIdentifier: "public.file-url", options: nil) { data, _ in
                if let d = data as? Data, let url = URL(dataRepresentation: d, relativeTo: nil) {
                    Task { @MainActor in model.handleOpenURL(url) }
                }
            }
            return true
        }
    }
}

// MARK: - Controls

/// The film's title as on the PDF: title and year, then director, DOP, editor and lenses; the file name small and grey below.
struct FilmTitleBlock: View {
    @EnvironmentObject var model: AppModel
    let url: URL
    var onEdit: () -> Void = {}
    private func label(_ t: String) -> Text { Text(t + "  ").font(.system(size: 10, weight: .medium)).foregroundColor(Color(white: 0.5)) }
    var body: some View {
        let c = model.credits
        let title = c.title.isEmpty ? url.deletingPathExtension().lastPathComponent : c.title
        HStack(alignment: .center, spacing: 14) {
        PosterView(image: model.posterImage, width: 52)
        VStack(alignment: .leading, spacing: 6) {
            (Text(title).font(.system(size: 28, weight: .bold))
             + Text(c.year.isEmpty ? "" : "  " + c.year).font(.system(size: 28, weight: .light)).foregroundColor(Color(white: 0.6)))
                .lineLimit(1)
            if !(c.director + c.dop + c.editor + c.composer + c.lenses).isEmpty { creditsLine(c).lineLimit(1) }
            HStack(spacing: 6) {
                Text(url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                if let project = model.projectURL {
                    Text("· Project “\(project.deletingPathExtension().lastPathComponent)”").lineLimit(1)
                }
                if model.chosen.isEmpty && !model.candidates.isEmpty {
                    Text("· Press space to select images for export.").lineLimit(1)
                }
            }
            .font(.caption2).foregroundStyle(.secondary)
            .padding(.top, 2)
        }
        }
        .contentShape(Rectangle())
        .onTapGesture { onEdit() }                       // a click on the title or the credits opens “Edit Film Credits”
        .help("Click to edit the film credits (or look them up online)")
    }

    private func creditsLine(_ c: FilmCredits) -> Text {
        var t = Text("")
        var first = true
        for (name, value) in [("DIRECTOR", c.director), ("DOP", c.dop), ("EDITOR", c.editor), ("COMPOSER", c.composer), ("LENSES", c.lenses)] where !value.isEmpty {
            if !first { t = t + Text("        ") }
            first = false
            t = t + label(name) + Text(value).font(.system(size: 13)).foregroundColor(Color(white: 0.75))
        }
        return t
    }
}

/// Top of the window: the film, and the two things you do with it: Settings and Export.
struct Controls: View {
    @EnvironmentObject var model: AppModel
    @State private var showSettings = false
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            if let url = model.input {
                FilmTitleBlock(url: url, onEdit: { CreditsWindow.show(app: model) })
            } else {
                Text("No film open: press ⌘O (File ▸ Open Film…) or drop a film or project here")
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 20)
            VStack(alignment: .trailing, spacing: 12) {
                if let icon = NSApp.applicationIconImage {
                    Image(nsImage: icon).resizable().interpolation(.high).frame(width: 64, height: 64)
                }
                if model.busy {
                    Button("Cancel") { model.cancel() }.controlSize(.small)
                } else {
                    // one quiet row: a gear for Settings, a small "EXPORT" label, then the three exports
                    HStack(spacing: 16) {
                        Button { showSettings.toggle() } label: {
                            Image(systemName: "gearshape").font(.system(size: 15))
                                .foregroundColor(Color(white: 0.7)).frame(width: 26, height: 22)
                        }
                        .buttonStyle(.plain)
                        .popover(isPresented: $showSettings, arrowEdge: .bottom) { SettingsView().environmentObject(model) }
                        .help("Settings: cut detection, export format, film credits, output folder")
                        HStack(spacing: 8) {
                        Text("EXPORT").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                        Picker("", selection: Binding<String>(
                            get: { "" },
                            set: { name in
                                guard model.outDir != nil else {
                                    model.status = "Choose an output folder first (Settings)."; return
                                }
                                switch name {
                                case "selection":
                                    if model.exportList.isEmpty { model.status = "Nothing selected yet: select shots first." }
                                    else { model.exportAll() }
                                case "film": if !model.visible.isEmpty { model.exportWholeFilm() }
                                case "favorites":
                                    if model.favourites.isEmpty { model.status = "No favorites yet." }
                                    else { Task { await model.exportFavourites() } }
                                default: break
                                }
                            })) {
                            Text(model.exportList.isEmpty ? "Selection" : "Selection · \(model.exportList.count)").tag("selection")
                            Text("Whole Film").tag("film")
                            Text("Favorites").tag("favorites")
                        }
                        .pickerStyle(.segmented).labelsHidden().controlSize(.small).fixedSize()
                        .help("Export the selected shots, every shot of the film, or all favorites into the output folder")
                        }
                    }
                    Button("") { if !model.exportList.isEmpty && model.outDir != nil { model.exportAll() } }
                        .keyboardShortcut(.return, modifiers: .command).opacity(0).frame(width: 0, height: 0)
                }
            }
        }
        .padding(.horizontal, 24).padding(.top, 22).padding(.bottom, 16)
    }
}

// MARK: - Settings (popover)

struct SettingsView: View {
    var creditsOpen = false                                   // opened by a click on the title: “Edit Film Credits” is open
    @EnvironmentObject var model: AppModel
    @AppStorage("soundOffsetFrames") private var soundOffsetFrames = 0      // scrub playback: sound ahead (+) or behind (−) the picture, in frames

    private func header(_ t: String) -> some View {
        Text(t.uppercased()).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsSection("Cut detection", key: "settings.cut") {
                HStack {
                    Spacer()
                    Button { HelpWindow.show() } label: { Label("Help", systemImage: "questionmark.circle") }
                        .buttonStyle(.plain).font(.caption).foregroundStyle(.secondary)
                        .help("How Change, Area, Spike and Min. gap work, and how to check a single still")
                }
                ParamSlider(title: "Change", value: $model.params.threshold, range: 0.02...0.6, fmt: "%.2f",
                            help: "Minimum average change of the image. Higher = fewer cuts.")
                ParamSlider(title: "Area", value: $model.params.coverage, range: 0...1, fmt: "%.2f",
                            help: "How much of the frame must change. Cuts between shots that share a big sky or wall change only part of the frame, so keep this low (about 0.25). Raise it to ignore partial movement.")
                ParamSlider(title: "Spike", value: $model.params.spike, range: 1...30, fmt: "%.1f",
                            help: "How abrupt the change is: a cut is one single spike, movement lasts several frames. This is the main difference between a cut and movement. Higher = movement is ignored.")
                ParamSlider(title: "Min. gap",
                            value: Binding(get: { model.params.minGap * model.fpsValue },
                                           set: { model.params.minGap = $0 / model.fpsValue }),
                            range: 0...(5 * model.fpsValue), fmt: "%.0f fr",
                            help: "Hits closer together than this many frames are merged into one (the strongest is kept).")
                HStack {
                    Button("Check shots…") { model.openShotCheck() }
                        .disabled(model.shots.isEmpty || model.busy)
                        .help("Lists every shot with its start and end timecode and points out long stretches without a cut.")
                    Button("Sensitive") { model.params = CutParams() }
                        .help("The basic setting: Spike 1.2. Also finds cuts next to strong movement or blur.")
                    Button("Regular") { model.params = CutParams(); model.params.spike = 4.0 }
                        .help("Spike 4.0: stricter, ignores more movement. Finds fewer false cuts, but may miss cuts next to movement.")
                    Button("Re-analyze") { model.reanalyze() }
                        .disabled(model.busy || model.input == nil)
                        .help("Runs the analysis again. Without this, a film that was analysed before opens instantly from the saved result.")
                }
            }
            Divider()
            SettingsSection("Export", key: "settings.export") {
                Toggle("PDF contact sheet (A4 landscape)", isOn: $model.makePDF)
                Toggle("Stills", isOn: $model.makeStills)
                if model.makeStills {
                    Picker("Image format", selection: $model.output) {
                        ForEach([OutputKind.png, .jpg]) { Text($0.label).tag($0) }
                    }
                    .padding(.leading, 18)
                }
                Stepper("Offset: \(model.offsetFrames) frames", value: $model.offsetFrames, in: 0...24)
                if model.makePDF {
                    Toggle("Montage View", isOn: $model.pdfMontage)
                        .help("Every cut on a card with the frame before and after it and its number and timecode, like the Montage view of the film strip (28 cuts per page instead of 56).")
                    Toggle("Palette", isOn: $model.pdfBarcode)
                        .help("The PDF starts with a title page: the poster of the film (from “Look up online”), the credits and, if this is on, the colour palette of the film. Without a poster there is no title page.")
                }
                if model.info?.isHDROrLog == true {
                    Toggle("Brighten preview", isOn: $model.boostPreview)
                        .help("HDR/log footage looks flat. Brightening only affects the preview, never the export.")
                }
                HStack {
                    Button("Output Folder…") { model.chooseOutputFolder() }
                    Text(model.outDir?.path ?? "–").font(.caption).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                }
            }
            Divider()
            SettingsSection("Playback", key: "settings.playback") {
                Stepper("Sound offset: \(soundOffsetFrames > 0 ? "+" : "")\(soundOffsetFrames) frames",
                        value: $soundOffsetFrames, in: -24...48)
                    .help("Sound too late: raise the value. Sound too early: lower it. Takes effect the next time you press play in the scrub window.")
                Toggle("Cinema Mode: full resolution", isOn: $model.cinemaFull)
                    .help("Cinema Mode shows the picture as wide as your screen (up to the size of the film) instead of 1600 px. Sharper, but it needs much more computing power: with a 4K film or an older Mac the picture may stutter.")
            }
            Divider()
            SettingsSection("Updates", key: "settings.updates") {
                Toggle("Check for new releases at startup", isOn: $model.checkUpdates)
                    .help("Asks GitHub once when CineBlink starts whether a newer version exists. Nothing about you or your films is sent. You can always use CineBlink ▸ Check for Updates….")
            }
            Divider()
            SettingsSection("Music", key: "settings.music") {
                Toggle("Read the music after the cuts", isOn: $model.readMusic)
                    .help("When the cuts are done, CineBlink reads the film's sound and finds the passages with music (macOS sound classifier, about a minute per hour of film). Off: only when you switch on “Music” in the scrub window.")
                HStack { Text("Music above"); Slider(value: $model.musicThreshold, in: 0.2...0.9); Text("\(Int(model.musicThreshold * 100)) %").monospacedDigit().frame(width: 44) }
                HStack { Text("Minimum length"); Slider(value: $model.musicMinLength, in: 1...20); Text("\(Int(model.musicMinLength)) s").monospacedDigit().frame(width: 44) }
                HStack { Text("Close gaps up to"); Slider(value: $model.musicBridge, in: 0...10); Text("\(Int(model.musicBridge)) s").monospacedDigit().frame(width: 44) }
                Text("Score and music played in the scene (radio, band) cannot be told apart. Quiet music under dialogue is found less reliably. Once you open the music list, it is your list: these limits only apply again with “Detect Again” there.")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Export Music List (CSV)") { model.exportMusicCSV() }
                    .disabled(model.musicTrack == nil)
                Button("Edit Music List") { model.openMusicList() }
                    .disabled(model.musicTrack == nil)
                    .help("Opens the music cue list in a window of its own: title, composer, label and more for every passage, and the times. It is also the table of the CSV export.")
                if let p = model.musicProgress { Text("Reading the sound… \(Int(p * 100)) %").font(.caption) }
                else if let m = model.musicMessage { Text(m).font(.caption).foregroundStyle(.secondary) }
            }
            Divider()
            SettingsSection("Subtitles", key: "settings.subtitles") {
                Picker("Show", selection: Binding<String>(
                    get: { model.subtitleName == nil ? "none" : (model.subtitleOriginTrack.map { "track-\($0)" } ?? "file") },
                    set: { v in
                        if v == "none" { model.clearSubtitles() }
                        else if v.hasPrefix("track-"), let n = Int(v.dropFirst(6)) { Task { await model.useSubtitleTrack(n) } }
                    })) {
                    Text("No subtitles").tag("none")
                    ForEach(model.subtitleTracks) { Text($0.label).tag("track-\($0.id)") }
                    if let name = model.subtitleName, model.subtitleOriginFile != nil { Text(name).tag("file") }
                }
                HStack {
                    Button("Load subtitle file…") { model.chooseSubtitleFile() }
                    Toggle("Also burn into exported stills", isOn: $model.subtitlesOnStills)
                        .help("Off: stills and the PDF stay clean, in the original image. On: the subtitles are drawn into exported stills, favorites and the PDF.")
                }
                if let m = model.subtitleMessage {
                    Text(m).font(.caption).foregroundColor(.orange).fixedSize(horizontal: false, vertical: true)
                }
                Text("Subtitles are shown in the scrub window. Subtitles that are already part of the picture cannot be removed.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            SettingsSection("Edit Film Credits", key: "settings.credits", isOpen: creditsOpen) {
                Toggle("Print credits on the PDF", isOn: $model.printCredits)
                Group {
                    HStack {
                        TextField("Title", text: $model.credits.title)
                        TextField("Year", text: $model.credits.year).frame(width: 60)
                    }
                    TextField("Director", text: $model.credits.director)
                    TextField("DOP", text: $model.credits.dop)
                    TextField("Editor", text: $model.credits.editor)
                    TextField("Composer", text: $model.credits.composer)
                    TextField("Lenses (type them in)", text: $model.credits.lenses)
                }
                .textFieldStyle(.roundedBorder)
                TMDBNotice()
                Button(model.lookingUp ? "Looking up…" : "Look up online") { model.lookUpCredits() }
                    .disabled(model.lookingUp || model.credits.title.isEmpty)
                    .help("Asks TMDB (else Wikidata) for year, director, DOP, editor, composer and the posters. Only title and year are sent.")
                Button("Search lenses on Google…") {
                    let q = ("\"" + model.credits.title + "\" " + model.credits.year + " film camera lenses cinematographer")
                        .addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
                    if let u = URL(string: "https://www.google.com/search?q=" + q) { NSWorkspace.shared.open(u) }
                }
                .disabled(model.credits.title.isEmpty)
                .help("Opens a Google search in your browser. Interviews and the American Cinematographer often name the lenses.")
                Button("Find lenses on IMDb…") {
                    let q = (model.credits.title + " " + model.credits.year).addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
                    if let u = URL(string: "https://www.imdb.com/find/?s=tt&q=" + q) { NSWorkspace.shared.open(u) }
                }
                .disabled(model.credits.title.isEmpty)
                .help("Opens IMDb in your browser. Open the film, then “Technical specifications” shows camera and lenses. Copy them into the field above.")
            }
        }
        .padding(18)
        .frame(width: 400)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

/// A settings section that opens and closes (and remembers it).
private struct SettingsSection<Content: View>: View {
    let title: String
    @State private var open: Bool
    let content: Content
    init(_ title: String, key: String, isOpen: Bool = false, @ViewBuilder content: () -> Content) {
        self.title = title
        _open = State(initialValue: isOpen)
        self.content = content()
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button { withAnimation(.easeInOut(duration: 0.15)) { open.toggle() } } label: {
                HStack(spacing: 6) {
                    Image(systemName: open ? "chevron.down" : "chevron.right").font(.system(size: 9, weight: .bold)).frame(width: 10)
                    Text(title.uppercased()).font(.caption.weight(.semibold))
                    Spacer()
                }
                .foregroundStyle(.secondary).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if open { content }
        }
    }
}

struct ParamSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let fmt: String
    let help: String
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(title).font(.caption)
                Spacer()
                Text(String(format: fmt, value)).font(.caption).monospacedDigit().foregroundStyle(.secondary)
            }
            Slider(value: $value, in: range)
        }
        .help(help)
    }
}

struct StatusBar: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        HStack(spacing: 14) {
            if let p = model.progress {
                ProgressView(value: p).frame(width: 160)
            }
            Text(model.status).font(.caption).lineLimit(1).truncationMode(.middle)
            Spacer()
            if let info = model.info {
                Text(info.summary).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .padding(.horizontal, 24).padding(.vertical, 7)
    }
}

// MARK: - Grid

struct CutGrid: View {
    @EnvironmentObject var model: AppModel
    private let cols = [GridItem(.adaptive(minimum: 200, maximum: 280), spacing: 12)]

    var body: some View {
        Group { content }
            .background(GeometryReader { g in
                Color.clear
                    .onAppear { model.updateColumns(width: g.size.width) }
                    .onChange(of: g.size.width) { model.updateColumns(width: $0) }
            })
    }

    @ViewBuilder private var content: some View {
        if model.candidates.isEmpty {
            VStack(spacing: 8) {
                Image(systemName: "film").font(.system(size: 44)).foregroundStyle(.secondary)
                Text("Drop a film or a project here").foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if model.displayed.isEmpty {
            Text("Nothing is selected yet. Tick the circle of the shots you like, or switch “Only selected” off.")
                .foregroundStyle(.secondary).padding(30).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVGrid(columns: cols, spacing: 12) {
                        ForEach(model.displayed) { c in Cell(c: c).id(c.id) }
                    }.padding(12)
                }
                .onChange(of: model.selected) { id in
                    if let id { withAnimation { proxy.scrollTo(id) } }
                }
                .onChange(of: model.playheadShot) { id in
                    // the scrubber moved into another shot: show its still in the browser
                    if let id { withAnimation { proxy.scrollTo(id, anchor: .center) } }
                }
            }
        }
    }
}

struct Cell: View {
    @EnvironmentObject var model: AppModel
    let c: Candidate
    @State private var image: NSImage?
    @State private var hover = false
    @State private var saved = false

    private var chosen: Bool { model.chosen.contains(c.id) }
    private var isSelected: Bool { model.selection.contains(c.id) }
    private var isPlayhead: Bool { model.playheadShot == c.id }

    var body: some View {
        VStack(spacing: 4) {
            ZStack(alignment: .topTrailing) {
                Group {
                    if let image {
                        Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
                    } else {
                        Rectangle().fill(Color.gray.opacity(0.2)).aspectRatio(16 / 9, contentMode: .fit)
                            .overlay(ProgressView().controlSize(.small))
                    }
                }
                .saturation(model.isDimmed(c.id) ? 0 : 1).opacity(model.isDimmed(c.id) ? 0.33 : 1)
                .overlay(RoundedRectangle(cornerRadius: 3)
                    .stroke(Theme.selection, lineWidth: isSelected ? 2 : 0))
                .overlay(RoundedRectangle(cornerRadius: 3)
                    .stroke(Color.orange, lineWidth: isPlayhead ? 3 : 0).padding(isSelected ? 4 : 0))
                .overlay(alignment: .topLeading) {
                    if isPlayhead {
                        Text("now").font(.caption2.bold()).padding(.horizontal, 5).padding(.vertical, 1)
                            .background(Color.orange).foregroundColor(.black).cornerRadius(3).padding(6)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if hover || saved {
                        Button {
                            Task {
                                saved = await model.quickExport(c, .still)
                                try? await Task.sleep(nanoseconds: 1_600_000_000)
                                saved = false
                            }
                        } label: {
                            Image(systemName: saved ? "checkmark" : "square.and.arrow.down")
                                .font(.system(size: 12, weight: .semibold)).foregroundColor(.white)
                                .padding(7).background(Circle().fill(saved ? Color.green : Color.black.opacity(0.65)))
                        }
                        .buttonStyle(.plain).padding(6)
                        .help("Export only this shot's still to the output folder")
                    }
                }
                Button { model.toggle(c) } label: {
                    Image(systemName: chosen ? "checkmark.circle.fill" : "circle")
                        .font(.title3).padding(5)
                        .foregroundStyle(chosen ? Theme.selection : Color.secondary)
                }.buttonStyle(.plain)
            }
            HStack {
                Text(model.tc(c.time)).monospacedDigit()
                Spacer()
                Text(c.isFirst ? "Start" : c.isManual ? "Manual" : String(format: "Δ%.2f · %d%%", c.score, Int(c.coverage * 100))).foregroundStyle(.secondary)
            }.font(.caption)
            if let camera = model.cameraLabel(c.id) {
                HStack { Text(camera).foregroundStyle(.secondary); Spacer() }.font(.caption)
            }
        }
        .onHover { hover = $0 }
        .contentShape(Rectangle())
        .contextMenu { QuickExportMenu(c: c) }
        .onTapGesture(count: 2) { model.openScrubber(for: c) }
        .onTapGesture {
            let f = NSEvent.modifierFlags
            model.click(c, shift: f.contains(.shift), command: f.contains(.command))
            // an open scrubber goes along with a plain click, so the film can be checked shot by shot from the browser
            if !f.contains(.shift) && !f.contains(.command) {
                ScrubberWindow.current?.model.jump(to: c.isFirst ? 0 : c.time)
            }
        }
        .task(id: "\(c.id)-\(model.previewGeneration)") {
            image = await model.preview(for: c, width: 480)
        }
    }
}

// MARK: - Detail

struct Detail: View {
    @EnvironmentObject var model: AppModel
    var showStats = false
    @State private var after: NSImage?
    @State private var before: NSImage?

    private var cand: Candidate? { model.candidates.first { $0.id == model.selected } }

    private func frame(_ img: NSImage?, _ label: String, time: Double, maxWidth: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Group {
                if let img { Image(nsImage: img).resizable().aspectRatio(contentMode: .fit) }
                else { Rectangle().fill(Color.gray.opacity(0.2)).aspectRatio(16 / 9, contentMode: .fit)
                    .overlay(ProgressView().controlSize(.small)) }
            }
            .overlay(alignment: .bottomTrailing) {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .padding(5).background(.black.opacity(0.5)).foregroundColor(.white).padding(4)
            }
            .onTapGesture { model.openScrubber(at: time) }
            .help("Click to scrub through the film from here")
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: maxWidth)
    }

    var body: some View {
        GeometryReader { geo in
        // both pictures and the text must fit under each other: the pictures are only as wide as the height allows
        let aspect = CGFloat(max(0.5, min(4, model.info?.displayAspect ?? 16.0 / 9)))
        let pictures: CGFloat = (cand?.isFirst ?? false) ? 1 : 2
        let imgWidth = max(240, min(1000, geo.size.width - 32, (geo.size.height - 250) / pictures * aspect))
        ScrollView {
        VStack(spacing: 0) {
        if showStats {
            StatsView(app: model)
            Divider()
        }
        VStack(alignment: .leading, spacing: 10) {
            if let c = cand {
                let fps = model.info?.fps ?? 24
                if !c.isFirst { frame(before, "Before (last frame of the previous shot)", time: beforeTime(c, fps: fps), maxWidth: imgWidth) }
                frame(after, c.isFirst ? "First frame (export)" : "After (export frame)",
                      time: frameTime(c, offsetFrames: model.offsetFrames, fps: fps), maxWidth: imgWidth)
                Text(c.isFirst ? "First frame" : "Cut at \(model.tc(c.time))").font(.headline)
                if !c.isFirst && !c.isManual {
                    Text(String(format: "Change %.3f · Area %d %% · Spike %.1f", c.score, Int(c.coverage * 100), c.spike))
                        .font(.caption).foregroundStyle(.secondary)
                    Text("Similar before/after frames = not a real cut (e.g. hand movement). Space = remove/add, ← → = previous/next, ⇧-click = mark a range, ⌘-click = add one.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                CameraQualifier(c: c)
                HStack {
                    Button(model.chosen.contains(c.id) ? "Remove from export" : "Add to export") { model.toggle(c) }
                    Button("Favorite still") { model.addFavourite(for: c) }
                        .help("Keeps this still as a favorite (original resolution when exported)")
                }
                if model.info?.isHDROrLog == true {
                    Text("HDR/log: the preview is only a viewing aid. The export contains the unchanged original values.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .frame(width: imgWidth)
        .padding(12)
        .frame(maxWidth: .infinity)
        }
        }
        }
        .task(id: "\(model.selected ?? -1)-\(model.previewGeneration)") {
            after = nil; before = nil
            guard let c = cand else { return }
            async let a = model.preview(for: c, width: 900)
            async let b = c.isFirst ? nil : model.preview(for: c, width: 900, before: true)
            after = await a; before = await b
        }
    }
}
