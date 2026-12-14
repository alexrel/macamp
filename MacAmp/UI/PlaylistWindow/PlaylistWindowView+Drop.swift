import Cocoa
import Foundation

extension NSPasteboard.PasteboardType {
    static let jellyfinTrack = Self("alexrel.MacAmp.jellyfin-track")
}

extension PlaylistWindowView {
    // MARK: - Drop files / folders / playlists from Finder (Winamp: inserted at the drop position)
    
    /// Insertion index for a point in view coordinates (rows split at their middle; below the list = end).
    func dropIndex(at point: NSPoint) -> Int {
        let topH = AppConstants.Playlist.Layout.topBarHeight
        let rowH = AppConstants.Playlist.trackRowHeight
        guard !isShadeMode, point.y >= topH else { return isShadeMode ? playlist.tracks.count : scrollOffset }
        let row = Int(((point.y - topH) / rowH).rounded())
        return max(0, min(playlist.tracks.count, scrollOffset + row))
    }
    
    public override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        draggingUpdated(sender)
    }
    
    public override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        let board = sender.draggingPasteboard
        guard board.availableType(from: [.jellyfinTrack]) != nil ||
              !PlayerCoordinator.droppedFileURLs(from: board).isEmpty else { return [] }
        let index = dropIndex(at: convert(sender.draggingLocation, from: nil))
        if dropInsertionIndex != index {
            dropInsertionIndex = index
            needsDisplay = true
        }
        return .copy
    }
    
    public override func draggingExited(_ sender: NSDraggingInfo?) {
        dropInsertionIndex = nil
        needsDisplay = true
    }
    
    public override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let index = dropInsertionIndex ?? dropIndex(at: convert(sender.draggingLocation, from: nil))
        dropInsertionIndex = nil
        needsDisplay = true
        let board = sender.draggingPasteboard
        if board.availableType(from: [.jellyfinTrack]) != nil {
            let tracks = Self.droppedMusic(from: board)
            guard let first = tracks.first else { return false }
            let wasEmpty = playlist.tracks.isEmpty
            playlist.insert(tracks: tracks, at: index)
            if wasEmpty && AudioEngine.shared.status == .stopped { PlayerCoordinator.shared.loadAndPlay(track: first) }
            return true
        }
        let urls = PlayerCoordinator.droppedFileURLs(from: board)
        guard !urls.isEmpty else { return false }
        if let onFilesDropped {
            onFilesDropped(urls.map(\.path), index)
        } else {
            PlayerCoordinator.shared.handleFilesDroppedInPlaylist(urls.map(\.path), at: index)
        }
        return true
    }

    /// Only resolve IDs that belong to the current library. Keep the tags and order from the drag.
    static func droppedMusic(from board: NSPasteboard) -> [TrackItem] {
        guard let songs = JellyfinLibrary.shared.tracks else { return [] }
        let byID = Dictionary(songs.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return (board.pasteboardItems ?? []).compactMap { item in
            item.string(forType: .jellyfinTrack).flatMap { byID[$0]?.track }
        }
    }
}
