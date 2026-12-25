# Share Track (gen_share)

**Version 1.1** · General Purpose plug-in · needs MacAmp 0.21 · network: Apple's music search, for a song link only ·
[download](https://github.com/alexrel/macamp/releases/download/plugins-0.22/MacAmp-Share-Track-1.1.zip) ·
[source](../../plugins/gen_share/)

Makes a picture of a song to send to a friend or post: its cover, title, artist and album in the colours of your
skin's playlist. It can also copy a link that opens the song on any music service. Winamp 2.95 had nothing like it, so
it is an optional plug-in.

## Turning it on

Install the plug-in and turn it on in **Preferences ▸ Plug-ins ▸ General Purpose**. Open its window from the main menu,
with the other plug-in windows, or right-click a song in the playlist and choose **Share Track...**; the same item is on
songs in the Library.

## The window

<p align="center"><img src="../images/share-track-window.png" width="275" alt="Share Track window in the classic skin: a line of text on top, the card of the song Night Drive with its cover, and four buttons at the bottom, Copy, Save, Song Link and Share..."></p>

The window is in your skin, like the player's own. The card you see is the one you'll send. It is of the song that
plays; click another song in the playlist and the card is of that one, until the next song starts.

| Button | What it does |
|---|---|
| Copy | Puts the picture on the clipboard: paste it into a chat or a post with ⌘V |
| Save | Saves it to **Pictures ▸ MacAmp** as `Artist - Title.png` |
| Song Link | Finds the song on Apple Music and copies its [song.link](https://song.link) page, which opens it on Spotify, YouTube and others too |
| Share... | Opens the Mac's Share menu with the picture: AirDrop, Messages, Mail and the apps that add themselves there |

The line on top says what a button did, or why it couldn't. For a site or an app that isn't in the Share menu, use
**Copy** and paste the picture there.

## The card

<p align="center"><img src="../images/share-track-card.png" width="600" alt="A track card in the classic skin's colours: a cover on the left, the title Night Drive in white, the artist and album in green on black, a grey frame and the MacAmp icon in the corner"></p>

- It is 1200×630 pixels, the size chats and social sites show whole.
- The cover comes from the file's tags, else from a `cover`, `folder` or `front` image next to it. Radio and media
  server songs, and files without one, get a note in the skin's colours instead.
- The colours follow the skin you use.

## What goes over the network

Only **Song Link** does it by itself: the artist and title go to Apple's music search. With **internet off** in
Preferences it says so and nothing is asked. **Share...** sends the picture where you choose. The song itself is never
sent. A song that isn't on Apple Music, or has no
artist, gets no link.

## Settings

None.
