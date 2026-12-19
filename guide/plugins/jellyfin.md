# Jellyfin

MacAmp Jellyfin 1.1 works with unmodified MacAmp 0.19. [Source and build instructions](../../plugins/gen_jellyfin/)

## Connect

1. Open **Preferences → Plug-ins → General Purpose**, enable **MacAmp Jellyfin** and choose **Configure**.
2. Enter your server's HTTPS address, including its subpath if it has one. For a server on this Mac you can also use an HTTP loopback address.
3. Choose **Quick Connect** and approve the code in a signed-in Jellyfin client. Alternatively enter your username and password and choose **Sign in**.
4. Open **Media Library → Jellyfin**. The first refresh may take a moment. Configure shows your connection status and a **Refresh Library** button.

## Listen

Open **Media Library → Jellyfin** for the full song list. Double-click a song or use **Play** or **Enqueue**. Search checks the entire catalog, including genre and year. Clear the search to return to the selected collection.

<p align="center"><img src="../images/jellyfin-library.png" width="800" alt="MacAmp Media Library with Jellyfin selected and 24 sample songs listed by artist, title, album and length"></p>

For a smaller selection, open **Window → Jellyfin Browser**. Click **Artists** and pick an artist to see their songs in the Library. Pick an album to narrow the list further. Choose **Playlists** and click a playlist to show its songs in the Library. You can also choose **Favorites** or **Recently Added**. **Back** moves up in the browser. **All Music** restores the full list. Closing the browser leaves the selection in place until you choose another collection or restart the plug-in. The browser starts closed on first use.

<p align="center"><img src="../images/jellyfin-browser.png" width="275" alt="Jellyfin Browser showing ten sample playlists, with Back and All Music buttons"></p>

**Playlists**, **Favorites** and **Recently Added** use the server. Recently Added lists up to 100 tracks. The last complete music catalog remains searchable offline. Audio needs a connection. MacAmp refreshes the catalog when you next browse after five minutes. Large folders are split into groups above 10,000 items. One Play or Enqueue operation can include at most 10,000 songs.

## Edit a playlist or start a mix

Choose **Window → Jellyfin Playlists**. Click a playlist to open it. **Back** returns to the list.

- Enter a name and click **New** for an empty private playlist. **Save Queue** creates a private playlist in the queue's current order. Every track must belong to this Jellyfin account.
- In an editable playlist, **+ Song** appends MacAmp's current song. Edit the name and choose **Rename**, or click a row to move it with **Up** or **Down**. **Remove** takes a second click on **Confirm**. If Jellyfin gives two entries the same identifier, move or remove them in Jellyfin.
- On the first screen **+ Fav**, **- Fav** and **Instant Mix** use MacAmp's current song. Choose **Window → Jellyfin Browser → Instant Mix** and use **Play all** or **Enqueue all** in the Library for up to 50 related songs.
- If the server changes while you edit, reopen the playlist before trying again. When a change cannot be verified, check the result on the server first.

## Privacy and limits

The plug-in stores its login in the macOS Keychain. Saved tracks use account-specific identifiers. Audio and covers pass through a temporary address on this Mac. The plug-in reports playback to Jellyfin after the playhead advances. **Disconnect** removes the plug-in login and its active catalog and requests sign-out when online. If the login came from an earlier native build, signing out can also end that build's server session.

Recordings that need server conversion to MP3, or whose server cannot serve byte ranges, must fit in 64 MiB and be ready within nine seconds. MacAmp handles normal playback and queue controls. For playlist edits use the separate window. The 0.19 plug-in interface does not support dragging these rows to the Playlist Editor or adding custom actions to the song menu.
