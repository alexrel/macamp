import Cocoa
import Foundation
import Combine
import UniformTypeIdentifiers

@MainActor
public class PlayerCoordinator: NSObject, NSWindowDelegate {
    public static let shared = PlayerCoordinator()
    
    // Core Managers
    public let playlist = PlaylistModel()
    public let audioEngine = AudioEngine.shared
    public let skinManager = SkinManager.shared
    public let windowManager = WindowLayoutManager.shared
    public let persistence = PersistenceManager.shared
    
    // Windows & Views
    public var mainWindow: WinampWindow!
    public var mainView: MainWindowView!
    
    public var eqWindow: WinampWindow!
    public var eqView: EqualizerWindowView!
    
    public var plWindow: WinampWindow!
    public var plView: PlaylistWindowView!
    
    public var visualizerStudioWindow: RetroVisualizerWindow?
    /// Media Library (⌥L), made on first show
    public var libraryWindow: WinampWindow?
    public var albumArtWindow: WinampWindow?
    lazy var generalPlugins = GeneralPluginHost(coordinator: self)
    var pluginWindows: PluginWindowManager { generalPlugins.windows }
    /// Library, Album Art, Video, Minibrowser, Studio and plug-in windows that went into the Dock with the player
    var hiddenByMinimize: [NSWindow] = []
    /// ⌥W put the main window away: it stays away until ⌥W or a click on the Dock icon with no other window open
    var isMainWindowHidden = false
    /// Video and Minibrowser windows (PlayerCoordinator+Media), made on first use
    var video: VideoController?
    var browser: BrowserController?
    
    var cancellables = Set<AnyCancellable>()
    public var isDeminiaturizing: Bool = false
    
    // State used by the extensions (PlayerCoordinator+*.swift)
    var blinkTimer: Timer?
    var isBlinkVisible: Bool = true
    public internal(set) var stopAfterCurrent = false
    /// Finder opens that arrive before the windows exist (launch by double-clicking a file)
    var isStarted = false
    var pendingFinderOpens: [(paths: [String], enqueue: Bool)] = []
    var preMuteVolume: Double = 0.5
    /// Preferences ▸ Visualization ▸ Refresh rate
    var visualizerThrottle = VisualizerThrottle()
    /// The Visualizer Studio's own reading of the analysis (spectrum with falloff, and the waveform), so it works
    /// whatever the main window's visualizer shows (spectrum, oscilloscope or off)
    let studioFeed: VisualizerView = { let v = VisualizerView(); v.mode = .spectrum; return v }()
    /// Disk Writer run in progress (Play with the Disk Writer output)
    var diskWriterTask: Task<Void, Never>?
    
    private override init() {
        super.init()
    }
    
    public func start() {
        // 1. Restore active custom skin before views/windows are created, so views render with it immediately
        if let skinPath = persistence.state.activeSkinPath {
            if let skinURL = skinManager.savedSkinURL(skinPath) {
                if !skinManager.loadSkin(from: skinURL) {
                    persistence.state.activeSkinPath = nil
                    persistence.saveSession()
                }
            } else {
                persistence.state.activeSkinPath = nil
                persistence.saveSession()
            }
        }
        
        setupWindows()
        setupBindings()
        restoreState()
        generalPlugins.startEnabled()
        playlist.autosaves = true
        // Scrobbles left from the last session (no network then); does nothing while the plug-in is off
        Task { await Scrobbler.shared.flush() }
        showWindows()
        if persistence.state.isLibraryVisible { showLibraryWindow(); mainWindow.makeKeyAndOrderFront(nil) }
        if persistence.state.albumArtEnabled && persistence.state.isAlbumArtVisible { showAlbumArtWindow(); mainWindow.makeKeyAndOrderFront(nil) }
        watchForAudioCDs()
        PluginConversion.onProgress = { [weak self] url, fraction in
            let text = "Converting for playback: \(Int(fraction * 100))%"
            self?.mainView.marquee.showTemporaryMessage(text, duration: 1)
            if let video = self?.video, VideoController.isVideo(url) { video.frameView.info = "\(url.lastPathComponent): \(text)" }
        }
        if persistence.state.isBrowserVisible { browserController.show(); mainWindow.makeKeyAndOrderFront(nil) }
        if persistence.state.isStudioVisible { startVisualizerStudio(); mainWindow.makeKeyAndOrderFront(nil) }
        if persistence.state.libraryRescanOnStart { Task { await MediaLibrary.shared.rescan() } }
        MediaLibrary.shared.watchFolders()
        isStarted = true
        // First start: Winamp's installer launched it with demo.mp3, the llama intro, which then stayed in the playlist
        // as an ordinary entry. Copied out of the bundle, whose path changes when the app is moved or translocated.
        if persistence.isFirstRun, playlist.tracks.isEmpty, pendingFinderOpens.isEmpty,
           let bundled = Bundle.main.url(forResource: "demo", withExtension: "mp3") {
            let demo = persistence.baseDir.appendingPathComponent("demo.mp3")
            try? FileManager.default.copyItem(at: bundled, to: demo)
            if FileManager.default.fileExists(atPath: demo.path) { handleDroppedFiles([demo.path]) }
        }
        processPendingFinderOpens()
    }
    
    // MARK: - Window Setup
    func setupWindows() {
        let state = persistence.state
        let savedPositions = state.windowPositions
        windowManager.currentScale = state.scaleFactor.scale
        let scale = windowManager.scale(for: .main)
        let eqScale = windowManager.scale(for: .equalizer)
        let plScale = windowManager.scale(for: .playlist)
        let mainHeight = state.isMainWindowShade ? AppConstants.Window.shadeHeight : AppConstants.Window.height
        let eqHeight = state.isEqWindowShade ? AppConstants.Window.shadeHeight : AppConstants.Window.height
        let mainSize = windowManager.frameSize(for: .main, logical: NSSize(width: AppConstants.Window.width, height: mainHeight))
        let eqSize = windowManager.frameSize(for: .equalizer, logical: NSSize(width: AppConstants.Window.width, height: eqHeight))
        
        let screenFrame = NSScreen.main?.visibleFrame ?? NSRect(x: 100, y: 100, width: 1200, height: 800)
        let defaultOriginX = floor(screenFrame.minX + max(50, (screenFrame.width - mainSize.width) / 2))
        let defaultOriginY = floor(screenFrame.maxY - 150)
        
        // Playlist sizing (canonical 25px X step, 29px Y step)
        let rawPlW = CGFloat(state.playlistWindowSize.first ?? Double(AppConstants.Window.width))
        let rawPlH = CGFloat(state.playlistWindowSize.last ?? Double(AppConstants.Window.height))
        let stepsX = max(0, round((rawPlW - AppConstants.Window.width) / AppConstants.Window.resizeStepX))
        let plW = AppConstants.Window.width + stepsX * AppConstants.Window.resizeStepX
        let stepsY = max(0, round((rawPlH - AppConstants.Window.height) / AppConstants.Window.resizeStepY))
        let plH = AppConstants.Window.height + stepsY * AppConstants.Window.resizeStepY
        let plHeight = state.isPlaylistShade ? AppConstants.Window.shadeHeight : plH
        let plSize = windowManager.frameSize(for: .playlist, logical: NSSize(width: plW, height: plHeight))
        
        let mainRect: NSRect
        let eqRect: NSRect
        let plRect: NSRect
        
        if let mPos = savedPositions["main"], mPos.count >= 2,
           let ePos = savedPositions["equalizer"], ePos.count >= 2,
           let pPos = savedPositions["playlist"], pPos.count >= 2 {
            
            // An entry gives the top-left corner (see savedFrame(of:)); the size follows from the state above
            func restored(_ pos: [Double], _ size: NSSize) -> NSRect {
                let top = pos.count >= 4 ? pos[1] + pos[3] : pos[1] + size.height
                return NSRect(x: pos[0], y: top - size.height, width: size.width, height: size.height)
            }
            let rawMainRect = restored(mPos, mainSize)
            let rawEqRect = restored(ePos, eqSize)
            let rawPlRect = restored(pPos, plSize)
            
            // Check if saved position is visible on any currently connected screen
            if windowManager.isRectVisibleOnAnyScreen(rawMainRect) {
                mainRect = rawMainRect
                eqRect = rawEqRect
                plRect = rawPlRect
            } else {
                // Saved positions were on a disconnected display!
                windowManager.savedExternalPositions = [
                    .main: rawMainRect.origin,
                    .equalizer: rawEqRect.origin,
                    .playlist: rawPlRect.origin
                ]
                windowManager.hasUserMovedWindowsSinceRelocation = false
                
                // Relocate entire docked cluster to main screen preserving relative offsets
                let deltaX = defaultOriginX - rawMainRect.minX
                let deltaY = defaultOriginY - rawMainRect.minY
                mainRect = NSRect(origin: NSPoint(x: round(rawMainRect.minX + deltaX), y: round(rawMainRect.minY + deltaY)), size: rawMainRect.size)
                eqRect = NSRect(origin: NSPoint(x: round(rawEqRect.minX + deltaX), y: round(rawEqRect.minY + deltaY)), size: rawEqRect.size)
                plRect = NSRect(origin: NSPoint(x: round(rawPlRect.minX + deltaX), y: round(rawPlRect.minY + deltaY)), size: rawPlRect.size)
            }
        } else {
            // Default standard Winamp layout (Main top -> EQ middle -> PL bottom)
            mainRect = NSRect(origin: NSPoint(x: defaultOriginX, y: defaultOriginY), size: mainSize)
            eqRect = NSRect(origin: NSPoint(x: defaultOriginX, y: mainRect.minY - eqSize.height), size: eqSize)
            plRect = NSRect(origin: NSPoint(x: defaultOriginX, y: eqRect.minY - plSize.height), size: plSize)
        }
        
        // 1. Main Window
        mainWindow = WinampWindow(windowID: .main, contentRect: mainRect)
        mainWindow.delegate = self
        mainView = MainWindowView()
        mainView.isShadeMode = state.isMainWindowShade
        mainView.autoresizesSubviews = false
        mainWindow.contentView = mainView
        mainWindow.updateContentScale(scale, logicalSize: NSSize(width: AppConstants.Window.width, height: mainHeight))
        
        // 2. Equalizer Window
        eqWindow = WinampWindow(windowID: .equalizer, contentRect: eqRect)
        eqView = EqualizerWindowView()
        eqView.isShadeMode = state.isEqWindowShade
        eqView.autoresizesSubviews = false
        eqWindow.contentView = eqView
        eqWindow.updateContentScale(eqScale, logicalSize: NSSize(width: AppConstants.Window.width, height: eqHeight))
        
        // 3. Playlist Window
        plWindow = WinampWindow(windowID: .playlist, contentRect: plRect)
        plView = PlaylistWindowView(playlist: playlist)
        plView.isShadeMode = state.isPlaylistShade
        plView.autoresizesSubviews = false
        plWindow.contentView = plView
        plWindow.updateContentScale(plScale, logicalSize: NSSize(width: plW, height: plHeight))
        plWindow.initialFirstResponder = plView // playlist keyboard navigation works as soon as the window is key
    }
    
    // MARK: - Window Display
    func showWindows() {
        bringAllWindowsToFront()
        updateActivityState()
    }
    
    /// Main, EQ and Playlist are one player: a click on one brings the other two up right under it (above the Library)
    func raisePlayerGroup(around key: NSWindow?) {
        let group: [NSWindow] = [mainWindow, eqWindow, plWindow].compactMap { $0 }
        guard let key, group.contains(where: { $0 === key }) else { return }
        for window in group where window !== key && window.isVisible && !window.isMiniaturized {
            window.order(.below, relativeTo: key.windowNumber)
        }
    }

    public func updateTitleBarFocus() {
        mainView?.needsDisplay = true
        eqView?.needsDisplay = true
        plView?.needsDisplay = true
        for window in auxWindows(withStudio: true) { window.contentView?.needsDisplay = true }
    }
    
    public func refreshAllViews() {
        mainView?.setNeedsDisplayRecursively()
        eqView?.setNeedsDisplayRecursively()
        plView?.setNeedsDisplayRecursively()
        // Their frames are skinned too: without this they kept the old skin until clicked
        for window in auxWindows(withStudio: true) { window.contentView?.setNeedsDisplayRecursively() }
        updateWindowMasks()
    }
    
    // MARK: - Activity Gating (CPU / battery)
    
    func isWindowOnScreen(_ window: NSWindow?) -> Bool {
        guard let window, window.isVisible, !window.isMiniaturized, !NSApp.isHidden else { return false }
        return window.occlusionState.contains(.visible)
    }
    
    /// Turns per-frame work on only when someone can see it: spectrum tap (visualizer visible and on),
    /// marquee scrolling (main window visible) and the pause blink (a time display visible).
    public func updateActivityState() {
        guard let mainView else { return }
        let mainVisible = isWindowOnScreen(mainWindow)
        let studioVisible = isWindowOnScreen(visualizerStudioWindow)
        visualizerStudioWindow?.studioView.setActivity(visible: studioVisible, playing: audioEngine.status == .playing)
        audioEngine.isAnalysisEnabled = (mainVisible && mainView.visualizer.mode != .off) || studioVisible
        mainView.marquee.isScrollingActive = mainVisible
        video?.follow()
        updateBlinkState(for: audioEngine.status)
        pluginWindows.syncVisibility()
    }
    
    func cycleVisualizerMode() {
        let next = mainView.visualizer.mode.next
        setVisualizerMode(next)
        let modeName = (next == .spectrum) ? "Spectrum" : (next == .oscilloscope ? "Oscilloscope" : "Off")
        mainView.marquee.showTemporaryMessage("Vis Mode: \(modeName)")
    }
}
