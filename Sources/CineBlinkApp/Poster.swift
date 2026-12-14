import SwiftUI
import AppKit
import CineBlinkCore

/// Posters from TMDB, kept on this Mac after the first download.
enum PosterStore {
    private static var dir: URL? {
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        let d = base.appendingPathComponent("CineBlink", isDirectory: true).appendingPathComponent("posters", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    static func image(path: String) async -> NSImage? {
        guard path.hasPrefix("/"), path.count < 80 else { return nil }
        let name = "w500-" + path.dropFirst().replacingOccurrences(of: "/", with: "_")
        let file = dir?.appendingPathComponent(name)
        if let file, let d = try? Data(contentsOf: file), let img = NSImage(data: d) { return img }
        guard let data = await downloadTMDBPoster(path: path), let img = NSImage(data: data) else { return nil }
        if let file { try? data.write(to: file, options: .atomic) }
        return img
    }
}

extension AppModel {
    /// Loads the picture of the chosen poster (from the cache, else from TMDB).
    func reloadPoster() {
        let path = credits.posterPath
        guard !path.isEmpty else { posterImage = nil; return }
        Task {
            let img = await PosterStore.image(path: path)
            if credits.posterPath == path { posterImage = img }
        }
    }

    /// The next (+1) or the previous (−1) poster of the film.
    func stepPoster(_ d: Int) {
        let list = credits.posters
        guard list.count > 1 else { return }
        let i = list.firstIndex(of: credits.posterPath) ?? 0
        credits.posterPath = list[(i + d + list.count) % list.count]
        reloadPoster()
    }

    var posterCGImage: CGImage? { posterImage?.cgImage(forProposedRect: nil, context: nil, hints: nil) }
}

/// A poster with rounded corners, or nothing without one.
struct PosterView: View {
    let image: NSImage?
    var width: CGFloat
    var body: some View {
        if let image {
            Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
                .frame(width: width)
                .clipShape(RoundedRectangle(cornerRadius: 3))
                .shadow(color: .black.opacity(0.5), radius: 3, y: 1)
        }
    }
}
