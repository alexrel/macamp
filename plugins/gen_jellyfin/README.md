# MacAmp Jellyfin 1.1

A standalone General Purpose plug-in for stock MacAmp 0.19. See [Jellyfin setup and controls](../../guide/plugins/jellyfin.md).

Run `./plugins/gen_jellyfin/build.sh` from the repository root on a Mac with Xcode. It runs the Swift checks, builds for Apple silicon and Intel, signs the local bundle and runs `plugin-check` with [check.jsonl](check.jsonl). It produces `build/MacAmp-Jellyfin-1.1.zip` and `build/plugins/MacAmp Jellyfin.macampplugin`. The build uses ad hoc signing. A new build can trigger a Keychain prompt.

## Design

The executable communicates through the [0.19 SDK](../SDK.md). No code runs inside MacAmp. The server and user ID determine the catalog directory and stable track references. The login lives in a separate Keychain item. A one-time migration mode accepts the old account metadata on standard input to copy the matching native login without printing it. The plug-in never opens the player's private settings or queue files.

The Library opens directly to songs. The optional Jellyfin Browser window chooses which tracks the top level returns. This avoids the parent folder pane that 0.19 adds on every nested page. Search stays global.

The library loads the last complete catalog, refreshes it on demand and checks page counts and item identities before replacing it. Resolution gives MacAmp a temporary loopback URL. Only the plug-in sends the Authorization header to the server. Original files use byte ranges. Conversion and non-seekable sources use bounded in-memory buffering. The reporter checks the playhead before counting a play. It sends progress while playing and does not retry ambiguous submissions.

## Integration checks

Use a disposable profile and server with a private playlist, a read-only share and a second user. Never use a personal music library for write tests.

1. Check that opening Jellyfin lists songs with no Folder table. Open Jellyfin Browser. Test an artist, an album, a playlist and All Music, then search and clear the query. Try password and Quick Connect. Restart offline, browse and search, confirm zero server requests and refuse playback. Switch users and check that old URLs fail.
2. Interrupt the second catalog page. Confirm the prior file still opens. Test more than 10,000 songs and a second album of the same name.
3. Test MP3, M4A, FLAC, a converted Ogg, a server ignoring Range, artwork fallback and a slow source. Ensure no login token appears in the queue, logs, responses or cache.
4. In stock MacAmp test Stop while loading, fast track changes, pause, seek, resume and natural advance with crossfade on and off. Compare server play counts with tracks actually played and verify Now Playing clears.
5. Create, save, rename, move, add and remove playlist entries. Check duplicate identity handling, concurrent changes, a mixed queue and read-only permissions. Verify favorites and Instant Mix. Disconnect the disposable user.
