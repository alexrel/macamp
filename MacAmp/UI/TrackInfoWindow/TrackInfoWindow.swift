import Cocoa
import SwiftUI

public class TrackInfoWindow: NSWindow {
    public static var sharedController: TrackInfoWindowController?
    
    public static func show(trackIndex: Int) {
        if let existing = sharedController {
            existing.loadTrack(at: trackIndex, presentWhenReady: true)
            if existing.hasContent { existing.presentWindow() }
            return
        }
        
        let controller = TrackInfoWindowController(trackIndex: trackIndex)
        sharedController = controller
        controller.loadTrack(at: trackIndex, presentWhenReady: true)
    }
}

public class TrackInfoWindowController: NSWindowController, NSWindowDelegate {
    private var currentTrackIndex: Int
    fileprivate private(set) var hasContent = false
    
    public init(trackIndex: Int) {
        self.currentTrackIndex = trackIndex
        
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 340),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: true
        )
        window.title = "MPEG file info box + ID3 tag editor"
        window.backgroundColor = NSColor(Win32Colors.dialogBg)
        window.isReleasedWhenClosed = false
        
        // Ensure Track Info window always stays on top of player windows
        let playerLevel = PlayerCoordinator.shared.mainWindow?.level ?? .normal
        window.level = (playerLevel == .floating) ? .modalPanel : .floating
        window.hidesOnDeactivate = false
        
        super.init(window: window)
        window.delegate = self
    }
    
    public required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    fileprivate func presentWindow() {
        guard let win = window else { return }
        let playerLevel = PlayerCoordinator.shared.mainWindow?.level ?? .normal
        win.level = (playerLevel == .floating) ? .modalPanel : .floating
        win.makeKeyAndOrderFront(nil)
        win.orderFrontRegardless()
        NSApp.activate(ignoringOtherApps: true)
    }
    
    public func loadTrack(at index: Int, presentWhenReady: Bool = false) {
        let playlist = PlayerCoordinator.shared.playlist
        guard index >= 0 && index < playlist.tracks.count else { return }
        self.currentTrackIndex = index
        let track = playlist.tracks[index]
        
        if RemoteTrack.isTrack(track.url) {
            // What the playlist knows at once; the server may take a while, or not answer
            let known = Self.playlistMetadata(track)
            show(known, at: index, totalTracks: playlist.tracks.count, presentWhenReady: presentWhenReady)
            Task { @MainActor [weak self] in
                let metadata = await Self.serverMetadata(track.url, known: known)
                guard let self, self.currentTrackIndex == index, TrackInfoWindow.sharedController === self else { return }
                self.show(metadata, at: index, totalTracks: playlist.tracks.count, presentWhenReady: false)
            }
            return
        }
        
        Task { @MainActor [weak self] in
            let metadata = await AudioMetadataService.shared.readMetadata(from: track.url)
            // Arrows pressed again while reading: only the latest track is shown
            guard let self, self.currentTrackIndex == index else { return }
            self.show(metadata, at: index, totalTracks: playlist.tracks.count, presentWhenReady: presentWhenReady)
        }
    }
    
    /// A network track has no file here to read or to write tags to
    static func playlistMetadata(_ track: TrackItem) -> AudioFileMetadata {
        var metadata = AudioFileMetadata(url: track.url)
        metadata.isReadOnly = true
        metadata.location = track.url.absoluteString
        metadata.id3v2.hasTag = true
        metadata.id3v2.title = track.title
        metadata.id3v2.artist = track.artist
        metadata.techInfo.duration = track.duration
        metadata.techInfo.formatDescription = RemoteTrack.type(of: track.url).uppercased()
        metadata.techInfo.sampleRate = 0
        return metadata
    }
    
    /// shortcut: the tags and the file's details come from Plex only, others get the cover; ask Subsonic / UPnP too if wanted
    static func serverMetadata(_ url: URL, known: AudioFileMetadata) async -> AudioFileMetadata {
        var metadata = known
        if Plex.isTrack(url), let info = try? await Plex.fileInfo(for: url, into: known) { metadata = info }
        if let image = await AlbumArt.imageData(for: url) {
            metadata.artwork = ArtworkInfo(imageData: image, mimeType: image.starts(with: [0x89, 0x50]) ? "image/png" : "image/jpeg")
        }
        return metadata
    }
    
    private func show(_ metadata: AudioFileMetadata, at index: Int, totalTracks: Int, presentWhenReady: Bool) {
        let viewModel = TrackInfoViewModel(
            metadata: metadata,
            trackIndex: index,
            totalTracks: totalTracks,
            onTrackChanged: { [weak self] newIndex in
                self?.loadTrack(at: newIndex)
            },
            onMetadataUpdated: { [weak self] _ in
                self?.handleMetadataSaved(at: index)
            }
        )
        
        let content = TrackInfoView(viewModel: viewModel, onClose: { [weak self] in
            self?.close()
        }, onHeightChange: { [weak self] in
            self?.window?.refitScaledDialog()
        })
        
        // Fixed-size dialog like Winamp's: fit the content (MPEG and non-MPEG layouts differ in height)
        let firstReveal = !hasContent
        window?.title = metadata.techInfo.isMPEG ? "MPEG file info box + ID3 tag editor" : "File info box"
        window?.installScaledDialog(content)
        hasContent = true
        if firstReveal { window?.center() }
        if presentWhenReady || firstReveal { presentWindow() }
    }
    
    private func handleMetadataSaved(at index: Int) {
        let playlist = PlayerCoordinator.shared.playlist
        guard index >= 0 && index < playlist.tracks.count else { return }
        let url = playlist.tracks[index].url
        // A CUE track or a sub-song keeps its own name; the file's tags never named it
        guard url.playbackRange == nil, url.song == nil else { return }
        Task { @MainActor in
            // Read back like a newly added file: tags cleared → the file name and no artist, not the old names
            let fresh = await TrackItem.create(from: url)
            let coordinator = PlayerCoordinator.shared
            guard index < playlist.tracks.count, playlist.tracks[index].url == url else { return }
            let old = playlist.tracks[index]
            playlist.setTrack(at: index, TrackItem(id: old.id, url: url, title: fresh.title, artist: fresh.artist, duration: old.duration))
            coordinator.plView?.needsDisplay = true
            
            // The playing track: the marquee and the engine's metadata too
            if playlist.currentIndex == index {
                let tickerText = (fresh.artist.isEmpty || fresh.artist == TrackItem.legacyUnknownArtist)
                    ? fresh.title.uppercased()
                    : "\(fresh.artist) - \(fresh.title)".uppercased()
                coordinator.mainView?.marquee.text = tickerText
                coordinator.audioEngine.updateCurrentMetadata(title: fresh.title, artist: fresh.artist)
            }
        }
    }
    
    public func windowWillClose(_ notification: Notification) {
        TrackInfoWindow.sharedController = nil
    }
}
