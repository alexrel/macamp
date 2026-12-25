# Art Info (gen_artinfo)

**Version 1.1** · General Purpose plug-in · needs MacAmp 0.21 · network: MusicBrainz, Wikidata, Wikipedia and Wikimedia Commons ·
[download](https://github.com/alexrel/macamp/releases/download/plugins-0.22/MacAmp-Art-Info-1.1.zip) ·
[source](../../plugins/gen_artinfo/)

Tells who is playing: a photo, where the artist is from, their genres, the start of their Wikipedia article and their albums by
year. Winamp 2.95 had nothing like it, so it is an optional plug-in.

<p align="center"><img src="../images/art-info-window.png" width="275" alt="Art Info window in the base HD skin: Wikipedia and MusicBrainz buttons on top, a picture of a stage, then a made-up band's place and years, genres and the start of the text about it"></p>

## Turning it on

Install the plug-in and turn it on in **Preferences ▸ Plug-ins ▸ General Purpose**, then open **Art Info** from the main
menu, with the other plug-in windows. The window follows the song that plays, radio songs too.

## The window

- On top: the artist's photo from Wikimedia Commons, when there is one. It scrolls away with the text; who took it and
  its licence stand at the end.
- Under it: the artist, what sets them apart from others of the same name, their place and years, and genres.
- The text is from Wikipedia: in English, else in one of your Mac's languages.
- **Albums** are studio albums and soundtracks, the oldest first. `[3 in the playlist]` marks those you have in the
  playlist.
- **Wikipedia** and **MusicBrainz** open the artist's page in your browser.

The artist is looked up by the song, so one of several bands called Air is the right one. A song without an artist in its
tags or its radio title can't be looked up.

## What goes over the network

The artist, title and album of the song that plays go to MusicBrainz; Wikidata, Wikipedia and Wikimedia Commons are asked about the
artist found. The first lookup of an artist takes about 15 seconds: these services want a pause between questions. Nothing is asked while the window is closed, or with **internet off** in Preferences. Answers and photos are kept for 30
days in the plug-in's cache folder.

The text comes from Wikipedia under [CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/), each photo under the licence
named with it.

## Settings

None.
