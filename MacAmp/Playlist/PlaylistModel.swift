import Foundation
import AVFoundation
import AudioToolbox

public class PlaylistModel: ObservableObject {
    /// Not @Published: its setter copies the whole array on every change, 3 ms per tag read in a 19 000-track list.
    /// A didSet that doesn't read oldValue lets `tracks[i] = ...` and `append` work in place.
    public private(set) var tracks: [TrackItem] = [] {
        didSet {
            objectWillChange.send()
            cachedTotalDuration = nil
            cachedRunningTimeMessage = nil
            scheduleAutosave()
            onTracksChanged?()
        }
    }
    /// Called on every change to `tracks` (also each tag read in the background): keep it cheap
    public var onTracksChanged: (() -> Void)?
    /// Plug-ins that follow the selection (`playlist.selection`)
    public var onSelectionChanged: (() -> Void)?
    /// Set on the player's playlist: changes reach playlist.json shortly after, so a crash or a kill doesn't lose them
    public var autosaves = false
    private var autosaveScheduled = false

    private func scheduleAutosave() {
        guard autosaves, !autosaveScheduled else { return }
        autosaveScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + AppConstants.Playlist.autosaveDelay) { [weak self] in
            self?.flushAutosave()
        }
    }

    func flushAutosave() {
        // An untouched playlist might be empty because reading the saved file failed.
        guard autosaveScheduled else { return }
        autosaveScheduled = false
        PersistenceManager.shared.savePlaylist(tracks)
    }
    @Published public var currentIndex: Int? = nil {
        didSet {
            if selectedIndices.isEmpty { cachedRunningTimeMessage = nil }
            if !isUpdatingShuffle { alignShuffleToCurrent() }
        }
    }
    @Published public var selectedIndices: Set<Int> = [] {
        didSet {
            cachedRunningTimeMessage = nil
            if selectedIndices != oldValue { onSelectionChanged?() }
        }
    }

    private var cachedTotalDuration: TimeInterval?
    private var cachedRunningTimeMessage: String?
    
    @Published public var isShuffle: Bool = false {
        didSet { if isShuffle && !oldValue { rebuildShuffleOrder() } }
    }
    @Published public var isRepeat: Bool = false
    
    /// Shuffle play order stored by track ID, so sorting/moving/removing tracks never invalidates it.
    /// Entries before `shufflePosition` are history (Previous), entries after it are still unplayed.
    private var shuffleOrder: [UUID] = []
    private var shufflePosition: Int = 0
    private var isUpdatingShuffle = false

    /// Whether the current track is playing or paused
    public var isCurrentPlaying: (() -> Bool)?
    /// The playing track was removed: this one took its place as the current track, but hasn't been played yet
    private var waitingID: UUID?
    private var waitingTrack: TrackItem? { waitingID == nil ? nil : currentTrack.flatMap { $0.id == waitingID ? $0 : nil } }
    /// The current track was loaded: `next()` goes on from it
    public func currentStarted() { waitingID = nil }
    
    public init() {}
    
    public var currentTrack: TrackItem? {
        guard let idx = currentIndex, idx >= 0, idx < tracks.count else { return nil }
        return tracks[idx]
    }
    
    public var totalDuration: TimeInterval {
        if let cachedTotalDuration { return cachedTotalDuration }
        let duration = tracks.reduce(0) { $0 + $1.duration }
        cachedTotalDuration = duration
        return duration
    }
    
    public var selectedDuration: TimeInterval {
        if selectedIndices.isEmpty {
            if let cur = currentTrack {
                return cur.duration
            }
            return 0
        }
        return selectedIndices.reduce(0) { sum, idx in
            if idx >= 0 && idx < tracks.count {
                return sum + tracks[idx].duration
            }
            return sum
        }
    }
    
    public static func formatTime(_ seconds: TimeInterval) -> String {
        let total = Int(seconds)
        let hours = total / 3600
        let mins = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, mins, secs)
        } else {
            return String(format: "%d:%02d", mins, secs)
        }
    }
    
    public var formattedTotalDuration: String {
        PlaylistModel.formatTime(totalDuration)
    }
    
    public var runningTimeMessage: String {
        if let cachedRunningTimeMessage { return cachedRunningTimeMessage }
        let selStr = PlaylistModel.formatTime(selectedDuration)
        let message = "\(selStr)/\(formattedTotalDuration)"
        cachedRunningTimeMessage = message
        return message
    }
    
    // MARK: - Mutating Methods
    public func add(track: TrackItem) {
        tracks.append(track)
        if currentIndex == nil {
            currentIndex = 0
        }
        syncShuffleOrder()
        prefetchMetadata(for: [track.id])
    }
    
    public func add(tracks newTracks: [TrackItem]) {
        tracks.append(contentsOf: newTracks)
        if currentIndex == nil && !tracks.isEmpty {
            currentIndex = 0
        }
        syncShuffleOrder()
        prefetchMetadata(for: newTracks.map { $0.id })
    }
    
    /// Inserts tracks before `index` (clamped; `tracks.count` = append), keeping the current track,
    /// selection and shuffle order pointing at the same songs. Used for drops into the playlist.
    public func insert(tracks newTracks: [TrackItem], at index: Int) {
        guard !newTracks.isEmpty else { return }
        let position = max(0, min(index, tracks.count))
        let currentID = currentTrack?.id
        tracks.insert(contentsOf: newTracks, at: position)
        if let currentID {
            currentIndex = tracks.firstIndex { $0.id == currentID }
        } else {
            currentIndex = position
        }
        selectedIndices = Set(position..<(position + newTracks.count))
        syncShuffleOrder()
        prefetchMetadata(for: newTracks.map { $0.id })
    }
    
    public func updateTrack(id: UUID, duration: TimeInterval? = nil, artist: String? = nil, title: String? = nil) {
        guard let idx = tracks.firstIndex(where: { $0.id == id }) else { return }
        updateTrack(at: idx, duration: duration, artist: artist, title: title)
    }
    
    public func updateTrack(url: URL, duration: TimeInterval? = nil, artist: String? = nil, title: String? = nil) {
        guard let idx = tracks.firstIndex(where: { $0.url == url }) else { return }
        updateTrack(at: idx, duration: duration, artist: artist, title: title)
    }
    
    public func updateTrack(at index: Int, duration: TimeInterval? = nil, artist: String? = nil, title: String? = nil) {
        guard index >= 0, index < tracks.count else { return }
        let old = tracks[index]
        let newDuration = (duration != nil && duration! > 0) ? duration! : old.duration
        let newArtist = (artist != nil && !artist!.isEmpty && artist != TrackItem.legacyUnknownArtist) ? artist! : old.artist
        let newTitle = (title != nil && !title!.isEmpty) ? title! : old.title
        
        guard newDuration != old.duration || newArtist != old.artist || newTitle != old.title else { return }
        
        tracks[index] = TrackItem(
            id: old.id,
            url: old.url,
            title: newTitle,
            artist: newArtist,
            duration: newDuration
        )
    }
    
    /// Re-reads tags of playlists saved by older versions, which stored "Unknown Artist" for untagged files
    /// and split file names on " - " (often putting the song name into the artist field).
    /// Runs off the main thread; returns immediately.
    public func migrateLegacyFileNameMetadata(completion: (() -> Void)? = nil) {
        let suspects = tracks.filter { track in
            guard track.url.isFileURL else { return false }
            let base = track.url.deletingPathExtension().lastPathComponent
            return track.artist == TrackItem.legacyUnknownArtist || "\(track.artist) - \(track.title)" == base
        }
        guard !suspects.isEmpty else {
            completion?()
            return
        }
        Task.detached(priority: .utility) { [weak self] in
            var resolved: [(UUID, (artist: String, title: String))] = []
            for track in suspects {
                resolved.append((track.id, await TrackItem.resolveArtistAndTitle(from: track.url)))
            }
            guard let model = self else { return }
            let finalResolved = resolved
            await MainActor.run {
                model.applyMigratedMetadata(finalResolved)
                completion?()
            }
        }
    }
    
    /// In one pass and one change: looking each track up from the top of a 19,000-track list took a minute.
    /// A length that couldn't be read (0) leaves the old one
    private func applyMigratedMetadata(_ resolved: [(UUID, (artist: String, title: String))], durations: [UUID: TimeInterval] = [:]) {
        let fresh = Dictionary(resolved, uniquingKeysWith: { _, last in last })
        tracks = tracks.map { old in
            guard let meta = fresh[old.id] else { return old }
            let duration = durations[old.id].flatMap { $0 > 0 ? $0 : nil } ?? old.duration
            return TrackItem(id: old.id, url: old.url, title: meta.title, artist: meta.artist, duration: duration)
        }
        flushAutosave()
    }
    
    public func setTrack(at index: Int, _ track: TrackItem) {
        guard index >= 0, index < tracks.count else { return }
        tracks[index] = track
    }
    
    /// Tracks waiting for their tags and length, read a few at a time in playlist order. (A task per added batch
    /// opened every folder of a dropped music share at once.)
    private var prefetchQueue: ArraySlice<TrackItem> = []
    private var prefetchReaders = 0

    public func prefetchMetadata(for ids: [UUID]) {
        let ids = Set(ids)
        // A plug-in's or a media server's entry has no file to read: its title would become a part of its address
        prefetchQueue += tracks.filter { $0.duration <= 0 && ($0.url.isFileURL || MacAmpNetwork.isWeb($0.url)) && ids.contains($0.id) }
        while prefetchReaders < AppConstants.Audio.metadataReaderLimit, prefetchReaders < prefetchQueue.count {
            prefetchReaders += 1
            Task { @MainActor [weak self] in
                while let target = self?.prefetchQueue.popFirst() {
                    if !target.url.isFileURL, MacAmpNetwork.isOffline { continue }
                    let resolved = await TrackItem.resolveMetadataAsync(from: target.url)
                    // Without tags the title is the file's name: the one a playlist or a station gave says more
                    let fileName = target.url.deletingPathExtension().lastPathComponent
                    let isNamed = target.title == fileName || resolved.title != TextEncoding.repairCyrillic(fileName)
                    self?.updateTrack(id: target.id, duration: resolved.duration, artist: resolved.artist, title: isNamed ? resolved.title : nil)
                }
                self?.prefetchReaders -= 1
            }
        }
    }
    
    /// Moves the waiting tracks of these rows to the front of the queue: what is on screen gets its length first,
    /// wherever the list is scrolled to, as in Winamp.
    public func prefetchFirst(_ rows: Range<Int>) {
        guard !prefetchQueue.isEmpty else { return }
        let ids = Set(tracks[rows.clamped(to: 0..<tracks.count)].lazy.filter { $0.duration <= 0 }.map(\.id))
        let shown = prefetchQueue.filter { ids.contains($0.id) }
        guard !shown.isEmpty else { return }
        prefetchQueue = ArraySlice(shown + prefetchQueue.filter { !ids.contains($0.id) })
    }
    
    public func remove(at index: Int) {
        remove(at: [index])
    }
    
    /// All in one pass: one by one, thousands of songs of a long list froze the app (#38).
    /// When the current track goes, the one after it becomes current; if it was playing, that one plays next.
    public func remove(at indices: Set<Int>) {
        let removed = indices.filter(tracks.indices.contains)
        guard !removed.isEmpty else { return }
        let waiting = waitingTrack?.id
        tracks = tracks.enumerated().filter { !removed.contains($0.offset) }.map(\.element)
        selectedIndices.subtract(removed)
        if let current = currentIndex {
            var index = current - removed.count { $0 < current }
            waitingID = waiting
            if removed.contains(current), isCurrentPlaying?() == true {
                if isShuffle {
                    let places = Dictionary(tracks.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
                    let next = shuffleOrder.dropFirst(shufflePosition + 1).first { places[$0] != nil }
                    index = next.flatMap { places[$0] } ?? index
                    waitingID = next
                } else {
                    waitingID = index < tracks.count ? tracks[index].id : nil
                }
            }
            currentIndex = tracks.isEmpty ? nil : min(index, tracks.count - 1)
        }
        syncShuffleOrder()
    }
    
    public func removeSelected() {
        remove(at: selectedIndices)
        selectedIndices.removeAll()
    }

    static func canTrashFile(_ url: URL) -> Bool {
        canTrashByName(url) && (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
    }

    /// The part of `canTrashFile` that doesn't ask the disk
    static func canTrashByName(_ url: URL) -> Bool {
        // A CUE or chiptune entry names only one track in a shared file.
        guard url.isFileURL, url.fragment == nil else { return false }
        // A playlist can name any file: only what MacAmp plays goes to the Trash from here
        return AppConstants.Audio.supportedExtensions.contains(url.pathExtension.lowercased())
    }
    
    public func crop() {
        guard !selectedIndices.isEmpty else { return }
        remove(at: Set(tracks.indices).subtracting(selectedIndices))
        selectedIndices.removeAll()
    }
    
    /// How many times the list was cleared: a folder still being added checks it to stop
    public private(set) var clearCount = 0

    public func clear() {
        clearCount += 1
        prefetchQueue = []
        tracks.removeAll()
        selectedIndices.removeAll()
        currentIndex = nil
        shuffleOrder.removeAll()
        shufflePosition = 0
    }
    
    /// Reorders the specified tracks and inserts them at destinationIndex
    public func moveTracks(from sourceIndices: Set<Int>, to destinationIndex: Int) {
        guard !sourceIndices.isEmpty, destinationIndex >= 0, destinationIndex <= tracks.count else { return }
        
        let currentTrackID = currentTrack?.id
        let sortedSources = sourceIndices.sorted()
        let itemsToMove = sortedSources.map { tracks[$0] }
        
        // Remove items from tracks
        var remainingTracks: [TrackItem] = []
        for (i, t) in tracks.enumerated() {
            if !sourceIndices.contains(i) {
                remainingTracks.append(t)
            }
        }
        
        // Calculate new insertion index taking into account removed items preceding destination
        let numRemovedBeforeDest = sortedSources.filter { $0 < destinationIndex }.count
        let adjustedDest = max(0, min(destinationIndex - numRemovedBeforeDest, remainingTracks.count))
        
        remainingTracks.insert(contentsOf: itemsToMove, at: adjustedDest)
        self.tracks = remainingTracks
        
        // Update selection to match new indices of moved items
        var newSelected: Set<Int> = []
        for i in 0..<itemsToMove.count {
            newSelected.insert(adjustedDest + i)
        }
        self.selectedIndices = newSelected
        
        // Update currentIndex to follow currently playing track
        if let curID = currentTrackID, let newIdx = tracks.firstIndex(where: { $0.id == curID }) {
            self.currentIndex = newIdx
        }
        
        syncShuffleOrder()
        flushAutosave()
    }
    
    // MARK: - Selection
    public func selectAll() {
        selectedIndices = Set(0..<tracks.count)
    }
    
    public func selectNone() {
        selectedIndices.removeAll()
    }
    
    public func invertSelection() {
        let all = Set(0..<tracks.count)
        selectedIndices = all.subtracting(selectedIndices)
    }
    
    @discardableResult
    @MainActor public func removeDeadFiles() async -> Int {
        let files = tracks.filter(\.url.isFileURL)
        // Off the main thread: a big list on a slow or network disk would freeze the windows
        let gone = await Task.detached { Set(files.filter { !FileManager.default.fileExists(atPath: $0.url.path) }.map(\.id)) }.value
        let dead = Set(tracks.indices.filter { gone.contains(tracks[$0].id) })
        guard !dead.isEmpty else { return 0 }
        remove(at: dead)
        selectedIndices.removeAll()
        return dead.count
    }
    
    @discardableResult
    public func removeDuplicates() -> Int {
        var seen = Set<URL>()
        let duplicates = Set(tracks.indices.filter { !seen.insert(tracks[$0].url).inserted })
        let current = currentTrack
        remove(at: duplicates)
        // The playing entry itself may have been the duplicate
        if let current { currentIndex = tracks.firstIndex { $0.url == current.url } }
        selectedIndices.removeAll()
        return duplicates.count
    }
    
    // MARK: - Sorting
    /// Changes the order only: the current track and the selection stay on the same entries
    private func reorder(_ change: (inout [TrackItem]) -> Void) {
        let currentID = currentTrack?.id
        let selected = Set(selectedIndices.filter(tracks.indices.contains).map { tracks[$0].id })
        change(&tracks)
        if let currentID { currentIndex = tracks.firstIndex { $0.id == currentID } }
        selectedIndices = Set(tracks.indices.filter { selected.contains(tracks[$0].id) })
        syncShuffleOrder()
    }
    
    /// Each key is made once: a URL works its path out every time it is asked, 10 s for a 19,000-track list
    private func sort(by key: (TrackItem) -> String, _ compare: (String, String) -> ComparisonResult) {
        reorder { tracks in
            tracks = tracks.map { (key($0), $0) }.sorted { compare($0.0, $1.0) == .orderedAscending }.map(\.1)
        }
    }

    public func sortByTitle() {
        reorder { $0.sort { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending } }
    }
    
    public func sortByFilename() {
        sort(by: \.url.lastPathComponent) { $0.localizedCaseInsensitiveCompare($1) }
    }
    
    /// Winamp "Sort list by path and filename"
    public func sortByPath() {
        sort(by: \.url.path) { $0.localizedStandardCompare($1) }
    }
    
    public func reverse() {
        reorder { $0.reverse() }
    }
    
    public func randomize() {
        reorder { $0.shuffle() }
    }
    
    /// Winamp "Read extended info on selection": re-reads tags and durations of the given tracks in the background.
    public func refreshMetadata(at indices: [Int], completion: (() -> Void)? = nil) {
        let targets = indices.filter { $0 >= 0 && $0 < tracks.count }.map { tracks[$0] }
            // A CUE track or a sub-song keeps its own name and length: the file's describe the whole album
            .filter { $0.url.isFileURL && $0.url.playbackRange == nil && $0.url.song == nil }
        guard !targets.isEmpty else {
            completion?()
            return
        }
        Task.detached(priority: .utility) { [weak self] in
            var resolved: [(UUID, (artist: String, title: String))] = []
            var durations: [UUID: TimeInterval] = [:]
            for track in targets {
                let read = await TrackItem.resolveMetadataAsync(from: track.url)
                resolved.append((track.id, (read.artist, read.title)))
                durations[track.id] = read.duration
            }
            guard let model = self else { return }
            let finalResolved = resolved
            let finalDurations = durations
            await MainActor.run {
                model.applyMigratedMetadata(finalResolved, durations: finalDurations)
                completion?()
            }
        }
    }
    
    /// Winamp ⌥↑ / ⌥↓: move the selected tracks one place up (-1) or down (+1); selection and the
    /// current track move with them. Nothing happens when the block is already at that end.
    @discardableResult
    public func moveSelected(by offset: Int) -> Bool {
        let selected = selectedIndices.sorted()
        guard offset == -1 || offset == 1, let first = selected.first, let last = selected.last,
              first + offset >= 0, last + offset < tracks.count else { return false }
        let currentID = currentTrack?.id
        let order = offset < 0 ? selected : selected.reversed()
        for index in order { tracks.swapAt(index, index + offset) }
        selectedIndices = Set(selected.map { $0 + offset })
        if let currentID { currentIndex = tracks.firstIndex { $0.id == currentID } }
        return true
    }
    
    // MARK: - Navigation
    /// Whether `next()` would return a track (without moving).
    public var hasNext: Bool {
        guard !tracks.isEmpty else { return false }
        if isRepeat || waitingTrack != nil { return true }
        if isShuffle { return shufflePosition + 1 < tracks.count }
        return (currentIndex.map { $0 + 1 } ?? 0) < tracks.count
    }

    /// The track `next()` would return, without moving; nil when not known yet (a new shuffle pass is drawn on the way)
    public var peekNext: TrackItem? {
        guard !tracks.isEmpty else { return nil }
        if let waitingTrack { return waitingTrack }
        if isShuffle {
            guard shuffleOrder.count == tracks.count, shufflePosition + 1 < shuffleOrder.count else { return nil }
            let id = shuffleOrder[shufflePosition + 1]
            return tracks.first { $0.id == id }
        }
        let index = currentIndex.map { $0 + 1 } ?? 0
        return index < tracks.count ? tracks[index] : (isRepeat ? tracks.first : nil)
    }

    public func next() -> TrackItem? {
        guard !tracks.isEmpty else { return nil }
        defer { waitingID = nil }
        if let waitingTrack { return waitingTrack }
        
        if isShuffle {
            if shuffleOrder.count != tracks.count { syncShuffleOrder() }
            guard !shuffleOrder.isEmpty else { return nil }
            if shufflePosition + 1 >= shuffleOrder.count {
                guard isRepeat else { return nil }
                // New pass: a new order (how new depends on the shuffle morph rate) that doesn't start
                // with the track that just finished
                shuffleOrder = PlaylistModel.morphedOrder(shuffleOrder, rate: PersistenceManager.shared.state.shuffleMorphRate)
                if shuffleOrder.count > 1, shuffleOrder.first == currentTrack?.id {
                    shuffleOrder.swapAt(0, Int.random(in: 1..<shuffleOrder.count))
                }
                shufflePosition = 0
            } else {
                shufflePosition += 1
            }
            return selectShuffleEntry()
        } else {
            guard let cur = currentIndex else {
                currentIndex = 0
                return tracks.first
            }
            let nextIdx = cur + 1
            if nextIdx < tracks.count {
                currentIndex = nextIdx
                return tracks[nextIdx]
            } else if isRepeat {
                currentIndex = 0
                return tracks.first
            }
            return nil
        }
    }
    
    public func previous() -> TrackItem? {
        guard !tracks.isEmpty else { return nil }
        waitingID = nil
        
        if isShuffle {
            if shuffleOrder.count != tracks.count { syncShuffleOrder() }
            guard !shuffleOrder.isEmpty else { return nil }
            shufflePosition = max(0, shufflePosition - 1)
            return selectShuffleEntry()
        } else {
            guard let cur = currentIndex else {
                currentIndex = 0
                return tracks.first
            }
            let prevIdx = cur - 1
            if prevIdx >= 0 {
                currentIndex = prevIdx
                return tracks[prevIdx]
            } else if isRepeat {
                currentIndex = tracks.count - 1
                return tracks.last
            }
            return nil
        }
    }
    
    // MARK: - Shuffle Order
    
    /// Makes the entry at `shufflePosition` the current track.
    private func selectShuffleEntry() -> TrackItem? {
        let id = shuffleOrder[shufflePosition]
        guard let idx = tracks.firstIndex(where: { $0.id == id }) else { return nil }
        isUpdatingShuffle = true
        currentIndex = idx
        isUpdatingShuffle = false
        return tracks[idx]
    }
    
    /// Winamp's shuffle morph rate: the next pass's order. 1 (fast) = a completely new order; lower rates keep
    /// more of the previous pass (each pass "a slight variation of the same playlist" at the slow end).
    static func morphedOrder(_ previous: [UUID], rate: Double) -> [UUID] {
        guard rate < 0.99 else { return previous.shuffled() }
        var order = previous
        let swaps = Int((Double(order.count) * max(0, rate)).rounded(.up))
        for _ in 0..<max(1, swaps) where order.count > 1 {
            order.swapAt(Int.random(in: 0..<order.count), Int.random(in: 0..<order.count))
        }
        return order
    }
    
    /// Builds a new random order. By default the current track goes first so every other track is still ahead.
    private func rebuildShuffleOrder(keepCurrentFirst: Bool = true) {
        let currentID = currentTrack?.id
        var ids = tracks.map(\.id).shuffled()
        if keepCurrentFirst, let currentID, let pos = ids.firstIndex(of: currentID) {
            ids.remove(at: pos)
            ids.insert(currentID, at: 0)
        }
        shuffleOrder = ids
        shufflePosition = 0
    }
    
    /// Reconciles the order with the track list after a mutation: drops removed tracks,
    /// inserts new ones at random places among the unplayed entries, and re-aligns to the current track.
    private func syncShuffleOrder() {
        guard !shuffleOrder.isEmpty else {
            rebuildShuffleOrder()
            return
        }
        let liveIDs = Set(tracks.map(\.id))
        var order = shuffleOrder.filter { liveIDs.contains($0) }
        // New position = surviving entries that were before the old position
        let pos = shuffleOrder.prefix(shufflePosition).filter { liveIDs.contains($0) }.count
        let known = Set(order)
        for track in tracks where !known.contains(track.id) {
            let lower = min(pos + 1, order.count)
            order.insert(track.id, at: Int.random(in: lower...order.count))
        }
        shuffleOrder = order
        shufflePosition = min(pos, max(0, order.count - 1))
        alignShuffleToCurrent()
    }
    
    /// Called when the current track is chosen directly (double-click, Jump to File, restore).
    /// Moves that track right after the current shuffle position so history and the unplayed
    /// remainder stay intact.
    private func alignShuffleToCurrent() {
        // During a mutation the order is stale; syncShuffleOrder() re-aligns once it has reconciled it
        guard let currentID = currentTrack?.id, !shuffleOrder.isEmpty, shuffleOrder.count == tracks.count else { return }
        if shufflePosition < shuffleOrder.count, shuffleOrder[shufflePosition] == currentID { return }
        guard let oldPos = shuffleOrder.firstIndex(of: currentID) else { return }
        shuffleOrder.remove(at: oldPos)
        // A pick from the history: the track that was playing moved down one place with it
        if oldPos < shufflePosition { shufflePosition -= 1 }
        // The picked track plays next in the order, so Previous returns to the one that was playing
        let target = min(shufflePosition + 1, shuffleOrder.count)
        shuffleOrder.insert(currentID, at: target)
        shufflePosition = target
    }
}
