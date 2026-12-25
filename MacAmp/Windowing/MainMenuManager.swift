import Cocoa

@MainActor
public final class MainMenuManager: NSObject, NSMenuDelegate {
    public static let shared = MainMenuManager()
    
    private var optionsMenu: NSMenu?
    private var playbackMenu: NSMenu?
    private var windowMenu: NSMenu?
    private var skinsSubmenu: NSMenu?
    private var bookmarksMenu: NSMenu?
    private var audioOutputSubmenu: NSMenu?
    
    private var alwaysOnTopItem: NSMenuItem?
    private var doubleSizeItem: NSMenuItem?
    private var eqToggleItem: NSMenuItem?
    private var plToggleItem: NSMenuItem?
    /// Shown only while the Album Art plug-in is on, as in the Winamp main menu
    private var albumArtItem: NSMenuItem?
    /// Dynamic items for windows declared by enabled General Purpose plug-ins
    private var pluginWindowItems: [NSMenuItem] = []
    private var repeatItem: NSMenuItem?
    private var shuffleItem: NSMenuItem?
    private var stopAfterCurrentItem: NSMenuItem?
    private var manualAdvanceItem: NSMenuItem?
    
    public override init() {
        super.init()
    }
    
    /// A ⌘ key in a non-Latin layout (Russian – PC): the layout gives "c" under ⌘ but the event's plain character is
    /// Cyrillic "с", and the menu matches only the plain one, so ⌘C / ⌘V did nothing in text fields. Returns the same
    /// key with its Latin character; nil when the key needs no help.
    nonisolated static func latinKeyEquivalent(for event: NSEvent) -> NSEvent? {
        guard event.type == .keyDown, event.modifierFlags.contains(.command),
              let latin = event.characters, !latin.isEmpty, latin.allSatisfy(\.isASCII),
              let plain = event.charactersIgnoringModifiers, !plain.allSatisfy(\.isASCII) else { return nil }
        return NSEvent.keyEvent(with: .keyDown, location: event.locationInWindow, modifierFlags: event.modifierFlags,
                                timestamp: event.timestamp, windowNumber: event.windowNumber, context: nil,
                                characters: latin, charactersIgnoringModifiers: latin, isARepeat: event.isARepeat,
                                keyCode: event.keyCode)
    }
    
    /// Once at launch: such keys reach the menu (Edit, File...) with their Latin character
    public func installLatinKeyEquivalents() {
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard let latin = MainMenuManager.latinKeyEquivalent(for: event),
                  MainActor.assumeIsolated({ NSApp.mainMenu?.performKeyEquivalent(with: latin) }) == true else { return event }
            return nil
        }
    }
    
    public func setupMenu() {
        let mainMenu = NSMenu()
        let coord = PlayerCoordinator.shared
        
        // 1. Application Menu ("MacAmp")
        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu(title: "MacAmp")
        appMenu.addItem(coord.menuItem("About MacAmp", #selector(PlayerCoordinator.handleAbout)))
        appMenu.addItem(.separator())
        appMenu.addItem(coord.menuItem("Preferences...", #selector(PlayerCoordinator.handlePreferences), key: ",", mods: [.command]))
        appMenu.addItem(.separator())
        
        let servicesItem = NSMenuItem(title: "Services", action: nil, keyEquivalent: "")
        let servicesMenu = NSMenu(title: "Services")
        servicesItem.submenu = servicesMenu
        NSApp.servicesMenu = servicesMenu
        appMenu.addItem(servicesItem)
        appMenu.addItem(.separator())
        
        let hideItem = NSMenuItem(title: "Hide MacAmp", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        hideItem.keyEquivalentModifierMask = [.command]
        appMenu.addItem(hideItem)
        
        let hideOthersItem = NSMenuItem(title: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthersItem.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(hideOthersItem)
        
        let showAllItem = NSMenuItem(title: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        appMenu.addItem(showAllItem)
        appMenu.addItem(.separator())
        
        let quitItem = NSMenuItem(title: "Quit MacAmp", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quitItem.keyEquivalentModifierMask = [.command]
        appMenu.addItem(quitItem)
        
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)
        
        // 2. File Menu
        let fileMenuItem = NSMenuItem()
        let fileMenu = NSMenu(title: "File")
        fileMenu.addItem(coord.menuItem("Open Audio File...", #selector(PlayerCoordinator.handlePlayFile), key: "o", mods: [.command]))
        fileMenu.addItem(coord.menuItem("Open Folder...", #selector(PlayerCoordinator.handlePlayDirectory), key: "O", mods: [.command, .shift]))
        fileMenu.addItem(coord.menuItem("Open Location URL...", #selector(PlayerCoordinator.handlePlayURL), key: "u", mods: [.command]))
        fileMenu.addItem(.separator())
        
        let closeItem = NSMenuItem(title: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        closeItem.keyEquivalentModifierMask = [.command]
        fileMenu.addItem(closeItem)
        
        fileMenuItem.submenu = fileMenu
        mainMenu.addItem(fileMenuItem)
        
        // Standard Edit menu: text fields (Track Info, Jump to File, Preferences) need ⌘C/⌘V/⌘X/⌘A/⌘Z
        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redoItem = editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redoItem.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)
        
        // 3. Playback Menu
        let pbMenuItem = NSMenuItem()
        let pbMenu = NSMenu(title: "Playback")
        pbMenu.delegate = self
        self.playbackMenu = pbMenu
        
        // Winamp single-letter keys; ⌘-letters stay free for Edit
        pbMenu.addItem(coord.menuItem("Previous", #selector(PlayerCoordinator.handlePrev), key: "z"))
        pbMenu.addItem(coord.menuItem("Play", #selector(PlayerCoordinator.handlePlay), key: "x"))
        pbMenu.addItem(coord.menuItem("Pause", #selector(PlayerCoordinator.handlePause), key: "c"))
        pbMenu.addItem(coord.menuItem("Stop", #selector(PlayerCoordinator.handleStop), key: "v"))
        pbMenu.addItem(coord.menuItem("Stop w/ fadeout", #selector(PlayerCoordinator.handleStopWithFadeout), key: "v", mods: [.shift]))
        let stopAfterItem = coord.menuItem("Stop after current", #selector(PlayerCoordinator.handleToggleStopAfterCurrent), key: "v", mods: [.control])
        pbMenu.addItem(stopAfterItem)
        stopAfterCurrentItem = stopAfterItem
        pbMenu.addItem(coord.menuItem("Next", #selector(PlayerCoordinator.handleNext), key: "b"))
        pbMenu.addItem(.separator())
        let repItem = coord.menuItem("Repeat", #selector(PlayerCoordinator.handleToggleRepeat), key: "r")
        pbMenu.addItem(repItem)
        repeatItem = repItem
        let shufItem = coord.menuItem("Shuffle", #selector(PlayerCoordinator.handleToggleShuffle), key: "s")
        pbMenu.addItem(shufItem)
        shuffleItem = shufItem
        let manualItem = coord.menuItem("Manual playlist advance", #selector(PlayerCoordinator.handleToggleManualAdvance))
        pbMenu.addItem(manualItem)
        manualAdvanceItem = manualItem
        pbMenu.addItem(.separator())
        pbMenu.addItem(coord.menuItem("Jump to File...", #selector(PlayerCoordinator.handleJumpToFile), key: "j"))
        pbMenu.addItem(coord.menuItem("Jump to Time...", #selector(PlayerCoordinator.handleJumpToTime), key: "j", mods: [.control]))
        
        pbMenuItem.submenu = pbMenu
        mainMenu.addItem(pbMenuItem)
        
        // Bookmarks Menu (rebuilt in updateStates)
        let bookmarksMenuItem = NSMenuItem()
        let bookmarks = NSMenu(title: "Bookmarks")
        bookmarks.delegate = self
        bookmarksMenu = bookmarks
        coord.fillBookmarksMenu(bookmarks)
        bookmarksMenuItem.submenu = bookmarks
        mainMenu.addItem(bookmarksMenuItem)
        
        // 4. Track Menu
        let trackMenuItem = NSMenuItem()
        let trackMenu = NSMenu(title: "Track")
        trackMenu.addItem(coord.menuItem("Track Info / ID3 Tag Editor...", #selector(PlayerCoordinator.handleTrackInfo), key: "3", mods: [.option]))
        
        trackMenuItem.submenu = trackMenu
        mainMenu.addItem(trackMenuItem)
        
        // 5. Options Menu
        let optionsMenuItem = NSMenuItem()
        let optsMenu = NSMenu(title: "Options")
        optsMenu.delegate = self
        self.optionsMenu = optsMenu
        optsMenu.addItem(coord.menuItem("Preferences...", #selector(PlayerCoordinator.handlePreferences), key: "p", mods: [.control]))
        optsMenu.addItem(.separator())
        
        let skinsItem = NSMenuItem(title: "Skins", action: nil, keyEquivalent: "")
        let skinsSub = NSMenu(title: "Skins")
        skinsItem.submenu = skinsSub
        self.skinsSubmenu = skinsSub
        optsMenu.addItem(skinsItem)
        
        let outputItem = NSMenuItem(title: "Audio Output", action: nil, keyEquivalent: "")
        let outputSub = NSMenu(title: "Audio Output")
        outputItem.submenu = outputSub
        self.audioOutputSubmenu = outputSub
        optsMenu.addItem(outputItem)
        optsMenu.addItem(.separator())
        let aotItem = coord.menuItem("Always On Top", #selector(PlayerCoordinator.handleToggleAlwaysOnTop), key: "t", mods: [.command])
        optsMenu.addItem(aotItem)
        alwaysOnTopItem = aotItem
        let dblItem = coord.menuItem("Double Size", #selector(PlayerCoordinator.handleToggleDoubleSize), key: "d", mods: [.control])
        optsMenu.addItem(dblItem)
        doubleSizeItem = dblItem
        
        optionsMenuItem.submenu = optsMenu
        mainMenu.addItem(optionsMenuItem)
        
        // 6. Window Menu
        let winMenuItem = NSMenuItem()
        let winMenu = NSMenu(title: "Window")
        winMenu.delegate = self
        self.windowMenu = winMenu
        
        // Winamp 2.95 window keys: ⌥W main, ⌥E playlist, ⌥G equalizer
        winMenu.addItem(coord.menuItem("Main Window", #selector(PlayerCoordinator.handleToggleMainWindow), key: "w", mods: [.option]))
        let plItem = coord.menuItem("Playlist Editor", #selector(PlayerCoordinator.handleTogglePlaylist), key: "e", mods: [.option])
        winMenu.addItem(plItem)
        plToggleItem = plItem
        let eqItem = coord.menuItem("Equalizer", #selector(PlayerCoordinator.handleToggleEqualizer), key: "g", mods: [.option])
        winMenu.addItem(eqItem)
        eqToggleItem = eqItem
        
        for (title, action, key) in [("Library", #selector(PlayerCoordinator.handleToggleLibrary), "l"),
                                     ("Minibrowser", #selector(PlayerCoordinator.handleToggleBrowser), "t"),
                                     ("Video", #selector(PlayerCoordinator.handleToggleVideo), "v")] {
            winMenu.addItem(coord.menuItem(title, action, key: key, mods: [.option]))
        }
        let artItem = coord.menuItem(PlayerCoordinator.albumArtTitle, #selector(PlayerCoordinator.handleToggleAlbumArt))
        winMenu.addItem(artItem)
        albumArtItem = artItem
        winMenu.addItem(coord.menuItem("Retro Visualizer Studio", #selector(PlayerCoordinator.handleToggleVisualizerStudio), key: "k", mods: [.control, .shift]))
        winMenu.addItem(.separator())
        winMenu.addItem(coord.menuItem("Minimize All", #selector(PlayerCoordinator.handleMinimizeAll), key: "m", mods: [.command]))
        winMenu.addItem(coord.menuItem("Bring All to Front", #selector(PlayerCoordinator.handleBringAllToFront)))
        
        winMenuItem.submenu = winMenu
        mainMenu.addItem(winMenuItem)
        NSApp.windowsMenu = winMenu
        
        // 7. Help Menu
        let helpMenuItem = NSMenuItem()
        let helpMenu = NSMenu(title: "Help")
        helpMenu.addItem(coord.menuItem("About MacAmp", #selector(PlayerCoordinator.handleAbout)))
        
        helpMenuItem.submenu = helpMenu
        mainMenu.addItem(helpMenuItem)
        NSApp.helpMenu = helpMenu
        
        NSApp.mainMenu = mainMenu
        pluginWindowItems = []
        updateStates()
    }
    
    private func updatePluginWindowItems(coord: PlayerCoordinator) {
        guard let winMenu = windowMenu else { return }
        for item in pluginWindowItems where item.menu === winMenu {
            winMenu.removeItem(item)
        }
        pluginWindowItems = []
        guard let anchor = albumArtItem else { return }
        let anchorIndex = winMenu.index(of: anchor)
        guard anchorIndex >= 0 else { return }
        var insertAt = anchorIndex + 1
        for entry in coord.pluginWindows.menuEntries {
            let item = coord.menuItem(entry.title, #selector(PlayerCoordinator.handleTogglePluginWindow(_:)), checked: entry.isVisible)
            item.representedObject = entry.key
            winMenu.insertItem(item, at: insertAt)
            pluginWindowItems.append(item)
            insertAt += 1
        }
    }
    
    public func menuNeedsUpdate(_ menu: NSMenu) {
        updateStates()
    }
    
    public func updateStates() {
        let coord = PlayerCoordinator.shared
        alwaysOnTopItem?.state = coord.persistence.state.isAlwaysOnTop ? .on : .off
        doubleSizeItem?.state = (WindowLayoutManager.shared.currentScale == 2.0) ? .on : .off
        eqToggleItem?.state = coord.mainView?.eqToggle.isOn == true ? .on : .off
        plToggleItem?.state = coord.mainView?.plToggle.isOn == true ? .on : .off
        albumArtItem?.isHidden = !coord.persistence.state.albumArtEnabled
        updatePluginWindowItems(coord: coord)
        repeatItem?.state = coord.playlist.isRepeat ? .on : .off
        shuffleItem?.state = coord.playlist.isShuffle ? .on : .off
        stopAfterCurrentItem?.state = coord.stopAfterCurrent ? .on : .off
        manualAdvanceItem?.state = coord.persistence.state.manualPlaylistAdvance ? .on : .off
        
        if let bookmarksMenu { coord.fillBookmarksMenu(bookmarksMenu) }
        
        // Rebuild dynamic skins menu
        if let skinsMenu = skinsSubmenu {
            skinsMenu.removeAllItems()
            
            skinsMenu.addItem(coord.menuItem("Winamp Classic (Default)", #selector(PlayerCoordinator.handleResetBaseSkin), checked: SkinManager.shared.isBaseSkinActive))
            if let hd = SkinManager.shared.baseHDSkinURL {
                let item = coord.menuItem("Winamp Classic HD", #selector(PlayerCoordinator.handleSkinSelected(_:)), checked: SkinManager.shared.isBaseHDSkinActive)
                item.representedObject = hd
                skinsMenu.addItem(item)
            }
            
            let installedSkins = SkinManager.shared.installedSkins()
            if !installedSkins.isEmpty {
                skinsMenu.addItem(.separator())
                for skinURL in installedSkins {
                    let name = skinURL.deletingPathExtension().lastPathComponent
                    let isActive = (!SkinManager.shared.isBaseSkinActive && (SkinManager.shared.currentSkinURL?.path == skinURL.path || SkinManager.shared.currentSkin?.name == name))
                    let item = coord.menuItem(SkinManager.listName(for: skinURL), #selector(PlayerCoordinator.handleSkinSelected(_:)), checked: isActive)
                    item.representedObject = skinURL
                    skinsMenu.addItem(item)
                }
            }
            
            skinsMenu.addItem(.separator())
            skinsMenu.addItem(coord.menuItem("Load Skin...", #selector(PlayerCoordinator.handleLoadSkin)))
            
            skinsMenu.addItem(coord.menuItem("Open Skins Folder", #selector(PlayerCoordinator.handleOpenSkinsFolder)))
        }
        
        // Rebuild dynamic audio output menu
        if let outMenu = audioOutputSubmenu {
            let fresh = coord.buildAudioOutputSubmenu()
            let items = fresh.items
            fresh.removeAllItems()
            outMenu.items = items
        }
    }
}
