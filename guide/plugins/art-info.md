# Art Info (gen_artinfo)

**Version 1.0** · General Purpose plug-in · needs MacAmp 0.20 · network: MusicBrainz, Wikidata and Wikipedia ·
[download](https://github.com/alexrel/macamp/releases/download/plugins-0.21/MacAmp-Art-Info-1.0.zip) ·
[source](../../plugins/gen_artinfo/)

Tells who is playing: where the artist is from, their genres, the start of their Wikipedia article and their albums by
year. Winamp 2.95 had nothing like it, so it is an optional plug-in.

<p align="center"><img src="../images/art-info-window.png" width="275" alt="Art Info window in the classic skin: Wikipedia and MusicBrainz buttons on top, a made-up band's place and years, genres, a short text about it and four albums by year, one marked 3 in the playlist"></p>

## Turning it on

Install the plug-in and turn it on in **Preferences ▸ Plug-ins ▸ General Purpose**, then open **Art Info** from the main
menu, with the other plug-in windows. The window follows the song that plays, radio songs too.

## The window

- On top: the artist, what sets them apart from others of the same name, their place and years, and genres.
- The text is from Wikipedia: in English, else in one of your Mac's languages.
- **Albums** are studio albums and soundtracks, the oldest first. `[3 in the playlist]` marks those you have in the
  playlist.
- **Wikipedia** and **MusicBrainz** open the artist's page in your browser.

The artist is looked up by the song, so one of several bands called Air is the right one. A song without an artist in its
tags or its radio title can't be looked up.

## What goes over the network

The artist, title and album of the song that plays go to MusicBrainz; Wikidata and Wikipedia are asked about the artist
found. Nothing is asked while the window is closed, or with **internet off** in Preferences. Answers are kept for 30
days in the plug-in's cache folder.

The text comes from Wikipedia under [CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/).

## Settings

None.
