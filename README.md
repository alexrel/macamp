# MacAmp

[![Release](https://img.shields.io/github/v/release/alexrel/macamp?label=release&color=2a8a2a)](https://github.com/alexrel/macamp/releases/latest)
[![Downloads](https://img.shields.io/github/downloads/alexrel/macamp/total?color=2a8a2a)](https://github.com/alexrel/macamp/releases)
![macOS 14+](https://img.shields.io/badge/macOS-14%2B-555?logo=apple)
![Apple Silicon and Intel](https://img.shields.io/badge/Apple%20Silicon%20%26%20Intel-universal-555)
![Swift 5](https://img.shields.io/badge/Swift-5-F05138?logo=swift&logoColor=white)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue)](LICENSE)

> Winamp 2.95 for the Mac: the classic skinned player, pixel for pixel, in Swift with AppKit and SwiftUI.

MacAmp is the simple, familiar Winamp on macOS. It starts fast, plays your music and stays out of the way:
the same windows, skins, menus, Preferences, dialogs and hotkeys as Winamp 2.95, and almost no CPU while idle
(paused ≈ 0.01%, playing with the visualizer ≈ 2–3% on an M1). Modern things live under the hood.

**Download:** [latest release](https://github.com/alexrel/macamp/releases/latest) (DMG, Apple Silicon and Intel,
macOS 14 Sonoma or later).

<p align="center"><img src=".github/readme/skins.webp" width="820" alt="MacAmp main window, equalizer and playlist docked together, fanned out in different classic skins"></p>

### Not just the skin

Skins are the easy part. MacAmp follows Winamp 2.95 inside too: Preferences with its category tree, the File info box
with ID3v1 and ID3v2 side by side, the Media Library and the About box with the llama.

<p align="center"><img src=".github/readme/inside.webp" width="820" alt="Preferences ▸ Plug-ins ▸ Input, the MPEG file info box with ID3v1 and ID3v2 side by side, the Media Library with Subsonic, and About MacAmp with the Winamp llama"></p>

## Features

- **Main window, Equalizer and Playlist Editor** with magnetic docking, shade modes and Double Size (2x);
  interface scale of 100%, 150% or 200% for large and high-resolution displays.
- **Classic skins:** any Winamp 2.x `.wsz` or skin folder, read on the fly; the base 2.91 skin is built in.
  Thousands of them are in the [Winamp Skin Museum](https://skins.webamp.org).
  Cyrillic titles in the skin's own font colors.
- **Playback:** MP3, AAC/M4A, FLAC, WAV/AIFF, Ogg Vorbis/Opus, MP2, AU, MIDI; crossfade and fades,
  follows the system output device or plays to its own, [AirPlay](guide/airplay.md) speakers and TVs included.
- **10-band equalizer** with preamp, presets and auto-load by genre; DSP effects (pitch/tempo, reverb).
- **Playlists:** M3U/M3U8, PLS, XSPF and CUE sheets, authentic shuffle/repeat, sort, Jump to File/Time, bookmarks.
- **Internet radio:** SHOUTcast and Icecast streams with live titles.
- **Audio CD:** play and rip to FLAC, ALAC, AAC, WAV or AIFF (Ogg Vorbis and MP3 with the FFmpeg plug-in),
  with M3U/PLS playlists of the rip.
- **Media Library** with local media, playlists, Internet Radio, your Subsonic servers (Navidrome, Gonic, Airsonic) and UPnP / DLNA media servers such as a NAS; **Minibrowser** and **Video** window.
- **Visualizer:** spectrum and oscilloscope in the main window, full-screen Visualizer Studio, MilkDrop through projectM, What A Goom! 1.99.4, and Advanced Visualization Studio 2.81d with its editor.
- **Track Info** with ID3 tag editing, Winamp-style Preferences, About, context menus and the 2.95 hotkeys
  (on any keyboard layout), global hotkeys and media keys.
- **Plug-ins:** the optional FFmpeg plug-in plays MKV/WebM/AVI/WMV and WMA/APE/WavPack, the Module plug-in
  MOD/XM/S3M/IT tracker music (downloads in the [plug-ins release](https://github.com/alexrel/macamp/releases/tag/plugins-0.21));
  Album Art (Plug-ins ▸ General Purpose, off by default) shows the track's cover in a docked window;
  the Last.fm Scrobbler (same page, off by default) sends what you play to your Last.fm profile;
  Lyrics, Sleep Timer, Radio Recorder, Discord Now Playing, Auto-Tag (tags from MusicBrainz), Listening Stats, Finder Tags, Track Notebook, Share Track, Art Info,
  Jellyfin and Plex (your music server in the Library), the Enhancer and Signal Processing Studio DSPs and SHOUTcast Source
  (your own internet radio) are in the plug-ins release too.
  How each plug-in works and is set up: [the guide](guide/README.md).

### Skins

HD skins, where to find classic ones and how to make your own: [macamp-skins](https://github.com/alexrel/macamp-skins).

<p align="center"><img src=".github/readme/hd-skins.webp" width="820" alt="The same main window and equalizer at 200% in Base Skin and Base Skin HD, split down the middle"></p>

### Plug-in windows

Like DFX and Streamripper in Winamp's day, plug-ins can bring a window of their own, drawn in HD and docked to the
player: Enhancer's sliders, Signal Processing Studio's presets, Sleep Timer's countdown and Radio Recorder's REC button
work while the music plays.

<p align="center"><img src=".github/readme/plugin-windows.webp" width="820" alt="The player with the Enhancer, Signal Processing Studio, Sleep Timer and Radio Recorder windows docked to its right"></p>

## What's new

### 0.21.2

- **Media Library:** Play, Enqueue and the other buttons under a list take the songs in the order you sorted them, in Internet Radio and on a CD too, and Length sorts songs over an hour after shorter ones (#37).
- **Playlist:** removing thousands of songs from a long playlist no longer freezes MacAmp (#38).

### 0.21.1

- **AirPlay:** a receiver ticked in the list connects every time the list is opened, not only the first (#35).
- **Windows:** when a window manager such as Rectangle moves the main window, the windows docked to it go along, and the group stops at the screen's edge as one (#33, thanks @ddegner).

### 0.21

- **AirPlay:** MacAmp plays to an AirPlay speaker or TV on its own, and the rest of the Mac's sound stays on the Mac: Audio Output ▸ AirPlay... in the main menu. A TV shows the song, its position and cover, and its remote controls MacAmp; the volume slider is the receiver's own volume. New, and tried on a TV so far ([guide](guide/airplay.md)).
- **Media Library:** Preferences ▸ Library lists your music folders, to add, remove or rescan, and MacAmp watches them while it runs: new files show up and deleted ones go, as with Winamp's watch folders (#32). Several Subsonic servers, each with its own name, Library section and playlists.
- **File info:** a song from a Subsonic or UPnP / DLNA server shows its album, year, genre and other tags, and the file's format, bitrate and size, as far as the server knows them.
- **Time display:** from 100 minutes on, the main window, windowshade mode and the playlist show all three digits of the minutes, in Winamp 2.95's places (#34).
- **Now Playing:** Control Center shows the song's cover, and its position follows a seek with the arrow keys.
- **Skins:** `<Base Skin HD>` shows the colon in the time in windowshade mode; window titles in the NeoX, Nucleo NLog and Float HD skins sit level with their title bars; no thin gaps at 150% between a skin's tiles and around the content of plug-in, Album Art and Library windows.
- **Plug-ins:** Track Notebook 1.0, new and off by default, notes the song that plays, with its radio station, finds it on Apple Music or YouTube and exports to CSV. Share Track 1.0, new and off by default, makes a picture of a song in your skin's colours to send or post, and a link that opens it on any music service. Art Info 1.0, new and off by default, tells who is playing: a photo, a short text from Wikipedia, genres and albums by year. Jellyfin 1.1 has Instant Mix, favorites and adding to a playlist on songs in the Library too (#31, thanks @ddegner).
- **Plug-in Developer Kit:** a `menu.items` item with `"library": true` also shows in the right-click menu on songs in the Library (#31); `window.picture` shows a picture in a plug-in's window, in place of its lines or above them; `share` opens the Mac's Share menu for a picture.
- **Fixes:** a song you pick just before the playing one ends is no longer skipped while it is still loading from a slow server.

Earlier versions: [CHANGELOG.md](CHANGELOG.md).

## Roadmap

Planned, in no fixed order:

- A pack of HD remasters of classic skins.

Not planned: Winamp 3/5 "Modern" skins and a Linux or Windows version.

## Installation

MacAmp is not signed with an Apple Developer ID, so macOS can't verify it on first launch.

1. Open the DMG and drag **MacAmp** to **Applications**. Don't run it from Downloads: macOS starts
   downloaded apps from a read-only location, and the document icon chooser (Preferences ▸ Setup ▸
   File types) can't change icons from there.
2. Launch MacAmp. When macOS says it can't verify the developer, open **System Settings ▸ Privacy &
   Security** and click **Open Anyway**.

   Or remove the quarantine flag in Terminal:

   ```bash
   xattr -dr com.apple.quarantine /Applications/MacAmp.app
   ```

Or with Homebrew, from a small tap of its own (the first launch still needs Open Anyway):

```bash
brew trust --cask alexrel/tap/macamp
brew install --cask alexrel/tap/macamp
```

Why the document icon chooser works: Finder takes document icons from the app bundle, so MacAmp swaps
the icon inside `MacAmp.app` and re-signs itself with a local (ad-hoc) signature. That is only possible
because the app isn't signed with a Developer ID, which a local re-sign would replace.

## Visualization

MacAmp ships with GOOM and its effects, the projectM engine for MilkDrop, and Advanced Visualization Studio
(Nullsoft's AVS 2.81d source, BSD, through the libavs fork) with 35 presets from the same release. The app bundle
includes the libraries' licenses; GOOM and projectM also ship their matching source archives. Keys and settings of every
visualizer: [guide/visualizers.md](guide/visualizers.md).

Download MilkDrop presets separately. In **Preferences ▸ Plug-ins ▸ Visualization**, choose
**Open presets folder** and extract the pack there. The folder is
`~/Library/Application Support/MacAmp/Milkdrop`. Use [Cream of the Crop](https://github.com/projectM-visualizer/presets-cream-of-the-crop)
or the [original MilkDrop pack](https://github.com/projectM-visualizer/presets-milkdrop-original)
with its [texture pack](https://github.com/projectM-visualizer/presets-milkdrop-texture-pack).

Press **Tab** to switch Studio modes. In MilkDrop and GOOM, **L** opens the list, and the highlighted
preset or effect applies immediately. Close the list with **L**, **Return** or **Esc**.

AVS works as in Winamp 2.95: right-click its window for presets and the AVS Editor (also **Configure plug-in**,
⌥K). **Space** picks a random preset, **U** / **Y** step through them, **R** toggles random switching, and
F1–F12 or 0–9 load a hotkey preset (⌃ saves it). Its presets live in `~/Library/Application Support/MacAmp/AVS`;
**Import presets...** copies `.avs` files or a whole Winamp `Plugins\avs` folder there.

## Building

Requires Xcode 16 and CMake 3.21 or later. The first build downloads and builds the pinned projectM release for MilkDrop.

```bash
./build.sh            # Debug build
./build.sh run        # build and run the player
./build.sh dmg        # Release build (Apple Silicon + Intel) packed into build/MacAmp-<version>.dmg
./build.sh test       # run the test suite
scripts/build_ffmpeg_plugin.sh   # the optional FFmpeg plug-in
```

## Credits

Winamp is a trademark of its owners; MacAmp is an independent fan project and is not affiliated with them.
Skin and behavior details were checked against [Webamp](https://github.com/captbaritone/webamp).

## License

MIT
