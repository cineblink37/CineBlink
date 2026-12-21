# CineBlink
The complete tool for film analysis and understanding shotlists and editing. Find your introduction here:
**Website:** [www.2zu1film.com/cineblink](https://www.2zu1film.com/cineblink)

## Build
    brew install ffmpeg
    ./make_app.sh && open CineBlink.app          # GUI app (with icon)
    swift run CineBlinkApp                       # GUI without bundle
    swift run -c release cineblink film.mkv out/ --threshold 0.05 --coverage 0.25 --spike 4 --min-gap 0.3

## Keys
- ← → previous / next shot, ↑ ↓ previous / next row
- ⇧ + arrows extend the marking, ⇧-click marks a range, ⌘-click adds a single shot
- Space / Delete toggles all marked shots for export
- ⌘A select all, ⇧⌘A deselect all, ⌘↩ export

## Output
`<film name>_<HH-MM-SS-FF>.png|jpg`, PNG is 16-bit for 10-bit+ sources.

## Scrubber window
Click an image in the detail pane (or double-click a thumbnail) to open a window where you can move through the film:
slider (±5 s / ±30 s / ±2 min / whole film), ← → = 1 frame (⇧ = 10), ↑ ↓ = previous / next cut, Esc = close.
"Add as shot" puts the exact frame into the shot list, "Export frame" saves it straight away.

## Player
In the scrubber window: ▶ Play / ⏸ Pause (Space) plays the film from the current frame (video at 960 px, real time).
Sound is decoded by ffmpeg and played by the macOS audio engine, started together with the first picture (fine-tune with Settings ▸ Playback ▸ Sound offset). Moving the slider or stepping frames pauses playback.

## PDF contact sheet
Output → "PDF contact sheet (A4 landscape)": black background, 56 frames per page (8 per row, 7 rows, 8 pt black gap between the rows), frames edge to edge like a strip of negatives

"With edits" exports every cut as a before | after pair instead (28 cuts per page, a 4 pt gap separates the cuts).

## Credits on the PDF
With "Output → PDF" a row appears with Title / Year / Director / DOP. Title and year are taken from the file name,
"Look up online" asks Wikidata (title and year are the only data sent) for year, director and director of photography.
The four entries are printed in white Helvetica, bottom right on every page, one per line. All fields can be edited by hand.

## App icon
`Resources/AppIcon.icns` is a full-bleed square (macOS 26 rounds it itself). `Resources/AppIcon_rounded.icns` is the same
artwork pre-rounded with a transparent margin and shadow, for macOS 15 and older: copy it over `AppIcon.icns` before `./make_app.sh`.

## Shot check (timecodes, holes)
"Check shots…" lists every shot with its first and last frame as timecode (HH:MM:SS:FF) and its length, and checks that
the analysis covered the whole file, that the frame times come from the file itself, that the frame spacing is regular and
that every shot ends exactly one frame before the next one begins. Shots longer than N seconds are flagged. Select one to see
the changes the analysis saw inside it but did not accept as a cut, with the filter that turned each one down
("Add as cut" makes it a cut). Report: "Copy report" / "Save CSV…".

The scrubber shows the current shot by default ("This shot"): the slider runs from its first to its last frame, so the left end
of a shot is exactly one frame after the right end of the previous one. The strip above the slider shows the whole film
(blue = cuts, red = long shots).

The analysis measures changes relative to how bright each frame is (dark films) and reads every frame's real timestamp.
Defaults: change 0.05, area 0.25, spike 4 – cuts between shots that share a big sky or wall change only part of the frame.

## Speed
The analysis decodes every frame once. Before it starts, a few hundred frames are decoded with the Mac's hardware decoder
(VideoToolbox) and in software, and the faster way is used (hardware decoding is often slower: one thread, every frame copied back).
Menu Shots → "Allow hardware decoding" switches the test off. The shots found so far appear while it runs, the status line shows speed and
remaining time, and the finished result is saved (~/Library/Caches/CineBlink) so the same film opens instantly next time;
"Re-analyze" (⌘R) runs it again.

## Timeline zoom
The strip above the scrubber slider can be zoomed: pinch or scroll up/down (zooms around the cursor), swipe sideways to move,
`+` / `−` / `0` (in the scrubber window), or the buttons ("This shot" zooms to the current shot). When zoomed, shots are numbered,
a ruler shows the time, hovering shows the timecode under the cursor, and the thin bar on top shows which part of the film is visible
(click or drag it to move).

## Scopes
In the scrubber window, **Scopes** (or key S) opens a window of its own with one scope at a time, switched at the top:
**Parade** (red, green, blue side by side), **Waveform** (the three colours on top of each other), **Vectorscope** (hue around the circle,
colour strength from the centre, with the six colour targets at 75 %) and **Histogram** (red, green, blue). It follows the picture of the
scrubber, also while playing. The scale is 0 to 1023. The scopes are drawn from the picture CineBlink shows (8 bit, sRGB), so they show
the shape of the signal but are not a replacement for the 10 bit scopes of a grading application, especially for log or HDR material.

## Browser follows the scrubber
While the scrubber is open, the shot at the playhead is marked "now" in the browser and scrolled into view; "Select in browser"
selects it (Before / After in the detail pane). A plain click on a still in the browser moves the open scrubber to that shot,
so the film can be checked shot by shot without closing and reopening the scrubber.

## Long shots
Long shots are coloured gradually on the timeline and in the shot check: a soft amber just above the limit, redder and stronger
the longer the shot. The limit is set from the film (four times the median shot length, 20–90 s); change it in the shot check.

## Installer (DMG) and first start
**Build the installer** (on a Mac, once): double-click `Build-Installer.command` (or `bash make_dmg.sh`). It builds the app for Apple Silicon
and Intel and writes `dist/CineBlink-1.2.dmg`: a classic disk image with CineBlink and an Applications shortcut.
It asks whether ffmpeg should be put inside the app (about 200 MB bigger, works without internet).
Optional environment variables: `VERSION`, `BUNDLE_FFMPEG=1`, `SIGN_IDENTITY` and `NOTARY_PROFILE` (Apple Developer ID).

**On the other Mac:** open the DMG, drag CineBlink into Applications, open it. Because the app is not signed with an Apple Developer ID,
macOS blocks the first start: open System Settings › Privacy & Security and click "Open Anyway" (macOS 15 and later; earlier:
right-click › Open). After that CineBlink checks for ffmpeg and, if it is missing, offers to download and set it up
(Install automatically): no Terminal, no password. The programs go to `~/Library/Application Support/CineBlink/bin`
(delete the folder to remove them). Menu Shots › "Set Up ffmpeg…" opens the setup again.
CineBlink looks for ffmpeg in this order: inside the app, the folder above, Homebrew.

## Film strip and colour strip
Switch "Browser | Film strip" above the shots. The film strip shows every cut side by side without gaps on black, like strips of
negatives, so the film can be read in continuity: colour, light and rhythm from shot to shot. The slider sets the frame size
(the columns follow), "Montage" shows every cut as two frames next to each other (as in the PDF), "Detail pane"
opens Before / After of the selected shot. Hover shows shot number and timecode; click selects (and moves an open scrubber),
double-click opens the scrubber; excluded shots are dimmed; the shot at the scrubber's playhead has an orange bar.

The colour strip above it shows the average colour of every shot over the whole film (width = length of the shot).
Click or drag on it to go to a shot. The colours come from the analysis, so a film analysed with an earlier version is analysed
once more when it is opened.

## Quick export of one shot
Hover a frame (browser or film strip) and click the small export button: only that shot's still is saved to the output folder, in the
chosen image format (a PDF choice gives PNG). Right-click gives more: export the Before frame, Before + After, take the shot in or out of
the export, open it in the scrubber. The film strip never dims a frame: every frame chosen for export gets a light grey bar under it. Nothing is chosen at the start (so nothing is marked); choose with the checkmark in the browser, Space, ⇧/⌘-click ranges, or Select All. Export, the PDF and the quick-export menu work on what is chosen.
In Montage mode every cut is a unit of two frames and a black gap separates it from the next cut.

## Time display
All film times in the app are timecodes in frames, HH:MM:SS:FF (scrubber, browser, film strip, shot check, report, ruler),
shot lengths too; the "Min. gap" slider counts frames. No milliseconds anywhere. (File names already used the same timecode.)

## Help
The "?" next to the sliders (and Help > CineBlink Help) opens a page that explains Change, Area, Spike and Min. gap, where to read the values,
why a jump cut between two takes counts as a cut, how to check a single still (Offset 0, frame-by-frame scrubbing, using the sliders as a test)
and what to try for typical problems.

## Defaults and film info
The film strip is the first view and opens by default (Browser is the second). Offset is 0 frames by default, so a still is the first frame of the new shot.
The film info line shows pixels and picture shape, e.g. "1920×1080 · 1.78:1 (16:9)" (pixel aspect ratio included for anamorphic files), then frame rate, bit depth and colour.

## Player keys (J K L)
In the scrubber window: **L** plays forward, **J** plays backward, **K** stops; press **L** or **J** again while playing for 2×, 4×, 8×
(the label next to the Play button shows direction and speed). The other key turns around at normal speed. Space still plays / pauses.
Sound plays only forward at normal speed. Fast playback shows every 2nd / 4th / 8th frame at the film's frame rate.
Backward playback decodes short pieces before the playhead and shows them in reverse while the next piece is prepared;
on films with very long GOPs or at high resolution it can stutter a little.

The film info line (top right) reads: picture shape, frame rate, pixel size, bit depth, colour.

## Projects
**Save Project** (⌘S, or the button next to Open Film) writes a small `.cineblink` file: the film, what you selected for export, the cuts you added
by hand (scrubber "Add as shot", shot check "Add as cut"), the slider values, offset, view, output format and folder, and the credits.
**Open Project** (⇧⌘O) opens it again and the film opens with the selection in place; a double-click on the file in Finder does the same.
After the first save every change of the selection is saved automatically a moment later. The selection is stored by film time, so it still
fits after the film has been analysed again. If the film has moved, CineBlink looks next to the project file and otherwise asks where it is.

**Only selected** (next to the view switch) shows only the shots you have selected, in the film strip and in the browser, so you see what you like.

## Camera movement (static or moving) and qualifying shots
The analysis measures, for every frame, how much the picture changes in its four corners (a person in the middle does not affect them). Per shot, if the corners that have detail do not move (at most one may be covered), the shot is **Static** (tripod); otherwise **Moving**
(rules in the help). The class shows in the browser, in the film strip (hover), in the detail pane (with the measured numbers), in the shot check
and in its report. It can be set by hand per shot (detail pane or right-click ▸ Camera; ✎ marks your choice; it is saved in the project), and the
**Camera** menu above the shots lists only the shots with the movements you tick.
Films analysed with an earlier version are analysed once more, because the motion is measured during the analysis.


## Favorites
In the scrub window, **Favorite still** keeps the exact frame as a favorite. A favorite is not a shot: it does not change the shot list.
The **Favorites** button next to Scrub (darker) shows them all. Double-click opens one in the scrub window; hovering shows
buttons to save it or remove it; **Export favourites** saves all of them in the original resolution (never scaled), as PNG or JPEG like the other stills.
Favourites are saved in the project. The basic cut setting is now Sensitive (Spike 1.2); Regular (Spike 4.0) is a button in Settings.


## CineMusic (prototype, second program)
`./make_music_app.sh` builds `CineMusic.app` from the same project (it reuses CineBlink's film reading and cut detection).
It shows where music plays in a film: the loudness over the whole film (orange where music plays), how sure the sound classifier
is, and every shot coloured by how much music it contains. The music is recognised with macOS's built-in sound classifier
(SoundAnalysis), so nothing is downloaded. Score and music from the scene (a radio, a band in the picture) cannot be told apart.
"Music above", "Minimum length" and "Close gaps up to" adjust how the confidence becomes passages; "Export passages…" writes a CSV.

## Music in CineBlink

The scrub window has a **Music** button: a lane under the timeline shows the loudness of the sound and the passages with music (read after the cuts, cached). The filter **All | Static | Moving | Music** greys out the shots that do not match instead of removing them. Limits: Settings ▸ Music. CineMusic remains as a separate prototype target; both share `Music.swift` in CineBlinkCore.
