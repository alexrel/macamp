import Cocoa
import SwiftUI

public class TrackInfoWindow: NSWindow {
    public static var sharedController: TrackInfoWindowController?
    
    public static func show(trackIndex: Int) {
        if let existing = sharedController {
            existing.loadTrack(at: trackIndex)
            if let win = existing.window {
                let playerLevel = PlayerCoordinator.shared.mainWindow?.level ?? .normal
                win.level = (playerLevel == .floating) ? .modalPanel : .floating
                win.makeKeyAndOrderFront(nil)
                win.orderFrontRegardless()
            }
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        
        let controller = TrackInfoWindowController(trackIndex: trackIndex)
        sharedController = controller
        controller.showWindow(nil)
        if let win = controller.window {
            let playerLevel = PlayerCoordinator.shared.mainWindow?.level ?? .normal
            win.level = (playerLevel == .floating) ? .modalPanel : .floating
            win.makeKeyAndOrderFront(nil)
            win.orderFrontRegardless()
        }
        NSApp.activate(ignoringOtherApps: true)
    }
}

public class TrackInfoWindowController: NSWindowController, NSWindowDelegate {
    private var currentTrackIndex: Int
    
    public init(trackIndex: Int) {
        self.currentTrackIndex = trackIndex
        
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 620, height: 520),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "MPEG file info box + ID3 tag editor"
        window.isReleasedWhenClosed = false
        window.center()
        
        // Ensure Track Info window always stays on top of player windows
        let playerLevel = PlayerCoordinator.shared.mainWindow?.level ?? .normal
        window.level = (playerLevel == .floating) ? .modalPanel : .floating
        window.hidesOnDeactivate = false
        
        super.init(window: window)
        window.delegate = self
        
        loadTrack(at: trackIndex)
    }
    
    public required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    public func loadTrack(at index: Int) {
        let playlist = PlayerCoordinator.shared.playlist
        guard index >= 0 && index < playlist.tracks.count else { return }
        self.currentTrackIndex = index
        let track = playlist.tracks[index]
        
        Task { @MainActor [weak self] in
            let metadata = await AudioMetadataService.shared.readMetadata(from: track.url)
            // Arrows pressed again while reading: only the latest track is shown
            guard let self, self.currentTrackIndex == index else { return }
            self.show(metadata, at: index, totalTracks: playlist.tracks.count)
        }
    }
    
    private func show(_ metadata: AudioFileMetadata, at index: Int, totalTracks: Int) {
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
        window?.title = metadata.techInfo.isMPEG ? "MPEG file info box + ID3 tag editor" : "File info box"
        window?.installScaledDialog(content)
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
