import SwiftUI
import AppKit
import UniformTypeIdentifiers
import CineBlinkCore

private let musicColour = Color(red: 0.93, green: 0.42, blue: 0.22)
private let quietColour = Color(white: 0.40)

struct MusicView: View {
    @EnvironmentObject var model: MusicModel
    @State private var zoom = 1.0
    @State private var picked: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            if model.track != nil {
                controls
                GeometryReader { g in
                    ScrollView(.horizontal, showsIndicators: true) {
                        MusicTimeline(model: model, picked: $picked, width: max(300, g.size.width - 4) * zoom)
                            .frame(width: max(300, g.size.width - 4) * zoom, height: 236)
                    }
                }
                .frame(height: 256)
                readout
                Spacer(minLength: 0)
            } else {
                if model.busy {
                    ProgressView(value: model.progress)
                    Text(String(format: "Sound %.0f %%  ·  Cuts %.0f %%", model.audioProgress * 100, model.cutProgress * 100))
                        .monospacedDigit().foregroundStyle(.secondary)
                    Text(model.status).foregroundStyle(.secondary)
                } else {
                    Text(model.status).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
            }
        }
        .padding(20)
        .background(Color(white: 0.11))
        .onDrop(of: [UTType.fileURL], isTargeted: nil) { providers in
            guard let p = providers.first else { return false }
            _ = p.loadObject(ofClass: URL.self) { url, _ in
                if let url { Task { @MainActor in model.open(url) } }
            }
            return true
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 3) {
                Text("CineMusic").font(.title2.bold())
                if let url = model.input {
                    Text(url.lastPathComponent).font(.callout).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if model.track != nil {
                Button("Export passages…") { model.exportPassages() }.disabled(model.passages.isEmpty)
            }
            Button("Open Film…") { model.choose() }
        }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 22) {
                slider("Music above", value: $model.threshold, range: 0.2...0.9, text: String(format: "%.0f %%", model.threshold * 100),
                       help: "How sure the sound classifier must be that it hears music. Lower finds more (also quiet music under speech, but more false hits).")
                slider("Minimum length", value: $model.minLength, range: 1...20, text: String(format: "%.0f s", model.minLength),
                       help: "Music passages shorter than this are dropped.")
                slider("Close gaps up to", value: $model.bridge, range: 0...10, text: String(format: "%.0f s", model.bridge),
                       help: "Two passages with a pause shorter than this become one.")
                slider("Zoom", value: $zoom, range: 1...20, text: String(format: "%.0f×", zoom), help: "Zoom the timeline")
            }
            if model.busy {
                Text(String(format: "The cuts are still being analysed (%.0f %%): the shots below appear when they are done.", model.cutProgress * 100))
                    .font(.caption).foregroundStyle(.secondary)
            }
            let share = model.duration > 0 ? model.musicSeconds / model.duration * 100 : 0
            let mostly = model.shotShare.values.filter { $0 >= 0.5 }.count
            Text(String(format: "Music in %.0f %% of the film · %d passages · %d of %d shots are mostly music", share,
                        model.passages.count, mostly, model.shots.count))
                .font(.callout)
            if let labels = model.track?.musicLabels {
                Text(labels.isEmpty ? "Warning: the classifier has no label with “music” in its name: the result is not usable."
                                    : "Orange = music, grey = no music. Height = loudness. Counted labels: \(labels.joined(separator: ", "))")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
        }
    }

    private func slider(_ title: String, value: Binding<Double>, range: ClosedRange<Double>, text: String, help: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack { Text(title).font(.caption).foregroundStyle(.secondary); Spacer(); Text(text).font(.caption).monospacedDigit() }
            Slider(value: value, in: range)
        }
        .frame(maxWidth: 190).help(help)
    }

    private var readout: some View {
        Group {
            if let t = picked, let tr = model.track, let info = model.info {
                let i = min(max(0, Int(t / tr.step)), tr.level.count - 1)
                let shot = model.shots.last(where: { $0.start <= t })
                let inPassage = model.passages.first(where: { $0.start <= t && t < $0.end })
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(timecodeColon(t, fps: info.fps))   ·   level \(String(format: "%.0f", tr.level[i])) dB   ·   music \(Int(tr.music[i] * 100)) %   ·   speech \(Int(tr.speech[i] * 100)) %")
                        .font(.system(.callout, design: .monospaced))
                    Text((inPassage.map { "In a music passage: \(timecodeColon($0.start, fps: info.fps)) – \(timecodeColon($0.end, fps: info.fps))" } ?? "Not in a music passage")
                         + (shot.map { String(format: "   ·   shot %d, %.0f %% music", $0.number, (model.shotShare[$0.id] ?? 0) * 100) } ?? ""))
                        .font(.callout).foregroundStyle(.secondary)
                }
            } else {
                Text("Click the timeline to read a point.").font(.callout).foregroundStyle(.secondary)
            }
        }
    }
}

/// Top: loudness over the whole film, orange where music plays. Middle: how sure the classifier is. Bottom: the shots,
/// coloured by how much music they contain. Below: time.
struct MusicTimeline: View {
    @ObservedObject var model: MusicModel
    @Binding var picked: Double?
    let width: CGFloat

    var body: some View {
        Canvas { ctx, size in draw(ctx, size) }
            .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                let d = model.duration
                if d > 0 { picked = min(max(0, Double(v.location.x / max(width, 1)) * d), d) }
            })
    }

    private func mix(_ share: Double) -> Color {
        let a = (0.20, 0.20, 0.22), b = (0.93, 0.42, 0.22)
        return Color(red: a.0 + (b.0 - a.0) * share, green: a.1 + (b.1 - a.1) * share, blue: a.2 + (b.2 - a.2) * share)
    }

    private func draw(_ ctx: GraphicsContext, _ size: CGSize) {
        guard let tr = model.track else { return }
        let w = size.width, duration = max(model.duration, 0.001)
        let bins = tr.level.count
        let levelH: CGFloat = 112, conf0: CGFloat = 122, confH: CGFloat = 20, shot0: CGFloat = 152, shotH: CGFloat = 44
        let cols = max(1, Int(w))

        // loudness: one bar per pixel column, orange where music plays
        for c in 0..<cols {
            let i0 = min(bins - 1, Int(Double(c) / Double(cols) * Double(bins)))
            let i1 = min(bins - 1, max(i0, Int(Double(c + 1) / Double(cols) * Double(bins)) - 1))
            var peak: Float = -90, conf: Float = 0, music = false
            for i in i0...i1 {
                peak = max(peak, tr.level[i]); conf = max(conf, tr.music[i])
                if i < model.musicMask.count && model.musicMask[i] { music = true }
            }
            let h = levelH * CGFloat(min(1, max(0, (peak + 60) / 60)))
            ctx.fill(Path(CGRect(x: CGFloat(c), y: levelH - h, width: 1.2, height: h)), with: .color(music ? musicColour : quietColour))
            ctx.fill(Path(CGRect(x: CGFloat(c), y: conf0, width: 1.2, height: confH)),
                     with: .color(musicColour.opacity(Double(conf))))
        }
        // dB lines
        for db in [-48, -36, -24, -12] {
            let y = levelH - levelH * CGFloat(Double(db + 60) / 60)
            var line = Path(); line.move(to: CGPoint(x: 0, y: y)); line.addLine(to: CGPoint(x: w, y: y))
            ctx.stroke(line, with: .color(Color.white.opacity(0.12)), lineWidth: 0.5)
        }

        // the shots
        for s in model.shots {
            let x0 = CGFloat(s.start / duration) * w, x1 = CGFloat((s.start + s.length) / duration) * w
            ctx.fill(Path(CGRect(x: x0, y: shot0, width: max(1, x1 - x0), height: shotH)),
                     with: .color(mix(model.shotShare[s.id] ?? 0)))
            if x1 - x0 > 3 {
                ctx.fill(Path(CGRect(x: x0, y: shot0, width: 0.7, height: shotH)), with: .color(Color.black.opacity(0.75)))
            }
        }

        // time
        let steps: [Double] = [1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 900, 1800, 3600, 7200]
        let pxPerSec = Double(w) / duration
        let step = steps.first { $0 * pxPerSec >= 90 } ?? 7200
        var t = 0.0
        while t <= duration {
            let x = CGFloat(t / duration) * w
            var tick = Path(); tick.move(to: CGPoint(x: x, y: shot0 + shotH)); tick.addLine(to: CGPoint(x: x, y: shot0 + shotH + 5))
            ctx.stroke(tick, with: .color(Color.white.opacity(0.5)), lineWidth: 1)
            let total = Int(t), label = String(format: "%d:%02d:%02d", total / 3600, (total / 60) % 60, total % 60)
            ctx.draw(Text(label).font(.system(size: 10)).foregroundColor(Color.white.opacity(0.6)),
                     at: CGPoint(x: x + 3, y: shot0 + shotH + 8), anchor: .topLeading)
            t += step
        }

        if let p = picked {
            let x = CGFloat(p / duration) * w
            ctx.fill(Path(CGRect(x: x - 0.75, y: 0, width: 1.5, height: shot0 + shotH)), with: .color(.white))
        }
    }
}
