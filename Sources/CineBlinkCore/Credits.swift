import Foundation

/// Film credits that are printed on the PDF contact sheet.
public struct FilmCredits: Equatable {
    public var title = "", year = "", director = "", dop = "", editor = "", lenses = "", composer = ""
    public var posterPath = ""           // the chosen poster on TMDB (e.g. "/abc.jpg")
    public var posters: [String] = []    // all posters TMDB knows for the film, the usual one first
    public init() {}

    /// One line per entry, empty entries are left out.
    public var lines: [String] {
        var out: [String] = []
        if !title.trimmingCharacters(in: .whitespaces).isEmpty { out.append(title) }
        if !year.trimmingCharacters(in: .whitespaces).isEmpty { out.append(year) }
        if !director.trimmingCharacters(in: .whitespaces).isEmpty { out.append("Director: \(director)") }
        if !dop.trimmingCharacters(in: .whitespaces).isEmpty { out.append("DOP: \(dop)") }
        if !editor.trimmingCharacters(in: .whitespaces).isEmpty { out.append("Editor: \(editor)") }
        if !composer.trimmingCharacters(in: .whitespaces).isEmpty { out.append("Composer: \(composer)") }
        if !lenses.trimmingCharacters(in: .whitespaces).isEmpty { out.append("Lenses: \(lenses)") }
        return out
    }
}

// MARK: - File name → title / year

/// "An.Extraordinary.Person.2013.1080p.WEB-DL.AAC.2.0.H264-GROUP.mkv" → ("An Extraordinary Person", "2013")
public func parseFilmName(_ filename: String) -> (title: String, year: String) {
    let base = (filename as NSString).deletingPathExtension
    let cleaned = base.replacingOccurrences(of: ".", with: " ").replacingOccurrences(of: "_", with: " ")
    let tokens = cleaned.split(separator: " ").map(String.init)
    let tags = try! NSRegularExpression(
        pattern: "^(2160p|1080p|1080i|720p|576p|480p|4k|uhd|web-dl|webdl|webrip|web|bluray|blu-ray|bdrip|brrip|dvdrip|hdtv|hdrip|remux|x264|x265|h264|h265|hevc|avc|aac.*|ac3|dts.*|dd5.*)$",
        options: [.caseInsensitive])
    func isTag(_ t: String) -> Bool {
        tags.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) != nil
    }
    func bare(_ t: String) -> String { t.trimmingCharacters(in: CharacterSet(charactersIn: "()[]")) }
    func isYear(_ t: String) -> Bool {
        let b = bare(t)
        return b.count == 4 && (b.hasPrefix("19") || b.hasPrefix("20")) && Int(b) != nil
    }
    let tagIdx = tokens.firstIndex(where: isTag) ?? tokens.count
    if tagIdx > 1, let y = (1..<tagIdx).last(where: { isYear(tokens[$0]) }) {
        return (tokens[0..<y].joined(separator: " "), bare(tokens[y]))
    }
    return (tokens[0..<tagIdx].joined(separator: " "), "")
}

// MARK: - Wikidata lookup (no account or API key needed)

private let wikidataAPI = "https://www.wikidata.org/w/api.php"
private let clientName = "CineBlink/1.0 (film still tool)"

private func wikidata(_ query: [String: String]) async throws -> [String: Any] {
    var comps = URLComponents(string: wikidataAPI)!
    comps.queryItems = query.merging(["format": "json"]) { a, _ in a }.map { URLQueryItem(name: $0.key, value: $0.value) }
    var req = URLRequest(url: comps.url!)
    req.setValue(clientName, forHTTPHeaderField: "User-Agent")
    req.timeoutInterval = 20
    let (data, resp) = try await URLSession.shared.data(for: req)
    if let http = resp as? HTTPURLResponse {
        if http.statusCode == 429 { throw EngineError("Wikidata is busy right now – try again in a minute.") }
        if http.statusCode != 200 { throw EngineError("Wikidata answered with HTTP \(http.statusCode).") }
    }
    guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
        throw EngineError("Unexpected answer from Wikidata.")
    }
    return json
}

private func entityIDs(_ claims: [String: Any], _ property: String) -> [String] {
    guard let list = claims[property] as? [[String: Any]] else { return [] }
    return list.compactMap { c in
        ((((c["mainsnak"] as? [String: Any])?["datavalue"] as? [String: Any])?["value"]) as? [String: Any])?["id"] as? String
    }
}

private func firstYear(_ claims: [String: Any]) -> String? {
    guard let list = claims["P577"] as? [[String: Any]] else { return nil }
    for c in list {
        if let v = (((c["mainsnak"] as? [String: Any])?["datavalue"] as? [String: Any])?["value"]) as? [String: Any],
           let t = v["time"] as? String {
            let digits = t.drop { $0 == "+" || $0 == "-" }.prefix(4)
            if digits.count == 4 { return String(digits) }
        }
    }
    return nil
}

/// Looks the film up on Wikidata and returns title, year, director (P57), director of photography (P344) and film editor (P1040).
/// Fields Wikidata does not know stay empty.
public func lookupCredits(title: String, year: String) async throws -> FilmCredits {
    let search = title.trimmingCharacters(in: .whitespaces)
    guard !search.isEmpty else { throw EngineError("Enter a film title first.") }

    // 1. find the film item: description must say "film", prefer the one that mentions the year
    let found = try await wikidata(["action": "wbsearchentities", "search": search, "language": "en",
                                    "uselang": "en", "type": "item", "limit": "20"])
    let hits = (found["search"] as? [[String: Any]]) ?? []
    let films = hits.filter { ((($0["description"] as? String) ?? "").lowercased()).contains("film") }
    let pick = films.first(where: { !year.isEmpty && (($0["description"] as? String) ?? "").contains(year) })
        ?? films.first
    guard let id = pick?["id"] as? String else { throw EngineError("No film named “\(search)” found on Wikidata.") }

    // 2. its claims
    let ent = try await wikidata(["action": "wbgetentities", "ids": id, "props": "claims|labels",
                                  "languages": "en"])
    guard let item = (ent["entities"] as? [String: Any])?[id] as? [String: Any] else {
        throw EngineError("Wikidata returned no data for this film.")
    }
    let claims = (item["claims"] as? [String: Any]) ?? [:]
    let directors = entityIDs(claims, "P57"), dops = entityIDs(claims, "P344"), editors = entityIDs(claims, "P1040")

    // 3. names of the people
    var names: [String: String] = [:]
    let ids = Array(Set(directors + dops + editors))
    if !ids.isEmpty {
        let people = try await wikidata(["action": "wbgetentities", "ids": ids.joined(separator: "|"),
                                         "props": "labels", "languages": "en|mul|fr|de|es|it"])
        for (pid, value) in (people["entities"] as? [String: Any]) ?? [:] {
            let labels = ((value as? [String: Any])?["labels"] as? [String: Any]) ?? [:]
            for lang in ["en", "mul", "fr", "de", "es", "it"] {
                if let l = (labels[lang] as? [String: Any])?["value"] as? String { names[pid] = l; break }
            }
        }
    }

    var out = FilmCredits()
    out.title = (((item["labels"] as? [String: Any])?["en"] as? [String: Any])?["value"] as? String) ?? search
    out.year = firstYear(claims) ?? year
    out.director = directors.compactMap { names[$0] }.joined(separator: ", ")
    out.dop = dops.compactMap { names[$0] }.joined(separator: ", ")
    out.editor = editors.compactMap { names[$0] }.joined(separator: ", ")
    return out
}


// MARK: - TMDB lookup (needs the free read-access token of a themoviedb.org account)

private func tmdb(_ path: String, _ query: [String: String], token: String) async throws -> [String: Any] {
    var comps = URLComponents(string: "https://api.themoviedb.org/3" + path)!
    comps.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
    var req = URLRequest(url: comps.url!)
    req.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
    req.setValue("application/json", forHTTPHeaderField: "Accept")
    req.timeoutInterval = 20
    let (data, resp) = try await URLSession.shared.data(for: req)
    if let http = resp as? HTTPURLResponse {
        if http.statusCode == 401 { throw EngineError("TMDB did not accept the token – check it in the credits window.") }
        if http.statusCode == 429 { throw EngineError("TMDB is busy right now – try again in a minute.") }
        if http.statusCode != 200 { throw EngineError("TMDB answered with HTTP \(http.statusCode).") }
    }
    guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
        throw EngineError("Unexpected answer from TMDB.")
    }
    return json
}

/// Looks the film up on TMDB: title, year, director, director of photography, editor and composer.
/// Only the title and the year are sent. Fields TMDB does not know stay empty.
public func lookupCreditsTMDB(title: String, year: String, token: String) async throws -> FilmCredits {
    let search = title.trimmingCharacters(in: .whitespaces)
    guard !search.isEmpty else { throw EngineError("Enter a film title first.") }
    let tok = token.trimmingCharacters(in: .whitespacesAndNewlines)

    var results: [[String: Any]] = []
    if !year.isEmpty {
        results = ((try await tmdb("/search/movie", ["query": search, "year": year, "include_adult": "false"], token: tok))["results"] as? [[String: Any]]) ?? []
    }
    if results.isEmpty {
        results = ((try await tmdb("/search/movie", ["query": search, "include_adult": "false"], token: tok))["results"] as? [[String: Any]]) ?? []
    }
    // the first hit whose release year fits, else the first hit
    func releaseYear(_ r: [String: Any]) -> String { String(((r["release_date"] as? String) ?? "").prefix(4)) }
    let pick = results.first(where: { !year.isEmpty && releaseYear($0) == year }) ?? results.first
    guard let film = pick, let id = film["id"] as? Int else { throw EngineError("No film named “\(search)” found on TMDB.") }

    let cr = try await tmdb("/movie/\(id)/credits", [:], token: tok)
    let crew = (cr["crew"] as? [[String: Any]]) ?? []
    func names(_ jobs: [String]) -> String {
        var seen = Set<String>(), out: [String] = []
        for j in jobs {
            for c in crew where (c["job"] as? String) == j {
                if let n = c["name"] as? String, seen.insert(n).inserted { out.append(n) }
            }
        }
        return out.joined(separator: ", ")
    }
    var out = FilmCredits()
    out.title = (film["title"] as? String) ?? search
    out.year = releaseYear(film).isEmpty ? year : releaseYear(film)
    out.director = names(["Director"])
    out.dop = names(["Director of Photography"])
    out.editor = names(["Editor"])
    out.composer = names(["Original Music Composer", "Composer", "Music"])

    // the posters: the film's own first, then the others (English or without text)
    var posters: [String] = []
    if let p = film["poster_path"] as? String { posters.append(p) }
    if let im = try? await tmdb("/movie/\(id)/images", ["include_image_language": "en,null"], token: tok),
       let list = im["posters"] as? [[String: Any]] {
        for item in list { if let p = item["file_path"] as? String, !posters.contains(p) { posters.append(p) } }
    }
    out.posters = Array(posters.prefix(15))
    out.posterPath = out.posters.first ?? ""
    return out
}


/// One poster picture from TMDB (no token needed for the picture itself). `size` is w342, w500 or w780.
public func downloadTMDBPoster(path: String, size: String = "w500") async -> Data? {
    guard path.hasPrefix("/"), let url = URL(string: "https://image.tmdb.org/t/p/\(size)\(path)") else { return nil }
    var req = URLRequest(url: url)
    req.timeoutInterval = 30
    guard let (data, resp) = try? await URLSession.shared.data(for: req),
          (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
    return data
}
