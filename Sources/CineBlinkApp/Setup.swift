import SwiftUI
import AppKit
import CineBlinkCore

/// Shown on the first start (and whenever ffmpeg is missing): installs what CineBlink needs, without Terminal.
struct SetupView: View {
    @EnvironmentObject var model: AppModel

    private var sizeText: String { ToolInstaller.isAppleSilicon ? "about 60 MB" : "about 70 MB" }
    private var missing: Bool { model.toolStatus.contains { $0.required && $0.path == nil } }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 56, height: 56)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Welcome to CineBlink").font(.title2.bold())
                    Text(missing ? "One more step before you start" : "Everything CineBlink needs is installed")
                        .foregroundStyle(.secondary)
                }
            }

            Text("CineBlink reads films with ffmpeg, a free program that is not on this Mac yet. CineBlink can download and set it up for you: no Terminal, no password, and nothing outside your own user folder.")
                .fixedSize(horizontal: false, vertical: true)

            GroupBox {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(model.toolStatus.filter { $0.required }) { t in      // sound no longer needs ffplay
                        HStack(spacing: 8) {
                            Image(systemName: t.path != nil ? "checkmark.circle.fill"
                                  : (t.required ? "xmark.circle.fill" : "minus.circle"))
                                .foregroundColor(t.path != nil ? .green : (t.required ? .red : .secondary))
                            Text(t.name).bold()
                            Text(t.required ? "needed" : "optional – sound while playing").foregroundStyle(.secondary)
                            Spacer()
                            Text(t.path != nil ? "found" : "missing").foregroundStyle(.secondary)
                        }
                    }
                }.padding(4)
            }

            if let p = model.setupProgress {
                ProgressView(value: p)
                Text(model.setupText).font(.caption).foregroundStyle(.secondary)
            }
            if let e = model.setupError {
                Text(e).font(.caption).foregroundColor(.red).fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Button("Quit") { NSApp.terminate(nil) }
                Button("Check again") { model.checkTools() }
                    .help("Use this if you installed ffmpeg another way, for example with Homebrew.")
                Spacer()
                if !missing {
                    Button("Close") { model.needsSetup = false }
                }
                Button(missing ? "Install automatically (\(sizeText))" : "Reinstall") { model.installTools(sound: false) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.setupProgress != nil)
            }

            Text("The download comes from ffmpeg.martin-riedl.de (free static builds, checked against their published SHA-256 sum) and needs an internet connection. To remove it again, delete the folder ~/Library/Application Support/CineBlink.")
                .font(.caption2).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(22)
        .frame(width: 540)
    }
}
