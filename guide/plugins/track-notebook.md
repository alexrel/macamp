# Track Notebook (gen_notebook)

**Version 1.0** · General Purpose plug-in · needs MacAmp 0.20 · no network of its own ·
[download](https://github.com/alexrel/macamp/releases/download/plugins-0.21/MacAmp-Track-Notebook-1.0.zip) ·
[source](../../plugins/gen_notebook/)

Remembers what is playing, so a song you heard on the radio isn't lost when the station moves on. Each note keeps the
time, the song and, for radio, the station. Winamp 2.95 had nothing like it, so it is an optional plug-in.

<p align="center"><img src="../images/track-notebook-window.png" width="275" alt="Track Notebook window in the classic skin: Note, Enqueue, Find, Copy and Remove on top, six notes with date and time, a radio song with its station in brackets selected, 6 notes at the bottom"></p>

## Turning it on

Install the plug-in and turn it on in **Preferences ▸ Plug-ins ▸ General Purpose**. **Track Notebook** appears in the
**Window** menu, and the playlist's item menu (right-click an entry) gets **Add to Track Notebook** at the bottom.

## Taking notes

- Press **Note** in the window to note what is playing now. For a radio station that's the song it announces, with
  the station's name after it.
- Right-click entries in the playlist and choose **Add to Track Notebook** to note them. With MacAmp 0.21 the same item
  is on songs in the Library.

The newest note is on top, with the date and time: `2026-12-20 14:03  Artist - Title  (Station)`.

## Using a note

Click a note, then:

- **Enqueue** adds its file or radio station to the end of the playlist. Songs from a media server go back from where
  you found them: the button says so.
- **Find** searches for the song on Apple Music in your browser (or on YouTube, see Settings).
- **Copy** puts "Artist - Title" on the clipboard.
- **Remove** deletes the note.

The notes stay on this Mac, in
`~/Library/Application Support/MacAmp/Plugins/com.macamp.plugin.notebook/notes.json`; up to 2,000 are kept, the oldest
go first. **Clear cache** doesn't touch them.

## Settings

In **Configure**:

<img src="../images/track-notebook-configure.png" width="400" alt="Track Notebook Configuration: Enable, Find songs on Apple Music, Export to folder ~/Music, an Export notes (CSV) button">

| Setting | What it does |
|---|---|
| Find songs on | Where **Find** searches: Apple Music or YouTube |
| Export to folder | Where the exported file goes, `~/Music` at first |
| Export notes (CSV) | Writes all notes to a new file with today's date, for Numbers or Excel, and shows it in Finder |
