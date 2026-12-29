import Foundation

extension GeneralPluginHost {
    enum Constants {
        static let commandLimit = 20
        static let errorLimit = 10
        static let commandWindow: TimeInterval = 1
        static let shutdownTimeout: TimeInterval = 1
        static let statusLimit = 200
        static let reqLimit = 64
        static let maxLineBytes = 1 << 20
        static let runningStatus = "running"
        static let disabledStatus = "disabled"
        static let crashedStatus = "stopped: crashed"
        static let needsNewerStatusPrefix = "needs a newer MacAmp: "
        static let gainCapability = "track.gain"
        static let playlistCapability = "playlist.read"
        /// Playlist changes within this time go out as one `playlist` event: tags read in the background change it often
        static let playlistDelay: TimeInterval = 0.5
        /// How long a track waits for `gain` answers before it starts; a later answer still applies
        static let prepareTimeout: TimeInterval = 0.3
        static let resolveCapability = "track.resolve"
        /// How long an entry waits for its plug-in's `resolved` answer: the plug-in may ask its service first
        static let resolveTimeout: TimeInterval = 10
        /// How long the File info box waits for a plug-in's `track_info`, showing what the playlist knows
        static let infoTimeout: TimeInterval = 10
        static let pathLimit = 1000
        static let libraryCapability = "library.source"
        /// How long a Library page waits for each `items` answer
        static let libraryTimeout: TimeInterval = 10
        /// Items of one folder or search, every page together; past this MacAmp stops asking
        static let libraryItemLimit = 10_000
        static let libraryFolderLimit = 1000
        /// Items one plug-in may put in the playlist's item menu
        static let menuItemLimit = 8
        static let selectionCapability = "playlist.selection"
        /// Clicks and arrow keys within this time go out as one `selection` event
        static let selectionDelay: TimeInterval = 0.15
        static let enqueueLimit = 2_000
        static let gainLimit = 60.0
        /// Files whose answers are kept: the playing one and the next one of a crossfade, with room to spare
        static let gainFiles = 8
        /// How often a request looks for its plug-in's answer
        static let answerPollInterval = Duration.milliseconds(20)
    }

    /// Root folder for plug-in caches (`Caches/MacAmp/Plugins/<id>`), cleared by Clear cache
    nonisolated static var cacheRoot: URL {
        .macAmpCaches("Plugins")
    }

    nonisolated static func cacheFolder(for pluginID: String) -> URL {
        let cleaned = pluginID.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: ":", with: "_")
        let folder = (cleaned.isEmpty || cleaned == "." || cleaned == "..") ? "plugin" : cleaned
        return cacheRoot.appendingPathComponent(folder, isDirectory: true)
    }

    struct Track {
        let url: URL
        let title: String
        let artist: String
        let album: String?
        let duration: TimeInterval
        let index: Int
        let stream: Bool
        let file: URL?

        init(url: URL, title: String, artist: String, album: String?, duration: TimeInterval,
             index: Int, stream: Bool, file: URL? = nil) {
            self.url = url
            self.title = title
            self.artist = artist
            self.album = album
            self.duration = duration
            self.index = index
            self.stream = stream
            self.file = file
        }
    }

    struct Actions {
        var offline: () -> Bool
        var track: () -> Track?
        var playback: () -> (state: PlayerStatus, position: TimeInterval)
        var volume: () -> Int
        var play: () -> Void
        var pause: () -> Void
        var stop: () -> Void
        var next: () -> Void
        var previous: () -> Void
        var seek: (TimeInterval) -> Void
        var fadeout: () -> Void
        var stopAfterCurrent: (Bool) -> Void
        var setVolume: (Int) -> Void
        var enqueue: (URL) -> Void
        var status: (String) -> Void
        var notify: (_ pluginID: String, _ title: String, _ text: String) -> Void = { _, _, _ in }
        var clearNotification: (_ pluginID: String) -> Void = { _ in }
        var gainChanged: (_ path: String, _ decibels: Double) -> Void = { _, _ in }
        /// The local file of the track expected next, if known, for an early `prepare`
        var nextFile: () -> URL? = { nil }
        /// Every playlist entry, in order, for `playlist.read`
        var playlist: () -> [Track] = { [] }
        /// `tags.reread`: reads a file's tags again into the playlist entries that play it; false when none does
        var reread: (_ path: String) -> Bool = { _ in false }
        /// `audio.process`: the plug-in's unit into the chain (rings made in the folder, each one to `ready`), or out (nil)
        var processAudio: (_ folder: URL?, _ ready: @escaping ([String: Any]) -> Void) -> Void = { _, _ in }
        /// A seek: the unit drops what it holds of the old position
        var flushAudio: () -> Void = {}
        /// `track.resolve`: a plug-in's own `plugin://` entry, to the end of the playlist
        var addEntry: (TrackItem) -> Void = { _ in }
        /// `library.source`: the running plug-ins with a Library section changed; one asked for its page to load again
        var sourcesChanged: ([PluginLibrary.Source]) -> Void = { _ in }
        var libraryChanged: (String) -> Void = { _ in }
        /// `menu.items`: the playlist entries selected now, in order
        var selection: () -> [Track] = { [] }
        var player = PlayerActions()
    }

    struct RateState {
        var started = Date.distantPast
        var count = 0
    }
}
