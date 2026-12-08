# Radio Recorder (gen_record)

**Version 1.0** · General Purpose plug-in · needs MacAmp 0.14 · uses the network ·
[download](https://github.com/alexrel/macamp/releases/download/plugins/MacAmp-Radio-Recorder-1.0.zip) ·
[source](../../plugins/gen_record/)

Saves the internet radio station MacAmp plays to files, a file for each song, as Streamripper did for Winamp.

## Turning it on

Install the plug-in and turn it on in **Preferences ▸ Plug-ins ▸ General Purpose**. While it is on, every radio stream
MacAmp plays is recorded; local files and Subsonic tracks are not. To stop recording, turn the plug-in off.

## Settings

| Setting | What it does |
|---|---|
| Save to folder | Where the recordings go, in a folder per station. `~/Music/MacAmp Radio` by default |
| A file for each song | Starts a new file, named `Artist - Title`, whenever the station reports the next song. Off: one file per listening session, named after the station and the time |

## How it behaves

- It opens its own connection to the station and saves the stream as it comes (MP3, AAC, Ogg, Opus or FLAC), without
  converting it. The station counts it as a second listener.
- Songs split at the exact point where the station's stream marks a new title (stations without titles in the
  stream split when MacAmp shows one). A station that sends the title early or late moves the cut with it. The first
  song is caught midway: what plays before the station's first title goes into that song's file.
- The file type follows the audio itself, so a station that calls its MP3 stream AAC still gets `.mp3` files.
- A station that sends no song titles, or the same one all along, gets a new file every hour, named by the station
  and the time.
- Pause or Stop closes the file; Play starts a new one. A song that comes round again gets `(2)` after its name.
- When the station's server fails or drops the connection, the recorder reconnects a few times; the song goes on in
  a new file.
- HLS and other playlist-style stations can't be saved this way and are skipped (the reason is in the plug-in's log).
- Nothing is recorded while **Preferences ▸ Setup** says **No Internet connection available**.
