import SwiftUI
import AppKit
import CineBlinkCore

@main
struct CineMusicApp: App {
    @StateObject private var model = MusicModel()
    var body: some Scene {
        WindowGroup("CineMusic") {
            MusicView()
                .environmentObject(model)
                .frame(minWidth: 900, minHeight: 560)
                .preferredColorScheme(.dark)
                .onAppear {
                    NSApp.setActivationPolicy(.regular)       // also when started without an app bundle
                    NSApp.activate(ignoringOtherApps: true)
                }
        }
        .commands {
            CommandGroup(after: .newItem) {
                Button("Open Film…") { model.choose() }.keyboardShortcut("o", modifiers: .command)
                Button("Export Music Passages…") { model.exportPassages() }
                    .keyboardShortcut("e", modifiers: .command).disabled(model.passages.isEmpty)
            }
        }
    }
}

@MainActor
final class MusicModel: ObservableObject {
    @Published var input: URL?
    @Published var info: VideoInfo?
    @Published var shots: [Shot] = []
    @Published var track: MusicTrack?
    @Published var status = "Open a film (⌘O) or drop it here: CineMusic shows where music plays and how loud the film is."
    @Published var busy = false
    @Published var audioProgress = 0.0
    @Published var cutProgress = 0.0
    @Published private(set) var passages: [(start: Double, end: Double)] = []
    @Published private(set) var musicMask: [Bool] = []
    @Published private(set) var shotShare: [Int: Double] = [:]      // shot id → share of the shot with music (0...1)

    @Published var threshold: Double { didSet { UserDefaults.standard.set(threshold, forKey: "music.threshold"); recompute() } }
    @Published var minLength: Double { didSet { UserDefaults.standard.set(minLength, forKey: "music.minLength"); recompute() } }
    @Published var bridge: Double { didSet { UserDefaults.standard.set(bridge, forKey: "music.bridge"); recompute() } }
    private var task: Task<Void, Never>?
    private var soundTask: Task<MusicTrack, Error>?
    private var cutTask: Task<(candidates: [Candidate], report: AnalysisReport), Error>?

    init() {
        let d = UserDefaults.standard
        threshold = d.object(forKey: "music.threshold") as? Double ?? 0.5
        minLength = d.object(forKey: "music.minLength") as? Double ?? 4
        bridge = d.object(forKey: "music.bridge") as? Double ?? 3
    }

    var progress: Double { (audioProgress + cutProgress) / 2 }
    var duration: Double { track.map { Double($0.level.count) * $0.step } ?? info?.duration ?? 0 }

    func choose() {
        let p = NSOpenPanel()
        p.canChooseFiles = true; p.canChooseDirectories = false; p.allowsMultipleSelection = false
        p.message = "Choose a film"
        if p.runModal() == .OK, let u = p.url { open(u) }
    }

    func open(_ url: URL) {
        task?.cancel(); soundTask?.cancel(); cutTask?.cancel()
        input = url; info = nil; track = nil; shots = []; passages = []; musicMask = []; shotShare = [:]
        busy = true; audioProgress = 0; cutProgress = 0
        status = "Reading the film…"
        task = Task {
            defer { busy = false }
            do {
                let tools = try Tools.locate()
                let info = try await probe(tools: tools, input: url)
                self.info = info
                // The sound is ready much sooner than the cuts, so it is shown as soon as it is there.
                // Both results are kept for the next time (the cuts in the same file CineBlink uses).
                soundTask = Task { () async throws -> MusicTrack in
                    if let saved = MusicCache.load(for: url) { return saved }
                    let found = try await analyzeMusic(tools: tools, input: url, duration: info.duration, progress: { f in
                        Task { @MainActor in self.audioProgress = f }
                    })
                    MusicCache.save(found, for: url)
                    return found
                }
                cutTask = Task { () async throws -> (candidates: [Candidate], report: AnalysisReport) in
                    if let saved = AnalysisCache.load(for: url) { return saved }
                    let found = try await analyzeCandidates(tools: tools, input: url, info: info, progress: { f in
                        Task { @MainActor in self.cutProgress = f }
                    })
                    AnalysisCache.save(found.candidates, report: found.report, for: url)
                    return found
                }
                status = "Analysing the sound…"
                let found = try await soundTask!.value
                if Task.isCancelled { return }
                audioProgress = 1
                track = found
                recompute()
                status = "Sound analysed. The cuts are still being analysed…"
                let analysis = try await cutTask!.value
                if Task.isCancelled { return }
                cutProgress = 1
                shots = buildShots(selectCuts(analysis.candidates, CutParams()), report: analysis.report, fps: info.fps)
                recompute()
                status = "Done."
            } catch {
                cutTask?.cancel()
                if !Task.isCancelled { status = "Error: \(error.localizedDescription)" }
            }
        }
    }

    private func recompute() {
        guard let t = track else { return }
        passages = findMusicPassages(t.music, step: t.step, threshold: Float(threshold), minLength: minLength, bridge: bridge)
        var mask = [Bool](repeating: false, count: t.level.count)
        for p in passages {
            let a = max(0, Int(p.start / t.step)), b = min(mask.count, Int((p.end / t.step).rounded(.up)))
            if a < b { for i in a..<b { mask[i] = true } }
        }
        musicMask = mask
        var share: [Int: Double] = [:]
        for s in shots {
            let a = s.start, b = max(s.start + s.length, s.start + 0.001)
            var inside = 0.0
            for p in passages where p.end > a && p.start < b { inside += min(b, p.end) - max(a, p.start) }
            share[s.id] = min(1, inside / (b - a))
        }
        shotShare = share
    }

    var musicSeconds: Double { passages.reduce(0) { $0 + ($1.end - $1.start) } }

    func exportPassages() {
        guard let info, !passages.isEmpty else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = (input?.deletingPathExtension().lastPathComponent ?? "film") + "_music.csv"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        var text = "start;end;length_seconds\n"
        for p in passages {
            text += "\(timecodeColon(p.start, fps: info.fps));\(timecodeColon(p.end, fps: info.fps));\(String(format: "%.1f", p.end - p.start))\n"
        }
        do { try text.write(to: url, atomically: true, encoding: .utf8); status = "Saved \(url.lastPathComponent)" }
        catch { status = "Cannot save: \(error.localizedDescription)" }
    }
}
