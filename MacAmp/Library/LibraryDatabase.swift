import Foundation
import SQLite3
import OSLog

/// Local SQLite storage for Media Library and Internet Radio (Application Support/MacAmp/library.sqlite).
/// Uses macOS's built-in libsqlite3 in WAL mode with PRAGMA user_version migrations and automatic pre-migration backups.
/// AppState (session.json) and active player playlists stay in JSON / M3U / PLS.
public final class LibraryDatabase: @unchecked Sendable {
    public static let currentSchemaVersion: Int32 = 2
    private static let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    /// How long a write waits for another connection's lock before it fails
    static let busyTimeoutMs = 3000
    static let keptMigrationBackups = 3
    /// Genres offered in Library ▸ Internet Radio's Genre box, most used first
    static let radioGenreCount = 80

    public static let shared = LibraryDatabase(
        url: PersistenceManager.shared.baseDir.appendingPathComponent("library.sqlite"),
        legacyJSONURL: PersistenceManager.shared.baseDir.appendingPathComponent("library.json")
    )

    public let url: URL
    public private(set) var isReadOnly = false
    public private(set) var schemaVersion: Int32 = 0

    let lock = NSLock()
    private var db: OpaquePointer?
    /// Set by any failed statement inside `transaction`, which then rolls back instead of committing
    private var statementFailed = false
    private let saves = DispatchQueue(label: "macamp.library.saves", qos: .utility)
    /// The newest library waiting for `saves`; an older one still waiting needn't be written
    private let waiting = OSAllocatedUnfairLock<LibrarySnapshot?>(initialState: nil)
    private static let log = Logger(category: "Library")

    public struct LibrarySnapshot {
        public var items: [MediaLibraryItem]
        public var folders: [URL]
        public var views: [LibraryView]
        public var playlists: [LibraryPlaylist]
    }

    public struct RadioSourceMeta: Equatable {
        public let providerId: String
        public let updatedAt: Date
        public let stationCount: Int
        public let lastError: String
    }

    public init(url: URL, legacyJSONURL: URL? = nil, migrations: [(Int32, String)] = LibraryDatabase.defaultMigrations) {
        self.url = url
        let existedBefore = FileManager.default.fileExists(atPath: url.path)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)

        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(url.path, &handle, flags, nil) == SQLITE_OK, let handle else {
            Self.log.error("The library database can't be opened: \(handle.map { String(cString: sqlite3_errmsg($0)) } ?? "out of memory")")
            if let handle { sqlite3_close(handle) }
            return
        }
        self.db = handle
        exec("PRAGMA journal_mode = WAL;")
        exec("PRAGMA foreign_keys = ON;")
        exec("PRAGMA busy_timeout = \(Self.busyTimeoutMs);")

        let targetVersion = migrations.map(\.0).max() ?? Self.currentSchemaVersion
        let current = readUserVersion()
        if current > targetVersion {
            // Opened a newer database in an older MacAmp build: never alter or overwrite it
            self.isReadOnly = true
            self.schemaVersion = current
            return
        }
        if current < targetVersion {
            if current > 0 { backupBeforeMigration(version: current) }
            migrate(from: current, migrations: migrations)
        }
        self.schemaVersion = readUserVersion()

        // First launch on 0.15: one-time import from legacy library.json (file is kept untouched for safe downgrade)
        if !existedBefore, let legacyJSONURL, FileManager.default.fileExists(atPath: legacyJSONURL.path) {
            importLegacyJSON(from: legacyJSONURL)
        }
    }

    deinit {
        if let db { sqlite3_close(db) }
    }

    // MARK: - Migrations & Backup

    public static let defaultMigrations: [(Int32, String)] = [
        (1, """
        CREATE TABLE IF NOT EXISTS library_items (
            id TEXT PRIMARY KEY,
            url TEXT NOT NULL,
            title TEXT NOT NULL,
            artist TEXT NOT NULL DEFAULT '',
            album TEXT NOT NULL DEFAULT '',
            length REAL NOT NULL DEFAULT 0,
            track_number INTEGER NOT NULL DEFAULT 0,
            genre TEXT NOT NULL DEFAULT '',
            year TEXT NOT NULL DEFAULT '',
            comment TEXT NOT NULL DEFAULT '',
            is_video INTEGER NOT NULL DEFAULT 0,
            play_count INTEGER NOT NULL DEFAULT 0,
            last_played_at REAL
        );
        CREATE INDEX IF NOT EXISTS idx_library_items_artist_album ON library_items(artist, album);
        CREATE INDEX IF NOT EXISTS idx_library_items_video ON library_items(is_video);

        CREATE TABLE IF NOT EXISTS library_folders (
            path TEXT PRIMARY KEY
        );

        CREATE TABLE IF NOT EXISTS library_views (
            id TEXT PRIMARY KEY,
            name TEXT NOT NULL,
            query TEXT NOT NULL,
            artist_album_browser INTEGER NOT NULL DEFAULT 0,
            position INTEGER NOT NULL
        );

        CREATE TABLE IF NOT EXISTS library_playlists (
            id TEXT PRIMARY KEY,
            name TEXT NOT NULL,
            position INTEGER NOT NULL
        );

        CREATE TABLE IF NOT EXISTS library_playlist_tracks (
            playlist_id TEXT NOT NULL REFERENCES library_playlists(id) ON DELETE CASCADE,
            position INTEGER NOT NULL,
            url TEXT NOT NULL,
            title TEXT NOT NULL,
            artist TEXT NOT NULL DEFAULT '',
            duration REAL NOT NULL DEFAULT 0,
            PRIMARY KEY (playlist_id, position)
        );

        CREATE TABLE IF NOT EXISTS radio_stations (
            provider_id TEXT NOT NULL,
            station_id TEXT NOT NULL,
            name TEXT NOT NULL,
            url_resolved TEXT NOT NULL,
            tags TEXT NOT NULL DEFAULT '',
            genre TEXT NOT NULL DEFAULT '',
            country TEXT NOT NULL DEFAULT '',
            country_code TEXT NOT NULL DEFAULT '',
            language TEXT NOT NULL DEFAULT '',
            codec TEXT NOT NULL DEFAULT '',
            bitrate INTEGER NOT NULL DEFAULT 0,
            votes INTEGER NOT NULL DEFAULT 0,
            click_count INTEGER NOT NULL DEFAULT 0,
            homepage TEXT NOT NULL DEFAULT '',
            fetched_at REAL NOT NULL,
            PRIMARY KEY (provider_id, station_id)
        );
        CREATE INDEX IF NOT EXISTS idx_radio_provider_clicks ON radio_stations(provider_id, click_count DESC);
        CREATE INDEX IF NOT EXISTS idx_radio_country ON radio_stations(country_code);
        CREATE INDEX IF NOT EXISTS idx_radio_language ON radio_stations(language);
        CREATE INDEX IF NOT EXISTS idx_radio_genre ON radio_stations(genre);

        CREATE TABLE IF NOT EXISTS radio_sources_meta (
            provider_id TEXT PRIMARY KEY,
            updated_at REAL NOT NULL,
            station_count INTEGER NOT NULL DEFAULT 0,
            last_error TEXT NOT NULL DEFAULT ''
        );

        CREATE TABLE IF NOT EXISTS radio_favorites (
            provider_id TEXT NOT NULL,
            station_id TEXT NOT NULL,
            added_at REAL NOT NULL,
            PRIMARY KEY (provider_id, station_id)
        );
        """),
        // 0.18: the file's modification time when its tags were read, so Rescan skips unchanged files (NULL: read again)
        (2, "ALTER TABLE library_items ADD COLUMN modified REAL;")
    ]

    private func readUserVersion() -> Int32 {
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, "PRAGMA user_version;", -1, &stmt, nil) == SQLITE_OK,
              sqlite3_step(stmt) == SQLITE_ROW else { return 0 }
        return sqlite3_column_int(stmt, 0)
    }

    private func backupBeforeMigration(version: Int32) {
        // Flush WAL before copying so the backup is self-contained
        exec("PRAGMA wal_checkpoint(TRUNCATE);")
        let fm = FileManager.default
        let backup = url.deletingPathExtension().appendingPathExtension("sqlite.v\(version).bak")
        try? fm.removeItem(at: backup)
        try? fm.copyItem(at: url, to: backup)
        // Keep only the most recent migration backups
        let dir = url.deletingLastPathComponent()
        let prefix = url.deletingPathExtension().lastPathComponent + ".sqlite.v"
        let backups = ((try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [])
            .filter { $0.lastPathComponent.hasPrefix(prefix) && $0.pathExtension == "bak" }
            .sorted {
                let d0 = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
                let d1 = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
                return d0 > d1
            }
        for old in backups.dropFirst(Self.keptMigrationBackups) { try? fm.removeItem(at: old) }
    }

    private func migrate(from current: Int32, migrations: [(Int32, String)]) {
        for (version, sql) in migrations.sorted(by: { $0.0 < $1.0 }) where version > current {
            guard exec("BEGIN IMMEDIATE;") else { return }
            if exec(sql) && exec("PRAGMA user_version = \(version);") && exec("COMMIT;") {
                continue
            } else {
                exec("ROLLBACK;")
                return
            }
        }
    }

    private func importLegacyJSON(from jsonURL: URL) {
        struct LegacyStore: Decodable {
            var items: [MediaLibraryItem]
            var folders: [URL]
            var views: [LibraryView]
            var playlists: [LibraryPlaylist]
        }
        guard let data = try? Data(contentsOf: jsonURL),
              var store = try? JSONDecoder().decode(LegacyStore.self, from: data) else { return }
        for i in store.items.indices { store.items[i].id = MediaLibraryItem.id(for: store.items[i].url) }
        saveLibrary(items: store.items, folders: store.folders, views: store.views, playlists: store.playlists)
    }

    // MARK: - Media Library CRUD

    public func loadLibrary() -> LibrarySnapshot {
        lock.lock(); defer { lock.unlock() }
        var items: [MediaLibraryItem] = []
        // rowid keeps the order the library was saved in
        withStatement("SELECT url, title, artist, album, length, track_number, genre, year, comment, is_video, modified, id FROM library_items ORDER BY rowid;") { stmt in
            while sqlite3_step(stmt) == SQLITE_ROW {
                var item = MediaLibraryItem(url: Self.storedURL(Self.text(stmt, 0)), title: Self.text(stmt, 1), id: Self.text(stmt, 11))
                item.artist = Self.text(stmt, 2)
                item.album = Self.text(stmt, 3)
                item.length = sqlite3_column_double(stmt, 4)
                item.trackNumber = Int(sqlite3_column_int(stmt, 5))
                item.genre = Self.text(stmt, 6)
                item.year = Self.text(stmt, 7)
                item.comment = Self.text(stmt, 8)
                item.isVideo = sqlite3_column_int(stmt, 9) != 0
                if sqlite3_column_type(stmt, 10) != SQLITE_NULL { item.modified = sqlite3_column_double(stmt, 10) }
                items.append(item)
            }
        }

        var folders: [URL] = []
        withStatement("SELECT path FROM library_folders ORDER BY path;") { stmt in
            while sqlite3_step(stmt) == SQLITE_ROW {
                folders.append(URL(fileURLWithPath: Self.text(stmt, 0)))
            }
        }

        var views: [LibraryView] = []
        withStatement("SELECT id, name, query, artist_album_browser FROM library_views ORDER BY position;") { stmt in
            while sqlite3_step(stmt) == SQLITE_ROW {
                let id = UUID(uuidString: Self.text(stmt, 0)) ?? UUID()
                views.append(LibraryView(id: id, name: Self.text(stmt, 1), query: Self.text(stmt, 2),
                                         artistAlbumBrowser: sqlite3_column_int(stmt, 3) != 0))
            }
        }

        var tracksByPlaylist: [String: [TrackItem]] = [:]
        withStatement("SELECT playlist_id, url, title, artist, duration FROM library_playlist_tracks ORDER BY playlist_id, position;") { stmt in
            while sqlite3_step(stmt) == SQLITE_ROW {
                tracksByPlaylist[Self.text(stmt, 0), default: []].append(
                    TrackItem(url: Self.storedURL(Self.text(stmt, 1)), title: Self.text(stmt, 2), artist: Self.text(stmt, 3),
                              duration: sqlite3_column_double(stmt, 4)))
            }
        }

        var playlists: [LibraryPlaylist] = []
        withStatement("SELECT id, name FROM library_playlists ORDER BY position;") { stmt in
            while sqlite3_step(stmt) == SQLITE_ROW {
                let rawID = Self.text(stmt, 0)
                playlists.append(LibraryPlaylist(id: UUID(uuidString: rawID) ?? UUID(), name: Self.text(stmt, 1), tracks: tracksByPlaylist[rawID] ?? []))
            }
        }
        return LibrarySnapshot(items: items, folders: folders, views: views, playlists: playlists)
    }

    /// `saveLibrary` on a queue of its own, in the order of the calls
    func saveLibraryLater(_ library: LibrarySnapshot) {
        waiting.withLock { $0 = library }
        saves.async { [self] in
            guard let library = waiting.withLock({ library in defer { library = nil }; return library }) else { return }
            if !saveLibrary(items: library.items, folders: library.folders, views: library.views, playlists: library.playlists), !isReadOnly {
                Self.log.error("The library wasn't saved")
            }
        }
    }

    func waitForSaves() { saves.sync {} }

    /// Replaces the whole library in one transaction: any failed row rolls everything back, so a save never loses data.
    @discardableResult
    public func saveLibrary(items: [MediaLibraryItem], folders: [URL], views: [LibraryView], playlists: [LibraryPlaylist]) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return transaction {
            exec("DELETE FROM library_items;")
            withStatement("INSERT OR REPLACE INTO library_items (id, url, title, artist, album, length, track_number, genre, year, comment, is_video, modified) VALUES (?,?,?,?,?,?,?,?,?,?,?,?);") { stmt in
                for item in items {
                    sqlite3_reset(stmt)
                    Self.bind(stmt, 1, item.id)
                    Self.bind(stmt, 2, Self.storageString(item.url))
                    Self.bind(stmt, 3, item.title)
                    Self.bind(stmt, 4, item.artist)
                    Self.bind(stmt, 5, item.album)
                    sqlite3_bind_double(stmt, 6, item.length)
                    sqlite3_bind_int64(stmt, 7, Int64(item.trackNumber))
                    Self.bind(stmt, 8, item.genre)
                    Self.bind(stmt, 9, item.year)
                    Self.bind(stmt, 10, item.comment)
                    sqlite3_bind_int(stmt, 11, item.isVideo ? 1 : 0)
                    if let modified = item.modified { sqlite3_bind_double(stmt, 12, modified) } else { sqlite3_bind_null(stmt, 12) }
                    step(stmt)
                }
            }

            exec("DELETE FROM library_folders;")
            withStatement("INSERT OR IGNORE INTO library_folders (path) VALUES (?);") { stmt in
                for folder in folders {
                    sqlite3_reset(stmt)
                    Self.bind(stmt, 1, folder.standardizedFileURL.path)
                    step(stmt)
                }
            }

            exec("DELETE FROM library_views;")
            withStatement("INSERT OR REPLACE INTO library_views (id, name, query, artist_album_browser, position) VALUES (?,?,?,?,?);") { stmt in
                for (pos, view) in views.enumerated() {
                    sqlite3_reset(stmt)
                    Self.bind(stmt, 1, view.id.uuidString)
                    Self.bind(stmt, 2, view.name)
                    Self.bind(stmt, 3, view.query)
                    sqlite3_bind_int(stmt, 4, view.artistAlbumBrowser ? 1 : 0)
                    sqlite3_bind_int64(stmt, 5, Int64(pos))
                    step(stmt)
                }
            }

            exec("DELETE FROM library_playlist_tracks;")
            exec("DELETE FROM library_playlists;")
            withStatement("INSERT OR REPLACE INTO library_playlists (id, name, position) VALUES (?,?,?);") { pStmt in
                withStatement("INSERT OR REPLACE INTO library_playlist_tracks (playlist_id, position, url, title, artist, duration) VALUES (?,?,?,?,?,?);") { tStmt in
                    for (pos, pl) in playlists.enumerated() {
                        sqlite3_reset(pStmt)
                        Self.bind(pStmt, 1, pl.id.uuidString)
                        Self.bind(pStmt, 2, pl.name)
                        sqlite3_bind_int64(pStmt, 3, Int64(pos))
                        step(pStmt)
                        for (tPos, track) in pl.tracks.enumerated() {
                            sqlite3_reset(tStmt)
                            Self.bind(tStmt, 1, pl.id.uuidString)
                            sqlite3_bind_int64(tStmt, 2, Int64(tPos))
                            Self.bind(tStmt, 3, Self.storageString(track.url))
                            Self.bind(tStmt, 4, track.title)
                            Self.bind(tStmt, 5, track.artist)
                            sqlite3_bind_double(tStmt, 6, track.duration)
                            step(tStmt)
                        }
                    }
                }
            }
        }
    }

    // MARK: - SQLite Helpers

    /// Runs `body` between BEGIN and COMMIT; rolls back if any statement in it failed. Call with `lock` held.
    func transaction(_ body: () -> Void) -> Bool {
        guard !isReadOnly, exec("BEGIN IMMEDIATE;") else { return false }
        statementFailed = false
        body()
        if !statementFailed, exec("COMMIT;") { return true }
        exec("ROLLBACK;")
        return false
    }

    @discardableResult
    private func exec(_ sql: String) -> Bool {
        guard let db, sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else {
            statementFailed = true
            return false
        }
        return true
    }

    func withStatement(_ sql: String, _ body: (OpaquePointer) -> Void) {
        var stmt: OpaquePointer?
        guard let db, sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            statementFailed = true
            return
        }
        defer { sqlite3_finalize(stmt) }
        body(stmt)
    }

    /// Runs a write statement; a failure marks the surrounding transaction for rollback.
    func step(_ stmt: OpaquePointer) {
        if sqlite3_step(stmt) != SQLITE_DONE { statementFailed = true }
    }

    static func placeholders(_ count: Int) -> String {
        Array(repeating: "?", count: count).joined(separator: ",")
    }

    /// Local files are stored as paths, everything else (a CUE track or a song of an NSF too: "#t=", "#track=") as the URL string.
    private static func storageString(_ url: URL) -> String {
        url.isFileURL && url.fragment == nil ? url.path : url.absoluteString
    }

    /// `isDirectory` given: without it URL asks the disk about each path, and 19,000 songs on a NAS kept the windows from opening for minutes
    private static func storedURL(_ raw: String) -> URL {
        let file = URL(fileURLWithPath: raw, isDirectory: false)
        return raw.contains("://") ? URL(string: raw) ?? file : file
    }

    static func bind(_ stmt: OpaquePointer, _ index: Int32, _ value: String) {
        sqlite3_bind_text(stmt, index, value, -1, sqliteTransient)
    }

    static func text(_ stmt: OpaquePointer, _ index: Int32) -> String {
        guard let cStr = sqlite3_column_text(stmt, index) else { return "" }
        return String(cString: cStr)
    }
}
