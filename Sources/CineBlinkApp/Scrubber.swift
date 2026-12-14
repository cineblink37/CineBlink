import SwiftUI
import Combine
import AppKit
import CineBlinkCore

// MARK: - Model

enum ScrubRange: String, CaseIterable, Identifiable {
    case shot = "This shot", s30 = "±30 s", m2 = "±2 min", whole = "Whole film"
    var id: String { rawValue }
    var seconds: Double? {
        switch self {
        case .s30: return 30
        case .m2: return 120
        case .shot, .whole: return nil
        }
    }
}

@MainActor
final class ScrubberModel: ObservableObject {
    let app: AppModel
    let input: URL
    let info: VideoInfo
    let tools: Tools

    @Published private(set) var position = 0.0 { didSet { ensureVisible(); updatePlayheadShot() } }   // seconds, snapped to whole frames
    @Published var viewStart = 0.0                  // timeline: first visible second
    @Published var viewSpan = 1.0                   // timeline: visible seconds (= duration when not zoomed)
    @Published private(set) var anchor = 0.0        // centre of the slider range
    @Published var range: ScrubRange = .shot { didSet { anchor = position } }
    @Published private(set) var image: NSImage?
    @Published private(set) var loading = false
    @Published var message: String?
    /// Cinema mode: real full screen with the picture only (the keys keep working), to watch the film and take stills.
    @Published var cinema = false {
        didSet {
            guard cinema != oldValue else { return }
            if isPlaying { stopPlayback(); startPlayback() } else { requestFrame() }     // the picture is made larger for the big screen
        }
    }
    /// Cinema mode at full resolution: as wide as the screen in pixels, but never wider than the film (even number).
    private var fullWidth: Int {
        let screen = (NSScreen.main?.frame.width ?? 1440) * (NSScreen.main?.backingScaleFactor ?? 2)
        return max(960, Int(min(screen, CGFloat(max(info.width, 960)), 3840)) / 2 * 2)
    }
    /// The window's picture area in pixels (a retina screen counts double), so the picture is made as wide as it is shown.
    private var windowPixels: Int {
        let w = ScrubberWindow.current?.window
        return Int((w?.contentView?.bounds.width ?? 1100) * (w?.backingScaleFactor ?? 2))
    }
    private var windowWidth: Int { min(2560, max(960, min(windowPixels, max(info.width, 960)))) / 2 * 2 }
    var stillWidth: Int { cinema ? (app.cinemaFull ? fullWidth : 2560) : windowWidth }
    var playWidth: Int { cinema ? (app.cinemaFull ? fullWidth : 1600) : min(windowWidth, 1280) }
    @Published private(set) var isPlaying = false
    @Published private(set) var playDirection = 1     // 1 = forward, -1 = backward
    @Published private(set) var playSpeed = 1         // 1, 2, 4 or 8 times
    @Published var soundOn = true
    @Published var showMusic = false               // the music lane under the timeline (the window grows)

    private var playTask: Task<Void, Never>?
    private var playID = UUID()
    private var fetch: Task<Void, Never>?
    private var latest = UUID()
    private let dir: URL
    private var counter = 0

    init(app: AppModel, input: URL, info: VideoInfo, tools: Tools, start: Double) {
        self.app = app; self.input = input; self.info = info; self.tools = tools
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("cineblink-scrub-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        viewSpan = max(info.duration, 1)
        setPosition(start, recenter: true)
    }

    @Published var subsOn = true                       // subtitles in this window (only when some are loaded)
    /// The info the pictures of this window are made with: with the subtitles, if they are loaded and switched on.
    var viewInfo: VideoInfo { subsOn ? app.infoWithSubtitles(info) : info }

    var fps: Double { max(info.fps, 1) }
    var maxTime: Double { info.duration > 0 ? max(0, info.duration - 1 / fps) : 24 * 3600 }
    /// The shot a time belongs to (the last shot that starts at or before it).
    func shot(at t: Double) -> Shot? { app.shots.last(where: { $0.start <= t + 0.5 / fps }) }
    var currentShot: Shot? { shot(at: position) }

    /// Slider range: exactly the current shot, from its first to its last frame. (The "This shot" zoom of the timeline
    /// shows three shots before and after it.)
    var lower: Double {
        switch range {
        case .shot: return shot(at: anchor)?.start ?? 0
        case .whole: return 0
        default: return max(0, anchor - (range.seconds ?? 0))
        }
    }
    var upper: Double {
        switch range {
        case .shot:
            guard let s = shot(at: anchor) else { return max(maxTime, 1 / fps) }
            return max(min(s.end, maxTime), s.start + 1 / fps)
        case .whole: return max(maxTime, 1 / fps)
        default: return max(min(maxTime, anchor + (range.seconds ?? 0)), lower + 1 / fps)
        }
    }
    var frameNumber: Int { Int((position * fps).rounded()) }

    /// Exact start times of all shots (the first frame after each cut).
    var starts: [Double] { app.shots.map { $0.start } }

    /// Shots longer than this are marked red on the timeline.
    var longLimit: Double { app.longShotSeconds }

    /// Long shots with how long they are (0...1) – the timeline colours them gradually, not red or nothing.
    var holes: [(start: Double, end: Double, severity: Double)] {
        app.shots.compactMap { sh in
            let sev = app.severity(ofLength: sh.length)
            return sev > 0 ? (sh.start, sh.start + sh.length, sev) : nil
        }
    }

    // MARK: Timeline zoom

    var duration: Double { max(info.duration, 1) }
    var isZoomed: Bool { viewSpan < duration - 0.001 }

    private func clampView() {
        viewSpan = min(duration, max(2, viewSpan))
        viewStart = min(max(0, viewStart), max(0, duration - viewSpan))
    }

    /// `factor` > 1 zooms in, < 1 out. The time under `focus` (default: the playhead) stays where it is on screen.
    func zoom(by factor: Double, around focus: Double? = nil) {
        let f = focus ?? position
        let rel = min(1, max(0, (f - viewStart) / max(viewSpan, 0.001)))
        let newSpan = min(duration, max(2, viewSpan / max(factor, 0.01)))
        viewStart = f - rel * newSpan
        viewSpan = newSpan
        clampView()
    }

    func pan(bySeconds d: Double) { viewStart += d; clampView() }
    func panTo(center t: Double) { viewStart = t - viewSpan / 2; clampView() }
    func fitTimeline() { viewStart = 0; viewSpan = duration }

    /// Shows the current shot with a little room on both sides.
    func zoomToShot() {
        guard let s = currentShot else { return }
        let (a, b) = neighbourhood(of: s)
        let length = max(b - a, 2)
        viewSpan = length * 1.06
        viewStart = a - length * 0.03
        clampView()
    }

    /// The shot with the three shots before and the three after it: from the start of the first to the end of the last.
    func neighbourhood(of s: Shot) -> (Double, Double) {
        let all = app.shots
        guard let i = all.firstIndex(where: { $0.id == s.id }) else { return (s.start, s.end) }
        return (all[max(0, i - 3)].start, all[min(all.count - 1, i + 3)].end)
    }

    /// Tells the browser in the main window which shot the playhead is in, so its still is highlighted and scrolled into view.
    private func updatePlayheadShot() {
        let id = shot(at: position)?.id
        // publish on the next turn of the run loop: changing it in the middle of a drag or a view update can get lost
        DispatchQueue.main.async { [weak self] in
            guard let self, self.app.playheadShot != id else { return }
            self.app.playheadShot = id
        }
    }

    /// Keeps the playhead on screen when it moves (playing, stepping, jumping to the next shot).
    private func ensureVisible() {
        guard isZoomed, position < viewStart || position > viewStart + viewSpan else { return }
        viewStart = position - viewSpan * 0.25
        clampView()
    }

    var positionBinding: Binding<Double> {
        Binding(get: { self.position }, set: { self.setPosition($0) })
    }

    // MARK: Navigation

    func setPosition(_ t: Double, recenter: Bool = false) {
        stopPlayback()
        let clamped = min(max(0, t), maxTime)
        position = (clamped * fps).rounded() / fps
        if recenter || position < lower - 0.5 / fps || position > upper + 0.5 / fps { anchor = position }
        updatePlayheadShot()
        requestFrame()
    }

    func jump(to t: Double) { message = nil; setPosition(t, recenter: true) }
    func step(_ frames: Int) { message = nil; setPosition(position + Double(frames) / fps) }

    func nextCut() {
        message = nil
        if let t = starts.first(where: { $0 > position + 0.5 / fps }) { setPosition(t) }
    }

    func prevCut() {
        message = nil
        if let t = starts.last(where: { $0 < position - 0.5 / fps }) { setPosition(t) }
    }

    // MARK: Frame loading (latest request wins)

    func refreshFrame() { if !isPlaying { requestFrame() } }

    private func requestFrame() {
        fetch?.cancel()
        let t = position
        let id = UUID()
        latest = id
        loading = true
        fetch = Task {
            try? await Task.sleep(nanoseconds: 60_000_000)      // debounce fast scrubbing
            if Task.isCancelled { return }
            // the picture is made like the playback frames (same filter, same colour space), so nothing shifts when playing starts
            let cg = await stillFrame(tools: tools, input: input, info: viewInfo, time: t, width: stillWidth,
                                      boost: app.boostPreview && info.isHDROrLog)
            guard !Task.isCancelled, latest == id else { return }
            if let cg { image = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height)) }
            loading = false
        }
    }

    // MARK: Playback (video via ffmpeg in real time; sound decoded by ffmpeg and played by the audio engine)

    var hasSound: Bool { true }

    var speedLabel: String { "\(playDirection > 0 ? "▶" : "◀") \(playSpeed)×" }
    /// Settings ▸ Playback ▸ Sound offset, in frames: positive = the sound plays earlier, negative = later.
    private var audioOffset: Double {
        let frames = UserDefaults.standard.object(forKey: "soundOffsetFrames") as? Int ?? 0
        return Double(frames) / fps
    }
    private let sound = SoundPlayer()
    private var wantsSoundFor: UUID?                  // the playback that gets sound once its first picture is there

    private func firstPicture(id: UUID) {
        guard wantsSoundFor == id, playID == id else { return }
        wantsSoundFor = nil
        sound.pictureReady()
    }

    /// Space: play forward at normal speed, or pause.
    func togglePlay() {
        if isPlaying { stopPlayback() } else { playDirection = 1; playSpeed = 1; startPlayback() }
    }

    /// L = forward, J = backward. Pressing the same key again while playing doubles the speed (2×, 4×, 8×);
    /// the other key turns around at normal speed.
    func shuttle(_ direction: Int) {
        message = nil
        if isPlaying && playDirection == direction { playSpeed = min(8, playSpeed * 2) }
        else { playDirection = direction; playSpeed = 1 }
        if isPlaying { stopPlayback() }          // go on from the current frame with the new direction / speed
        startPlayback()
    }

    /// K = stop.
    func pausePlayback() { stopPlayback() }

    func startPlayback() {
        guard !isPlaying else { return }
        fetch?.cancel(); loading = false; message = nil
        isPlaying = true
        let id = UUID(); playID = id
        let start = position, tools = self.tools, input = self.input, info = self.info
        let boost = app.boostPreview && info.isHDROrLog
        let fps = self.fps
        let direction = playDirection, speed = playSpeed
        // The sound starts together with the first picture. (Started earlier, it ran ahead by as long as ffmpeg needs to
        // open the film, seek and decode the first frame, which is often a second or more.)
        let wantsSound = self.soundOn && direction > 0 && speed == 1
        wantsSoundFor = wantsSound ? id : nil
        if wantsSound { self.sound.start(tools: tools, input: input, from: start, offset: audioOffset) }
        playTask = Task {
            if direction > 0 {
                await streamFrames(tools: tools, input: input, info: viewInfo, start: start, width: playWidth, boost: boost,
                                   speed: speed) { cg, n in
                    let img = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
                    Task { @MainActor in
                        self.firstPicture(id: id)
                        self.playbackFrame(img, index: n, start: start, fps: fps, id: id)
                    }
                }
            } else {
                await streamFramesReverse(tools: tools, input: input, info: viewInfo, start: start, width: playWidth,
                                          boost: boost, speed: speed) { cg, time in
                    let img = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
                    Task { @MainActor in self.playbackFrameAt(img, time: time, id: id) }
                }
            }
            if playID == id { stopPlayback() }      // reached the start or the end of the film
        }
    }

    private func playbackFrame(_ img: NSImage, index: Int, start: Double, fps: Double, id: UUID) {
        playbackFrameAt(img, time: start + Double(index) / fps, id: id)
    }

    private func playbackFrameAt(_ img: NSImage, time: Double, id: UUID) {
        guard isPlaying, playID == id else { return }
        image = img
        position = min(max(time, 0), maxTime)
        if position < lower || position > upper { anchor = position }
        updatePlayheadShot()
    }

    func stopPlayback() {
        guard isPlaying else { return }
        isPlaying = false
        playID = UUID()
        playTask?.cancel(); sound.stop()
        playTask = nil
    }

    // MARK: Actions

    /// The picture of a favorite just kept: shown small in the top left corner for two seconds, then it fades slowly.
    @Published var flashImage: NSImage?
    @Published var flashShown = false
    private var flashToken = UUID()

    func addFavourite() {
        let added = app.addFavourite(at: position)
        if let img = image {
            flashImage = img; flashShown = true
            let t = UUID(); flashToken = t
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
                if self?.flashToken == t { self?.flashShown = false }
            }
        }
        message = added ? "Added \(timecodeColon(position, fps: fps)) to the favorites."
                        : "\(timecodeColon(position, fps: fps)) is already a favorite."
    }

    func addAsShot() {
        app.addManualShot(at: position)
        message = "Added \(timecodeColon(position, fps: fps)) to the shot list."
    }

    func exportCurrent() async {
        guard let outDir = app.outDir else { message = "Choose an output folder in the main window first."; return }
        let film = input.deletingPathExtension().lastPathComponent
        let name = exportFileName(film: film, time: position, fps: info.fps, format: app.format)
        try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        message = "Exporting…"
        if let err = await exportFrame(tools: tools, input: input, info: app.exportInfo(info), time: position,
                                       format: app.format, to: outDir.appendingPathComponent(name)) {
            message = "Error: \(err)"
        } else {
            message = "Saved \(name)"
        }
    }

    func cleanup() {
        app.playheadShot = nil
        stopPlayback()
        fetch?.cancel()
        try? FileManager.default.removeItem(at: dir)
    }
}

// MARK: - Window

@MainActor
final class ScrubberWindow: NSObject, NSWindowDelegate {
    static var current: ScrubberWindow?
    let window: NSWindow
    let model: ScrubberModel
    private var creditsWatch: AnyCancellable?
    private var musicWatch: AnyCancellable?
    private let laneHeight: CGFloat = 122

    /// "Scrub – Title (Year)"; the file name only while the title is not known.
    private func updateTitle() {
        let c = model.app.credits
        let title = c.title.trimmingCharacters(in: .whitespaces)
        let name = title.isEmpty ? model.input.lastPathComponent
                                 : title + (c.year.isEmpty ? "" : " (\(c.year))")
        window.title = name
    }

    static func show(app: AppModel, input: URL, info: VideoInfo, tools: Tools, start: Double) {
        if let c = current, c.model.input == input {
            c.model.jump(to: start)
            c.window.makeKeyAndOrderFront(nil)
            return
        }
        current?.window.close()
        let w = ScrubberWindow(model: ScrubberModel(app: app, input: input, info: info, tools: tools, start: start))
        current = w
        w.window.makeKeyAndOrderFront(nil)
    }

    private init(model: ScrubberModel) {
        self.model = model
        // The window follows the picture's aspect ratio: the picture area is as wide as the window, as high as the picture needs.
        let aspect = max(0.5, min(4, model.info.displayAspect))
        let visible = NSScreen.main?.visibleFrame.size ?? NSSize(width: 1440, height: 900)
        let width = min(1100, visible.width * 0.9)
        let chrome: CGFloat = 362                                   // everything under the picture
        let height = max(560, min(visible.height * 0.92, (width - 40) / aspect + chrome))
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height),
                          styleMask: [.titled, .closable, .resizable, .miniaturizable],
                          backing: .buffered, defer: false)
        super.init()
        updateTitle()
        creditsWatch = model.app.$credits.receive(on: DispatchQueue.main).sink { [weak self] _ in self?.updateTitle() }
        window.identifier = NSUserInterfaceItemIdentifier("cineblink.scrubber")
        window.isReleasedWhenClosed = false
        window.collectionBehavior.insert(.fullScreenPrimary)
        window.contentView = NSHostingView(rootView: ScrubberView(model: model))
        window.minSize = NSSize(width: 800, height: 560)
        window.delegate = self
        window.center()
        musicWatch = model.$showMusic.dropFirst().receive(on: DispatchQueue.main).sink { [weak self] on in self?.growForMusic(on) }
    }

    /// The window grows by the height of the music lane (and shrinks again); not in full screen.
    private func growForMusic(_ on: Bool) {
        guard !window.styleMask.contains(.fullScreen) else { return }
        var f = window.frame
        let visible = (window.screen ?? NSScreen.main)?.visibleFrame ?? f
        let delta = on ? laneHeight : -laneHeight
        let newH = min(max(f.height + delta, window.minSize.height), visible.height)
        f.origin.y -= newH - f.height          // the top edge stays where it is
        f.size.height = newH
        if f.minY < visible.minY { f.origin.y = visible.minY }
        window.setFrame(f, display: true, animate: true)
    }

    private var cinemaOwnsFullScreen = false

    /// Cinema mode on / off: the window goes to full screen (if it is not there yet) and the controls disappear.
    func setCinema(_ on: Bool) {
        guard on != model.cinema else { return }
        model.cinema = on
        let isFull = window.styleMask.contains(.fullScreen)
        if on {
            if !isFull { cinemaOwnsFullScreen = true; window.toggleFullScreen(nil) }
            NSCursor.setHiddenUntilMouseMoves(true)
        } else if cinemaOwnsFullScreen, isFull {
            cinemaOwnsFullScreen = false
            window.toggleFullScreen(nil)
        }
    }

    /// Left full screen by other means (green button, Esc): cinema mode ends with it.
    func windowDidExitFullScreen(_ notification: Notification) {
        if model.cinema { cinemaOwnsFullScreen = false; model.cinema = false }
    }

    func windowWillClose(_ notification: Notification) {
        model.cleanup()
        ScopesWindow.current?.window.close()
        if ScrubberWindow.current === self { ScrubberWindow.current = nil }
    }
}

// MARK: - View

struct ScrubberView: View {
    @ObservedObject var model: ScrubberModel

    var body: some View {
        if model.cinema {
            CinemaView(model: model)
        } else {
            controls
        }
    }

    private var controls: some View {
        VStack(spacing: 10) {
            ZStack {
                Color.black
                if let img = model.image {
                    Image(nsImage: img).resizable().aspectRatio(contentMode: .fit)
                }
            }
            .overlay(alignment: .topTrailing) {
                if model.loading { ProgressView().controlSize(.small).padding(10) }
            }
            .overlay(alignment: .topLeading) { FavouriteFlash(model: model) }
            .frame(minHeight: 300)
            .layoutPriority(1)

            HStack {
                Text(timecodeColon(model.position, fps: model.fps)).font(.title3).monospacedDigit()
                Text("frame \(model.frameNumber)").foregroundStyle(.secondary).monospacedDigit()
                Spacer()
            }

            ShotInfoLine(model: model)

            VStack(spacing: 3) {
                CutTimeline(model: model, app: model.app)
                    .frame(height: 46)
                    .help("The whole film: blue lines = cuts (numbered when zoomed in), orange to red = shots longer than \(Int(model.longLimit)) s, the longer the redder (check them for missed cuts). Click or drag to jump.")
                if model.showMusic { MusicLane(model: model, app: model.app) }
                HStack(spacing: 8) {
                    Button("−") { model.zoom(by: 0.5) }.help("Zoom out (−)")
                    Button("+") { model.zoom(by: 2) }.help("Zoom in (+)")
                    Button("Fit") { model.fitTimeline() }.help("Show the whole film (0)")
                    Button("This shot") { model.zoomToShot() }.help("Zoom to the current shot")
                    Text("showing \(timecodeColon(model.viewSpan, fps: model.fps)) of \(timecodeColon(model.duration, fps: model.fps))")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Text("Timeline: pinch or scroll up / down = zoom the strip · swipe left / right = scroll the strip (the playhead stays) · click or drag = jump to that time")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .controlSize(.small)
            }

            Slider(value: model.positionBinding, in: model.lower...model.upper)

            HStack(spacing: 8) {
                Button(model.isPlaying ? "⏸ Pause" : "▶ Play") { model.togglePlay() }
                    .help("Space. J ◀ / K stop / L ▶, press J or L again for 2× 4× 8×")
                if model.isPlaying {
                    Text(model.speedLabel).font(.system(.body, design: .monospaced).bold()).frame(minWidth: 44)
                }
                Divider().frame(height: 16)
                if model.hasSound {
                    ToggleChip(title: "Sound", icon: "speaker.wave.2", on: Binding(get: { model.soundOn }, set: { model.soundOn = $0 }))
                        .disabled(model.isPlaying)
                        .help("Plays the film's sound, started together with the first picture. Fine-tune it in Settings ▸ Playback.")
                }
                ToggleChip(title: "Music", icon: "music.note", on: Binding(get: { model.showMusic }, set: { on in
                    model.showMusic = on
                    if on { model.app.wantMusic() }
                }))
                    .help("Shows the sound of the film under the timeline, with the passages that have music. The sound is read after the cuts have been analysed.")
                Spacer()
                if model.app.subtitleFile != nil {
                    ToggleChip(title: "Subtitles", icon: "captions.bubble", on: Binding(get: { model.subsOn }, set: { model.subsOn = $0; model.refreshFrame() }))
                        .help("Shows the loaded subtitles in this window")
                }
                Button("Cinema Mode") { ScrubberWindow.current?.setCinema(true) }
                    .help("Real full screen with the picture only, to watch the film and take stills. J K L, Space, ← →, ↑ ↓ and F keep working. Key: C. Esc leaves it.")
                Button { NSApp.keyWindow?.toggleFullScreen(nil) } label: { Image(systemName: "arrow.up.left.and.arrow.down.right") }
                    .help("Full screen with the controls (Return). Esc leaves full screen.")
            }
            .overlay(HStack(spacing: 8) {                 // previous / next cut: in the middle of the window
                Button("⏮ Previous cut") { model.prevCut() }
                Button("Next cut ⏭") { model.nextCut() }
            })

            HStack(spacing: 8) {
                Text("TOOLS").font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary)
                Button("Check music") { model.app.checkMusic() }.controlSize(.small).help("Opens the music list: title, composer, label … for every music passage")
                Button("Check shot") { model.app.openShotCheck(at: model.position) }
                    .controlSize(.small)
                    .help("Opens the shot check on the shot you are in: it shows which changes inside it were turned down, and why")
                Button("Scopes") { ScopesWindow.show(for: model) }
                    .controlSize(.small)
                    .help("Opens the scopes: parade, waveform, vectorscope and histogram of this picture (key S)")
                Button("Add as new shot") { model.addAsShot() }
                    .controlSize(.small)
                    .help("Adds this exact frame to the shot list in the main window")
                Spacer()
                Button { model.addFavourite() } label: {
                    Text("Favorite still").foregroundColor(Color(red: 0.92, green: 0.64, blue: 0.64))
                        .padding(.horizontal, 10).padding(.vertical, 3)
                        .background(RoundedRectangle(cornerRadius: 5).fill(Color(red: 0.30, green: 0.13, blue: 0.13)))
                        .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color(red: 0.50, green: 0.24, blue: 0.24), lineWidth: 1))
                }
                .buttonStyle(.plain)
                .help("Keeps this exact frame as a favorite (in the original resolution). It does not become a shot. Key: F")
                Button("Export frame") { Task { await model.exportCurrent() } }
            }

            Text(model.message ?? "J K L = back / stop / forward (again = 2× 4× 8×) · Space = play / pause · F = favorite this still · S = scopes · C = cinema mode · Return = full screen · ← → = 1 frame · ⇧ ← → = 10 frames · ↑ ↓ = previous / next cut · + − 0 = zoom the strip · Esc = leave full screen / close")
                .font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(12)
    }
}

/// The film as one strip: a blue line for every cut, red for long shots, white = playhead. It can be zoomed
/// (pinch, scroll, + / −) and moved (swipe sideways); the thin bar on top shows which part is visible.
struct CutTimeline: NSViewRepresentable {
    @ObservedObject var model: ScrubberModel
    @ObservedObject var app: AppModel            // so the strip follows new / changed shots

    func makeNSView(context: Context) -> TimelineNSView { TimelineNSView() }

    func updateNSView(_ v: TimelineNSView, context: Context) {
        v.duration = model.duration; v.fps = model.fps
        v.viewStart = model.viewStart; v.viewSpan = model.viewSpan
        v.position = model.position
        v.starts = app.shots.map { ($0.start, $0.number) }
        v.holes = model.holes
        // the average colour of every shot, the same colours as the strip above the shots in the main window
        let shots = app.shots
        v.shotColors = shots.enumerated().compactMap { i, s in
            guard let c = app.colorsByShot[s.id] else { return nil }
            let end = i + 1 < shots.count ? shots[i + 1].start : model.duration
            return (s.start, end, NSColor(srgbRed: CGFloat(c.r) / 255, green: CGFloat(c.g) / 255, blue: CGFloat(c.b) / 255, alpha: 1))
        }
        v.onScrub = { [weak model] t in model?.jump(to: t) }
        v.onZoom = { [weak model] factor, focus in model?.zoom(by: factor, around: focus) }
        v.onPan = { [weak model] seconds in model?.pan(bySeconds: seconds) }
        v.onOverview = { [weak model] t in model?.panTo(center: t) }
        v.needsDisplay = true
    }
}

final class TimelineNSView: NSView {
    var duration = 1.0, fps = 24.0, viewStart = 0.0, viewSpan = 1.0, position = 0.0
    var starts: [(time: Double, number: Int)] = []
    var holes: [(start: Double, end: Double, severity: Double)] = []
    var shotColors: [(start: Double, end: Double, color: NSColor)] = []
    var onScrub: ((Double) -> Void)?
    var onZoom: ((Double, Double) -> Void)?       // factor, time under the cursor
    var onPan: ((Double) -> Void)?                // seconds
    var onOverview: ((Double) -> Void)?           // centre time

    private var hoverX: CGFloat?
    private var draggingOverview = false
    private let overviewH: CGFloat = 6, stripY: CGFloat = 9, stripH: CGFloat = 22

    override var isFlipped: Bool { true }
    private var zoomed: Bool { viewSpan < duration - 0.001 }
    private func x(_ t: Double) -> CGFloat { CGFloat((t - viewStart) / max(viewSpan, 0.001)) * bounds.width }
    private func time(at px: CGFloat) -> Double { viewStart + Double(px / max(bounds.width, 1)) * viewSpan }
    private func clamped(_ t: Double) -> Double { min(max(0, t), duration) }

    // MARK: drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let w = bounds.width
        let strip = NSRect(x: 0, y: stripY, width: w, height: stripH)

        if zoomed {                                                  // overview bar: where we are in the film
            NSColor.white.withAlphaComponent(0.12).setFill()
            NSRect(x: 0, y: 0, width: w, height: overviewH).fill()
            NSColor.controlAccentColor.withAlphaComponent(0.8).setFill()
            NSRect(x: CGFloat(viewStart / duration) * w, y: 0,
                   width: max(4, CGFloat(viewSpan / duration) * w), height: overviewH).fill()
        }

        NSColor.gray.withAlphaComponent(0.22).setFill()
        NSBezierPath(roundedRect: strip, xRadius: 3, yRadius: 3).fill()
        ctx.saveGState()
        NSBezierPath(rect: strip).addClip()

        // the colour of every shot
        for sc in shotColors where sc.end > viewStart && sc.start < viewStart + viewSpan {
            sc.color.setFill()
            let x0 = max(0, x(sc.start)), x1 = min(w, x(sc.end))
            NSRect(x: x0, y: stripY, width: max(1, x1 - x0) + 0.6, height: stripH).fill()
        }

        let visible = starts.filter { $0.time >= viewStart && $0.time <= viewStart + viewSpan }
        let path = NSBezierPath()
        path.lineWidth = viewSpan < 120 ? 1.5 : 0.75
        for s in visible {
            let px = (x(s.time)).rounded() + 0.5
            path.move(to: NSPoint(x: px, y: stripY)); path.line(to: NSPoint(x: px, y: stripY + stripH))
        }
        // thin dark cut lines so the colours stay in front
        NSColor.black.withAlphaComponent(shotColors.isEmpty ? 0.9 : 0.35).setStroke()
        path.stroke()

        // shot numbers, where there is room for them
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 9),
                                                    .foregroundColor: NSColor.white.withAlphaComponent(0.9)]
        for (i, s) in visible.enumerated() {
            let px = x(s.time)
            let nextPx = i + 1 < visible.count ? x(visible[i + 1].time) : w
            if nextPx - px > 34 { ("\(s.number)" as NSString).draw(at: NSPoint(x: px + 3, y: stripY + 5), withAttributes: attrs) }
        }
        ctx.restoreGState()

        // ruler
        let steps: [Double] = [0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 900, 1800, 3600, 7200]
        let pxPerSec = w / CGFloat(max(viewSpan, 0.001))
        let step = steps.first { CGFloat($0) * pxPerSec >= 80 } ?? 7200
        let rulerAttrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 9),
                                                         .foregroundColor: NSColor.secondaryLabelColor]
        var t = (viewStart / step).rounded(.up) * step
        NSColor.secondaryLabelColor.setStroke()
        let ticks = NSBezierPath()
        while t <= viewStart + viewSpan {
            let px = x(t).rounded() + 0.5
            ticks.move(to: NSPoint(x: px, y: stripY + stripH)); ticks.line(to: NSPoint(x: px, y: stripY + stripH + 4))
            (label(t, step: step) as NSString).draw(at: NSPoint(x: px + 2, y: stripY + stripH + 3), withAttributes: rulerAttrs)
            t += step
        }
        ticks.lineWidth = 1; ticks.stroke()

        // playhead
        if position >= viewStart && position <= viewStart + viewSpan {
            NSColor.white.setFill()
            NSRect(x: x(position) - 1, y: stripY - 2, width: 2, height: stripH + 4).fill()
        }

        // time under the cursor
        if let hx = hoverX {
            NSColor.white.withAlphaComponent(0.35).setFill()
            NSRect(x: hx, y: stripY, width: 1, height: stripH).fill()
            let text = timecodeColon(time(at: hx), fps: fps) as NSString
            let size = text.size(withAttributes: attrs)
            let bx = min(max(0, hx + 6), w - size.width - 8)
            NSColor.black.withAlphaComponent(0.7).setFill()
            NSBezierPath(roundedRect: NSRect(x: bx, y: stripY + 2, width: size.width + 8, height: size.height + 2),
                         xRadius: 3, yRadius: 3).fill()
            text.draw(at: NSPoint(x: bx + 4, y: stripY + 3), withAttributes: attrs)
        }
    }

    private func label(_ t: Double, step: Double) -> String {
        let total = Int(t.rounded(.down))
        let h = total / 3600, m = (total / 60) % 60, s = total % 60
        if step < 1 { return timecodeColon(t, fps: fps) }
        return String(format: "%d:%02d:%02d", h, m, s)
    }

    // MARK: mouse, trackpad

    override func mouseDown(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        draggingOverview = zoomed && p.y < overviewH + 3
        handle(p)
    }
    override func mouseDragged(with e: NSEvent) { handle(convert(e.locationInWindow, from: nil)); hoverX = nil }

    private func handle(_ p: NSPoint) {
        if draggingOverview { onOverview?(clamped(Double(p.x / max(bounds.width, 1)) * duration)) }
        else { onScrub?(clamped(time(at: p.x))) }
    }

    override func scrollWheel(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        let k: Double = e.hasPreciseScrollingDeltas ? 1 : 6            // a mouse wheel reports coarse steps
        let dx = Double(e.scrollingDeltaX) * k, dy = Double(e.scrollingDeltaY) * k
        if abs(dx) > abs(dy) || e.modifierFlags.contains(.shift) {
            let d = abs(dx) > abs(dy) ? dx : dy
            onPan?(-d / Double(max(bounds.width, 1)) * viewSpan)       // the film follows the fingers
        } else if dy != 0 {
            onZoom?(exp(dy * 0.012), time(at: p.x))
        }
    }

    override func magnify(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        onZoom?(1 + Double(e.magnification), time(at: p.x))
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }
    override func mouseMoved(with e: NSEvent) { hoverX = convert(e.locationInWindow, from: nil).x; needsDisplay = true }
    override func mouseExited(with e: NSEvent) { hoverX = nil; needsDisplay = true }
}

/// Where the current shot begins and ends, and where its neighbours end / begin (the timecodes must join up).
struct ShotInfoLine: View {
    @ObservedObject var model: ScrubberModel
    var body: some View {
        let shots = model.app.shots
        if let s = model.currentShot {
            let prev = shots.first(where: { $0.number == s.number - 1 })
            let next = shots.first(where: { $0.number == s.number + 1 })
            let fps = model.fps
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 10) {
                    Text("Shot \(s.number) / \(shots.count)").bold()
                    Text("\(timecodeColon(s.start, fps: fps)) → \(timecodeColon(s.end, fps: fps))").monospacedDigit()
                    Text(timecodeColon(s.length, fps: fps)).foregroundStyle(.secondary)
                    let sev = model.app.severity(ofLength: s.length)
                    if sev >= 0.5 { Text("⚠ very long shot – look for missed cuts").foregroundColor(.orange) }
                    else if sev > 0 { Text("long shot").foregroundStyle(.secondary) }
                    if s.timeJump > 0 { Text("⚠ \(Int((s.timeJump * fps).rounded())) frames missing in the file's timestamps before this shot").foregroundColor(.orange) }
                    Spacer()
                }
                HStack(spacing: 10) {
                    Text(prev.map { "previous shot ends \(timecodeColon($0.end, fps: fps))" } ?? "first shot")
                    Text("·")
                    Text(next.map { "next shot starts \(timecodeColon($0.start, fps: fps))" } ?? "last shot")
                    Spacer()
                }.foregroundStyle(.secondary)
            }
            .font(.caption)
        }
    }
}


// MARK: - Music lane

/// Under the timeline: loudness of the film's sound, with the passages that have music marked (same time axis as the timeline).
struct MusicLane: View {
    @ObservedObject var model: ScrubberModel
    @ObservedObject var app: AppModel

    var body: some View {
        ZStack {
            Canvas { ctx, size in draw(ctx, size) }
            if let p = app.musicProgress {
                Text("Reading the sound… \(Int(p * 100)) %").font(.caption).foregroundColor(.secondary)
            } else if app.musicTrack == nil {
                Text(app.musicMessage ?? (app.progress != nil ? "Waiting for the cuts to be analysed, then the sound is read…" : "No music data yet."))
                    .font(.caption).foregroundColor(.secondary)
            }
        }
        .frame(height: 112)
        .background(Color.black.opacity(0.85))
        .cornerRadius(3)
        .overlay(LaneInput(model: model))
        .overlay(alignment: .topTrailing) {
            if app.musicTrack != nil {
                HStack(spacing: 4) {
                    Button("Music list") { app.openMusicList() }.help("Opens the music cue list: title, composer, label … for every passage")
                    Button("Export CSV") { app.exportMusicCSV() }.help("Saves the music cue list as a CSV file")
                }
                .controlSize(.mini).padding(.top, 3).padding(.trailing, 4)
            }
        }
        .help("The film's sound: orange = music, grey = other sound. The bar above shows the passages found. Click or drag to jump. The limits are in Settings ▸ Music.")
    }

    private func draw(_ ctx: GraphicsContext, _ size: CGSize) {
        drawMusicLane(ctx, size, app: app, viewStart: model.viewStart, span: model.viewSpan, duration: model.duration, position: model.position)
    }
}

/// The loudness of the film as bars in the colours of the shots, the music passages as an orange bar, the shot colours underneath.
/// Used by the music lane of the scrub window and by Analysis ▸ Sound ▸ Music.
@MainActor func drawMusicLane(_ ctx: GraphicsContext, _ size: CGSize, app: AppModel, viewStart: Double, span spanIn: Double, duration: Double, position: Double?) {

        guard let t = app.musicTrack, t.step > 0 else { return }
        let w = size.width, topH: CGFloat = 2, colorH: CGFloat = 12, passH: CGFloat = 8, h = size.height - topH - passH - colorH - 4
        let span = max(spanIn, 0.001)
        func x(_ time: Double) -> CGFloat { CGFloat((time - viewStart) / span) * w }
        // passages
        for p in app.musicParts where p.end > viewStart && p.start < viewStart + span {
            let a = max(0, x(p.start)), b = min(w, x(p.end))
            ctx.fill(Path(CGRect(x: a, y: topH + h + 2, width: max(1, b - a), height: passH)), with: .color(.orange))
        }
        // loudness: one bar per pixel column
        let cols = max(1, Int(w))
        let n = t.level.count
        var playMusic = [Bool](repeating: false, count: n)
        for p in app.musicParts {
            let a = max(0, Int(p.start / t.step)), b = min(n, Int((p.end / t.step).rounded(.up)))
            if a < b { for i in a..<b { playMusic[i] = true } }
        }
        // film colours for the bars: the average colour of the shot at that time, lifted so it shows on black
        let shots0 = app.shots
        let starts0 = shots0.map { $0.start }
        func barColor(_ time: Double, music: Bool) -> Color? {
            var lo = 0, hi = starts0.count
            while lo < hi { let mid = (lo + hi) / 2; if starts0[mid] <= time { lo = mid + 1 } else { hi = mid } }
            guard lo > 0, let c = app.colorsByShot[shots0[lo - 1].id] else { return nil }
            var r = Double(c.r) / 255, g = Double(c.g) / 255, b = Double(c.b) / 255
            let m = max(r, g, b, 0.01)
            let k = (music ? 0.95 : 0.55) / m                      // same hue as the colour bands, only brightness changes
            r = min(1, r * k); g = min(1, g * k); b = min(1, b * k)
            return Color(.sRGB, red: r, green: g, blue: b, opacity: 1)
        }
        let useLufs = (t.lufs?.isEmpty == false)
        let floorDB: Float = useLufs ? -55 : -60, ceilDB: Float = useLufs ? -5 : 0     // LUFS: −55 … −5; before that RMS dBFS −60 … 0
        for c in 0..<cols {
            let t0 = viewStart + Double(c) / Double(cols) * span
            let t1 = t0 + span / Double(cols)
            let i0 = max(0, Int(t0 / t.step)), i1 = min(n - 1, max(i0, Int(t1 / t.step)))
            guard i0 < n else { continue }
            var peak: Float = -90, isMusic = false
            for i in i0...i1 {
                peak = max(peak, useLufs ? (t.lufs?[min(i, (t.lufs?.count ?? 1) - 1)] ?? -70) : t.level[i])
                if playMusic[i] { isMusic = true }
            }
            let norm = CGFloat(min(1, max(0, (peak - floorDB) / (ceilDB - floorDB))))
            let bar = max(1, norm * h)
            ctx.fill(Path(CGRect(x: CGFloat(c), y: topH + h - bar, width: 1, height: bar)),
                     with: .color((barColor(t0, music: isMusic) ?? Color.gray).opacity(isMusic ? 1 : 0.75)))

        }
        // scale: faint lines with LUFS values
        if useLufs {
            for v in [-10, -20, -30, -40] {
                let y = topH + h - CGFloat((Float(v) - floorDB) / (ceilDB - floorDB)) * h
                ctx.fill(Path(CGRect(x: 0, y: y, width: w, height: 0.5)), with: .color(.white.opacity(0.18)))
                ctx.draw(Text("\(v)").font(.system(size: 8)).foregroundColor(.white.opacity(0.5)), at: CGPoint(x: 3, y: y - 5), anchor: .leading)   // numbers on the left
            }
            ctx.draw(Text("LUFS (M)" + (t.integrated.map { String(format: " · film integrated %.1f LUFS", $0) } ?? "")).font(.system(size: 8)).foregroundColor(.white.opacity(0.5)), at: CGPoint(x: 30, y: 5), anchor: .leading)
        } else {
            ctx.draw(Text("RMS dBFS – LUFS is being measured…").font(.system(size: 8)).foregroundColor(.white.opacity(0.5)), at: CGPoint(x: 30, y: 5), anchor: .leading)
        }
        // the colour of every shot, under the volume (same time axis)
        let shots = app.shots
        for (i, s) in shots.enumerated() {
            let end = i + 1 < shots.count ? shots[i + 1].start : duration
            guard end > viewStart, s.start < viewStart + span, let c = app.colorsByShot[s.id] else { continue }
            let a = max(0, x(s.start)), b = min(w, x(end))
            ctx.fill(Path(CGRect(x: a, y: size.height - colorH, width: max(1, b - a - 0.5), height: colorH)),
                     with: .color(app.isDimmed(s.id) ? Color(white: 0.3, opacity: 0.8)
                                  : Color(.sRGB, red: Double(c.r) / 255, green: Double(c.g) / 255, blue: Double(c.b) / 255, opacity: 1)))
        }
        // playhead
        if let pos = position {
        let px = x(pos)
        if px >= 0 && px <= w { ctx.fill(Path(CGRect(x: px - 0.5, y: 0, width: 1.5, height: size.height)), with: .color(.white)) }
        }
}


/// Mouse and trackpad on the music lane: click / drag = jump, swipe = scroll, scroll up / down or pinch = zoom (like the timeline).
struct LaneInput: NSViewRepresentable {
    let model: ScrubberModel
    func makeNSView(context: Context) -> LaneInputView { LaneInputView() }
    func updateNSView(_ v: LaneInputView, context: Context) { v.model = model }
}

final class LaneInputView: NSView {
    weak var model: ScrubberModel?
    private func time(_ e: NSEvent) -> Double {
        let x = convert(e.locationInWindow, from: nil).x
        guard let m = model else { return 0 }
        return m.viewStart + Double(min(max(x, 0), bounds.width) / max(bounds.width, 1)) * m.viewSpan
    }
    override func mouseDown(with e: NSEvent) { model?.jump(to: time(e)) }
    override func mouseDragged(with e: NSEvent) { model?.jump(to: time(e)) }
    override func scrollWheel(with e: NSEvent) {
        guard let m = model else { return }
        let k: Double = e.hasPreciseScrollingDeltas ? 1 : 6
        let dx = Double(e.scrollingDeltaX) * k, dy = Double(e.scrollingDeltaY) * k
        if abs(dx) > abs(dy) || e.modifierFlags.contains(.shift) {
            let d = abs(dx) > abs(dy) ? dx : dy
            m.pan(bySeconds: -d / Double(max(bounds.width, 1)) * m.viewSpan)
        } else if dy != 0 {
            m.zoom(by: exp(dy * 0.012), around: time(e))
        }
    }
    override func magnify(with e: NSEvent) { model?.zoom(by: 1 + Double(e.magnification), around: time(e)) }
}


/// A small switch in the shape of a capsule (not a push button): filled when on, outlined when off.
struct ToggleChip: View {
    let title: String
    let icon: String
    @Binding var on: Bool
    var body: some View {
        Button { on.toggle() } label: {
            HStack(spacing: 4) {
                Image(systemName: icon).font(.system(size: 11))
                Text(title).font(.callout)
            }
            .padding(.horizontal, 10).padding(.vertical, 3)
            .background(Capsule().fill(on ? Color.accentColor.opacity(0.35) : Color.clear))
            .overlay(Capsule().stroke(on ? Color.accentColor : Color.gray.opacity(0.6), lineWidth: 1))
            .foregroundColor(on ? .white : Color.gray)
        }
        .buttonStyle(.plain)
    }
}


/// Cinema mode: only the picture on black, as large as the screen allows. The timecode shows for a moment when cinema mode starts and
/// when J, K or L is pressed (or the film stops); the still kept with F appears small at the top left.
struct CinemaView: View {
    @ObservedObject var model: ScrubberModel
    @State private var osd = true
    @State private var hideToken = UUID()

    private func ping() {
        osd = true
        let t = UUID()
        hideToken = t
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { if hideToken == t { osd = false } }
    }

    var body: some View {
        ZStack {
            Color.black
            if let img = model.image {
                Image(nsImage: img).resizable().aspectRatio(contentMode: .fit)
            }
        }
        .ignoresSafeArea()
        .overlay(alignment: .topLeading) { FavouriteFlash(model: model) }
        .overlay(alignment: .bottomLeading) {
            HStack(spacing: 10) {
                Text(timecodeColon(model.position, fps: model.fps)).font(.system(size: 18, weight: .medium, design: .monospaced))
                if model.isPlaying { Text(model.speedLabel).font(.system(size: 14, weight: .bold, design: .monospaced)) }
            }
            .foregroundColor(.white)
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.black.opacity(0.55)))
            .padding(20)
            .opacity(osd && !model.flashShown ? 1 : 0)
            .animation(.easeOut(duration: 0.4), value: osd)
            .allowsHitTesting(false)
        }
        .onAppear { ping() }
        .onChange(of: model.isPlaying) { _ in ping() }
        .onChange(of: model.playSpeed) { _ in ping() }
        .onChange(of: model.playDirection) { _ in ping() }
    }
}

/// The still that was just kept with F: small in the top left corner, for two seconds, then it fades out slowly.
struct FavouriteFlash: View {
    @ObservedObject var model: ScrubberModel
    var body: some View {
        if let img = model.flashImage {
            Image(nsImage: img).resizable().aspectRatio(contentMode: .fit)
                .frame(width: 264)
                .shadow(color: .black.opacity(0.6), radius: 6)
                .padding(20)
                .opacity(model.flashShown ? 1 : 0)
                .animation(model.flashShown ? nil : .easeInOut(duration: 1.2), value: model.flashShown)       // appears at once, fades out slowly
                .allowsHitTesting(false)
        }
    }
}
