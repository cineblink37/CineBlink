import Foundation
import AVFoundation
import SoundAnalysis
import CineBlinkCore

/// What the sound of a film looks like, one value per `step` seconds.
struct MusicTrack {
    let step: Double
    var level: [Float]          // loudness in dB (RMS, 0 = full scale)
    var music: [Float]          // 0...1: how sure the classifier is that there is music
    var speech: [Float]         // 0...1: the same for speech
    var musicLabels: [String]   // the classifier labels that were counted as music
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
func analyzeMusic(tools: Tools, input: URL, duration: Double,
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

/// Turns the music confidence into passages: smoothed over 2.5 s, above the threshold, small gaps closed, short ones dropped.
func musicPassages(_ music: [Float], step: Double, threshold: Float, minLength: Double, bridge: Double) -> [(start: Double, end: Double)] {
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
    var merged: [(Int, Int)] = []
    for run in runs {
        if let last = merged.last, Double(run.0 - last.1) * step <= bridge { merged[merged.count - 1].1 = run.1 }
        else { merged.append(run) }
    }
    return merged.filter { Double($0.1 - $0.0) * step >= minLength }
                 .map { (start: Double($0.0) * step, end: Double($0.1) * step) }
}
