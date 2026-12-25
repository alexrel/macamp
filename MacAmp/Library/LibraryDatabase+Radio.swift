import Foundation
import SQLite3

extension LibraryDatabase {
    // MARK: - Radio Catalog CRUD

    /// Replaces one provider's stations in one transaction (a failed row keeps the old list).
    @discardableResult
    public func replaceStations(_ stations: [RadioStation], forProvider providerId: String, updatedAt: Date = Date()) -> Bool {
        lock.lock(); defer { lock.unlock() }
        let ts = updatedAt.timeIntervalSince1970
        return transaction {
            withStatement("DELETE FROM radio_stations WHERE provider_id = ?;") { stmt in
                Self.bind(stmt, 1, providerId)
                step(stmt)
            }
            withStatement("""
                INSERT OR REPLACE INTO radio_stations
                (provider_id, station_id, name, url_resolved, tags, genre, country, country_code, language, codec, bitrate, votes, click_count, homepage, fetched_at)
                VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?);
                """) { stmt in
                for s in stations {
                    sqlite3_reset(stmt)
                    Self.bind(stmt, 1, providerId)
                    Self.bind(stmt, 2, s.stationuuid)
                    Self.bind(stmt, 3, s.name)
                    Self.bind(stmt, 4, s.url_resolved)
                    Self.bind(stmt, 5, s.tags)
                    Self.bind(stmt, 6, s.genre)
                    Self.bind(stmt, 7, s.country)
                    Self.bind(stmt, 8, s.countrycode.uppercased())
                    Self.bind(stmt, 9, s.language.lowercased())
                    Self.bind(stmt, 10, s.codec)
                    sqlite3_bind_int64(stmt, 11, Int64(s.bitrate))
                    sqlite3_bind_int64(stmt, 12, Int64(s.votes))
                    sqlite3_bind_int64(stmt, 13, Int64(s.clickcount))
                    Self.bind(stmt, 14, s.homepage)
                    sqlite3_bind_double(stmt, 15, ts)
                    step(stmt)
                }
            }
            withStatement("INSERT OR REPLACE INTO radio_sources_meta (provider_id, updated_at, station_count, last_error) VALUES (?,?,?,'');") { stmt in
                Self.bind(stmt, 1, providerId)
                sqlite3_bind_double(stmt, 2, ts)
                sqlite3_bind_int64(stmt, 3, Int64(stations.count))
                step(stmt)
            }
        }
    }

    public func recordSourceError(_ message: String, forProvider providerId: String) {
        lock.lock(); defer { lock.unlock() }
        guard !isReadOnly else { return }
        withStatement("""
            INSERT INTO radio_sources_meta (provider_id, updated_at, station_count, last_error) VALUES (?, 0, 0, ?)
            ON CONFLICT(provider_id) DO UPDATE SET last_error = excluded.last_error;
            """) { stmt in
            Self.bind(stmt, 1, providerId)
            Self.bind(stmt, 2, message)
            step(stmt)
        }
    }

    public func sourceMeta(for providerId: String) -> RadioSourceMeta? {
        lock.lock(); defer { lock.unlock() }
        var meta: RadioSourceMeta?
        withStatement("SELECT updated_at, station_count, last_error FROM radio_sources_meta WHERE provider_id = ?;") { stmt in
            Self.bind(stmt, 1, providerId)
            if sqlite3_step(stmt) == SQLITE_ROW {
                meta = RadioSourceMeta(
                    providerId: providerId,
                    updatedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 0)),
                    stationCount: Int(sqlite3_column_int64(stmt, 1)),
                    lastError: Self.text(stmt, 2)
                )
            }
        }
        return meta
    }

    func hasLanguages(forProvider providerId: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        var found = false
        withStatement("SELECT 1 FROM radio_stations WHERE provider_id = ? AND language != '' LIMIT 1;") { stmt in
            Self.bind(stmt, 1, providerId)
            found = sqlite3_step(stmt) == SQLITE_ROW
        }
        return found
    }

    /// Stations of the given providers, most listened first (no limit: each list is capped when fetched). `languages` (Preferences ▸ Preferred languages) only
    /// filters providers that report a language (Icecast's are guessed); a custom list is always listed.
    public func queryStations(
        search: String = "",
        providers: [String] = [],
        favoritesOnly: Bool = false,
        genre: String = "",
        languages: [String] = [],
        bandwidth: RadioDirectory.Bandwidth = .any
    ) -> [RadioStation] {
        lock.lock(); defer { lock.unlock() }
        var clauses: [String] = []
        var bindings: [String] = []

        if !providers.isEmpty {
            clauses.append("s.provider_id IN (\(Self.placeholders(providers.count)))")
            bindings += providers
        }
        if favoritesOnly {
            clauses.append("EXISTS (SELECT 1 FROM radio_favorites f WHERE f.provider_id = s.provider_id AND f.station_id = s.station_id)")
        }
        if !genre.isEmpty {
            let g = genre.lowercased()
            clauses.append("(LOWER(s.genre) = ? OR LOWER(s.tags) LIKE ?)")
            bindings += [g, "%\(g)%"]
        }
        let langs = languages.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }.filter { !$0.isEmpty }
        if !langs.isEmpty {
            let unlabeled = RadioProviderID.allCases.filter { !$0.reportsLanguage }.map(\.rawValue)
            let likes = Array(repeating: "s.language LIKE ?", count: langs.count).joined(separator: " OR ")
            clauses.append("(s.provider_id IN (\(Self.placeholders(unlabeled.count))) OR \(likes))")
            bindings += unlabeled + langs.map { "%\($0)%" }
        }
        if let min = bandwidth.minBitrate { clauses.append("s.bitrate >= \(min)") }
        if let max = bandwidth.maxBitrate { clauses.append("s.bitrate > 0 AND s.bitrate <= \(max)") }
        for word in search.lowercased().split(whereSeparator: \.isWhitespace) {
            clauses.append("(LOWER(s.name) LIKE ? OR LOWER(s.tags) LIKE ? OR LOWER(s.country) LIKE ? OR s.language LIKE ?)")
            bindings += Array(repeating: "%\(word)%", count: 4)
        }

        let whereSQL = clauses.isEmpty ? "" : "WHERE " + clauses.joined(separator: " AND ")
        let sql = """
            SELECT s.provider_id, s.station_id, s.name, s.url_resolved, s.tags, s.country, s.country_code, s.language, s.codec, s.bitrate, s.votes, s.click_count, s.homepage
            FROM radio_stations s
            \(whereSQL)
            ORDER BY s.click_count DESC, s.votes DESC, s.name ASC;
            """
        var results: [RadioStation] = []
        withStatement(sql) { stmt in
            for (idx, value) in bindings.enumerated() { Self.bind(stmt, Int32(idx + 1), value) }
            while sqlite3_step(stmt) == SQLITE_ROW {
                results.append(RadioStation(
                    providerId: Self.text(stmt, 0),
                    stationuuid: Self.text(stmt, 1),
                    name: Self.text(stmt, 2),
                    url_resolved: Self.text(stmt, 3),
                    tags: Self.text(stmt, 4),
                    bitrate: Int(sqlite3_column_int64(stmt, 9)),
                    clickcount: Int(sqlite3_column_int64(stmt, 11)),
                    codec: Self.text(stmt, 8),
                    country: Self.text(stmt, 5),
                    countrycode: Self.text(stmt, 6),
                    language: Self.text(stmt, 7),
                    votes: Int(sqlite3_column_int64(stmt, 10)),
                    homepage: Self.text(stmt, 12)
                ))
            }
        }
        return results
    }

    /// The most used genres of the given providers, for the Genre box.
    public func radioGenres(providers: [String] = []) -> [String] {
        lock.lock(); defer { lock.unlock() }
        let filter = providers.isEmpty ? "" : "AND provider_id IN (\(Self.placeholders(providers.count)))"
        var genres: [String] = []
        withStatement("SELECT genre, COUNT(*) c FROM radio_stations WHERE genre != '' \(filter) GROUP BY LOWER(genre) ORDER BY c DESC LIMIT \(Self.radioGenreCount);") { stmt in
            for (i, p) in providers.enumerated() { Self.bind(stmt, Int32(i + 1), p) }
            while sqlite3_step(stmt) == SQLITE_ROW { genres.append(Self.text(stmt, 0)) }
        }
        return genres
    }

    /// Favorite stations as `RadioStation.id` values ("provider:station").
    public func favoriteKeys() -> Set<String> {
        lock.lock(); defer { lock.unlock() }
        var keys: Set<String> = []
        withStatement("SELECT provider_id, station_id FROM radio_favorites;") { stmt in
            while sqlite3_step(stmt) == SQLITE_ROW {
                keys.insert(RadioStation.key(providerId: Self.text(stmt, 0), stationId: Self.text(stmt, 1)))
            }
        }
        return keys
    }

    public func setFavorite(providerId: String, stationId: String, isFavorite: Bool) {
        lock.lock(); defer { lock.unlock() }
        guard !isReadOnly else { return }
        let sql = isFavorite
            ? "INSERT OR REPLACE INTO radio_favorites (provider_id, station_id, added_at) VALUES (?,?,?);"
            : "DELETE FROM radio_favorites WHERE provider_id = ? AND station_id = ?;"
        withStatement(sql) { stmt in
            Self.bind(stmt, 1, providerId)
            Self.bind(stmt, 2, stationId)
            if isFavorite { sqlite3_bind_double(stmt, 3, Date().timeIntervalSince1970) }
            step(stmt)
        }
    }
}
