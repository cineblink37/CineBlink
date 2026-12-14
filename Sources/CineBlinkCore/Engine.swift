import Foundation
import CoreGraphics

// MARK: - Typen

public struct VideoInfo {
    public var width = 0, height = 0
    public var fps = 25.0
    public var duration = 0.0
    public var pixFmt = "", colorSpace = "", transfer = "", primaries = ""
    public var bitDepth = 8
    public var sarNum = 1, sarDen = 1       // pixel aspect ratio (anamorphic files)
    public var subtitleFile: String?        // when set, the subtitles in this file are burned into every picture made from this info
    public init() {}

    /// Picture shape as it is shown: pixels × pixel aspect ratio.
    public var displayAspect: Double {
        Double(width) / Double(max(height, 1)) * Double(max(sarNum, 1)) / Double(max(sarDen, 1))
    }

    /// 24, 25, 23.976: no decimals for a whole frame rate.
    public var fpsText: String {
        abs(fps - fps.rounded()) < 0.0005 ? String(format: "%.0f", fps) : String(format: "%.3f", fps)
    }

    /// "1.78:1 (16:9)", "2.39:1": the decimal form is the film convention, the common TV / photo names are added.
    public var aspectText: String {
        let r = displayAspect
        guard r > 0 else { return "?" }
        var text = String(format: "%.2f:1", r)
        let names: [(Double, String)] = [(4.0 / 3, "4:3"), (3.0 / 2, "3:2"), (16.0 / 10, "16:10"), (16.0 / 9, "16:9"), (21.0 / 9, "21:9")]
        if let n = names.first(where: { abs($0.0 - r) < 0.012 }) { text += " (\(n.1))" }
        return text
    }
    public var isHDROrLog: Bool {
        ["smpte2084", "arib-std-b67"].contains(transfer) || transfer.contains("log")
    }
    public var summary: String {
        "\(aspectText) · \(fpsText) fps · \(width)×\(height) · \(bitDepth) bit · \(pixFmt) · \(colorSpace.isEmpty ? "?" : colorSpace) / \(transfer.isEmpty ? "?" : transfer)"
    }
}

public struct Candidate: Identifiable, Hashable, Codable {
    public let id: Int          // 0 = first frame of the film
    public let time: Double     // exact time of the first frame of the new shot (taken from the file's timestamps)
    public let prevTime: Double // exact time of the last frame of the previous shot
    public let score: Double    // 0...1, average change versus the previous frame
    public let coverage: Double // 0...1, share of the image area that changed strongly
    public let spike: Double    // peak relative to neighbouring frames (cut = high, movement = low)
    public let isManual: Bool   // added by hand in the scrubber; `time` is then the exact export frame
    public var isFirst: Bool { id == 0 }
    public init(id: Int, time: Double, score: Double, coverage: Double = 1, spike: Double = 99,
                isManual: Bool = false, prevTime: Double? = nil) {
        self.id = id; self.time = time; self.score = score; self.coverage = coverage; self.spike = spike
        self.isManual = isManual
        self.prevTime = prevTime ?? max(0, time - 1.0 / 24.0)
    }
}

/// Filters that select cuts live from the stored candidates.
public struct CutParams: Equatable {
    public var threshold = 0.05    // minimum change (average over the image)
    public var coverage = 0.25     // minimum share of the image that must change (shots that share a big sky / wall change less)
    public var spike = 1.2         // minimum peak versus neighbouring frames: the main difference between a cut and movement (1.2 = sensitive, 4 = regular)
    public var minGap = 0.3        // seconds; hits closer together are merged
    public init() {}
}

/// `forced`: candidates the user added by hand from the shot check; they always count as cuts.
public func selectCuts(_ all: [Candidate], _ p: CutParams, forced: Set<Int> = [], removed: Set<Int> = []) -> [Candidate] {
    var out: [Candidate] = []
    for c in all {
        if c.isFirst || c.isManual || forced.contains(c.id) { out.append(c); continue }
        guard c.score >= p.threshold, c.coverage >= p.coverage, c.spike >= p.spike else { continue }
        if let last = out.last, c.time - last.time < p.minGap {
            if !last.isFirst && !last.isManual && !forced.contains(last.id) && c.score > last.score { out[out.count - 1] = c }   // keep the stronger one
            continue
        }
        out.append(c)
    }
    // cuts taken out by hand (merged shots): removed at the end, so a weaker neighbour does not take their place
    return removed.isEmpty ? out : out.filter { $0.isFirst || !removed.contains($0.id) }
}

// MARK: - Shots and the timecode check

/// One shot: from the frame after a cut to the frame before the next one.
public struct Shot: Identifiable {
    public let id: Int            // id of the candidate that starts the shot
    public let number: Int        // 1-based
    public let start: Double      // time of its first frame
    public let end: Double        // time of its last frame
    public let length: Double     // seconds, from its first frame to the first frame of the next shot
    public let timeJump: Double   // > 0: seconds missing in the file's timestamps right before this shot
    public let isManual: Bool
}

public struct TimeJump: Codable { public let time: Double; public let gap: Double }

/// What the analysis saw, to check it against the file.
public struct AnalysisReport: Codable {
    public var frames = 0
    public var firstTime = 0.0, lastTime = 0.0
    public var typicalFrame = 1.0 / 24.0       // usual distance between two frames (median)
    public var exactTimestamps = true          // false: times were estimated from the frame rate
    public var jumps: [TimeJump] = []          // places where the file's frame spacing is irregular
    public var colorTimes: [Float] = []        // time of every analysed frame ...
    public var colorRGB = Data()               // ... and its average colour (R, G, B bytes), for the colour strip
    public var motion = Data()                 // movement in the four corners of every frame, 4 bytes
    public init() {}
}

public func buildShots(_ cuts: [Candidate], report: AnalysisReport, fps: Double) -> [Shot] {
    let cuts = cuts.sorted { $0.time < $1.time }
    guard !cuts.isEmpty else { return [] }
    let frame = report.typicalFrame > 0 ? report.typicalFrame : 1 / max(fps, 1)
    let filmEnd = report.lastTime + frame
    var shots: [Shot] = []
    for (k, c) in cuts.enumerated() {
        let next = k + 1 < cuts.count ? cuts[k + 1] : nil
        let gapBefore = c.isFirst ? 0 : c.time - c.prevTime
        shots.append(Shot(id: c.id, number: k + 1, start: c.time,
                          end: next?.prevTime ?? report.lastTime,
                          length: (next?.time ?? filmEnd) - c.time,
                          timeJump: gapBefore > frame * 1.8 ? gapBefore - frame : 0,
                          isManual: c.isManual))
    }
    return shots
}

/// How the camera moves during a shot: locked off (the corners of the picture do not move) or moving.
public enum CameraMove: String, Codable, CaseIterable, Identifiable {
    case still = "Static", moving = "Moving"
    public var id: String { rawValue }
    /// One line for the help and tooltips.
    public var meaning: String {
        switch self {
        case .still: return "locked-off camera (tripod); people may move in the picture"
        case .moving: return "the camera moves (pan, tilt, zoom, handheld ...)"
        }
    }
}

public struct ShotMotion {
    public let move: CameraMove
    public let cornersStill: Int     // of the corners that have detail, how many do not move
    public let cornersWithDetail: Int
}

/// The camera movement of every shot (key = shot id) from the stored corner movement of its frames.
/// Shots under 6 frames, or without two corners that have detail, are left out.
public func shotMotions(_ shots: [Shot], report: AnalysisReport) -> [Int: ShotMotion] {
    let times = report.colorTimes, m = report.motion
    guard !times.isEmpty, m.count >= times.count * 4 else { return [:] }
    func lowerBound(_ t: Float) -> Int {
        var lo = 0, hi = times.count
        while lo < hi { let mid = (lo + hi) / 2; if times[mid] < t { lo = mid + 1 } else { hi = mid } }
        return lo
    }
    var out: [Int: ShotMotion] = [:]
    for s in shots {
        let i0 = lowerBound(Float(s.start) - 0.001) + 2          // the first frames of a shot (the cut) are skipped
        let i1 = min(times.count - 1, lowerBound(Float(s.end) + 0.001))
        guard i1 - i0 + 1 >= 6 else { continue }
        var cornerValues: [[Double]] = [[], [], [], []]
        for i in i0...i1 {
            for c in 0..<4 where m[i * 4 + c] != 255 { cornerValues[c].append(Double(m[i * 4 + c]) / 100) }
        }
        let frames = i1 - i0 + 1
        // A corner counts when it has detail in at least half of the frames; it is "still" when its median movement
        // is under 0.08 pixel (of the 96-pixel-wide analysis picture).
        var withDetail = 0, still = 0
        for values in cornerValues where values.count * 2 >= frames {
            withDetail += 1
            if values.sorted()[values.count / 2] < 0.08 { still += 1 }
        }
        guard withDetail >= 2 else { continue }
        let locked = still >= max(2, withDetail - 1)             // one corner may be covered by a person
        out[s.id] = ShotMotion(move: locked ? .still : .moving, cornersStill: still, cornersWithDetail: withDetail)
    }
    return out
}

public struct RGB8: Equatable, Codable {
    public var r: UInt8, g: UInt8, b: UInt8
    public init(r: UInt8, g: UInt8, b: UInt8) { self.r = r; self.g = g; self.b = b }
}

/// Average colour of every shot (key = shot id), from the colours of its analysed frames.
public func shotColors(_ shots: [Shot], report: AnalysisReport) -> [Int: RGB8] {
    let times = report.colorTimes, rgb = report.colorRGB
    guard !times.isEmpty, rgb.count >= times.count * 3 else { return [:] }
    func lowerBound(_ t: Float) -> Int {
        var lo = 0, hi = times.count
        while lo < hi { let mid = (lo + hi) / 2; if times[mid] < t { lo = mid + 1 } else { hi = mid } }
        return lo
    }
    var out: [Int: RGB8] = [:]
    for s in shots {
        let i0 = lowerBound(Float(s.start) - 0.001)
        guard i0 < times.count else { continue }
        let i1 = min(times.count - 1, max(i0, lowerBound(Float(s.end) + 0.001)))
        let step = max(1, (i1 - i0 + 1) / 48)                 // at most about 48 frames per shot
        var r = 0, g = 0, b = 0, n = 0, i = i0
        while i <= i1 {
            r += Int(rgb[i * 3]); g += Int(rgb[i * 3 + 1]); b += Int(rgb[i * 3 + 2]); n += 1; i += step
        }
        if n > 0 { out[s.id] = RGB8(r: UInt8(r / n), g: UInt8(g / n), b: UInt8(b / n)) }
    }
    return out
}

/// HH:MM:SS:FF
public func timecodeColon(_ t: Double, fps: Double) -> String {
    let base = max(Int(fps.rounded()), 1)
    let total = max(0, Int((t * fps).rounded()))
    let secs = total / base, ff = total % base
    return String(format: "%02d:%02d:%02d:%02d", secs / 3600, (secs / 60) % 60, secs % 60, ff)
}

public enum ImageFormat: String, CaseIterable, Identifiable {
    case png, jpg
    public var id: String { rawValue }
    public var label: String { self == .png ? "PNG (lossless, 16-bit)" : "JPEG (highest quality)" }
}

public struct EngineError: LocalizedError {
    public let message: String
    public init(_ m: String) { message = m }
    public var errorDescription: String? { message }
}

/// Thrown when ffmpeg / ffprobe cannot be found. The app answers it by offering to install them.
public struct ToolsMissingError: LocalizedError {
    public let missing: [String]
    public var errorDescription: String? {
        "\(missing.joined(separator: " and ")) not installed yet. CineBlink can install it for you."
    }
}

public struct Tools {
    public let ffmpeg: String, ffprobe: String
    public let ffplay: String?      // optional, only used for sound during playback
    public init(ffmpeg: String, ffprobe: String, ffplay: String?) {
        self.ffmpeg = ffmpeg; self.ffprobe = ffprobe; self.ffplay = ffplay
    }
    /// Looks in the app bundle, in the folder the setup installs to, and in the usual Homebrew places.
    public static func locate() throws -> Tools {
        let ff = ToolInstaller.find("ffmpeg"), fp = ToolInstaller.find("ffprobe")
        guard let ffmpeg = ff, let ffprobe = fp else {
            throw ToolsMissingError(missing: [ff == nil ? "ffmpeg" : nil, fp == nil ? "ffprobe" : nil].compactMap { $0 })
        }
        return Tools(ffmpeg: ffmpeg, ffprobe: ffprobe, ffplay: ToolInstaller.find("ffplay"))
    }
}

// MARK: - Prozesse

final class Collector: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data(), partial = Data()
    private let onLine: ((String) -> Void)?
    private let onData: ((Data) -> Void)?
    private let retain: Bool
    init(onLine: ((String) -> Void)?, onData: ((Data) -> Void)? = nil, retain: Bool = true) {
        self.onLine = onLine; self.onData = onData; self.retain = retain
    }
    func feed(_ chunk: Data) {
        guard !chunk.isEmpty else { return }
        lock.lock()
        if retain { data.append(chunk) }
        var lines: [String] = []
        if onLine != nil {
            partial.append(chunk)
            while let i = partial.firstIndex(of: 10) {
                lines.append(String(decoding: partial[partial.startIndex..<i], as: UTF8.self))
                partial.removeSubrange(partial.startIndex...i)
            }
        }
        lock.unlock()
        if let onLine = onLine { lines.forEach(onLine) }
        onData?(chunk)
    }
    var all: Data { lock.lock(); defer { lock.unlock() }; return data }
}

struct ProcessResult { var status: Int32; var stdout: Data; var stderr: String }

func runProcess(_ exe: String, _ args: [String],
                onStdoutLine: ((String) -> Void)? = nil,
                onStdoutData: ((Data) -> Void)? = nil,
                onStderrLine: ((String) -> Void)? = nil) async -> ProcessResult {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: exe)
    p.arguments = args
    let outPipe = Pipe(), errPipe = Pipe()
    p.standardOutput = outPipe; p.standardError = errPipe
    p.standardInput = FileHandle.nullDevice
    let out = Collector(onLine: onStdoutLine, onData: onStdoutData, retain: onStdoutData == nil)
    let err = Collector(onLine: onStderrLine, retain: onStderrLine == nil)
    outPipe.fileHandleForReading.readabilityHandler = { out.feed($0.availableData) }
    errPipe.fileHandleForReading.readabilityHandler = { err.feed($0.availableData) }

    var started = false
    await withTaskCancellationHandler {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            p.terminationHandler = { _ in cont.resume() }
            do { try p.run(); started = true } catch { cont.resume() }
        }
    } onCancel: {
        if p.isRunning { p.terminate() }
    }
    outPipe.fileHandleForReading.readabilityHandler = nil
    errPipe.fileHandleForReading.readabilityHandler = nil
    out.feed(outPipe.fileHandleForReading.readDataToEndOfFile())
    err.feed(errPipe.fileHandleForReading.readDataToEndOfFile())
    return ProcessResult(status: started ? p.terminationStatus : -1,
                         stdout: out.all, stderr: String(decoding: err.all, as: UTF8.self))
}

// MARK: - Analyse

public func probe(tools: Tools, input: URL) async throws -> VideoInfo {
    let r = await runProcess(tools.ffprobe, ["-v", "error", "-select_streams", "v:0",
                                             "-show_streams", "-show_format", "-of", "json", input.path])
    guard let j = try? JSONSerialization.jsonObject(with: r.stdout) as? [String: Any],
          let s = (j["streams"] as? [[String: Any]])?.first
    else { throw EngineError("No video stream found.\n\(r.stderr)") }
    var v = VideoInfo()
    v.width = s["width"] as? Int ?? 0
    v.height = s["height"] as? Int ?? 0
    v.pixFmt = s["pix_fmt"] as? String ?? ""
    if let sar = s["sample_aspect_ratio"] as? String {                 // e.g. "1:1", "32:27"; "0:1" / "N/A" = unknown
        let p = sar.split(separator: ":").compactMap { Int($0) }
        if p.count == 2, p[0] > 0, p[1] > 0 { v.sarNum = p[0]; v.sarDen = p[1] }
    }
    v.colorSpace = s["color_space"] as? String ?? ""
    v.transfer = s["color_transfer"] as? String ?? ""
    v.primaries = s["color_primaries"] as? String ?? ""
    if let rate = s["avg_frame_rate"] as? String {
        let p = rate.split(separator: "/").compactMap { Double($0) }
        if p.count == 2, p[1] > 0 { v.fps = p[0] / p[1] }
    }
    if let b = s["bits_per_raw_sample"] as? String, let n = Int(b) { v.bitDepth = n }
    else if v.pixFmt.contains("12") { v.bitDepth = 12 }
    else if v.pixFmt.contains("10") { v.bitDepth = 10 }
    if let f = j["format"] as? [String: Any], let d = f["duration"] as? String { v.duration = Double(d) ?? 0 }
    if v.duration == 0, let d = s["duration"] as? String { v.duration = Double(d) ?? 0 }
    return v
}

/// Evaluates the raw frames (96×54, RGB) as they arrive: change, affected area, spike.
final class FrameAnalyzer: @unchecked Sendable {
    static let w = 96, h = 54
    static let frameBytes = w * h * 3
    private let lock = NSLock()
    private var buf = [UInt8]()
    private var prev = [UInt8]()
    private var prevRange = 255            // bright end (95th percentile) of the previous frame
    private(set) var d: [Float] = [], cov: [Float] = []
    private var times: [Double] = []       // real timestamp of every decoded frame (from ffmpeg's showinfo)
    private var meanRGB = [UInt8]()        // average colour of every frame, 3 bytes each

    // camera motion (see estimateMotion)
    private var motionBytes = [UInt8]()                                   // 4 bytes per frame: the four corners
    private static let cornerW = 16, cornerH = 10
    private static let corners: [(Int, Int)] = [(2, 2), (w - 2 - cornerW, 2), (2, h - 2 - cornerH), (w - 2 - cornerW, h - 2 - cornerH)]
    private var lumaRaw = [Float](repeating: 0, count: FrameAnalyzer.w * FrameAnalyzer.h)
    private var lumaTmp = [Float](repeating: 0, count: FrameAnalyzer.w * FrameAnalyzer.h)
    private var blurPrev = [Float](repeating: 0, count: FrameAnalyzer.w * FrameAnalyzer.h)
    private var blurCur = [Float](repeating: 0, count: FrameAnalyzer.w * FrameAnalyzer.h)
    private var havePrevBlur = false
    private var errorTail: [String] = []

    /// Called for every line ffmpeg writes to stderr: showinfo lines carry the frame timestamps.
    func noteLine(_ line: String) {
        lock.lock(); defer { lock.unlock() }
        if line.contains("showinfo"), let r = line.range(of: "pts_time:") {
            let tok = line[r.upperBound...].drop(while: { $0 == " " }).prefix { !$0.isWhitespace }
            times.append(Double(tok) ?? .nan)
        } else {
            errorTail.append(line)
            if errorTail.count > 40 { errorTail.removeFirst() }
        }
    }
    var errorText: String { lock.lock(); defer { lock.unlock() }; return errorTail.joined(separator: "\n") }

    var frameCount: Int { lock.lock(); defer { lock.unlock() }; return d.count }

    func feed(_ data: Data) {
        lock.lock(); defer { lock.unlock() }
        buf.append(contentsOf: data)
        let fb = FrameAnalyzer.frameBytes
        var offset = 0
        while buf.count - offset >= fb {
            process(offset)
            offset += fb
        }
        if offset > 0 { buf.removeFirst(offset) }
    }

    /// 95th percentile of the brightness of one frame: how bright its bright parts are.
    private func range95(_ off: Int) -> Int {
        var hist = [Int](repeating: 0, count: 256)
        let fb = FrameAnalyzer.frameBytes
        buf.withUnsafeBufferPointer { b in
            var i = off
            while i < off + fb { hist[(Int(b[i]) + Int(b[i + 1]) + Int(b[i + 2])) / 3] += 1; i += 3 }
        }
        let target = Int(Double(FrameAnalyzer.w * FrameAnalyzer.h) * 0.95)
        var acc = 0
        for v in 0..<256 { acc += hist[v]; if acc >= target { return max(v, 1) } }
        return 255
    }

    private func process(_ off: Int) {
        let fb = FrameAnalyzer.frameBytes
        let range = range95(off)
        let pixels = FrameAnalyzer.w * FrameAnalyzer.h
        estimateMotion(off)
        if prev.isEmpty {
            d.append(0); cov.append(0)
            var fr = 0, fg = 0, fbl = 0, k = off
            while k < off + fb { fr += Int(buf[k]); fg += Int(buf[k + 1]); fbl += Int(buf[k + 2]); k += 3 }
            meanRGB += [UInt8(fr / pixels), UInt8(fg / pixels), UInt8(fbl / pixels)]
            prev = Array(buf[off..<off + fb])
            prevRange = range
            return
        }
        // Dark footage: all values are small, so a hard cut changes them only a little. Measure relative to how
        // bright the frames really are (frames with bright parts >= 200 are measured exactly as before).
        let amp = min(8.0, max(1.0, 200.0 / Double(max(prevRange, range, 1))))
        let thr = max(5, Int(40.0 / amp))
        var sum = 0, hit = 0, sr = 0, sg = 0, sbl = 0
        buf.withUnsafeBufferPointer { b in
            prev.withUnsafeBufferPointer { p in
                var i = 0
                while i < fb {
                    let dr = abs(Int(b[off + i]) - Int(p[i]))
                    let dg = abs(Int(b[off + i + 1]) - Int(p[i + 1]))
                    let db = abs(Int(b[off + i + 2]) - Int(p[i + 2]))
                    sum += dr + dg + db
                    if max(dr, max(dg, db)) > thr { hit += 1 }
                    sr += Int(b[off + i]); sg += Int(b[off + i + 1]); sbl += Int(b[off + i + 2])
                    i += 3
                }
            }
        }
        d.append(Float(min(1.0, Double(sum) * amp / Double(fb * 255))))
        cov.append(Float(hit) / Float(pixels))
        meanRGB += [UInt8(sr / pixels), UInt8(sg / pixels), UInt8(sbl / pixels)]
        prev = Array(buf[off..<off + fb])
        prevRange = range
    }

    /// Does the picture move in the four corners? For each corner patch: |change from the previous frame| / |gradient|, which is
    /// about a distance in pixels (of the 96-pixel-wide picture). Stored as 4 bytes per frame, in 1/100 pixel (max 254);
    /// 255 = the corner has no detail in this frame, so it tells nothing. A locked-off camera leaves all corners still.
    private func estimateMotion(_ off: Int) {
        let w = FrameAnalyzer.w, h = FrameAnalyzer.h, n = w * h
        // luminance, then a 3 × 3 blur (wider capture range for small motions)
        buf.withUnsafeBufferPointer { b in
            var o = off
            for i in 0..<n { lumaRaw[i] = 0.299 * Float(b[o]) + 0.587 * Float(b[o + 1]) + 0.114 * Float(b[o + 2]); o += 3 }
        }
        for y in 0..<h {
            let row = y * w
            for x in 0..<w { lumaTmp[row + x] = lumaRaw[row + max(x - 1, 0)] + lumaRaw[row + x] + lumaRaw[row + min(x + 1, w - 1)] }
        }
        for y in 0..<h {
            let up = max(y - 1, 0) * w, mid = y * w, down = min(y + 1, h - 1) * w
            for x in 0..<w { blurCur[mid + x] = (lumaTmp[up + x] + lumaTmp[mid + x] + lumaTmp[down + x]) / 9 }
        }
        defer { swap(&blurPrev, &blurCur); havePrevBlur = true }
        guard havePrevBlur else { motionBytes += [255, 255, 255, 255]; return }
        for (x0, y0) in FrameAnalyzer.corners {
            var g: Float = 0, d: Float = 0
            for yy in y0..<(y0 + FrameAnalyzer.cornerH) {
                for xx in x0..<(x0 + FrameAnalyzer.cornerW) {
                    let i = yy * w + xx
                    g += (abs(blurCur[i + 1] - blurCur[i - 1]) + abs(blurCur[i + w] - blurCur[i - w])) * 0.5
                    d += abs(blurCur[i] - blurPrev[i])
                }
            }
            if g / Float(FrameAnalyzer.cornerW * FrameAnalyzer.cornerH) < 2.0 { motionBytes.append(255) }
            else { motionBytes.append(UInt8(min(254, (d / max(g, 1e-6) * 100).rounded()))) }
        }
    }

    /// `final == false`: a snapshot while the analysis is still running. The last frames are left out, because
    /// their neighbours (needed for the spike) have not been decoded yet.
    func result(fps: Double, minScore: Float, final: Bool = true) -> (candidates: [Candidate], report: AnalysisReport) {
        lock.lock(); defer { lock.unlock() }
        let total = d.count
        let haveTimes = !times.isEmpty
        let n = final ? total : max(0, (haveTimes ? min(total, times.count) : total) - 3)
        let nominal = 1.0 / max(fps, 1)
        // The real timestamps are used when ffmpeg reported (almost) one per decoded frame.
        let exact = haveTimes && (final ? (abs(times.count - total) <= 2 && times.allSatisfy { $0.isFinite })
                                        : times.prefix(n).allSatisfy { $0.isFinite })
        func t(_ i: Int) -> Double { exact ? times[min(i, times.count - 1)] : Double(i) * nominal }

        var report = AnalysisReport()
        report.frames = n; report.exactTimestamps = exact
        report.typicalFrame = nominal
        report.firstTime = n > 0 ? t(0) : 0
        report.lastTime = n > 0 ? t(n - 1) : 0
        if final && n > 2 {
            let gaps = (1..<n).map { t($0) - t($0 - 1) }.sorted()
            report.typicalFrame = max(gaps[gaps.count / 2], 0.001)
            for i in 1..<n {
                let g = t(i) - t(i - 1)
                if (g <= 0 || g > report.typicalFrame * 1.8) && report.jumps.count < 500 {
                    report.jumps.append(TimeJump(time: t(i - 1), gap: g))
                }
            }
        }
        let colorFrames = min(n, meanRGB.count / 3)
        report.colorTimes = (0..<colorFrames).map { Float(t($0)) }
        report.colorRGB = Data(meanRGB.prefix(colorFrames * 3))
        report.motion = Data(motionBytes.prefix(colorFrames * 4))
        var out = [Candidate(id: 0, time: 0, score: 1, prevTime: 0)]
        guard n > 1 else { return (out, report) }
        for i in 1..<n where d[i] >= minScore {
            var nmax: Float = 0.005
            for j in [i - 2, i - 1, i + 1, i + 2] where j >= 1 && j < total { nmax = max(nmax, d[j]) }
            out.append(Candidate(id: out.count, time: t(i), score: Double(d[i]), coverage: Double(cov[i]),
                                 spike: Double(min(d[i] / nmax, 99)), prevTime: t(i - 1)))
        }
        return (out, report)
    }
}

/// Limits how often progress and snapshots are reported.
final class Throttle: @unchecked Sendable {
    private var last = 0.0
    private var lastSnapshot = Date().timeIntervalSinceReferenceDate
    func due(_ interval: Double) -> Bool {
        let now = Date().timeIntervalSinceReferenceDate
        if now - last >= interval { last = now; return true }
        return false
    }
    func dueSnapshot(_ interval: Double) -> Bool {
        let now = Date().timeIntervalSinceReferenceDate
        if now - lastSnapshot >= interval { lastSnapshot = now; return true }
        return false
    }
}

/// Analyzes the whole film once and returns all candidates (from minScore) with their features.
/// Selection then happens live via `selectCuts`.
public func analyzeCandidates(tools: Tools, input: URL, info: VideoInfo, minScore: Double = 0.02,
                              hardware: Bool = true,
                              progress: @escaping @Sendable (Double) -> Void,
                              partial: (@Sendable ([Candidate], AnalysisReport) -> Void)? = nil) async throws
    -> (candidates: [Candidate], report: AnalysisReport) {
    let total = max(info.duration * info.fps, 1)

    // Ways to run the analysis, fastest first. A way is only given up when it fails; ffmpeg versions differ in the
    // options they know, and hardware decoding is not possible for every file.
    struct Config { let hw: Bool; let mode: [String]; let showinfo: String }
    let fpsMode = ["-fps_mode", "passthrough"], vsync = ["-vsync", "0"]
    var configs: [Config] = []
    if hardware { configs.append(Config(hw: true, mode: fpsMode, showinfo: "showinfo=checksum=0")) }
    configs += [Config(hw: false, mode: fpsMode, showinfo: "showinfo=checksum=0"),
                Config(hw: false, mode: vsync, showinfo: "showinfo=checksum=0"),
                Config(hw: false, mode: fpsMode, showinfo: "showinfo"),
                Config(hw: false, mode: vsync, showinfo: "showinfo")]

    var lastError = ""
    for cfg in configs {
        let analyzer = FrameAnalyzer()
        let throttle = Throttle()
        // Every decoded frame is analysed exactly once (no frame-rate conversion). showinfo reports its real time;
        // its checksums are switched off because they cost a lot of time on every frame.
        var matrix = ""
        if let m = matrixName(info.colorSpace) { matrix = ":in_color_matrix=\(m)" }
        else if info.width >= 1280 { matrix = ":in_color_matrix=bt709" }          // untagged HD is Rec.709
        let vf = "\(cfg.showinfo),scale=\(FrameAnalyzer.w):\(FrameAnalyzer.h):flags=area\(matrix),format=rgb24"
        var args = ["-hide_banner", "-loglevel", "info", "-nostats", "-nostdin"]
        if cfg.hw { args += ["-hwaccel", "videotoolbox"] }
        args += ["-i", input.path, "-map", "0:v:0", "-an", "-sn", "-dn"] + cfg.mode
        args += ["-vf", vf, "-f", "rawvideo", "-pix_fmt", "rgb24", "pipe:1"]
        let r = await runProcess(tools.ffmpeg, args,
            onStdoutData: { chunk in
                analyzer.feed(chunk)
                if throttle.due(0.3) { progress(min(1, Double(analyzer.frameCount) / total)) }
                if let partial = partial, throttle.dueSnapshot(2.0) {
                    let snap = analyzer.result(fps: info.fps, minScore: Float(minScore), final: false)
                    partial(snap.candidates, snap.report)
                }
            },
            onStderrLine: { analyzer.noteLine($0) })
        try Task.checkCancellation()
        if r.status == 0 {
            let res = analyzer.result(fps: info.fps, minScore: Float(minScore))
            return (res.candidates, res.report)
        }
        lastError = analyzer.errorText
        let optionProblem = ["Unrecognized option", "Option not found", "Error applying option", "checksum"]
            .contains { lastError.contains($0) }
        if !(cfg.hw || optionProblem) { break }      // a real error (e.g. unreadable file): do not repeat it
    }
    throw EngineError("Analysis failed:\n\(lastError.suffix(500))")
}

// MARK: - Choosing the decoder

public struct DecoderChoice {
    public let hardware: Bool
    public let softwareFPS: Double       // measured speed, frames per second (0 = could not be measured)
    public let hardwareFPS: Double?      // nil = hardware decoding failed or was not tried
}

/// Hardware decoding is not always faster (it runs in one thread and every frame has to be copied back), so the
/// first few hundred frames are decoded both ways and the faster way is used for the analysis.
public func chooseDecoder(tools: Tools, input: URL, allowHardware: Bool) async -> DecoderChoice {
    let frames = 480
    func timeRun(_ hw: Bool) async -> Double? {
        var args = ["-hide_banner", "-loglevel", "error", "-nostdin"]
        if hw { args += ["-hwaccel", "videotoolbox"] }
        args += ["-i", input.path, "-map", "0:v:0", "-an", "-sn", "-dn", "-frames:v", String(frames), "-f", "null", "-"]
        let start = Date()
        let r = await runProcess(tools.ffmpeg, args)
        guard r.status == 0 else { return nil }
        return max(Date().timeIntervalSince(start), 0.001)
    }
    // software first and last: the first run also pays for reading the file from disk
    guard let sw1 = await timeRun(false) else { return DecoderChoice(hardware: false, softwareFPS: 0, hardwareFPS: nil) }
    guard allowHardware, let hw = await timeRun(true) else {
        return DecoderChoice(hardware: false, softwareFPS: Double(frames) / sw1, hardwareFPS: nil)
    }
    let sw = min(sw1, await timeRun(false) ?? sw1)
    return DecoderChoice(hardware: hw * 1.2 < sw, softwareFPS: Double(frames) / sw, hardwareFPS: Double(frames) / hw)
}

// MARK: - Saved analyses (opening the same film again is instant)

public enum AnalysisCache {
    static let version = "analysis-v9"
    struct Payload: Codable { var version: String; var candidates: [Candidate]; var report: AnalysisReport }

    private static func fileURL(for url: URL) -> URL? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? NSNumber, let date = attrs[.modificationDate] as? Date,
              let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        let key = "\(version)|\(url.path)|\(size.int64Value)|\(Int(date.timeIntervalSince1970))"
        var h: UInt64 = 14695981039346656037                      // FNV-1a, stable between runs
        for b in key.utf8 { h = (h ^ UInt64(b)) &* 1099511628211 }
        let dir = base.appendingPathComponent("CineBlink", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent(String(format: "analysis-%016llx.json", h))
    }

    public static func load(for url: URL) -> (candidates: [Candidate], report: AnalysisReport)? {
        guard let f = fileURL(for: url), let data = try? Data(contentsOf: f),
              let p = try? JSONDecoder().decode(Payload.self, from: data), p.version == version else { return nil }
        return (p.candidates, p.report)
    }

    public static func save(_ candidates: [Candidate], report: AnalysisReport, for url: URL) {
        guard let f = fileURL(for: url),
              let data = try? JSONEncoder().encode(Payload(version: version, candidates: candidates, report: report)) else { return }
        try? data.write(to: f, options: .atomic)
    }

    public static func remove(for url: URL) {
        if let f = fileURL(for: url) { try? FileManager.default.removeItem(at: f) }
    }
}

// MARK: - Frames

public func frameTime(_ c: Candidate, offsetFrames: Int, fps: Double) -> Double {
    c.isFirst ? 0 : (c.isManual ? c.time : c.time + Double(offsetFrames) / max(fps, 1))
}

/// Seek target for a frame whose nominal slot time is `t`. Aims half a frame early so that small
/// differences between the analysis time grid and the file's real timestamps (e.g. 24.000384 fps
/// reported as 24) can never select the neighbouring frame.
func seekTime(_ t: Double, fps: Double) -> Double {
    max(0, t - 0.5 / max(fps, 1))
}

/// Last frame of the previous shot (to judge a cut).
public func beforeTime(_ c: Candidate, fps: Double) -> Double {
    c.isFirst ? 0 : c.prevTime
}

func matrixName(_ cs: String) -> String? {
    switch cs {
    case "bt709": return "bt709"
    case "bt2020nc", "bt2020c": return "bt2020"
    case "smpte170m", "bt470bg": return "smpte170m"
    default: return nil
    }
}

/// YUV→RGB using the declared matrix; no tone mapping. `width == nil` = original size.
/// Burns the subtitles in (empty without subtitles). After a fast seek the pictures start at time 0, so the clock is set to
/// the film's time first and back afterwards; the subtitles are drawn at the film's own resolution, before any scaling.
func subtitleFilter(_ info: VideoInfo, time: Double) -> String? {
    guard let file = info.subtitleFile else { return nil }
    let at = seekTime(time, fps: info.fps)
    // plain subtitle files (SRT, WebVTT) get a thinner outline and a soft shadow: the default outline is thick, above all on a big screen
    let plain = ["srt", "vtt"].contains((file as NSString).pathExtension.lowercased())
    let style = plain ? ":force_style='Outline=0.4,Shadow=0.4'" : ""
    return "setpts=PTS+\(String(format: "%.6f", at))/TB,subtitles=filename='\(file)'\(style),setpts=PTS-STARTPTS"
}

func subtitleChain(_ info: VideoInfo, time: Double) -> String {
    subtitleFilter(info, time: time).map { $0 + "," } ?? ""
}

func scaleFilter(_ info: VideoInfo, time: Double, width: Int?) -> String {
    var f = subtitleChain(info, time: time) + "scale=" + (width.map { "\($0):-2" } ?? "iw:ih")
    f += ":in_range=auto:out_range=full"
    if let m = matrixName(info.colorSpace) { f += ":in_color_matrix=\(m)" }
    return f
}

/// Exports one image at original size. Returns an error message if something went wrong.
public func exportFrame(tools: Tools, input: URL, info: VideoInfo, time: Double,
                        format: ImageFormat, to out: URL) async -> String? {
    var args = ["-hide_banner", "-loglevel", "error", "-nostdin", "-y",
                "-ss", String(format: "%.6f", seekTime(time, fps: info.fps)), "-i", input.path,
                "-frames:v", "1", "-an", "-sn", "-vf", scaleFilter(info, time: time, width: nil) + (format == .jpg ? ",format=rgb24" : "")]
    switch format {
    case .png: args += ["-pix_fmt", info.bitDepth > 8 ? "rgb48be" : "rgb24", "-compression_level", "3"]
    case .jpg: args += ["-pix_fmt", "yuvj444p", "-q:v", "1"]
    }
    args.append(out.path)
    let r = await runProcess(tools.ffmpeg, args)
    if Task.isCancelled { return "Cancelled" }
    if r.status != 0 || !FileManager.default.fileExists(atPath: out.path) { return String(r.stderr.suffix(300)) }
    return nil
}

/// Downscaled preview (JPEG). `boost` brightens flat HDR/log images for display only.
public func makePreview(tools: Tools, input: URL, info: VideoInfo, time: Double,
                        width: Int, boost: Bool, to out: URL) async -> Bool {
    // First to RGB (with the file's own colour matrix), then to the JPEG's YCbCr: swscale does not convert one YUV matrix
    // into another, so going straight from the film's YUV (BT.709) to JPEG (BT.601) shifted the colours of the stills.
    var vf = scaleFilter(info, time: time, width: width) + ",format=rgb24"
    if boost { vf += ",format=yuv420p,eq=contrast=1.5:brightness=-0.04:saturation=1.4" }
    let args = ["-hide_banner", "-loglevel", "error", "-nostdin", "-y",
                "-ss", String(format: "%.6f", seekTime(time, fps: info.fps)), "-i", input.path,
                "-frames:v", "1", "-an", "-sn", "-vf", vf, "-pix_fmt", "yuvj420p", "-q:v", "3", out.path]
    let r = await runProcess(tools.ffmpeg, args)
    return r.status == 0 && FileManager.default.fileExists(atPath: out.path)
}

// MARK: - Playback

/// ffmpeg arguments that stream raw RGBA frames starting at `start`.
/// Frame size is fixed (`width` × returned height), so the reader can cut the stream into frames.
/// `step` > 1 keeps only every step-th frame (fast playback), `duration` limits how much film is decoded.
public func playbackCommand(input: URL, info: VideoInfo, start: Double, width: Int, boost: Bool,
                            realtime: Bool = true, step: Int = 1, duration: Double? = nil,
                            passthrough: Bool = false) -> (args: [String], width: Int, height: Int) {
    let h = max(2, Int((Double(width) * Double(max(info.height, 1)) / Double(max(info.width, 1)) / 2).rounded()) * 2)
    var vf = ""         // the subtitles come last, drawn at the size of the picture shown (crisp, not scaled down afterwards)
    vf += step > 1 ? "select='not(mod(n,\(step)))'," : ""
    vf += "scale=\(width):\(h):flags=bicubic+accurate_rnd+full_chroma_int:in_range=auto:out_range=full"
    if let m = matrixName(info.colorSpace) { vf += ":in_color_matrix=\(m)" }
    if boost { vf += ",format=yuv420p,eq=contrast=1.5:brightness=-0.04:saturation=1.4" }
    vf += ",format=rgba"
    if let subs = subtitleFilter(info, time: start) { vf += "," + subs }
    var args = ["-hide_banner", "-loglevel", "error", "-nostdin"]
    if realtime { args.append("-re") }
    args += ["-ss", String(format: "%.3f", seekTime(start, fps: info.fps)), "-i", input.path,
             "-map", "0:v:0", "-an", "-sn", "-dn"]
    if let d = duration { args += ["-t", String(format: "%.3f", d)] }
    if passthrough { args += ["-fps_mode", "passthrough"] }       // no frame duplication when frames were dropped on purpose
    args += ["-vf", vf, "-f", "rawvideo", "-pix_fmt", "rgba", "pipe:1"]
    return (args, width, h)
}

/// Cuts a raw RGBA byte stream into frames and hands each one over as an image.
public final class FrameSink: @unchecked Sendable {
    private let lock = NSLock()
    private var buf = Data()
    private var count = 0
    private let w: Int, h: Int
    private let onFrame: (CGImage, Int) -> Void
    /// Frames for which this returns false are counted but not turned into images (fast playback skips most frames).
    public var shouldDeliver: ((Int) -> Bool)?
    public init(width: Int, height: Int, onFrame: @escaping (CGImage, Int) -> Void) {
        w = width; h = height; self.onFrame = onFrame
    }
    public func feed(_ chunk: Data) {
        lock.lock()
        buf.append(chunk)
        let fb = w * h * 4
        var frames: [(Data, Int)] = []
        while buf.count >= fb {
            frames.append((buf.prefix(fb), count)); count += 1
            buf.removeFirst(fb)
        }
        lock.unlock()
        for (d, n) in frames {
            if let keep = shouldDeliver, !keep(n) { continue }
            if let img = makeImage(d) { onFrame(img, n) }
        }
    }
    private func makeImage(_ data: Data) -> CGImage? {
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),   // the same colour space as the stills (JPEG), so playing does not shift the colours
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

/// The audio of the film from `from` for `duration` seconds as raw stereo 48 kHz 32-bit float (little endian), or nil on failure.
public func decodeAudio(tools: Tools, input: URL, from: Double, duration: Double) async -> Data? {
    let r = await runProcess(tools.ffmpeg, ["-hide_banner", "-loglevel", "error", "-nostdin",
                                            "-ss", String(format: "%.3f", max(0, from)), "-i", input.path,
                                            "-t", String(format: "%.3f", duration), "-vn", "-sn", "-dn",
                                            "-ac", "2", "-ar", "48000", "-f", "f32le", "pipe:1"])
    return r.status == 0 ? r.stdout : nil
}

/// Streams the sound of the film as mono 32-bit float samples (little endian) at `rate` Hz, in pieces as ffmpeg delivers them.
/// Returns false if ffmpeg failed (no sound track, unreadable file).
public func streamAudioMono(tools: Tools, input: URL, rate: Int, onData: @escaping @Sendable (Data) -> Void) async -> Bool {
    let r = await runProcess(tools.ffmpeg, ["-hide_banner", "-loglevel", "error", "-nostdin", "-i", input.path,
                                            "-vn", "-sn", "-dn", "-ac", "1", "-ar", String(rate), "-f", "f32le", "pipe:1"],
                             onStdoutData: onData)
    return r.status == 0
}

/// Runs a process whose output is not needed (e.g. ffplay for sound). Cancel the task to stop it.
public func runDetached(_ exe: String, _ args: [String]) async {
    _ = await runProcess(exe, args)
}

/// Remembers when the first frame of a playback arrived, so the frame rate is kept from there on.
private final class PlaybackClock: @unchecked Sendable {
    private let lock = NSLock()
    private var t0: Double?
    func start() -> Double {
        lock.lock(); defer { lock.unlock() }
        if let t = t0 { return t }
        let now = Date().timeIntervalSinceReferenceDate
        t0 = now
        return now
    }
}

/// Plays forward from `start`. `speed` 1 is real time; 2, 4, 8 show every 2nd, 4th, 8th frame at the film's frame rate.
/// `onFrame` gets the image and the index of the frame (counted from `start`).
public func streamFrames(tools: Tools, input: URL, info: VideoInfo, start: Double, width: Int, boost: Bool,
                         speed: Int = 1, onFrame: @escaping (CGImage, Int) -> Void) async {
    let step = max(1, speed)
    let fps = max(info.fps, 1)
    // No -re: the pace is kept here. Waiting while the pipe is full holds ffmpeg back, so nothing piles up in memory.
    let cmd = playbackCommand(input: input, info: info, start: start, width: width, boost: boost, realtime: false)
    let clock = PlaybackClock()
    let sink = FrameSink(width: cmd.width, height: cmd.height, onFrame: { img, n in
        let due = clock.start() + Double(n) / (fps * Double(step))
        let wait = due - Date().timeIntervalSinceReferenceDate
        if wait > 0 { Thread.sleep(forTimeInterval: wait) } else if wait < -0.3 { return }     // far behind: drop the frame
        onFrame(img, n)
    })
    sink.shouldDeliver = { $0 % step == 0 }
    _ = await runProcess(tools.ffmpeg, cmd.args, onStdoutData: { sink.feed($0) })
}

private final class FrameBox: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [CGImage] = []
    func add(_ i: CGImage) { lock.lock(); items.append(i); lock.unlock() }
    var all: [CGImage] { lock.lock(); defer { lock.unlock() }; return items }
}

// MARK: - Subtitles

public struct SubtitleTrack: Identifiable {
    public let id: Int              // number among the subtitle streams of the file (ffmpeg's 0:s:N)
    public let codec: String
    public let title: String
    public var label: String { "Track \(id + 1): \(title)" }
}

/// The text subtitle tracks inside a film file (picture-based ones, such as DVD or Blu-ray subtitles, cannot be burned in this way).
public func probeSubtitleTracks(tools: Tools, input: URL) async -> [SubtitleTrack] {
    let r = await runProcess(tools.ffprobe, ["-v", "error", "-select_streams", "s", "-show_entries",
                                             "stream=codec_name:stream_tags=language,title", "-of", "json", input.path])
    guard let j = try? JSONSerialization.jsonObject(with: r.stdout) as? [String: Any],
          let streams = j["streams"] as? [[String: Any]] else { return [] }
    let text = ["subrip", "srt", "ass", "ssa", "mov_text", "webvtt", "text"]
    var out: [SubtitleTrack] = []
    for (i, s) in streams.enumerated() {
        let codec = s["codec_name"] as? String ?? ""
        guard text.contains(codec) else { continue }
        let tags = s["tags"] as? [String: Any] ?? [:]
        let lang = (tags["language"] as? String).map { $0.uppercased() }
        let title = tags["title"] as? String
        out.append(SubtitleTrack(id: i, codec: codec, title: [lang, title].compactMap { $0 }.joined(separator: " · ").isEmpty
                                 ? codec : [lang, title].compactMap { $0 }.joined(separator: " · ")))
    }
    return out
}

/// Writes one subtitle track of the film to a file (.ass keeps its styles, the others become .srt).
public func extractSubtitleTrack(tools: Tools, input: URL, track: SubtitleTrack, into dir: URL) async -> URL? {
    let ext = (track.codec == "ass" || track.codec == "ssa") ? "ass" : "srt"
    let out = dir.appendingPathComponent("subs-\(track.id).\(ext)")
    let r = await runProcess(tools.ffmpeg, ["-hide_banner", "-loglevel", "error", "-nostdin", "-y", "-i", input.path,
                                            "-map", "0:s:\(track.id)", out.path])
    return r.status == 0 && FileManager.default.fileExists(atPath: out.path) ? out : nil
}

/// Tries to burn the subtitle file into a tiny test picture. Returns nil if it works, otherwise ffmpeg's own error message
/// (no libass in this build, a file that cannot be read, ...).
public func testSubtitleBurn(tools: Tools, file: URL) async -> String? {
    let r = await runProcess(tools.ffmpeg, ["-hide_banner", "-loglevel", "error", "-nostdin", "-f", "lavfi",
                                            "-i", "color=c=black:s=128x72:d=1", "-vf", "subtitles=filename='\(file.path)'",
                                            "-frames:v", "1", "-f", "null", "-"])
    if r.status == 0 { return nil }
    let text = r.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
    return text.isEmpty ? "ffmpeg could not draw the subtitles." : String(text.suffix(300))
}

/// One frame at `time`, made by exactly the same ffmpeg filter chain and the same conversion to an image as the playback
/// frames, so a paused picture and a playing picture always have the same colours.
public func stillFrame(tools: Tools, input: URL, info: VideoInfo, time: Double, width: Int, boost: Bool) async -> CGImage? {
    var cmd = playbackCommand(input: input, info: info, start: time, width: width, boost: boost, realtime: false)
    if let at = cmd.args.firstIndex(of: "-vf") { cmd.args.insert(contentsOf: ["-frames:v", "1"], at: at) }
    let box = FrameBox()
    let sink = FrameSink(width: cmd.width, height: cmd.height, onFrame: { img, _ in box.add(img) })
    _ = await runProcess(tools.ffmpeg, cmd.args, onStdoutData: { sink.feed($0) })
    return box.all.first
}

/// Decodes the film from `a` for `duration` seconds into memory (keeping every `step`-th frame).
private func decodeChunk(tools: Tools, input: URL, info: VideoInfo, from a: Double, duration: Double,
                         width: Int, boost: Bool, step: Int) async -> [CGImage] {
    for mode in [true, false] {                         // fps_mode (ffmpeg 5.1+), then the older -vsync 0
        let box = FrameBox()
        var cmd = playbackCommand(input: input, info: info, start: a, width: width, boost: boost,
                                  realtime: false, step: step, duration: duration, passthrough: false)
        if let at = cmd.args.firstIndex(of: "-vf") { cmd.args.insert(contentsOf: mode ? ["-fps_mode", "passthrough"] : ["-vsync", "0"], at: at) }
        let sink = FrameSink(width: cmd.width, height: cmd.height, onFrame: { img, _ in box.add(img) })
        let r = await runProcess(tools.ffmpeg, cmd.args, onStdoutData: { sink.feed($0) })
        if r.status == 0 || Task.isCancelled { return box.all }
    }
    return []
}

/// Plays backwards from `start`: a video cannot be decoded backwards, so the film is decoded in short pieces before the
/// playhead, which are shown in reverse order while the next piece is prepared. At speed 2, 4, 8 a piece is 2, 4, 8 times
/// longer and only every 2nd, 4th, 8th frame is kept, so a piece always holds about 36 frames.
/// `onFrame` gets the image and its time in the film.
public func streamFramesReverse(tools: Tools, input: URL, info: VideoInfo, start: Double, width: Int, boost: Bool,
                                speed: Int = 1, onFrame: @escaping (CGImage, Double) -> Void) async {
    let fps = max(info.fps, 1)
    let step = max(1, speed)
    let span = 1.5 * Double(step)
    var cursor = start
    guard cursor > 0 else { return }

    func prepare(before end: Double) -> Task<[CGImage], Never> {
        let a = max(0, end - span)
        return Task { await decodeChunk(tools: tools, input: input, info: info, from: a, duration: end - a,
                                        width: width, boost: boost, step: step) }
    }
    var pending = prepare(before: cursor)
    defer { pending.cancel() }
    var shown = 0
    var t0: Double?

    while cursor > 0 && !Task.isCancelled {
        let a = max(0, cursor - span)
        let frames = await pending.value
        if a > 0 { pending = prepare(before: a) }            // the next piece is decoded while this one is shown
        for i in Swift.stride(from: frames.count - 1, through: 0, by: -1) {
            if Task.isCancelled { return }
            let now = Date().timeIntervalSinceReferenceDate
            if t0 == nil { t0 = now }
            let due = (t0 ?? now) + Double(shown) / fps      // one frame per frame period, whatever the speed
            if due > now { try? await Task.sleep(nanoseconds: UInt64((due - now) * 1_000_000_000)) }
            onFrame(frames[i], a + Double(i * step) / fps)
            shown += 1
        }
        cursor = a
    }
}

// MARK: - Zeitformate

public func frameTimecode(_ t: Double, fps: Double) -> String {
    let base = max(Int(fps.rounded()), 1)
    let total = max(0, Int((t * fps).rounded()))
    let secs = total / base, ff = total % base
    return String(format: "%02d-%02d-%02d-%02d", secs / 3600, (secs / 60) % 60, secs % 60, ff)
}

/// File name: <film name>_<HH-MM-SS-FF>.<ext>
public func exportFileName(film: String, time: Double, fps: Double, format: ImageFormat) -> String {
    let safe = film.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
    return "\(safe)_\(frameTimecode(time, fps: fps)).\(format.rawValue)"
}

// MARK: - Palette

/// Small pixel samples of the film (about one picture every 5 s, a few hundred pixels each), in the perceptual Oklab colour space.
public struct PaletteSamples {
    public var step: Double              // seconds between two pictures
    public var lab: [SIMD3<Float>]       // L (0...1), a, b of every sample pixel
    public var frame: [Int32]            // which picture every pixel comes from (time = frame * step)
}

/// One colour of the palette and how much of the film it stands for.
public struct PaletteColor {
    public var color: RGB8
    public var share: Double             // share of the pixels of its group
}

/// The palette of the film, as on the well-known film palette pictures: a general spectrum, and the light, medium and dark colours.
public struct FilmPalette {
    public var general: [PaletteColor]   // about 20 colours
    public var light: [PaletteColor]     // 7 colours from the brightest third of the pixels
    public var medium: [PaletteColor]
    public var dark: [PaletteColor]
}

private func oklab(_ r: Float, _ g: Float, _ b: Float) -> SIMD3<Float> {
    func lin(_ c: Float) -> Float { c <= 0.04045 ? c / 12.92 : powf((c + 0.055) / 1.055, 2.4) }
    let R = lin(r), G = lin(g), B = lin(b)
    let l = cbrtf(0.4122214708 * R + 0.5363325363 * G + 0.0514459929 * B)
    let m = cbrtf(0.2119034982 * R + 0.6806995451 * G + 0.1073969566 * B)
    let s = cbrtf(0.0883024619 * R + 0.2817188376 * G + 0.6299787005 * B)
    return SIMD3(0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
                 1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
                 0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s)
}

private func fromOklab(_ c: SIMD3<Double>) -> RGB8 {
    let l = c.x + 0.3963377774 * c.y + 0.2158037573 * c.z
    let m = c.x - 0.1055613458 * c.y - 0.0638541728 * c.z
    let s = c.x - 0.0894841775 * c.y - 1.2914855480 * c.z
    let l3 = l * l * l, m3 = m * m * m, s3 = s * s * s
    let r = 4.0767416621 * l3 - 3.3077115913 * m3 + 0.2309699292 * s3
    let g = -1.2684380046 * l3 + 2.6097574011 * m3 - 0.3413193965 * s3
    let b = -0.0041960863 * l3 - 0.7034186147 * m3 + 1.7076147010 * s3
    func enc(_ v: Double) -> UInt8 {
        let x = max(0, min(1, v))
        let e = x <= 0.0031308 ? 12.92 * x : 1.055 * pow(x, 1 / 2.4) - 0.055
        return UInt8(max(0, min(255, (e * 255).rounded())))
    }
    return RGB8(r: enc(r), g: enc(g), b: enc(b))
}

/// The "film barcode": the average colour of every picture read (one column per `step` seconds).
public func filmBarcode(_ s: PaletteSamples) -> [RGB8] {
    guard let last = s.frame.last else { return [] }
    let n = Int(last) + 1
    var sum = [SIMD3<Double>](repeating: .zero, count: n), cnt = [Int](repeating: 0, count: n)
    for (i, f) in s.frame.enumerated() {
        let k = Int(f)
        sum[k] += SIMD3<Double>(Double(s.lab[i].x), Double(s.lab[i].y), Double(s.lab[i].z)); cnt[k] += 1
    }
    return (0..<n).map { cnt[$0] > 0 ? fromOklab(sum[$0] / Double(cnt[$0])) : RGB8(r: 0, g: 0, b: 0) }
}

/// Reads small pictures of the film (only the key frames, so it is fast) and keeps a sample of their pixels.
public func readPaletteSamples(tools: Tools, input: URL, step: Double = 5) async -> PaletteSamples? {
    let w = 64, h = 36, frameBytes = w * h * 3
    let buffer = LockedData()
    let r = await runProcess(tools.ffmpeg, ["-hide_banner", "-loglevel", "error", "-nostdin", "-skip_frame", "nokey", "-i", input.path,
        "-an", "-sn", "-dn", "-vf", "fps=1/\(Int(step)),scale=\(w):\(h):flags=area", "-pix_fmt", "rgb24", "-f", "rawvideo", "pipe:1"],
        onStdoutData: { buffer.append($0) })
    let data = buffer.data
    guard r.status == 0 || data.count >= frameBytes else { return nil }
    let frames = data.count / frameBytes
    guard frames > 0 else { return nil }
    var lab: [SIMD3<Float>] = [], idx: [Int32] = []
    lab.reserveCapacity(frames * 600); idx.reserveCapacity(frames * 600)
    data.withUnsafeBytes { raw in
        let p = raw.bindMemory(to: UInt8.self)
        for f in 0..<frames {
            var i = 0
            while i < w * h {
                let o = f * frameBytes + i * 3
                lab.append(oklab(Float(p[o]) / 255, Float(p[o + 1]) / 255, Float(p[o + 2]) / 255))
                idx.append(Int32(f))
                i += 4
            }
        }
    }
    return PaletteSamples(step: step, lab: lab, frame: idx)
}

/// Pictures from some stretches of the film (one call per stretch, about `perSecond` pictures per second, 6 to 40 each), as pixel samples:
/// for the palette of the selected shot(s).
public func readRangeSamples(tools: Tools, input: URL, ranges: [(start: Double, length: Double)]) async -> PaletteSamples? {
    let w = 64, h = 36, frameBytes = w * h * 3
    var lab: [SIMD3<Float>] = [], idx: [Int32] = []
    var frameNo: Int32 = 0
    for r in ranges.prefix(20) {
        let length = max(r.length, 0.04)
        let pictures = max(4, min(40, Int((length * 2).rounded())))
        let buffer = LockedData()
        let res = await runProcess(tools.ffmpeg, ["-hide_banner", "-loglevel", "error", "-nostdin",
            "-ss", String(format: "%.3f", max(0, r.start)), "-t", String(format: "%.3f", length), "-i", input.path,
            "-an", "-sn", "-dn", "-vf", String(format: "fps=%.5f,scale=%d:%d:flags=area", Double(pictures) / length, w, h),
            "-frames:v", String(pictures), "-pix_fmt", "rgb24", "-f", "rawvideo", "pipe:1"],
            onStdoutData: { buffer.append($0) })
        let data = buffer.data
        guard res.status == 0 || data.count >= frameBytes else { continue }
        let frames = data.count / frameBytes
        data.withUnsafeBytes { raw in
            let p = raw.bindMemory(to: UInt8.self)
            for f in 0..<frames {
                var i = 0
                while i < w * h {
                    let o = f * frameBytes + i * 3
                    lab.append(oklab(Float(p[o]) / 255, Float(p[o + 1]) / 255, Float(p[o + 2]) / 255))
                    idx.append(frameNo)
                    i += 2
                }
                frameNo += 1
            }
        }
    }
    return lab.isEmpty ? nil : PaletteSamples(step: 1, lab: lab, frame: idx)
}

private final class LockedData: @unchecked Sendable {
    private let lock = NSLock()
    private var d = Data()
    func append(_ x: Data) { lock.lock(); d.append(x); lock.unlock() }
    var data: Data { lock.lock(); defer { lock.unlock() }; return d }
}

/// Groups pixels into `k` colours (k-means in Oklab). Colourful pixels count more, so the result is not just grey and brown.
/// Sorted for display: greys from dark to light first, then around the colour circle.
private func clusterColours(_ pts: [(p: SIMD3<Double>, w: Double)], k: Int) -> [PaletteColor] {
    guard !pts.isEmpty, k > 0 else { return [] }
    // bins in Oklab (L 0.05, a / b 0.02) make the start and the iterations fast
    var bins: [Int: (sum: SIMD3<Double>, w: Double)] = [:]
    for q in pts {
        let key = (Int(q.p.x * 20) << 20) | (Int((q.p.y + 0.5) * 50) << 10) | Int((q.p.z + 0.5) * 50)
        var e = bins[key] ?? (.zero, 0)
        e.sum += q.p * q.w; e.w += q.w
        bins[key] = e
    }
    let bp = bins.values.map { (p: $0.sum / $0.w, w: $0.w) }
    let kk = min(k, bp.count)
    func d2(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> Double { let d = a - b; return d.x * d.x + d.y * d.y + d.z * d.z }
    var centres: [SIMD3<Double>] = [bp.max { $0.w < $1.w }!.p]
    var nearest = bp.map { d2($0.p, centres[0]) }
    while centres.count < kk {
        var best = 0, bs = -1.0
        for (i, q) in bp.enumerated() { let sc = q.w.squareRoot() * nearest[i]; if sc > bs { bs = sc; best = i } }
        centres.append(bp[best].p)
        for (i, q) in bp.enumerated() { nearest[i] = min(nearest[i], d2(q.p, centres.last!)) }
    }
    var weights = [Double](repeating: 0, count: kk)
    for _ in 0..<30 {
        var sum = [SIMD3<Double>](repeating: .zero, count: kk)
        weights = [Double](repeating: 0, count: kk)
        for q in bp {
            var b = 0, bd = Double.infinity
            for (j, c) in centres.enumerated() { let d = d2(q.p, c); if d < bd { bd = d; b = j } }
            sum[b] += q.p * q.w; weights[b] += q.w
        }
        for j in 0..<kk where weights[j] > 0 { centres[j] = sum[j] / weights[j] }
    }
    let total = max(weights.reduce(0, +), 1)
    let used = (0..<kk).filter { weights[$0] > 0 }
    func hue(_ c: SIMD3<Double>) -> Double { atan2(c.z, c.y) }
    func chroma(_ c: SIMD3<Double>) -> Double { (c.y * c.y + c.z * c.z).squareRoot() }
    let greys = used.filter { chroma(centres[$0]) < 0.025 }.sorted { centres[$0].x < centres[$1].x }
    let coloured = used.filter { chroma(centres[$0]) >= 0.025 }.sorted { hue(centres[$0]) < hue(centres[$1]) }
    return (greys + coloured).map { PaletteColor(color: fromOklab(centres[$0]), share: weights[$0] / total) }
}

/// The palette of the film from the pixel samples: `general` colours over everything, and `perGroup` colours for the
/// lightest, middle and darkest third of the pixels (by brightness).
public func makePalette(_ s: PaletteSamples, general: Int = 20, perGroup: Int = 7) -> FilmPalette? {
    let n = s.lab.count
    guard n > 0 else { return nil }
    var all: [(p: SIMD3<Double>, w: Double)] = []
    all.reserveCapacity(n)
    for c in s.lab where c.x > 0.03 && c.x < 0.985 {                 // only pure black / white are left out
        let chroma = Double((c.y * c.y + c.z * c.z).squareRoot())
        all.append((SIMD3(Double(c.x), Double(c.y), Double(c.z)), 0.25 + min(chroma / 0.04, 5)))     // colourful pixels count more
    }
    guard all.count > 60 else { return nil }
    let sortedL = all.map { $0.p.x }.sorted()
    let t1 = sortedL[sortedL.count / 3], t2 = sortedL[sortedL.count * 2 / 3]
    return FilmPalette(general: clusterColours(all, k: general),
                       light: clusterColours(all.filter { $0.p.x >= t2 }, k: perGroup),
                       medium: clusterColours(all.filter { $0.p.x >= t1 && $0.p.x < t2 }, k: perGroup),
                       dark: clusterColours(all.filter { $0.p.x < t1 }, k: perGroup))
}
