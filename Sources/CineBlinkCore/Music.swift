import Foundation
import AVFoundation
import SoundAnalysis

/// What the sound of a film looks like, one value per `step` seconds.
/// One music cue of the film (a row of the cue sheet): where it plays, and what the user filled in about it.
public struct MusicCue: Codable, Identifiable, Equatable {
    public var id = UUID()
    public var title = "", kind = "", composer = "", track = "", performer = "", label = "", work = "", comments = ""
    public var start: Double, end: Double          // film time in seconds
    public init(start: Double, end: Double) { self.start = start; self.end = end }
}

public struct MusicTrack: Codable {
    public let step: Double
    public var level: [Float]          // loudness in dB (RMS, 0 = full scale)
    public var music: [Float]          // 0...1: how sure the classifier is that there is music
    public var speech: [Float]         // 0...1: the same for speech
    public var musicLabels: [String]   // the classifier labels that were counted as music
    public var integrated: Float?      // integrated loudness of the whole film (LUFS, gated)
    public var lra: Float?             // loudness range (LU)
    public var cues: [MusicCue]?       // the cue list the user works with (nil = not made yet: the detected passages count)
    public var programStart: Double?   // timecode of the first frame of the film in the cue sheet (e.g. 3600 for 01:00:00:00)
    public var lufs: [Float]?          // momentary loudness (EBU R128, 400 ms) in LUFS, highest value per step; nil = not measured yet
    public init(step: Double, level: [Float], music: [Float], speech: [Float], musicLabels: [String], lufs: [Float]? = nil, integrated: Float? = nil, lra: Float? = nil) {
        self.step = step; self.level = level; self.music = music; self.speech = speech; self.musicLabels = musicLabels; self.lufs = lufs; self.integrated = integrated; self.lra = lra
    }
}

/// The finished sound analysis is kept per film (path, size, date), so opening the same film again is instant.
public enum MusicCache {
    private static func file(for url: URL) -> URL? {
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        let mod = (attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        var h: UInt64 = 1469598103934665603
        for b in "\(url.path)|\(size)|\(Int(mod))|music-v1".utf8 { h = (h ^ UInt64(b)) &* 1099511628211 }
        let dir = base.appendingPathComponent("CineMusic", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent(String(format: "sound-%016llx.json", h))
    }
    public static func load(for url: URL) -> MusicTrack? {
        guard let f = file(for: url), let d = try? Data(contentsOf: f) else { return nil }
        return try? JSONDecoder().decode(MusicTrack.self, from: d)
    }
    public static func save(_ t: MusicTrack, for url: URL) {
        guard let f = file(for: url), let d = try? JSONEncoder().encode(t) else { return }
        try? d.write(to: f, options: .atomic)
    }
}

/// Collects what macOS's built-in sound classifier reports while the sound streams through it.
final class ResultCollector: NSObject, SNResultsObserving, @unchecked Sendable {
    struct Row { let t: Double; let music: Float; let speech: Float }
    private let lock = NSLock()
    private var rows: [Row] = []
    private var failure: String?

    static func isMusic(_ id: String) -> Bool { id.contains("music") || id == "singing" || id == "choir" }
    static func isSpeech(_ id: String) -> Bool { id.contains("speech") }

    func request(_ request: SNRequest, didProduce result: SNResult) {
        guard let r = result as? SNClassificationResult else { return }
        var music: Float = 0, speech: Float = 0
        for c in r.classifications {
            if Self.isMusic(c.identifier) { music = max(music, Float(c.confidence)) }
            if Self.isSpeech(c.identifier) { speech = max(speech, Float(c.confidence)) }
        }
        let mid = r.timeRange.start.seconds + r.timeRange.duration.seconds / 2
        lock.lock(); rows.append(Row(t: mid, music: music, speech: speech)); lock.unlock()
    }

    func request(_ request: SNRequest, didFailWithError error: Error) {
        lock.lock(); failure = error.localizedDescription; lock.unlock()
    }

    func requestDidComplete(_ request: SNRequest) {}

    var snapshot: (rows: [Row], failure: String?) {
        lock.lock(); defer { lock.unlock() }
        return (rows, failure)
    }
}

/// Cuts the byte stream from ffmpeg into sound buffers, measures the level and hands the buffers to the classifier.
final class AudioFeeder: @unchecked Sendable {
    private let lock = NSLock()
    private let analyzer: SNAudioStreamAnalyzer
    private let format: AVAudioFormat
    private var leftover = Data()
    private var position: AVAudioFramePosition = 0
    private var sumSquares = 0.0, counted = 0
    private(set) var levels: [Float] = []
    private(set) var samples: Int64 = 0
    let binSamples: Int

    init(analyzer: SNAudioStreamAnalyzer, format: AVAudioFormat, binSamples: Int) {
        self.analyzer = analyzer; self.format = format; self.binSamples = binSamples
    }

    func feed(_ data: Data) {
        lock.lock(); defer { lock.unlock() }
        let d = leftover + data
        let usable = d.count / 4 * 4
        leftover = d.subdata(in: usable..<d.count)
        let n = usable / 4
        guard n > 0, let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(n)),
              let dst = buf.floatChannelData?[0] else { return }
        buf.frameLength = AVAudioFrameCount(n)
        d.withUnsafeBytes { raw in
            if let base = raw.baseAddress { memcpy(dst, base, n * 4) }
        }
        for i in 0..<n {
            let v = Double(dst[i])
            sumSquares += v * v; counted += 1
            if counted == binSamples {
                levels.append(Float(10 * log10(max(sumSquares / Double(counted), 1e-9))))
                sumSquares = 0; counted = 0
            }
        }
        analyzer.analyze(buf, atAudioFramePosition: position)
        position += AVAudioFramePosition(n)
        samples += Int64(n)
    }
}

/// Reads the whole sound of the film once (mono, 16 kHz) and asks macOS's sound classifier about it, about twice a second.
public func analyzeMusic(tools: Tools, input: URL, duration: Double,
                  progress: @escaping @Sendable (Double) -> Void) async throws -> MusicTrack {
    let rate = 16000, step = 0.5
    guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(rate), channels: 1, interleaved: false)
    else { throw EngineError("Cannot prepare the sound analysis.") }
    let analyzer = SNAudioStreamAnalyzer(format: format)
    let request = try SNClassifySoundRequest(classifierIdentifier: .version1)
    let collector = ResultCollector()
    try analyzer.add(request, withObserver: collector)
    let labels = request.knownClassifications.filter { ResultCollector.isMusic($0) }

    let feeder = AudioFeeder(analyzer: analyzer, format: format, binSamples: Int(step * Double(rate)))
    let total = max(1, duration * Double(rate))
    let ok = await streamAudioMono(tools: tools, input: input, rate: rate) { data in
        feeder.feed(data)
        progress(min(1, Double(feeder.samples) / total))
    }
    analyzer.completeAnalysis()
    guard !feeder.levels.isEmpty else {
        throw EngineError(ok ? "The film has no sound." : "ffmpeg could not read the sound of this film.")
    }

    let (rows, failure) = collector.snapshot
    guard !rows.isEmpty else { throw EngineError(failure ?? "The sound classifier returned nothing.") }
    let bins = feeder.levels.count
    var music = [Float](repeating: 0, count: bins), speech = music
    var seen = [Bool](repeating: false, count: bins)
    for r in rows {
        let i = Int(r.t / step)
        guard i >= 0, i < bins else { continue }
        music[i] = max(music[i], r.music); speech[i] = max(speech[i], r.speech); seen[i] = true
    }
    var last: (Float, Float) = (0, 0)                  // where the classifier gave nothing, keep the last value
    for i in 0..<bins {
        if seen[i] { last = (music[i], speech[i]) } else { music[i] = last.0; speech[i] = last.1 }
    }
    return MusicTrack(step: step, level: feeder.levels, music: music, speech: speech, musicLabels: labels)
}

private final class LufsCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var time = 0.0
    var values: [Float]
    var integrated: Float?, lra: Float?
    let step: Double
    init(bins: Int, step: Double) { values = [Float](repeating: -70, count: bins); self.step = step }
    func line(_ l: String) {
        lock.lock(); defer { lock.unlock() }
        if let r = l.range(of: "lavfi.r128.I=") {
            if let v = Float(l[r.upperBound...].trimmingCharacters(in: .whitespaces)), v.isFinite { integrated = v }
        } else if let r = l.range(of: "lavfi.r128.LRA=") {
            if let v = Float(l[r.upperBound...].trimmingCharacters(in: .whitespaces)), v.isFinite { lra = v }
        } else if let r = l.range(of: "pts_time:") {
            time = Double(l[r.upperBound...].trimmingCharacters(in: .whitespaces)) ?? time
        } else if let r = l.range(of: "lavfi.r128.M=") {
            guard let v = Float(l[r.upperBound...].trimmingCharacters(in: .whitespaces)), v.isFinite else { return }
            let i = Int(time / step)
            if i >= 0, i < values.count, v > values[i] { values[i] = v }
        }
    }
}

/// Momentary loudness (EBU R128 / ITU-R BS.1770, 400 ms window, K-weighted) from ffmpeg's ebur128 filter, the highest value per step.
public func measureLoudness(tools: Tools, input: URL, bins: Int, step: Double) async -> (values: [Float], integrated: Float?, lra: Float?)? {
    let c = LufsCollector(bins: bins, step: step)
    let r = await runProcess(tools.ffmpeg, ["-hide_banner", "-loglevel", "error", "-nostdin", "-i", input.path,
        "-map", "0:a:0", "-vn", "-sn", "-dn",
        "-af", "ebur128=metadata=1:peak=none,ametadata=mode=print:file=-",
        "-f", "null", "-"], onStdoutLine: { c.line($0) })
    return r.status == 0 ? (c.values, c.integrated, c.lra) : nil
}

/// Turns the music confidence into passages: smoothed over 2.5 s, above the threshold, small gaps closed, short ones dropped.
public func findMusicPassages(_ music: [Float], step: Double, threshold: Float, minLength: Double, bridge: Double) -> [(start: Double, end: Double)] {
    guard !music.isEmpty else { return [] }
    let r = 2
    var smooth = [Float](repeating: 0, count: music.count)
    for i in 0..<music.count {
        let a = max(0, i - r), b = min(music.count - 1, i + r)
        var s: Float = 0
        for j in a...b { s += music[j] }
        smooth[i] = s / Float(b - a + 1)
    }
    var runs: [(Int, Int)] = []
    var i = 0
    while i < smooth.count {
        if smooth[i] >= threshold {
            var j = i
            while j < smooth.count && smooth[j] >= threshold { j += 1 }
            runs.append((i, j)); i = j
        } else { i += 1 }
    }
    // Hysteresis: a passage starts at the threshold but only ends when the confidence falls well below it,
    // so a dip in the middle of a piece does not cut it in two.
    let low = threshold * 0.6
    runs = runs.map { r in
        var a = r.0, b = r.1
        while a > 0 && smooth[a - 1] >= low { a -= 1 }
        while b < smooth.count && smooth[b] >= low { b += 1 }
        return (a, b)
    }
    var merged: [(Int, Int)] = []
    for run in runs {
        if let last = merged.last, Double(run.0 - last.1) * step <= bridge { merged[merged.count - 1].1 = max(last.1, run.1) }
        else { merged.append(run) }
    }
    return merged.filter { Double($0.1 - $0.0) * step >= minLength }
                 .map { (start: Double($0.0) * step, end: Double($0.1) * step) }
}
