import Foundation
import CineBlinkCore

// cineblink <input> <outdir> [--threshold 0.05] [--coverage 0.25] [--spike 4] [--min-gap 0.3] [--offset 0] [--format png|jpg]
func fail(_ msg: String) -> Never {
    FileHandle.standardError.write(Data((msg + "\n").utf8)); exit(1)
}
var params = CutParams(), offset = 0, format = ImageFormat.png
var pos: [String] = []
var it = CommandLine.arguments.dropFirst().makeIterator()
while let a = it.next() {
    switch a {
    case "--threshold": params.threshold = Double(it.next() ?? "") ?? params.threshold
    case "--coverage": params.coverage = Double(it.next() ?? "") ?? params.coverage
    case "--spike": params.spike = Double(it.next() ?? "") ?? params.spike
    case "--min-gap": params.minGap = Double(it.next() ?? "") ?? params.minGap
    case "--offset": offset = Int(it.next() ?? "") ?? offset
    case "--format": format = ImageFormat(rawValue: (it.next() ?? "png").lowercased()) ?? .png
    default: pos.append(a)
    }
}
guard pos.count == 2 else { fail("Usage: cineblink <input> <outdir> [--threshold 0.05] [--coverage 0.25] [--spike 4] [--min-gap 0.3] [--offset 0] [--format png|jpg]") }
let input = URL(fileURLWithPath: pos[0]), outDir = URL(fileURLWithPath: pos[1])

do {
    let tools = try Tools.locate()
    try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
    let info = try await probe(tools: tools, input: input)
    print("Video: \(info.summary)")
    if info.isHDROrLog { print("Note: HDR/log detected – values stay unchanged (no tone mapping).") }
    let analysis = try await analyzeCandidates(tools: tools, input: input, info: info, progress: { _ in })
    let all = analysis.candidates
    let picked = selectCuts(all, params)
    print("\(picked.count - 1) cuts found.")
    for c in picked {
        let t = frameTime(c, offsetFrames: offset, fps: info.fps)
        let name = exportFileName(film: input.deletingPathExtension().lastPathComponent, time: t, fps: info.fps, format: format)
        if let err = await exportFrame(tools: tools, input: input, info: info, time: t, format: format,
                                       to: outDir.appendingPathComponent(name)) {
            print("✗ \(name): \(err)")
        } else { print("✓ \(name)") }
    }
} catch { fail("Error: \(error.localizedDescription)") }
