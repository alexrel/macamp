# Enhancer 0.17 Remake (dsp_enhancer017)

**Version 1.0** · DSP/Effect plug-in by Juanra Núñez · needs MacAmp 0.22 · no network ·
[download](https://github.com/alexrel/macamp/releases/download/plugins-0.22/MacAmp-Enhancer-017-Remake-1.0.zip) ·
[source](../../plugins/dsp_enhancer017/)

Enhancer 0.17 by Adrian Iosif was a Winamp DSP plug-in of 2001: "Take control of your sound!". This remake brings back its sound
and its window. The processing was reverse-engineered and rewritten in Swift, with none of the original's code inside, and
the author's test against the original matches it to the last bit or two of 16-bit audio.

It isn't MacAmp's own [Enhancer](enhancer.md): that one has five sliders and a sound of its own.

## Turning it on

Install the plug-in and pick **Enhancer 0.17 Remake** in **Preferences ▸ Plug-ins ▸ DSP/Effect**. As in Winamp, one
DSP/Effect plug-in works at a time. **Configure** opens its window; it sticks to the player's windows like the equalizer,
follows Double Size and opens again next time if you leave it open.

## The window

<img src="../images/enhancer-017-window.png" width="550" alt="Enhancer 0.17 window: ten sliders with their values on the thumbs, from Volume to Ambience Range, and the Power, Boost, Presets, Help and About keys">

| Control | What it does | Starts at |
|---|---|---|
| Volume | The most gain, from -20 to +20 dB. The thumb shows the gain in use, **MAX** the one you set: an automatic gain pulls it back when the sound would clip | 7 (+8.8 dB) |
| Harmonic Bass, Range | Overtones of the bass, so small speakers seem to play it; Range is how strong they get | 3, 5 |
| Drum Bass, Range | Punch for kick drums around 90 to 110 Hz; Range moves that band | 3, 5 |
| Dry Signal | The untouched sound, down to -20 dB: lower it to hear more of the effects | 10 |
| Harmonic Treble, Range | Adds sparkle to the highs; Range moves it from cymbals to voices | 5, 5 |
| Ambience, Range | A reverb, and how long it lasts, about 1 to 4 seconds | off, 5 |
| Power | Off: the sound passes exactly as it was, for comparing | On |
| Boost | Less of the low end, then 4 dB louder with a soft top | Off |
| Presets | The original's 36 presets, and three for today's music: Modern master, AirPods Pro 3 and MacBook Pro speakers | |
| Help, About | What each setting is for, then and now; the plug-in's history | |

The numbers on the thumbs go from OFF to 10, as in the original. The key left of the close key minimizes the player with
all its windows.

## Good to know

- Today's music is mastered louder than in 2001. If it sounds squashed, set Volume to 5 (0 dB) or lower, or start from
  the Modern master preset.
- Presets load at most once a second: a faster click is skipped.
- If the plug-in can't keep up or stops, the music plays on unchanged.
- It works on everything MacAmp plays: files, CDs, radio, media servers.
