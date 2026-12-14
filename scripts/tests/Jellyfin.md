# Testing the Jellyfin integration

`./build.sh test` runs the loopback HTTP tests without a Jellyfin installation. Those tests cover paged results, account isolation, byte-range playback, and playback reports.

To also run against Jellyfin, start a fresh disposable server at `http://127.0.0.1:18096`. It needs an FFmpeg setup that can transcode Ogg to MP3. Complete the setup wizard with these test-only accounts.

- `MacAmpFixture` is the administrator.
- `MacAmpFixtureReader` is a regular user with access to the music library.
- Use `fixture-local-only` as the password for both accounts.

Generate three tracks with FFmpeg, or supply equivalents with the same names and formats. The playback test seeks to 15 seconds, so use tracks at least 17 seconds long.

```sh
mkdir -p fixture-music
for pair in Alpha.flac Bravo.mp3 Charlie.ogg; do
    ffmpeg -f lavfi -i sine=frequency=440:duration=17 -metadata "title=${pair%.*}" \
        -metadata "artist=Test Artist" -metadata "album=Test Album" -metadata genre=Jazz "fixture-music/$pair"
done
```

Add `fixture-music` as the server's only music library. In the administrator account, create **Wire Fixture Renamed** with Alpha, Alpha, and Charlie in that order. Share it with `MacAmpFixtureReader` with edit permission turned off.

Run `MACAMP_JELLYFIN_TEST_PORT=18096 ./build.sh test`. The test creates and changes playlists, toggles a favorite, and starts playback. Use a disposable server because those changes are persisted.
