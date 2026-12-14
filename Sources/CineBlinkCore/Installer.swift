import Foundation
import CryptoKit
import Darwin

/// ffmpeg, ffprobe (and ffplay for sound) are free programs CineBlink needs. They can be installed from inside the app,
/// without Terminal and without admin rights: static builds from ffmpeg.martin-riedl.de are downloaded, checked against
/// the published SHA-256 sum and put into ~/Library/Application Support/CineBlink/bin.
public enum ToolInstaller {

    /// Where the installer puts the programs (the user's own folder, nothing outside it is touched).
    public static var installDir: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("CineBlink/bin", isDirectory: true)
    }

    /// True on Apple Silicon, also when the app itself runs under Rosetta.
    public static var isAppleSilicon: Bool {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        return sysctlbyname("hw.optional.arm64", &value, &size, nil, 0) == 0 && value == 1
    }
    static var archName: String { isAppleSilicon ? "arm64" : "amd64" }

    /// Folders searched for the programs, in this order: bundled in the app, installed by the setup, Homebrew.
    public static var searchDirs: [String] {
        var dirs: [String] = []
        if let res = Bundle.main.resourceURL {
            dirs.append(res.appendingPathComponent("bin/\(archName)").path)
            dirs.append(res.appendingPathComponent("bin").path)
        }
        dirs.append(installDir.path)
        dirs += ["/opt/homebrew/bin", "/opt/homebrew/opt/ffmpeg-full/bin", "/usr/local/bin", "/usr/local/opt/ffmpeg-full/bin", "/usr/bin"]
        return dirs
    }

    public static func find(_ name: String) -> String? {
        for d in searchDirs {
            let p = d + "/" + name
            if FileManager.default.isExecutableFile(atPath: p) { return p }
        }
        return nil
    }

    /// What is available right now.
    public static func status() -> [(name: String, path: String?, required: Bool)] {
        [("ffmpeg", find("ffmpeg"), true), ("ffprobe", find("ffprobe"), true), ("ffplay", find("ffplay"), false)]
    }

    public static func uninstall() { try? FileManager.default.removeItem(at: installDir) }

    // MARK: Install

    /// Downloads and installs the programs. `progress` gets a fraction (0...1) and a short text.
    public static func install(sound: Bool, progress: @escaping @Sendable (Double, String) -> Void) async throws {
        let names = ["ffmpeg", "ffprobe"] + (sound ? ["ffplay"] : [])
        try FileManager.default.createDirectory(at: installDir, withIntermediateDirectories: true)
        for (i, tool) in names.enumerated() {
            let base = Double(i) / Double(names.count), share = 1.0 / Double(names.count)
            func report(_ f: Double, _ text: String) { progress(base + share * f, text) }

            report(0, "Downloading \(tool)…")
            let url = URL(string: "https://ffmpeg.martin-riedl.de/redirect/latest/macos/\(archName)/release/\(tool).zip")!
            let (zip, finalURL) = try await download(url) { f in report(f * 0.8, "Downloading \(tool)… \(Int(f * 100)) %") }
            defer { try? FileManager.default.removeItem(at: zip) }

            report(0.82, "Checking \(tool)…")
            try await verify(zip: zip, finalURL: finalURL, tool: tool)
            report(0.9, "Installing \(tool)…")
            try unpack(zip: zip, tool: tool)
            try await check(tool)
            if tool == "ffmpeg" {
                // subtitles need the libass filter; say so if this build lacks it
                let f = await runProcess(installDir.appendingPathComponent(tool).path, ["-hide_banner", "-filters"])
                let hasSubs = String(decoding: f.stdout, as: UTF8.self).contains(" subtitles ")
                report(1, hasSubs ? "ffmpeg is ready (with subtitle support)" : "ffmpeg is ready (without subtitle support)")
            } else {
                report(1, "\(tool) is ready")
            }
        }
        progress(1, "Done")
    }

    private static func verify(zip: URL, finalURL: URL, tool: String) async throws {
        // The build server publishes <file>.sha256 next to every download. If it cannot be fetched, carry on without it.
        guard let shaURL = URL(string: finalURL.absoluteString + ".sha256"),
              let (data, resp) = try? await URLSession.shared.data(from: shaURL),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let text = String(data: data, encoding: .utf8) else { return }
        let published = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(64)).lowercased()
        guard published.count == 64 else { return }
        if try sha256(of: zip) != published {
            throw EngineError("The download of \(tool) is damaged (its checksum does not match). Please try again.")
        }
    }

    private static func sha256(of file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = try handle.read(upToCount: 1 << 20) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func unpack(zip: URL, tool: String) throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("cineblink-unpack-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        p.arguments = ["-x", "-k", zip.path, tmp.path]
        try p.run(); p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw EngineError("Could not unpack \(tool).") }
        let all = (FileManager.default.enumerator(at: tmp, includingPropertiesForKeys: nil)?.allObjects as? [URL]) ?? []
        guard let src = all.first(where: { $0.lastPathComponent == tool }) else {
            throw EngineError("\(tool) was not found in the download.")
        }
        let dest = installDir.appendingPathComponent(tool)
        try? FileManager.default.removeItem(at: dest)
        try FileManager.default.moveItem(at: src, to: dest)
        chmod(dest.path, 0o755)
        removexattr(dest.path, "com.apple.quarantine", 0)      // downloaded files should not carry the Gatekeeper flag
    }

    private static func check(_ tool: String) async throws {
        let r = await runProcess(installDir.appendingPathComponent(tool).path, ["-version"])
        guard r.status == 0 else {
            throw EngineError("\(tool) was installed but cannot be started on this Mac (exit code \(r.status)).")
        }
    }

    // MARK: Download with progress

    private final class Loader: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
        var onProgress: ((Double) -> Void)?
        var continuation: CheckedContinuation<(URL, URL), Error>?

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytes: Int64,
                        totalBytesWritten written: Int64, totalBytesExpectedToWrite total: Int64) {
            if total > 0 { onProgress?(Double(written) / Double(total)) }
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
            // `location` disappears when this method returns, so the file is moved first
            let dest = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".zip")
            do {
                guard let http = downloadTask.response as? HTTPURLResponse, http.statusCode == 200 else {
                    let code = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0
                    throw EngineError("The download server answered with HTTP \(code).")
                }
                try FileManager.default.moveItem(at: location, to: dest)
                continuation?.resume(returning: (dest, http.url ?? downloadTask.originalRequest?.url ?? dest))
            } catch {
                continuation?.resume(throwing: error)
            }
            continuation = nil
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            if let error = error, let c = continuation { c.resume(throwing: error); continuation = nil }
        }
    }

    /// Returns the downloaded file and the address it finally came from (after redirects).
    private static func download(_ url: URL, progress: @escaping (Double) -> Void) async throws -> (URL, URL) {
        let loader = Loader()
        loader.onProgress = progress
        let session = URLSession(configuration: .ephemeral, delegate: loader, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        return try await withCheckedThrowingContinuation { cont in
            loader.continuation = cont
            session.downloadTask(with: url).resume()
        }
    }
}
