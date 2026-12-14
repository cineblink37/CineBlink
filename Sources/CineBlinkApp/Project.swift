import SwiftUI
import AppKit
import UniformTypeIdentifiers
import CineBlinkCore

/// A CineBlink project: which film, what is chosen for export, the cuts added by hand, and the settings.
/// The selection is stored by film time (not by internal numbers), so it still fits after the film is analysed again.
struct ProjectFile: Codable {
    var version = 1
    var filmPath = ""
    var filmSize: Int64 = 0
    var filmModified = 0.0
    // cut detection
    var threshold = 0.05, coverage = 0.25, spike = 1.2, minGap = 0.3
    // view and export
    var offsetFrames = 0
    var output = "png"
    var withEdits = false
    var pdfMontage = false
    var viewMode = "Film strip"
    var stripFrameWidth = 120.0
    var stripMarkExport = true
    var stripShowsDetail = false
    var showOnlyChosen = false
    var boostPreview = true
    var outDir: String?
    var longShotAuto = true
    var longShotSeconds = 20.0
    // credits on the PDF
    var title = "", year = "", director = "", dop = "", editor = "", lenses = "", composer = ""
    var printCredits = true
    var posterPath = ""
    var posters: [String] = []
    // the work itself, as film times in seconds
    var chosen: [Double] = []         // shots chosen for export
    var forced: [Double] = []         // changes taken in as cuts from the shot check
    var removed: [Double] = []        // cuts taken out by hand (merged shots)
    var manual: [Double] = []         // frames added as shots in the scrubber
    var qualities: [Quality] = []     // camera movement set by hand
    var favourites: [Double] = []     // frames kept as favourites (exact film times)
    var subtitleFile: String?         // subtitle file chosen by the user
    var subtitleTrack: Int?           // or the number of a subtitle track of the film
    var subtitlesOnStills = false
    var savedAt = 0.0

    struct Quality: Codable { var time: Double; var move: String }
    struct SizeEntry: Codable { var time: Double; var size: String }
    var sizes: [SizeEntry] = []       // shot sizes set by hand

    init() {}

    /// Missing keys (a project written by another version) fall back to the defaults instead of failing.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        func get<T: Decodable>(_ key: Keys, _ fallback: T) -> T { (try? c.decodeIfPresent(T.self, forKey: key)) ?? fallback }
        version = get(.version, 1); filmPath = get(.filmPath, ""); filmSize = get(.filmSize, 0); filmModified = get(.filmModified, 0)
        threshold = get(.threshold, 0.05); coverage = get(.coverage, 0.25); spike = get(.spike, 1.2); minGap = get(.minGap, 0.3)
        offsetFrames = get(.offsetFrames, 0); output = get(.output, "png"); withEdits = get(.withEdits, false); pdfMontage = get(.pdfMontage, false)
        viewMode = get(.viewMode, "Film strip"); stripFrameWidth = get(.stripFrameWidth, 120.0)
        stripMarkExport = get(.stripMarkExport, true); stripShowsDetail = get(.stripShowsDetail, false)
        showOnlyChosen = get(.showOnlyChosen, false); boostPreview = get(.boostPreview, true)
        outDir = try? c.decodeIfPresent(String.self, forKey: .outDir)
        longShotAuto = get(.longShotAuto, true); longShotSeconds = get(.longShotSeconds, 20.0)
        title = get(.title, ""); year = get(.year, ""); director = get(.director, ""); dop = get(.dop, ""); editor = get(.editor, ""); lenses = get(.lenses, ""); composer = get(.composer, "")
        printCredits = get(.printCredits, true)
        posterPath = get(.posterPath, ""); posters = get(.posters, [])
        chosen = get(.chosen, []); forced = get(.forced, []); removed = get(.removed, []); manual = get(.manual, []); savedAt = get(.savedAt, 0)
        qualities = get(.qualities, [])
        sizes = get(.sizes, [])
        favourites = get(.favourites, [])
        subtitleFile = try? c.decodeIfPresent(String.self, forKey: .subtitleFile)
        subtitleTrack = try? c.decodeIfPresent(Int.self, forKey: .subtitleTrack)
        subtitlesOnStills = get(.subtitlesOnStills, false)
    }

    enum Keys: String, CodingKey {
        case version, filmPath, filmSize, filmModified, threshold, coverage, spike, minGap, offsetFrames, output, withEdits, pdfMontage
        case viewMode, stripFrameWidth, stripMarkExport, stripShowsDetail, showOnlyChosen, boostPreview, outDir
        case longShotAuto, longShotSeconds, title, year, director, dop, editor, lenses, composer, favourites, subtitleFile, subtitleTrack, subtitlesOnStills, printCredits, posterPath, posters, chosen, forced, removed, manual, savedAt, qualities, sizes
    }
}

private let projectType = UTType(filenameExtension: "cineblink")

extension AppModel {

    // MARK: Build / apply

    /// The current work as a project. Nil while no film is open.
    func buildProject() -> ProjectFile? {
        guard let input else { return nil }
        var p = ProjectFile()
        p.filmPath = input.path
        let attrs = (try? FileManager.default.attributesOfItem(atPath: input.path)) ?? [:]
        p.filmSize = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        p.filmModified = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        p.threshold = params.threshold; p.coverage = params.coverage; p.spike = params.spike; p.minGap = params.minGap
        p.offsetFrames = offsetFrames; p.output = output.rawValue; p.withEdits = withEdits; p.pdfMontage = pdfMontage
        p.viewMode = viewMode.rawValue; p.stripFrameWidth = stripFrameWidth; p.stripMarkExport = stripMarkExport
        p.stripShowsDetail = stripShowsDetail; p.showOnlyChosen = showOnlyChosen; p.boostPreview = boostPreview
        p.outDir = outDir?.path
        p.longShotAuto = longShotAuto; p.longShotSeconds = longShotSeconds
        p.title = credits.title; p.year = credits.year; p.director = credits.director; p.dop = credits.dop; p.editor = credits.editor; p.lenses = credits.lenses; p.composer = credits.composer
        p.printCredits = printCredits
        p.posterPath = credits.posterPath; p.posters = credits.posters
        let timeOf = Dictionary(candidates.map { ($0.id, $0.time) }, uniquingKeysWith: { a, _ in a })
        p.chosen = chosen.compactMap { timeOf[$0] }.sorted()
        p.forced = forced.compactMap { timeOf[$0] }.sorted()
        p.removed = removed.compactMap { timeOf[$0] }.sorted()
        p.manual = candidates.filter { $0.isManual }.map { $0.time }.sorted()
        p.qualities = qualified.compactMap { id, move in timeOf[id].map { ProjectFile.Quality(time: $0, move: move.rawValue) } }
            .sorted { $0.time < $1.time }
        p.sizes = sizeOverride.compactMap { id, z in timeOf[id].map { ProjectFile.SizeEntry(time: $0, size: z.rawValue) } }.sorted { $0.time < $1.time }
        p.favourites = favourites
        p.subtitleFile = subtitleOriginFile?.path; p.subtitleTrack = subtitleOriginTrack; p.subtitlesOnStills = subtitlesOnStills
        p.savedAt = Date().timeIntervalSince1970
        return p
    }

    /// Settings that do not depend on the analysis: set before the film is opened.
    private func applySettings(_ p: ProjectFile) {
        params.threshold = p.threshold; params.coverage = p.coverage; params.spike = p.spike; params.minGap = p.minGap
        offsetFrames = p.offsetFrames
        if p.output == "pdf" { makePDF = true; makeStills = false; output = .png }       // older projects
        else { output = OutputKind(rawValue: p.output) ?? .png }
        withEdits = p.withEdits; pdfMontage = p.pdfMontage
        viewMode = ViewMode(rawValue: p.viewMode) ?? .strip
        stripFrameWidth = p.stripFrameWidth; stripMarkExport = p.stripMarkExport; stripShowsDetail = p.stripShowsDetail
        showOnlyChosen = p.showOnlyChosen; boostPreview = p.boostPreview
        outDir = p.outDir.map { URL(fileURLWithPath: $0) }
        credits = FilmCredits()
        credits.title = p.title; credits.year = p.year; credits.director = p.director; credits.dop = p.dop; credits.editor = p.editor; credits.lenses = p.lenses; credits.composer = p.composer
        printCredits = p.printCredits
        credits.posterPath = p.posterPath; credits.posters = p.posters
        reloadPoster()
        favourites = p.favourites
        subtitlesOnStills = p.subtitlesOnStills
    }

    /// Called when the analysis is complete: puts the saved selection back onto the shots.
    func applyPendingProject() {
        guard let p = pendingProject else { return }
        pendingProject = nil
        longShotAuto = p.longShotAuto
        if !p.longShotAuto { longShotSeconds = p.longShotSeconds }
        // subtitles of the project (the film's info and tracks are known by now)
        if let f = p.subtitleFile, FileManager.default.fileExists(atPath: f) { Task { await loadSubtitleFile(URL(fileURLWithPath: f)) } }
        else if let t = p.subtitleTrack { Task { await useSubtitleTrack(t) } }
        let tolerance = max(0.5 / fpsValue, 0.002)

        // frames that were added as shots
        if !p.manual.isEmpty {
            var all = candidates
            var nextID = (all.map { $0.id }.max() ?? 0) + 1
            for t in p.manual where !all.contains(where: { $0.isManual && abs($0.time - t) < tolerance }) {
                all.append(Candidate(id: nextID, time: t, score: 1, coverage: 1, spike: 99, isManual: true,
                                     prevTime: max(0, t - 1 / fpsValue)))
                nextID += 1
            }
            all.sort { $0.time < $1.time }
            candidates = all
        }

        // nearest candidate to a stored time (candidates are sorted by time)
        func find(_ t: Double) -> Candidate? {
            var lo = 0, hi = candidates.count
            while lo < hi { let mid = (lo + hi) / 2; if candidates[mid].time < t { lo = mid + 1 } else { hi = mid } }
            let near = [lo - 1, lo].filter { $0 >= 0 && $0 < candidates.count }.map { candidates[$0] }
            return near.min { abs($0.time - t) < abs($1.time - t) }.flatMap { abs($0.time - t) <= tolerance ? $0 : nil }
        }
        forced = Set(p.forced.compactMap { find($0)?.id })
        removed = Set(p.removed.compactMap { find($0)?.id })
        var q: [Int: CameraMove] = [:]
        for entry in p.qualities { if let c = find(entry.time), let m = CameraMove(rawValue: entry.move) { q[c.id] = m } }
        qualified = q
        var so: [Int: ShotSize] = [:]
        for entry in p.sizes { if let c = find(entry.time), let z = ShotSize(rawValue: entry.size) { so[c.id] = z } }
        sizeOverride = so
        let restored = p.chosen.compactMap { find($0)?.id }
        chosen = Set(restored)
        let missing = p.chosen.count - restored.count
        status = "Project opened: \(restored.count) shot\(restored.count == 1 ? "" : "s") selected"
            + (missing > 0 ? " (\(missing) could not be matched to a cut of this analysis)" : "") + "."
    }

    // MARK: Save

    private func projectName() -> String {
        input?.deletingPathExtension().lastPathComponent ?? "Project"
    }

    /// Save (or Save As). The work can only be saved when the analysis is finished and the selection is in place.
    func saveProject(saveAs: Bool) {
        guard input != nil else { status = "Open a film first."; return }
        guard !busy, pendingProject == nil else { status = "Wait until the analysis has finished, then save the project."; return }
        var url = projectURL
        if url == nil || saveAs {
            let panel = NSSavePanel()
            panel.allowedContentTypes = [projectType].compactMap { $0 }
            panel.nameFieldStringValue = projectName() + ".cineblink"
            panel.directoryURL = projectURL?.deletingLastPathComponent() ?? input?.deletingLastPathComponent()
            panel.message = "Save the project: the film, what you selected and your settings."
            panel.prompt = "Save"
            guard panel.runModal() == .OK, let chosenURL = panel.url else { return }
            url = chosenURL
        }
        guard let target = url, let project = buildProject() else { return }
        if writeProject(project, to: target) {
            projectURL = target
            rememberLast(target)
            status = "Project saved: \(target.lastPathComponent) (\(project.chosen.count) shots selected). Changes are saved automatically from now on."
        }
    }

    @discardableResult
    private func writeProject(_ p: ProjectFile, to url: URL) -> Bool {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            try encoder.encode(p).write(to: url, options: .atomic)
            return true
        } catch {
            status = "Could not save the project: \(error.localizedDescription)"
            return false
        }
    }

    /// Once a project file exists, every change of the selection is saved a moment later, silently.
    func scheduleAutosave() {
        guard projectURL != nil, pendingProject == nil, !busy else { return }
        autosaveTask?.cancel()
        autosaveTask = Task {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            if Task.isCancelled { return }
            if let url = projectURL, pendingProject == nil, !busy, let p = buildProject() { writeProject(p, to: url) }
        }
    }

    // MARK: Open

    /// The last film or project that was opened comes back when the app starts.
    func rememberLast(_ url: URL) {
        UserDefaults.standard.set(url.path, forKey: "lastOpenedPath")
        var list = recentPaths.filter { $0 != url.path }
        list.insert(url.path, at: 0)
        recentPaths = Array(list.prefix(12))
        UserDefaults.standard.set(recentPaths, forKey: "recentPaths")
    }

    func clearRecent() {
        recentPaths = []
        UserDefaults.standard.removeObject(forKey: "recentPaths")
    }

    /// The recent films and projects that still exist, newest first.
    var recentExisting: [URL] {
        recentPaths.filter { FileManager.default.fileExists(atPath: $0) }.map { URL(fileURLWithPath: $0) }
    }

    func reopenLast() {
        guard input == nil, let path = UserDefaults.standard.string(forKey: "lastOpenedPath"),
              FileManager.default.fileExists(atPath: path) else { return }
        handleOpenURL(URL(fileURLWithPath: path))
    }

    func openProjectPanel() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [projectType].compactMap { $0 }
        panel.canChooseDirectories = false
        panel.message = "Choose a CineBlink project"
        if panel.runModal() == .OK, let url = panel.url { openProject(url) }
    }

    func openProject(_ url: URL) {
        guard let data = try? Data(contentsOf: url), let project = try? JSONDecoder().decode(ProjectFile.self, from: data),
              !project.filmPath.isEmpty else {
            status = "“\(url.lastPathComponent)” is not a CineBlink project."
            return
        }
        // find the film: where it was, next to the project file, or ask
        var film = URL(fileURLWithPath: project.filmPath)
        if !FileManager.default.fileExists(atPath: film.path) {
            let beside = url.deletingLastPathComponent().appendingPathComponent(film.lastPathComponent)
            if FileManager.default.fileExists(atPath: beside.path) {
                film = beside
            } else {
                let panel = NSOpenPanel()
                panel.canChooseDirectories = false
                panel.message = "Locate the film “\(film.lastPathComponent)” for this project"
                guard panel.runModal() == .OK, let located = panel.url else { return }
                film = located
            }
        }
        applySettings(project)               // before the film opens, so it opens with these settings
        pendingProject = project
        load(film, keepProject: true)
        projectURL = url                     // load() does not touch it with keepProject
        rememberLast(url)
    }

    /// Finder double-click on a .cineblink file, or a film dropped onto the app.
    func handleOpenURL(_ url: URL) {
        if url.pathExtension.lowercased() == "cineblink" { openProject(url) } else { load(url) }
    }
}
