import SwiftUI
import AppKit
import CineBlinkCore

// MARK: - Window

@MainActor
final class ShotsWindow: NSObject, NSWindowDelegate {
    static var current: ShotsWindow?
    let window: NSWindow

    static func show(app: AppModel) {
        if let c = current { c.window.makeKeyAndOrderFront(nil); return }
        let w = ShotsWindow(app: app)
        current = w
        w.window.makeKeyAndOrderFront(nil)
    }

    private init(app: AppModel) {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1020, height: 720),
                          styleMask: [.titled, .closable, .resizable, .miniaturizable],
                          backing: .buffered, defer: false)
        super.init()
        window.title = "Shot check"
        window.identifier = NSUserInterfaceItemIdentifier("cineblink.shots")
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: ShotsView(app: app))
        window.minSize = NSSize(width: 820, height: 520)
        window.delegate = self
        window.center()
    }

    func windowWillClose(_ notification: Notification) {
        if ShotsWindow.current === self { ShotsWindow.current = nil }
    }
}

// MARK: - View

struct ShotsView: View {
    @ObservedObject var app: AppModel
    @State private var selection: Int?
    @State private var onlyProblems = false

    private var fps: Double { max(app.info?.fps ?? 24, 1) }
    private func tc(_ t: Double) -> String { timecodeColon(t, fps: fps) }
    private func isLong(_ s: Shot) -> Bool { s.length > app.longShotSeconds }
    private func isProblem(_ s: Shot) -> Bool { isLong(s) || s.timeJump > 0 }
    private var rows: [Shot] { onlyProblems ? app.shots.filter(isProblem) : app.shots }
    private var selectedShot: Shot? { app.shots.first { $0.id == selection } }

    /// Selects the shot of the scrubber position (or, failing that, of the still selected in the main window).
    private func focusShot() {
        var time = app.shotCheckTime
        if time == nil, selection == nil, let id = app.selected, let c = app.candidates.first(where: { $0.id == id }) { time = c.time }
        guard let t = time, let shot = app.shots.last(where: { $0.start <= t + 0.001 }) else { return }
        selection = shot.id
    }

    private func flags(_ s: Shot) -> String {
        var f: [String] = []
        let sev = app.severity(ofLength: s.length)
        if sev >= 0.5 { f.append("⚠ very long") } else if sev > 0 { f.append("long") }
        if s.timeJump > 0 { f.append("⚠ \(Int((s.timeJump * fps).rounded())) fr missing before") }
        if s.isManual { f.append("manual") }
        return f.joined(separator: "  ")
    }

    var body: some View {
        VStack(spacing: 0) {
            summary.padding(12).frame(maxWidth: .infinity, alignment: .leading)
            Divider()
            HSplitView {
                list.frame(minWidth: 470, maxHeight: .infinity, alignment: .top)
                detail.frame(minWidth: 330, idealWidth: 380, maxHeight: .infinity, alignment: .topLeading)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            footer.padding(10)
        }
        .onAppear { focusShot() }
        .onChange(of: app.shotCheckTime) { _ in focusShot() }
    }

    // MARK: Summary: does the analysis cover the whole film and do the timecodes join up?

    private var summary: some View {
        let shots = app.shots
        let longCount = shots.filter(isLong).count
        let jumpCount = shots.filter { $0.timeJump > 0 }.count
        var overlaps = 0
        for (a, b) in zip(shots, shots.dropFirst()) where b.start <= a.end { overlaps += 1 }
        return VStack(alignment: .leading, spacing: 3) {
            Text("\(shots.count) shots · \(longCount) longer than \(tc(app.longShotSeconds))\(app.longShotAuto ? " (limit set from this film)" : "")").font(.headline)
            if let r = app.report, let info = app.info {
                let missing = info.duration - (r.lastTime + r.typicalFrame)
                Text("Analysis: \(r.frames) frames, \(tc(r.firstTime)) → \(tc(r.lastTime)). File duration \(tc(info.duration)).")
                    .font(.caption).foregroundStyle(.secondary)
                check(missing <= 2, ok: "The analysis covers the whole file.",
                      bad: "The analysis ends \(tc(missing)) before the end of the file – the last part was not analysed.")
                check(r.exactTimestamps, ok: "Frame times were read from the file itself.",
                      bad: "Frame times were estimated from the frame rate (the file's own timestamps were not usable).")
                let firstJump = r.jumps.first.map { "first at \(tc($0.time)) (gap \(Int(($0.gap * fps).rounded())) frames)" } ?? ""
                check(r.jumps.isEmpty,
                      ok: "Frame spacing is regular all through the file.",
                      bad: "\(r.jumps.count) place(s) with irregular frame spacing, \(firstJump).")
                check(jumpCount == 0 && overlaps == 0,
                      ok: "Every shot ends exactly one frame before the next one begins – no holes, no overlaps.",
                      bad: "\(jumpCount) shot(s) start after a gap in the timestamps, \(overlaps) overlap(s).")
            }
        }
    }

    private func check(_ ok: Bool, ok okText: String, bad: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundColor(ok ? .green : .orange)
            Text(ok ? okText : bad).font(.caption)
        }
    }

    // MARK: List of shots

    private var list: some View {
        VStack(spacing: 0) {
            HStack {
                Text("#").frame(width: 40, alignment: .trailing)
                Text("Start").frame(width: 100, alignment: .leading)
                Text("End").frame(width: 100, alignment: .leading)
                Text("Length").frame(width: 100, alignment: .trailing)
                Text("Camera").frame(width: 110, alignment: .leading)
                Text("Check")
                Spacer()
            }
            .font(.system(.caption, design: .monospaced).bold())
            .padding(.horizontal, 8).padding(.vertical, 5)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(rows) { s in row(s).id(s.id) }
                    }
                }
                .onChange(of: selection) { id in if let id { withAnimation { proxy.scrollTo(id, anchor: .center) } } }
                .onAppear { if let id = selection { proxy.scrollTo(id, anchor: .center) } }
            }
            .frame(maxHeight: .infinity)
        }
    }

    private func row(_ s: Shot) -> some View {
        HStack {
            Text("\(s.number)").frame(width: 40, alignment: .trailing)
            Text(tc(s.start)).frame(width: 100, alignment: .leading)
            Text(tc(s.end)).frame(width: 100, alignment: .leading)
            Text(tc(s.length)).frame(width: 100, alignment: .trailing)
            Text(app.cameraLabel(s.id) ?? "–").frame(width: 110, alignment: .leading)
            Text(flags(s)).foregroundColor(app.severity(ofLength: s.length) >= 0.5 ? .orange : .secondary)
            Spacer()
        }
        .font(.system(.caption, design: .monospaced))
        .padding(.horizontal, 8).padding(.vertical, 3)
        .background(selection == s.id ? Theme.selectionFill
                    : Color.orange.opacity(0.03 + 0.17 * app.severity(ofLength: s.length)))
        .contentShape(Rectangle())
        .onTapGesture { selection = s.id }                                              // one click: select, show details
        .simultaneousGesture(TapGesture(count: 2).onEnded { app.openScrubber(at: s.start) })   // double-click: scrub
    }

    // MARK: Detail: why were changes inside the selected shot not accepted?

    @ViewBuilder private var detail: some View {
        if let s = selectedShot {
            let rejected = app.rejected(in: s)
            VStack(alignment: .leading, spacing: 8) {
                Text("Shot \(s.number)").font(.headline)
                Text("starts  \(tc(s.start))\nends    \(tc(s.end))\nlength  \(tc(s.length))")
                    .font(.system(.caption, design: .monospaced))
                Button("Open in scrubber") { app.openScrubber(at: s.start) }
                Divider()
                Text("Changes inside this shot that were not accepted as a cut").font(.subheadline.bold())
                if rejected.isEmpty {
                    Text("None above the noise floor. If you still see a cut here in the scrubber, it is very soft (a fade or dissolve) – add it there with “Add as new shot”.")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("Strongest first. “Add as cut” makes one of them a cut; the reasons show which filter turned it down – lower that slider in the main window to accept such cuts everywhere.")
                        .font(.caption).foregroundStyle(.secondary)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(rejected) { r in
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack {
                                        Text(tc(r.candidate.time)).font(.system(.caption, design: .monospaced).bold())
                                        Text(String(format: "Δ%.2f · area %d %% · spike %.1f", r.candidate.score,
                                                    Int(r.candidate.coverage * 100), r.candidate.spike))
                                            .font(.caption).foregroundStyle(.secondary)
                                        Spacer()
                                        Button("Look") { app.openScrubber(at: r.candidate.time) }
                                        Button("Add as cut") { app.force(r.candidate.id) }
                                    }
                                    Text("turned down: " + r.reasons.joined(separator: " · "))
                                        .font(.caption).foregroundColor(.orange)
                                }
                                Divider()
                            }
                        }
                    }
                }
                Spacer()
            }
            .padding(12)
        } else {
            Text("Click once on a shot in the list to see which changes inside it were turned down, and why. Double-click opens the shot in the scrubber.")
                .font(.caption).foregroundStyle(.secondary).padding(12).fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: 14) {
            Toggle("Only shots that need checking", isOn: $onlyProblems)
            Stepper("Long shot: over \(tc(app.longShotSeconds))",
                    value: Binding(get: { app.longShotSeconds },
                                   set: { app.longShotAuto = false; app.longShotSeconds = $0 }),
                    in: 5...300, step: 5)
            Toggle("Auto", isOn: $app.longShotAuto)
                .help("Sets the limit from the film itself: four times its typical shot length (20–90 s). Untick to choose your own.")
            Spacer()
            Button("Copy report") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(reportText(separator: "\t"), forType: .string)
            }
            Button("Save CSV…") { saveCSV() }
        }
    }

    private func reportText(separator sep: String) -> String {
        var lines = [["number", "start", "end", "length", "length_frames", "camera", "check"].joined(separator: sep)]
        for s in app.shots {
            lines.append([String(s.number), tc(s.start), tc(s.end), tc(s.length), String(Int((s.length * fps).rounded())),
                          app.camera(s.id)?.rawValue ?? "", flags(s)]
                .joined(separator: sep))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private func saveCSV() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "shots.csv"
        if panel.runModal() == .OK, let url = panel.url {
            try? reportText(separator: ",").write(to: url, atomically: true, encoding: .utf8)
        }
    }
}
