# MacAmp changelog

What changed in each version, newest first. The README shows only the latest.

## 0.23

- **Audiobooks:** a new plug-in for your books. A book is a folder of audio files; each opens where you left it, at its own speed from 1.00x to 2.00x, with chapters, jumps, bookmarks, covers, a history and reading time ([guide](guide/plugins/audiobooks.md)).
- **Big libraries and network drives:** a playlist of thousands of songs on a NAS opens at once, and adding, sorting, saving and scanning no longer freeze the player or make the sound stutter.
- **Playlist:** relative paths reach any file on the same volume (`../`), and more playlists written by Windows programs are read. A list that can't be read leaves yours as it was, and after you remove the playing track the one that followed it plays next.
- **Visualizer:** the spectrum's levels and bands are worked out as in Winamp 2.95, so the bass no longer covers the rest.
- **App icon:** Liquid Glass on macOS 26: Light, Dark, Clear and Tinted (#42, thanks @juanra).
- **Check for updates:** GitHub's address for updates often answers 429 since December 25, so MacAmp asks another one first. 0.13–0.22 may need this version downloaded by hand.
- **Plug-ins:** Audiobooks 1.0, new, needs MacAmp 0.23. Listening Stats 1.2 can leave a folder out, such as your audiobooks.
- **Plug-in Developer Kit:** `window.rows`: a second line, pictures, bars to drag and buttons in a window's lines; `player.speed` and `enqueue.files`.
- **Fixes:** a double-click on the song title opens File info for the song that plays, not the one highlighted in the playlist; WavPack and TTA files play with the FFmpeg plug-in, and Disk Writer writes plug-in formats; Stop with fadeout fades; HLS stations and playlists from the web open as they should; saving tags keeps the ones the editor doesn't show; keys work on German and French keyboards.

## 0.22

- **VoiceOver:** the player, equalizer, playlist, window frames and Preferences have names, values and actions: buttons, sliders, playlist rows, the clock and menus. New: if something reads badly, please open an issue.
- **Playlist:** ⌃+ and ⌃− change the font size, the one in Preferences ▸ Options ▸ Display (#40). Sorting, cropping and removing duplicates keep the current track and the selection.
- **Less work for the Mac:** nothing is drawn while the visualizer has nothing to move or a video is paused, and playing takes about a quarter less CPU than in 0.21.2.
- **Tags:** saving MP3 tags keeps what the editor doesn't show: other pictures, loudness and unknown fields.
- **Plug-in windows:** a minimize key in the Enhancer, Signal Processing Studio, Sleep Timer, Radio Recorder and Listening Stats windows; a window that would open right over another opens beside it. Preferences ▸ DSP/Effect says when a plug-in needs a newer MacAmp.
- **Plug-ins:** Enhancer 0.17 Remake 1.0 by Juanra Núñez, new, brings back the sound and window of Adrian Iosif's Enhancer 0.17 for Winamp (2001), with its 36 presets (#39, thanks @juanra). Enhancer 1.2, Signal Processing Studio 1.1, Sleep Timer 1.4, Radio Recorder 1.3 and Listening Stats 1.1 have the minimize key and need MacAmp 0.22; Remote 1.3 keeps the skin's colours after its page reconnects; Art Info, Auto-Tag, Lyrics and Share Track have small fixes.
- **Plug-in Developer Kit:** `window.skin.parts`: a `minimize` key and a slider's `thumbs`, a picture for each value, in `skin.json`; `settings.batch`: a whole preset in one `settings` command.
- **Fixes:** damaged or cut files, tags, settings, playlists and AVS presets no longer crash MacAmp or lose what was good in them; radio and server streams carry on after more kinds of interruption; the offline switch covers every request; Jump to file finds the right song after the playlist changed; long and Cyrillic names in EQ presets are kept.

## 0.21.2

- **Media Library:** Play, Enqueue and the other buttons under a list take the songs in the order you sorted them, in Internet Radio and on a CD too, and Length sorts songs over an hour after shorter ones (#37).
- **Playlist:** removing thousands of songs from a long playlist no longer freezes MacAmp (#38).

## 0.21.1

- **AirPlay:** a receiver ticked in the list connects every time the list is opened, not only the first (#35).
- **Windows:** when a window manager such as Rectangle moves the main window, the windows docked to it go along, and the group stops at the screen's edge as one (#33, thanks @ddegner).

## 0.21

- **AirPlay:** MacAmp plays to an AirPlay speaker or TV on its own, and the rest of the Mac's sound stays on the Mac: Audio Output ▸ AirPlay... in the main menu. A TV shows the song, its position and cover, and its remote controls MacAmp; the volume slider is the receiver's own volume. New, and tried on a TV so far ([guide](guide/airplay.md)).
- **Media Library:** Preferences ▸ Library lists your music folders, to add, remove or rescan, and MacAmp watches them while it runs: new files show up and deleted ones go, as with Winamp's watch folders (#32). Several Subsonic servers, each with its own name, Library section and playlists.
- **File info:** a song from a Subsonic or UPnP / DLNA server shows its album, year, genre and other tags, and the file's format, bitrate and size, as far as the server knows them.
- **Time display:** from 100 minutes on, the main window, windowshade mode and the playlist show all three digits of the minutes, in Winamp 2.95's places (#34).
- **Now Playing:** Control Center shows the song's cover, and its position follows a seek with the arrow keys.
- **Skins:** `<Base Skin HD>` shows the colon in the time in windowshade mode; window titles in the NeoX, Nucleo NLog and Float HD skins sit level with their title bars; no thin gaps at 150% between a skin's tiles and around the content of plug-in, Album Art and Library windows.
- **Plug-ins:** Track Notebook 1.0, new and off by default, notes the song that plays, with its radio station, finds it on Apple Music or YouTube and exports to CSV. Share Track 1.0, new and off by default, makes a picture of a song in your skin's colours to send or post, and a link that opens it on any music service. Art Info 1.0, new and off by default, tells who is playing: a photo, a short text from Wikipedia, genres and albums by year. Jellyfin 1.1 has Instant Mix, favorites and adding to a playlist on songs in the Library too (#31, thanks @ddegner).
- **Plug-in Developer Kit:** a `menu.items` item with `"library": true` also shows in the right-click menu on songs in the Library (#31); `window.picture` shows a picture in a plug-in's window, in place of its lines or above them; `share` opens the Mac's Share menu for a picture.
- **Fixes:** a song you pick just before the playing one ends is no longer skipped while it is still loading from a slow server.

## 0.20

- **Media Library:** drag songs from the Library into the playlist, from any section (files, radio, Subsonic, UPnP, CD or a plug-in's), to the place you drop them, with title and length. A plug-in's top folders show under its name in the tree, as Subsonic's playlists do, and the column header scrolls sideways with the rows when the bottom scrollbar moves.
- **File info:** a Subsonic, UPnP, radio or plug-in track shows what MacAmp knows about it (title, artist, length, cover), read-only, instead of made-up file details (#29, #30, thanks @juanra).
- **Plug-ins:** Jellyfin 1.0 by David Degner, new and off by default, puts your Jellyfin music and playlists in the Library tree, with playlist editing, favorites and Instant Mix from the playlist's menu (#26, thanks @ddegner). Plex 1.0 by Juanra Núñez, new and off by default, puts the music libraries, playlists and search of your Plex Media Server in the Library tree, and File info shows the server's tags and cover (#28, thanks @juanra). Finder Tags 1.0, new and off by default, puts Finder's colour tags and your own on playlist files from the playlist's right-click menu.
- **Plug-in Developer Kit:** `menu.items` adds a plug-in's items to the playlist's right-click menu and `playlist.selection` tells it what is selected; `track.info` lets a plug-in fill File info for its own tracks with tags, format, path and cover (#30).
- **Fixes:** a plug-in that crashed no longer gets its window back from output it sent just before.

## 0.19

- **Output:** Core Audio output ▸ Configure is laid out as Winamp 2.95's DirectSound output 2.2.6: Device, Fading (on start, first start, end of song, pause/stop and seek, each with its own length, and crossfade between tracks), Other with the removal of silence at the beginning and end of tracks, and Status.
- **Files:** Play from Finder replaces the playlist and plays, as in Winamp; a folder opens from the Dock icon and Open With too.
- **Mouse wheel:** an option in Preferences ▸ Display ▸ MacAmp makes the wheel follow the macOS scroll direction (#23, thanks @ZoeB); without it, the wheel goes Winamp's way in the Library and plug-in windows as well.
- **Plug-ins:** Auto-Tag 1.0, new and off by default, fixes the playlist files' artist, title, album, year and track number from MusicBrainz, and shows what it found before anything is written. Signal Processing Studio 1.0, new, brings back Winamp's SPS: vocal remover, echo, stereo width, tremolo, overdrive, lo-fi and stutter presets, and Winamp's own `.sps` files, in a window that shows only the sliders and keys a preset uses. Listening Stats 1.0, new and off by default, counts what you play, on this Mac only, and shows your Top 10 songs, artists or stations of 3 days, a week or a month with a chart of listening time, covers and a key to play each again. Lyrics 1.1 reads at most 2 MB from LRCLIB. Sleep Timer 1.3 has a window as high as Radio Recorder's, so plug-in windows line up with the playlist when docked.
- **Plug-in Developer Kit:** `track.resolve` gives a plug-in's playlist entry its stream right before it plays, so it goes through the equalizer, visualizer and DSP (#17, thanks @tyten); `library.source` gives a plug-in its own section in the Media Library, its folders, playlists and search drawn as a media server's, so a music service or server (Plex, Jellyfin...) can come as a plug-in (#16); `tags.reread` reads a file's tags again after a plug-in writes them; a `button` setting puts a push button in Configure, with a warning first when it deletes something (`settings.button`); a skinned window can move, hide, turn off, fill and give tooltips to its controls in one line (`skin_set`), and have level bars, pictures and keys of the plug-in's own (`skin_click`).
- **Security:** answers from Subsonic, radio directories, Last.fm, UPnP media servers, MusicBrainz, HLS radio and the update check are read up to a size limit, so a broken or hostile server can't fill memory; saved passwords are not stored at all if macOS doesn't give this Mac's hardware ID, instead of under a key such Macs would share.
- **Fixes:** on macOS 14 FLAC and Ogg tags are read and Ogg plays through the FFmpeg plug-in; the playlist no longer stays blank after Clear All.

## 0.18

- **Playback:** gapless: the next file, or the next track of a CUE album, is queued ahead and follows without a pause, so live albums and DJ mixes play as one; with Crossfade at 0, the default.
- **Media Library:** playlists saved on your Subsonic server (Navidrome, Gonic, Airsonic) show under Subsonic in the Library tree, to play or enqueue from there. A folder on a NAS fills in while it is scanned, with a "Scanning... N files" line, and Rescan reads only new or changed files (#20). The Library can use the Playlist's font size, and its first row no longer hides under the column header (#22).
- **Windows:** only the main window shows in Mission Control, App Exposé and ⌘`, as Winamp had one taskbar button; MacAmp's windows have names in window switchers and for VoiceOver.
- **Plug-ins:** SHOUTcast Source 1.0, new and off by default, makes your own internet radio station, as Winamp's DSP did: what MacAmp plays goes as MP3 to a SHOUTcast or Icecast server, with the track titles. Discord Now Playing 1.0, new and off by default, shows "Listening to MacAmp" with the track on your Discord profile.
- **Plug-in Developer Kit:** buttons, text fields, checks and labels in bars above and below a plug-in's list window, drawn in the skin's GENEX colours as Winamp 2.9's `wa_dlg.h` did (`window.controls`, #18, thanks @tyten), and a `secret` setting for a plug-in's password, kept encrypted for this Mac and shown as dots in Configure.
- **Fixes:** Stop cancels a track still loading from the network; a file listed twice gets its length on the copy that plays; animated cursors keep every frame; no see-through line between skin tiles at 150%; playlist downloads stop at 1 MB, and a media server's reply is checked before it plays.

## 0.17

- **Plug-in windows:** Enhancer 1.1, Sleep Timer 1.2 and Radio Recorder 1.2 dim their title bar while another window is in front, as the player's do (Preferences ▸ Display ▸ Dim titlebars when inactive), stay sharp at Double Size, and share the MacAmp Graphite skin's title bar.
- **Security:** playlists, radio streams, media and Subsonic servers, radio lists, skins and AVS presets from elsewhere are checked more strictly, so a crafted one can neither write a file outside MacAmp's cache nor crash or freeze the player. A page in the Minibrowser hands music to the player only after you click or type. Remote 1.2 answers only to the Mac's addresses and local names, so a website can't reach it, and installing a plug-in says plainly that it runs with MacAmp's access. Thanks to @rmerck for the report.
- **Plug-in Developer Kit:** skinned windows can have an unlit title bar (`titleInactive`) and a `skin@4x.png` sheet.
- **Fixes:** the equalizer curve takes its colours from the skin (EQMAIN), as in Winamp.

## 0.16

- **Media Library:** UPnP / DLNA media servers on your network, such as a NAS, as a Library section, turned on in Preferences ▸ Library ▸ Media Servers (#13). Their tracks, and Subsonic's, play over the network in pieces with seeking, nothing copied to disk; covers show in Album Art, and a server that changed its address is found again.
- **Plug-ins:** DSP/Effect plug-ins, as in Winamp. Enhancer 1.0, new and off by default, makes the music fuller from a window of its own: Fidelity, Ambience, 3D Surround, Dynamic Boost, Hyperbass, Speakers or Headphones. Sleep Timer 1.1 and Radio Recorder 1.1 get compact windows too, opened from the main menu while the plug-in is on: the timer keys and the minutes left; the song being recorded, REC and SPLIT SONGS.
- **File types:** Preferences ▸ Setup lists the formats of installed plug-ins (FFmpeg, Modules, Chiptune) too, as Winamp listed every input plug-in's; removing a plug-in gives its files back to the program that had them.
- **Internet Radio:** Icecast stations follow your preferred languages too, by a language named in the station's name or genre, or the language its name is written in.
- **Plug-in Developer Kit:** DSP/Effect plug-ins (`audio.process`), skinned plug-in windows (`window.skin`) with text the plug-in fills (`skin_text`), and a FigCraft kit to draw them.
- **Size:** the app is a third smaller, 22 MB instead of 35: debugging symbols are no longer shipped.

## 0.15

- **Internet Radio:** stations from Radio Browser (with backup mirrors), SomaFM, the Icecast directory and your own M3U/PLS link, chosen in Preferences ▸ Library ▸ Internet Radio, with preferred languages. Search and the Bandwidth and Genre filters work instantly on the local copy, offline too; right-click a station to add it to Favorites.
- **Media Library:** the library and the station lists live in one SQLite database; `library.json` is imported once and left in place, so going back to 0.14 is safe. A save is all or nothing.
- **Plug-ins:** Radio Recorder, new and off by default, saves the station you listen to, a file for each song. FFmpeg 1.2 plays DSF and DFF (DSD). Remote 1.1 takes the skin's colours. A new version of an enabled plug-in stays enabled and restarts by itself.
- **Plug-in Developer Kit:** `skin.colors`, the skin's palette for plug-in pages.
- **Skins:** animated cursors play, and 24-bit cursors keep their transparent pixels.
- **Fixes:** a double-click on the song title opens File Info; the playlist track's right-click menu is back, with Edit playlist entry (⌃E); text fields no longer draw past their border; Preferences pages don't bounce; File Info opens without a white flash; a station's song title shows when the song starts, not up to 17 s before it, and no longer gives way to its server's reply (101.ru), and station names in Cyrillic and other alphabets read right; at 150% the playlist shows no see-through line.

## 0.14

- **Plug-ins:** three new General Purpose plug-ins, off by default. Remote: a page on your Wi-Fi, opened from a QR code, shows what MacAmp plays and controls it (transport, volume, balance, the equalizer and the whole playlist), and with Tailscale works away from home too. ReplayGain: every track at the same loudness, from ReplayGain tags or an EBU R128 measurement, by track or by album; files are never changed. Notifications: the new track, and a radio station's new song, in Notification Center.
- **Plug-in Developer Kit:** plug-ins can read the whole playlist, set the playing track's gain, change repeat, shuffle and the equalizer, and show a QR code in their settings.
- **Guide:** a page for each plug-in and for the visualizers, with screenshots, in `guide/`.
- **Fixes:** plug-in windows at 150% scale no longer leave stripes after scrolling; volume and balance follow one path, so keys, the mouse wheel, the sliders and plug-ins always agree; exports and installs never leave a half-written file; Track Info rereads the tags after saving and fits its window; ⌘ shortcuts work with a Cyrillic keyboard layout.

## 0.13

- **Updates:** a new version downloads in one click, is checked against its signature and installs on Restart now, or by itself when you quit MacAmp.
- **General Purpose plug-ins** can open their own skinned windows. Two new ones, off by default: Lyrics shows the playing track's lyrics from LRCLIB in a docked window, synced lines highlighted, a click on a line seeks to it; Sleep Timer stops, fades out or pauses after the chosen minutes or at the end of the current track.
- **Plug-in Developer Kit:** the plug-in contract, a validator, a template and the two plug-ins above as examples, in `plugins/`; the plug-ins themselves now live in one permanent `plugins` release.
- **Headphones:** taking AirPods out while MacAmp is paused no longer starts playback; the system Pause command only pauses, as in other players.
- **Visualizer:** keeps moving with the volume all the way down; in the AVS Editor, SuperScope's Colors list keeps its own entries instead of showing Color Map's.

## 0.12.2

- **Playback:** the next track starts when the previous one ends while the display is off, and the player no longer stops responding or crashes afterwards; if the audio output stays unavailable, MacAmp pauses and plays on once the Mac or the display wakes.

## 0.12.1

- **Playback:** keeps playing across display sleep, wake and audio output device changes, and recovers if Core Audio drops a segment callback while the screen is off.
- **Cache:** one shared limit (256 MB – 4 GB, 1 GB by default) and a Clear cache button in Preferences ▸ Setup for converted plug-in files and cached Subsonic tracks.
- **Preferences:** all Win32 dialogs keep their light palette in macOS Dark Mode; Options ▸ Display fits without scrolling (with `Song title font` offering only sizes that visibly fit the 12 px display); Bookmarks matches Winamp 2.95 with full-height list and bottom buttons; plug-in Configure window titles no longer truncate.
- **Playlist:** opens at startup whenever the `PL` button is lit even if the Equalizer is closed; `REM ▸ REM MISC ▸ Physically remove selected file(s)…` moves selected local files to the Trash.

## 0.12

- **Subsonic:** your own music server (Navidrome, Gonic, Airsonic) as a Media Library section: artists, albums and
  server search; tracks download as they play, so seeking, the equalizer and the visualizer work as with local files.
- **Plug-ins:** Album Art shows the playing track's cover in a docked window; the Last.fm Scrobbler sends what you
  play to your profile, with an offline queue; both are General Purpose plug-ins, off by default. The Module
  plug-in plays MOD/XM/S3M/IT tracker music, and plug-in formats show their length and tags as soon as they're added.
- **CD ripping and Disk Writer** to Ogg Vorbis and MP3, tags included, with the FFmpeg plug-in 1.1.
- **HD skins:** `.msz` skins drawn at four times the pixels, with `<Base Skin HD>` built in next to `<Base Skin>`.
- **Internet radio:** HLS stations play through the player with the equalizer and visualizer.
- **Title marquee** loops with `***` and scrolls while paused or stopped, as in Winamp 2.95.
- **Chiptune plug-in:** game console music (NSF, SPC, GBS, VGM and more); a soundtrack file lists each song as its
  own playlist entry, with its real length.
- **Plug-in pages as in Winamp 2.95:** full-height lists with Configure and About; settings open in their own window,
  and Preferences waits for it.
- **Mouse wheel** over the main window sets the volume in Winamp's steps (faster as you spin it); with the middle
  button held it seeks 5 seconds.

## 0.11

- **Visualizer Studio:** Space moves through its four groups: MacAmp's own visualizations (now with a scrolling
  Spectrogram and Waveform), MilkDrop, GOOM and AVS, with the same keys in each. One right-click menu laid out like
  AVS's picks the presets (MilkDrop's by folder, with Find Preset), and the Studio opens again where it was left.
- **MilkDrop presets:** projectM's 9,795 Cream of the Crop presets install as a plug-in (see the release assets).
- **Playlist:** Play, Pause, Stop, Next and Previous bring the playing track back into view, centered.
- **Shortcuts** as in Winamp 2.95: Page Up/Down, ⌃W, ⇧L Open Directory, ⌃L Open location with its history, ⌃⌥A.

## 0.10

- Advanced Visualization Studio 2.81d as a third visualization plug-in, native on Apple Silicon and
  Intel: the AVS window's menu and hotkeys, random preset switching with a dissolve, the Winamp AVS Editor, and 35
  presets. The Visualizer Studio window docks to the player windows like Winamp's AVS window.

## 0.9.3

- The About box banner is animated as in Winamp 2.95 (its lens warp recovered from winamp.exe) and
  rests sharp; the empty Video window shows the Nullsoft Video picture. Pictures keep their contents in scaled
  dialogs; the close cursor shows over the close button of the Library, Video, Minibrowser and Studio frames.

## 0.9.2

- Skins whose bitmaps are smaller than the standard keep their own look instead of borrowing the base
  skin's; time digits come from NUMS_EX.BMP when the skin has it; every skin bitmap is shown in one colour space.
  The visualizer no longer follows the volume, fills its background while playing, freezes on pause, and the
  oscilloscope is drawn as in Winamp. No see-through strokes in window frames at 150%; dialogs stay sharp at 150%
  and 200%; all windows repaint at once when the skin changes.

## 0.9.1

- Windows docked together stop together at the menu bar; the playlist no longer slides under the
  main window.

## 0.9

- **Interface scale:** Preferences ▸ Display ▸ Interface scale makes every window and dialog 100%, 150% or 200%;
  Double Size still works on top of it.
- **Big folders:** a dropped or added folder shows up in the playlist one directory at a time, the way Winamp
  did it, and track lengths fill in afterwards. A music share with thousands of files no longer looks frozen.
  Clearing the playlist stops a folder that is still loading.
- **Playlist:** smooth trackpad scrolling, and the list only redraws the part that changed.
- **Llama:** the first launch plays the Winamp intro, then leaves it in the playlist as an ordinary entry.
- **Big folders, continued:** rows on screen get their lengths first, wherever the list is scrolled.
- **Menu bar menu:** a long track title scrolls while the menu is open, as it does in the main window; the Dock
  menu cuts it to the same width.
- **Tag editor:** a long file path no longer stretches the window; a genre picked from the list replaces what
  was typed; the genre list button sits inside its field.
- **Dialogs:** a button that opens another dialog no longer stays pressed.
- **New versions:** MacAmp checks GitHub once a day at startup and offers to download a newer release
  (Preferences ▸ Setup; "Check now" asks at once). It opens the disk image and never replaces itself.
- **Fixed:** the playlist keeps its height after leaving shade mode; title bar buttons follow the window's
  focus; window title bars stay reachable when the windows don't fit the screen.
