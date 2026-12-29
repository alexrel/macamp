# MacAmp Plug-in Developer Kit

MacAmp plug-ins are standalone macOS `.macampplugin` bundles. MacAmp never loads third-party code into its own process:
executable plug-ins run as child processes and communicate over UTF-8 JSON Lines on stdin/stdout (or via CLI arguments
for audio/video converters).

Everything you need to design, build, test, and package a plug-in lives in this folder — you do not need MacAmp's source
code or a running MacAmp instance to develop and verify a plug-in.

## What plug-ins can do

| Kind | Purpose | Executable? |
|---|---|---|
| `general` | React to playback/track/volume/settings events, send player commands, show notifications, set each track's level, declare skinned windows | Yes (JSON Lines child process) |
| `converter` | Decode extra audio/video formats or provide `ffmpeg`/`ffprobe` encoders for CD Ripping & Disk Writer | Yes (per-file CLI tool) |
| `avs-presets` | Install `.avs` visualizer preset packs | No |
| `milkdrop-presets` | Install `.milk` visualizer preset packs | No |
| `skins` | Install `.wsz` / `.msz` skin packs | No |

## Contents

- [SDK.md](SDK.md) — complete, self-contained specification (manifest, lifecycle, transport, all events/commands, errors,
  capabilities, limits, debugging, `converter` contract, and `plugin-check` script format)
- [contract.json](contract.json) — machine-readable contract (capabilities, manifest keys, events, commands, fields,
  types, ranges, limits, error codes)
- [tools/plugin-check](tools/plugin-check) — standalone validator ("MacAmp in a box", Python 3 standard library only)
- [tools/figcraft_skin.py](tools/figcraft_skin.py) — the drawing kit MacAmp's own plug-in window skins share (FigCraft vectors to `skin.png` / `skin@2x.png` / `skin@4x.png` / `skin.json`); optional, any PNG editor works
- [template/](template/) — ready-to-build Swift starter plug-in (`my_plugin.swift`, `build.sh`, `AGENTS.md`)
- [gen_sleep/](gen_sleep/) — complete small example (Sleep Timer: settings, a minute-by-minute countdown, transport commands, a skinned window with `skin_text`)
- [gen_jellyfin/](gen_jellyfin/) — Jellyfin music and playlists in the Library tree (`library.source`), selected song actions in the Playlist Editor and its Library section (`menu.items`), playback through `track.resolve` and a playlist editor. See the [guide](../guide/plugins/jellyfin.md).
- [gen_plex/](gen_plex/) — Plex music libraries, playlists and search in the Library tree (`library.source`), sign-in in the browser from a `button` setting, and playback through `track.resolve` with a small relay that keeps the token out of the stream address. See the [guide](../guide/plugins/plex.md).
- [gen_library_example/](gen_library_example/) — a plug-in's own section in the Library (`library.source`): folders, paging and search over a fixed catalog, its tracks played through `track.resolve` with covers; start here for a music server (Plex, Jellyfin...)
- [gen_notify/](gen_notify/) — smallest complete example (Notifications: `notify` on track and radio song changes)
- [gen_discord/](gen_discord/) — Discord Now Playing: the playing track as Discord Rich Presence over Discord's local socket (`track`, `state`, `seek`, `offline`, a self-test and a fake Discord in `build.sh`)
- [gen_record/](gen_record/) — Radio Recorder: saves the playing radio stream to a file per song (own `URLSession` connection, splits on `track` title changes, `text` and `checkbox` settings, a skinned window with REC and a live `skin_text` display)
- [gen_remote/](gen_remote/) — Remote: a web page on the local network to see and control MacAmp from a phone (HTTP server, Server-Sent Events, access code, optional Tailscale access, `player.options`, `player.eq`, `playlist.read`, links and QR codes in Configure)
- [gen_replaygain/](gen_replaygain/) — ReplayGain: answers `prepare` with each file's level from its tags or an EBU R128 measurement, album gain for untagged albums (`track.gain`, `playlist.read`, `hello.cache`, background work)
- [dsp_enhancer/](dsp_enhancer/) — Enhancer: a DSP/Effect plug-in (`dsp`, `audio.process`) that changes the sound MacAmp plays through a shared ring, with its own skinned window (`window.skin`, drawn in FigCraft)
- [dsp_enhancer017/](dsp_enhancer017/) — Enhancer 0.17 Remake: the sound of Enhancer 0.17 for Winamp (Adrian Iosif, 2001) reverse-engineered and rewritten in Swift, null-tested against it, with a Presets list, Help and About windows (Harmonic Bass, Drum Bass, Dry Signal, Harmonic Treble, Ambience, Volume with auto gain, Boost), through the same shared ring
- [dsp_sc/](dsp_sc/) — SHOUTcast Source: reads the `audio.process` ring without changing the sound, encodes MP3 with LAME (static, LGPL) and streams to SHOUTcast 1 / Icecast 2 with titles (`settings.secret` password, `settings.qr` status, fake servers in `build.sh`)
- [dsp_sps/](dsp_sps/) — Signal Processing Studio: a DSP/Effect plug-in that runs scripted presets (EEL2, linked in statically) over the `audio.process` ring, reads Winamp's `.sps` files, a skinned window whose labels come from the preset (`skin_text`), only the sliders a preset uses, centred, and its unused trigger keys turned off (`skin_set`), momentary keys (checkboxes the plug-in sets back) and a lines window listing the presets (`window.lines`, `window.controls`)
- [gen_autotag/](gen_autotag/) — Auto-Tag: fixes the playlist files' tags from MusicBrainz after the user checks what was found (`playlist.read`, `window.controls`, `tags.reread`, writes ID3v2, FLAC and M4A tags, a self-test)
- [gen_finder_tags/](gen_finder_tags/) — Finder Tags: an item in the playlist's right-click menu (`menu.items`) opens a lines window that follows the selection (`playlist.selection`) and watches the files (kqueue) of Finder's colour tags and the selected files' own (`window.controls`); a click puts a tag on every selected file or takes it off, written as Finder writes them; a self-test
- [gen_notebook/](gen_notebook/) — Track Notebook: notes what plays from `track` events (a stream's station is its first title, its songs come later with the same url) or from its item in the playlist's and the Library's menus (`menu.items` with `library`: on Library songs too), a lines window with buttons (`window.controls`), notes kept as JSON in Application Support (Clear cache would wipe `hello.cache`), a search in the browser, a CSV export (`settings.button`); a self-test
- [gen_share/](gen_share/) — Share Track: a window in the player's skin with a PNG card of the song that plays or was clicked in the playlist (`playlist.selection`, shown by `window.picture`), in the skin's playlist colours (`skin.colors`) with the file's cover; buttons (`window.controls`) copy it, save it, copy a song link or open the Mac's Share menu (`share`); an item in the playlist's and the Library's menus (`menu.items` with `library`) opens it; a self-test draws cards with and without a cover
- [gen_artinfo/](gen_artinfo/) — Art Info: the current artist from MusicBrainz (one request a second, 503 and 429 retried), Wikidata and Wikipedia in a lines window (`window.lines`, `window.controls`), with the photo from Wikimedia Commons above the lines (`window.picture`), albums counted against the playlist (`playlist.read`), nothing asked while the window is closed, answers in `hello.cache`; a self-test on canned answers
- [gen_stats/](gen_stats/) — Listening Stats: counts plays into SQLite (`track`, `state`, a monotonic clock), a skinned window with a chart (`bar` columns, a set per period), the Top 10 with covers (`image`, JPEG thumbnails in the database) and play keys (`button`, `skin_click`, `enqueue` then `play` by `playlist.read`), all in one `skin_set` line of changes; a self-test on a database in memory
- [gen_audiobooks/](gen_audiobooks/) — Audiobooks: folders of files as books, read in the background (titles, lengths, covers), in a lines window of several pages (`window.rows`: two-line rows with covers, bars to drag, rows of buttons, a cover to click); chapters go to the playlist in order (`enqueue.files`), each book at its speed (`player.speed`), places, bookmarks, history and reading time in JSON; drawing paced under MacAmp's 20 lines a second; a self-test with a clock of its own
- [gen_lyrics/](gen_lyrics/) — complete example with a window (Lyrics: skinned window, style settings, `track.file`, network,
  cache, click-to-seek)

## Prerequisites

- macOS 14+ with Xcode Command Line Tools (`xcode-select --install`): `swiftc`, `lipo`, `codesign`, `strip`, `ditto`
- `python3` (for `tools/plugin-check`, uses only the standard library)

## Quick start (5 steps)

1. **Copy the template:**
   ```sh
   cp -R plugins/template my-plugin
   cd my-plugin
   ```
2. **Edit variables in `build.sh`:** set `BUNDLE_ID`, `BUNDLE_NAME`, `TOOL`, `TITLE`, `NETWORK`, and
   `MacAmpPluginSettings` (if needed).
3. **Write your plug-in logic** in `my_plugin.swift` (keep the `readLine()` loop, JSON output flushing, and `quit`
   handling).
4. **Build and verify without MacAmp:**
   ```sh
   MACAMP_PLUGIN_CHECK=/path/to/plugins/tools/plugin-check ./build.sh
   ```
   (If you keep your copy inside `plugins/`, `../tools/plugin-check` is found automatically.)
5. **Install in MacAmp:** double-click the generated `.macampplugin` (or unzip from `build/`), confirm installation,
   and enable it in **Preferences ▸ Plug-ins ▸ General Purpose ▸ Configure**.

## For AI agents

If you are an AI coding agent asked to build a MacAmp plug-in:

1. Read in this order:
   1. This `README.md`
   2. [SDK.md](SDK.md)
   3. [contract.json](contract.json)
   4. [template/AGENTS.md](template/AGENTS.md)
2. Pick only capabilities marked `"status": "stable"` in `contract.json` (never assume `"planned"` capabilities work).
3. Start from `template/` (or study `gen_sleep/`, `gen_notify/` and `gen_lyrics/` for idioms).
4. **"Done" means:**
   - `./build.sh` succeeds and produces a universal (`arm64` + `x86_64`), ad-hoc signed `.macampplugin` and `.zip`.
   - `tools/plugin-check` exits `0` with **zero `FAIL`** items on both the default session and any custom `--script`
     verification scenarios for your plug-in's features.
   - Idle CPU is near zero (no polling loops or unnecessary timers), stdout emits only valid JSON Lines, and `quit`
     exits cleanly in under 1 second.
