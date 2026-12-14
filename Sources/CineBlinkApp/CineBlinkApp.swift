import SwiftUI
import AppKit

/// Handles arrow keys, space and delete app-wide (independent of keyboard focus).
enum KeyHandler {
    private static var monitor: Any?

    static func install(model: AppModel) {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            // Leave open/save panels and text editing alone.
            guard let win = event.window, !(win is NSPanel), !(win.firstResponder is NSText) else { return event }
            var mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            mods.subtract([.numericPad, .function, .capsLock])
            guard mods.isEmpty || mods == .shift else { return event }
            let extend = (mods == .shift)

            // Scrubber window: ← → = 1 frame (⇧ = 10), ↑ ↓ = previous / next cut, esc = close
            if win.identifier?.rawValue == "cineblink.scrubber" {
                let big = extend ? 10 : 1
                switch event.charactersIgnoringModifiers ?? "" {
                case "+", "=": Task { @MainActor in ScrubberWindow.current?.model.zoom(by: 2) }; return nil
                case "-", "_": Task { @MainActor in ScrubberWindow.current?.model.zoom(by: 0.5) }; return nil
                case "0": Task { @MainActor in ScrubberWindow.current?.model.fitTimeline() }; return nil
                case "l", "L": Task { @MainActor in ScrubberWindow.current?.model.shuttle(1) }; return nil
                case "j", "J": Task { @MainActor in ScrubberWindow.current?.model.shuttle(-1) }; return nil
                case "k", "K": Task { @MainActor in ScrubberWindow.current?.model.pausePlayback() }; return nil
                case "f", "F": Task { @MainActor in ScrubberWindow.current?.model.addFavourite() }; return nil
                case "c", "C": Task { @MainActor in
                    if let w = ScrubberWindow.current { w.setCinema(!w.model.cinema) }
                }; return nil
                case "s", "S": Task { @MainActor in if let m = ScrubberWindow.current?.model { ScopesWindow.show(for: m) } }; return nil
                default: break
                }
                switch event.keyCode {
                case 123: Task { @MainActor in ScrubberWindow.current?.model.step(-big) }
                case 124: Task { @MainActor in ScrubberWindow.current?.model.step(big) }
                case 125: Task { @MainActor in ScrubberWindow.current?.model.nextCut() }
                case 126: Task { @MainActor in ScrubberWindow.current?.model.prevCut() }
                case 49:  Task { @MainActor in ScrubberWindow.current?.model.togglePlay() }
                case 36:  Task { @MainActor in
                    if let w = ScrubberWindow.current, w.model.cinema { w.setCinema(false) }
                    else { ScrubberWindow.current?.window.toggleFullScreen(nil) }
                }
                case 53:  Task { @MainActor in
                    // esc leaves cinema mode / full screen first, a second time it closes the window
                    if let w = ScrubberWindow.current, w.model.cinema { w.setCinema(false) }
                    else if let w = ScrubberWindow.current?.window, w.styleMask.contains(.fullScreen) { w.toggleFullScreen(nil) }
                    else { ScrubberWindow.current?.window.close() }
                }
                default: return event
                }
                return nil
            }

            // Shot check and help windows: normal keyboard behaviour
            if let id = win.identifier?.rawValue, id == "cineblink.shots" || id == "cineblink.help" { return event }

            switch event.keyCode {
            case 123: Task { @MainActor in model.move(dx: -1, dy: 0, extend: extend) }
            case 124: Task { @MainActor in model.move(dx: 1, dy: 0, extend: extend) }
            case 125: Task { @MainActor in model.move(dx: 0, dy: 1, extend: extend) }
            case 126: Task { @MainActor in model.move(dx: 0, dy: -1, extend: extend) }
            case 49, 51: Task { @MainActor in model.toggleSelected() }   // space, delete
            default: return event
            }
            return nil
        }
    }
}

@main
struct CineBlinkApp: App {
    @StateObject private var model = AppModel()
    var body: some Scene {
        WindowGroup("CineBlink") {
            ContentView()
                .environmentObject(model)
                .frame(minWidth: 900, minHeight: 600)
                .onAppear {
                    // Needed when launched without an .app bundle (swift run)
                    NSApp.setActivationPolicy(.regular)
                    NSApp.activate(ignoringOtherApps: true)
                    KeyHandler.install(model: model)
                    if model.checkUpdates { UpdateCheck.run(silent: true) }
                }
        }
        .commands {
            CommandGroup(after: .newItem) {
                Button("Open Film…") { model.chooseInput() }.keyboardShortcut("o", modifiers: .command)
                Button("Open Project…") { model.openProjectPanel() }.keyboardShortcut("o", modifiers: [.command, .shift])
                Menu("Open Recent") {
                    ForEach(model.recentExisting, id: \.path) { url in
                        Button(url.pathExtension.lowercased() == "cineblink"
                               ? "Project: " + url.deletingPathExtension().lastPathComponent
                               : url.lastPathComponent) { model.handleOpenURL(url) }
                    }
                    if !model.recentExisting.isEmpty { Divider() }
                    Button("Clear Menu") { model.clearRecent() }.disabled(model.recentPaths.isEmpty)
                }
                Divider()
                Button("Save Project") { model.saveProject(saveAs: false) }.keyboardShortcut("s", modifiers: .command)
                Button("Save Project As…") { model.saveProject(saveAs: true) }.keyboardShortcut("s", modifiers: [.command, .shift])
            }
            CommandGroup(replacing: .appInfo) {
                Button("About CineBlink") { AboutPanel.show() }
                Button("Check for Updates…") { UpdateCheck.run() }
            }
            CommandGroup(replacing: .help) {
                Button("CineBlink Help: Cut Detection") { HelpWindow.show() }
            }
            CommandMenu("Shots") {
                Button("Select All for Export") { model.selectAllForExport() }
                    .keyboardShortcut("a", modifiers: .command)
                Button("Deselect All") { model.deselectAll() }
                    .keyboardShortcut("a", modifiers: [.command, .shift])
                Divider()
                Button("Toggle Marked Shots (Space)") { model.toggleSelected() }
                Divider()
                Toggle("Allow hardware decoding (used only if it is faster)", isOn: $model.hardwareDecoding)
                Button("Re-analyze Film") { model.reanalyze() }.keyboardShortcut("r", modifiers: .command)
                Button("Set Up ffmpeg…") { model.checkTools(); model.needsSetup = true }
            }
        }
    }
}
