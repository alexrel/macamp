import Foundation

public enum PlaylistIO {
    
    /// Loads an M3U / PLS / XSPF playlist (local file or URL) and reads its tracks' tags.
    public static func loadPlaylist(from url: URL) async -> [TrackItem] {
        await TrackItem.resolveAll(loadEntries(from: url))
    }
    
    /// The playlist's entries as the file lists them, without reading the audio files.
    public static func loadEntries(from url: URL) async -> [TrackItem] {
        let data: Data
        var base = url.deletingLastPathComponent()
        if url.isFileURL {
            guard let local = try? Data(contentsOf: url) else { return [] }
            data = local
        } else {
            guard let (remote, response) = try? await MacAmpNetwork.data(for: URLRequest(url: url, timeoutInterval: MacAmpNetwork.playlistTimeout),
                                                                  limit: MacAmpNetwork.maxPlaylistBytes, agent: AppConstants.App.streamUserAgent) else { return [] }
            // An HLS playlist is the station itself, its entries are seconds of sound
            if HLSPlaylist.isHLS(TextEncoding.decode(remote)) { return [TrackItem.entry(url: url)] }
            data = remote
            base = response.url ?? url // after redirects
        }
        return parse(data: data, ext: url.pathExtension.lowercased(), baseURL: base)
    }
    
    /// Playlist entries with the titles / durations the file gives (no audio files read).
    /// A list from the web may name web addresses only, not local files or servers.
    static func parse(data: Data, ext: String, baseURL: URL) -> [TrackItem] {
        let entries = parseEntries(data: data, ext: ext, baseURL: baseURL)
        return baseURL.isFileURL ? entries : entries.filter { MacAmpNetwork.isWeb($0.url) }
    }

    private static func parseEntries(data: Data, ext: String, baseURL: URL) -> [TrackItem] {
        let content = TextEncoding.decode(data)
        if ext == "cue" {
            return CueSheet.parse(content: content, baseURL: baseURL)
        }
        if ext == "xspf" || content.contains("<playlist") && content.contains("xspf.org") {
            return parseXSPF(data: data, baseURL: baseURL)
        } else if ext == "pls" || content.components(separatedBy: .newlines).contains(where: { $0.trimmingCharacters(in: .whitespaces).lowercased() == "[playlist]" }) {
            // The header alone on its line: an M3U may name a folder "Mix [Playlist]"
            return parsePLS(content: content, baseURL: baseURL)
        } else {
            return parseM3U(content: content, baseURL: baseURL)
        }
    }
    
    // MARK: - M3U Parser
    static func parseM3U(content: String, baseURL: URL) -> [TrackItem] {
        var items: [TrackItem] = []
        var nextTitle = ""
        var nextDuration: TimeInterval = 0
        
        let lines = content.components(separatedBy: .newlines)
        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            
            if line.hasPrefix("#EXTINF:") {
                (nextDuration, nextTitle) = extinf(line.dropFirst(8))
            } else if !line.hasPrefix("#") {
                let trackURL = resolveEntry(line, baseURL: baseURL)
                
                let title = nextTitle.isEmpty ? trackURL.deletingPathExtension().lastPathComponent : displayTitle(nextTitle, for: trackURL)
                let item = TrackItem.entry(url: trackURL, title: title, duration: nextDuration)
                items.append(item)
                
                nextTitle = ""
                nextDuration = 0
            }
        }
        return items
    }
    
    /// "200,Title", or as radio lists write it: `-1 group-title="Rock, Pop",Title` (a comma in quotes doesn't end the attributes)
    private static func extinf(_ info: Substring) -> (duration: TimeInterval, title: String) {
        var isQuoted = false
        let comma = info.firstIndex { char in
            if char == "\"" { isQuoted.toggle() }
            return char == "," && !isQuoted
        } ?? info.firstIndex(of: ",") ?? info.endIndex
        let length = info[..<comma].split(whereSeparator: \.isWhitespace).first.flatMap { Double($0) } ?? 0
        return (max(0, length), info[comma...].dropFirst().trimmingCharacters(in: .whitespaces))
    }

    /// VLC writes the file name, extension included, as the #EXTINF title ("Song [id].mp3");
    /// show it like Winamp does, without the extension.
    static func displayTitle(_ title: String, for url: URL) -> String {
        let ext = url.pathExtension
        guard !ext.isEmpty, title.lowercased().hasSuffix("." + ext.lowercased()) else { return title }
        return String(title.dropLast(ext.count + 1))
    }
    
    /// Turns a playlist entry into a URL. Handles what other players write:
    /// absolute and relative paths, `file://` URLs, Windows backslashes, and percent-encoded paths
    /// (e.g. `mp3/%D0%9A%D0%B8%D0%BD%D0%BE.mp3` from yt-dlp / foobar2000 / VLC exports).
    /// `fragment`: look for MacAmp's own fragment (once: the file part before it is resolved without, so many "#" don't recurse)
    static func resolveEntry(_ rawEntry: String, baseURL: URL, fragment: Bool = true) -> URL {
        let entry = rawEntry.trimmingCharacters(in: .whitespaces)
        // In a list from the web entries are links: "/listen", "stream.aac?ch=2", "a%20b.mp3"
        if !baseURL.isFileURL, let link = URL(string: entry, relativeTo: baseURL) { return link.absoluteURL }
        if entry.lowercased().hasPrefix("file://"), let url = URL(string: entry) {
            return url
        }
        if entry.contains("://") {
            return URL(string: entry) ?? URL(fileURLWithPath: entry)
        }
        // MacAmp's own "#t=start,end" (a CUE track) or "#track=N" (a song of an NSF) after the path; a "#" that is
        // part of a file name ("Song #1.mp3") stays in it: it isn't one of those
        if fragment, let hash = entry.lastIndex(of: "#") {
            let file = resolveEntry(String(entry[..<hash]), baseURL: baseURL, fragment: false)
            var components = URLComponents(url: file, resolvingAgainstBaseURL: false)
            components?.fragment = String(entry[entry.index(after: hash)...])
            if let part = components?.url, part.playbackRange != nil || part.song != nil { return part }
        }
        var path = entry.replacingOccurrences(of: "\\", with: "/")
        // Winamp on Windows: "\Music\a.mp3" (the playlist's own drive) or "C:\Music\a.mp3". The drive letter says nothing
        // on a Mac, so both start at the top of the playlist's volume; "\\server\share" stays as it is
        let isDrivePath = path.range(of: "^[A-Za-z]:/", options: .regularExpression) != nil
        if isDrivePath { path.removeFirst(2) }
        if isDrivePath || entry.hasPrefix("\\") && !path.hasPrefix("//"), baseURL.isFileURL,
           let name = volumeName(baseURL.standardizedFileURL.pathComponents) {
            path = "/Volumes/\(name)\(path)"
        }
        /// Absolute ("/Users/..."), home-relative ("~/Music/...") or relative to the playlist's folder
        /// ("song.mp3", "mp3/song.mp3", "../Other/song.mp3"); "." and ".." are resolved.
        func fileURL(_ p: String) -> URL {
            let url: URL
            if p.hasPrefix("/") {
                url = URL(fileURLWithPath: p, isDirectory: false)
            } else if p.hasPrefix("~") {
                url = URL(fileURLWithPath: (p as NSString).expandingTildeInPath, isDirectory: false)
            } else {
                url = baseURL.appendingPathComponent(p, isDirectory: false)
            }
            return tidy(url)
        }
        let literal = fileURL(path)
        if path.contains("%"), !FileManager.default.fileExists(atPath: literal.path),
           let decoded = path.removingPercentEncoding {
            let candidate = fileURL(decoded)
            if FileManager.default.fileExists(atPath: candidate.path) {
                return candidate
            }
        }
        return literal
    }
    
    // MARK: - XSPF Parser (VLC's native playlist format)
    /// `<track><location>file:///…</location><title>…</title><creator>…</creator><duration>ms</duration></track>`.
    /// Locations are URIs: absolute `file://`, stream `http://`, or relative to the playlist (percent-encoded).
    static func parseXSPF(data: Data, baseURL: URL) -> [TrackItem] {
        final class Collector: NSObject, XMLParserDelegate {
            struct Entry { var location = "", title = "", creator = "", durationMs: Double = 0 }
            var entries: [Entry] = []
            private var current: Entry?
            private var text = ""
            func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
                if name == "track" { current = Entry() }
                text = ""
            }
            func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }
            func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
                let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
                switch name {
                case "location": if current?.location.isEmpty == true { current?.location = value }
                case "title": current?.title = value
                case "creator": current?.creator = value
                case "duration": current?.durationMs = Double(value) ?? 0
                case "track":
                    if let entry = current, !entry.location.isEmpty { entries.append(entry) }
                    current = nil
                default: break
                }
                text = ""
            }
        }
        let collector = Collector()
        let parser = XMLParser(data: data)
        parser.delegate = collector
        parser.parse()
        return collector.entries.map { entry in
            let url = resolveEntry(entry.location, baseURL: baseURL)
            let title = entry.title.isEmpty ? url.deletingPathExtension().lastPathComponent
                : (entry.creator.isEmpty ? entry.title : "\(entry.creator) - \(entry.title)")
            return TrackItem.entry(url: url, title: title, duration: entry.durationMs / 1000)
        }
    }
    
    // MARK: - PLS Parser
    static func parsePLS(content: String, baseURL: URL) -> [TrackItem] {
        var items: [TrackItem] = []
        var files: [Int: String] = [:]
        var titles: [Int: String] = [:]
        var lengths: [Int: Double] = [:]
        
        let lines = content.components(separatedBy: .newlines)
        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard line.contains("=") else { continue }
            
            let parts = line.split(separator: "=", maxSplits: 1).map { String($0).trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2 else { continue }
            
            let key = parts[0].lowercased()
            let val = parts[1]
            
            if key.hasPrefix("file"), let idx = Int(key.dropFirst(4)) {
                files[idx] = val
            } else if key.hasPrefix("title"), let idx = Int(key.dropFirst(5)) {
                titles[idx] = val
            } else if key.hasPrefix("length"), let idx = Int(key.dropFirst(6)), let len = Double(val) {
                lengths[idx] = len
            }
        }
        
        for idx in files.keys.sorted() {
            guard let path = files[idx] else { continue }
            let trackURL = resolveEntry(path, baseURL: baseURL)
            let title = titles[idx] ?? trackURL.deletingPathExtension().lastPathComponent
            let dur = max(0, lengths[idx] ?? 0) // -1: unknown
            items.append(TrackItem.entry(url: trackURL, title: title, duration: dur))
        }
        
        return items
    }
    
    /// Playlist entry location: file path for local files, full URL for streams
    /// With `relativeTo`, files on the playlist's volume are written relative to its folder ("../Other/song.mp3"); others stay absolute.
    /// A CUE track or a song of an NSF keeps its "#t=…" / "#track=N" (other players see a file that doesn't exist).
    static func location(of track: TrackItem, relativeTo folder: ListFolder? = nil) -> String {
        guard track.url.isFileURL else { return track.url.absoluteString }
        var path = tidy(track.url).path
        if let folder { path = relativePath(of: path, from: folder) ?? path }
        let part = track.url.playbackRange != nil || track.url.song != nil
        return path + (part ? track.url.fragment.map { "#" + $0 } ?? "" : "")
    }
    
    /// "." and ".." resolved by name. `standardizedFileURL` asks the disk about each path: a list of 19,000 songs on a NAS
    /// took minutes to save
    private static func tidy(_ url: URL) -> URL { url.path.contains("//") ? url.standardizedFileURL : url.standardized }

    /// The folder a playlist is saved in, looked at once for all its entries
    struct ListFolder {
        let parts: [String]
        let isLinked: Bool

        init(_ folder: URL) {
            let base = folder.standardizedFileURL
            parts = base.pathComponents
            isLinked = base.resolvingSymlinksInPath().path != base.path
        }
    }

    /// By name, not by asking the disk: a track's volume may be unmounted. "/", "Volumes", "Name", ...; nil: the startup disk
    private static func volumeName(_ parts: [String]) -> String? { parts.count > 2 && parts[1] == "Volumes" ? parts[2] : nil }

    /// nil when only the absolute path works: the file is on another volume
    private static func relativePath(of path: String, from folder: ListFolder) -> String? {
        let from = folder.parts, to = URL(fileURLWithPath: path, isDirectory: false).pathComponents
        guard volumeName(from) == volumeName(to) else { return nil }
        let common = zip(from, to).prefix { $0 == $1 }.count
        let up = from.count - common
        // Out of a symlinked folder ".." leads elsewhere for players that follow the link
        if up > 0, folder.isLinked { return nil }
        let relative = (Array(repeating: "..", count: up) + to[common...]).joined(separator: "/")
        // "#1 Song.mp3" would read back as a comment, "~" as the home folder
        return relative.hasPrefix("#") || relative.hasPrefix("~") ? "./" + relative : relative
    }
    
    /// A playlist entry's title takes one line: a line break inside would read back as one more entry
    private static func titleLine(of track: TrackItem) -> String {
        track.displayName.split(whereSeparator: \.isNewline).joined(separator: " ")
    }
    
    // MARK: - Save M3U
    public static func saveM3U(tracks: [TrackItem], to url: URL, relativePaths: Bool = false, extended: Bool = true) throws {
        let folder = relativePaths ? ListFolder(url.deletingLastPathComponent()) : nil
        var content = extended ? "#EXTM3U\n" : ""
        for track in tracks {
            if extended { content += "#EXTINF:\(track.duration > 0 ? Int(track.duration) : -1),\(titleLine(of: track))\n" }
            content += "\(location(of: track, relativeTo: folder))\n"
        }
        try content.write(to: url, atomically: true, encoding: .utf8)
    }
    
    // MARK: - Save PLS
    public static func savePLS(tracks: [TrackItem], to url: URL, relativePaths: Bool = false) throws {
        let folder = relativePaths ? ListFolder(url.deletingLastPathComponent()) : nil
        var content = "[playlist]\n"
        for (i, track) in tracks.enumerated() {
            let n = i + 1
            content += "File\(n)=\(location(of: track, relativeTo: folder))\n"
            content += "Title\(n)=\(titleLine(of: track))\n"
            content += "Length\(n)=\(track.duration > 0 ? Int(track.duration) : -1)\n"
        }
        content += "NumberOfEntries=\(tracks.count)\nVersion=2\n"
        try content.write(to: url, atomically: true, encoding: .utf8)
    }
    
    /// Saves as PLS or M3U depending on the file extension.
    public static func save(tracks: [TrackItem], to url: URL, relativePaths: Bool = false) throws {
        if url.pathExtension.lowercased() == "pls" {
            try savePLS(tracks: tracks, to: url, relativePaths: relativePaths)
        } else {
            try saveM3U(tracks: tracks, to: url, relativePaths: relativePaths)
        }
    }
    
    // MARK: - HTML Playlist (Winamp MISC ▸ Misc options ▸ Generate HTML playlist)
    public static func generateHTML(tracks: [TrackItem]) -> String {
        func escape(_ s: String) -> String {
            s.replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
                .replacingOccurrences(of: "\"", with: "&quot;")
        }
        let known = tracks.filter { $0.duration > 0 }
        let total = known.reduce(0) { $0 + $1.duration }
        let average = known.isEmpty ? 0 : total / Double(known.count)
        var rows = ""
        for (i, track) in tracks.enumerated() {
            let time = track.duration > 0 ? " (\(PlaylistModel.formatTime(track.duration)))" : ""
            rows += "<li><span class=\"n\">\(i + 1).</span> \(escape(track.displayName))\(time)</li>\n"
        }
        return """
        <!DOCTYPE html>
        <html><head><meta charset="utf-8"><title>MacAmp Generated PlayList</title>
        <style>
        body { background: #000040; color: #ffffff; font: 13px Arial, Helvetica, sans-serif; margin: 24px; }
        h1 { color: #ffbf32; font-size: 22px; margin: 0 0 4px; }
        .info { color: #409fff; margin-bottom: 16px; }
        .info b { color: #ffbf32; }
        ol { list-style: none; padding: 0; color: #409fff; }
        li { padding: 1px 0; }
        .n { color: #ffbf32; display: inline-block; min-width: 3em; }
        </style></head><body>
        <h1>MacAmp Generated PlayList</h1>
        <div class="info"><b>\(tracks.count)</b> track\(tracks.count == 1 ? "" : "s") in playlist, average track length: <b>\(PlaylistModel.formatTime(average))</b><br>
        Playlist length: <b>\(PlaylistModel.formatTime(total))</b>\(known.count < tracks.count ? " (\(tracks.count - known.count) track(s) of unknown length)" : "")</div>
        <ol>
        \(rows)</ol>
        </body></html>
        """
    }
}
