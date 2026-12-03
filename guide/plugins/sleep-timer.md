# Sleep Timer (gen_sleep)

**Version 1.0** · General Purpose plug-in · needs MacAmp 0.13 · no network ·
[download](https://github.com/alexrel/macamp/releases/download/plugins/MacAmp-Sleep-Timer-1.0.zip) ·
[source](../../plugins/gen_sleep/)

Falls asleep with you: after the chosen time, or at the end of the current track, MacAmp stops with a fadeout, stops
or pauses.

## Turning it on

Install the plug-in, turn it on in **Preferences ▸ Plug-ins ▸ General Purpose**, then pick the time in **Configure**.
The status line under the plug-in shows what is set, for example `Sleep timer: 30 min`.

## Settings

<img src="../images/sleep-timer-configure.png" width="400" alt="Sleep Timer Configure window: timer and action">

| Setting | Choices | Default |
|---|---|---|
| Timer | Off, 15, 30, 45, 60, 90, 120 minutes, At end of current track | Off |
| Action | Stop with fadeout / Stop / Pause | Stop with fadeout |

- Picking a time starts the countdown from that moment; **Off** cancels it.
- **At end of current track** turns on MacAmp's own Stop after current, so playback simply stops when the track ends.
- Once the timer fires it turns itself back to **Off**; it is also **Off** after MacAmp restarts, so it never stops
  the next evening's music.
