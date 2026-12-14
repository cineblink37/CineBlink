import SwiftUI
import AppKit
import CineBlinkCore

// MARK: - Bar above the shots: Browser / Film strip

/// A round on/off switch for the tool bar.
struct ChipToggle: View {
    let title: String
    @Binding var isOn: Bool
    var body: some View {
        Button { isOn.toggle() } label: {
            Text(title).font(.callout).lineLimit(1).fixedSize()
                .padding(.horizontal, 12).padding(.vertical, 5)
                .background(Capsule().fill(isOn ? Color(white: 0.30) : Color.clear))
                .overlay(Capsule().stroke(Color(white: isOn ? 0.45 : 0.28), lineWidth: 1))
                .foregroundColor(isOn ? .white : Color(white: 0.62))
        }
        .buttonStyle(.plain)
    }
}

/// A capsule that only does something when clicked (like the switches, but no on / off).
struct ChipButton: View {
    let title: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(title).font(.callout).lineLimit(1).fixedSize()
                .padding(.horizontal, 12).padding(.vertical, 5)
                .overlay(Capsule().stroke(Color(white: 0.28), lineWidth: 1))
                .foregroundColor(Color(white: 0.62))
        }
        .buttonStyle(.plain)
    }
}

/// Everything about the selection behind one capsule, drawn like the other switches (Montage, Detail).
struct SelectionChip: View {
    @EnvironmentObject var model: AppModel
    @State private var open = false

    private func row(_ title: String, enabled: Bool = true, _ action: @escaping () -> Void) -> some View {
        Button { open = false; action() } label: {
            Text(title).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(!enabled).opacity(enabled ? 1 : 0.4)
    }

    var body: some View {
        let on = model.showOnlyChosen
        Button { open.toggle() } label: {
            Text(model.chosen.isEmpty ? "Selection" : "Selection · \(model.chosen.count)")
                .font(.callout).lineLimit(1).fixedSize()
                .padding(.horizontal, 12).padding(.vertical, 5)
                .background(Capsule().fill(on ? Color(white: 0.30) : Color.clear))
                .overlay(Capsule().stroke(Color(white: on ? 0.45 : 0.28), lineWidth: 1))
                .foregroundColor(on ? .white : Color(white: 0.62))
        }
        .buttonStyle(.plain)
        .popover(isPresented: $open, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 10) {
                Toggle("Show selected only", isOn: $model.showOnlyChosen)
                if model.viewMode == .strip {
                    Toggle("Mark Selection in Filmstrip", isOn: $model.stripMarkExport)
                }
                Divider()
                row("Select All", enabled: !model.visible.isEmpty) { model.selectAllForExport() }
                row("Deselect All", enabled: !model.chosen.isEmpty) { model.deselectAll() }
                Divider()
                row(model.chosen.isEmpty ? "Favorite Selected Stills" : "Favorite \(model.chosen.count) Stills",
                    enabled: !model.chosen.isEmpty) { model.addFavourites(for: model.chosen) }
            }
            .padding(14).frame(minWidth: 230)
        }
        .help("Show only the selected shots, mark them in the film strip, select all or none, or favorite their stills")
    }
}

struct ViewBar: View {
    @EnvironmentObject var model: AppModel
    @ViewBuilder private var left: some View {
        HStack(spacing: 18) {
            // "Scrub" is not a view of its own: it opens the scrub window at the selected frame
            Picker("", selection: Binding<String>(
                get: { model.viewMode.rawValue },
                set: { name in
                    if name == "Scrub" {
                        if let c = model.candidates.first(where: { $0.id == model.selected }) { model.openScrubber(for: c) }
                        else if let c = model.displayed.first { model.openScrubber(for: c) }
                    } else if let mode = ViewMode(rawValue: name) { model.viewMode = mode }
                })) {
                ForEach([ViewMode.strip, ViewMode.browser]) { Text($0.rawValue).tag($0.rawValue) }
                Text("Scrub").tag("Scrub")
            }
            .pickerStyle(.segmented).labelsHidden().frame(width: 270)
            .help("Scrub opens the scrub window at the selected frame")
            // Favorites: frames kept from the scrub window, a place of their own (darker than the other switches)
            Button { model.viewMode = (model.viewMode == .favorites) ? .strip : .favorites } label: {
                Text(model.favourites.isEmpty ? "Favorites" : "Favorites · \(model.favourites.count)")
                    .font(.callout).lineLimit(1).fixedSize()
                    .padding(.horizontal, 13).padding(.vertical, 5)
                    .background(Capsule().fill(model.viewMode == .favorites ? Color(red: 0.45, green: 0.18, blue: 0.18)
                                                                            : Color(red: 0.24, green: 0.11, blue: 0.11)))
                    .overlay(Capsule().stroke(model.viewMode == .favorites ? Color(red: 0.75, green: 0.34, blue: 0.34)
                                                                           : Color(red: 0.42, green: 0.20, blue: 0.20), lineWidth: 1))
                    .foregroundColor(model.viewMode == .favorites ? .white : Color(red: 0.92, green: 0.64, blue: 0.64))
            }
            .buttonStyle(.plain)
            .help("Frames you kept with “Favorite still”")

            if model.viewMode == .strip {
                Slider(value: $model.stripFrameWidth, in: 50...320).frame(width: 110)
                    .help("Size of the frames")
                ChipToggle(title: "Montage", isOn: $model.withEdits)
                    .help("Shows every cut as two frames side by side, the last frame of the shot before and the first of the next one, with a black gap between the cuts (the same option as in the PDF)")
                ChipToggle(title: "Detail", isOn: $model.stripShowsDetail)
                    .help("Shows the selected shot next to the strip")
            }
            if model.viewMode == .browser {
                ChipToggle(title: "Detail", isOn: $model.browserShowsDetail)
                    .help("Shows the selected shot next to the pictures")
            }
            ChipToggle(title: "Analysis", isOn: $model.showStats)
                .help("Opens the analysis: how the cutting rate changes over the film, and moving vs. static camera")
        }
    }
    @ViewBuilder private var right: some View {
        HStack(spacing: 18) {
            if model.viewMode == .favorites {
                Button("Export favorites") { Task { await model.exportFavourites() } }
                    .disabled(model.favourites.isEmpty)
                    .help("Saves all favorites into the output folder: PNG / JPEG in the original resolution, or one PDF contact sheet if the format in Settings is PDF")
            } else {
            CameraFilterMenu()
            SelectionChip()
            Text(model.showOnlyChosen ? "\(model.displayed.count) of \(model.visible.count) shots"
                                      : "\(model.visible.count) shots")
                .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
    @State private var width: CGFloat = 2000
    private struct WidthKey: PreferenceKey {
        static var defaultValue: CGFloat = 0
        static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
    }
    /// Roughly how wide everything is in one row; below that the filters move to a second row.
    private var oneRowWidth: CGFloat { model.viewMode == .strip ? 1260 : model.viewMode == .favorites ? 700 : 980 }

    var body: some View {
        // one row when it fits, otherwise the views on top and the filters below, so nothing is squeezed
        Group {
            if width >= oneRowWidth {
                HStack(spacing: 18) { left; Spacer(minLength: 12); right }
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    HStack { left; Spacer(minLength: 0) }
                    HStack { Spacer(minLength: 0); right }
                }
            }
        }
        .background(GeometryReader { g in Color.clear.preference(key: WidthKey.self, value: g.size.width) })
        .onPreferenceChange(WidthKey.self) { if $0 > 0 { width = $0 } }
        .padding(.horizontal, 24).padding(.vertical, 9)
    }
}

// MARK: - Film strip: all cuts side by side without gaps, on black, like strips of negatives

struct FilmStripView: View {
    @EnvironmentObject var model: AppModel
    private let editGap: CGFloat = 12          // black space between two cuts in Montage mode
    private var rowGap: CGFloat { model.withEdits ? 10 : 6 }     // black space between the rows
    private let cardPad: CGFloat = 5           // Montage: the padding of the card around a pair

    private var aspect: CGFloat {
        CGFloat(max(model.info?.width ?? 16, 1)) / CGFloat(max(model.info?.height ?? 9, 1))
    }

    /// Columns of the grid and the space between them. In Montage mode a column is a whole cut (two frames).
    private func layout(_ width: CGFloat) -> (columns: Int, spacing: CGFloat) {
        let w = CGFloat(model.stripFrameWidth)
        if model.withEdits {
            return (max(1, Int((width + editGap) / (2 * w + 2 * cardPad + editGap))), editGap)
        }
        return (max(1, Int(width / w)), 0)
    }

    var body: some View {
        VStack(spacing: 0) {
            if !model.shots.isEmpty {
                ColorBarcode().padding(.horizontal, 8).padding(.top, 8).padding(.bottom, 6)
            }
            if model.candidates.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "film").font(.system(size: 44)).foregroundStyle(.gray)
                    Text("Drop a film or a project here").foregroundStyle(.gray)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.displayed.isEmpty {
                Text("Nothing is selected yet. Select shots (checkbox in the browser, Space, or Select All), or switch “Only selected” off.")
                    .foregroundStyle(.gray).padding(30).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                GeometryReader { g in
                    let lay = layout(g.size.width)
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: lay.spacing), count: lay.columns),
                                      spacing: rowGap) {
                                ForEach(model.displayed) { c in
                                    Group {
                                        if model.withEdits {
                                            // every cut on a card of its own: the two frames touch, the cards have space between them
                                            VStack(spacing: 4) {
                                                HStack(spacing: 0) {
                                                    StripTile(c: c, isBefore: true, aspect: aspect)
                                                    StripTile(c: c, isBefore: false, aspect: aspect)
                                                }
                                                Text("#\(model.shots.first(where: { $0.id == c.id })?.number ?? 0) · \(model.tc(c.time))")
                                                    .font(.system(size: 9, design: .monospaced)).lineLimit(1)
                                                    .foregroundColor(Color(white: 0.62))
                                                    .frame(maxWidth: .infinity, alignment: .leading)
                                            }
                                            .padding(cardPad)
                                            .background(RoundedRectangle(cornerRadius: 7).fill(Color(white: 0.17)))
                                            .overlay(RoundedRectangle(cornerRadius: 7).stroke(Theme.selection, lineWidth: model.selection.contains(c.id) ? 2 : 0))
                                        } else {
                                            StripTile(c: c, isBefore: false, aspect: aspect)
                                        }
                                    }
                                    .id("s\(c.id)")
                                }
                            }
                        }
                        .onChange(of: model.selected) { id in
                            if let id { withAnimation { proxy.scrollTo("s\(id)", anchor: .center) } }
                        }
                        .onChange(of: model.playheadShot) { id in
                            if let id { withAnimation { proxy.scrollTo("s\(id)", anchor: .center) } }
                        }
                    }
                    .onAppear { model.columns = lay.columns }
                    .onChange(of: lay.columns) { model.columns = $0 }
                }
            }
        }
        .background(Color.black)
    }
}

struct StripTile: View {
    @EnvironmentObject var model: AppModel
    let c: Candidate
    let isBefore: Bool
    let aspect: CGFloat
    @State private var image: NSImage?
    @State private var hover = false
    @State private var saved = false

    private var blank: Bool { isBefore && c.isFirst }        // the first frame of the film has no "before"
    private var chosen: Bool { model.chosen.contains(c.id) }
    private var isSelected: Bool { model.selection.contains(c.id) }
    private var isPlayhead: Bool { !isBefore && model.playheadShot == c.id }
    private var time: Double { isBefore ? c.prevTime : c.time }

    var body: some View {
        ZStack {
            Color.black
            if let image, !blank {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
            }
        }
        .saturation(model.isDimmed(c.id) ? 0 : 1).opacity(model.isDimmed(c.id) ? 0.33 : 1)
        .aspectRatio(aspect, contentMode: .fit)
        .clipped()
        .overlay(Rectangle().stroke(Theme.selection, lineWidth: isSelected && !blank && !model.withEdits ? 2 : 0))   // Montage: the card is outlined instead, see FilmStripView
        .overlay(alignment: .top) {
            if isPlayhead { Rectangle().fill(Color.orange).frame(height: 3) }
        }
        .overlay(alignment: .topLeading) {
            if isPlayhead {
                Text("now").font(.caption2.bold()).padding(.horizontal, 5).padding(.vertical, 1)
                    .background(Color.orange).foregroundColor(.black).cornerRadius(3).padding(.leading, 4).padding(.top, 7)
            }
        }
        .overlay(alignment: .bottom) {
            // Frames are never dimmed. Nothing is chosen at the start, so nothing is marked; every chosen frame
            // gets a light grey bar, so "all chosen" and "none chosen" look different.
            if model.stripMarkExport && chosen && !blank {
                Rectangle().fill(Theme.selection).frame(height: 3)
            }
        }
        .overlay(alignment: .bottomLeading) {
            if hover && !blank {
                let number = model.shots.first(where: { $0.id == c.id })?.number
                Text("\(number.map { "#\($0) · " } ?? "")\(model.tc(time))\(model.cameraLabel(c.id).map { " · \($0)" } ?? "")")
                    .font(.system(size: 9, design: .monospaced))
                    .padding(.horizontal, 4).padding(.vertical, 1)
                    .background(Color.black.opacity(0.75)).foregroundColor(.white)
                    .padding(.leading, 2).padding(.bottom, 5)
            }
        }
        .overlay(alignment: .topTrailing) {
            if (hover || saved) && !blank {
                Button {
                    Task {
                        saved = await model.quickExport(c, isBefore ? .before : .still)
                        try? await Task.sleep(nanoseconds: 1_600_000_000)
                        saved = false
                    }
                } label: {
                    Image(systemName: saved ? "checkmark" : "square.and.arrow.down")
                        .font(.system(size: 11, weight: .semibold)).foregroundColor(.white)
                        .padding(6).background(Circle().fill(saved ? Color.green : Color.black.opacity(0.65)))
                }
                .buttonStyle(.plain)
                .padding(4)
                .help(isBefore ? "Export this frame (the last frame before the cut) to the output folder"
                               : "Export only this shot's still to the output folder")
            }
        }
        .onHover { hover = $0 }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            guard !blank, let info = model.info else { return }
            model.openScrubber(at: isBefore ? beforeTime(c, fps: info.fps)
                                            : frameTime(c, offsetFrames: model.offsetFrames, fps: info.fps))
        }
        .onTapGesture {
            let f = NSEvent.modifierFlags
            model.click(c, shift: f.contains(.shift), command: f.contains(.command))
            if !f.contains(.shift) && !f.contains(.command) {
                ScrubberWindow.current?.model.jump(to: c.isFirst ? 0 : time)
            }
        }
        .contextMenu { QuickExportMenu(c: c) }
        .task(id: "\(c.id)-\(isBefore)-\(model.previewGeneration)") {
            if blank { image = nil; return }
            image = await model.preview(for: c, width: 480, before: isBefore)
        }
    }
}

/// Right-click menu of a frame (film strip and browser): export just this shot, or take it in / out of the export.
struct QuickExportMenu: View {
    @EnvironmentObject var model: AppModel
    let c: Candidate
    var body: some View {
        Button("Export this still") { Task { _ = await model.quickExport(c, .still) } }
        if !c.isFirst {
            Button("Export the Before frame") { Task { _ = await model.quickExport(c, .before) } }
            Button("Export Before + After") { Task { _ = await model.quickExport(c, .both) } }
        }
        Divider()
        Menu("Camera") {
            let ids = model.selection.contains(c.id) ? model.selection : [c.id]
            ForEach(CameraMove.allCases) { m in Button(m.rawValue) { model.setCamera(m, for: ids) } }
            Divider()
            Button("Automatic") { model.setCamera(nil, for: ids) }
        }
        let marked = model.selection.contains(c.id) ? model.selection : [c.id]
        Divider()
        if marked.count > 1 {
            Button("Merge \(marked.count) Shots into One") { model.mergeShots(marked) }
            Button("Take Out These \(marked.count) Cuts") { model.removeCuts(marked) }
        } else if !c.isFirst {
            Button("Merge with Previous Shot") { model.mergeShots(marked) }
        }
        if !model.removed.isEmpty {
            Button("Put Back All Merged Cuts (\(model.removed.count))") { model.restoreRemovedCuts() }
        }
        Divider()
        Button(model.chosen.contains(c.id) ? "Remove from selection" : "Add to selection") { model.toggle(c) }
        Button(marked.count > 1 ? "Favorite \(marked.count) stills" : "Favorite still") {
            model.addFavourites(for: marked)
        }
        Button("Open in scrubber") { model.openScrubber(for: c) }
    }
}

// MARK: - Colour strip: the average colour of every shot, over the whole film

struct ColorBarcode: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        let shots = model.shots
        let total = max(shots.last.map { $0.start + $0.length } ?? 1, 1)
        GeometryReader { g in
            Canvas { ctx, size in
                for s in shots {
                    guard let col = model.colorsByShot[s.id] else { continue }
                    let x = CGFloat(s.start / total) * size.width
                    let w = max(1, CGFloat(s.length / total) * size.width)
                    ctx.fill(Path(CGRect(x: x, y: 0, width: w + 0.6, height: size.height)),
                             with: .color(Color(red: Double(col.r) / 255, green: Double(col.g) / 255, blue: Double(col.b) / 255)))
                }
                if let sel = model.selected, let s = shots.first(where: { $0.id == sel }) {      // the selected shot
                    let x = CGFloat(s.start / total) * size.width
                    ctx.fill(Path(CGRect(x: x - 1, y: 0, width: 2, height: size.height)), with: .color(.white))
                }
                if let now = model.playheadShot, let s = shots.first(where: { $0.id == now }) {  // the scrubber
                    let x = CGFloat(s.start / total) * size.width
                    ctx.fill(Path(CGRect(x: x - 1, y: 0, width: 2, height: size.height)), with: .color(.orange))
                }
            }
            .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                let t = Double(min(max(v.location.x / max(g.size.width, 1), 0), 1)) * total
                if let s = shots.last(where: { $0.start <= t }) { model.select(s.id) }
            })
        }
        .frame(height: 34)
        .cornerRadius(3)
        .help("The colour of every shot over the whole film (average colour of its frames). Click or drag to go to a shot.")
    }
}

// MARK: - Camera movement: filter and manual qualification

/// "Camera: all / Static / …": lists only the shots with these camera movements (one of them, or all).
struct CameraFilterMenu: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        Picker("", selection: Binding<String>(
            get: { model.musicFilter ? "Music" : (model.cameraFilter.first?.rawValue ?? "All") },
            set: { v in
                if v == "Music" {
                    guard model.musicTrack != nil else {
                        model.status = model.musicProgress != nil ? "The music is still being read…" : "The music has not been read yet (open the Music lane in the scrub window)."
                        return
                    }
                    model.cameraFilter = []; model.musicFilter = true
                } else {
                    model.musicFilter = false
                    model.cameraFilter = CameraMove.allCases.first(where: { $0.rawValue == v }).map { [$0] } ?? []
                }
            })) {
            Text("All").tag("All")
            ForEach(CameraMove.allCases) { Text($0.rawValue).tag($0.rawValue) }
            Text("Music").tag("Music")
        }
        .pickerStyle(.segmented).labelsHidden().fixedSize()
        .help("Greys out the shots where the camera is not static / not moving, or that have no music. Greyed shots stay in the list; “Select all” skips them.")
    }
}

/// In the detail pane: what the analysis found for this shot, and a way to set it by hand.
struct CameraQualifier: View {
    @EnvironmentObject var model: AppModel
    let c: Candidate

    var body: some View {
        let auto = model.motionByShot[c.id]
        VStack(alignment: .leading, spacing: 4) {
            Text("Camera").font(.subheadline.bold())
            Picker("", selection: Binding<CameraMove?>(
                get: { model.qualified[c.id] },
                set: { model.setCamera($0, for: model.selection.contains(c.id) ? model.selection : [c.id]) })) {
                Text(auto.map { "Automatic: \($0.move.rawValue)" } ?? "Automatic: too short to tell").tag(CameraMove?.none)
                ForEach(CameraMove.allCases) { Text($0.rawValue).tag(CameraMove?.some($0)) }
            }
            .labelsHidden()
            .help("Automatic = what the analysis measured. Choose one to set it by hand; it applies to all marked shots if this one is marked.")
            if let a = auto {
                Text("Measured: \(a.cornersStill) of \(a.cornersWithDetail) corners of the picture do not move.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            // the shot size, once it has been measured (Analysis ▸ Image ▸ Sizes, experimental)
            if let sh = model.shots.first(where: { $0.id == c.id }) {
                let measured = model.measuredSize(sh)
                Text("Shot size").font(.subheadline.bold()).padding(.top, 6)
                Picker("", selection: Binding<ShotSize?>(
                    get: { model.sizeOverride[c.id] },
                    set: { model.setShotSize($0, for: model.selection.contains(c.id) ? model.selection : [c.id]) })) {
                    Text(measured.map { "Automatic: \($0.rawValue)" } ?? "Automatic: not measured").tag(ShotSize?.none)
                    ForEach(ShotSize.allCases) { Text($0.rawValue).tag(ShotSize?.some($0)) }
                }
                .labelsHidden()
                .help("Automatic = what the experimental measurement found (Analysis ▸ Image ▸ Sizes). Choose one to set it by hand; it applies to all marked shots if this one is marked, and the analysis counts it.")
                if let z = model.sizeOverride[c.id] ?? measured {
                    Text(z.detail).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}


// MARK: - Favorites: frames kept from the scrub window (not shots)

struct FavouritesView: View {
    @EnvironmentObject var model: AppModel
    private let cols = [GridItem(.adaptive(minimum: 260, maximum: 420), spacing: 14)]

    var body: some View {
        if model.favourites.isEmpty {
            VStack(spacing: 8) {
                Image(systemName: "star").font(.system(size: 40)).foregroundStyle(.secondary)
                Text("No favorites yet").font(.headline)
                Text("In the scrub window, “Favorite still” keeps the exact frame here. Favorites are exported in the original resolution.")
                    .foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 420)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVGrid(columns: cols, spacing: 18) {
                    ForEach(model.favourites, id: \.self) { t in FavouriteTile(time: t) }
                }
                .padding(18)
            }
        }
    }
}

struct FavouriteTile: View {
    @EnvironmentObject var model: AppModel
    let time: Double
    @State private var image: NSImage?
    @State private var hover = false

    var body: some View {
        let fps = max(model.info?.fps ?? 24, 1)
        VStack(alignment: .leading, spacing: 4) {
            ZStack {
                Color.black
                if let image { Image(nsImage: image).resizable().aspectRatio(contentMode: .fit) }
                else { ProgressView().controlSize(.small) }
            }
            .aspectRatio(CGFloat(max(0.5, min(4, model.info?.displayAspect ?? 16.0 / 9))), contentMode: .fit)
            .overlay(alignment: .topTrailing) {
                if hover {
                    HStack(spacing: 6) {
                        Button { Task { await model.exportFavourites([time]) } } label: { Image(systemName: "square.and.arrow.down") }
                            .help("Save this favorite in the original resolution")
                        Button { model.removeFavourite(time) } label: { Image(systemName: "xmark") }
                            .help("Remove from favorites")
                    }
                    .buttonStyle(.plain)
                    .padding(6).background(.black.opacity(0.6)).foregroundColor(.white).padding(6)
                }
            }
            .onHover { hover = $0 }
            .onTapGesture(count: 2) { model.openScrubber(at: time) }
            Text(timecodeColon(time, fps: fps)).font(.system(.caption, design: .monospaced))
        }
        .contextMenu {
            Button("Open in scrub window") { model.openScrubber(at: time) }
            Button("Save in original resolution") { Task { await model.exportFavourites([time]) } }
            Divider()
            Button("Remove from favorites") { model.removeFavourite(time) }
        }
        .task(id: "\(time)-\(model.previewGeneration)") { image = await model.favouritePreview(at: time, width: 600) }
    }
}
