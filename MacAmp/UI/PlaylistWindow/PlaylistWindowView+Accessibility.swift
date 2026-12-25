import AppKit

/// The drawn rows and menu pictures as VoiceOver sees them. Elements are made only when VoiceOver asks.
extension PlaylistWindowView {
    func nameControlsForVoiceOver() {
        let buttons: [(NSView, String)] = [
            (closeButton, "Close"), (shadeButton, "Windowshade mode"),
            (addButton, "Add"), (remButton, "Remove"), (selButton, "Select"), (miscButton, "Misc"), (listButton, "List options"),
            (plPrevButton, "Previous"), (plPlayButton, "Play"), (plPauseButton, "Pause"), (plStopButton, "Stop"),
            (plNextButton, "Next"), (plEjectButton, "Open files"),
            (plScrollUpButton, "Scroll up"), (plScrollDownButton, "Scroll down"),
        ]
        for (view, label) in buttons { view.nameForVoiceOver(label, role: .button) }
    }

    public override func accessibilityChildren() -> [Any]? {
        let controls = super.accessibilityChildren() ?? []
        return isShadeMode ? controls : [accessibilityList] + controls
    }

    var visibleTracks: Range<Int> {
        let first = min(scrollOffset, playlist.tracks.count)
        return first..<min(first + visibleRowCount(), playlist.tracks.count)
    }

    func spokenRow(_ index: Int) -> String {
        guard playlist.tracks.indices.contains(index) else { return "" }
        let track = playlist.tracks[index]
        var words = [track.formattedTitle(with: index + 1), track.formattedDuration]
        if playlist.currentIndex == index { words.append("current") }
        if playlist.selectedIndices.contains(index) { words.append("selected") }
        return words.filter { !$0.isEmpty }.joined(separator: ", ")
    }

    func playRow(_ index: Int) {
        guard playlist.tracks.indices.contains(index) else { return }
        playlist.currentIndex = index
        onPlayTrack?(playlist.tracks[index])
    }

    func toggleRowSelection(_ index: Int) {
        guard playlist.tracks.indices.contains(index) else { return }
        playlist.selectedIndices.formSymmetricDifference([index])
        cursorIndex = index
        selectionAnchorIndex = index
        needsDisplay = true
    }
}

final class PlaylistAccessibilityList: NSAccessibilityElement {
    private weak var view: PlaylistWindowView?
    /// Kept while on screen: VoiceOver loses its place when a row it stands on is a new object
    private var rows: [Int: PlaylistAccessibilityRow] = [:]

    init(view: PlaylistWindowView) {
        self.view = view
        super.init()
        setAccessibilityRole(.list)
        setAccessibilityEnabled(true)
        setAccessibilityLabel("Playlist")
        setAccessibilityParent(view)
    }

    override func accessibilityFrameInParentSpace() -> NSRect { view?.scrollableRect ?? .zero }

    override func accessibilityFrame() -> NSRect { view?.screenRect(view?.scrollableRect ?? .zero) ?? .zero }

    override func accessibilityChildren() -> [Any]? {
        guard let view else { return nil }
        var shown: [Int: PlaylistAccessibilityRow] = [:]
        for index in view.visibleTracks { shown[index] = rows[index] ?? PlaylistAccessibilityRow(view: view, list: self, index: index) }
        rows = shown
        return view.visibleTracks.compactMap { shown[$0] }
    }

    /// The list scrolled, or its tracks came or went. Nothing to say until VoiceOver has read the rows once.
    func rowsChanged() {
        guard !rows.isEmpty else { return }
        NSAccessibility.post(element: self, notification: .layoutChanged)
    }
}

final class PlaylistAccessibilityRow: NSAccessibilityElement {
    private weak var view: PlaylistWindowView?
    private let index: Int

    init(view: PlaylistWindowView, list: PlaylistAccessibilityList, index: Int) {
        self.view = view
        self.index = index
        super.init()
        setAccessibilityRole(.button)
        setAccessibilityEnabled(true)
        setAccessibilityHelp("Press to play")
        setAccessibilityParent(list)
        setAccessibilityCustomActions([NSAccessibilityCustomAction(name: "Select or deselect") { [weak view] in
            view?.toggleRowSelection(index)
            return view != nil
        }])
    }

    override func accessibilityLabel() -> String? { view?.spokenRow(index) }

    override func accessibilityFrame() -> NSRect {
        guard let view else { return .zero }
        let area = view.scrollableRect, height = AppConstants.Playlist.trackRowHeight
        return view.screenRect(NSRect(x: area.minX, y: area.minY + CGFloat(index - view.scrollOffset) * height,
                                      width: area.width - AppConstants.Playlist.Layout.rightBorderWidth, height: height))
    }

    override func accessibilityPerformPress() -> Bool {
        guard let view, view.playlist.tracks.indices.contains(index) else { return false }
        VoiceOver.perform { [index] in view.playRow(index) }
        return true
    }
}

extension SkinnedPopupMenuView {
    func nameForVoiceOver() {
        nameForVoiceOver("Menu", role: .menu)
        setAccessibilityChildren(items.indices.map { SkinnedMenuAccessibilityItem(menu: self, index: $0) })
    }
}

private final class SkinnedMenuAccessibilityItem: NSAccessibilityElement {
    private weak var menu: SkinnedPopupMenuView?
    private let index: Int

    init(menu: SkinnedPopupMenuView, index: Int) {
        self.menu = menu
        self.index = index
        super.init()
        setAccessibilityRole(.menuItem)
        setAccessibilityEnabled(true)
        setAccessibilityLabel(menu.items[index].title)
        setAccessibilityParent(menu)
    }

    override func accessibilityFrame() -> NSRect {
        menu.map { $0.screenRect($0.itemRect(index)) } ?? .zero
    }

    override func accessibilityPerformPress() -> Bool {
        guard let menu else { return false }
        VoiceOver.perform { [index] in menu.choose(index) }
        return true
    }
}
