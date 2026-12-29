# MacAmp guide

How MacAmp's plug-ins and visualizers work and how to set them up. Each page says which version it describes; a page
changes together with its plug-in.

For writing your own plug-in, see the [Plug-in Developer Kit](../plugins/README.md).

<p align="center">
  <a href="plugins/remote.md"><img src="images/cover-07-plugin-remote.png" width="49%" alt="Remote: MacAmp on a phone"></a>
  <a href="plugins/lyrics.md"><img src="images/cover-08-plugin-lyrics.png" width="49%" alt="Lyrics docked to the player"></a>
  <a href="visualizers.md"><img src="images/cover-09-visualizer-studio.png" width="49%" alt="Visualizer Studio: MilkDrop, Goom, AVS and Fire Spectrum"></a>
  <a href="#plug-ins"><img src="images/cover-10-more-plugins.png" width="49%" alt="The Enhancer, Sleep Timer and Radio Recorder windows, and the list of optional plug-ins"></a>
</p>

## Installing a plug-in

1. Download its zip from the [plug-ins release](https://github.com/alexrel/macamp/releases/tag/plugins-0.23).
2. Unzip it and double-click the `.macampplugin` inside (or drop it on MacAmp). MacAmp asks before installing.
3. A plug-in with a switch (General Purpose) is off until you turn it on in
   **Preferences ▸ Plug-ins ▸ General Purpose**; a DSP/Effect plug-in is picked in **Preferences ▸ Plug-ins ▸ DSP/Effect**.
   **Configure** opens its settings.

Installed plug-ins live in `~/Library/Application Support/MacAmp/Plug-ins`. To remove one, quit MacAmp and delete it there.

## HD skins

HD skins (`.msz`) and the MacAmp HD Skins pack are downloaded from
[macamp-skins](https://github.com/alexrel/macamp-skins#download): open a `.msz` in MacAmp, or install the pack like a
plug-in.

## Plug-ins

| Plug-in | What it adds | Version | MacAmp |
|---|---|---|---|
| [FFmpeg](plugins/ffmpeg.md) | MKV, WebM, AVI, WMV, WMA, APE, WavPack, AC-3, DTS and more; Ogg Vorbis and MP3 for CD Ripping and Disk Writer | 1.2 | 0.12 |
| [Modules](plugins/modules.md) | Tracker music: MOD, XM, S3M, IT and more | libopenmpt 0.8.10 | 0.12 |
| [Chiptune](plugins/chiptune.md) | Game console music: NSF, SPC, GBS, VGM and more | Game_Music_Emu 0.6.5 | 0.12 |
| [Lyrics](plugins/lyrics.md) | The playing track's lyrics in a skinned window, synced lines | 1.2 | 0.13 |
| [Sleep Timer](plugins/sleep-timer.md) | Stops, fades out or pauses after a time or at the end of the track; its own small window | 1.4 | 0.22 |
| [Notifications](plugins/notifications.md) | A macOS notification when the track or radio song changes | 1.0 | 0.14 |
| [Discord Now Playing](plugins/discord.md) | "Listening to MacAmp" with the track on your Discord profile | 1.0 | 0.13 |
| [ReplayGain](plugins/replaygain.md) | Every track at the same loudness, from tags or a measurement | 1.1 | 0.14 |
| [Remote](plugins/remote.md) | See and control MacAmp from a phone on the same network | 1.3 | 0.15 |
| [Radio Recorder](plugins/radio-recorder.md) | Saves the radio station you listen to, a file for each song; its own recording window | 1.3 | 0.22 |
| [Enhancer](plugins/enhancer.md) | Fidelity, ambience, 3D surround, boost and bass in its own window (DSP/Effect) | 1.2 | 0.22 |
| [Enhancer 0.17 Remake](plugins/enhancer-017.md) | The sound and window of Winamp's Enhancer 0.17 (2001): ten sliders and its 36 presets, by Juanra Núñez (DSP/Effect) | 1.0 | 0.22 |
| [SHOUTcast Source](plugins/shoutcast-source.md) | Your own internet radio: what MacAmp plays, as MP3, to a SHOUTcast or Icecast server (DSP/Effect) | 1.0 | 0.18 |
| [Auto-Tag](plugins/auto-tag.md) | Fixes the playlist files' artist, title, album, year and track number from MusicBrainz | 1.1 | 0.19 |
| [Jellyfin](plugins/jellyfin.md) | Browse and play music, edit server playlists, change favorites and enqueue Instant Mix | 1.1 | 0.20 |
| [Plex](plugins/plex.md) | Browse, search and play the music and playlists of your Plex Media Server | 1.0 | 0.19 |
| [Finder Tags](plugins/finder-tags.md) | Finder's colour tags and your own on playlist files, from the playlist's right-click menu | 1.0 | 0.20 |
| [Track Notebook](plugins/track-notebook.md) | Notes what is playing, radio songs with their station, finds them on Apple Music or YouTube, exports to CSV | 1.0 | 0.20 |
| [Art Info](plugins/art-info.md) | Who is playing: a photo, a short text from Wikipedia, genres and albums by year | 1.1 | 0.21 |
| [Share Track](plugins/share-track.md) | A picture of a song in your skin's colours to send or post, and a link to it on any music service | 1.1 | 0.21 |
| [Audiobooks](plugins/audiobooks.md) | Books from a folder: each opens where you left it, at its own speed, with chapters, bookmarks, history and reading time | 1.0 | 0.23 |
| [Listening Stats](plugins/listening-stats.md) | Your Top 10 songs, artists and stations of 3 days, a week or a month, a chart of listening time, covers and play keys; kept on this Mac | 1.2 | 0.22 |
| [Signal Processing Studio](plugins/signal-processing-studio.md) | Winamp's sound-changing presets: vocal remover, echo, stereo width and more, and Winamp's `.sps` files (DSP/Effect) | 1.1 | 0.22 |
| [AVS presets](plugins/avs-presets.md) | The 112 AVS presets Winamp 2.95 installed | pack | 0.10 |
| [MilkDrop presets](plugins/milkdrop-presets.md) | projectM's Cream of the Crop, 9,795 presets | pack | 0.11 |

Built into MacAmp, no download:

| Plug-in | What it adds |
|---|---|
| [Album Art](plugins/album-art.md) | The playing track's cover in a docked window |
| [Last.fm Scrobbler](plugins/lastfm.md) | Sends what you play to your Last.fm profile |
| [AirPlay](airplay.md) | Plays MacAmp to an AirPlay speaker or TV, with the song and cover on its screen; from MacAmp 0.21 |
| [Visualizer Studio](visualizers.md) | MacAmp's own visualizations, MilkDrop, What A Goom! and AVS in one window |
