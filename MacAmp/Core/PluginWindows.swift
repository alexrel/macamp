import Cocoa

/// Alignment for lines inside a General Purpose plug-in window.
public enum PluginTextAlignment: String, CaseIterable {
    case left, center, right

    var textAlignment: NSTextAlignment {
        switch self {
        case .left: .left
        case .center: .center
        case .right: .right
        }
    }
}

struct PluginWindowStyle: Equatable {
    var fontName: String? = nil
    var fontSize: Int = 10
    var alignment: PluginTextAlignment = .left
}

/// Hosts skinned GEN.BMP windows declared by General Purpose plug-ins.
/// Frames, docking, scaling, menu items and state persistence live here; content comes from JSON commands.
@MainActor
final class PluginWindowManager {
    enum Constants {
        /// Maximum number of windows one plug-in may declare at the same time
        static let maxWindowsPerPlugin = 4
        /// Maximum character length for a window `id`
        static let maxIDLength = 64
        /// No dots: keys are `<plugin id>.<window id>` and plug-in ids are dotted bundle ids
        static let idCharacters = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-")
        /// Maximum character length for a window `title`
        static let maxTitleLength = 80
        /// Maximum line count accepted by `window_lines`
        static let maxLines = 2_000
        /// Maximum character length per line in `window_lines`
        static let maxLineLength = 500
        /// Logical height bounds for declared windows (snapped to Winamp's 29 px grid)
        static let minHeight: CGFloat = AppConstants.Window.height
        static let maxHeight: CGFloat = 1_000
    }

    struct MenuEntry: Equatable {
        let key: String
        let pluginID: String
        let windowID: String
        let title: String
        let isVisible: Bool
    }

    private final class Entry {
        let key: String
        let pluginID: String
        let pluginTitle: String
        let windowID: String
        let order: Int
        let window: WinampWindow
        let frame: GenWindowFrameView
        let view: PluginLinesView
        var declaredHeight: CGFloat
        var reportedVisible = false

        var frameKey: String { WindowID.plugin(key).rawValue }

        init(key: String, pluginID: String, pluginTitle: String, windowID: String, order: Int,
             window: WinampWindow, frame: GenWindowFrameView, view: PluginLinesView, declaredHeight: CGFloat) {
            self.key = key
            self.pluginID = pluginID
            self.pluginTitle = pluginTitle
            self.windowID = windowID
            self.order = order
            self.window = window
            self.frame = frame
            self.view = view
            self.declaredHeight = declaredHeight
        }
    }

    var onVisibilityChanged: ((_ pluginID: String, _ windowID: String, _ visible: Bool) -> Void)?
    var onClick: ((_ pluginID: String, _ windowID: String, _ line: Int) -> Void)?
    var onMenuChanged: (() -> Void)?

    private let rectProvider: (_ frameKey: String, _ size: NSSize) -> NSRect
    private let alwaysOnTop: () -> Bool
    private let isWindowOpen: (NSWindow) -> Bool
    private let onSaveFrame: (NSWindow, String) -> Void

    private var entries: [String: Entry] = [:]
    private var nextOrder = 0

    init(
        rectProvider: ((_ frameKey: String, _ size: NSSize) -> NSRect)? = nil,
        alwaysOnTop: (() -> Bool)? = nil,
        isWindowOpen: ((NSWindow) -> Bool)? = nil,
        onSaveFrame: ((NSWindow, String) -> Void)? = nil
    ) {
        self.rectProvider = rectProvider ?? { _, size in
            NSRect(origin: NSPoint(x: 100, y: 200), size: WindowLayoutManager.scaled(size))
        }
        self.alwaysOnTop = alwaysOnTop ?? { false }
        self.isWindowOpen = isWindowOpen ?? { $0.isVisible }
        self.onSaveFrame = onSaveFrame ?? { _, _ in }
    }

    convenience init(coordinator: PlayerCoordinator) {
        self.init(
            rectProvider: { [weak coordinator] key, size in
                coordinator?.auxWindowRect(key, size: size)
                    ?? NSRect(origin: NSPoint(x: 100, y: 200), size: WindowLayoutManager.scaled(size))
            },
            alwaysOnTop: { [weak coordinator] in coordinator?.persistence.state.isAlwaysOnTop ?? false },
            isWindowOpen: { [weak coordinator] window in coordinator?.isOpen(window) ?? window.isVisible },
            onSaveFrame: { [weak coordinator] window, key in coordinator?.saveAuxFrame(window, key) }
        )
        self.onMenuChanged = { MainMenuManager.shared.updateStates() }
    }

    static func fullKey(pluginID: String, windowID: String) -> String { "\(pluginID).\(windowID)" }

    var allWindows: [WinampWindow] {
        sortedEntries.map(\.window)
    }

    var menuEntries: [MenuEntry] {
        sortedEntries.map {
            MenuEntry(key: $0.key, pluginID: $0.pluginID, windowID: $0.windowID,
                      title: $0.frame.title, isVisible: $0.window.isVisible)
        }
    }

    func window(pluginID: String, windowID: String) -> WinampWindow? {
        entries[Self.fullKey(pluginID: pluginID, windowID: windowID)]?.window
    }

    func view(pluginID: String, windowID: String) -> PluginLinesView? {
        entries[Self.fullKey(pluginID: pluginID, windowID: windowID)]?.view
    }

    func style(pluginID: String, windowID: String) -> PluginWindowStyle? {
        entries[Self.fullKey(pluginID: pluginID, windowID: windowID)]?.view.style
    }

    func contains(_ window: NSWindow) -> Bool {
        entries.values.contains { $0.window === window }
    }

    @discardableResult
    func declareWindow(pluginID: String, pluginTitle: String, windowID: String, title: String, height: Double) -> PluginErrorCode? {
        guard !windowID.isEmpty, windowID.count <= Constants.maxIDLength,
              windowID.unicodeScalars.allSatisfy(Constants.idCharacters.contains),
              !title.isEmpty, height.isFinite, height > 0 else { return .invalid }
        let safeTitle = String(title.prefix(Constants.maxTitleLength))
        let clampedHeight = min(Constants.maxHeight, max(Constants.minHeight, CGFloat(height)))
        let snappedSize = GenWindowFrameView.snappedSize(NSSize(width: AppConstants.Window.width, height: clampedHeight))
        let key = Self.fullKey(pluginID: pluginID, windowID: windowID)

        if let existing = entries[key] {
            existing.frame.title = safeTitle
            if existing.declaredHeight != snappedSize.height {
                existing.declaredHeight = snappedSize.height
                let scale = WindowLayoutManager.shared.scale(for: existing.window.windowID)
                let logicalWidth = max(AppConstants.Window.width, existing.frame.bounds.width.rounded())
                let logicalSize = NSSize(width: logicalWidth, height: snappedSize.height)
                let frameSize = WindowLayoutManager.shared.frameSize(for: existing.window.windowID, logical: logicalSize)
                var rect = existing.window.frame
                rect.origin.y = rect.maxY - frameSize.height
                rect.size = frameSize
                existing.window.setFrame(rect, display: true, animate: false)
                existing.window.updateContentScale(scale, logicalSize: logicalSize)
                onSaveFrame(existing.window, existing.frameKey)
            }
            onMenuChanged?()
            return nil
        }

        let currentCount = entries.values.filter { $0.pluginID == pluginID }.count
        guard currentCount < Constants.maxWindowsPerPlugin else { return .limit }

        let windowIDValue = WindowID.plugin(key)
        let frameKey = windowIDValue.rawValue
        let rect = rectProvider(frameKey, snappedSize)
        let window = WinampWindow(windowID: windowIDValue, contentRect: rect)
        let view = PluginLinesView()
        view.onClick = { [weak self] line in self?.onClick?(pluginID, windowID, line) }
        let frame = GenWindowFrameView(title: safeTitle, content: view)
        frame.onClose = { [weak self] in self?.hideWindow(key: key, persist: true) }
        frame.onResized = { [weak self, weak window] _ in
            guard let self, let window else { return }
            self.onSaveFrame(window, frameKey)
        }
        window.contentView = frame
        window.updateContentScale(WindowLayoutManager.shared.scale(for: windowIDValue))
        window.level = alwaysOnTop() ? .floating : .normal

        let entry = Entry(key: key, pluginID: pluginID, pluginTitle: pluginTitle, windowID: windowID,
                          order: nextOrder, window: window, frame: frame, view: view, declaredHeight: snappedSize.height)
        nextOrder += 1
        entries[key] = entry

        if PersistenceManager.shared.state.generalPluginWindowVisible[key] == true {
            window.orderFront(nil)
            syncVisibility(entry)
        }
        onMenuChanged?()
        return nil
    }

    @discardableResult
    func setLines(_ lines: [String], pluginID: String, windowID: String) -> PluginErrorCode? {
        guard let entry = entries[Self.fullKey(pluginID: pluginID, windowID: windowID)] else { return .notFound }
        guard lines.count <= Constants.maxLines else { return .limit }
        let trimmed = lines.map { String($0.prefix(Constants.maxLineLength)) }
        entry.view.setLines(trimmed)
        return nil
    }

    @discardableResult
    func selectLine(_ index: Int?, pluginID: String, windowID: String) -> PluginErrorCode? {
        guard let entry = entries[Self.fullKey(pluginID: pluginID, windowID: windowID)] else { return .notFound }
        if let index, !entry.view.lines.indices.contains(index) { return .invalid }
        entry.view.selectLine(index)
        return nil
    }

    @discardableResult
    func setStyle(_ style: PluginWindowStyle, pluginID: String, windowID: String) -> PluginErrorCode? {
        guard let entry = entries[Self.fullKey(pluginID: pluginID, windowID: windowID)] else { return .notFound }
        entry.view.style = style
        return nil
    }

    @discardableResult
    func showWindow(pluginID: String, windowID: String, activate: Bool = false) -> PluginErrorCode? {
        showWindow(key: Self.fullKey(pluginID: pluginID, windowID: windowID), persist: true, activate: activate) ? nil : .notFound
    }

    @discardableResult
    func hideWindow(pluginID: String, windowID: String) -> PluginErrorCode? {
        hideWindow(key: Self.fullKey(pluginID: pluginID, windowID: windowID), persist: true) ? nil : .notFound
    }

    func toggleWindow(key: String) {
        guard let entry = entries[key] else { return }
        if isEffectivelyVisible(entry.window) {
            hideWindow(key: key, persist: true)
        } else {
            showWindow(key: key, persist: true, activate: true)
        }
    }

    @discardableResult
    func hideWindow(for nsWindow: NSWindow) -> Bool {
        guard let entry = entries.values.first(where: { $0.window === nsWindow }) else { return false }
        return hideWindow(key: entry.key, persist: true)
    }

    func syncVisibility() {
        for entry in sortedEntries { syncVisibility(entry) }
    }

    func removeWindows(for pluginID: String, clearPersistedVisibility: Bool) {
        let keys = entries.values.filter { $0.pluginID == pluginID }.map(\.key)
        guard !keys.isEmpty else { return }
        for key in keys {
            guard let entry = entries.removeValue(forKey: key) else { continue }
            onSaveFrame(entry.window, entry.frameKey)
            entry.window.orderOut(nil)
            WindowLayoutManager.shared.unregister(id: entry.window.windowID)
            if clearPersistedVisibility {
                PersistenceManager.shared.state.generalPluginWindowVisible[key] = false
            }
        }
        if clearPersistedVisibility { PersistenceManager.shared.scheduleSave() }
        onMenuChanged?()
    }

    func removeAllWindows(clearPersistedVisibility: Bool) {
        let pluginIDs = Set(entries.values.map(\.pluginID))
        for id in pluginIDs { removeWindows(for: id, clearPersistedVisibility: clearPersistedVisibility) }
    }

    func saveLayout() {
        for entry in entries.values {
            PersistenceManager.shared.state.generalPluginWindowVisible[entry.key] = isWindowOpen(entry.window)
            onSaveFrame(entry.window, entry.frameKey)
        }
    }

    @discardableResult
    private func showWindow(key: String, persist: Bool, activate: Bool) -> Bool {
        guard let entry = entries[key] else { return false }
        entry.window.level = alwaysOnTop() ? .floating : .normal
        if activate { entry.window.makeKeyAndOrderFront(nil) } else { entry.window.orderFront(nil) }
        if persist {
            PersistenceManager.shared.state.generalPluginWindowVisible[key] = true
            PersistenceManager.shared.scheduleSave()
        }
        syncVisibility(entry)
        onMenuChanged?()
        return true
    }

    @discardableResult
    private func hideWindow(key: String, persist: Bool) -> Bool {
        guard let entry = entries[key] else { return false }
        onSaveFrame(entry.window, entry.frameKey)
        entry.window.orderOut(nil)
        if persist {
            PersistenceManager.shared.state.generalPluginWindowVisible[key] = false
            PersistenceManager.shared.scheduleSave()
        }
        syncVisibility(entry)
        onMenuChanged?()
        return true
    }

    private func isEffectivelyVisible(_ window: NSWindow) -> Bool {
        window.isVisible && !window.isMiniaturized && !NSApp.isHidden
    }

    private func syncVisibility(_ entry: Entry) {
        let visible = isEffectivelyVisible(entry.window)
        guard visible != entry.reportedVisible else { return }
        entry.reportedVisible = visible
        onVisibilityChanged?(entry.pluginID, entry.windowID, visible)
    }

    private var sortedEntries: [Entry] {
        entries.values.sorted {
            let cmp = $0.pluginTitle.localizedCaseInsensitiveCompare($1.pluginTitle)
            return cmp == .orderedSame ? $0.order < $1.order : cmp == .orderedAscending
        }
    }
}

/// Scrollable line list rendered in the skin's playlist palette (`PLEDIT.TXT`) for plug-in windows.
final class PluginLinesView: NSView {
    var onClick: ((Int) -> Void)? {
        get { documentView.onClick }
        set { documentView.onClick = newValue }
    }

    var lines: [String] { documentView.lines }
    var selectedLine: Int? { documentView.selectedIndex }

    var style: PluginWindowStyle {
        get { documentView.style }
        set {
            documentView.style = newValue
            documentView.resize(to: scrollView.contentSize.width)
            documentView.needsDisplay = true
        }
    }

    private let scrollView = NSScrollView()
    private let documentView = PluginLinesDocumentView()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        scrollView.contentView = PluginLinesClipView()
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = false
        scrollView.verticalScroller = PluginLinesScroller()
        scrollView.hasVerticalScroller = true
        scrollView.documentView = documentView
        addSubview(scrollView)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        scrollView.frame = bounds
        documentView.resize(to: scrollView.contentSize.width)
    }

    func setLines(_ lines: [String]) {
        documentView.setLines(lines)
    }

    func selectLine(_ index: Int?) {
        documentView.select(index)
    }
}

/// Draws the whole visible list again on every scroll, not just the strip scrolled in. In a scaled window (1.5×: 413 pt
/// for 275 px) the list's layer pixels don't match the screen's, so each strip's edge stayed a see-through streak.
private final class PluginLinesClipView: NSClipView {
    override func scroll(to newOrigin: NSPoint) {
        super.scroll(to: newOrigin)
        documentView?.setNeedsDisplay(documentVisibleRect.insetBy(dx: 0, dy: -1)) // a row past each edge: seams land unseen
        (superview as? NSScrollView)?.verticalScroller?.needsDisplay = true // its thumb follows this offset
    }
}

/// The playlist's scrollbar: PLEDIT.BMP groove and thumb (pressed while dragged), always there, the thumb only when the
/// lines don't fit. The playlist's up/down buttons don't fit in the GEN frame.
private final class PluginLinesScroller: NSScroller {
    private typealias Layout = AppConstants.Playlist.Layout
    private var isDragging = false { didSet { needsDisplay = true } }

    override class var isCompatibleWithOverlayScrollers: Bool { false }
    override class func scrollerWidth(for controlSize: NSControl.ControlSize, scrollerStyle: NSScroller.Style) -> CGFloat {
        Layout.scrollbarThumbWidth
    }
    override var isFlipped: Bool { true }
    // Whole, never a strip: NSScroller invalidates its own (unused) proportional knob, whose edge left a see-through seam
    override func setNeedsDisplay(_ invalidRect: NSRect) { super.setNeedsDisplay(bounds) }

    private var scrollView: NSScrollView? { superview as? NSScrollView }
    /// How far the list can scroll (0: it fits, no thumb)
    private var maxOffset: CGFloat {
        guard let scrollView, let document = scrollView.documentView else { return 0 }
        return max(0, document.frame.height - scrollView.contentView.bounds.height)
    }
    private var canScroll: Bool { maxOffset > 0 }
    private var travel: CGFloat { max(1, bounds.height - Layout.scrollbarThumbHeight) }
    /// From the list's own offset: `doubleValue` lags when the lines scroll before the window is laid out
    private var thumbY: CGFloat {
        guard let clip = scrollView?.contentView, canScroll else { return 0 }
        return min(1, max(0, clip.bounds.minY / maxOffset)) * travel
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let groove = SpriteCatalog.plScrollGroove.rect
        if let image = SkinManager.shared.image(for: SpriteCatalog.plScrollGroove) {
            ctx.drawTiledVertical(image: image, x: 0, from: 0, to: bounds.height, width: groove.width, height: groove.height)
        }
        let thumb = isDragging ? SpriteCatalog.plScrollHandleSelected : SpriteCatalog.plScrollHandle
        guard canScroll, let image = SkinManager.shared.image(for: thumb) else { return }
        ctx.drawSkinImage(image, in: NSRect(x: 0, y: thumbY.rounded(),
                                            width: Layout.scrollbarThumbWidth, height: Layout.scrollbarThumbHeight))
    }

    override func mouseDown(with event: NSEvent) {
        guard canScroll, let scrollView, let window else { return }
        let start = convert(event.locationInWindow, from: nil).y
        let thumbY = self.thumbY
        // The playlist's way: on the thumb the grab point stays, on the groove the thumb's centre jumps to the mouse
        let grab = (thumbY...thumbY + Layout.scrollbarThumbHeight).contains(start) ? start - thumbY : Layout.scrollbarThumbHeight / 2
        func follow(_ y: CGFloat) {
            let clip = scrollView.contentView
            clip.scroll(to: NSPoint(x: clip.bounds.minX, y: min(1, max(0, (y - grab) / travel)) * maxOffset))
            scrollView.reflectScrolledClipView(clip)
        }
        isDragging = true
        follow(start)
        while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]), next.type == .leftMouseDragged {
            follow(convert(next.locationInWindow, from: nil).y)
        }
        isDragging = false
    }
}

private final class PluginLinesDocumentView: NSView {
    private enum Constants {
        static let horizontalInset: CGFloat = 6
        static let verticalInset: CGFloat = 4
        /// The playlist's row: Winamp pixel size + 3, drawn a point smaller on the Mac
        static let rowPadding: CGFloat = 3
        static let pointsBelowPixels: CGFloat = 1
    }

    private var lineHeight: CGFloat { CGFloat(style.fontSize) + Constants.rowPadding }

    var onClick: ((Int) -> Void)?
    var style = PluginWindowStyle()
    private(set) var lines: [String] = []
    private(set) var selectedIndex: Int?

    override var isFlipped: Bool { true }

    func setLines(_ newLines: [String]) {
        lines = newLines
        selectedIndex = nil
        resize(to: frame.width)
        enclosingScrollView?.contentView.scroll(to: .zero)
        needsDisplay = true
    }

    func resize(to width: CGFloat) {
        frame.size = NSSize(width: max(0, width), height: max(enclosingScrollView?.contentSize.height ?? 0,
            Constants.verticalInset * 2 + CGFloat(max(1, lines.count)) * lineHeight))
    }

    func select(_ index: Int?) {
        guard selectedIndex != index else { return }
        selectedIndex = index
        needsDisplay = true
        if let index {
            let row = lineRect(index)
            let viewport = enclosingScrollView?.contentView.bounds.height ?? 0
            scrollToVisible(row.insetBy(dx: 0, dy: -(viewport - row.height) / 2))
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        // The playlist's look: PLEDIT.TXT colours and font, selected line as the playlist's current track
        let skinStyle = SkinManager.shared.currentSkin?.playlistStyle ?? PlaylistStyle()
        skinStyle.normalBGColor.setFill()
        dirtyRect.fill()
        let size = CGFloat(style.fontSize) - Constants.pointsBelowPixels
        let font = style.fontName.flatMap { NSFont(name: $0, size: size) }
            ?? NSFont(name: skinStyle.fontName, size: size)
            ?? NSFont.systemFont(ofSize: size)
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = style.alignment.textAlignment
        paragraph.lineBreakMode = .byTruncatingTail
        for index in lines.indices where lineRect(index).intersects(dirtyRect) {
            let selected = index == selectedIndex
            let rect = lineRect(index)
            if selected {
                skinStyle.selectedBGColor.setFill()
                rect.fill()
            }
            let color = selected ? skinStyle.currentColor : skinStyle.normalColor
            let text = NSAttributedString(string: lines[index],
                                          attributes: [.font: font, .foregroundColor: color, .paragraphStyle: paragraph])
            let textHeight = text.size().height
            text.draw(in: NSRect(x: rect.minX + Constants.horizontalInset, y: rect.midY - textHeight / 2,
                                 width: rect.width - Constants.horizontalInset * 2, height: textHeight))
        }
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard point.y >= Constants.verticalInset else { return }
        let index = Int((point.y - Constants.verticalInset) / lineHeight)
        guard lines.indices.contains(index) else { return }
        onClick?(index)
    }

    private func lineRect(_ index: Int) -> NSRect {
        NSRect(x: 0, y: Constants.verticalInset + CGFloat(index) * lineHeight,
               width: bounds.width, height: lineHeight)
    }
}
