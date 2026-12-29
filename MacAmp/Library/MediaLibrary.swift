import Foundation

/// One entry of the Media Library, with Winamp's columns: Artist, Title, Album, Length, Track #, Genre, Year, Filename.
public struct MediaLibraryItem: Codable, Identifiable, Hashable {
    public let url: URL
    public var title: String
    public var artist: String = ""
    public var album: String = ""
    /// From files, the database and servers: a length no clock can show counts as unknown
    public var length: TimeInterval = 0 {
        didSet { if !(length.isFinite && abs(length) < AppConstants.Audio.maxTrackSeconds) { length = 0 } }
    }
    public var trackNumber: Int = 0
    public var genre: String = ""
    public var year: String = ""
    public var comment: String = ""
    public var isVideo: Bool = false
    /// The file's modification time (reference-date seconds) when its tags were read: Rescan skips it while unchanged
    public var modified: TimeInterval?
    /// Kept, not worked out each time: standardizing a path asks the disk, and lists compare ids by the hundred thousand
    public internal(set) var id = ""

    private enum CodingKeys: String, CodingKey { case url, title, artist, album, length, trackNumber, genre, year, comment, isVideo, modified }

    public init(url: URL, title: String, artist: String = "", id: String? = nil) {
        self.url = url
        self.title = title
        self.artist = artist
        self.id = id ?? Self.id(for: url)
    }

    static func id(for url: URL) -> String { url.isFileURL ? url.standardizedFileURL.path : url.absoluteString }

    public var track: TrackItem { TrackItem(url: url, title: title, artist: artist, duration: length) }
}

/// A user view (Library ▸ Add new view): a query shown as a simple list or as an artist / album browser.
public struct LibraryView: Codable, Identifiable, Hashable {
    public var id = UUID()
    public var name: String
    public var query: String
    public var artistAlbumBrowser: Bool = false
}

/// A playlist kept in the library (Library ▸ Playlists).
public struct LibraryPlaylist: Codable, Identifiable, Equatable {
    public var id = UUID()
    public var name: String
    public var tracks: [TrackItem]
}

/// Winamp's Media Library database: the files of the folders you added, saved views and playlists.
/// Stored in SQLite (Application Support/MacAmp/library.sqlite) with one-time import from legacy library.json.
@MainActor
public final class MediaLibrary: ObservableObject {
    public static let shared = MediaLibrary(database: .shared)

    @Published public private(set) var items: [MediaLibraryItem] = []
    @Published public private(set) var folders: [URL] = []
    @Published public var views: [LibraryView] = []
    @Published public var playlists: [LibraryPlaylist] = []
    @Published public private(set) var scanningFolder: URL?
    @Published public private(set) var scannedCount = 0

    private let database: LibraryDatabase
    /// The library folders macOS watches while MacAmp runs (Winamp 5's watch folders); nil until `watchFolders()`
    private var watch: FolderWatch?
    private var watching = false

    public init(database: LibraryDatabase) {
        self.database = database
        let snap = database.loadLibrary()
        items = snap.items
        folders = snap.folders
        views = snap.views
        playlists = snap.playlists
        if views.isEmpty { views = MediaLibrary.defaultViews }
    }

    /// Local Media ▸ Audio / Video, as Winamp ships them.
    static let defaultViews = [
        LibraryView(name: "Audio", query: "type = 0", artistAlbumBrowser: true),
        LibraryView(name: "Video", query: "type = 1"),
    ]

    /// Off the main thread: a big library takes a third of a second to write
    public func save() {
        database.saveLibraryLater(.init(items: items, folders: folders, views: views, playlists: playlists))
    }

    /// Before MacAmp quits: every change is on disk
    public func finishSaving() { database.waitForSaves() }

    // MARK: Folders and scanning

    /// Library ▸ Add directory to library: remembers the folder and adds its audio files.
    public func addDirectory(_ folder: URL) async {
        let folder = folder.standardizedFileURL
        if !folders.contains(folder) { folders.append(folder); if watching { watchFolders() } }
        await scan(folder)
    }

    /// Preferences ▸ Library ▸ Remove: forgets the folder and its tracks (the files stay), except tracks under another library folder
    public func removeFolder(_ folder: URL) {
        folders.removeAll { $0 == folder }
        let removed = Self.prefixes(folder), kept = folders.flatMap(Self.prefixes)
        items.removeAll { Self.isInside($0, removed) && !Self.isInside($0, kept) }
        save()
        if watching { watchFolders() }
    }

    /// A folder's path as it was added and as the scan's walk names its files (the real path: /private/var for /var).
    /// `id` won't do: standardizing drops /private only while the file exists, so a deleted file's id changes
    nonisolated static func prefixes(_ folder: URL) -> [String] {
        Set([folder.path, FolderWatch.realPath(folder)]).map { $0.hasSuffix("/") ? $0 : $0 + "/" }
    }

    nonisolated static func isInside(_ item: MediaLibraryItem, _ prefixes: [String]) -> Bool {
        item.url.isFileURL && prefixes.contains { item.url.path.hasPrefix($0) }
    }

    /// Starts watching the library folders, or restarts it after they change: macOS wakes MacAmp only when something in
    /// them changes, and just the changed folder is rescanned (no timer: nothing runs while idle)
    public func watchFolders() {
        watching = true
        watch = folders.isEmpty ? nil : FolderWatch(folders) { [weak self] changed in Task { await self?.refresh(changed) } }
    }

    /// Folders macOS reported changed: files gone from them leave the Library, new and changed ones are read.
    /// A folder that is gone itself (an unmounted NAS share) is left alone, so its tracks stay until it is back
    func refresh(_ changed: [URL]) async {
        let present = changed.filter { FileManager.default.fileExists(atPath: $0.path) }
        let inside = present.flatMap(Self.prefixes)
        let files = items.filter { Self.isInside($0, inside) }.map(\.url)
        let gone = await Task.detached(priority: .utility) { Set(files.filter { !FileManager.default.fileExists(atPath: $0.path) }) }.value
        let before = items.count
        items.removeAll { gone.contains($0.url) }
        if items.count != before { save() }
        for folder in present { await scan(folder) }
    }

    /// Re-reads every library folder: new files are added, tags of changed files refreshed (unchanged ones are skipped),
    /// deleted files leave.
    public func rescan() async {
        for folder in folders { await scan(folder) }
    }

    /// A NAS share of 19,000 tracks takes two minutes to walk and ten to read (issue #20): tracks show up a batch at a time
    /// and are saved along the way, so the Library isn't blank for minutes and quitting midway keeps what was read
    nonisolated static let scanBatch = 50
    /// A save rewrites the whole library, so a scan saves at most this often
    static let scanSaveInterval: TimeInterval = 30

    private func scan(_ folder: URL) async {
        scanningFolder = folder
        scannedCount = 0
        var saved = Date()
        // Tags read before, from a file that hasn't changed since: not read again (a rescan of a NAS takes seconds)
        let known = Dictionary(items.compactMap { item in item.modified.map { (item.id, $0) } }, uniquingKeysWith: { a, _ in a })
        var found: Set<String> = []
        for await files in MediaLibrary.audioFileBatches(in: folder) {
            // Off the main thread: standardizing a path asks the disk, and a NAS answers slowly
            let (ids, changed) = await Task.detached(priority: .utility) {
                let ids = files.map { MediaLibraryItem.id(for: $0) }
                return (ids, zip(files, ids).filter { url, id in
                    guard let was = known[id], let now = MediaLibrary.modified(url) else { return true }
                    return was != now
                }.map(\.0))
            }.value
            found.formUnion(ids)
            let read = changed.isEmpty ? [] : await MediaLibrary.readItems(changed)
            // Removed from the Library meanwhile (a NAS scan takes minutes): its tracks must not come back
            guard folders.contains(where: { folder.path == $0.path || Self.prefixes($0).contains { folder.path.hasPrefix($0) } }) else { break }
            if !read.isEmpty { merge(read) }
            scannedCount += files.count
            if Date().timeIntervalSince(saved) > Self.scanSaveInterval { save(); saved = Date() }
        }
        await removeMissing(in: folder, found: found)
        // Off the main thread: 19,000 paths take half a second to sort
        let unsorted = items
        let sorted = await Task.detached { Self.byPath(unsorted) }.value
        items = items == unsorted ? sorted : Self.byPath(items) // changed meanwhile: what is there now
        scanningFolder = nil
        save()
    }

    /// Tracks of `folder` the walk hasn't `found` leave if their files are gone. Not when it found none, or the folder is
    /// empty or gone by the end: that's what an unmounted NAS share looks like, and its tracks stay until it is back
    private func removeMissing(in folder: URL, found: Set<String>) async {
        guard !found.isEmpty else { return }
        let inside = Self.prefixes(folder)
        let unseen = items.filter { !found.contains($0.id) && Self.isInside($0, inside) }.map(\.url)
        guard !unseen.isEmpty else { return }
        let gone = await Task.detached(priority: .utility) {
            let gone = Set(unseen.filter { !FileManager.default.fileExists(atPath: $0.path) })
            return (try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.isEmpty == false ? gone : []
        }.value
        items.removeAll { gone.contains($0.url) }
    }

    nonisolated private static func byPath(_ items: [MediaLibraryItem]) -> [MediaLibraryItem] {
        items.sorted { $0.id.localizedStandardCompare($1.id) == .orderedAscending }
    }

    /// Read tracks into the library unsorted (sorting 27,000 paths takes 0.7 s): known files get their new tags, new ones go last
    private func merge(_ read: [MediaLibraryItem]) {
        var fresh = Dictionary(read.map { ($0.id, $0) }, uniquingKeysWith: { _, new in new })
        items = items.map { fresh.removeValue(forKey: $0.id) ?? $0 } + fresh.values
    }

    /// The folder's audio files in batches of `scanBatch`, each sent as soon as the walk has found it
    nonisolated static func audioFileBatches(in folder: URL) -> AsyncStream<[URL]> {
        AsyncStream { continuation in
            let walk = Task.detached(priority: .utility) {
                // The modification time comes with the folder listing: no extra trip to the NAS per file
                let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles])
                var batch: [URL] = []
                while !Task.isCancelled, let url = files?.nextObject() as? URL {
                    guard AppConstants.Audio.supportedExtensions.contains(url.pathExtension.lowercased()) else { continue }
                    batch.append(url)
                    if batch.count == scanBatch { continuation.yield(batch); batch = [] }
                }
                if !batch.isEmpty { continuation.yield(batch) }
                continuation.finish()
            }
            continuation.onTermination = { _ in walk.cancel() }
        }
    }

    /// A file's modification time as `MediaLibraryItem.modified` keeps it
    nonisolated static func modified(_ url: URL) -> TimeInterval? {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate?.timeIntervalSinceReferenceDate
    }

    /// Tags and length of each file, a few files at a time.
    nonisolated static func readItems(_ files: [URL]) async -> [MediaLibraryItem] {
        await withTaskGroup(of: MediaLibraryItem?.self) { group in
            var results: [MediaLibraryItem] = []
            var next = 0
            func add(_ url: URL) { group.addTask { await item(for: url) } }
            while next < min(AppConstants.Audio.metadataReaderLimit, files.count) { add(files[next]); next += 1 }
            while let result = await group.next() {
                if let result { results.append(result) }
                if next < files.count { add(files[next]); next += 1 }
            }
            return results
        }
    }

    nonisolated static func item(for url: URL) async -> MediaLibraryItem? {
        let meta = await AudioMetadataService.shared.readTagsAndLength(from: url)
        let v2 = meta.id3v2, v1 = meta.id3v1
        let fileName = url.deletingPathExtension().lastPathComponent
        func pick(_ a: String, _ b: String) -> String { !a.isEmpty ? a : (ID3v1Tag.isPlaceholder(b) ? "" : b) }
        var item = MediaLibraryItem(url: url, title: pick(v2.title, v1.title))
        if item.title.isEmpty || item.title == fileName { item.title = fileName }
        item.artist = pick(v2.artist, v1.artist)
        item.album = pick(v2.album, v1.album)
        item.genre = v2.genre.isEmpty && v1.genreIndex < ID3Genre.allGenres.count ? ID3Genre.name(for: v1.genreIndex) : v2.genre
        item.year = pick(v2.year, v1.year)
        item.comment = pick(v2.comment, v1.comment)
        item.trackNumber = Int(v2.trackNumber.split(separator: "/").first ?? "") ?? Int(v1.trackNumber)
        item.length = MIDIRenderer.isMIDI(url) ? MIDIRenderer.duration(of: url) : meta.techInfo.duration
        item.isVideo = VideoController.isVideo(url)
        item.modified = modified(url)
        return item
    }

    /// Library ▸ Compact library: forget files that no longer exist. Returns how many were removed.
    @discardableResult
    public func compact() async -> Int {
        let files = items.map(\.url).filter(\.isFileURL)
        let gone = await Task.detached { Set(files.filter { !FileManager.default.fileExists(atPath: $0.path) }) }.value
        let before = items.count
        items.removeAll { gone.contains($0.url) }
        save()
        return before - items.count
    }

    /// Adds tracks directly (dropped files, extracted CD tracks).
    public func add(_ newItems: [MediaLibraryItem]) {
        var byID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for item in newItems { byID[item.id] = item }
        items = byID.values.sorted { $0.id.localizedStandardCompare($1.id) == .orderedAscending }
        save()
    }

    // MARK: Search and views

    /// The search box: every word must appear in artist, title, album, genre or file name.
    public static func filter(_ items: [MediaLibraryItem], search: String) -> [MediaLibraryItem] {
        let words = search.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return items }
        return items.filter { item in
            let haystack = [item.artist, item.title, item.album, item.genre, item.url.lastPathComponent].joined(separator: " ").lowercased()
            return words.allSatisfy(haystack.contains)
        }
    }

    public func items(for view: LibraryView?) -> [MediaLibraryItem] {
        guard let view, let query = try? LibraryQuery.parse(view.query) else { return items }
        return items.filter(query.matches)
    }

    // MARK: Playlists

    /// Library ▸ Remove from library: forgets the items; the files stay on disk.
    public func remove(_ ids: Set<String>) {
        items.removeAll { ids.contains($0.id) }
        save()
    }

    public func createPlaylist(named name: String, tracks: [TrackItem] = []) {
        playlists.append(LibraryPlaylist(name: name, tracks: tracks))
        save()
    }

    public func removePlaylist(_ id: UUID) {
        playlists.removeAll { $0.id == id }
        save()
    }
}

/// FSEvents on the library folders. Events come per changed folder, a moment after the change (`watchLatency` gathers a copy
/// of many files into one), on the main queue
final class FolderWatch {
    private let folders: [URL]
    private let onChange: ([URL]) -> Void
    private var stream: FSEventStreamRef?

    init(_ folders: [URL], onChange: @escaping ([URL]) -> Void) {
        self.folders = folders
        self.onChange = onChange
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, _, paths, _, _ in
            guard let info, let paths = unsafeBitCast(paths, to: NSArray.self) as? [String] else { return }
            let watch = Unmanaged<FolderWatch>.fromOpaque(info).takeUnretainedValue()
            let changed = FolderWatch.libraryFolders(paths, in: watch.folders)
            if !changed.isEmpty { watch.onChange(changed) }
        }
        guard let stream = FSEventStreamCreate(nil, callback, &context, folders.map(\.path) as CFArray,
                                               FSEventStreamEventId(kFSEventStreamEventIdSinceNow), AppConstants.Library.watchLatency,
                                               FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes)) else { return }
        self.stream = stream
        FSEventStreamSetDispatchQueue(stream, .main)
        FSEventStreamStart(stream)
    }

    deinit {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }

    /// FSEvents names real paths (/private/tmp for /tmp): each is put back under the library folder it is in, once
    static func libraryFolders(_ paths: [String], in folders: [URL]) -> [URL] {
        var changed: [URL] = []
        for path in paths {
            let path = path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
            for folder in folders {
                let real = realPath(folder)
                guard path == real || path.hasPrefix(real + "/") else { continue }
                let url = URL(fileURLWithPath: folder.path + path.dropFirst(real.count))
                if !changed.contains(url) { changed.append(url) }
            }
        }
        return changed
    }

    /// The path as FSEvents names it; `resolvingSymlinksInPath` won't do: it turns /private/tmp back into /tmp
    static func realPath(_ folder: URL) -> String {
        guard let real = realpath(folder.path, nil) else { return folder.path }
        defer { free(real) }
        return String(cString: real)
    }
}
