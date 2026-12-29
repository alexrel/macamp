# Audiobooks (gen_audiobooks)

**Version 1.0** · General Purpose plug-in · needs MacAmp 0.23 · no network ·
[download](https://github.com/alexrel/macamp/releases/download/plugins-0.23/MacAmp-Audiobooks-1.0.zip) ·
[source](../../plugins/gen_audiobooks/)

Listens to books in MacAmp: each one opens where you left it, at its own speed, with chapters, bookmarks, jumps and the
time you spent reading. Winamp 2.95 had nothing like it, so it is an optional plug-in.

<p align="center"><img src="../images/audiobooks-window.png" width="275" alt="Audiobooks window in the classic skin: page buttons on top, a bar for the whole book, the cover with a pause key, the book's title and author, a bar for the chapter, jump keys and the time left at 1.25x"></p>

## Turning it on

Install the plug-in and turn it on in **Preferences ▸ Plug-ins ▸ General Purpose**. **Audiobooks** appears in the
**Window** menu. In **Configure** set **Books folder**, `~/Audiobooks` at first.

A book is a folder of audio files, one file a chapter, in name order; `CD1`, `Disc 2`, `Part 3` or just `4` folders inside it are
parts of the same book. A file right in the books folder is a book of its own. Title, author and cover come from the
files' tags, else from the folders' names (`Author/Book`) and a `cover.jpg` in the book's folder. New books are looked
for when the plug-in starts and when you press **Look for new books** in Configure.

One big `.m4b` file with chapters inside isn't read yet.

## The window

| Page | What it does |
|---|---|
| Player | Click the cover to play or pause. Drag the upper bar to move through the whole book, the lower one through the chapter |
| Books | Every book with its length and how much you have heard; a click opens it |
| Chapters | A click plays a chapter |
| Speed | From 1.00x to 2.00x in steps of 0.05, or one of five buttons; the voice keeps its pitch. Each book remembers its own, and music plays at normal speed |
| Bookmarks | Every book's bookmarks, with the chapter and the time in it. **Add** marks the place you are at, a click on a bookmark plays from it, **Remove** deletes the highlighted one |
| Stats | **Time**: the last seven days and each book, by the clock. **History**: the last 100 times you listened; a click goes back to where that one ended |

The keys below work on every page: previous chapter, a minute or 10 seconds back, 10 seconds or a minute ahead, next
chapter. The bottom line says how long the rest takes at the book's speed.

<p align="center"><img src="../images/audiobooks-books.png" width="275" alt="The Books page: covers, titles and authors, how much of each book was heard and its length"></p>

## Good to know

- The chapters go to the end of the playlist and play from there. If Shuffle is on, starting a book turns it off.
- A book stops at its end: music after it in the playlist doesn't start by itself.
- A chapter you leave within 5 seconds doesn't move the book's place.
- If the drive with the books isn't connected, the list and your places stay.
- [Listening Stats](listening-stats.md) counts chapters as songs. Put the books folder into its **Don't count folder**
  to keep them out.

Places, bookmarks, history and times stay on this Mac, in
`~/Library/Application Support/MacAmp/Plugins/com.macamp.plugin.audiobooks/`; **Clear cache** doesn't touch them.
