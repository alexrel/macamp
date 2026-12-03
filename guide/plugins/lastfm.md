# Last.fm Scrobbler (gen_audioscrobbler)

**Built into MacAmp** since 0.12 · General Purpose plug-in, off by default · uses the network

Sends what you play to your [Last.fm](https://www.last.fm) profile.

## Turning it on

<img src="../images/lastfm-configure.png" width="400" alt="Last.fm Scrobbler Configuration: enabled and connected, with the Disconnect button">

1. **Preferences ▸ Plug-ins ▸ General Purpose ▸ Last.fm Scrobbler ▸ Enable scrobbling to Last.fm**.
2. **Connect** opens Last.fm in the browser; allow MacAmp there. The page then shows `Connected as <your name>`.
   **Disconnect** forgets the account.

## What counts

- A track is sent once it has played for half its length or 4 minutes, whichever comes first.
- Tracks of 30 seconds or shorter and internet radio are skipped.
- Without network, plays wait in a queue (the page shows how many) and go out later.
