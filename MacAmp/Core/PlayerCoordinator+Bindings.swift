import Cocoa
import Combine

// Callbacks and notifications that tie the engine, the windows and the plug-ins together
extension PlayerCoordinator {
    func setupBindings() {
        bindPlayback()
        bindMainWindow()
        bindEqualizerAndWindows()
        bindPlaylist()
        bindSkinAndSystemEvents()
    }

    private func bindPlayback() {
        audioEngine.onStatusUpdate = { [weak self] status in
            guard let self else { return }
            if status == .stopped { self.video?.playbackStopped() }
            self.persistence.state.lastPlaybackState = status
            self.persistence.state.lastPlayedTrackTime = self.audioEngine.currentTime
            if let curIdx = self.playlist.currentIndex, curIdx < self.playlist.tracks.count {
                self.persistence.state.lastPlayedTrackIndex = curIdx
                self.persistence.state.lastPlayedTrackURL = self.playlist.tracks[curIdx].url.absoluteString
            }
            self.persistence.scheduleSave()
            
            self.mainView.timeDisplay.status = status
            self.plView.status = status
            Scrobbler.shared.playbackChanged(playing: status == .playing)
            self.updateBlinkState(for: status)
            self.mainView.seekSlider.isThumbHidden = (status == .stopped)
            if status == .stopped {
                self.mainView.seekSlider.value = 0.0
            }
            // Winamp: a paused visualizer freezes on its last picture, a stopped one goes back to the skin's
            if status == .stopped {
                self.mainView.visualizer.clear()
            }
            self.updateActivityState()
            self.mainView.needsDisplay = true
            self.plView.needsDisplay = true
            self.generalPlugins.playbackChanged()
        }

        audioEngine.onSeek = { [weak self] position in
            self?.generalPlugins.seekChanged(position)
            self?.video?.follow()
        }

        audioEngine.onVolumeUpdate = { [weak self] value in self?.generalPlugins.volumeChanged(value) }
        audioEngine.trackGainFor = { [weak self] in await self?.generalPlugins.prepare($0) ?? 0 }
        audioEngine.resolveEntry = { [weak self] in
            guard let self else { throw CancellationError() }
            return try await self.generalPlugins.resolve($0)
        }
        playlist.onTracksChanged = { [weak self] in self?.generalPlugins.playlistChanged() }
        playlist.isCurrentPlaying = { [weak self] in self.map { $0.audioEngine.status != .stopped } ?? false }
        playlist.onSelectionChanged = { [weak self] in self?.generalPlugins.selectionChanged() }
        // @Published sends before the value is stored: plug-ins read it on the next turn of the run loop
        Publishers.CombineLatest(playlist.$isShuffle, playlist.$isRepeat).dropFirst().removeDuplicates(by: ==)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.generalPlugins.optionsChanged() }
            .store(in: &cancellables)
        
        audioEngine.onTimeUpdate = { [weak self] currentSec in
            guard let self else { return }
            self.mainView.timeDisplay.currentTime = currentSec
            self.plView.currentTime = currentSec
            if let meta = self.audioEngine.currentMetadata, meta.duration > 0 {
                if !self.mainView.seekSlider.isDragging {
                    self.mainView.seekSlider.value = currentSec / meta.duration
                }
            }
        }
        
        mainView.seekSlider.onValueChanged = { [weak self] val in
            guard let self, let meta = self.audioEngine.currentMetadata, meta.duration > 0 else { return }
            let scrubSec = val * meta.duration
            self.mainView.timeDisplay.currentTime = scrubSec
            self.plView.currentTime = scrubSec
            let curM = Int(scrubSec) / 60
            let curS = Int(scrubSec) % 60
            let totM = Int(meta.duration) / 60
            let totS = Int(meta.duration) % 60
            let percent = Int(round(val * 100.0))
            let msg = String(format: "Seek To: %02d:%02d/%02d:%02d (%d%%)", curM, curS, totM, totS, percent)
            self.mainView.marquee.showTemporaryMessage(msg)
        }
        
        mainView.seekSlider.onTrackingEnded = { [weak self] val in
            guard let self, let meta = self.audioEngine.currentMetadata, meta.duration > 0 else { return }
            self.seek(to: val * meta.duration)
        }
        
        audioEngine.onVisualizerFrame = { [weak self] frame in
            guard let self else { return }
            let (draw, frames) = self.visualizerThrottle.shouldDraw(at: CACurrentMediaTime(), fps: self.persistence.state.visualizerFPS)
            guard draw else { return }
            // Only while playing: the emptied frame sent when analysis switches off would make a paused picture fall
            // and repaint a stopped one
            if self.audioEngine.status == .playing {
                self.mainView.visualizer.falloffScale = frames
                self.mainView.visualizer.update(from: frame)
            }
            if let studio = self.visualizerStudioWindow, studio.isVisible {
                self.studioFeed.falloffScale = frames
                self.studioFeed.update(from: frame)
                studio.updateSpectrum(self.studioFeed.spectrumAmplitudes)
                studio.updateWaveform(self.studioFeed.waveformPoints)
            }
        }
        
        audioEngine.onStreamEvent = { [weak self] message in
            self?.mainView.marquee.showTemporaryMessage(message, duration: 2.5)
        }
        
        audioEngine.onMetadataUpdate = { [weak self] artist, title, bitrate, sampleRate, isSong in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.mainView.marquee.text = TrackItem.displayName(artist: artist, title: title)
                self.mainView.marquee.resetScroll()
                if let current = self.audioEngine.currentMetadata {
                    self.playlist.updateTrack(url: current.url, duration: 0, artist: artist, title: title)
                    self.plView.needsDisplay = true
                    // Plug-ins hear of a new song on the same station, not of the name and genre the connection reports first
                    if isSong { self.generalPlugins.trackChanged() }
                }
                self.mainView.needsDisplay = true
                MediaKeyController.shared.updateNowPlayingInfo()
                StatusBarManager.shared.updateStatus()
            }
        }
        
        audioEngine.onPlaybackFinished = { [weak self] in
            self?.handleTrackFinished()
        }
        audioEngine.crossfadeDuration = persistence.state.crossfadeSeconds
        audioEngine.canCrossfadeIntoNext = { [weak self] in
            guard let self else { return false }
            // A CUE album plays continuously (live / gapless albums), so its tracks don't crossfade
            return self.advancesAtTrackEnd && self.playlist.hasNext && self.playlist.currentTrack?.url.playbackRange == nil
        }
        audioEngine.gaplessNextURL = { [weak self] in
            guard let self, self.advancesAtTrackEnd, !self.persistence.state.diskWriterEnabled,
                  let url = self.playlist.peekNext?.url, !AudioCD.isRipping(url) else { return nil }
            return url
        }
    }

    private func bindMainWindow() {
        wireMainWindowControls()
        mainView.onEject = { [weak self] in self?.openFileDialog() }
        mainView.onOpenOptions = { [weak self] in
            guard let self else { return }
            let pt = self.mainWindow.convertToScreen(NSRect(x: 10, y: self.mainWindow.frame.height - 20, width: 0, height: 0)).origin
            self.showMainContextMenu(at: pt)
        }
        
        mainView.shuffleToggle.onChanged = { [weak self] isShuffle in
            self?.playlist.isShuffle = isShuffle
            self?.persistence.state.isShuffle = isShuffle
        }
        
        mainView.repeatToggle.onChanged = { [weak self] isRepeat in
            self?.playlist.isRepeat = isRepeat
            self?.persistence.state.isRepeat = isRepeat
        }
        
        mainView.volumeSlider.onValueChanged = { [weak self] in self?.setVolume($0) }
        eqView.eqShadeVolumeSlider.onValueChanged = mainView.volumeSlider.onValueChanged
        mainView.balanceSlider.onValueChanged = { [weak self] in self?.setBalance($0) }
        eqView.eqShadeBalanceSlider.onValueChanged = mainView.balanceSlider.onValueChanged
    }

    private func bindEqualizerAndWindows() {
        // Equalizer frequency band & preamp feedback in marquee
        eqView.onBandAdjusted = { [weak self] name, gainDb in
            guard let self else { return }
            let sign = gainDb >= 0 ? "+" : "-"
            let formatted = String(format: "EQ: %@: %@%.1f db", name, sign, abs(gainDb))
            self.mainView.marquee.showTemporaryMessage(formatted)
            self.generalPlugins.eqChanged()
        }
        
        // Layout change persistence
        windowManager.onLayoutChanged = { [weak self] in
            self?.saveWindowLayout()
        }
        
        // Window Toggles
        mainView.eqToggle.onChanged = { [weak self] isVisible in
            guard let self else { return }
            self.persistence.state.isEqWindowVisible = isVisible
            if isVisible {
                self.eqWindow.level = self.persistence.state.isAlwaysOnTop ? .floating : .normal
                self.bringAllWindowsToFront()
            } else {
                self.eqWindow.orderOut(nil)
            }
            self.windowManager.updateAdjacencies()
            self.saveWindowLayout()
        }
        
        mainView.plToggle.onChanged = { [weak self] isVisible in
            guard let self else { return }
            self.persistence.state.isPlaylistVisible = isVisible
            if isVisible {
                self.plWindow.level = self.persistence.state.playlistAlwaysOnTop ? .floating : .normal
                self.bringAllWindowsToFront()
            } else {
                self.plWindow.orderOut(nil)
            }
            self.windowManager.updateAdjacencies()
            self.saveWindowLayout()
        }
        
        // EQ Toggles
        eqView.onToggle.onChanged = { [weak self] isOn in
            guard let self else { return }
            self.audioEngine.setEqEnabled(isOn)
            self.persistence.state.isEqEnabled = isOn
            self.persistence.saveSession()
            self.generalPlugins.eqChanged()
        }
        audioEngine.onRateChange = { [weak self] _ in self?.generalPlugins.speedChanged() }
        eqView.onEqChanged = { [weak self] in self?.generalPlugins.eqChanged() }
        
        eqView.autoToggle.onChanged = { [weak self] isOn in
            guard let self else { return }
            self.persistence.state.isEqAuto = isOn
            self.persistence.state.autoGenreEQ = isOn
            self.persistence.saveSession()
            self.generalPlugins.eqChanged()
        }
        
        // Shade mode toggles
        mainView.onToggleShade = { [weak self] in self?.toggleMainShade() }
        eqView.onToggleShade = { [weak self] in self?.toggleEqShade() }
        plView.onToggleShade = { [weak self] in self?.togglePlShade() }
        
        // Close EQ & PL
        eqView.onClose = { [weak self] in
            self?.mainView.eqToggle.isOn = false
        }
        plView.onClose = { [weak self] in
            self?.mainView.plToggle.isOn = false
        }
        
        // ClutterBar buttons (A, I, D, V)
        mainView.onToggleAlwaysOnTop = { [weak self] in self?.handleToggleAlwaysOnTop() }
        mainView.onTrackInfo = { [weak self] in self?.showTrackInfoWindow() }
        mainView.onToggleDoubleSize = { [weak self] in self?.toggleDoubleSize() }
        mainView.onToggleVisualizerMode = { [weak self] in self?.cycleVisualizerMode() }
        
        // Time display mode toggle
        mainView.timeDisplay.onToggleMode = { [weak self] in self?.toggleTimeDisplayMode() }
        
        // Visualizer mode cycle (clicking directly on visualizer view)
        mainView.visualizer.onToggleMode = { [weak self] in self?.cycleVisualizerMode() }
        mainView.visualizer.menuProvider = { [weak self] in self?.buildVisualizationMenu() ?? NSMenu() }
    }

    private func bindPlaylist() {
        // Playlist callbacks
        plView.onPlayTrack = { [weak self] track in
            self?.loadAndPlay(track: track)
        }
        plView.onAddFiles = { [weak self] in
            self?.openFileDialog()
        }
        plView.onPlay = { [weak self] in self?.handlePlay() }
        plView.onPause = { [weak self] in self?.handlePause() }
        plView.onStop = { [weak self] in self?.handleStop() }
        plView.onPrevious = { [weak self] in self?.playPrevious() }
        plView.onNext = { [weak self] in self?.playNext() }
        plView.onEject = { [weak self] in self?.openFileDialog() }
        
        // Observe playlist changes to automatically update playlist view
        playlist.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.plView.needsDisplay = true
            }
            .store(in: &cancellables)
    }

    private func bindSkinAndSystemEvents() {
        // Redraw on skin change
        skinManager.skinDidChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.refreshAllViews()
                // New skin, new cursors
                self.mainView.invalidateSkinCursorsRecursively()
                self.eqView.invalidateSkinCursorsRecursively()
                self.plView.invalidateSkinCursorsRecursively()
                self.visualizerStudioWindow?.frameView.invalidateSkinCursorsRecursively()
                for window in self.pluginWindows.allWindows {
                    (window.contentView as? GenWindowFrameView)?.invalidateSkinCursorsRecursively()
                }
                self.generalPlugins.skinChanged()
            }
            .store(in: &cancellables)
            
        // Observe window focus & application active state changes to update active titlebars
        NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] note in
                self?.updateTitleBarFocus()
                self?.raisePlayerGroup(around: note.object as? NSWindow)
            }
            .store(in: &cancellables)
            
        NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.updateTitleBarFocus() }
            .store(in: &cancellables)
            
        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.updateTitleBarFocus() }
            .store(in: &cancellables)
            
        NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.updateTitleBarFocus() }
            .store(in: &cancellables)
            
        // Hidden (Cmd+H), minimized or fully covered windows: stop visualizer, marquee and blink work
        let activityNotifications: [(NotificationCenter, Notification.Name)] = [
            (NotificationCenter.default, NSWindow.didChangeOcclusionStateNotification),
            (NotificationCenter.default, NSWindow.didMiniaturizeNotification),
            (NotificationCenter.default, NSWindow.didDeminiaturizeNotification),
            (NotificationCenter.default, NSApplication.didHideNotification),
            (NotificationCenter.default, NSApplication.didUnhideNotification)
        ]
        for (center, name) in activityNotifications {
            center.publisher(for: name)
                .receive(on: RunLoop.main)
                .sink { [weak self] _ in self?.updateActivityState() }
                .store(in: &cancellables)
        }
        
        // Observe screen configuration changes (monitor connect/disconnect, resolution changes)
        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.windowManager.handleScreenParametersChanged()
            }
            .store(in: &cancellables)
    }
}
