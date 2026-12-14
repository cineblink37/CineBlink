import SwiftUI
import AppKit
import ImageIO
import UniformTypeIdentifiers
import CineBlinkCore

enum OutputKind: String, CaseIterable, Identifiable {
    case png, jpg, pdf          // pdf: only in projects of older versions
    var id: String { rawValue }
    var label: String {
        switch self {
        case .png: return "PNG (lossless, 16-bit)"
        case .jpg: return "JPEG (highest quality)"
        case .pdf: return "PDF contact sheet (A4 landscape)"
        }
    }
}

private struct FrameJob { let file: URL; let time: Double }

/// What a quick export saves of one shot.
enum QuickExportKind { case still, before, both }

enum ViewMode: String, CaseIterable, Identifiable {
    case strip = "Film strip", browser = "Browser", favorites = "Favorites"
    var id: String { rawValue }
}

/// Runs only a few preview extractions (ffmpeg processes) at a time, however many tiles ask for one.
actor PreviewLimiter {
    private let limit: Int
    private var running = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []
    init(limit: Int) { self.limit = limit }
    func acquire() async {
        if running < limit { running += 1; return }
        await withCheckedContinuation { waiters.append($0) }
    }
    func release() {
        if waiters.isEmpty { running -= 1 } else { waiters.removeFirst().resume() }
    }
}

struct ToolState: Identifiable {
    let name: String
    let path: String?
    let required: Bool
    var id: String { name }
}

@MainActor
final class AppModel: ObservableObject {
    @Published var input: URL?
    @Published var info: VideoInfo?
    @Published var candidates: [Candidate] = [] { didSet { refresh() } }
    @Published var params = CutParams() { didSet { refresh() } }
    @Published private(set) var visible: [Candidate] = []
    @Published private(set) var shots: [Shot] = []
    @Published var removed = Set<Int>() { didSet { refresh(); scheduleAutosave() } }   // cuts taken out by hand (shots merged)
    @Published var forced = Set<Int>() { didSet { refresh(); scheduleAutosave() } }   // candidates added by hand from the shot check
    @Published var report: AnalysisReport?
    @Published var longShotSeconds = 20.0         // shots longer than this start to be marked in the check and on the timeline
    @Published var longShotAuto = true { didSet { if longShotAuto { updateAutoLimit() } } }   // the limit follows the film: a few times its typical shot length
    @Published var playheadShot: Int?             // the shot the scrubber is at right now (highlighted in the browser)
    // film strip
    @Published var viewMode: ViewMode = .strip
    @Published var stripFrameWidth = 120.0        // width of one frame in the film strip
    @Published var statsExpanded = false           // the analysis in large, instead of the film strip
    @Published var showStats = false              // statistics in the right pane, below the detail
    @Published var browserShowsDetail = true      // Detail pane next to the browser
    @Published var stripShowsDetail = false       // Before / After pane next to the strip
    @Published var stripMarkExport = true         // light grey bar under the frames chosen for export (frames are never dimmed)
    @Published private(set) var colorsByShot: [Int: RGB8] = [:]
    private let previewLimiter = PreviewLimiter(limit: max(3, min(8, ProcessInfo.processInfo.activeProcessorCount / 2)))

    // first-run setup (ffmpeg)
    @Published var needsSetup = false
    @Published var toolStatus: [ToolState] = []
    @Published var setupProgress: Double?
    @Published var setupText = ""
    @Published var setupError: String?
    private var pendingURL: URL?                  // the film the user tried to open before ffmpeg was there

    @Published var hardwareDecoding = true        // VideoToolbox for the analysis (falls back to software by itself)
    @Published var offsetFrames = 0 { didSet { if oldValue != offsetFrames { resetPreviews() } } }
    @Published var boostPreview = true { didSet { if oldValue != boostPreview { resetPreviews() } } }
    @Published var output: OutputKind = .png
    @Published var recentPaths: [String] = UserDefaults.standard.stringArray(forKey: "recentPaths") ?? []
    @Published var posterImage: NSImage?          // the chosen poster of the film (TMDB)
    @Published var credits = FilmCredits()        // printed bottom right on the PDF
    @Published var printCredits = true
    @Published var favourites: [Double] = [] { didSet { scheduleAutosave() } }   // frames kept as favourites: exact film times
    @Published var lookingUp = false
    // subtitles (optional): a file, or a text track of the film; shown in the scrub window, and on exported stills if switched on
    @Published var subtitleTracks: [SubtitleTrack] = []
    @Published var subtitleFile: URL?                  // the subtitles in use (a copy in a folder of the app)
    @Published var subtitleName: String?               // what it is called in the menu
    @Published var subtitleMessage: String?            // why subtitles could not be used
    @Published var subtitlesOnStills = false { didSet { scheduleAutosave() } }
    var subtitleOriginFile: URL?                       // for the project: the file chosen by the user
    var subtitleOriginTrack: Int?                      // ... or the track of the film
    private let subtitleDir = FileManager.default.temporaryDirectory.appendingPathComponent("cineblink-subs-\(UUID().uuidString)")
    @Published var shotCheckTime: Double?          // the shot check selects the shot at this film time
    @Published var withEdits = false              // film strip: show before + after of every cut
    @Published var checkUpdates = UserDefaults.standard.object(forKey: "update.check") as? Bool ?? true {
        didSet { UserDefaults.standard.set(checkUpdates, forKey: "update.check") }
    }
    @Published var cinemaFull = UserDefaults.standard.object(forKey: "cinema.full") as? Bool ?? false {      // cinema mode: the picture at the full resolution of the screen
        didSet { UserDefaults.standard.set(cinemaFull, forKey: "cinema.full") }
    }
    @Published var pdfBarcode = UserDefaults.standard.object(forKey: "pdf.barcode") as? Bool ?? true {      // PDF export: colour barcode of the film at the bottom
        didSet { UserDefaults.standard.set(pdfBarcode, forKey: "pdf.barcode") }
    }
    @Published var makePDF = UserDefaults.standard.object(forKey: "export.pdf") as? Bool ?? true {         // export: the PDF contact sheet
        didSet { UserDefaults.standard.set(makePDF, forKey: "export.pdf") }
    }
    @Published var makeStills = UserDefaults.standard.object(forKey: "export.stills") as? Bool ?? true {    // export: the single images
        didSet { UserDefaults.standard.set(makeStills, forKey: "export.stills") }
    }
    @Published var pdfMontage = false             // PDF export: before | after pairs (off unless chosen in Settings)
    var format: ImageFormat { output == .jpg ? .jpg : .png }
    @Published var chosen = Set<Int>() {          // shots chosen for export: nothing at the start, the user picks
        didSet { updateDisplayed(); scheduleAutosave() }
    }
    @Published var showOnlyChosen = false { didSet { updateDisplayed() } }     // browser / strip: only what is chosen
    @Published private(set) var motionByShot: [Int: ShotMotion] = [:]          // camera movement found by the analysis
    @Published var qualified: [Int: CameraMove] = [:] {                        // what the user says it is (overrides the analysis)
        didSet { updateDisplayed(); scheduleAutosave() }
    }
    @Published var cameraFilter = Set<CameraMove>() { didSet { if !cameraFilter.isEmpty { sizeFilter = nil; lengthFilter = nil }; updateDisplayed() } }   // browser / strip: only these (none = all) – the others are greyed out
    @Published var sizeFilter: ShotSize? { didSet { if sizeFilter != nil { lengthFilter = nil }; updateDisplayed() } }
    @Published var lengthFilter: Int? { didSet { if lengthFilter != nil { sizeFilter = nil }; updateDisplayed() } }     // greyed out: the shots of other length classes (Analysis ▸ Average shot length)     // greyed out: the shots of other sizes (Analysis ▸ Sizes)
    @Published var musicFilter = false { didSet { updateDisplayed() } }        // greyed out: the shots without music
    @Published private(set) var musicTrack: MusicTrack?
    @Published private(set) var musicProgress: Double?                         // nil = not running
    @Published var musicMessage: String?
    @Published private(set) var musicParts: [(start: Double, end: Double)] = []
    @Published var selectedCue: UUID?                                    // the outlined row of the music list
    @Published var musicCues: [MusicCue] = [] { didSet { cuesChanged(oldValue) } }          // the cue list (edited in its own window)
    @Published private(set) var musicShare: [Int: Double] = [:]               // shot id → share of the shot with music
    @Published var readMusic = UserDefaults.standard.object(forKey: "music.read") as? Bool ?? true {
        didSet { UserDefaults.standard.set(readMusic, forKey: "music.read") }
    }
    @Published var musicThreshold = UserDefaults.standard.object(forKey: "music.threshold") as? Double ?? 0.5 {
        didSet { UserDefaults.standard.set(musicThreshold, forKey: "music.threshold"); recomputeMusic() }
    }
    @Published var musicMinLength = UserDefaults.standard.object(forKey: "music.minLength") as? Double ?? 4 {
        didSet { UserDefaults.standard.set(musicMinLength, forKey: "music.minLength"); recomputeMusic() }
    }
    @Published var musicBridge = UserDefaults.standard.object(forKey: "music.bridge") as? Double ?? 6 {
        didSet { UserDefaults.standard.set(musicBridge, forKey: "music.bridge"); recomputeMusic() }
    }
    private var musicTask: Task<Void, Never>?
    @Published private(set) var paletteSamples: PaletteSamples?
    @Published private(set) var paletteBusy = false
    private var paletteTask: Task<Void, Never>?
    @Published private(set) var shotFigure: [String: ShotMeasure] = [:]      // shot start (s) → what was measured in its picture (see ShotSize)
    @Published private(set) var sizeProgress: Double?                        // nil = not running
    private var sizeTask: Task<Void, Never>?
    /// What the measurement found for the shot (nil = not measured).
    func measuredSize(_ s: Shot) -> ShotSize? { shotFigure[shotSizeKey(s.start)].map { ShotSize.from($0) } }
    /// The size shown and counted: what the user set, otherwise the measurement.
    func shotSize(_ s: Shot) -> ShotSize? { sizeOverride[s.id] ?? measuredSize(s) }
    @Published var sizeOverride: [Int: ShotSize] = [:] {                      // set by hand (overrides the measurement)
        didSet { updateDisplayed(); scheduleAutosave() }
    }
    /// `nil` takes the choice back, so the measurement counts again.
    func setShotSize(_ z: ShotSize?, for ids: Set<Int>) {
        var o = sizeOverride
        for id in ids { o[id] = z }
        sizeOverride = o
    }

    /// Takes the shot sizes measured earlier (if any) from the cache, without measuring anything.
    func loadCachedSizes() {
        guard shotFigure.isEmpty, let url = input else { return }
        shotFigure = ShotSizeCache.load(for: url)
    }

    /// Experimental shot sizes: one picture from the middle of every shot, looked at with Vision (only the shots not measured yet).
    func startShotSizes() {
        guard sizeProgress == nil, let url = input, let info, let tools else { return }
        if shotFigure.isEmpty { shotFigure = ShotSizeCache.load(for: url) }
        let todo = shots.filter { shotFigure[shotSizeKey($0.start)] == nil }
        guard !todo.isEmpty else { return }
        let id = loadID
        let pinfo = exportInfo(info)
        let dir = tmpDir.appendingPathComponent("sizes-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        sizeProgress = 0
        sizeTask = Task {
            defer { try? FileManager.default.removeItem(at: dir) }
            var done = 0
            var start = 0
            while start < todo.count {
                if Task.isCancelled { break }
                let slice = Array(todo[start..<min(start + 4, todo.count)])
                let base = start
                let results = await withTaskGroup(of: (String, ShotMeasure).self) { group -> [(String, ShotMeasure)] in
                    for (n, s) in slice.enumerated() {
                        group.addTask {
                            let f = dir.appendingPathComponent("s\(base + n).jpg")
                            let t = s.start + max(s.length, 0.04) / 2
                            let ok = await makePreview(tools: tools, input: url, info: pinfo, time: t, width: 640, boost: false, to: f)
                            let fig = ok ? measureShot(imageAt: f) : ShotMeasure()
                            try? FileManager.default.removeItem(at: f)
                            return (shotSizeKey(s.start), fig)
                        }
                    }
                    var out: [(String, ShotMeasure)] = []
                    for await r in group { out.append(r) }
                    return out
                }
                guard loadID == id else { return }
                for r in results { shotFigure[r.0] = r.1 }
                done += slice.count; start += 4
                sizeProgress = Double(done) / Double(todo.count)
            }
            guard loadID == id else { return }
            sizeProgress = nil
            ShotSizeCache.save(shotFigure, for: url)
        }
    }

    private var shotPaletteCache: [String: FilmPalette] = [:]

    /// The palette of the given shots (read from the film when asked, kept for the next time).
    func palette(ofShots ids: Set<Int>) async -> FilmPalette? {
        guard let url = input, let tools else { return nil }
        let chosen = shots.filter { ids.contains($0.id) }.sorted { $0.start < $1.start }
        guard !chosen.isEmpty else { return nil }
        let key = chosen.map { String($0.id) }.joined(separator: ",")
        if let hit = shotPaletteCache[key] { return hit }
        // neighbouring shots are read as one stretch
        var ranges: [(start: Double, length: Double)] = []
        for s in chosen {
            if let last = ranges.last, abs(last.start + last.length - s.start) < 0.05 { ranges[ranges.count - 1].length += s.length }
            else { ranges.append((s.start, s.length)) }
        }
        guard let smp = await readRangeSamples(tools: tools, input: url, ranges: ranges) else { return nil }
        let result = await Task.detached { makePalette(smp, general: 12, perGroup: 5) }.value
        if let r = result { shotPaletteCache[key] = r }
        return result
    }

    /// Reads small pictures of the film for the colour palette (once per film, key frames only).
    func startPalette() {
        guard paletteSamples == nil, !paletteBusy, let url = input, let tools else { return }
        let id = loadID
        paletteBusy = true
        paletteTask = Task {
            let s = await readPaletteSamples(tools: tools, input: url)
            guard loadID == id else { return }
            paletteSamples = s
            paletteBusy = false
        }
    }
    private var backgroundTask: Task<Void, Never>?
    /// After the cuts and the pictures: a pause of one minute, then the music and the loudness, then the palette, all in the
    /// background. Whoever opens the palette (or the music) earlier gets it started at once.
    func scheduleBackgroundAnalysis(id: UUID) {
        backgroundTask?.cancel()
        backgroundTask = Task {
            try? await Task.sleep(nanoseconds: 60_000_000_000)
            guard !Task.isCancelled, loadID == id else { return }
            if readMusic, musicTrack == nil, musicProgress == nil { startMusic(id: id) }
            await musicTask?.value
            guard !Task.isCancelled, loadID == id else { return }
            startPalette()
        }
    }
    var musicWanted = false                      // asked for in the scrub window while the cuts were still being analysed
    @Published private(set) var displayed: [Candidate] = []                    // what browser and strip list
    @Published var projectURL: URL?               // the project file this work is saved in
    var pendingProject: ProjectFile?              // a project whose selection is applied when the analysis is there
    var autosaveTask: Task<Void, Never>?
    @Published var selected: Int?                 // shown in the detail pane
    @Published var selection = Set<Int>()         // marked shots (shift / cmd click)
    @Published var outDir: URL?
    @Published var status = "Drop a film here or choose “Open Film…”."
    @Published var progress: Double?              // nil = idle
    @Published var previewGeneration = 0
    @Published var columns = 4                    // grid columns, for ↑ ↓ navigation

    private var anchor: Int?
    private var tools: Tools?
    private var work: Task<Void, Never>?
    private var cache: [String: NSImage] = [:]
    private var tmpDir = FileManager.default.temporaryDirectory
    private var loadID = UUID()

    var busy: Bool { progress != nil }

    private func updateDisplayed() {
        var list = visible
        if showOnlyChosen { list = list.filter { chosen.contains($0.id) } }
        displayed = list
    }

    /// Greyed out by the filter (All / Static / Moving / Music): still there, but not part of what is wanted.
    func isDimmed(_ id: Int) -> Bool {
        if let k = lengthFilter { return shots.first(where: { $0.id == id }).map { ShotLengthClass.index($0.length) != k } ?? true }
        if let z = sizeFilter { return shots.first(where: { $0.id == id }).flatMap { shotSize($0) } != z }
        if musicFilter { return (musicShare[id] ?? 0) < 0.5 }
        if !cameraFilter.isEmpty { return !(camera(id).map(cameraFilter.contains) ?? false) }
        return false
    }

    // MARK: Music

    /// Reads the sound of the film (after the cuts) and finds the passages with music.
    func startMusic(id: UUID? = nil, force: Bool = false) {
        let id = id ?? loadID
        guard let url = input, let tools, let info else { return }
        musicTask?.cancel()
        musicMessage = nil
        if force || MusicCache.load(for: url) == nil { musicProgress = 0 }
        musicTask = Task {
            do {
                var track: MusicTrack
                if !force, let saved = MusicCache.load(for: url) {
                    track = saved
                } else {
                    track = try await analyzeMusic(tools: tools, input: url, duration: info.duration, progress: { p in
                        Task { @MainActor in if self.loadID == id { self.musicProgress = p } }
                    })
                    guard loadID == id else { return }
                    MusicCache.save(track, for: url)
                }
                applyMusic(track)
                if track.lufs == nil || track.integrated == nil {              // loudness in LUFS (momentary): measured after the music, shown when ready
                    if let l = await measureLoudness(tools: tools, input: url, bins: track.level.count, step: track.step), loadID == id {
                        track.lufs = l.values; track.integrated = l.integrated; track.lra = l.lra
                        MusicCache.save(track, for: url)
                        musicTrack = track
                    }
                }
            } catch {
                guard loadID == id else { return }
                musicProgress = nil
                if !(error is CancellationError) { musicMessage = error.localizedDescription }
            }
        }
    }

    /// The music lane in the scrub window was switched on: read the sound now, or as soon as the cuts are done.
    func wantMusic() {
        guard musicTrack == nil, musicProgress == nil else { return }
        if progress != nil { musicWanted = true; return }
        startMusic()
    }

    private var musicListWanted = false

    /// "Check music" in the scrub window: opens the music list, after reading the sound if that has not happened yet.
    func checkMusic() {
        if musicTrack != nil { openMusicList(); return }
        musicListWanted = true
        status = "Reading the music … the list opens when it is ready."
        wantMusic()
    }

    private func applyMusic(_ t: MusicTrack) {
        musicTrack = t
        musicProgress = nil
        musicMessage = nil
        recomputeMusic()
        if musicListWanted { musicListWanted = false; openMusicList() }
    }

    // MARK: Music cue list

    private var applyingCues = false
    private var cueSaveTask: Task<Void, Never>?

    /// Timecode of the first frame of the film in the cue sheet (e.g. 01:00:00:00).
    var programStart: Double { musicTrack?.programStart ?? 0 }

    /// HH:MM:SS:FF, MM:SS:FF, SS:FF or plain seconds.
    func parseTimecode(_ text: String) -> Double? {
        let s = text.trimmingCharacters(in: .whitespaces)
        if s.isEmpty { return nil }
        let parts = s.split(whereSeparator: { ":;.".contains($0) }).map { String($0) }
        if parts.count == 1 { return Double(s.replacingOccurrences(of: ",", with: ".")) }
        let nums = parts.compactMap { Int($0) }
        guard nums.count == parts.count, nums.count <= 4 else { return nil }
        var v = nums
        while v.count < 4 { v.insert(0, at: 0) }
        return Double(v[0] * 3600 + v[1] * 60 + v[2]) + Double(v[3]) / fpsValue
    }

    /// Makes the cue list from the detected passages if the user has none yet.
    func ensureMusicCues() {
        guard var t = musicTrack, t.cues == nil else { return }
        let cues = musicParts.map { MusicCue(start: $0.start, end: $0.end) }
        t.cues = cues
        musicTrack = t
        applyingCues = true; musicCues = cues; applyingCues = false
        saveMusicTrackSoon()
    }

    fileprivate func cuesChanged(_ old: [MusicCue]) {
        guard !applyingCues, var t = musicTrack else { return }
        t.cues = musicCues
        musicTrack = t
        musicParts = musicCues.filter { $0.end > $0.start }.map { (start: $0.start, end: $0.end) }.sorted { $0.start < $1.start }
        updateMusicShares()
        saveMusicTrackSoon()
    }

    @discardableResult
    func addMusicCue(start: Double, end: Double) -> UUID {
        ensureMusicCues()
        var c = MusicCue(start: max(0, start), end: end)
        c.kind = "SCORE"
        musicCues.append(c)
        musicCues.sort { $0.start < $1.start }
        selectedCue = c.id
        return c.id
    }

    /// The cue the scrub position is in (else the last one before it): outlined in the list.
    func selectCue(at t: Double) {
        let list = musicCues.sorted { $0.start < $1.start }
        selectedCue = (list.first { t >= $0.start && t <= max($0.end, $0.start + 0.5) } ?? list.last { $0.start <= t } ?? list.first)?.id
    }

    func setProgramStart(_ s: Double) {
        guard var t = musicTrack else { return }
        t.programStart = s
        musicTrack = t
        saveMusicTrackSoon()
    }

    /// Throws the user's list away and takes the passages found with the current limits.
    func detectMusicAgain() {
        guard var t = musicTrack else { return }
        t.cues = nil
        musicTrack = t
        recomputeMusic()
        ensureMusicCues()
    }

    func openMusicList() {
        guard musicTrack != nil else { return }
        ensureMusicCues()
        selectCue(at: ScrubberWindow.current?.model.position ?? 0)
        MusicListWindow.show(app: self)
    }

    private func saveMusicTrackSoon() {
        cueSaveTask?.cancel()
        cueSaveTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            if !Task.isCancelled { self?.flushMusicTrack() }
        }
    }

    func flushMusicTrack() {
        cueSaveTask?.cancel()
        if let t = musicTrack, let url = input { MusicCache.save(t, for: url) }
    }

    /// Saves the music cue list as a CSV file with the columns of a cue sheet, to fill in afterwards.
    func exportMusicCSV() {
        guard let info else { return }
        ensureMusicCues()
        guard !musicCues.isEmpty else { status = "No music cues to export yet."; return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = (input?.deletingPathExtension().lastPathComponent ?? "film") + "_music.csv"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        func q(_ s: String) -> String { s.contains(";") || s.contains("\"") || s.contains("\n") ? "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : s }
        func lufsText(_ v: Float?) -> String { v.map { String(format: "%.1f", $0) } ?? "" }
        let c = credits
        let name = c.title.isEmpty ? (input?.deletingPathExtension().lastPathComponent ?? "") : c.title + (c.year.isEmpty ? "" : " (\(c.year))")
        var text = "MUSIC CUES \(q(name.uppercased()))\n"
        for (label, value) in [("Director", c.director), ("DOP", c.dop), ("Editor", c.editor), ("Composer", c.composer)]
        where !value.trimmingCharacters(in: .whitespaces).isEmpty { text += "\(label);\(q(value))\n" }
        if let t = musicTrack {
            if let i = t.integrated { text += "Integrated loudness (LUFS);\(lufsText(i))\n" }
            if let r = t.lra { text += "Loudness range (LU);\(lufsText(r))\n" }
        }
        let offset = programStart
        text += "\nPROGRAM TC IN;PROGRAM TC OUT;DURATION;TRACK TITLE;OST / SCORE;COMPOSER;TRACK;PERFORMER;LABEL;TYPE OF WORK;COMMENTS;MAX LUFS (M);AVERAGE LUFS (M)\n"
        for cue in musicCues.sorted(by: { $0.start < $1.start }) {
            var peak: Float?, avg: Float?
            if let t = musicTrack, let l = t.lufs, !l.isEmpty {
                let a = max(0, Int(cue.start / t.step)), b = min(l.count, Int((cue.end / t.step).rounded(.up)))
                if a < b {
                    let part = l[a..<b]
                    peak = part.max()
                    let power = part.reduce(0.0) { $0 + pow(10, Double($1) / 10) } / Double(part.count)
                    avg = Float(10 * log10(max(power, 1e-9)))
                }
            }
            let work = cue.work == "Bestehendes Werk" ? "Existing work" : cue.work == "Auftragswerk" ? "Commissioned" : cue.work
            let fields = [timecodeColon(cue.start + offset, fps: info.fps), cue.end > cue.start ? timecodeColon(cue.end + offset, fps: info.fps) : "",
                          cue.end > cue.start ? timecodeColon(cue.end - cue.start, fps: info.fps) : "",
                          cue.title, cue.kind, cue.composer, cue.track, cue.performer, cue.label, work, cue.comments, lufsText(peak), lufsText(avg)]
            text += fields.map(q).joined(separator: ";") + "\n"
        }
        do { try text.write(to: url, atomically: true, encoding: .utf8); status = "Saved \(url.lastPathComponent)" }
        catch { status = "Cannot save: \(error.localizedDescription)" }
    }

    func recomputeMusic() {
        guard let t = musicTrack else { return }
        let auto = findMusicPassages(t.music, step: t.step, threshold: Float(musicThreshold), minLength: musicMinLength, bridge: musicBridge)
        if let cues = t.cues {                           // the user's list is the truth
            applyingCues = true; musicCues = cues; applyingCues = false
            musicParts = cues.filter { $0.end > $0.start }.map { (start: $0.start, end: $0.end) }.sorted { $0.start < $1.start }
        } else {
            musicParts = auto
        }
        updateMusicShares()
    }

    private func updateMusicShares() {
        var share: [Int: Double] = [:]
        if musicTrack != nil {
            for s in shots {
                let a = s.start, b = max(s.start + s.length, s.start + 0.001)
                var inside = 0.0
                for p in musicParts where p.end > a && p.start < b { inside += min(b, p.end) - max(a, p.start) }
                share[s.id] = min(1, inside / (b - a))
            }
        }
        musicShare = share
    }

    // MARK: Camera movement

    /// The camera movement of a shot: what the user set, otherwise what the analysis found (nil = too short to tell).
    func camera(_ id: Int) -> CameraMove? { qualified[id] ?? motionByShot[id]?.move }
    func cameraLabel(_ id: Int) -> String? { camera(id).map { $0.rawValue + (qualified[id] != nil ? " ✎" : "") } }

    /// `nil` takes the user's choice back, so the analysis result counts again.
    func setCamera(_ move: CameraMove?, for ids: Set<Int>) {
        var q = qualified
        for id in ids { q[id] = move }          // nil removes the entry
        qualified = q
    }

    /// Number of listed shots per camera movement (for the filter menu).
    var cameraCounts: [CameraMove: Int] {
        var counts: [CameraMove: Int] = [:]
        for c in visible { if let m = camera(c.id) { counts[m, default: 0] += 1 } }
        return counts
    }

    private func refresh() {
        visible = selectCuts(candidates, params, forced: forced, removed: removed)
        updateDisplayed()
        if let info, let report { shots = buildShots(visible, report: report, fps: info.fps) } else { shots = [] }
        if let report { colorsByShot = shotColors(shots, report: report) } else { colorsByShot = [:] }
        if let report { motionByShot = shotMotions(shots, report: report) } else { motionByShot = [:] }
        updateMusicShares()
        updateAutoLimit()
    }

    /// A film with long takes should not be red all over: unless set by hand, the limit for "long" is four times the
    /// median shot length (at least 20 s, at most 90 s).
    private func updateAutoLimit() {
        guard longShotAuto, shots.count >= 8 else { return }
        let lengths = shots.map { $0.length }.sorted()
        let median = lengths[lengths.count / 2]
        let auto = min(90, max(20, (median * 4 / 5).rounded() * 5))
        if auto != longShotSeconds { longShotSeconds = auto }
    }

    /// 0 = not long, rising smoothly to 1 at three times the limit. Used for the colour on the timeline and in the check.
    func severity(ofLength length: Double) -> Double {
        guard length > longShotSeconds else { return 0 }
        return min(1, (length - longShotSeconds) / (longShotSeconds * 2))
    }
    var exportList: [Candidate] { visible.filter { chosen.contains($0.id) } }

    /// Frame rate of the open film, and film times as timecode (HH:MM:SS:FF): the app shows no milliseconds anywhere.
    var fpsValue: Double { max(info?.fps ?? 24, 1) }
    func tc(_ t: Double) -> String { timecodeColon(t, fps: fpsValue) }
    func frames(_ seconds: Double) -> Int { Int((seconds * fpsValue).rounded()) }

    func updateColumns(width: CGFloat) {
        // matches GridItem(.adaptive(minimum: 200), spacing: 12) with 12 pt padding
        columns = max(1, Int((width - 24 + 12) / 212))
    }

    // MARK: Loading & analysis

    func load(_ url: URL, force: Bool = false, keepProject: Bool = false) {
        work?.cancel()
        if !keepProject { projectURL = nil; pendingProject = nil; rememberLast(url) }        // another film: the project no longer belongs to it
        ScrubberWindow.current?.window.close()
        ShotsWindow.current?.window.close()
        let id = UUID()
        loadID = id
        input = url; info = nil; report = nil; forced = []; removed = []; candidates = []; chosen = []; qualified = [:]; sizeOverride = [:]; cameraFilter = []; musicFilter = false
        MusicListWindow.current?.window.close(); sizeTask?.cancel(); sizeProgress = nil; shotFigure = [:]; sizeFilter = nil; lengthFilter = nil; musicCues = []; paletteTask?.cancel(); backgroundTask?.cancel(); paletteSamples = nil; paletteBusy = false; shotPaletteCache = [:]; musicTask?.cancel(); musicWanted = false; musicTrack = nil; musicParts = []; musicShare = [:]; musicProgress = nil; musicMessage = nil
        if !keepProject { favourites = []; clearSubtitles(); subtitleTracks = [] }
        playheadShot = nil; longShotAuto = true
        selected = nil; selection = []; anchor = nil; cache = [:]
        tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("cineblink-\(id.uuidString)")
        try? FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        if !keepProject { outDir = nil }            // a new film gets its own folder; a project brings the one it saved
        if outDir == nil {
            outDir = url.deletingLastPathComponent()
                .appendingPathComponent(url.deletingPathExtension().lastPathComponent + "_shots")
        }
        progress = 0
        status = "Reading video info…"
        if pendingProject == nil {                  // a project brings its own credits
            let parsed = parseFilmName(url.lastPathComponent)
            credits = FilmCredits()
            posterImage = nil
            credits.title = parsed.title; credits.year = parsed.year
            lookUpCredits()
        }

        work = Task {
            do {
                let tools = try Tools.locate()
                self.tools = tools
                let info = try await probe(tools: tools, input: url)
                guard loadID == id else { return }
                self.info = info
                subtitleTracks = await probeSubtitleTracks(tools: tools, input: url)

                // The same film again: use the saved result, no new analysis.
                if !force, let saved = AnalysisCache.load(for: url) {
                    report = saved.report; candidates = saved.candidates
                    applyPendingProject()
                    select(0)
                    progress = nil
                    status = "Loaded the saved analysis of this film. “Re-analyze” runs it again."
                    if musicWanted { startMusic(id: id) }
                scheduleBackgroundAnalysis(id: id)
                    return
                }

                status = "Choosing the fastest decoder…"
                let choice = await chooseDecoder(tools: tools, input: url, allowHardware: hardwareDecoding)
                guard loadID == id else { return }
                let decoderText = choice.hardware ? "hardware decoding" : "software decoding"
                status = "Analyzing cuts… (\(decoderText))"
                let started = Date()
                let totalFrames = max(info.duration * info.fps, 1)
                let found = try await analyzeCandidates(tools: tools, input: url, info: info, hardware: choice.hardware,
                    progress: { p in
                        Task { @MainActor in
                            guard self.loadID == id else { return }
                            self.progress = p
                            let elapsed = Date().timeIntervalSince(started)
                            if p > 0.01, elapsed > 2 {
                                let rate = p * totalFrames / elapsed
                                self.status = "Analyzing cuts… \(Int(p * 100)) % · \(Int(rate)) frames/s (\(decoderText)) · about \(Self.durationText((1 - p) / p * elapsed)) left – the shots found so far can already be used"
                            }
                        }
                    },
                    partial: { cands, rep in
                        Task { @MainActor in
                            guard self.loadID == id, self.progress != nil else { return }   // ignore snapshots that arrive after the end
                            self.report = rep; self.candidates = cands
                            if self.selected == nil { self.select(0) }
                        }
                    })
                guard loadID == id else { return }
                report = found.report              // before the candidates, so the shots can be built at once
                candidates = found.candidates
                applyPendingProject()
                AnalysisCache.save(found.candidates, report: found.report, for: url)
                if selected == nil { select(0) }
                progress = nil
                status = "Analysis finished in \(Self.durationText(Date().timeIntervalSince(started))) (\(decoderText))."
                if musicWanted { startMusic(id: id) }
                scheduleBackgroundAnalysis(id: id)
            } catch is ToolsMissingError {
                if loadID == id {
                    progress = nil
                    status = "ffmpeg is needed first."
                    pendingURL = url
                    checkTools()
                    needsSetup = true
                }
            } catch is CancellationError {
                if loadID == id { progress = nil; status = "Cancelled." }
            } catch {
                if loadID == id { progress = nil; status = "Error: \(error.localizedDescription)" }
            }
        }
    }

    // MARK: Setup (ffmpeg)

    /// Looks for ffmpeg / ffprobe / ffplay. Opens the setup if ffmpeg or ffprobe is missing.
    func checkTools() {
        toolStatus = ToolInstaller.status().map { ToolState(name: $0.name, path: $0.path, required: $0.required) }
        let missing = toolStatus.contains { $0.required && $0.path == nil }
        if missing { needsSetup = true } else if setupProgress == nil { needsSetup = false }
    }

    func installTools(sound: Bool) {
        guard setupProgress == nil else { return }
        setupProgress = 0; setupError = nil; setupText = "Starting…"
        Task {
            do {
                try await ToolInstaller.install(sound: sound) { f, text in
                    Task { @MainActor in self.setupProgress = f; self.setupText = text }
                }
                setupProgress = nil
                checkTools()
                if !needsSetup {
                    status = "ffmpeg is installed."
                    if let url = pendingURL { pendingURL = nil; load(url) }
                }
            } catch {
                setupProgress = nil
                setupError = error.localizedDescription
            }
        }
    }

    func cancel() { work?.cancel() }

    /// Runs the analysis again, ignoring the saved result.
    func reanalyze() {
        guard let url = input, !busy else { return }
        pendingProject = buildProject()            // the selection survives the new analysis
        AnalysisCache.remove(for: url)
        load(url, force: true, keepProject: true)
    }

    static func durationText(_ seconds: Double) -> String {
        let s = max(0, Int(seconds.rounded()))
        return s >= 60 ? "\(s / 60) min \(s % 60) s" : "\(s) s"
    }

    private func resetPreviews() {
        cache = [:]
        previewGeneration += 1
    }

    // MARK: Previews

    /// `before == true`: last frame of the previous shot instead of the export frame.
    func preview(for c: Candidate, width: Int, before: Bool = false) async -> NSImage? {
        guard let input, let info, let tools else { return nil }
        let id = loadID
        let key = "\(c.id)-\(width)-\(offsetFrames)-\(boostPreview)-\(before)"
        if let img = cache[key] { return img }
        let t = before ? beforeTime(c, fps: info.fps)
                       : frameTime(c, offsetFrames: offsetFrames, fps: info.fps)
        let file = tmpDir.appendingPathComponent("\(key).jpg")
        await previewLimiter.acquire()
        if Task.isCancelled { await previewLimiter.release(); return nil }      // the tile has scrolled away meanwhile
        let ok = await makePreview(tools: tools, input: input, info: info, time: t,
                                   width: width, boost: boostPreview && info.isHDROrLog, to: file)
        await previewLimiter.release()
        guard ok, !Task.isCancelled, loadID == id, let img = taggedImage(file) else { return nil }
        cache[key] = img
        return img
    }

    // MARK: Subtitles

    /// The film's info with the subtitles switched on, for the scrub window.
    func infoWithSubtitles(_ i: VideoInfo) -> VideoInfo {
        var v = i; v.subtitleFile = subtitleFile?.path; return v
    }

    /// The info to export with: with subtitles only if "also on exported stills" is on.
    func exportInfo(_ i: VideoInfo) -> VideoInfo {
        var v = i; v.subtitleFile = subtitlesOnStills ? subtitleFile?.path : nil; return v
    }

    func clearSubtitles() {
        subtitleFile = nil; subtitleName = nil; subtitleOriginFile = nil; subtitleOriginTrack = nil
    }

    /// Tests subtitle burning. If the ffmpeg in use has no subtitle filter (libass), every other ffmpeg on this Mac is tried
    /// and the first one that can do it is used from now on.
    private func burnTest(file: URL) async -> String? {
        guard let t = tools else { return "ffmpeg not found." }
        guard let err = await testSubtitleBurn(tools: t, file: file) else { return nil }
        if err.contains("No such filter") {
            var tried: Set<String> = [t.ffmpeg]
            for d in ToolInstaller.searchDirs {
                let path = d + "/ffmpeg"
                guard !tried.contains(path), FileManager.default.isExecutableFile(atPath: path) else { continue }
                tried.insert(path)
                let alt = Tools(ffmpeg: path, ffprobe: t.ffprobe, ffplay: t.ffplay)
                if await testSubtitleBurn(tools: alt, file: file) == nil { tools = alt; return nil }
            }
            return "The ffmpeg in use (\(t.ffmpeg)) was built without subtitle support (libass), and no other ffmpeg on this Mac has it. In Terminal: brew install ffmpeg-full"
        }
        return err
    }

    func chooseSubtitleFile() {
        let p = NSOpenPanel()
        p.canChooseFiles = true; p.canChooseDirectories = false
        p.allowedContentTypes = ["srt", "ass", "ssa", "vtt"].compactMap { UTType(filenameExtension: $0) }
        p.message = "Choose a subtitle file (.srt, .ass, .ssa, .vtt)"
        p.directoryURL = input?.deletingLastPathComponent()          // starts in the folder of the film
        if p.runModal() == .OK, let u = p.url { Task { await loadSubtitleFile(u) } }
    }

    func loadSubtitleFile(_ url: URL) async {
        guard tools != nil else { return }
        subtitleMessage = nil
        try? FileManager.default.createDirectory(at: subtitleDir, withIntermediateDirectories: true)
        // a copy with a plain name, so no character of the original path can upset ffmpeg's filter syntax
        let copy = subtitleDir.appendingPathComponent("subs-file.\(url.pathExtension.lowercased())")
        try? FileManager.default.removeItem(at: copy)
        guard (try? FileManager.default.copyItem(at: url, to: copy)) != nil else {
            subtitleMessage = "Cannot read the subtitle file."; status = subtitleMessage ?? ""; return
        }
        if let err = await burnTest(file: copy) {
            subtitleMessage = "Subtitles could not be used: \(err)"; status = "Subtitles could not be used."
            clearSubtitles(); return
        }
        subtitleFile = copy; subtitleName = url.lastPathComponent
        subtitleOriginFile = url; subtitleOriginTrack = nil
        status = "Subtitles: \(url.lastPathComponent)"
    }

    func useSubtitleTrack(_ id: Int) async {
        guard let tools, let input, let track = subtitleTracks.first(where: { $0.id == id }) else { return }
        subtitleMessage = nil
        try? FileManager.default.createDirectory(at: subtitleDir, withIntermediateDirectories: true)
        status = "Reading the subtitle track…"
        guard let file = await extractSubtitleTrack(tools: tools, input: input, track: track, into: subtitleDir) else {
            subtitleMessage = "Cannot read this subtitle track."; status = subtitleMessage ?? ""; return
        }
        if let err = await burnTest(file: file) {
            subtitleMessage = "Subtitles could not be used: \(err)"; status = "Subtitles could not be used."
            clearSubtitles(); return
        }
        subtitleFile = file; subtitleName = track.label
        subtitleOriginFile = nil; subtitleOriginTrack = id
        status = "Subtitles: \(track.label)"
    }

    // MARK: Favourites: frames to keep, not shots

    @discardableResult
    func addFavourite(at time: Double) -> Bool {
        let tol = 0.5 / max(info?.fps ?? 24, 1)
        if favourites.contains(where: { abs($0 - time) < tol }) { return false }
        favourites = (favourites + [time]).sorted()
        return true
    }

    /// The still of a shot (the export frame, with the offset) as a favourite.
    func addFavourite(for c: Candidate) {
        guard let info else { return }
        let t = frameTime(c, offsetFrames: offsetFrames, fps: info.fps)
        status = addFavourite(at: t) ? "Added \(tc(t)) to the favorites." : "\(tc(t)) is already a favorite."
    }

    /// Several shots at once: the still of each one becomes a favourite.
    func addFavourites(for ids: Set<Int>) {
        guard let info else { return }
        var added = 0
        for c in candidates where ids.contains(c.id) {
            if addFavourite(at: frameTime(c, offsetFrames: offsetFrames, fps: info.fps)) { added += 1 }
        }
        status = "Added \(added) of \(ids.count) stills to the favorites."
    }

    /// Exports every listed shot, whatever is selected.
    func exportWholeFilm() {
        guard outDir != nil else { status = "Choose an output folder first (Settings)."; return }
        selectAllForExport()
        exportAll()
    }

    func removeFavourite(_ time: Double) { favourites.removeAll { $0 == time } }

    func favouritePreview(at time: Double, width: Int) async -> NSImage? {
        guard let input, let info, let tools else { return nil }
        let id = loadID
        let key = "fav-\(time)-\(width)-\(boostPreview)"
        if let img = cache[key] { return img }
        let file = tmpDir.appendingPathComponent("\(key).jpg")
        await previewLimiter.acquire()
        if Task.isCancelled { await previewLimiter.release(); return nil }
        let ok = await makePreview(tools: tools, input: input, info: info, time: time,
                                   width: width, boost: boostPreview && info.isHDROrLog, to: file)
        await previewLimiter.release()
        guard ok, !Task.isCancelled, loadID == id, let img = taggedImage(file) else { return nil }
        cache[key] = img
        return img
    }

    /// Saves favourites in the original resolution (never scaled), as PNG or JPEG like the other stills.
    func exportFavourites(_ times: [Double]? = nil) async {
        guard let input, let info, let tools else { return }
        guard let outDir else { status = "Choose an output folder first (Settings)."; return }
        let list = times ?? favourites
        guard !list.isEmpty else { return }
        if times == nil && makePDF { await exportFavouritesPDF(list); if !makeStills { return } }     // all favourites as a contact sheet
        let fmt = format
        let film = input.deletingPathExtension().lastPathComponent
        do { try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true) }
        catch { status = "Cannot create the folder: \(error.localizedDescription)"; return }
        var failed: [String] = []
        for (i, t) in list.enumerated() {
            status = "Exporting favorite \(i + 1) / \(list.count)…"
            let name = exportFileName(film: film, time: t, fps: info.fps, format: fmt)
            if let err = await exportFrame(tools: tools, input: input, info: exportInfo(info), time: t, format: fmt,
                                           to: outDir.appendingPathComponent(name)) { failed.append("\(name): \(err)") }
        }
        status = failed.isEmpty ? "Saved \(list.count) favorite\(list.count == 1 ? "" : "s") in \(outDir.path)"
                                : "Export failed: \(failed.joined(separator: "; "))"
    }

    /// All favourites as a PDF contact sheet (same layout as the shots: A4 landscape, black, 56 per page, credits bottom right).
    private func exportFavouritesPDF(_ list: [Double]) async {
        guard let input, let info, let tools, let outDir, !busy else { return }
        let caption: FilmCredits? = printCredits ? credits : nil
        let poster = posterCGImage
        let boost = boostPreview && info.isHDROrLog
        let film = input.deletingPathExtension().lastPathComponent
        let work_ = tmpDir.appendingPathComponent("favpdf-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: work_, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work_) }
        var items: [URL?] = []
        for (i, t) in list.enumerated() {
            status = "Extracting favorite \(i + 1) / \(list.count)…"
            let f = work_.appendingPathComponent("f\(i).jpg")
            _ = await makePreview(tools: tools, input: input, info: exportInfo(info), time: t, width: 480, boost: boost, to: f)
            items.append(f)
        }
        let url = outDir.appendingPathComponent("\(film)_favorites.pdf")
        do {
            try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
            try ContactSheet.write(items: items, aspect: CGFloat(info.width) / CGFloat(max(info.height, 1)),
                                   withEdits: false, caption: caption, poster: poster, to: url)
            let pages = (items.count + ContactSheet.perPage - 1) / ContactSheet.perPage
            status = "Saved \(url.lastPathComponent) (\(pages) page\(pages == 1 ? "" : "s")) in \(outDir.path)"
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } catch {
            status = "PDF error: \(error.localizedDescription)"
        }
    }

    // MARK: Marking

    /// Marks several shots at once (the first of them is shown in the detail).
    func selectShots(_ ids: Set<Int>) {
        guard let first = shots.first(where: { ids.contains($0.id) }) else { return }
        selected = first.id; selection = ids; anchor = first.id
    }
    func select(_ id: Int) { selected = id; selection = [id]; anchor = id }

    /// Click on a shot: plain = single, ⇧ = range, ⌘ = add/remove.
    func click(_ c: Candidate, shift: Bool, command: Bool) {
        if shift, let a = anchor {
            selectRange(from: a, to: c.id); selected = c.id
        } else if command {
            if selection.contains(c.id) { selection.remove(c.id) } else { selection.insert(c.id) }
            selected = c.id; anchor = c.id
        } else {
            select(c.id)
        }
    }

    private func selectRange(from a: Int, to b: Int) {
        guard let i = displayed.firstIndex(where: { $0.id == a }),
              let j = displayed.firstIndex(where: { $0.id == b }) else { selection = [b]; return }
        selection = Set(displayed[min(i, j)...max(i, j)].map { $0.id })
    }

    /// Previous / next shot (← →) and previous / next row (↑ ↓). `extend` (⇧) grows the marking.
    func move(dx: Int, dy: Int, extend: Bool) {
        step(dx + dy * columns, extend: extend)
    }

    func step(_ delta: Int, extend: Bool = false) {
        guard !displayed.isEmpty else { return }
        let i = displayed.firstIndex { $0.id == selected } ?? (delta > 0 ? -1 : displayed.count)
        let id = displayed[max(0, min(displayed.count - 1, i + delta))].id
        if extend, let a = anchor { selectRange(from: a, to: id); selected = id } else { select(id) }
    }

    // MARK: Export checkmarks

    func setChosen(_ ids: Set<Int>, _ choose: Bool) {
        if choose { chosen.formUnion(ids) } else { chosen.subtract(ids) }
    }

    /// All shots currently listed (the ones passing the sliders). Shots that appear later are not chosen automatically.
    func selectAllForExport() { chosen = Set(visible.map { $0.id }.filter { !isDimmed($0) }) }
    func deselectAll() { chosen = [] }

    /// Checkmark of one shot; if it is part of the marking, the change applies to all marked shots.
    func toggle(_ c: Candidate) {
        let ids = selection.contains(c.id) ? selection : [c.id]
        setChosen(ids, !chosen.contains(c.id))
    }

    /// Space: toggle all marked shots (if all are chosen they get removed, otherwise added).
    func toggleSelected() {
        let ids = selection.isEmpty ? Set(selected.map { [$0] } ?? []) : selection
        guard !ids.isEmpty else { return }
        setChosen(ids, ids.contains { !chosen.contains($0) })
    }

    // MARK: Film credits (TMDB, else Wikidata)

    /// Asks TMDB (with the token from the Keychain) or else Wikidata for year, director, DOP, editor (and composer from TMDB).
    /// Only the title and year are sent.
    func lookUpCredits() {
        guard !lookingUp else { return }
        let title = credits.title, year = credits.year
        let token = TMDBToken.effective
        let id = loadID
        lookingUp = true
        Task {
            defer { lookingUp = false }
            do {
                var source = "TMDB"
                var found: FilmCredits
                if token.isEmpty {
                    source = "Wikidata"
                    found = try await lookupCredits(title: title, year: year)
                } else {
                    do { found = try await lookupCreditsTMDB(title: title, year: year, token: token) }
                    catch {
                        if loadID == id, !busy { status = "TMDB: \(error.localizedDescription) Trying Wikidata…" }
                        source = "Wikidata"
                        found = try await lookupCredits(title: title, year: year)
                    }
                }
                guard loadID == id else { return }
                var merged = found
                merged.lenses = credits.lenses
                if merged.composer.isEmpty { merged.composer = credits.composer }
                if found.posters.isEmpty { merged.posters = credits.posters; merged.posterPath = credits.posterPath }
                else if found.posters.contains(credits.posterPath) { merged.posterPath = credits.posterPath }      // the poster you chose stays
                credits = merged
                reloadPoster()
                var missing: [String] = []
                if found.director.isEmpty { missing.append("director") }
                if found.dop.isEmpty { missing.append("DOP") }
                if found.editor.isEmpty { missing.append("editor") }
                if !busy {
                    status = missing.isEmpty ? "Film info found on \(source)."
                        : "Film info found, but \(source) has no \(missing.joined(separator: " / ")) – you can type it in."
                }
            } catch {
                if loadID == id, !busy { status = "Film lookup: \(error.localizedDescription)" }
            }
        }
    }

    // MARK: Scrubber & manual shots

    func openScrubber(at time: Double) {
        guard let input, let info, let tools else { return }
        ScrubberWindow.show(app: self, input: input, info: info, tools: tools, start: time)
    }

    func openScrubber(for c: Candidate) {
        guard let info else { return }
        openScrubber(at: frameTime(c, offsetFrames: offsetFrames, fps: info.fps))
    }

    /// Adds the frame at `time` (exact) as a shot of its own.
    func addManualShot(at time: Double) {
        let id = (candidates.map { $0.id }.max() ?? 0) + 1
        var all = candidates
        all.append(Candidate(id: id, time: time, score: 1, coverage: 1, spike: 99, isManual: true,
                             prevTime: max(0, time - 1 / max(info?.fps ?? 24, 1))))
        all.sort { $0.time < $1.time }
        candidates = all
        chosen.insert(id)                  // a shot added by hand is meant for the export
        select(id)
    }

    // MARK: Quick export of a single shot

    /// Saves just this shot (its still, the frame before the cut, or both) to the output folder, in the chosen image
    /// format (a PDF choice gives PNG here). Returns true if everything was saved.
    @discardableResult
    func quickExport(_ c: Candidate, _ what: QuickExportKind = .still) async -> Bool {
        guard let input, let info, let tools else { return false }
        guard let outDir else { status = "Choose an output folder first (Output Folder…)."; return false }
        let fmt = format
        let film = input.deletingPathExtension().lastPathComponent
        var times: [Double] = []
        if what != .still && !c.isFirst { times.append(beforeTime(c, fps: info.fps)) }
        if what != .before { times.append(frameTime(c, offsetFrames: offsetFrames, fps: info.fps)) }
        do { try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true) }
        catch { status = "Cannot create the folder: \(error.localizedDescription)"; return false }
        var saved: [String] = []
        for t in times {
            let name = exportFileName(film: film, time: t, fps: info.fps, format: fmt)
            if let err = await exportFrame(tools: tools, input: input, info: exportInfo(info), time: t, format: fmt,
                                           to: outDir.appendingPathComponent(name)) {
                status = "Export failed: \(err)"
                return false
            }
            saved.append(name)
        }
        status = "Saved \(saved.joined(separator: ", ")) in \(outDir.path)"
        return !saved.isEmpty
    }

    // MARK: Shot check

    struct RejectedCandidate: Identifiable {
        let candidate: Candidate
        let reasons: [String]
        var id: Int { candidate.id }
    }

    /// Changes the analysis saw inside `shot` but did not accept as a cut, strongest first, with the reason.
    func rejected(in shot: Shot, limit: Int = 10) -> [RejectedCandidate] {
        let accepted = Set(visible.map { $0.id })
        func rank(_ c: Candidate) -> Double { c.score * (0.3 + 0.7 * c.coverage) * min(1, c.spike / 3) }
        let inside = candidates.filter {
            !$0.isFirst && !$0.isManual && !accepted.contains($0.id) && $0.time > shot.start && $0.time <= shot.end
        }
        return inside.sorted { rank($0) > rank($1) }.prefix(limit).map { c in
            var why: [String] = []
            if c.score < params.threshold { why.append(String(format: "change %.2f < %.2f", c.score, params.threshold)) }
            if c.coverage < params.coverage { why.append(String(format: "area %d %% < %d %%", Int(c.coverage * 100), Int(params.coverage * 100))) }
            if c.spike < params.spike { why.append(String(format: "spike %.1f < %.1f", c.spike, params.spike)) }
            if why.isEmpty { why.append("merged with a stronger hit closer than the min. gap") }
            return RejectedCandidate(candidate: c, reasons: why)
        }
    }

    func force(_ id: Int) { forced.insert(id) }

    /// Merges the given shots into one: the first one (in film order) keeps its cut, the cuts of the others are taken out.
    /// A single shot is merged with the one before it.
    func mergeShots(_ ids: Set<Int>) {
        let ordered = visible.filter { ids.contains($0.id) }
        guard !ordered.isEmpty else { return }
        let keep = ordered.count > 1 ? ordered[0] : nil
        let drop = (keep == nil ? ordered : Array(ordered.dropFirst())).filter { !$0.isFirst }
        guard !drop.isEmpty else { status = "The first shot has no cut to take out."; return }
        applyRemoval(Set(drop.map { $0.id }), select: keep?.id ?? visible.last(where: { $0.time < drop[0].time })?.id)
        status = drop.count == 1 ? "Merged 1 shot with the one before it." : "Merged \(drop.count + 1) shots into one."
    }

    /// Takes these cuts out (each shot joins the one before it).
    func removeCuts(_ ids: Set<Int>) {
        let drop = visible.filter { ids.contains($0.id) && !$0.isFirst }
        guard !drop.isEmpty else { return }
        applyRemoval(Set(drop.map { $0.id }), select: visible.last(where: { $0.time < drop[0].time && !ids.contains($0.id) })?.id)
        status = drop.count == 1 ? "Cut taken out." : "\(drop.count) cuts taken out."
    }

    private func applyRemoval(_ ids: Set<Int>, select keep: Int?) {
        removed.formUnion(ids)
        forced.subtract(ids)
        chosen.subtract(ids)
        for id in ids { qualified[id] = nil }
        if let k = keep { select(k) } else { selected = nil; selection = [] }
    }

    func restoreRemovedCuts() { removed = []; status = "All cuts you took out are back." }

    func openShotCheck(at time: Double? = nil) {
        shotCheckTime = time
        ShotsWindow.show(app: self)
    }

    // MARK: Panels

    func chooseInput() {
        let p = NSOpenPanel()
        p.canChooseFiles = true; p.canChooseDirectories = false
        p.message = "Choose a film (mkv, mp4, mov, …)"
        if p.runModal() == .OK, let u = p.url { load(u) }
    }

    func chooseOutputFolder() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = true
        p.prompt = "Choose"
        if p.runModal() == .OK { outDir = p.url }
    }

    // MARK: Export

    func exportAll() {
        guard makePDF || makeStills else { status = "Choose PDF or Stills in Settings ▸ Export."; return }
        if !makeStills { exportPDF(); return }
        guard let input, let info, let tools, let outDir, !busy else { return }
        let list = exportList
        let fmt = format, offset = offsetFrames
        let film = input.deletingPathExtension().lastPathComponent
        progress = 0
        work = Task {
            do { try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true) }
            catch { status = "Cannot create folder: \(error.localizedDescription)"; progress = nil; return }
            var failures: [String] = []
            for (i, c) in list.enumerated() {
                if Task.isCancelled { break }
                status = "Exporting \(i + 1) / \(list.count)…"
                let t = frameTime(c, offsetFrames: offset, fps: info.fps)
                let name = exportFileName(film: film, time: t, fps: info.fps, format: fmt)
                if let err = await exportFrame(tools: tools, input: input, info: exportInfo(info), time: t,
                                               format: fmt, to: outDir.appendingPathComponent(name)) {
                    failures.append("\(name): \(err)")
                }
                progress = Double(i + 1) / Double(max(list.count, 1))
            }
            progress = nil
            if Task.isCancelled {
                status = "Export cancelled."
            } else if failures.isEmpty {
                status = "Exported \(list.count) image\(list.count == 1 ? "" : "s") to \(outDir.path)"
                NSWorkspace.shared.activateFileViewerSelecting([outDir])
            } else {
                status = "\(failures.count) error(s), e.g. \(failures[0])"
            }
            if makePDF && !Task.isCancelled && failures.isEmpty { exportPDF() }       // stills first, then the contact sheet
        }
    }

    // MARK: PDF contact sheet

    private func exportPDF() {
        guard let input, let info, let tools, let outDir, !busy else { return }
        let list = exportList
        guard !list.isEmpty else { return }
        let edits = pdfMontage, offset = offsetFrames
        let caption: FilmCredits? = printCredits ? credits : nil
        let poster = posterCGImage
        let pdfInfo = exportInfo(info)
        let boost = boostPreview && info.isHDROrLog
        let film = input.deletingPathExtension().lastPathComponent
        let work_ = tmpDir.appendingPathComponent("pdf-\(UUID().uuidString)")
        progress = 0
        work = Task {
            try? FileManager.default.createDirectory(at: work_, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: work_) }

            // One cell per frame; with edits every shot is a pair [before | after]
            // (the first frame of the film has no "before" and leaves its cell black).
            var items: [URL?] = []
            var labels: [String] = []                       // Montage: the caption of every card
            var jobs: [FrameJob] = []
            for (i, c) in list.enumerated() {
                labels.append("#\(shots.first(where: { $0.id == c.id })?.number ?? 0) · \(tc(c.time))")
                if edits {
                    if c.isFirst { items.append(nil) }
                    else {
                        let f = work_.appendingPathComponent("b\(i).jpg")
                        jobs.append(FrameJob(file: f, time: beforeTime(c, fps: info.fps)))
                        items.append(f)
                    }
                }
                let f = work_.appendingPathComponent("a\(i).jpg")
                jobs.append(FrameJob(file: f, time: frameTime(c, offsetFrames: offset, fps: info.fps)))
                items.append(f)
            }

            // extract the frames, 4 at a time
            var done = 0
            var start = 0
            while start < jobs.count {
                if Task.isCancelled { break }
                let slice = Array(jobs[start..<min(start + 4, jobs.count)])
                await withTaskGroup(of: Void.self) { group in
                    for j in slice {
                        group.addTask {
                            _ = await makePreview(tools: tools, input: input, info: pdfInfo, time: j.time,
                                                  width: 480, boost: boost, to: j.file)
                        }
                    }
                }
                done += slice.count; start += 4
                progress = 0.95 * Double(done) / Double(jobs.count)
                status = "Extracting frames \(done) / \(jobs.count)…"
            }
            if Task.isCancelled { progress = nil; status = "Export cancelled."; return }

            var barcode: [RGB8]?
            if pdfBarcode && poster != nil {                     // the palette sits on the title page, next to the poster
                status = "Reading the colours of the film…"
                let smp: PaletteSamples?
                if let have = paletteSamples { smp = have } else { smp = await readPaletteSamples(tools: tools, input: input) }
                if let smp { barcode = filmBarcode(smp) }
            }
            status = "Writing PDF…"
            let name = "\(film)_contact-sheet\(edits ? "_with-edits" : "").pdf"
            let url = outDir.appendingPathComponent(name)
            do {
                try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
                try ContactSheet.write(items: items, aspect: CGFloat(info.width) / CGFloat(max(info.height, 1)),
                                       withEdits: edits, caption: caption, barcode: barcode, labels: labels,
                                       poster: poster, to: url)
                let pages = (items.count + ContactSheet.perPage - 1) / ContactSheet.perPage
                status = "Saved \(name) (\(pages) page\(pages == 1 ? "" : "s")) in \(outDir.path)"
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } catch {
                status = "PDF error: \(error.localizedDescription)"
            }
            progress = nil
        }
    }
}


/// A preview image with its colour space stated (sRGB), the same as the playback frames: an untagged JPEG would be shown
/// with whatever the Mac assumes, and the picture would jump when playing starts or stops.
func taggedImage(_ url: URL) -> NSImage? {
    guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
          let cg = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
    let tagged = CGColorSpace(name: CGColorSpace.sRGB).flatMap { cg.copy(colorSpace: $0) } ?? cg
    return NSImage(cgImage: tagged, size: NSSize(width: cg.width, height: cg.height))
}
