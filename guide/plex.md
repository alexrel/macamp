# Plex

**Built into MacAmp** · Media Library section, shown once you sign in · uses the network

Plays the music on your [Plex Media Server](https://www.plex.tv) from the Media Library: its music libraries,
playlists and search. Tracks go through the equalizer, DSP and visualizers like any file.

<p align="center"><img src="images/plex-player.png" width="820" alt="The Playlist with a Plex album, next to the Media Library on Plex ▸ Music: artists, albums and tracks"></p>

## Signing in

<img src="images/plex-preferences.png" width="480" alt="Preferences ▸ Library ▸ Plex: Sign in, Sign out and the server's name">

1. **Preferences ▸ Options ▸ Library ▸ Plex ▸ Sign in...** opens plex.tv in your browser.
2. Sign in there and allow MacAmp. The page then shows `Signed in: <your server>`.

MacAmp never sees your password. The token Plex gives it is kept in the Keychain, not in the settings file or the
playlist. **Sign out** forgets it on this Mac; to revoke it, remove MacAmp from the authorized devices of your Plex account.

## Playing

Open the **Media Library** (⌥L, or the lightning bolt on the main window). Under **Plex**:

- **A music library** has artists and albums above the tracks. The search box asks the server when you press Return, and
  looks in artists, albums and titles. Double-click an artist, an album or a track to play it.
- **A playlist** shows its tracks. Double-click it to play it, or right-click for **Play** and **Enqueue**.

<p align="center"><img src="images/plex-playlist.png" width="640" alt="The Media Library with a Plex playlist selected and its tracks"></p>

A playlist saved with Plex tracks has only their ids, never the server's address or the token.

## At home and away

MacAmp gets the server's addresses from plex.tv and uses the first that answers, so it works on your home network and,
if the server allows remote access, anywhere else. When the Mac changes networks, the next request looks for the server
again. Only HTTPS addresses are used, and Plex's relay isn't.

## Good to know

- The original file is played, seekable and not transcoded; on a slow connection a FLAC may pause to load.
- Types only a plug-in decodes are downloaded to the cache first.
- There's a short gap between network tracks: gapless playback is for local files.
- With several servers on the account, MacAmp uses the first one you own.
- **File info** (⌥3) shows the tags, cover and file details the server has. They can't be edited from MacAmp.
- What you play isn't reported to Plex.
