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
  MOD/XM/S3M/IT tracker music (downloads in the [plug-ins release](https://github.com/alexrel/macamp/releases/tag/plugins-0.22));
  Album Art (Plug-ins ▸ General Purpose, off by default) shows the track's cover in a docked window;
  the Last.fm Scrobbler (same page, off by default) sends what you play to your Last.fm profile;
  Lyrics, Sleep Timer, Radio Recorder, Discord Now Playing, Auto-Tag (tags from MusicBrainz), Listening Stats, Finder Tags, Track Notebook, Share Track, Art Info,
  Jellyfin and Plex (your music server in the Library), the Enhancer, Enhancer 0.17 Remake and Signal Processing Studio DSPs and SHOUTcast Source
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

### 0.22

- **VoiceOver:** the player, equalizer, playlist, window frames and Preferences have names, values and actions: buttons, sliders, playlist rows, the clock and menus. New: if something reads badly, please open an issue.
- **Playlist:** Ctrl + and Ctrl − change the font size, the one in Preferences ▸ Options ▸ Display (#40). Sorting, cropping and removing duplicates keep the current track and the selection.
- **Less work for the Mac:** nothing is drawn while the visualizer has nothing to move or a video is paused, and playing takes about a quarter less CPU than in 0.21.2.
- **Tags:** saving MP3 tags keeps what the editor doesn't show: other pictures, loudness and unknown fields.
- **Plug-in windows:** a minimize key in the Enhancer, Signal Processing Studio, Sleep Timer, Radio Recorder and Listening Stats windows; a window that would open right over another opens beside it. Preferences ▸ DSP/Effect says when a plug-in needs a newer MacAmp.
- **Plug-ins:** Enhancer 0.17 Remake 1.0 by Juanra Núñez, new, brings back the sound and window of Adrian Iosif's Enhancer 0.17 for Winamp (2001), with its 36 presets (#39, thanks @juanra). Enhancer 1.2, Signal Processing Studio 1.1, Sleep Timer 1.4, Radio Recorder 1.3 and Listening Stats 1.1 have the minimize key and need MacAmp 0.22; Remote 1.3 keeps the skin's colours after its page reconnects; Art Info, Auto-Tag, Lyrics and Share Track have small fixes.
- **Plug-in Developer Kit:** `window.skin.parts`: a `minimize` key and a slider's `thumbs`, a picture for each value, in `skin.json`; `settings.batch`: a whole preset in one `settings` command.
- **Fixes:** damaged or cut files, tags, settings, playlists and AVS presets no longer crash MacAmp or lose what was good in them; radio and server streams carry on after more kinds of interruption; the offline switch covers every request; Jump to file finds the right song after the playlist changed; long and Cyrillic names in EQ presets are kept.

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
