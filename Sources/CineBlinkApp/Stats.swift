import SwiftUI
import AppKit
import CineBlinkCore

/// Analysis band above the shots: cutting rate over the film, moving vs. static camera, and the palette of the film.
private struct Bucket {
    var start = 0.0, end = 0.0
    var cuts = 0
    var still = 0.0, moving = 0.0, unknown = 0.0
    var lufs: Double?                 // loudness of the part (LUFS, momentary values averaged as power)
    var musicShare = 0.0              // share of the part with music
    var silentShare = 0.0             // share of the part below the silence limit
    var asl: Double?                  // average shot length around this part (s)
    var scale: Double?                // 0 (extreme long shot) ... 7 (extreme close-up), average of the measured shots
    var length: Double { max(end - start, 0.001) }
}

private enum StatsPage: String, CaseIterable, Identifiable {
    case palette = "Palette", cutting = "Cutting rate", camera = "Moving vs. static", loudness = "Loudness", music = "Music", sizes = "Sizes"
    case asl = "Average shot length", lengths = "Shot lengths", scale = "Shot scale"
    var id: String { rawValue }
}

private enum StatsGroup: String, CaseIterable, Identifiable {
    case image = "Image", montage = "Montage", sound = "Sound"
    var id: String { rawValue }
    var pages: [StatsPage] {
        switch self {
        case .image: return [.palette, .sizes, .scale]
        case .montage: return [.cutting, .asl, .lengths, .camera]
        case .sound: return [.loudness, .music]
        }
    }
}

struct StatsView: View {
    @ObservedObject var app: AppModel
    @State private var group: StatsGroup = .image
    @State private var seconds = 60.0                // length of one bar / point
    @State private var viewStart = 0.0               // zoom: first visible second
    @State private var viewSpan = 0.0                // zoom: visible seconds (0 = the whole film)
    @State private var picked: Int?
    @State private var palette: FilmPalette?
    @State private var barcodeStep = 5.0
    @State private var barcode: [RGB8] = []          // the colour of the film every few seconds, behind the montage charts
    @State private var shotPalette: FilmPalette?
    @State private var shotPaletteBusy = false
    @State private var silenceLimit = -50.0          // LUFS: below this it counts as silence

    private var duration: Double { max(app.info?.duration ?? app.shots.last.map { $0.start + $0.length } ?? 1, 1) }
    private var bucketSeconds: Double { seconds }
    private func hasChart(_ page: StatsPage) -> Bool {
        switch page {
        case .palette, .sizes, .lengths, .music: return false
        case .loudness: return app.musicTrack?.lufs != nil
        case .scale: return !app.shotFigure.isEmpty
        case .cutting, .camera, .asl: return true
        }
    }
    private var groupHasChart: Bool { group.pages.contains { hasChart($0) } }

    private var span: Double { viewSpan > 0 ? min(viewSpan, duration) : duration }
    private var start: Double { min(max(0, viewStart), max(0, duration - span)) }
    private var zoomed: Bool { span < duration - 0.5 }

    /// The bars / points that are in view (all of them when not zoomed).
    private var buckets: [Bucket] {
        let all = allBuckets
        guard zoomed else { return all }
        let v = all.filter { $0.end > start && $0.start < start + span }
        return v.isEmpty ? all : v
    }

    /// The middle of the selected shot(s) in seconds, nil without a selection.
    private var selectionCenter: Double? {
        let chosen = app.shots.filter { selectedIDs.contains($0.id) }
        guard let a = chosen.map({ $0.start }).min(), let b = chosen.map({ $0.start + $0.length }).max() else { return nil }
        return (a + b) / 2
    }

    /// Zoom with the buttons: the selected shot stays in the middle (the middle of the view without a selection).
    private func zoomOnSelection(by factor: Double) {
        let minSpan = max(bucketSeconds * 6, 20)
        let newSpan = min(duration, max(minSpan, span / factor))
        let c = selectionCenter ?? (start + span / 2)
        viewSpan = newSpan
        viewStart = min(max(0, c - newSpan / 2), max(0, duration - newSpan))
        picked = nil
    }

    /// The selected shot with some room around it (at least a minute).
    private func zoomToSelectedShot() {
        let chosen = app.shots.filter { selectedIDs.contains($0.id) }
        guard let a = chosen.map({ $0.start }).min(), let b = chosen.map({ $0.start + $0.length }).max() else { return }
        let newSpan = min(duration, max(bucketSeconds * 8, 60, (b - a) * 3))
        viewSpan = newSpan
        viewStart = min(max(0, (a + b) / 2 - newSpan / 2), max(0, duration - newSpan))
        picked = nil
    }

    private func zoom(by factor: Double, focus: Double) {
        let minSpan = max(bucketSeconds * 6, 20)
        let newSpan = min(duration, max(minSpan, span / max(factor, 0.01)))
        let rel = (focus - start) / max(span, 0.001)
        viewSpan = newSpan
        viewStart = min(max(0, focus - rel * newSpan), max(0, duration - newSpan))
        picked = nil
    }

    private func pan(bySeconds d: Double) { viewStart = min(max(0, start + d), max(0, duration - span)); viewSpan = span; picked = nil }

    private var allBuckets: [Bucket] {
        let size = bucketSeconds
        let n = max(1, Int((duration / size).rounded(.up)))
        var out = (0..<n).map { Bucket(start: Double($0) * size, end: min(duration, Double($0 + 1) * size)) }
        for s in app.shots {
            if s.number > 1 { let i = min(n - 1, max(0, Int(s.start / size))); out[i].cuts += 1 }
            let a = s.start, b = max(s.start + s.length, a + 0.001)
            let move = app.camera(s.id)
            var i = max(0, min(n - 1, Int(a / size)))
            while i < n && out[i].start < b {
                let inside = min(b, out[i].end) - max(a, out[i].start)
                if inside > 0 {
                    switch move {
                    case .some(.still): out[i].still += inside
                    case .some(.moving): out[i].moving += inside
                    case .none: out[i].unknown += inside
                    }
                }
                i += 1
            }
        }
        if let t = app.musicTrack, let l = t.lufs, !l.isEmpty {
            for i in 0..<n {
                let a = max(0, Int(out[i].start / t.step)), e = min(l.count, Int((out[i].end / t.step).rounded(.up)))
                if a < e {
                    let power = l[a..<e].reduce(0.0) { $0 + pow(10, Double(max($1, -70)) / 10) } / Double(e - a)
                    out[i].lufs = 10 * log10(max(power, 1e-9))
                }
                var inside = 0.0
                for p in app.musicParts where p.end > out[i].start && p.start < out[i].end {
                    inside += min(out[i].end, p.end) - max(out[i].start, p.start)
                }
                out[i].musicShare = min(1, inside / out[i].length)
                if a < e { out[i].silentShare = Double(l[a..<e].filter { Double($0) < silenceLimit }.count) / Double(e - a) }
            }
        }
        // average shot length: the shots that start within two points before and after
        for i in 0..<n {
            let a = out[max(0, i - 2)].start, z = out[min(n - 1, i + 2)].end
            let near = app.shots.filter { $0.start >= a && $0.start < z }
            if !near.isEmpty { out[i].asl = near.reduce(0) { $0 + $1.length } / Double(near.count) }
        }
        // shot scale: the measured shots, by their length (inserts have no place on the scale)
        if !app.shotFigure.isEmpty {
            var sum = [Double](repeating: 0, count: n), wt = [Double](repeating: 0, count: n)
            for s in app.shots {
                guard let z = app.shotSize(s), let k = ShotSize.allCases.firstIndex(of: z), z != .insert else { continue }
                let a = s.start, b = max(s.start + s.length, a + 0.001)
                var i = max(0, min(n - 1, Int(a / size)))
                while i < n && out[i].start < b {
                    let inside = min(b, out[i].end) - max(a, out[i].start)
                    if inside > 0 { sum[i] += Double(k) * inside; wt[i] += inside }
                    i += 1
                }
            }
            for i in 0..<n where wt[i] > 0 { out[i].scale = sum[i] / wt[i] }
        }
        return out
    }

    var body: some View {
        // the tabs and the zoom controls stay at the top while the pages scroll underneath
        LazyVStack(alignment: .leading, spacing: 10, pinnedViews: [.sectionHeaders]) {
            Section(header: VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                WideSegments(items: StatsGroup.allCases, title: { $0.rawValue }, selection: $group)
                Button { app.statsExpanded.toggle() } label: {
                    Image(systemName: app.statsExpanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 13)).padding(.vertical, 6).padding(.horizontal, 8)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Color(white: 0.2)))
                }
                .buttonStyle(.plain)
                .help(app.statsExpanded ? "Back to the film strip" : "Large view: the analysis replaces the film strip")
            }
            if groupHasChart {
                HStack {
                    Text("Points per").foregroundStyle(.secondary)
                    Picker("", selection: Binding(get: { seconds }, set: { seconds = $0; picked = nil })) {
                        ForEach([5.0, 10, 30, 60, 120, 300, 600, 900, 1800], id: \.self) { Text($0 < 60 ? "\(Int($0)) s" : "\(Int($0 / 60)) min").tag($0) }
                    }.labelsHidden().fixedSize()
                    Spacer()
                    Button("−") { zoomOnSelection(by: 0.5) }.help("Zoom out (around the selected shot)")
                    Button("+") { zoomOnSelection(by: 2) }.help("Zoom in on the selected shot")
                    Button("This shot") { zoomToSelectedShot() }.disabled(selectedIDs.isEmpty).help("Zoom to the selected shot with room around it")
                    Button("Fit") { viewSpan = 0; viewStart = 0; picked = nil }.disabled(!zoomed).help("Show the whole film")
                }
                .controlSize(.small)
            }
            }
            .padding(.top, 4).padding(.bottom, 8)
            .background(Color(white: 0.11))) {
            if app.shots.count < 2 {
                Text("Analyse a film first.").foregroundStyle(.secondary)
            } else {
                ForEach(group.pages) { pg in
                    sectionHeader(pg.rawValue, first: pg == group.pages.first)
                    pageContent(pg)
                }
            }
            }
        }
        .padding(12)
        .background(Color(white: 0.11))
        .environment(\.colorScheme, .dark)
        .onAppear { if group != .sound { app.startPalette() }; if group == .image { app.loadCachedSizes() } }
        .onChange(of: selectedIDs) { _ in
            // zoomed in: follow the selection (when it leaves the view, the view moves to it)
            guard zoomed, let c = selectionCenter, c < start || c > start + span else { return }
            viewSpan = span
            viewStart = min(max(0, c - span / 2), max(0, duration - span))
            picked = nil
        }
        .onChange(of: group) {
            if $0 != .sound { app.startPalette() }        // the palette also colours the background of the montage charts
            if $0 == .image { app.loadCachedSizes() }
            if $0 == .sound { app.wantMusic() }          // the sound is read (once) when the loudness is asked for
        }
        .task(id: "\(group == .image)-\(selectedIDs.sorted())-\(app.shots.count)") {
            guard group == .image, !selectedIDs.isEmpty else { shotPalette = nil; return }
            shotPaletteBusy = true
            let ids = selectedIDs
            let result = await app.palette(ofShots: ids)
            if ids == selectedIDs { shotPalette = result }
            shotPaletteBusy = false
        }
        .task(id: app.paletteSamples?.lab.count ?? 0) {
            guard let smp = app.paletteSamples else { palette = nil; barcode = []; return }
            barcode = filmBarcode(smp)
            barcodeStep = smp.step
            palette = await Task.detached { makePalette(smp) }.value
        }
    }

    /// A title bar with a blue edge, so that the parts of a group stand apart.
    private func sectionHeader(_ title: String, first: Bool) -> some View {
        HStack {
            Text(title.uppercased()).font(.system(size: 12, weight: .semibold)).tracking(0.6).foregroundColor(.white)
            Spacer()
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 5).fill(Color(white: 0.21)))
        .overlay(HStack { Rectangle().fill(Color(red: 0.55, green: 0.75, blue: 1.0)).frame(width: 3); Spacer() }.clipShape(RoundedRectangle(cornerRadius: 5)))
        .padding(.top, first ? 4 : 18)
    }

    @ViewBuilder private func pageContent(_ pg: StatsPage) -> some View {
        if pg != .loudness { sidePanel(pg) }
        if hasChart(pg) { chartBlock(pg) }
        if pg == .loudness { sidePanel(pg) }
    }

    @ViewBuilder private func chartBlock(_ page: StatsPage) -> some View {
        let b = buckets
        Canvas { ctx, size in draw(ctx, size, b, page) }
            .frame(height: app.statsExpanded ? 360 : 170)
            .background(Color.black.opacity(0.85)).cornerRadius(4)
            .overlay(ChartInput(
                onPick: { f in
                    let i = Int(f * Double(b.count))
                    guard f >= 0, f <= 1, i >= 0, i < b.count else { picked = nil; return }
                    if picked != i { picked = i; goTo(b[i]) }
                },
                onZoom: { factor, f in zoom(by: factor, focus: start + f * span) },
                onPan: { f in pan(bySeconds: -f * span) },
                onDouble: { f in                                           // double click: the scrub window at that moment
                    guard let a = b.first?.start, let z = b.last?.end else { return }
                    app.openScrubber(at: a + min(1, max(0, f)) * (z - a))
                }))
        readout(b, page)
        if page == .loudness {
            Text("Orange = music (limits in Settings ▸ Music). White marks = silence.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    /// The shots the palette of the selection is made for: the marked shots, else the one shown in the detail.
    private var selectedIDs: Set<Int> {
        if !app.selection.isEmpty { return app.selection }
        return app.selected.map { [$0] } ?? []
    }

    private var selectionTitle: String {
        let ids = selectedIDs
        let chosen = app.shots.filter { ids.contains($0.id) }.sorted { $0.start < $1.start }
        guard let first = chosen.first, let last = chosen.last else { return "SELECTED" }
        if chosen.count == 1 {
            return "SELECTED SHOT #\(first.number) · \(app.tc(first.start)) – \(app.tc(first.start + first.length))"
        }
        return "SELECTED: \(chosen.count) SHOTS · \(app.tc(first.start)) – \(app.tc(last.start + last.length))"
    }

    /// Selects the first shot that starts in this part of the film (the shot it begins in, if none starts there).
    private func goTo(_ x: Bucket) {
        let shot = app.shots.first(where: { $0.start >= x.start && $0.start < x.end })
            ?? app.shots.last(where: { $0.start <= x.start })
        if let s = shot { app.select(s.id) }
    }

    // MARK: left side

    @ViewBuilder private func sidePanel(_ page: StatsPage) -> some View {
        switch page {
        case .cutting: summary
        case .camera: cameraPanel
        case .palette: palettePanel
        case .loudness: loudnessPanel
        case .music: musicPanel
        case .sizes: sizesPanel
        case .asl: aslPanel
        case .scale: scalePanel
        case .lengths: lengthsPanel
        }
    }

    @ViewBuilder private var summary: some View {
        let shots = app.shots
        let lengths = shots.map { $0.length }.sorted()
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 22) {
                stat("Shots", "\(shots.count)")
                stat("Cuts / min", String(format: "%.1f", Double(shots.count - 1) / (duration / 60)))
                stat("Average shot", String(format: "%.1f s", duration / Double(shots.count)))
            }
            HStack(alignment: .top, spacing: 22) {
                stat("Median shot", String(format: "%.1f s", lengths[lengths.count / 2]))
                stat("Shortest", String(format: "%.1f s", lengths.first ?? 0))
                stat("Longest", String(format: "%.0f s", lengths.last ?? 0))
            }
            Text("Curve: cuts per minute in that part of the film. Dashed line: average of the whole film. Based on the current shot list: if you change the cut sensitivity in the main window or merge shots, these numbers change too.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func lengthColor(_ k: Int) -> Color {
        let v: UInt32 = [0x440154, 0x414487, 0x2A788E, 0x22A884, 0x7AD151, 0xBBDF27, 0xFDE725][min(k, 6)]
        return Color(.sRGB, red: Double((v >> 16) & 255) / 255, green: Double((v >> 8) & 255) / 255, blue: Double(v & 255) / 255, opacity: 1)
    }

    /// The shot lengths like the sizes: the film in the colour of the length class of every shot, and a row per class with Select.
    @ViewBuilder private var lengthsPanel: some View { lengthTable(app.shots) }

    @ViewBuilder private func lengthTable(_ shots: [Shot]) -> some View {
        let total = max(shots.reduce(0) { $0 + $1.length }, 0.001)
        VStack(alignment: .leading, spacing: 8) {
            Canvas { ctx, size in
                for s in shots {
                    let x0 = CGFloat(s.start / duration) * size.width, x1 = CGFloat((s.start + s.length) / duration) * size.width
                    ctx.fill(Path(CGRect(x: x0, y: 0, width: max(1, x1 - x0), height: size.height)), with: .color(lengthColor(ShotLengthClass.index(s.length))))
                }
            }
            .frame(height: 22).cornerRadius(3)
            ForEach(Array(ShotLengthClass.names.enumerated()), id: \.offset) { k, name in
                let list = shots.filter { ShotLengthClass.index($0.length) == k }
                HStack(spacing: 8) {
                    Rectangle().fill(lengthColor(k)).frame(width: 10, height: 10).cornerRadius(2)
                    Text(name).font(.callout).lineLimit(1).frame(width: 110, alignment: .leading)
                    Text("\(list.count) shots").font(.callout.monospacedDigit()).frame(width: 70, alignment: .trailing)
                    Text("\(Int((Double(list.count) / Double(max(shots.count, 1)) * 100).rounded())) %").font(.callout.monospacedDigit()).frame(width: 42, alignment: .trailing)
                    Text("\(Int((list.reduce(0) { $0 + $1.length } / total * 100).rounded())) % of time").font(.caption.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1).fixedSize()
                    Spacer()
                    Button(app.lengthFilter == k ? "Showing" : "Select") {
                        app.selectShots(Set(list.map { $0.id }))
                        app.lengthFilter = app.lengthFilter == k ? nil : k
                    }.controlSize(.small).disabled(list.isEmpty)
                        .help("Selects these shots and greys out all the others in the browser and strip. Click again to show everything.")
                }
            }
            let veryShort = shots.filter { $0.length < 1 }.count
            if Double(veryShort) / Double(max(shots.count, 1)) >= 0.1 {
                Text("\(veryShort) shots are shorter than one second. In a fast montage that can be right, but flash frames, fast camera moves and light changes are often taken for cuts. Select them and look: a wrong cut can be taken out with “Merge with Previous Shot” (right-click), and a higher cut sensitivity in Settings ▸ Cut detection finds fewer cuts. CineBlink does not change the settings by itself, because it cannot tell a real fast cut from a false one.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder private var aslPanel: some View {
        let shots = app.shots
        let third = duration / 3
        let avg = { (a: Double, z: Double) -> String in
            let s = shots.filter { $0.start >= a && $0.start < z }
            return s.isEmpty ? "–" : String(format: "%.1f s", s.reduce(0) { $0 + $1.length } / Double(s.count))
        }
        VStack(alignment: .leading, spacing: 8) {
            let lengths = shots.map { $0.length }.sorted()
            let pct = { (p: Double) -> String in
                guard !lengths.isEmpty else { return "–" }
                return String(format: "%.1f s", lengths[min(lengths.count - 1, Int((Double(lengths.count - 1) * p).rounded()))])
            }
            HStack(alignment: .top, spacing: 16) {
                stat("Whole film", String(format: "%.1f s", duration / Double(max(shots.count, 1))))
                stat("First third", avg(0, third))
                stat("Middle third", avg(third, 2 * third))
                stat("Last third", avg(2 * third, duration + 1))
                stat("25 % under", pct(0.25))
                stat("Median", pct(0.5))
            }
            Text("Average shot length (ASL): the mean length of the shots around each point (two points before and after). The reverse of the cutting rate: long shots = a calm part, short shots = a fast one.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var scalePanel: some View {
        if app.shotFigure.isEmpty {
            Text("Measure the shot sizes first (Sizes above, experimental): this curve shows how close the film is to its characters over time.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        } else {
            let third = duration / 3
            let avg = { (a: Double, z: Double) -> String in
                var sum = 0.0, wt = 0.0
                for s in app.shots where s.start >= a && s.start < z {
                    guard let sz = app.shotSize(s), sz != .insert, let k = ShotSize.allCases.firstIndex(of: sz) else { continue }
                    sum += Double(k) * s.length; wt += s.length
                }
                return wt > 0 ? scaleName(sum / wt) : "–"
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top, spacing: 22) {
                    stat("First third", avg(0, third))
                    stat("Middle third", avg(third, 2 * third))
                    stat("Last third", avg(2 * third, duration + 1))
                }
                Text("Average shot size over the film (by the length of the shots; inserts are left out): high = close-ups, low = wide shots. XL = extreme long, Full = full shot, Cowg. = cowgirl shot, CU = close-up, XCU = extreme close-up. Based on the experimental measurement.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func stat(_ title: String, _ value: String, note: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title.uppercased()).font(.system(size: 10, weight: .semibold)).tracking(0.4).foregroundStyle(.secondary)
            Text(value).font(.title3.monospacedDigit())
            if let note { Text(note).font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
        }
    }

    private func cameraTotals() -> (Double, Double, Double, Int, Int, Int) {
        var s = 0.0, m = 0.0, u = 0.0
        var ns = 0, nm = 0, nu = 0
        for sh in app.shots {
            switch app.camera(sh.id) {
            case .some(.still): s += sh.length; ns += 1
            case .some(.moving): m += sh.length; nm += 1
            case .none: u += sh.length; nu += 1
            }
        }
        return (s, m, u, ns, nm, nu)
    }

    @ViewBuilder private var cameraPanel: some View {
        let (s, m, u, ns, nm, nu) = cameraTotals()
        let total = max(s + m + u, 0.001)
        VStack(alignment: .leading, spacing: 4) {
            Text("Static: \(ns) shots · \(Int((s / total * 100).rounded())) % of the time").font(.callout)
            Text("Moving: \(nm) shots · \(Int((m / total * 100).rounded())) % of the time").font(.callout)
            if nu > 0 { Text("Too short to tell: \(nu) shots").font(.callout).foregroundStyle(.secondary) }
            Text("The curve shows how much of every part of the film the camera moves (100 % = all the time).")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    /// The music of the film: the loudness in the colours of the shots with the passages, like the lane of the scrub window, and the cue list.
    @ViewBuilder private var musicPanel: some View {
        if app.musicTrack != nil {
            // the cue list is only made when the music list is opened first: until then the detected passages stand for it
            let cues = app.musicCues.isEmpty ? app.musicParts.map { MusicCue(start: $0.start, end: $0.end) }
                                             : app.musicCues.sorted { $0.start < $1.start }
            let musicTime = app.musicParts.reduce(0) { $0 + $1.end - $1.start }
            VStack(alignment: .leading, spacing: 10) {
                Canvas { ctx, size in
                    drawMusicLane(ctx, size, app: app, viewStart: 0, span: duration, duration: duration,
                                  position: app.selected.flatMap { id in app.shots.first { $0.id == id }?.start })
                }
                .frame(height: app.statsExpanded ? 260 : 150)
                .background(Color.black.opacity(0.85)).cornerRadius(4)
                .overlay(ChartInput(
                    onPick: { f in
                        guard f >= 0, f <= 1 else { return }
                        let t = f * duration
                        if let s = app.shots.last(where: { $0.start <= t }) { app.select(s.id) }
                    },
                    onZoom: { _, _ in },
                    onPan: { _ in },
                    onDouble: { f in app.openScrubber(at: min(1, max(0, f)) * duration) }))
                HStack(alignment: .top, spacing: 22) {
                    stat("Music", "\(Int((musicTime / duration * 100).rounded())) % · \(hms(musicTime))", note: "\(app.musicParts.count) passages")
                    stat("Cues", "\(cues.count)", note: app.musicCues.isEmpty ? "not edited yet" : nil)
                    Spacer()
                    Button("Music list") { app.openMusicList() }.help("Opens the music cue list: title, composer, label … for every passage")
                    Button("Export CSV") { app.exportMusicCSV() }.help("Saves the music cue list as a CSV file")
                }
                .controlSize(.small)
                Text("Loudness in the colours of the film, orange = music. Click: select the shot there. Double-click: open the scrub window there.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if !cues.isEmpty {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(cues) { c in
                            Button { app.openScrubber(at: c.start) } label: {
                                HStack(spacing: 10) {
                                    Text("\(app.tc(c.start)) – \(app.tc(c.end))").font(.system(.caption, design: .monospaced))
                                    Text(c.title.isEmpty ? "Untitled" : c.title).lineLimit(1)
                                        .foregroundColor(c.title.isEmpty ? Color(white: 0.5) : .white)
                                    Spacer()
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        } else if let p = app.musicProgress {
            HStack { ProgressView().controlSize(.small); Text("Reading the sound… \(Int(p * 100)) %").foregroundStyle(.secondary) }
        } else if let m = app.musicMessage {
            Text(m).foregroundStyle(.secondary)
        } else {
            Text(app.progress != nil ? "The sound is read after the cuts have been analysed." : "The sound of the film is read now…").foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var loudnessPanel: some View {
        if let t = app.musicTrack, t.lufs != nil {
            let b = allBuckets
            let ex = loudnessExtremes(b)
            let musicTime = app.musicParts.reduce(0) { $0 + $1.end - $1.start }
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 22) {
                    if let i = t.integrated { stat("Integrated", String(format: "%.1f LUFS", i)) }
                    if let r = t.lra { stat("Loudness range", String(format: "%.1f LU", r)) }
                    stat("Music", "\(Int((musicTime / duration * 100).rounded())) % · \(hms(musicTime))", note: "\(app.musicParts.count) passages")
                }
                HStack(alignment: .top, spacing: 22) {
                    if let hi = ex.loud { stat("Loudest part", String(format: "%.1f LUFS", b[hi].lufs ?? 0), note: app.tc(b[hi].start)) }
                    if let lo = ex.low { stat("Quietest part", String(format: "%.1f LUFS", b[lo].lufs ?? 0), note: app.tc(b[lo].start)) }
                }
                Divider()
                silencePanel
            }
        } else if let p = app.musicProgress {
            HStack { ProgressView().controlSize(.small); Text("Reading the sound… \(Int(p * 100)) %").foregroundStyle(.secondary) }
        } else if app.musicTrack != nil {
            HStack { ProgressView().controlSize(.small); Text("Measuring the loudness…").foregroundStyle(.secondary) }
        } else if let m = app.musicMessage {
            Text(m).foregroundStyle(.secondary)
        } else {
            Text(app.progress != nil ? "The sound is read after the cuts have been analysed." : "The sound of the film is read now…").foregroundStyle(.secondary)
        }
    }

    /// Stretches of at least one second whose loudness (momentary LUFS) stays below the limit.
    private func silences() -> [(start: Double, end: Double)] {
        guard let t = app.musicTrack, let l = t.lufs, !l.isEmpty else { return [] }
        var out: [(start: Double, end: Double)] = []
        var from: Int?
        for i in 0...l.count {
            let quiet = i < l.count && Double(l[i]) <= silenceLimit
            if quiet { if from == nil { from = i } }
            else if let f = from {
                let a = Double(f) * t.step, b = Double(i) * t.step
                if b - a >= 1 { out.append((start: a, end: min(b, duration))) }
                from = nil
            }
        }
        return out
    }

    @ViewBuilder private var silencePanel: some View {
        let list = silences()
        let total = list.reduce(0) { $0 + $1.end - $1.start }
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("SILENCE BELOW").font(.system(size: 10, weight: .semibold)).tracking(0.4).foregroundStyle(.secondary)
                Picker("", selection: $silenceLimit) {
                    ForEach([-40.0, -50, -60], id: \.self) { Text("\(Int($0)) LUFS").tag($0) }
                }.labelsHidden().fixedSize().controlSize(.small)
            }
            if list.isEmpty {
                Text("No silence of one second or more at this limit.").font(.callout).foregroundStyle(.secondary)
            } else {
                HStack(alignment: .top, spacing: 22) {
                    stat("Silences", "\(list.count)")
                    stat("In all", app.tc(total))
                    stat("Of the film", String(format: "%.1f %%", total / duration * 100))
                }
                Text("LONGEST").font(.system(size: 10, weight: .semibold)).tracking(0.4).foregroundStyle(.secondary)
                let longest = Array(list.sorted { $0.end - $0.start > $1.end - $1.start }.prefix(3))
                ForEach(0..<longest.count, id: \.self) { i in
                    let x = longest[i]
                    Button { app.openScrubber(at: x.start) } label: {
                        Text("\(app.tc(x.start))  ·  \(String(format: "%.1f s", x.end - x.start))").font(.system(.caption, design: .monospaced))
                    }.buttonStyle(.plain).foregroundColor(.white).help("Open the scrub window at the start of this silence")
                }
            }
        }
    }

    // MARK: shot sizes (experimental)

    /// The colours of the sizes, colour-blind safe (viridis): far = dark violet … close = yellow, the insert last.
    private func sizeColor(_ z: ShotSize) -> Color {
        let k = min(ShotSize.allCases.firstIndex(of: z) ?? 0, 9)
        let v: UInt32 = [0x440154, 0x482878, 0x3E4A89, 0x31688E, 0x26828E, 0x1F9E89, 0x35B779, 0x6DCD59, 0xB4DE2C, 0xFDE725][k]
        return Color(.sRGB, red: Double((v >> 16) & 255) / 255, green: Double((v >> 8) & 255) / 255, blue: Double(v & 255) / 255, opacity: 1)
    }

    @ViewBuilder private var sizesPanel: some View {
        let known = app.shots.compactMap { s in app.shotSize(s).map { (s, $0) } }
        VStack(alignment: .leading, spacing: 8) {
            if let p = app.sizeProgress {
                HStack { ProgressView().controlSize(.small); Text("Looking at the shots… \(Int(p * 100)) %").foregroundStyle(.secondary) }
            }
            if known.count < app.shots.count && app.sizeProgress == nil {
                Button(known.isEmpty ? "Measure shot sizes (experimental)" : "Measure the rest (experimental)") { app.startShotSizes() }
                    .help("Looks at one picture of every shot (a minute or so for a feature film)")
            }
            if !known.isEmpty {
                // the film from left to right, every shot in the colour of its size
                Canvas { ctx, size in
                    for (s, z) in known {
                        let x0 = CGFloat(s.start / duration) * size.width, x1 = CGFloat((s.start + s.length) / duration) * size.width
                        ctx.fill(Path(CGRect(x: x0, y: 0, width: max(1, x1 - x0), height: size.height)), with: .color(sizeColor(z)))
                    }
                }
                .frame(height: 22).cornerRadius(3)
                let totalTime = max(known.reduce(0) { $0 + $1.0.length }, 0.001)
                ForEach(ShotSize.allCases) { z in
                    let list = known.filter { $0.1 == z }
                    let time = list.reduce(0) { $0 + $1.0.length }
                    HStack(spacing: 8) {
                        Rectangle().fill(sizeColor(z)).frame(width: 10, height: 10).cornerRadius(2)
                        Text(z.rawValue).font(.callout).lineLimit(1).frame(width: 140, alignment: .leading)
                        Text("\(list.count) shots").font(.callout.monospacedDigit()).frame(width: 70, alignment: .trailing)
                        Text("\(Int((Double(list.count) / Double(known.count) * 100).rounded())) %").font(.callout.monospacedDigit()).frame(width: 42, alignment: .trailing)
                        Text("\(Int((time / totalTime * 100).rounded())) % of time").font(.caption.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1).fixedSize()
                        Spacer()
                        Button(app.sizeFilter == z ? "Showing" : "Select") {
                            app.selectShots(Set(list.map { $0.0.id }))
                            app.sizeFilter = app.sizeFilter == z ? nil : z
                        }.controlSize(.small).disabled(list.isEmpty)
                            .help("Selects these shots and greys out all the others in the browser and strip (\(z.detail)). Click again to show everything.")
                    }
                }
            }
            Text("Experimental. One picture from the middle of every shot is checked for faces and people (by macOS, on this Mac), and the size comes from how big they are. Where nobody is found, the picture is asked what it looks like: scenery counts as extreme long shot, everything else as insert. Expect some wrong calls, especially for the extreme close-up and the long shots.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func loudnessExtremes(_ b: [Bucket]) -> (loud: Int?, low: Int?) {
        let idx = b.indices.filter { b[$0].lufs != nil }
        return (idx.max { b[$0].lufs! < b[$1].lufs! }, idx.min { b[$0].lufs! < b[$1].lufs! })
    }

    @ViewBuilder private var palettePanel: some View {
        if let p = palette {
            VStack(alignment: .leading, spacing: 12) {
                Text("WHOLE FILM").font(.system(size: 11, weight: .medium))
                paletteRow("GENERAL SPECTRUM", p.general, height: 34)
                paletteRow("LIGHT", p.light, height: 28)
                paletteRow("MEDIUM", p.medium, height: 28)
                paletteRow("DARK", p.dark, height: 28)
                Divider()
                Text(selectionTitle).font(.system(size: 11, weight: .medium)).lineLimit(2)
                if let q = shotPalette {
                    paletteRow("GENERAL SPECTRUM", q.general, height: 30)
                    paletteRow("LIGHT", q.light, height: 24)
                    paletteRow("MEDIUM", q.medium, height: 24)
                    paletteRow("DARK", q.dark, height: 24)
                } else if shotPaletteBusy {
                    HStack { ProgressView().controlSize(.small); Text("Reading the colours of the selection…").foregroundStyle(.secondary) }
                } else {
                    Text("Select a shot in the browser or strip to see its own palette.").foregroundStyle(.secondary)
                }
                Text("Colours from small pictures of the film (about every 5 seconds for the whole film, several per second for a selection). Light, medium and dark are the brightest, middle and darkest third of the pixels. Hover a colour for its code.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        } else if app.paletteBusy || app.paletteSamples != nil {
            HStack { ProgressView().controlSize(.small); Text("Reading the colours of the film…").foregroundStyle(.secondary) }
        } else {
            Text("No colour data yet.").foregroundStyle(.secondary)
        }
    }

    private func paletteRow(_ title: String, _ colours: [PaletteColor], height: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary)
            HStack(spacing: 0) {
                ForEach(0..<colours.count, id: \.self) { i in
                    let c = colours[i].color
                    Rectangle().fill(Self.color(c)).frame(height: height)
                        .help(String(format: "#%02X%02X%02X · %d %%", c.r, c.g, c.b, Int((colours[i].share * 100).rounded())))
                }
            }
            .cornerRadius(3)
        }
    }

    private static func color(_ c: RGB8) -> Color {
        Color(.sRGB, red: Double(c.r) / 255, green: Double(c.g) / 255, blue: Double(c.b) / 255, opacity: 1)
    }

    // MARK: chart

    private func scaleName(_ v: Double) -> String { ShotSize.allCases[min(8, max(0, Int(v.rounded())))].rawValue }

    private func pearson(_ x: [Double], _ y: [Double]) -> Double? {
        guard x.count > 2, x.count == y.count else { return nil }
        let mx = x.reduce(0, +) / Double(x.count), my = y.reduce(0, +) / Double(y.count)
        var sxy = 0.0, sxx = 0.0, syy = 0.0
        for i in x.indices { sxy += (x[i] - mx) * (y[i] - my); sxx += (x[i] - mx) * (x[i] - mx); syy += (y[i] - my) * (y[i] - my) }
        return sxx > 0 && syy > 0 ? sxy / (sxx * syy).squareRoot() : nil
    }

    private func hms(_ t: Double) -> String {
        let s = Int(t.rounded())
        return String(format: "%d:%02d:%02d", s / 3600, s % 3600 / 60, s % 60)
    }

    /// The colours of the film, spread over the length of the chart, faint, behind the curve.
    private func drawBarcode(_ ctx: GraphicsContext, _ b: [Bucket], left: CGFloat, top: CGFloat, w: CGFloat, h: CGFloat) {
        guard !barcode.isEmpty, let first = b.first else { return }
        let n = max(1, Int(w / 2))
        let dx = w / CGFloat(n)
        let span = Double(b.count) * bucketSeconds
        for k in 0..<n {
            let t = first.start + (Double(k) + 0.5) / Double(n) * span
            let i = min(barcode.count - 1, max(0, Int(t / barcodeStep)))
            ctx.fill(Path(CGRect(x: left + CGFloat(k) * dx, y: top, width: dx + 0.5, height: h)), with: .color(Self.color(barcode[i]).opacity(0.5)))
        }
    }

    private func draw(_ ctx: GraphicsContext, _ size: CGSize, _ b: [Bucket], _ page: StatsPage) {
        let left: CGFloat = 36, bottom: CGFloat = 20, top: CGFloat = 8, right: CGFloat = 30
        let w = size.width - left - right, h = size.height - top - bottom
        guard w > 10, h > 10, !b.isEmpty else { return }
        let bw = w / CGFloat(b.count)
        let label = { (s: String) in Text(s).font(.system(size: 9)).foregroundColor(.white.opacity(0.55)) }

        let every = max(1, Int((80 / bw).rounded(.up)))
        for (i, x) in b.enumerated() where i % every == 0 {
            let lx = left + CGFloat(i) * bw + 2
            if lx + 52 > size.width { continue }                      // a label that would be cut off at the right edge is left out
            ctx.draw(label(String(app.tc(x.start).prefix(8))), at: CGPoint(x: lx, y: size.height - 9), anchor: .leading)
        }
        func grid(_ k: Int, _ text: String) {
            let y = top + h - CGFloat(k) / 4 * h
            ctx.fill(Path(CGRect(x: left, y: y, width: w, height: 0.5)), with: .color(.white.opacity(0.15)))
            ctx.draw(label(text), at: CGPoint(x: left - 4, y: y), anchor: .trailing)
        }

        if page == .cutting || page == .camera || page == .asl { drawBarcode(ctx, b, left: left, top: top, w: w, h: h) }
        func curve(_ vals: [Double?], _ lo: Double, _ hi: Double, _ col: Color, width: CGFloat = 1.2, fill: Bool = false, dots: Bool = true) {
            var line = Path()
            var started = false
            var pts: [CGPoint] = []
            for (i, v0) in vals.enumerated() {
                guard let v = v0 else { started = false; continue }                    // no value here: a gap in the line
                let f = CGFloat(max(0, min(1, (v - lo) / max(hi - lo, 1e-9))))
                let pt = CGPoint(x: left + (CGFloat(i) + 0.5) * bw, y: top + h - f * h)
                if started { line.addLine(to: pt) } else { line.move(to: pt); started = true }
                pts.append(pt)
            }
            if fill, let f = pts.first, let l = pts.last, f.x != l.x {
                var area = line
                area.addLine(to: CGPoint(x: l.x, y: top + h)); area.addLine(to: CGPoint(x: f.x, y: top + h)); area.closeSubpath()
                ctx.fill(area, with: .color(col.opacity(0.14)))
            }
            ctx.stroke(line, with: .color(col), style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
            if dots && b.count <= 40 { for d in pts { ctx.fill(Path(ellipseIn: CGRect(x: d.x - 2.5, y: d.y - 2.5, width: 5, height: 5)), with: .color(col)) } }
        }
        switch page {
        case .cutting:
            let perMin = b.map { Double($0.cuts) / ($0.length / 60) }
            let maxV = ((perMin.max() ?? 1) * 1.1).rounded(.up)
            for k in 0...4 { grid(k, String(format: "%.0f", maxV * Double(k) / 4)) }
            let overall = Double(max(0, app.shots.count - 1)) / (duration / 60)
            // a curve like the other charts: cuts per minute in every part of the film
            let blue = Color(red: 0.55, green: 0.75, blue: 1.0)
            var line = Path()
            var dots: [CGPoint] = []
            for (i, v) in perMin.enumerated() {
                let pt = CGPoint(x: left + (CGFloat(i) + 0.5) * bw, y: top + h - CGFloat(v / maxV) * h)
                if i == 0 { line.move(to: pt) } else { line.addLine(to: pt) }
                dots.append(pt)
            }
            if let f = dots.first, let l = dots.last, f.x != l.x {
                var area = line
                area.addLine(to: CGPoint(x: l.x, y: top + h)); area.addLine(to: CGPoint(x: f.x, y: top + h)); area.closeSubpath()
                ctx.fill(area, with: .color(blue.opacity(0.14)))
            }
            ctx.stroke(line, with: .color(blue), style: StrokeStyle(lineWidth: 1.2, lineCap: .round, lineJoin: .round))
            if b.count <= 40 { for d in dots { ctx.fill(Path(ellipseIn: CGRect(x: d.x - 2.5, y: d.y - 2.5, width: 5, height: 5)), with: .color(blue)) } }
            let ay = top + h - CGFloat(overall / maxV) * h
            ctx.stroke(Path { p in p.move(to: CGPoint(x: left, y: ay)); p.addLine(to: CGPoint(x: left + w, y: ay)) },
                       with: .color(.orange), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
            ctx.draw(Text("film average \(String(format: "%.1f", overall))").font(.system(size: 9)).foregroundColor(.orange),
                     at: CGPoint(x: left + w - 2, y: top + 6), anchor: .trailing)
            ctx.draw(label("cuts / min"), at: CGPoint(x: left + 2, y: top + 6), anchor: .leading)
        case .camera:
            // a fever chart: how much of every part of the film the camera moves (same style as the cutting rate)
            for k in 0...4 { grid(k, "\(k * 25) %") }
            var line = Path()
            var started = false
            var dots: [CGPoint] = []
            var firstX: CGFloat = 0, lastX: CGFloat = 0
            for (i, x) in b.enumerated() {
                let known = x.still + x.moving
                guard known > 0 else { started = false; continue }              // no shot with a known movement: a gap in the line
                let pt = CGPoint(x: left + (CGFloat(i) + 0.5) * bw, y: top + h - CGFloat(x.moving / known) * h)
                if started { line.addLine(to: pt) } else { line.move(to: pt); started = true }
                if dots.isEmpty { firstX = pt.x }
                lastX = pt.x
                dots.append(pt)
            }
            let blue = Color(red: 0.55, green: 0.75, blue: 1.0)
            if let f = dots.first, let l = dots.last, f.x != l.x {              // a soft area under the line
                var area = line
                area.addLine(to: CGPoint(x: lastX, y: top + h)); area.addLine(to: CGPoint(x: firstX, y: top + h)); area.closeSubpath()
                ctx.fill(area, with: .color(blue.opacity(0.14)))
            }
            ctx.stroke(line, with: .color(blue), style: StrokeStyle(lineWidth: 1.2, lineCap: .round, lineJoin: .round))
            if b.count <= 40 { for d in dots { ctx.fill(Path(ellipseIn: CGRect(x: d.x - 2.5, y: d.y - 2.5, width: 5, height: 5)), with: .color(blue)) }}
            ctx.draw(label("camera moving"), at: CGPoint(x: left + 2, y: top + 6), anchor: .leading)
        case .loudness:
            let vals = b.compactMap { $0.lufs }
            guard let vmin = vals.min(), let vmax = vals.max() else { break }
            let hi = (vmax / 5).rounded(.up) * 5
            var lo = max(-70, (vmin / 10).rounded(.down) * 10)
            if hi - lo < 10 { lo = hi - 10 }
            func y(_ v: Double) -> CGFloat { top + h - CGFloat(max(0, min(1, (v - lo) / (hi - lo)))) * h }
            for k in 0...4 { grid(k, String(format: "%.0f", lo + (hi - lo) * Double(k) / 4)) }
            let blue = Color(red: 0.55, green: 0.75, blue: 1.0)
            // the music passages: a faint orange column over the whole height, and a solid orange bar at the bottom
            for p in app.musicParts where p.end > b[0].start && p.start < b[b.count - 1].end {
                let x0 = left + CGFloat((p.start - b[0].start) / bucketSeconds) * bw, x1 = left + CGFloat((p.end - b[0].start) / bucketSeconds) * bw
                let a = max(left, x0), z = min(left + w, x1)
                guard z > a else { continue }
                ctx.fill(Path(CGRect(x: a, y: top, width: z - a, height: h)), with: .color(.orange.opacity(0.13)))
                ctx.fill(Path(CGRect(x: a, y: top + h - 5, width: max(1.5, z - a), height: 5)), with: .color(.orange))
            }
            // silences: a faint white column with a white bar at the top
            for q in silences() where q.end > b[0].start && q.start < b[b.count - 1].end {
                let a = max(left, left + CGFloat((q.start - b[0].start) / bucketSeconds) * bw)
                let z = min(left + w, left + CGFloat((q.end - b[0].start) / bucketSeconds) * bw)
                guard z > a else { continue }
                ctx.fill(Path(CGRect(x: a, y: top, width: z - a, height: h)), with: .color(.white.opacity(0.10)))
                ctx.fill(Path(CGRect(x: a, y: top, width: max(1.5, z - a), height: 4)), with: .color(.white.opacity(0.85)))
            }
            // the area under the curve: blue, orange where there is music
            for (i, x) in b.enumerated() {
                guard let v = x.lufs else { continue }
                let col = x.musicShare >= 0.5 ? Color.orange : blue
                ctx.fill(Path(CGRect(x: left + CGFloat(i) * bw, y: y(v), width: max(1, bw), height: top + h - y(v))), with: .color(col.opacity(x.musicShare >= 0.5 ? 0.45 : 0.18)))
            }
            // the curve, in segments so that the music can be coloured
            for i in 1..<max(b.count, 1) {
                guard let v0 = b[i - 1].lufs, let v1 = b[i].lufs else { continue }
                let music = b[i].musicShare >= 0.5 && b[i - 1].musicShare >= 0.5
                var seg = Path()
                seg.move(to: CGPoint(x: left + (CGFloat(i - 1) + 0.5) * bw, y: y(v0)))
                seg.addLine(to: CGPoint(x: left + (CGFloat(i) + 0.5) * bw, y: y(v1)))
                ctx.stroke(seg, with: .color(music ? .orange : blue), style: StrokeStyle(lineWidth: music ? 3 : 2, lineCap: .round))
            }
            // loudest and quietest part
            let ex = loudnessExtremes(b)
            for (idx, name) in [(ex.loud, "Loudest"), (ex.low, "Quietest")] {
                guard let i = idx, let v = b[i].lufs else { continue }
                let pt = CGPoint(x: left + (CGFloat(i) + 0.5) * bw, y: y(v))
                ctx.stroke(Path(ellipseIn: CGRect(x: pt.x - 4, y: pt.y - 4, width: 8, height: 8)), with: .color(.white), lineWidth: 1.5)
                let text = Text("\(name) \(String(format: "%.1f", v))").font(.system(size: 9, weight: .semibold)).foregroundColor(.white)
                let ly: CGFloat = name == "Loudest" ? (pt.y - 10 < top ? pt.y + 12 : pt.y - 10) : (pt.y + 12 > top + h ? pt.y - 10 : pt.y + 12)
                ctx.draw(text, at: CGPoint(x: pt.x + (pt.x > left + w / 2 ? -7 : 7), y: ly), anchor: pt.x > left + w / 2 ? .trailing : .leading)
            }
            ctx.draw(label("LUFS"), at: CGPoint(x: left + 2, y: top + 6), anchor: .leading)
        case .asl:
            let vals = b.map { $0.asl }
            let hi = max(1, ((vals.compactMap { $0 }.max() ?? 1) * 1.1).rounded(.up))
            for k in 0...4 { grid(k, String(format: "%.0f", hi * Double(k) / 4)) }
            curve(vals, 0, hi, Color(red: 0.55, green: 0.75, blue: 1.0), fill: true)
            let overall = duration / Double(max(app.shots.count, 1))
            let ay = top + h - CGFloat(min(1, overall / hi)) * h
            ctx.stroke(Path { p in p.move(to: CGPoint(x: left, y: ay)); p.addLine(to: CGPoint(x: left + w, y: ay)) },
                       with: .color(.orange), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
            ctx.draw(Text("film average \(String(format: "%.1f", overall)) s").font(.system(size: 9)).foregroundColor(.orange),
                     at: CGPoint(x: left + w - 2, y: top + 6), anchor: .trailing)
            ctx.draw(label("seconds per shot"), at: CGPoint(x: left + 2, y: top + 6), anchor: .leading)
        case .scale:
            for (k, name) in [(0, "XL"), (2, "Full"), (4, "Cowg."), (7, "CU"), (8, "XCU")] {
                let y = top + h - CGFloat(k) / 8 * h
                ctx.fill(Path(CGRect(x: left, y: y, width: w, height: 0.5)), with: .color(.white.opacity(0.15)))
                ctx.draw(label(name), at: CGPoint(x: left - 4, y: y), anchor: .trailing)
            }
            curve(b.map { $0.scale }, 0, 8, Color(red: 0.55, green: 0.75, blue: 1.0), fill: true)
            ctx.draw(label("closer ↑   wider ↓"), at: CGPoint(x: left + 2, y: top + 6), anchor: .leading)
        case .palette, .sizes, .lengths, .music:
            break
        }
        if let p = picked, p < b.count {
            if true {
                ctx.stroke(Path { q in q.move(to: CGPoint(x: left + (CGFloat(p) + 0.5) * bw, y: top)); q.addLine(to: CGPoint(x: left + (CGFloat(p) + 0.5) * bw, y: top + h)) },
                           with: .color(.white.opacity(0.8)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            } else {
                ctx.stroke(Path(CGRect(x: left + CGFloat(p) * bw, y: top, width: bw, height: h)), with: .color(.white.opacity(0.8)), lineWidth: 1)
            }
        }
    }

    @ViewBuilder private func readout(_ b: [Bucket], _ page: StatsPage) -> some View {
        if let i = picked, i < b.count {
            let x = b[i]
            let range = "\(app.tc(x.start)) – \(app.tc(x.end))"
            switch page {
            case .cutting:
                let per = Double(x.cuts) / (x.length / 60)
                Text("\(range)  ·  \(x.cuts) cuts  ·  \(String(format: "%.1f", per)) cuts / min  ·  average shot \(x.cuts > 0 ? String(format: "%.1f s", x.length / Double(x.cuts)) : "–")")
                    .font(.system(.caption, design: .monospaced))
            case .camera:
                let t = max(x.still + x.moving + x.unknown, 0.001)
                Text("\(range)  ·  static \(Int((x.still / t * 100).rounded())) %  ·  moving \(Int((x.moving / t * 100).rounded())) %  ·  unknown \(Int((x.unknown / t * 100).rounded())) %")
                    .font(.system(.caption, design: .monospaced))
            case .loudness:
                Text("\(range)  ·  \(x.lufs.map { String(format: "%.1f LUFS", $0) } ?? "–")  ·  music \(Int((x.musicShare * 100).rounded())) %")
                    .font(.system(.caption, design: .monospaced))
            case .asl:
                Text("\(range)  ·  average shot around here \(x.asl.map { String(format: "%.1f s", $0) } ?? "–")")
                    .font(.system(.caption, design: .monospaced))
            case .scale:
                Text("\(range)  ·  \(x.scale.map { scaleName($0) } ?? "not measured")")
                    .font(.system(.caption, design: .monospaced))
            case .palette, .sizes, .lengths, .music:
                EmptyView()
            }
        } else {
            Text("Click the chart: its numbers, and the first shot of that part is selected. Double-click: open the scrub window there.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}


/// Mouse and trackpad on a chart: click / drag = pick (position 0...1 inside the plot), pinch or scroll up / down = zoom, swipe = scroll.
private struct ChartInput: NSViewRepresentable {
    var onPick: (Double) -> Void
    var onZoom: (Double, Double) -> Void
    var onPan: (Double) -> Void
    var onDouble: (Double) -> Void
    func makeNSView(context: Context) -> ChartInputView { ChartInputView() }
    func updateNSView(_ v: ChartInputView, context: Context) { v.onPick = onPick; v.onZoom = onZoom; v.onPan = onPan; v.onDouble = onDouble }
}

private final class ChartInputView: NSView {
    var onPick: ((Double) -> Void)?
    var onZoom: ((Double, Double) -> Void)?
    var onPan: ((Double) -> Void)?
    var onDouble: ((Double) -> Void)?
    private let left: CGFloat = 36, right: CGFloat = 30          // the plot area, as in the drawing
    private func fraction(_ e: NSEvent) -> Double {
        let x = convert(e.locationInWindow, from: nil).x
        return Double((x - left) / max(bounds.width - left - right, 1))
    }
    override func mouseDown(with e: NSEvent) {
        if e.clickCount == 2 { onDouble?(fraction(e)) } else { onPick?(fraction(e)) }
    }
    override func mouseDragged(with e: NSEvent) { onPick?(fraction(e)) }
    override func scrollWheel(with e: NSEvent) {
        let k: Double = e.hasPreciseScrollingDeltas ? 1 : 6
        let dx = Double(e.scrollingDeltaX) * k, dy = Double(e.scrollingDeltaY) * k
        if abs(dx) > abs(dy) || e.modifierFlags.contains(.shift) {
            onPan?((abs(dx) > abs(dy) ? dx : dy) / Double(max(bounds.width - left - right, 1)))
        } else if dy != 0 {
            onZoom?(exp(dy * 0.012), min(1, max(0, fraction(e))))
        }
    }
    override func magnify(with e: NSEvent) { onZoom?(1 + Double(e.magnification), min(1, max(0, fraction(e)))) }
}


/// Tabs in capitals with a line underneath that runs through; the chosen tab has a blue underline.
private struct WideSegments<T: Hashable & Identifiable>: View {
    let items: [T]
    let title: (T) -> String
    @Binding var selection: T
    var body: some View {
        HStack(alignment: .top, spacing: 22) {
            ForEach(items) { item in
                Button { selection = item } label: {
                    Text(title(item).uppercased()).font(.system(size: 12, weight: .medium)).tracking(0.8)
                        .foregroundColor(item == selection ? .white : Color(white: 0.55))
                        .padding(.vertical, 5)
                        .overlay(Rectangle().fill(item == selection ? Color(red: 0.55, green: 0.75, blue: 1.0) : Color.clear).frame(height: 2), alignment: .bottom)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Spacer(minLength: 0)
        }
        .overlay(Rectangle().fill(Color(white: 0.3)).frame(height: 1), alignment: .bottom)
        .frame(maxWidth: .infinity)
    }
}
