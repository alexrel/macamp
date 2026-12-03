# FFmpeg (in_ffmpeg)

**Version 1.1** (FFmpeg 9.0.2 with LAME and libvorbis, LGPL) · input and converter plug-in · needs MacAmp 0.12 ·
[download](https://github.com/alexrel/macamp/releases/download/plugins/MacAmp-FFmpeg-9.0.2.zip) ·
build: `scripts/build_ffmpeg_plugin.sh`

Formats macOS can't play by itself.

- **Video:** MKV, WebM, AVI, WMV, FLV, MPEG, TS, 3GP
- **Audio:** WMA, APE, WavPack, TTA, AC-3, DTS, MKA, AMR
- **CD Ripping and Disk Writer** gain Ogg Vorbis and MP3, tags included.

## How it works

MacAmp converts such a file once into MP4 or FLAC and then plays it like any other: equalizer, visualizer, seeking.
The converted copy is kept in the cache (its size and **Clear cache** are in **Preferences ▸ Setup**), so the second
play starts at once. The plug-in is a separate program, so a broken file can't take the player down.

## Install

Unzip and open `MacAmp FFmpeg.macampplugin`. No switch: the formats work right away. Have 1.0? Install 1.1 over it
for Ogg Vorbis and MP3.
