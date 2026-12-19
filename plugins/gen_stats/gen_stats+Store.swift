import Foundation
import SQLite3

// The history in SQLite: what played and how long, one row a play. Kept in Application Support, not in the plug-in's
// cache: Preferences ▸ Clear cache empties that, and this is the user's own record.

enum View: String, CaseIterable { case tracks = "Tracks", artists = "Artists", stations = "Stations" }

enum Period: String, CaseIterable {
    case threeDays = "3 days", week = "Week", month = "Month"

    var days: Int {
        switch self {
        case .threeDays: 3
        case .week: 7
        case .month: 30
        }
    }

    /// The chart's columns: 6-hour ones over three days, days over a week or a month
    var slots: Int { self == .threeDays ? 12 : days }
    var slotHours: Int { self == .threeDays ? 6 : 24 }
}

/// What played: a song (a file, or a song a station named) or, for a station without song titles, the station
struct Track: Equatable {
    var title: String
    var artist: String
    var album: String
    /// The file's path, or the station's URL for a stream
    var url: String
    var stream: Bool
    /// The station's name for a stream
    var station: String

    /// One song however it was played: by artist and title when there's an artist, else by where it came from
    var key: String {
        let name = artist.trimmingCharacters(in: .whitespaces).lowercased()
        let song = title.trimmingCharacters(in: .whitespaces).lowercased()
        if !name.isEmpty, !song.isEmpty { return "\(name)\u{1F}\(song)" }
        return stream ? "\(url)\u{1F}\(song)" : url
    }

    /// A file's play counts once heard for half its length or 4 minutes, as Last.fm counts; a radio song after 30 s
    static func counts(seconds: Double, duration: Double) -> Bool {
        duration > 0 ? duration >= 30 && seconds >= min(duration / 2, 240) : seconds >= 30
    }
}

/// A line of the Top 10
struct Row: Equatable {
    var name: String
    var detail: String
    var plays: Int
    var seconds: Double
    /// What the play key starts: a file's path or a station's URL; empty when there's nothing to play
    var url: String
    var stream: Bool
    var art: Int64?
}

final class Store {
    private var db: OpaquePointer?
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    /// `path` ":memory:" for the self-test
    init?(path: String) {
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
            sqlite3_close(db)
            return nil
        }
        let schema = """
        PRAGMA journal_mode = WAL;
        CREATE TABLE IF NOT EXISTS art (id INTEGER PRIMARY KEY, hash TEXT UNIQUE NOT NULL, jpeg BLOB NOT NULL);
        CREATE TABLE IF NOT EXISTS tracks (id INTEGER PRIMARY KEY, key TEXT UNIQUE NOT NULL, title TEXT NOT NULL,
            artist TEXT NOT NULL, album TEXT NOT NULL, url TEXT NOT NULL, stream INTEGER NOT NULL, station TEXT NOT NULL,
            art INTEGER REFERENCES art(id));
        CREATE TABLE IF NOT EXISTS listens (id INTEGER PRIMARY KEY, track INTEGER NOT NULL REFERENCES tracks(id),
            at REAL NOT NULL, seconds REAL NOT NULL, counted INTEGER NOT NULL);
        CREATE INDEX IF NOT EXISTS listens_at ON listens(at);
        """
        guard sqlite3_exec(db, schema, nil, nil, nil) == SQLITE_OK else {
            sqlite3_close(db)
            return nil
        }
    }

    deinit { sqlite3_close(db) }

    var lastError: String { String(cString: sqlite3_errmsg(db)) }

    // MARK: Statements

    private enum Value {
        case text(String), int(Int64), real(Double), blob(Data), null
    }

    /// Runs `sql` with `values`, calling `row` for each result row; false on an error
    @discardableResult
    private func run(_ sql: String, _ values: [Value] = [], row: ((OpaquePointer) -> Void)? = nil) -> Bool {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else { return false }
        defer { sqlite3_finalize(statement) }
        for (index, value) in values.enumerated() {
            let n = Int32(index + 1)
            switch value {
            case .text(let text): sqlite3_bind_text(statement, n, text, -1, Self.transient)
            case .int(let int): sqlite3_bind_int64(statement, n, int)
            case .real(let real): sqlite3_bind_double(statement, n, real)
            case .blob(let data): _ = data.withUnsafeBytes { sqlite3_bind_blob(statement, n, $0.baseAddress, Int32(data.count), Self.transient) }
            case .null: sqlite3_bind_null(statement, n)
            }
        }
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: row?(statement)
            case SQLITE_DONE: return true
            default: return false
            }
        }
    }

    private static func text(_ statement: OpaquePointer, _ column: Int32) -> String {
        sqlite3_column_text(statement, column).map { String(cString: $0) } ?? ""
    }

    private static func optionalInt(_ statement: OpaquePointer, _ column: Int32) -> Int64? {
        sqlite3_column_type(statement, column) == SQLITE_NULL ? nil : sqlite3_column_int64(statement, column)
    }

    // MARK: Writing

    /// The track's id, made or brought up to date: a song first heard on the radio and then from a file keeps the file
    func track(_ track: Track) -> Int64? {
        var id: Int64?
        var stream = true
        run("SELECT id, stream FROM tracks WHERE key = ?", [.text(track.key)]) {
            id = sqlite3_column_int64($0, 0)
            stream = sqlite3_column_int($0, 1) != 0
        }
        if let id {
            if !track.stream || stream {
                run("UPDATE tracks SET title = ?, artist = ?, album = ?, url = ?, stream = ?, station = ? WHERE id = ?",
                    [.text(track.title), .text(track.artist), .text(track.album), .text(track.url), .int(track.stream ? 1 : 0),
                     .text(track.station), .int(id)])
            }
            return id
        }
        guard run("INSERT INTO tracks (key, title, artist, album, url, stream, station) VALUES (?, ?, ?, ?, ?, ?, ?)",
                  [.text(track.key), .text(track.title), .text(track.artist), .text(track.album), .text(track.url),
                   .int(track.stream ? 1 : 0), .text(track.station)]) else { return nil }
        return sqlite3_last_insert_rowid(db)
    }

    func startListen(track: Int64, at: Double) -> Int64? {
        guard run("INSERT INTO listens (track, at, seconds, counted) VALUES (?, ?, 0, 0)", [.int(track), .real(at)]) else { return nil }
        return sqlite3_last_insert_rowid(db)
    }

    func updateListen(_ id: Int64, seconds: Double, counted: Bool) {
        run("UPDATE listens SET seconds = ?, counted = ? WHERE id = ?", [.real(seconds), .int(counted ? 1 : 0), .int(id)])
    }

    /// Everything forgotten: the plays, the tracks and their covers, and the space they took in the file
    func reset() {
        run("DELETE FROM listens")
        run("DELETE FROM tracks")
        run("DELETE FROM art")
        run("VACUUM")
    }

    /// A play too short to keep (a track skipped at once)
    func dropListen(_ id: Int64) {
        run("DELETE FROM listens WHERE id = ?", [.int(id)])
    }

    func hasArt(track: Int64) -> Bool {
        var found = false
        run("SELECT art FROM tracks WHERE id = ? AND art IS NOT NULL", [.int(track)]) { _ in found = true }
        return found
    }

    /// A cover thumbnail, kept once however many tracks share it
    func setArt(track: Int64, jpeg: Data, hash: String) {
        run("INSERT OR IGNORE INTO art (hash, jpeg) VALUES (?, ?)", [.text(hash), .blob(jpeg)])
        run("UPDATE tracks SET art = (SELECT id FROM art WHERE hash = ?) WHERE id = ?", [.text(hash), .int(track)])
    }

    func art(_ id: Int64) -> Data? {
        var data: Data?
        run("SELECT jpeg FROM art WHERE id = ?", [.int(id)]) { statement in
            if let bytes = sqlite3_column_blob(statement, 0) {
                data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, 0)))
            }
        }
        return data
    }

    // MARK: Reading

    /// The Top 10 since `since`: songs and artists by plays, stations by time
    func top(_ view: View, since: Double, limit: Int = 10) -> [Row] {
        var rows: [Row] = []
        switch view {
        case .tracks:
            // A stream's entry without an artist is the station itself, not a song
            run("""
                SELECT t.title, t.artist, t.album, t.url, t.stream, t.station, t.art, SUM(l.counted), SUM(l.seconds)
                FROM listens l JOIN tracks t ON t.id = l.track
                WHERE l.at >= ? AND (t.stream = 0 OR t.artist != '')
                GROUP BY t.id HAVING SUM(l.seconds) >= 1 ORDER BY 8 DESC, 9 DESC LIMIT ?
                """, [.real(since), .int(Int64(limit))]) { s in
                let artist = Self.text(s, 1), album = Self.text(s, 2), stream = sqlite3_column_int(s, 4) != 0
                let detail = stream ? "\(artist) · on \(Self.text(s, 5))" : [artist, album].filter { !$0.isEmpty }.joined(separator: " · ")
                rows.append(Row(name: Self.text(s, 0), detail: detail, plays: Int(sqlite3_column_int64(s, 7)),
                                seconds: sqlite3_column_double(s, 8), url: Self.text(s, 3), stream: stream, art: Self.optionalInt(s, 6)))
            }
        case .artists:
            var keys: [String] = []
            run("""
                SELECT MAX(t.artist), SUM(l.counted), SUM(l.seconds), COUNT(DISTINCT t.id), LOWER(t.artist)
                FROM listens l JOIN tracks t ON t.id = l.track
                WHERE l.at >= ? AND t.artist != ''
                GROUP BY LOWER(t.artist) HAVING SUM(l.seconds) >= 1 ORDER BY 2 DESC, 3 DESC LIMIT ?
                """, [.real(since), .int(Int64(limit))]) { s in
                let songs = Int(sqlite3_column_int64(s, 3))
                rows.append(Row(name: Self.text(s, 0), detail: "\(songs) \(songs == 1 ? "song" : "songs")",
                                plays: Int(sqlite3_column_int64(s, 1)), seconds: sqlite3_column_double(s, 2), url: "",
                                stream: false, art: nil))
                keys.append(Self.text(s, 4))
            }
            // Play and the picture: the artist's most played song, a file before a radio one
            for (index, artist) in keys.enumerated() {
                run("""
                    SELECT t.url, t.stream, t.art FROM listens l JOIN tracks t ON t.id = l.track
                    WHERE l.at >= ? AND LOWER(t.artist) = ? GROUP BY t.id ORDER BY t.stream, SUM(l.counted) DESC LIMIT 1
                    """, [.real(since), .text(artist)]) { s in
                    rows[index].url = Self.text(s, 0)
                    rows[index].stream = sqlite3_column_int(s, 1) != 0
                    rows[index].art = Self.optionalInt(s, 2)
                }
            }
        case .stations:
            run("""
                SELECT t.url, SUM(l.seconds), COUNT(DISTINCT CASE WHEN t.artist != '' THEN t.id END),
                       (SELECT t2.station FROM listens l2 JOIN tracks t2 ON t2.id = l2.track WHERE t2.url = t.url AND t2.stream = 1
                        ORDER BY l2.at DESC LIMIT 1)
                FROM listens l JOIN tracks t ON t.id = l.track
                WHERE l.at >= ? AND t.stream = 1
                GROUP BY t.url HAVING SUM(l.seconds) >= 1 ORDER BY 2 DESC LIMIT ?
                """, [.real(since), .int(Int64(limit))]) { s in
                let url = Self.text(s, 0), songs = Int(sqlite3_column_int64(s, 2))
                let name = Self.text(s, 3)
                rows.append(Row(name: name.isEmpty ? (URL(string: url)?.host ?? url) : name,
                                detail: songs == 0 ? "" : "\(songs) \(songs == 1 ? "song" : "songs") heard",
                                plays: 0, seconds: sqlite3_column_double(s, 1), url: url, stream: true, art: nil))
            }
        }
        return rows
    }

    /// Plays and time since `since` (the stations' view: radio only)
    func total(_ view: View, since: Double) -> (plays: Int, seconds: Double) {
        var total = (plays: 0, seconds: 0.0)
        run("""
            SELECT SUM(l.counted), SUM(l.seconds) FROM listens l JOIN tracks t ON t.id = l.track
            WHERE l.at >= ? AND (? = 0 OR t.stream = 1)
            """, [.real(since), .int(view == .stations ? 1 : 0)]) { s in
            total = (Int(sqlite3_column_int64(s, 0)), sqlite3_column_double(s, 1))
        }
        return total
    }

    /// Plays and seconds listened in each of `count` slots of `slotSeconds` from `start` (a play counts where it began)
    func chart(_ view: View, start: Double, slotSeconds: Double, count: Int) -> [(plays: Int, seconds: Double)] {
        var slots = Array(repeating: (plays: 0, seconds: 0.0), count: count)
        run("""
            SELECT l.at, l.seconds, l.counted FROM listens l JOIN tracks t ON t.id = l.track
            WHERE l.at >= ? AND (? = 0 OR t.stream = 1)
            """, [.real(start), .int(view == .stations ? 1 : 0)]) { s in
            let slot = Int((sqlite3_column_double(s, 0) - start) / slotSeconds)
            guard slots.indices.contains(slot) else { return }
            slots[slot].plays += Int(sqlite3_column_int64(s, 2))
            slots[slot].seconds += sqlite3_column_double(s, 1)
        }
        return slots
    }
}
