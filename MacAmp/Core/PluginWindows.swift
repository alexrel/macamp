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

    /// A lines window (GEN frame + lines) or the plug-in's skinned window (`window.skin`)
    @MainActor private final class Entry {
        let key: String
        let pluginID: String
        let pluginTitle: String
        let windowID: String
        let order: Int
        let window: WinampWindow
        let frame: GenWindowFrameView?
        let view: PluginLinesView?
        let skinView: PluginSkinView?
        var title: String { didSet { window.title = title } }
        var declaredHeight: CGFloat
        var reportedVisible = false

        var frameKey: String { WindowID.plugin(key).rawValue }

        init(key: String, pluginID: String, pluginTitle: String, windowID: String, order: Int, window: WinampWindow,
             frame: GenWindowFrameView? = nil, view: PluginLinesView? = nil, skinView: PluginSkinView? = nil,
             title: String, declaredHeight: CGFloat) {
            self.key = key
            self.pluginID = pluginID
            self.pluginTitle = pluginTitle
            self.windowID = windowID
            self.order = order
            self.window = window
            self.frame = frame
            self.view = view
            self.skinView = skinView
            self.title = title
            window.title = title // didSet doesn't run in init
            self.declaredHeight = declaredHeight
        }
    }

    var onVisibilityChanged: ((_ pluginID: String, _ windowID: String, _ visible: Bool) -> Void)?
    var onClick: ((_ pluginID: String, _ windowID: String, _ line: Int) -> Void)?
    /// A row's bar dragged or clicked (`window_slide`), and a click on the window's picture (`picture_click`)
    var onSlide: ((_ pluginID: String, _ windowID: String, _ line: Int, _ level: Double, _ done: Bool) -> Void)?
    var onPictureClick: ((_ pluginID: String, _ windowID: String) -> Void)?
    var onControl: ((_ pluginID: String, _ windowID: String, _ control: String, _ values: [String: Any]) -> Void)?
    /// A skinned window's `button` control clicked (`skin_click`)
    var onSkinClick: ((_ pluginID: String, _ id: String) -> Void)?
    var onMenuChanged: (() -> Void)?
    /// Shows the Share menu; the tests put their own here
    var onShare: @MainActor (_ file: URL, _ view: NSView, _ rect: NSRect) -> Void = { file, view, rect in
        NSSharingServicePicker(items: [file]).show(relativeTo: rect, of: view, preferredEdge: .minY)
    }
    /// A skinned window's controls read the plug-in's settings here and change them through `onSkinChange`
    var skinValues: ((_ pluginID: String) -> [String: PluginSettingValue])?
    var onSkinChange: ((_ pluginID: String, _ key: String, _ value: PluginSettingValue) -> Void)?

    /// The skinned window's id: "@" can't be in a declared one, so a plug-in's own windows never clash with it
    static let skinWindowID = "@skin"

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
                      title: $0.title, isVisible: $0.window.isVisible)
        }
    }

    func window(pluginID: String, windowID: String) -> WinampWindow? {
        entries[Self.fullKey(pluginID: pluginID, windowID: windowID)]?.window
    }

    func view(pluginID: String, windowID: String) -> PluginLinesView? {
        entries[Self.fullKey(pluginID: pluginID, windowID: windowID)]?.view
    }

    func style(pluginID: String, windowID: String) -> PluginWindowStyle? {
        entries[Self.fullKey(pluginID: pluginID, windowID: windowID)]?.view?.style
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

        if let existing = entries[key], let existingFrame = existing.frame {
            existing.title = safeTitle
            existingFrame.title = safeTitle
            if existing.declaredHeight != snappedSize.height {
                existing.declaredHeight = snappedSize.height
                let scale = WindowLayoutManager.shared.scale(for: existing.window.windowID)
                let logicalWidth = max(AppConstants.Window.width, existingFrame.bounds.width.rounded())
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

        let currentCount = entries.values.filter { $0.pluginID == pluginID && $0.frame != nil }.count
        guard currentCount < Constants.maxWindowsPerPlugin else { return .limit }

        let windowIDValue = WindowID.plugin(key)
        let frameKey = windowIDValue.rawValue
        let rect = rectProvider(frameKey, snappedSize)
        let window = WinampWindow(windowID: windowIDValue, contentRect: rect)
        let view = PluginLinesView()
        view.onClick = { [weak self] line in self?.onClick?(pluginID, windowID, line) }
        view.onSlide = { [weak self] line, level, done in self?.onSlide?(pluginID, windowID, line, level, done) }
        view.onPictureClick = { [weak self] in self?.onPictureClick?(pluginID, windowID) }
        view.controls.onEvent = { [weak self] control, values in self?.onControl?(pluginID, windowID, control, values) }
        let frame = GenWindowFrameView(title: safeTitle, content: view)
        frame.onClose = { [weak self] in self?.hideWindow(key: key, persist: true) }
        frame.onResized = { [weak self, weak window] _ in
            guard let self, let window else { return }
            self.onSaveFrame(window, frameKey)
        }
        window.contentView = frame
        window.updateContentScale(WindowLayoutManager.shared.scale(for: windowIDValue))
        window.level = alwaysOnTop() ? .floating : .normal

        add(Entry(key: key, pluginID: pluginID, pluginTitle: pluginTitle, windowID: windowID, order: nextOrder,
                  window: window, frame: frame, view: view, title: safeTitle, declaredHeight: snappedSize.height))
        return nil
    }

    /// Makes the plug-in's skinned window if it isn't there yet (shown if it was open last time) and shows it when
    /// asked. Throws when the skin is refused: the plug-in then works without it.
    func openSkinWindow(_ plugin: PluginManager.General, show: Bool) throws {
        let key = Self.fullKey(pluginID: plugin.id, windowID: Self.skinWindowID)
        if entries[key] == nil {
            let skin = try PluginSkin.load(bundle: plugin.bundle, settings: plugin.settings, defaultTitle: plugin.title)
            let windowIDValue = WindowID.plugin(key)
            // The saved place, at the skin's size: a frame saved for an older skin of another size would squeeze its picture
            var rect = rectProvider(windowIDValue.rawValue, skin.size)
            let size = WindowLayoutManager.scaled(skin.size)
            rect = NSRect(x: rect.minX, y: rect.maxY - size.height, width: size.width, height: size.height)
            let window = WinampWindow(windowID: windowIDValue, contentRect: rect)
            let view = PluginSkinView(skin: skin, settings: plugin.settings) { [weak self] in self?.skinValues?(plugin.id) ?? [:] }
            view.onChange = { [weak self] setting, value in self?.onSkinChange?(plugin.id, setting, value) }
            view.onClose = { [weak self] in self?.hideWindow(key: key, persist: true) }
            view.onMinimize = { PlayerCoordinator.shared.minimizeAll() }
            view.onButton = { [weak self] id in self?.onSkinClick?(plugin.id, id) }
            window.contentView = view
            window.updateContentScale(WindowLayoutManager.shared.scale(for: windowIDValue))
            window.level = alwaysOnTop() ? .floating : .normal
            add(Entry(key: key, pluginID: plugin.id, pluginTitle: plugin.title, windowID: Self.skinWindowID, order: nextOrder,
                      window: window, skinView: view, title: skin.title, declaredHeight: skin.size.height))
        }
        if show { showWindow(key: key, persist: true, activate: true) }
    }

    func skinView(pluginID: String) -> PluginSkinView? {
        entries[Self.fullKey(pluginID: pluginID, windowID: Self.skinWindowID)]?.skinView
    }

    /// Back to the player's level (Preferences closed, see `GeneralPluginHost.showSkinWindow(_:above:)`)
    func resetLevels() { entries.values.forEach { $0.window.level = alwaysOnTop() ? .floating : .normal } }

    /// The plug-in's settings changed (its window, Configure, the plug-in itself): its skinned window shows them
    func settingsChanged(pluginID: String) { skinView(pluginID: pluginID)?.settingsChanged() }

    private func add(_ entry: Entry) {
        nextOrder += 1
        entries[entry.key] = entry
        if PersistenceManager.shared.state.generalPluginWindowVisible[entry.key] == true {
            entry.window.orderFront(nil)
            syncVisibility(entry)
        }
        onMenuChanged?()
    }

    @discardableResult
    func setLines(_ lines: [String], pluginID: String, windowID: String) -> PluginErrorCode? {
        setRows(lines.map { PluginRow(text: $0) }, pluginID: pluginID, windowID: windowID)
    }

    @discardableResult
    func setRows(_ rows: [PluginRow], keep: Bool = false, pluginID: String, windowID: String) -> PluginErrorCode? {
        guard let entry = entries[Self.fullKey(pluginID: pluginID, windowID: windowID)] else { return .notFound }
        guard let view = entry.view else { return .notFound }
        guard rows.count <= Constants.maxLines else { return .limit }
        view.setRows(rows, keep: keep)
        return nil
    }

    @discardableResult
    func selectLine(_ index: Int?, pluginID: String, windowID: String) -> PluginErrorCode? {
        guard let entry = entries[Self.fullKey(pluginID: pluginID, windowID: windowID)] else { return .notFound }
        guard let view = entry.view else { return .notFound }
        if let index, !view.lines.indices.contains(index) { return .invalid }
        view.selectLine(index)
        return nil
    }

    @discardableResult
    func setControls(_ controls: [PluginControl], pluginID: String, windowID: String) -> PluginErrorCode? {
        guard let view = entries[Self.fullKey(pluginID: pluginID, windowID: windowID)]?.view else { return .notFound }
        view.setControls(controls)
        return nil
    }

    @discardableResult
    func setControl(_ id: String, text: String?, value: Bool?, enabled: Bool?, pluginID: String, windowID: String) -> PluginErrorCode? {
        guard let view = entries[Self.fullKey(pluginID: pluginID, windowID: windowID)]?.view else { return .notFound }
        return view.controls.update(id, text: text, value: value, enabled: enabled)
    }

    @discardableResult
    func setPicture(_ picture: CGImage?, label: String, aboveLines: Bool, after: Int?, pluginID: String, windowID: String) -> PluginErrorCode? {
        guard let view = entries[Self.fullKey(pluginID: pluginID, windowID: windowID)]?.view else { return .notFound }
        view.setPicture(picture, label: label, aboveLines: aboveLines, after: after)
        return nil
    }

    /// The Mac's Share menu for `file`, at the mouse in the plug-in's window (the button just clicked), else at its bottom
    func share(_ file: URL, from window: NSWindow) {
        guard let view = window.contentView else { return }
        let mouse = view.convert(window.mouseLocationOutsideOfEventStream, from: nil)
        let point = view.bounds.contains(mouse) ? mouse : NSPoint(x: view.bounds.midX, y: view.isFlipped ? view.bounds.maxY : 0)
        // From the run loop, not from the main queue the command came on: the menu waits for a choice, the queue must not
        RunLoop.main.perform(inModes: [.common]) { [onShare] in
            MainActor.assumeIsolated { onShare(file, view, NSRect(origin: point, size: NSSize(width: 1, height: 1))) }
        }
    }

    @discardableResult
    func setStyle(_ style: PluginWindowStyle, pluginID: String, windowID: String) -> PluginErrorCode? {
        guard let view = entries[Self.fullKey(pluginID: pluginID, windowID: windowID)]?.view else { return .notFound }
        view.style = style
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
        if !isWindowOpen(entry.window) { uncover(entry.window) }
        if activate { entry.window.makeKeyAndOrderFront(nil) } else { entry.window.orderFront(nil) }
        if persist {
            PersistenceManager.shared.state.generalPluginWindowVisible[key] = true
            PersistenceManager.shared.scheduleSave()
        }
        syncVisibility(entry)
        onMenuChanged?()
        return true
    }

    /// Every plug-in window first opens at the same place, beside the player: one that would hide another goes next to it
    private func uncover(_ window: NSWindow) {
        guard let screen = NSScreen.screens.first(where: { $0.visibleFrame.intersects(window.frame) }) else { return }
        let taken = NSApp.windows.filter { $0 !== window && $0 is WinampWindow && $0.isVisible }.map(\.frame)
        let origin = Self.uncovered(window.frame, taken: taken, visible: screen.visibleFrame)
        if origin != window.frame.origin { window.setFrameOrigin(origin) }
    }

    /// `frame`'s origin, unless its top left corner is a taken window's: then the nearest free place to the right, else
    /// to the left, else a title bar lower, so the title of the window under it stays in sight
    static func uncovered(_ frame: NSRect, taken: [NSRect], visible: NSRect) -> NSPoint {
        func covers(_ rect: NSRect) -> Bool {
            taken.contains { abs($0.minX - rect.minX) <= 1 && abs($0.maxY - rect.maxY) <= 1 }
        }
        func slide(_ next: (NSRect) -> CGFloat) -> NSRect? {
            var rect = frame
            while let hit = taken.first(where: { $0.insetBy(dx: 1, dy: 1).intersects(rect) }) { rect.origin.x = next(hit) }
            return rect.minX >= visible.minX && rect.maxX <= visible.maxX ? rect : nil
        }
        guard covers(frame) else { return frame.origin }
        if let free = slide({ $0.maxX }) ?? slide({ $0.minX - frame.width }) { return free.origin }
        var rect = frame
        let titleBar = AppConstants.Window.shadeHeight * PersistenceManager.shared.state.interfaceScale.multiplier
        while covers(rect) { rect.origin.y -= titleBar }
        return rect.origin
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
