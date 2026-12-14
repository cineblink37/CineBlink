import AppKit

/// Asks GitHub whether a newer release exists. Sends nothing but the request itself (no film, no personal data).
enum UpdateCheck {
    static let repo = "cineblink37/CineBlink"
    static var current: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "1.25"
    }

    /// "v1.30" > "1.25": compare the numbers part by part.
    static func isNewer(_ latest: String, than current: String) -> Bool {
        func parts(_ s: String) -> [Int] {
            s.trimmingCharacters(in: CharacterSet(charactersIn: "vV "))
                .split(whereSeparator: { !$0.isNumber }).map { Int($0) ?? 0 }
        }
        let a = parts(latest), b = parts(current)
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0, y = i < b.count ? b[i] : 0
            if x != y { return x > y }
        }
        return false
    }

    static var didStartupCheck = false

    /// silent: at startup, say something only when a newer version exists.
    static func run(silent: Bool = false) {
        if silent { if didStartupCheck { return }; didStartupCheck = true }
        var req = URLRequest(url: URL(string: "https://api.github.com/repos/\(repo)/releases/latest")!)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("CineBlink", forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 15
        URLSession.shared.dataTask(with: req) { data, response, _ in
            var tag: String?, page: String?
            if let data, let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                tag = json["tag_name"] as? String
                page = json["html_url"] as? String
            }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            DispatchQueue.main.async { show(tag: tag, page: page, status: status, silent: silent) }
        }.resume()
    }

    private static func show(tag: String?, page: String?, status: Int, silent: Bool) {
        if silent && !(tag.map { isNewer($0, than: current) } ?? false) { return }
        let alert = NSAlert()
        let home = URL(string: "https://github.com/\(repo)")!
        if let tag {
            if isNewer(tag, than: current) {
                alert.messageText = "CineBlink \(tag.trimmingCharacters(in: CharacterSet(charactersIn: "vV "))) is available"
                alert.informativeText = "You have version \(current)."
                alert.addButton(withTitle: "Open Download Page")
                alert.addButton(withTitle: "Later")
                NSApp.activate(ignoringOtherApps: true)
                if alert.runModal() == .alertFirstButtonReturn {
                    NSWorkspace.shared.open(page.flatMap(URL.init(string:)) ?? home)
                }
                return
            }
            alert.messageText = "CineBlink is up to date"
            alert.informativeText = "You have version \(current), the newest one."
        } else if status == 404 {
            alert.messageText = "No release published yet"
            alert.informativeText = "You have version \(current). Updates will appear at github.com/\(repo)."
        } else {
            alert.messageText = "Could not check for updates"
            alert.informativeText = "Please check your internet connection, or look at github.com/\(repo)."
        }
        alert.addButton(withTitle: "OK")
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }
}
