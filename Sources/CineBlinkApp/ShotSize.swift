import Foundation
import ImageIO
import Vision
import CoreGraphics
import CineBlinkCore

/// Experimental: the size of a shot, estimated from the people in one picture of it (face and body found by macOS Vision, on this Mac).
/// The names and the idea follow the usual scale of shot sizes, from the extreme long shot to the extreme close-up, and the insert.
enum ShotSize: String, CaseIterable, Identifiable {
    case extremeLong = "Extreme long shot", long = "Long shot", full = "Full shot", mediumWide = "Medium wide shot"
    case cowboy = "Cowgirl shot", medium = "Medium shot", shoulder = "Shoulder shot", closeUp = "Close-up"
    case extremeCloseUp = "Extreme close-up", insert = "Insert"
    var id: String { rawValue }

    /// From what was measured. The face is measured as a share of the picture height: a face of 0.10 is a person seen from head to foot.
    static func from(_ m: ShotMeasure) -> ShotSize {
        if m.face > 0.01 {
            let f = m.face
            if f >= 0.75 { return .extremeCloseUp }
            if f >= 0.38 { return .closeUp }
            if f >= 0.27 { return .shoulder }              // head and shoulders (medium close-up)
            if f >= 0.165 { return .medium }               // up to the waist/bust
            if f >= 0.13 { return .cowboy }
            if f >= 0.105 { return .mediumWide }
            if f >= 0.05 { return .full }
            if f >= 0.02 { return .long }
            return .extremeLong
        }
        if m.body > 0.05 {                                   // a person without a face to see (from behind, in the dark)
            if m.body >= 0.95 { return .medium }
            if m.body >= 0.6 { return .full }
            if m.body >= 0.15 { return .long }
            return .extremeLong
        }
        if m.faceish >= 0.3 { return .extremeCloseUp }       // only a part of a face (eyes, mouth …)
        if m.scenery >= 0.25 { return .extremeLong }         // scenery
        return .insert                                        // nobody, nothing like scenery: an object, a detail
    }

    var detail: String {
        switch self {
        case .extremeLong: return "scenery comes first, introduces the place"
        case .long: return "the person in the setting"
        case .full: return "the person from head to feet"
        case .mediumWide: return "from head to knees"
        case .cowboy: return "from head to mid-thigh"
        case .shoulder: return "head and shoulders (medium close-up)"
        case .medium: return "from head to waist, up to the bust"
        case .closeUp: return "only the face"
        case .extremeCloseUp: return "only a part of the face"
        case .insert: return "a close-up of an object"
        }
    }
}

/// What was measured in the picture of a shot.
struct ShotMeasure: Codable {
    var face: Float = 0        // height of the biggest face, as a share of the picture height (0 = none found)
    var body: Float = 0        // height of the biggest person found (0 = none)
    var scenery: Float = 0     // how much the picture looks like scenery (sky, field, sea …), only asked when nobody is there
    var faceish: Float = 0     // how much it looks like a part of a face (eyes, mouth …), only asked when nobody is there
    var faceCount: Int = 0     // faces found in the picture
    var peopleCount: Int = 0   // whole people found in the picture
    /// The number of people in the picture: the larger of the two counts (a face can be found without a body, and the other way round).
    var people: Int { max(faceCount, peopleCount) }
}

/// The measured figure heights are kept per film (path, size, date), keyed by the start time of the shot.
enum ShotSizeCache {
    private static func file(for url: URL) -> URL? {
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        let mod = (attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        var h: UInt64 = 1469598103934665603
        for b in "\(url.path)|\(size)|\(Int(mod))|size-v3".utf8 { h = (h ^ UInt64(b)) &* 1099511628211 }
        let dir = base.appendingPathComponent("CineBlink", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent(String(format: "sizes-%016llx.json", h))
    }
    static func load(for url: URL) -> [String: ShotMeasure] {
        guard let f = file(for: url), let d = try? Data(contentsOf: f) else { return [:] }
        return (try? JSONDecoder().decode([String: ShotMeasure].self, from: d)) ?? [:]
    }
    static func save(_ v: [String: ShotMeasure], for url: URL) {
        guard let f = file(for: url), let d = try? JSONEncoder().encode(v) else { return }
        try? d.write(to: f, options: .atomic)
    }
}

/// Looks for faces and people in a picture; when nobody is there, it asks what the picture looks like.
func measureShot(imageAt url: URL) -> ShotMeasure {
    var m = ShotMeasure()
    guard let src = CGImageSourceCreateWithURL(url as CFURL, nil), let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return m }
    let faces = VNDetectFaceRectanglesRequest()
    let people = VNDetectHumanRectanglesRequest()
    people.upperBodyOnly = false
    let handler = VNImageRequestHandler(cgImage: img, options: [:])
    try? handler.perform([faces, people])
    m.face = (faces.results ?? []).map { Float($0.boundingBox.height) }.max() ?? 0
    m.faceCount = (faces.results ?? []).filter { $0.boundingBox.height >= 0.02 }.count
    m.peopleCount = (people.results ?? []).filter { $0.boundingBox.height >= 0.05 }.count
    m.body = (people.results ?? []).map { Float($0.boundingBox.height) }.max() ?? 0
    if m.face <= 0.01 && m.body <= 0.05 {
        let classify = VNClassifyImageRequest()
        try? handler.perform([classify])
        let found = (classify.results ?? []).filter { $0.confidence > 0.05 }
        func score(_ words: [String]) -> Float {
            found.filter { o in words.contains { o.identifier.lowercased().contains($0) } }.map { $0.confidence }.max() ?? 0
        }
        m.scenery = score(["landscape", "sky", "mountain", "field", "forest", "sea", "ocean", "beach", "snow", "desert", "cloud", "hill", "valley", "meadow", "lake", "river", "road", "tree", "outdoor", "city", "skyline", "horizon", "sunset", "plain"])
        m.faceish = score(["face", "eye", "lip", "mouth", "skin", "portrait", "nose"])
    }
    return m
}

/// The key of a shot in the size cache: its start time.
func shotSizeKey(_ t: Double) -> String { String(format: "%.2f", t) }
