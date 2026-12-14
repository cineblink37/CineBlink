import SwiftUI
import AppKit
import Combine

// MARK: - Scopes: Parade, Waveform, Vectorscope, Histogram of the picture in the scrub window

enum ScopeKind: String, CaseIterable, Identifiable {
    case parade = "Parade", waveform = "Waveform", vectorscope = "Vectorscope", histogram = "Histogram"
    var id: String { rawValue }
}

/// The maths: the picture is reduced to about 320 pixels wide, and every pixel is counted into the scope.
/// The values are those of the picture CineBlink shows (8 bit, sRGB), written on the usual 0 to 1023 scale.
enum ScopeMath {
    struct Pixels { let w: Int, h: Int, data: [UInt8] }

    static func pixels(_ cg: CGImage, maxWidth: Int = 320) -> Pixels? {
        guard cg.width > 0, cg.height > 0, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let w = min(maxWidth, cg.width), h = max(1, cg.height * w / cg.width)
        var data = [UInt8](repeating: 0, count: w * h * 4)
        let ok: Bool = data.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.interpolationQuality = .medium
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        return ok ? Pixels(w: w, h: h, data: data) : nil
    }

    static func image(_ rgba: [UInt8], width: Int, height: Int) -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let provider = CGDataProvider(data: Data(rgba) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// Waveform (the three colours on top of each other) or Parade (red, green, blue side by side).
    static func trace(_ px: Pixels, parade: Bool) -> CGImage? {
        let W = px.w * (parade ? 3 : 1), H = 256
        var dens = [Float](repeating: 0, count: W * H * 3)
        for y in 0..<px.h {
            for x in 0..<px.w {
                let i = (y * px.w + x) * 4
                for c in 0..<3 {
                    let v = Int(px.data[i + c])
                    let col = parade ? c * px.w + x : x
                    dens[((255 - v) * W + col) * 3 + c] += 1
                }
            }
        }
        let peak = max(1, dens.max() ?? 1)
        let k = 1 / (peak * 0.3)
        var out = [UInt8](repeating: 255, count: W * H * 4)
        let gain: Float = parade ? 1.15 : 1
        for p in 0..<(W * H) {
            let r = min(1, powf(dens[p * 3] * k, 0.55) * gain)
            let g = min(1, powf(dens[p * 3 + 1] * k, 0.55) * gain)
            let b = min(1, powf(dens[p * 3 + 2] * k, 0.55) * gain)
            out[p * 4] = UInt8(r * 255); out[p * 4 + 1] = UInt8(g * 255); out[p * 4 + 2] = UInt8(b * 255)
        }
        return image(out, width: W, height: H)
    }

    /// Vectorscope: hue around the circle, colour strength away from the centre (Rec. 709 chroma).
    static func vector(_ px: Pixels) -> CGImage? {
        let S = 256
        var count = [Float](repeating: 0, count: S * S)
        var sum = [Float](repeating: 0, count: S * S * 3)
        for i in stride(from: 0, to: px.w * px.h * 4, by: 4) {
            let r = Float(px.data[i]) / 255, g = Float(px.data[i + 1]) / 255, b = Float(px.data[i + 2]) / 255
            let y = 0.2126 * r + 0.7152 * g + 0.0722 * b
            let cb = (b - y) / 1.8556, cr = (r - y) / 1.5748
            let x = Int(128 + cb * 256), yy = Int(128 - cr * 256)
            guard x >= 0, x < S, yy >= 0, yy < S else { continue }
            let p = yy * S + x
            count[p] += 1
            sum[p * 3] += r; sum[p * 3 + 1] += g; sum[p * 3 + 2] += b
        }
        let peak = max(1, count.max() ?? 1)
        var out = [UInt8](repeating: 0, count: S * S * 4)
        for p in 0..<(S * S) { out[p * 4 + 3] = 255 }
        for p in 0..<(S * S) where count[p] > 0 {
            let n = count[p]
            let bright = min(1, 0.35 + powf(n / peak, 0.4) * 0.9)
            for c in 0..<3 { out[p * 4 + c] = UInt8(min(1, (sum[p * 3 + c] / n) * 0.7 * bright + 0.3 * bright) * 255) }
        }
        return image(out, width: S, height: S)
    }

    /// 256 bins per colour.
    static func histogram(_ px: Pixels) -> [[Float]] {
        var bins = [[Float]](repeating: [Float](repeating: 0, count: 256), count: 3)
        for i in stride(from: 0, to: px.w * px.h * 4, by: 4) {
            for c in 0..<3 { bins[c][Int(px.data[i + c])] += 1 }
        }
        return bins
    }

    static func compute(_ cg: CGImage, kind: ScopeKind) -> (bitmap: CGImage?, bins: [[Float]]) {
        guard let px = pixels(cg) else { return (nil, []) }
        switch kind {
        case .parade:      return (trace(px, parade: true), [])
        case .waveform:    return (trace(px, parade: false), [])
        case .vectorscope: return (vector(px), [])
        case .histogram:   return (nil, histogram(px))
        }
    }
}

@MainActor
final class ScopesModel: ObservableObject {
    @Published var kind: ScopeKind {
        didSet { UserDefaults.standard.set(kind.rawValue, forKey: "scopeKind"); recompute() }
    }
    @Published private(set) var bitmap: CGImage?
    @Published private(set) var bins: [[Float]] = []
    private var source: CGImage?
    private var generation = 0

    init() {
        kind = ScopeKind(rawValue: UserDefaults.standard.string(forKey: "scopeKind") ?? "") ?? .waveform
    }

    func update(_ cg: CGImage?) { source = cg; recompute() }

    private func recompute() {
        guard let cg = source else { bitmap = nil; bins = []; return }
        generation += 1
        let mine = generation, k = kind
        Task.detached(priority: .userInitiated) {
            let r = ScopeMath.compute(cg, kind: k)
            await MainActor.run { [weak self] in
                guard let self, self.generation == mine else { return }      // a newer picture is already on its way
                self.bitmap = r.bitmap; self.bins = r.bins
            }
        }
    }
}

// MARK: - View

struct ScopesView: View {
    @ObservedObject var model: ScopesModel
    private let gold = Color(red: 0.72, green: 0.60, blue: 0.12)

    private func plotRect(_ size: CGSize) -> CGRect {
        if model.kind == .vectorscope {
            let side = max(40, min(size.width, size.height) - 24)
            return CGRect(x: (size.width - side) / 2, y: (size.height - side) / 2, width: side, height: side)
        }
        return CGRect(x: 50, y: 14, width: max(40, size.width - 66), height: max(40, size.height - 40))
    }

    var body: some View {
        VStack(spacing: 10) {
            Picker("", selection: $model.kind) {
                ForEach(ScopeKind.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden()
            .padding(.horizontal, 16).padding(.top, 12)

            GeometryReader { g in
                let plot = plotRect(g.size)
                ZStack(alignment: .topLeading) {
                    Color.black
                    if let bm = model.bitmap, model.kind != .histogram {
                        Image(decorative: bm, scale: 1).resizable().interpolation(.high)
                            .frame(width: plot.width, height: plot.height)
                            .offset(x: plot.minX, y: plot.minY)
                    }
                    Canvas { ctx, size in draw(ctx, plot: plot) }
                }
            }
        }
        .background(Color.black)
    }

    // MARK: drawing

    private func label(_ ctx: GraphicsContext, _ text: String, at p: CGPoint, anchor: UnitPoint) {
        ctx.draw(Text(text).font(.system(size: 11, design: .rounded)).foregroundColor(gold), at: p, anchor: anchor)
    }

    private func draw(_ ctx: GraphicsContext, plot: CGRect) {
        switch model.kind {
        case .parade, .waveform:
            for v in Array(stride(from: 0, through: 1023, by: 128)) + [1023] {
                let y = plot.maxY - plot.height * CGFloat(v) / 1023
                var line = Path(); line.move(to: CGPoint(x: plot.minX, y: y)); line.addLine(to: CGPoint(x: plot.maxX, y: y))
                ctx.stroke(line, with: .color(gold.opacity(0.55)), lineWidth: 0.7)
                label(ctx, "\(v)", at: CGPoint(x: plot.minX - 6, y: y), anchor: .trailing)
            }
            if model.kind == .parade {
                for i in 1..<3 {
                    let x = plot.minX + plot.width * CGFloat(i) / 3
                    var line = Path(); line.move(to: CGPoint(x: x, y: plot.minY)); line.addLine(to: CGPoint(x: x, y: plot.maxY))
                    ctx.stroke(line, with: .color(gold.opacity(0.4)), lineWidth: 0.7)
                }
            }
        case .vectorscope:
            let c = CGPoint(x: plot.midX, y: plot.midY), r = plot.width / 2
            ctx.stroke(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)), with: .color(gold.opacity(0.7)), lineWidth: 0.9)
            var cross = Path()
            cross.move(to: CGPoint(x: c.x - r, y: c.y)); cross.addLine(to: CGPoint(x: c.x + r, y: c.y))
            cross.move(to: CGPoint(x: c.x, y: c.y - r)); cross.addLine(to: CGPoint(x: c.x, y: c.y + r))
            ctx.stroke(cross, with: .color(gold.opacity(0.5)), lineWidth: 0.7)
            // the six colour targets at 75 %
            let targets: [(String, Double, Double, Double)] = [("R", 1, 0, 0), ("M", 1, 0, 1), ("B", 0, 0, 1),
                                                                ("C", 0, 1, 1), ("G", 0, 1, 0), ("Y", 1, 1, 0)]
            for (name, rr, gg, bb) in targets {
                let R = 0.75 * rr, G = 0.75 * gg, B = 0.75 * bb
                let y = 0.2126 * R + 0.7152 * G + 0.0722 * B
                let cb = (B - y) / 1.8556, cr = (R - y) / 1.5748
                let p = CGPoint(x: c.x + CGFloat(cb) * plot.width, y: c.y - CGFloat(cr) * plot.height)
                ctx.stroke(Path(CGRect(x: p.x - 8, y: p.y - 8, width: 16, height: 16)), with: .color(gold.opacity(0.7)), lineWidth: 0.9)
                label(ctx, name, at: CGPoint(x: p.x + 11, y: p.y + 2), anchor: .leading)
            }
        case .histogram:
            let bins = model.bins
            guard bins.count == 3 else { return }
            let colours: [Color] = [Color(red: 0.95, green: 0.35, blue: 0.35), Color(red: 0.45, green: 0.9, blue: 0.3), Color(red: 0.35, green: 0.55, blue: 1)]
            let rowH = plot.height / 3
            for c in 0..<3 {
                let top = plot.minY + rowH * CGFloat(c), bottom = top + rowH - 6
                let peak = max(1, bins[c].max() ?? 1)
                var area = Path(), edge = Path()
                area.move(to: CGPoint(x: plot.minX, y: bottom))
                for i in 0..<256 {
                    let x = plot.minX + plot.width * CGFloat(i) / 255
                    let h = CGFloat(powf(bins[c][i] / peak, 0.5)) * (bottom - top)
                    let p = CGPoint(x: x, y: bottom - h)
                    area.addLine(to: p)
                    if i == 0 { edge.move(to: p) } else { edge.addLine(to: p) }
                }
                area.addLine(to: CGPoint(x: plot.maxX, y: bottom)); area.closeSubpath()
                ctx.fill(area, with: .color(colours[c].opacity(0.35)))
                ctx.stroke(edge, with: .color(colours[c]), lineWidth: 1.2)
            }
            for v in Array(stride(from: 0, through: 1023, by: 128)) + [1023] {
                let x = plot.minX + plot.width * CGFloat(v) / 1023
                var line = Path(); line.move(to: CGPoint(x: x, y: plot.minY)); line.addLine(to: CGPoint(x: x, y: plot.maxY))
                ctx.stroke(line, with: .color(gold.opacity(0.45)), lineWidth: 0.7)
                label(ctx, "\(v)", at: CGPoint(x: x, y: plot.maxY + 4), anchor: .top)
            }
        }
    }
}

// MARK: - Window

@MainActor
final class ScopesWindow: NSObject, NSWindowDelegate {
    static var current: ScopesWindow?
    let window: NSWindow
    let model = ScopesModel()
    private var sink: AnyCancellable?

    static func show(for scrub: ScrubberModel) {
        if let c = current { c.window.makeKeyAndOrderFront(nil); return }
        let w = ScopesWindow(scrub: scrub)
        current = w
        w.window.makeKeyAndOrderFront(nil)
    }

    private static func cg(_ image: NSImage?) -> CGImage? { image?.cgImage(forProposedRect: nil, context: nil, hints: nil) }

    private init(scrub: ScrubberModel) {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 520),
                          styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        super.init()
        window.title = "Scopes"
        window.appearance = NSAppearance(named: .darkAqua)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: ScopesView(model: model))
        window.minSize = NSSize(width: 420, height: 380)
        window.delegate = self
        window.center()
        // next to the scrub window, if there is room
        if let s = ScrubberWindow.current?.window {
            window.setFrameTopLeftPoint(NSPoint(x: s.frame.maxX + 12, y: s.frame.maxY))
        }
        model.update(Self.cg(scrub.image))
        sink = scrub.$image.receive(on: DispatchQueue.main).sink { [weak self] img in
            self?.model.update(Self.cg(img))
        }
    }

    func windowWillClose(_ notification: Notification) {
        sink?.cancel(); sink = nil
        if ScopesWindow.current === self { ScopesWindow.current = nil }
    }
}
