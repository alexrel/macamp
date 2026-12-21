import AppKit

// Art Info: who is playing. The artist of the current song is found on MusicBrainz (by the song, so that one of many
// bands called Air is the right one), with the genres and albums there and the start of the Wikipedia article.
// Nothing is asked while the window is closed; answers are kept in the cache folder.

enum Constants {
    static let windowID = "artinfo"
    static let windowTitle = "Art Info"
    static let windowHeight = 319
    static let userAgent = "MacAmp-ArtInfo/1.0 ( https://github.com/alexrel/macamp )"
    static let musicBrainz = "https://musicbrainz.org/ws/2/"
    static let wikidata = "https://www.wikidata.org/w/api.php"
    static let requestGap: TimeInterval = 1.1 // MusicBrainz allows one request a second
    static let retryDelay: TimeInterval = 3 // then 6, 9...: MusicBrainz answers 503 while it is busy
    static let attempts = 5
    static let requestTimeout: TimeInterval = 20
    static let maxResponseBytes = 8 << 20
    /// Skipping through tracks asks nothing
    static let settleDelay: TimeInterval = 1
    static let minScore = 90
    static let genres = 5
    static let maxAlbums = 100 // MusicBrainz's page
    /// The window's list inside its frame and scroll bar, less the text's margins, and the font its lines are measured in
    static let textWidth: CGFloat = 226
    static let fontSize = 10
    static let measureFont = NSFont(name: "Arial", size: CGFloat(fontSize) - 1) ?? .systemFont(ofSize: CGFloat(fontSize) - 1)
    static let cacheFile = "artists.json"
    static let cacheDays: TimeInterval = 30
    static let cachedArtists = 300
    static let day: TimeInterval = 86_400
    static let credit = "MusicBrainz; Wikipedia, CC BY-SA 4.0"
}

struct Failure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

private final class Output: @unchecked Sendable {
    private let lock = NSLock()

    func send(_ object: [String: Any]) {
        guard JSONSerialization.isValidJSONObject(object),
              var data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return }
        data.append(0x0a)
        lock.lock()
        FileHandle.standardOutput.write(data)
        lock.unlock()
    }
}

// MARK: - What is shown

struct Album: Codable, Equatable {
    var title: String
    var year: String
    var soundtrack: Bool
}

struct Artist: Codable, Equatable {
    var id: String
    var name: String
    /// "French band", what tells namesakes apart
    var note = ""
    var place = ""
    var years = ""
    var genres: [String] = []
    var albums: [Album] = []
    var text = ""
    var wikiLanguage = ""
    var wikiTitle = ""
    var fetched = Date()

    var page: URL? { UUID(uuidString: id).flatMap { URL(string: "https://musicbrainz.org/artist/\($0.uuidString.lowercased())") } }

    var article: URL? {
        guard !wikiTitle.isEmpty, let title = Wikipedia.path(wikiTitle) else { return nil }
        return URL(string: "https://\(wikiLanguage).wikipedia.org/wiki/\(title)")
    }

    /// The window's lines; `playlist` counts the artist's songs there by album (normalized names)
    func lines(playlist: [String: Int]) -> [String] {
        var lines = [name]
        let facts = [note, place, years].filter { !$0.isEmpty }.joined(separator: ", ")
        lines += wrap(facts) + wrap(genres.joined(separator: ", "))
        if !text.isEmpty { lines += [""] + wrap(text) }
        if !albums.isEmpty {
            lines += ["", "Albums"] + albums.map { album in
                let count = playlist[normalize(album.title)] ?? 0
                return "\(album.year)  \(album.title)" + (album.soundtrack ? " (soundtrack)" : "") + (count > 0 ? "  [\(count) in the playlist]" : "")
            }
        }
        return lines + ["", Constants.credit]
    }
}

/// Letters and digits only, case and accents folded, "(Remastered)" and "[Live]" parts dropped
func normalize(_ text: String) -> String {
    let plain = text.replacingOccurrences(of: #"\([^)]*\)|\[[^\]]*\]"#, with: "", options: .regularExpression)
        .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    return String(plain.filter { $0.isLetter || $0.isNumber })
}

/// Lines no wider than the window: MacAmp's lines don't wrap
func wrap(_ text: String) -> [String] {
    var lines: [String] = [], line = ""
    for word in text.split(whereSeparator: { " \n\t".contains($0) }).map(String.init) { // "10 000" has a space that holds it together
        let longer = line.isEmpty ? word : line + " " + word
        if line.isEmpty || (longer as NSString).size(withAttributes: [.font: Constants.measureFont]).width <= Constants.textWidth {
            line = longer
        } else {
            lines.append(line)
            line = word
        }
    }
    return line.isEmpty ? lines : lines + [line]
}

/// The playing song: who to look for, and the title that tells namesakes apart
struct Query: Equatable {
    var artist: String
    var title: String

    /// nil without an artist. "Band feat. Guest" is Band
    init?(_ fields: [String: Any]) {
        func text(_ key: String) -> String { (fields[key] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        artist = text("artist")
        title = text("title")
        if artist.isEmpty, let dash = title.range(of: " - ") { // an untagged file or a station: "Artist - Title"
            artist = title[..<dash.lowerBound].trimmingCharacters(in: .whitespaces)
            title = title[dash.upperBound...].trimmingCharacters(in: .whitespaces)
        }
        if let guest = artist.range(of: #"\s+[(\[]?(feat|ft|featuring)\b.*$"#, options: [.regularExpression, .caseInsensitive]) {
            artist.removeSubrange(guest)
        }
        guard !normalize(artist).isEmpty else { return nil }
    }
}

// MARK: - The web

/// One request at a time, a second apart, whichever song asked (MusicBrainz's rule)
private actor Web {
    static let shared = Web()
    private var next = Date.distantPast
    private let session = URLSession(configuration: .ephemeral)

    func json(_ url: URL) async throws -> [String: Any] {
        for attempt in 1...Constants.attempts {
            let start = max(next, Date())
            next = start.addingTimeInterval(Constants.requestGap)
            try await Task.sleep(for: .seconds(max(0, start.timeIntervalSinceNow)))
            var request = URLRequest(url: url, timeoutInterval: Constants.requestTimeout)
            request.setValue(Constants.userAgent, forHTTPHeaderField: "User-Agent")
            let (bytes, response) = try await session.bytes(for: request)
            defer { bytes.task.cancel() }
            let http = response as? HTTPURLResponse
            if http?.statusCode == 503, attempt < Constants.attempts {
                let asked = http?.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init) ?? 0
                try await Task.sleep(for: .seconds(max(asked, Constants.retryDelay * Double(attempt))))
                continue
            }
            let host = url.host ?? "The server"
            guard http?.statusCode == 200 else { throw Failure(http?.statusCode == 503 ? "\(host) is busy, try later." : "\(host) answered \(http?.statusCode ?? 0).") }
            var data = Data()
            for try await byte in bytes {
                guard data.count < Constants.maxResponseBytes else { throw Failure("\(host)'s answer is too big.") }
                data.append(byte)
            }
            return try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
        }
        throw Failure("MusicBrainz is busy, try later.")
    }
}

func address(_ base: String, _ query: [(String, String)]) -> URL? {
    var parts = URLComponents(string: base)
    parts?.queryItems = query.map { URLQueryItem(name: $0.0, value: $0.1) }
    let escaped = parts?.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
    parts?.percentEncodedQuery = escaped
    return parts?.url
}

enum MusicBrainz {
    private static func phrase(_ text: String) -> String {
        "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    static func songURL(_ query: Query) -> URL? {
        address(Constants.musicBrainz + "recording", [("query", "recording:\(phrase(query.title)) AND artist:\(phrase(query.artist))"), ("limit", "25"), ("fmt", "json")])
    }

    static func artistURL(_ query: Query) -> URL? {
        address(Constants.musicBrainz + "artist", [("query", "artist:\(phrase(query.artist))"), ("limit", "10"), ("fmt", "json")])
    }

    /// The id of the artist credited on the song under that name
    static func artist(ofSong answer: [String: Any], _ query: Query) -> String? {
        let wanted = normalize(query.artist)
        for song in answer["recordings"] as? [[String: Any]] ?? [] {
            for credit in song["artist-credit"] as? [[String: Any]] ?? [] {
                let artist = credit["artist"] as? [String: Any]
                let names = [credit["name"], artist?["name"]].compactMap { $0 as? String }.map(normalize)
                if names.contains(wanted), let id = valid(artist?["id"]) { return id }
            }
        }
        return nil
    }

    /// By name alone, when no such song is known: a sure match of the name or an alias
    static func artist(named answer: [String: Any], _ query: Query) -> String? {
        let wanted = normalize(query.artist)
        for artist in answer["artists"] as? [[String: Any]] ?? [] where (artist["score"] as? NSNumber)?.intValue ?? 0 >= Constants.minScore {
            let aliases = (artist["aliases"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
            if ([artist["name"] as? String ?? ""] + aliases).map(normalize).contains(wanted), let id = valid(artist["id"]) { return id }
        }
        return nil
    }

    /// An id goes into addresses: only a real one
    private static func valid(_ id: Any?) -> String? {
        (id as? String).flatMap { UUID(uuidString: $0) }?.uuidString.lowercased()
    }

    /// The artist's facts, and the Wikidata item that leads to the right article
    static func facts(_ answer: [String: Any], id: String) -> (Artist, wikidata: String?) {
        var artist = Artist(id: id, name: answer["name"] as? String ?? "")
        artist.note = answer["disambiguation"] as? String ?? ""
        artist.place = (answer["area"] as? [String: Any])?["name"] as? String ?? ""
        let life = answer["life-span"] as? [String: Any]
        let (begin, end) = (year(life?["begin"]), year(life?["end"]))
        artist.years = begin.isEmpty ? "" : begin + "-" + end
        artist.genres = (answer["genres"] as? [[String: Any]] ?? [])
            .compactMap { genre in (genre["name"] as? String).map { ($0, (genre["count"] as? NSNumber)?.intValue ?? 0) } }
            .sorted { ($1.1, $0.0) < ($0.1, $1.0) }.prefix(Constants.genres).map(\.0)
        let links = answer["relations"] as? [[String: Any]] ?? []
        let item = links.first { $0["type"] as? String == "wikidata" }.flatMap { ($0["url"] as? [String: Any])?["resource"] as? String }?
            .split(separator: "/").last.map(String.init)
        return (artist, item.flatMap { $0.range(of: #"^Q[0-9]+$"#, options: .regularExpression) == nil ? nil : $0 })
    }

    /// Studio albums and soundtracks by year; live records, compilations and undated ones would bury them
    static func albums(_ answer: [String: Any]) -> [Album] {
        (answer["release-groups"] as? [[String: Any]] ?? []).compactMap { group -> (String, Album)? in
            let kinds = group["secondary-types"] as? [String] ?? []
            let date = group["first-release-date"] as? String ?? ""
            guard group["primary-type"] as? String == "Album", kinds.isEmpty || kinds == ["Soundtrack"],
                  let title = group["title"] as? String, !year(date).isEmpty else { return nil }
            return (date, Album(title: title, year: year(date), soundtrack: !kinds.isEmpty))
        }
        .sorted { $0.0 < $1.0 }.map(\.1)
    }

    private static func year(_ date: Any?) -> String {
        let year = String((date as? String ?? "").prefix(4))
        return year.count == 4 && year.allSatisfy(\.isNumber) ? year : ""
    }
}

enum Wikipedia {
    /// English as MacAmp is, else the Mac's own languages
    static var languages: [String] {
        let own = Locale.preferredLanguages.compactMap { Locale(identifier: $0).language.languageCode?.identifier }
        return (["en"] + own).reduce(into: []) { if !$0.contains($1), $1.range(of: "^[a-z]{2,3}$", options: .regularExpression) != nil { $0.append($1) } }
    }

    static func linksURL(_ item: String, languages: [String]) -> URL? {
        address(Constants.wikidata, [("action", "wbgetentities"), ("ids", item), ("props", "sitelinks"),
                                     ("sitefilter", languages.map { $0 + "wiki" }.joined(separator: "|")), ("format", "json")])
    }

    static func article(_ answer: [String: Any], item: String, languages: [String]) -> (language: String, title: String)? {
        let links = ((answer["entities"] as? [String: Any])?[item] as? [String: Any])?["sitelinks"] as? [String: Any] ?? [:]
        for language in languages {
            if let title = (links[language + "wiki"] as? [String: Any])?["title"] as? String, !title.isEmpty { return (language, title) }
        }
        return nil
    }

    /// A title as one part of an address: AC/DC's slash too
    static func path(_ title: String) -> String? {
        title.replacingOccurrences(of: " ", with: "_").addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "_-.()")).intersection(CharacterSet(charactersIn: "\u{0}"..."\u{7F}")))
    }

    static func summaryURL(_ language: String, _ title: String) -> URL? {
        path(title).flatMap { URL(string: "https://\(language).wikipedia.org/api/rest_v1/page/summary/\($0)") }
    }

    static func text(_ answer: [String: Any]) -> String {
        answer["type"] as? String == "standard" ? answer["extract"] as? String ?? "" : ""
    }
}

enum Lookup {
    /// nil: MusicBrainz has no such artist. The article is an extra: without it `complete` is false and nothing is cached
    static func artist(_ query: Query) async throws -> (Artist, complete: Bool)? {
        var id: String?
        if !query.title.isEmpty, let url = MusicBrainz.songURL(query) { id = MusicBrainz.artist(ofSong: try await Web.shared.json(url), query) }
        if id == nil, let url = MusicBrainz.artistURL(query) { id = MusicBrainz.artist(named: try await Web.shared.json(url), query) }
        guard let id, let facts = address(Constants.musicBrainz + "artist/" + id, [("inc", "url-rels+genres"), ("fmt", "json")]).map(spaced),
              let groups = address(Constants.musicBrainz + "release-group", [("artist", id), ("type", "album"), ("limit", "\(Constants.maxAlbums)"), ("fmt", "json")])
        else { return nil }
        var (artist, item) = MusicBrainz.facts(try await Web.shared.json(facts), id: id)
        artist.albums = MusicBrainz.albums(try await Web.shared.json(groups))
        guard let item else { return (artist, true) }
        do {
            let languages = Wikipedia.languages
            guard let url = Wikipedia.linksURL(item, languages: languages),
                  let article = Wikipedia.article(try await Web.shared.json(url), item: item, languages: languages),
                  let summary = Wikipedia.summaryURL(article.language, article.title) else { return (artist, true) }
            artist.text = Wikipedia.text(try await Web.shared.json(summary))
            (artist.wikiLanguage, artist.wikiTitle) = (article.language, article.title)
        } catch is CancellationError { throw CancellationError() } catch { return (artist, false) }
        return (artist, true)
    }

    /// `inc` separates its values with a real +
    static func spaced(_ url: URL) -> URL { URL(string: url.absoluteString.replacingOccurrences(of: "%2B", with: "+")) ?? url }
}

// MARK: - Plug-in

private final class ArtInfoPlugin: @unchecked Sendable {
    private let output = Output()
    private let queue = DispatchQueue(label: "MacAmpArtInfo")
    private var offline = true
    private var shown = false
    private var playing: Query?
    private var playlist: [[String: Any]] = []
    private var artist: Artist?
    private var cache: [String: Artist] = [:]
    private var cacheFile: URL?
    private var asked: Query?
    private var task: Task<Void, Never>?

    func run() {
        while let line = readLine() {
            guard let data = line.data(using: .utf8),
                  let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let name = event["event"] as? String else { continue }
            if name == "quit" { break }
            queue.sync { handle(name, event) }
        }
        exit(0)
    }

    private func handle(_ name: String, _ event: [String: Any]) {
        switch name {
        case "hello":
            offline = event["offline"] as? Bool ?? true
            cacheFile = (event["cache"] as? String).map { URL(fileURLWithPath: $0, isDirectory: true).appendingPathComponent(Constants.cacheFile) }
            if let cacheFile, let data = try? Data(contentsOf: cacheFile) { cache = (try? JSONDecoder().decode([String: Artist].self, from: data)) ?? [:] }
            output.send(["cmd": "window", "id": Constants.windowID, "title": Constants.windowTitle, "height": Constants.windowHeight])
            output.send(["cmd": "window_style", "window": Constants.windowID, "size": Constants.fontSize, "align": "left"])
            output.send(["cmd": "window_controls", "window": Constants.windowID, "controls": [
                ["id": "wikipedia", "type": "button", "text": "Wikipedia", "enabled": false],
                ["id": "musicbrainz", "type": "button", "text": "MusicBrainz", "enabled": false],
                ["id": "status", "type": "label", "text": "", "bar": "bottom"],
            ]])
        case "settings":
            offline = event["offline"] as? Bool ?? offline
            update()
        case "track":
            playing = Query(event)
            update()
        case "playlist":
            playlist = event["tracks"] as? [[String: Any]] ?? []
            draw()
        case "window_shown":
            shown = true
            draw()
            update()
        case "window_hidden":
            shown = false
            stop()
        case "window_control":
            guard let page = event["id"] as? String == "wikipedia" ? artist?.article : artist?.page else { return }
            NSWorkspace.shared.open(page)
        default:
            break
        }
    }

    private func stop() {
        task?.cancel()
        task = nil
        asked = nil
    }

    /// Shows the playing song's artist, from the cache or the web; nothing while the window is closed
    private func update() {
        guard shown else { return }
        guard let playing else {
            stop()
            show(nil)
            return status("No artist to look for.")
        }
        let key = normalize(playing.artist)
        if let artist, normalize(artist.name) == key || cache[key]?.id == artist.id, asked == nil { return } // the next song of the same artist
        if asked.map({ normalize($0.artist) }) == key { return }
        stop()
        if let known = cache[key], -known.fetched.timeIntervalSinceNow < Constants.cacheDays * Constants.day {
            show(known)
            return status("")
        }
        show(nil)
        guard !offline else { return status("Internet is off in Preferences.") }
        status("Looking for \(playing.artist)...")
        asked = playing
        task = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(Constants.settleDelay))
                let found = try await Lookup.artist(playing)
                self?.queue.async { self?.finish(playing, found, error: nil) }
            } catch {
                if Task.isCancelled { return }
                self?.queue.async { self?.finish(playing, nil, error: error) }
            }
        }
    }

    private func finish(_ query: Query, _ found: (Artist, complete: Bool)?, error: Error?) {
        guard asked == query else { return } // another song meanwhile
        asked = nil
        task = nil
        guard let (artist, complete) = found else { return status(error?.localizedDescription ?? "MusicBrainz has no \(query.artist).") }
        show(artist)
        status(complete ? "" : "Wikipedia didn't answer.")
        guard complete else { return }
        cache[normalize(query.artist)] = artist
        if cache.count > Constants.cachedArtists, let oldest = cache.min(by: { $0.value.fetched < $1.value.fetched })?.key { cache[oldest] = nil }
        guard let cacheFile, let data = try? JSONEncoder().encode(cache) else { return }
        try? FileManager.default.createDirectory(at: cacheFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: cacheFile, options: .atomic) // a cache: asked again next time if it can't be kept
    }

    private func show(_ artist: Artist?) {
        self.artist = artist
        for (id, page) in [("wikipedia", artist?.article), ("musicbrainz", artist?.page)] {
            output.send(["cmd": "window_set", "window": Constants.windowID, "id": id, "enabled": page != nil])
        }
        draw()
    }

    private func draw() {
        guard shown else { return }
        output.send(["cmd": "window_lines", "window": Constants.windowID, "lines": artist?.lines(playlist: counts()) ?? []])
    }

    /// The artist's songs in the playlist, by album
    private func counts() -> [String: Int] {
        guard let artist else { return [:] }
        let names = [artist.name, playing?.artist ?? ""].map(normalize)
        return playlist.reduce(into: [:]) { counts, track in
            guard let album = track["album"] as? String, names.contains(normalize(track["artist"] as? String ?? "")) else { return }
            counts[normalize(album), default: 0] += 1
        }
    }

    private func status(_ text: String) {
        output.send(["cmd": "window_set", "window": Constants.windowID, "id": "status", "text": text])
    }
}

/// Answers of the three services read, addresses built, lines wrapped
private func selfTest() {
    func check(_ ok: Bool, _ what: String) {
        guard ok else { FileHandle.standardError.write(Data("selftest failed: \(what)\n".utf8)); exit(1) }
    }
    func json(_ text: String) -> [String: Any] { (try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]) ?? [:] }
    let query = Query(["artist": "AIR feat. Beth", "title": "Sexy Boy"])!
    check(query.artist == "AIR" && query.title == "Sexy Boy", "the guest dropped")
    check(Query(["artist": "", "title": "Кино - Пачка сигарет"])?.artist == "Кино", "a station's Artist - Title")
    check(Query(["artist": "", "title": "track01"]) == nil, "no artist, no lookup")
    check(MusicBrainz.songURL(Query(["artist": "A\"B", "title": "C+D"])!)?.absoluteString
          == "https://musicbrainz.org/ws/2/recording?query=recording:%22C%2BD%22%20AND%20artist:%22A%5C%22B%22&limit=25&fmt=json", "the song search")
    let id = "cb67438a-7f50-4f2b-a6f1-2bb2729fd538"
    let songs = json(#"{"recordings":[{"artist-credit":[{"name":"Tribute","artist":{"id":"00000000-0000-0000-0000-000000000001","name":"Tribute"}}]},{"artist-credit":[{"name":"Air","artist":{"id":"\#(id)","name":"Air"}}]}]}"#)
    check(MusicBrainz.artist(ofSong: songs, query) == id, "the artist credited on the song")
    check(MusicBrainz.artist(ofSong: json(#"{"recordings":[{"artist-credit":[{"name":"Air","artist":{"id":"../x"}}]}]}"#), query) == nil, "a bad id refused")
    let named = json(#"{"artists":[{"id":"00000000-0000-0000-0000-000000000001","score":100,"name":"Airbourne"},{"id":"\#(id)","score":95,"name":"Aïr Band","aliases":[{"name":"Air"}]}]}"#)
    check(MusicBrainz.artist(named: named, query) == id, "an alias")
    var (artist, item) = MusicBrainz.facts(json(#"{"name":"Air","disambiguation":"French band","area":{"name":"France"},"life-span":{"begin":"1995","end":null},"genres":[{"name":"ambient","count":1},{"name":"electronic","count":22}],"relations":[{"type":"wikidata","url":{"resource":"https://www.wikidata.org/wiki/Q318452"}}]}"#), id: id)
    check(item == "Q318452" && artist.years == "1995-" && artist.genres == ["electronic", "ambient"], "facts and genres, the most used first")
    artist.albums = MusicBrainz.albums(json(#"{"release-groups":[{"title":"Love 2","first-release-date":"2009-10-05","primary-type":"Album","secondary-types":[]},{"title":"Live","first-release-date":"2000","primary-type":"Album","secondary-types":["Live"]},{"title":"Bootleg","first-release-date":"","primary-type":"Album","secondary-types":[]},{"title":"The Virgin Suicides","first-release-date":"2000-02-25","primary-type":"Album","secondary-types":["Soundtrack"]},{"title":"Moon Safari","first-release-date":"1998-01-16","primary-type":"Album","secondary-types":[]}]}"#))
    check(artist.albums.map(\.title) == ["Moon Safari", "The Virgin Suicides", "Love 2"], "studio albums and soundtracks by year")
    let links = json(#"{"entities":{"Q318452":{"sitelinks":{"ruwiki":{"title":"Air (группа)"},"enwiki":{"title":"Air (French band)"}}}}}"#)
    check(Wikipedia.article(links, item: "Q318452", languages: ["en", "ru"])! == ("en", "Air (French band)"), "the English article first")
    check(Wikipedia.article(links, item: "Q318452", languages: ["de", "ru"])! == ("ru", "Air (группа)"), "else the Mac's language")
    check(Wikipedia.summaryURL("en", "AC/DC")?.absoluteString == "https://en.wikipedia.org/api/rest_v1/page/summary/AC%2FDC", "a slash in a name")
    check(Wikipedia.text(json(#"{"type":"disambiguation","extract":"Air may refer to"}"#)).isEmpty, "a list of namesakes is no article")
    artist.text = String(repeating: "Air is a French music duo from Versailles. ", count: 4)
    (artist.wikiLanguage, artist.wikiTitle) = ("en", "Air (French band)")
    check(artist.article?.absoluteString == "https://en.wikipedia.org/wiki/Air_(French_band)", "the article's page (\(artist.article?.absoluteString ?? "nil"))")
    let lines = artist.lines(playlist: ["moonsafari": 3])
    check(lines.starts(with: ["Air", "French band, France, 1995-", "electronic, ambient", ""]), "the head")
    check(lines.contains("1998  Moon Safari  [3 in the playlist]") && lines.contains("2000  The Virgin Suicides (soundtrack)"), "the albums")
    check(wrap("10\u{A0}000 Hz") == ["10\u{A0}000 Hz"] && wrap(String(repeating: "x", count: 60) + " 10\u{A0}000").last == "10\u{A0}000", "a no-break space holds")
    let wrapped = wrap(artist.text)
    check(wrapped.count > 2 && wrapped.joined(separator: " ") == artist.text.trimmingCharacters(in: .whitespaces), "wrapped, no word lost")
    check(wrapped.allSatisfy { ($0 as NSString).size(withAttributes: [.font: Constants.measureFont]).width <= Constants.textWidth }, "every line fits")
    print("gen_artinfo selftest: ok")
}

@main
enum Main {
    static func main() async {
        let arguments = CommandLine.arguments
        if arguments.contains("--selftest") {
            selfTest()
        } else {
            ArtInfoPlugin().run()
        }
    }
}
