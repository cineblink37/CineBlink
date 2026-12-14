import SwiftUI
import AppKit

// MARK: - Window

@MainActor
final class HelpWindow: NSObject, NSWindowDelegate {
    static var current: HelpWindow?
    let window: NSWindow

    static func show() {
        if let c = current { c.window.makeKeyAndOrderFront(nil); return }
        let w = HelpWindow()
        current = w
        w.window.makeKeyAndOrderFront(nil)
    }

    private override init() {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 780),
                          styleMask: [.titled, .closable, .resizable, .miniaturizable],
                          backing: .buffered, defer: false)
        super.init()
        window.title = "CineBlink Help"
        window.identifier = NSUserInterfaceItemIdentifier("cineblink.help")
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: HelpView())
        window.minSize = NSSize(width: 520, height: 400)
        window.delegate = self
        window.center()
    }

    func windowWillClose(_ notification: Notification) {
        if HelpWindow.current === self { HelpWindow.current = nil }
    }
}

// MARK: - Content

struct HelpView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("How CineBlink works").font(.title2.bold())
                Text("CineBlink takes a film and shows you **every shot** of it as one still: the first image after each cut. You choose the stills you like and export them, as single images or as a PDF contact sheet.")
                overview("Film strip", "All shots in a row, like strips of negatives, each with its first image. With **Montage** on, every cut shows two images: the last image of the shot before, and the first of the new shot, so you see where the image cuts from. Click = select, ⇧-click = a range, ⌘-click = single shots, Space = mark for export (a grey bar under the image).")
                overview("Browser", "The same shots as larger pictures, each with its timecode and the measured change. Selected shots show a tick. Click one and the detail pane opens.")
                overview("Detail pane", "In both views the detail pane shows the edit: the image before the cut and the image after it, with timecode, the measured values, and the camera (Static or Moving). From here you can add the shot to the export or to the favorites.")
                overview("Scrub", "Opens the film at the selected image. Jump from shot to shot (↑ ↓), step frame by frame (← →), play with J K L. **Favorite still** (key F) keeps any exact moment you find, even where there is no cut. **Add as new shot** makes the frame a shot of its own.")
                overview("Music", "In the scrub window, **Music** adds a lane under the timeline (the window grows): the loudness of the film's sound, with the passages that contain music marked in orange. CineBlink reads the sound once the cuts have been analysed (the result is saved with the film; Settings ▸ Music has the limits and can switch the automatic reading off). In the browser and the film strip the buttons **All | Static | Moving | Music** do not remove shots any more: the shots that do not match are greyed out, so you see at once which are moving or static, and which have music. “Select all” skips the greyed shots. **Music list…** (in the lane, or Settings ▸ Music ▸ Edit Music List…) opens the cue list in a window of its own: one row per passage with title, OST / SCORE, composer, track, performer, label, type of work, program timecode in / out, duration and comments. Change the times, add or take away cues, and fill in the rest; a title that comes back takes over what you entered before. **Export CSV** saves exactly this table (for a cue sheet). The list is saved with the film. The detection is good for clear music and weaker for quiet music under dialogue; score and music played in the scene look the same to it.")
                overview("Merging shots", "A wrong cut inside one shot can be taken out: select the shots that belong together (click, ⇧-click or ⌘-click) and right-click ▸ **Merge … Shots into One**. The first one keeps its cut, the cuts of the others are taken out. With one shot, **Merge with Previous Shot** does the same for a single cut. **Take Out These Cuts** removes every selected cut, including the first. **Put Back All Merged Cuts** undoes it. It is saved in the project.")
                overview("Analysis", "The **Analysis** button next to Detail opens a pane on the right, above the pictures of the detail. It has three groups, **Image** (Palette and below it Sizes), **Montage** (Cutting rate and below it Moving vs. static) and **Sound** (Loudness and Music). **Cutting rate** shows cuts per minute over the whole film (bars per 30 s … 30 min, your choice), with the film average as a dashed line, and the average / median / shortest / longest shot. **Moving vs. static** is a fever chart: how much of every part of the film the camera moves (0 – 100 %);  **Loudness** is the loudness curve of the film (LUFS, momentary values averaged per point), orange where there is music, with the loudest and quietest part marked and the integrated loudness of the whole film. **Music** shows the same picture as the music lane of the scrub window (loudness in the colours of the film, orange = music) with the cue list, **Music list** and **Export CSV**. Below the loudness, **Silence below** marks the stretches of one second or more that stay under −40, −50 or −60 LUFS (white marks in the chart) and lists the longest ones; click one to open it in the scrub window. **Sizes** (experimental) estimates the shot size for every shot (extreme long shot, long shot, full shot, medium wide shot, cowgirl shot, medium shot, shoulder shot, close-up, extreme close-up, insert) from the face and the person macOS finds in one picture of it; where nobody is found, scenery counts as extreme long shot and everything else as insert, shows the sizes along the film and lets you select all shots of one size. **Palette** shows the colours of the film as a general spectrum and as the light, medium and dark colours (CineBlink reads small pictures of the film about every 5 seconds, key frames only; hover a colour for its code). Below the palette of the whole film you find the palette of the selected shot (or of all marked shots). In PDF export, a title page with the poster (from Look up online), the credits and, with **Palette** (Settings ▸ Export) on, a strip with the average colour of the film comes first. **Montage (before | after)** in the same place makes the PDF show every cut as a card with its number and timecode, like the Montage view of the strip; it does not depend on the view. More pages: **Average shot length** (the reverse of the cutting rate, with the thirds of the film) and **Shot scale** (the average shot size over the film, from the experimental Sizes). **Average shot length** shows the averages, the first quarter and the median on one line; **Shot lengths** below it lists the shots in classes (under 1 s … 32 s and more) like the sizes, with Select. Pinch or scroll up / down on a chart zooms in, swipe left / right scrolls, the buttons **−** **+** and **This shot** zoom around the selected shot, which the view follows, **Fit** shows the whole film again; **Points per** picks 5 s … 30 min. Click a point for its numbers: the first shot of that part is selected in the browser or strip; double-click opens the scrub window at that moment. The arrow button next to Image / Montage / Sound switches to a large view that takes the place of the film strip. Both follow the shot list, so the sliders in the main window change them.")
                overview("Cinema mode", "In the scrub window, **Cinema Mode** (key C) switches to real full screen with the picture only, to watch the film and take stills. The keys keep working: J K L (shuttle), K stop, Space play / pause, ← → one frame (⇧ ten), ↑ ↓ previous / next cut, F favorite this still, S scopes. Nothing else is shown, no controls: the timecode appears for a moment when cinema mode starts and when you press J, K or L (or the film stops). A still you keep with F appears small at the top left for two seconds and fades out slowly. The picture is made larger for the big screen. Esc or C leaves cinema mode.")
                overview("Scopes", "In the scrub window, **Scopes** (key S) opens a window of its own that shows one scope of the picture you are looking at, and follows it while you play or jump. Switch at the top: **Parade** shows red, green and blue side by side, **Waveform** the three colours on top of each other (white where they agree), **Vectorscope** the hue around the circle and the colour strength away from the centre (the boxes R, M, B, C, G, Y are the colours at 75 %), **Histogram** how many pixels there are at each level. The scale runs from 0 to 1023. The scopes are drawn from the picture CineBlink shows (8 bit, sRGB). They show the shape of the signal well, but they are not a replacement for the 10 bit scopes of a grading application, especially for log or HDR footage.")
                overview("Favorites", "All the moments you kept with Favorite still. They are not shots, and they are exported in the original resolution, never scaled.")
                overview("Export", "Choose the format in Settings: single images (PNG lossless or JPEG) in the original resolution, or a PDF contact sheet (A4 landscape, 56 stills per page; with Montage on, before | after pairs). **Export** at the top exports the selected shots, **Export favorites** the favorites. Settings also holds the cut detection, the film credits and the output folder.")

                Text("How cuts are found").font(.title2.bold()).padding(.top, 10)
                Text("CineBlink compares every frame with the frame before it, on a small copy of the film (96 × 54 pixels), and stores three measurements for every change: **Change**, **Area** and **Spike**. The four sliders only filter these stored measurements, so you can move them freely. Nothing is analysed again.")

                section("The four sliders")
                slider("Change",
                       what: "How much the picture changes on average, from 0 (identical) to 1 (completely different).",
                       typical: "A cut between different scenes: about 0.2 to 0.4. Ordinary movement inside a shot: 0.01 to 0.05.",
                       use: "Higher = only big changes count. Lower = softer cuts are found too. The lowest value is 0.02, because the analysis does not store smaller changes.")
                slider("Area",
                       what: "How much of the picture area changes noticeably: pixels that change by more than about 16 % brightness (in dark footage relative to how bright the frame is).",
                       typical: "A cut changes almost the whole frame. If both shots share a big sky, wall or table, often only 25 to 40 % changes.",
                       use: "Keep it low (about 0.25). Raise it only to ignore partial movement, such as a hand.")
                slider("Spike",
                       what: "How sudden the change is: this change divided by the biggest change among the two frames before and the two frames after it.",
                       typical: "A cut is one single spike: 10 to 50 or more. Movement lasts several frames: 1 to 3.",
                       use: "This is the main difference between a cut and movement. Higher = stricter. The basic setting (Sensitive) is 1.2: it also finds cuts next to movement or blur. Regular (4.0) is stricter. Both are buttons in Settings.")
                slider("Min. gap",
                       what: "The smallest distance between two cuts, in frames. If two hits are closer together, only the stronger one is kept.",
                       typical: "3 to 8 frames is enough against flashes and double hits.",
                       use: "0 keeps every hit.")
                Text("A hit becomes a cut when it passes **all three** of Change, Area and Spike. Min. gap then merges hits that are too close together.")

                section("Camera movement: static or moving?")
                Text("For every frame the analysis measures how much the picture changes in its **four corners**. A person in the middle of the picture does not affect the corners, but a camera movement changes all of them.")
                camera("Static", "Locked-off camera (tripod). People may move in the picture.",
                       "The corners that have detail do not move (at most one of them may be covered, for example by a person).")
                camera("Moving", "The camera moves: pan, tilt, zoom, handheld, track.",
                       "Everything else: the corners move.")
                Text("**Measured** in the detail pane shows how many corners did not move. If you disagree, choose the camera movement by hand there, or in the right-click menu (Camera). A choice by hand is marked with ✎, is kept in the project, and counts instead of the measurement; “Automatic” takes it back. The **Camera** menu above the shots shows only the shots with the movement you tick, and the shot check lists the camera for every shot (and in the report).")
                Text("Limits: shots shorter than about a quarter of a second, and shots where fewer than two corners have detail (a black or flat picture), are not classified. The first frames after a cut are ignored. A very slow camera move can count as Static; a tripod shot with a person or object covering two corners can count as Moving.")
                    .foregroundStyle(.secondary)

                section("Where to read the values")
                Text("Under every still (for example “Δ0.23 · 69 %”) and in the detail pane (“Change · Area · Spike”). To tune the sliders, set them just below the values of a cut you want to keep and above the values of a false one.")

                section("Why a shot that looks the same is counted as a cut")
                Text("The app compares pixels, not the story. A jump cut between two takes of the same set-up (same room, same angle, but a different head position, expression or posture) still changes many pixels at a single frame transition: fine, high-contrast detail such as blinds or fabric is different at every pixel that moved, and the film grain is different. So Change and Area are high, and Spike is high because the change happens at exactly one frame. For the app this is a cut, and in the edit it is one.")

                section("How to check a single still")
                step("1", "Check that **Offset** is 0 (the default). With an offset of 2, “After” is two frames after the first frame of the new shot, so Before and After are three frames apart, and with a moving subject part of the difference is then just movement. With Offset 0 you see exactly the two frames that were compared.")
                step("2", "Open the **scrubber** (click the image) and step frame by frame with ← →. A cut is a jump between two neighbouring frames without in-between frames. Movement has in-between frames.")
                step("3", "Use the sliders as a test: move **Spike**, then **Change**, then **Area** upwards and watch at which value the still disappears. That value shows which measurement it passed only just.")

                section("Typical problems and what to try")
                problem("Movement is counted as a cut (a hand, a person walking in front of the camera)",
                        "Raise Spike first (6 to 10), then Area.")
                problem("Clear cuts are missing in daylight scenes",
                        "Lower Area (0.15 to 0.25). In the shot check, select the long shot: the list shows what was seen inside it and which filter turned it down.")
                problem("Cuts are missing in a very dark film",
                        "Dark footage is measured relative to its brightness automatically. Lower Change a little.")
                problem("Two stills for one cut, around a flash or a dissolve",
                        "Raise Min. gap.")
                problem("Jump cuts between takes of the same set-up show up",
                        "They are real edits. To hide them anyway, raise Change and Area (for example 0.30 and 0.80). This also hides cuts between similar shots.")
                problem("A long stretch without any still",
                        "Open Check shots. Long shots are coloured, and for each one the shot check lists the changes that were turned down, with the reason. “Add as cut” takes one in.")
            }
            .padding(24)
            .frame(maxWidth: 640, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
    }

    // MARK: building blocks

    private func section(_ title: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Divider()
            Text(title).font(.title3.bold()).padding(.top, 6)
        }
    }

    private func slider(_ name: String, what: String, typical: String, use: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(name).font(.headline)
            Text(what)
            (Text("Typical: ").bold() + Text(typical)).foregroundStyle(.secondary)
            (Text("Use: ").bold() + Text(use)).foregroundStyle(.secondary)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.gray.opacity(0.12)))
    }

    private func camera(_ name: String, _ meaning: String, _ rule: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(name).font(.headline)
            Text(meaning)
            (Text("Rule: ").bold() + Text(rule)).foregroundStyle(.secondary)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.gray.opacity(0.12)))
    }

    private func overview(_ name: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(name).font(.headline)
            Text(LocalizedStringKey(text))
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.gray.opacity(0.12)))
    }

    private func step(_ number: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(number).font(.headline).frame(width: 22, height: 22)
                .background(Circle().fill(Theme.selectionFill))
            Text(LocalizedStringKey(text))
        }
    }

    private func problem(_ problem: String, _ remedy: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(problem).bold()
            Text(remedy).foregroundStyle(.secondary)
        }
    }
}
