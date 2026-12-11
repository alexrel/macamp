# MacAmp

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
  Cyrillic titles in the skin's own font colors.
- **Playback:** MP3, AAC/M4A, FLAC, WAV/AIFF, Ogg Vorbis/Opus, MP2, AU, MIDI; crossfade and fades,
  follows the system output device.
- **10-band equalizer** with preamp, presets and auto-load by genre; DSP effects (pitch/tempo, reverb).
- **Playlists:** M3U/M3U8, PLS, XSPF and CUE sheets, authentic shuffle/repeat, sort, Jump to File/Time, bookmarks.
- **Internet radio:** SHOUTcast and Icecast streams with live titles.
- **Audio CD:** play and rip to FLAC, ALAC, AAC, WAV or AIFF (Ogg Vorbis and MP3 with the FFmpeg plug-in),
  with M3U/PLS playlists of the rip.
- **Media Library** with local media, playlists, Internet Radio, your Subsonic server (Navidrome, Gonic, Airsonic) and UPnP / DLNA media servers such as a NAS; **Minibrowser** and **Video** window.
- **Visualizer:** spectrum and oscilloscope in the main window, full-screen Visualizer Studio, MilkDrop through projectM, What A Goom! 1.99.4, and Advanced Visualization Studio 2.81d with its editor.
- **Track Info** with ID3 tag editing, Winamp-style Preferences, About, context menus and the 2.95 hotkeys
  (on any keyboard layout), global hotkeys and media keys.
- **Plug-ins:** the optional FFmpeg plug-in plays MKV/WebM/AVI/WMV and WMA/APE/WavPack, the Module plug-in
  MOD/XM/S3M/IT tracker music (downloads in the [plug-ins release](https://github.com/alexrel/macamp/releases/tag/plugins-0.16));
  Album Art (Plug-ins ▸ General Purpose, off by default) shows the track's cover in a docked window;
  the Last.fm Scrobbler (same page, off by default) sends what you play to your Last.fm profile;
  Lyrics, Sleep Timer, Radio Recorder and the Enhancer DSP are in the plug-ins release too.
  How each plug-in works and is set up: [the guide](guide/README.md).

### HD skins

`.msz` skins are drawn with four times the pixels of a classic skin, sharp at 200% and on Retina screens;
`<Base Skin HD>` is built in next to `<Base Skin>`. More HD skins, such as MacAmp Graphite, are in
[macamp-skins](https://github.com/alexrel/macamp-skins).

<p align="center"><img src=".github/readme/hd-skins.webp" width="820" alt="The same main window and equalizer at 200% in Base Skin and Base Skin HD, split down the middle"></p>

### Plug-in windows

Like DFX and Streamripper in Winamp's day, plug-ins can bring a window of their own, drawn in HD and docked to the
player: Enhancer's sliders, Sleep Timer's countdown and Radio Recorder's REC button work while the music plays.

<p align="center"><img src=".github/readme/plugin-windows.webp" width="820" alt="The player with the Enhancer, Sleep Timer and Radio Recorder windows docked to its right"></p>

## What's new

### 0.16

- **Media Library:** UPnP / DLNA media servers on your network, such as a NAS, as a Library section, turned on in Preferences ▸ Library ▸ Media Servers (#13). Their tracks, and Subsonic's, play over the network in pieces with seeking, nothing copied to disk; covers show in Album Art, and a server that changed its address is found again.
- **Plug-ins:** DSP/Effect plug-ins, as in Winamp. Enhancer 1.0, new and off by default, makes the music fuller from a window of its own: Fidelity, Ambience, 3D Surround, Dynamic Boost, Hyperbass, Speakers or Headphones. Sleep Timer 1.1 and Radio Recorder 1.1 get compact windows too, opened from the main menu while the plug-in is on: the timer keys and the minutes left; the song being recorded, REC and SPLIT SONGS.
- **File types:** Preferences ▸ Setup lists the formats of installed plug-ins (FFmpeg, Modules, Chiptune) too, as Winamp listed every input plug-in's; removing a plug-in gives its files back to the program that had them.
- **Internet Radio:** Icecast stations follow your preferred languages too, by a language named in the station's name or genre, or the language its name is written in.
- **Plug-in Developer Kit:** DSP/Effect plug-ins (`audio.process`), skinned plug-in windows (`window.skin`) with text the plug-in fills (`skin_text`), and a FigCraft kit to draw them.
- **Size:** the app is a third smaller, 22 MB instead of 35: debugging symbols are no longer shipped.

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
