# AirPlay

MacAmp can play to an AirPlay speaker or TV on its own: the rest of the Mac's sound stays on the Mac. It is built in,
from MacAmp 0.21.

<p align="center"><img src="images/airplay-menu.png" width="464" alt="The player with its Audio Output menu open: AirPlay (Living Room TV) is checked"></p>

## Connecting

1. Open the main menu ▸ **Audio Output ▸ AirPlay...**. The **AirPlay...** button in **Preferences ▸ Plug-ins ▸ Output ▸
   Core Audio output ▸ Configure ▸ Device** does the same.
2. In macOS's list, tick the box of the receiver; a click on its name does not switch to it.

The menu then shows the receiver's name. To go back, pick **System Default** or another device in the same menu.

<img src="images/airplay-configure.png" width="400" alt="Core Audio output settings, Device: the TV under Device info and the AirPlay button in the MacAmp group">

## While it plays

- A TV shows the song's title, length, position and cover, and its remote controls MacAmp.
- The volume slider is the receiver's own volume, and the remote moves the slider. A receiver that doesn't let its
  volume be set gets MacAmp's volume instead.
- The equalizer and effects work as usual.
- The sound is about 2 seconds behind: a new song, a seek or Stop then Play is heard after that. macOS needs this
  time to start the receiver again. Pause is immediate. The clock and the visualizer in MacAmp don't wait for it, so they
  run ahead of what you hear.
- If the receiver goes away (switched off, no Wi-Fi), MacAmp pauses. Play then goes on through the Mac.
- The fade on Pause and Stop is off while a receiver is connected: it falls silent at once.

AirPlay in MacAmp is new. It has been tried on a TV, and a user plays to an IKEA Symfonisk speaker (Sonos). If yours
behaves differently, please [open an issue](https://github.com/alexrel/macamp/issues) with its model.
