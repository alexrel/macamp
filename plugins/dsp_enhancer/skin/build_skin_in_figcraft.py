#!/usr/bin/env python3
"""Enhancer's window skin (window.skin, plugins/SDK.md) as editable FigCraft vectors.

Imports the sprite sheet and an assembled preview into a new FigCraft tab, exports skin.png (1x) and skin@2x.png
next to this script, writes skin.json, and saves the editable "MacAmp Enhancer.figcraft". FigCraft must run with
local automation and this folder as a write root:

  /Applications/FigCraft.app/Contents/MacOS/FigCraft --control 19876 \\
      --automation-read-root <repo> --automation-write-root <repo>/plugins/dsp_enhancer/skin
  python3 build_skin_in_figcraft.py [--preview <folder in a write root>]

275 x 116, the equalizer's size, so it stacks with the player. Graphite chassis, smoked glass, amber LEDs: a remaster
in the spirit of the old enhancer plug-ins, our own design.
"""
import argparse
import base64
import json
import random
import socket
import subprocess
from pathlib import Path

HERE = Path(__file__).resolve().parent
NAME = "MacAmp Enhancer"
W, H = 275, 116
SHEET_H = 142
FONT = "DIN Condensed, Avenir Next Condensed, Helvetica Neue, sans-serif"

# Layout (1x points). skin.json and the code read these places.
SLIDER_X, SLIDER_W, SLIDER_H = 88, 120, 11
ROWS = [22, 40, 58, 76, 94]
KNOBS = [("fidelity", "FIDELITY"), ("ambience", "AMBIENCE"), ("surround", "3D SURROUND"),
         ("boost", "DYNAMIC BOOST"), ("hyperbass", "HYPERBASS")]
SEGMENTS = 20
POWER = (229, 21, 26, 26)
MODES = [("Speakers", "SPEAKERS", (216, 77, 52, 12)), ("Headphones", "HEADPHONES", (216, 94, 52, 12))]
CLOSE = (262, 3, 9, 9)
THUMB = (0, 116, 7, 11)
THUMB_PRESSED = (7, 116)
FILL = (14, 116)
POWER_ON = (134, 116)
POWER_PRESSED = (160, 116)
MODE_ON = [(186, 116), (186, 128)]
CLOSE_PRESSED = (238, 116)

AMBER, AMBER_HOT, AMBER_DEEP = "#ffb224", "#ffe3a3", "#e86f00"
LABEL, DIM = "#b9c0cb", "#646b76"


def defs():
    return """
  <defs>
    <linearGradient id="chassis" x1="0" y1="0" x2="0" y2="1">
      <stop offset="0%" stop-color="#454b55"/><stop offset="10%" stop-color="#383d46"/>
      <stop offset="60%" stop-color="#262a31"/><stop offset="100%" stop-color="#181a1f"/>
    </linearGradient>
    <linearGradient id="titlebar" x1="0" y1="0" x2="0" y2="1">
      <stop offset="0%" stop-color="#2b3037"/><stop offset="55%" stop-color="#16181c"/><stop offset="100%" stop-color="#0d0e11"/>
    </linearGradient>
    <linearGradient id="plate" x1="0" y1="0" x2="0" y2="1">
      <stop offset="0%" stop-color="#121418"/><stop offset="100%" stop-color="#1d2026"/>
    </linearGradient>
    <linearGradient id="glassSheen" x1="0" y1="0" x2="0.35" y2="1">
      <stop offset="0%" stop-color="#ffffff" stop-opacity="0.10"/><stop offset="38%" stop-color="#ffffff" stop-opacity="0.025"/>
      <stop offset="39%" stop-color="#ffffff" stop-opacity="0"/><stop offset="100%" stop-color="#ffffff" stop-opacity="0"/>
    </linearGradient>
    <linearGradient id="groove" x1="0" y1="0" x2="0" y2="1">
      <stop offset="0%" stop-color="#050607"/><stop offset="100%" stop-color="#101216"/>
    </linearGradient>
    <linearGradient id="segOff" x1="0" y1="0" x2="0" y2="1">
      <stop offset="0%" stop-color="#3a2b12"/><stop offset="100%" stop-color="#241a0b"/>
    </linearGradient>
    <linearGradient id="segOn" x1="0" y1="0" x2="0" y2="1">
      <stop offset="0%" stop-color="#ffe7b0"/><stop offset="35%" stop-color="#ffbd3a"/><stop offset="100%" stop-color="#e86f00"/>
    </linearGradient>
    <linearGradient id="cap" x1="0" y1="0" x2="0" y2="1">
      <stop offset="0%" stop-color="#f4f6f9"/><stop offset="45%" stop-color="#c3c8cf"/><stop offset="100%" stop-color="#7a818b"/>
    </linearGradient>
    <linearGradient id="capPressed" x1="0" y1="0" x2="0" y2="1">
      <stop offset="0%" stop-color="#fff0cf"/><stop offset="45%" stop-color="#f1b24c"/><stop offset="100%" stop-color="#a7600f"/>
    </linearGradient>
    <linearGradient id="ring" x1="0" y1="0" x2="0" y2="1">
      <stop offset="0%" stop-color="#8d949e"/><stop offset="50%" stop-color="#3d424a"/><stop offset="100%" stop-color="#1a1c20"/>
    </linearGradient>
    <linearGradient id="ringPressed" x1="0" y1="0" x2="0" y2="1">
      <stop offset="0%" stop-color="#262a30"/><stop offset="100%" stop-color="#5d636c"/>
    </linearGradient>
    <radialGradient id="face" cx="0.5" cy="0.35" r="0.7">
      <stop offset="0%" stop-color="#30343b"/><stop offset="100%" stop-color="#0e1013"/>
    </radialGradient>
    <radialGradient id="amberHalo" cx="0.5" cy="0.5" r="0.5">
      <stop offset="0%" stop-color="#ff9a00" stop-opacity="0.55"/><stop offset="100%" stop-color="#ff9a00" stop-opacity="0"/>
    </radialGradient>
    <linearGradient id="key" x1="0" y1="0" x2="0" y2="1">
      <stop offset="0%" stop-color="#474d56"/><stop offset="50%" stop-color="#2c3037"/><stop offset="100%" stop-color="#1c1f24"/>
    </linearGradient>
    <linearGradient id="keyPressed" x1="0" y1="0" x2="0" y2="1">
      <stop offset="0%" stop-color="#1a1d21"/><stop offset="100%" stop-color="#30353c"/>
    </linearGradient>
    <radialGradient id="screw" cx="0.35" cy="0.3" r="0.8">
      <stop offset="0%" stop-color="#d9dde3"/><stop offset="60%" stop-color="#7b828c"/><stop offset="100%" stop-color="#3a3e45"/>
    </radialGradient>
  </defs>"""


def f(v):
    return f"{v:.2f}".rstrip("0").rstrip(".")


def hline(x, y, w, color, sw=1.0, opacity=1.0):
    return f'<line x1="{f(x)}" y1="{f(y + sw / 2)}" x2="{f(x + w)}" y2="{f(y + sw / 2)}" stroke="{color}" stroke-width="{f(sw)}" opacity="{f(opacity)}"/>'


def vline(x, y, h, color, sw=1.0, opacity=1.0):
    return f'<line x1="{f(x + sw / 2)}" y1="{f(y)}" x2="{f(x + sw / 2)}" y2="{f(y + h)}" stroke="{color}" stroke-width="{f(sw)}" opacity="{f(opacity)}"/>'


def text(x, y, s, size, color, anchor="start", spacing=0.5, weight=700, opacity=1.0):
    return (f'<text x="{f(x)}" y="{f(y)}" text-anchor="{anchor}" font-family="{FONT}" font-size="{f(size)}" '
            f'font-weight="{weight}" letter-spacing="{f(spacing)}" fill="{color}" opacity="{f(opacity)}">{s}</text>')


def glow_text(x, y, s, size, anchor="middle", spacing=0.5, strength=1.0):
    """Amber lettering lit from inside: wide soft strokes under the letters, a hot core on top"""
    out = []
    for width, opacity in ((2.2, 0.10), (1.3, 0.18), (0.6, 0.30)):
        out.append(f'<text x="{f(x)}" y="{f(y)}" text-anchor="{anchor}" font-family="{FONT}" font-size="{f(size)}" font-weight="700" '
                   f'letter-spacing="{f(spacing)}" fill="none" stroke="#ff9a00" stroke-width="{f(width)}" stroke-linejoin="round" '
                   f'opacity="{f(opacity * strength)}">{s}</text>')
    out.append(text(x, y, s, size, AMBER_HOT, anchor, spacing))
    return "\n".join(out)


def screw(cx, cy, r=1.3):
    return "\n".join([
        f'<circle cx="{f(cx + 0.3)}" cy="{f(cy + 0.35)}" r="{f(r + 0.15)}" fill="#000000" opacity="0.55"/>',
        f'<circle cx="{f(cx)}" cy="{f(cy)}" r="{f(r)}" fill="url(#screw)" stroke="#202328" stroke-width="0.25"/>',
        f'<line x1="{f(cx - r * 0.55)}" y1="{f(cy + r * 0.25)}" x2="{f(cx + r * 0.55)}" y2="{f(cy - r * 0.25)}" stroke="#25282d" stroke-width="0.4" stroke-linecap="round"/>',
    ])


def well(x, y, w, h, r=2.5):
    """A recessed plate under smoked glass: dark rim above, a light lip below, a sheen across the top"""
    return "\n".join([
        f'<rect x="{f(x)}" y="{f(y)}" width="{f(w)}" height="{f(h)}" rx="{f(r)}" fill="url(#plate)"/>',
        f'<rect x="{f(x + 0.5)}" y="{f(y + 0.5)}" width="{f(w - 1)}" height="{f(h - 1)}" rx="{f(r - 0.5)}" fill="none" stroke="#050607" stroke-width="1"/>',
        hline(x + r, y + 1, w - 2 * r, "#000000", 0.6, 0.5),
        hline(x + r, y + h, w - 2 * r, "#5a616b", 0.6, 0.55),
        f'<rect x="{f(x + 1)}" y="{f(y + 1)}" width="{f(w - 2)}" height="{f(h - 2)}" rx="{f(r - 1)}" fill="url(#glassSheen)"/>',
    ])


def track(x, y, lit):
    """The slider's groove and its LED segments, at the origin of a slider rect"""
    gx, gy, gw, gh = x, y + 2.5, SLIDER_W, 6
    out = [f'<rect x="{f(gx)}" y="{f(gy)}" width="{f(gw)}" height="{f(gh)}" rx="1.6" fill="url(#groove)"/>',
           hline(gx + 1.5, gy + gh, gw - 3, "#4a515b", 0.5, 0.6)]
    step = (gw - 2) / SEGMENTS
    for i in range(SEGMENTS):
        sx, sy, sw, sh = gx + 1 + i * step + 0.45, gy + 1, step - 0.9, gh - 2
        if lit:
            # halo, lens, hot core: lit from inside, not painted
            out.append(f'<rect x="{f(sx - 0.6)}" y="{f(sy - 0.6)}" width="{f(sw + 1.2)}" height="{f(sh + 1.2)}" rx="1" fill="#ff8a00" opacity="0.28"/>')
            out.append(f'<rect x="{f(sx)}" y="{f(sy)}" width="{f(sw)}" height="{f(sh)}" rx="0.5" fill="url(#segOn)"/>')
            out.append(hline(sx + 0.5, sy + 0.4, sw - 1, "#fff6dc", 0.6, 0.85))
        else:
            out.append(f'<rect x="{f(sx)}" y="{f(sy)}" width="{f(sw)}" height="{f(sh)}" rx="0.5" fill="url(#segOff)"/>')
            out.append(hline(sx + 0.5, sy + 0.3, sw - 1, "#6b5326", 0.4, 0.35))
    return "\n".join(out)


def thumb(x, y, pressed):
    w, h = THUMB[2], THUMB[3]
    out = [f'<rect x="{f(x + 0.6)}" y="{f(y + 1)}" width="{f(w - 0.6)}" height="{f(h - 0.6)}" rx="1.4" fill="#000000" opacity="0.5"/>',
           f'<rect x="{f(x + 0.3)}" y="{f(y + 0.3)}" width="{f(w - 1)}" height="{f(h - 1)}" rx="1.4" fill="url(#{"capPressed" if pressed else "cap"})" stroke="#0a0b0d" stroke-width="0.5"/>',
           hline(x + 1.3, y + 0.8, w - 3, "#ffffff", 0.5, 0.9)]
    for gx in (x + 2.0, x + 3.0, x + 4.0):
        out.append(vline(gx, y + 3, h - 6, "#2a2d33" if not pressed else "#5a3407", 0.45, 0.85))
        out.append(vline(gx + 0.45, y + 3, h - 6, "#ffffff", 0.3, 0.5))
    return "\n".join(out)


def power(x, y, on, pressed):
    w = POWER[2]
    cx, cy, r = x + w / 2, y + w / 2, w / 2 - 0.8
    out = [f'<circle cx="{f(cx + 0.3)}" cy="{f(cy + 0.6)}" r="{f(r + 0.3)}" fill="#000000" opacity="0.6"/>',
           f'<circle cx="{f(cx)}" cy="{f(cy)}" r="{f(r)}" fill="url(#{"ringPressed" if pressed else "ring"})" stroke="#050607" stroke-width="0.6"/>']
    # knurled ring: fine radial ticks
    import math
    for i in range(48):
        a = i * math.pi * 2 / 48
        x1, y1 = cx + math.cos(a) * (r - 0.4), cy + math.sin(a) * (r - 0.4)
        x2, y2 = cx + math.cos(a) * (r - 2.2), cy + math.sin(a) * (r - 2.2)
        out.append(f'<line x1="{f(x1)}" y1="{f(y1)}" x2="{f(x2)}" y2="{f(y2)}" stroke="#0c0d10" stroke-width="0.35" opacity="0.55"/>')
    if on:
        out.append(f'<circle cx="{f(cx)}" cy="{f(cy)}" r="{f(r - 2.6)}" fill="none" stroke="#ff9a00" stroke-width="2.2" opacity="0.25"/>')
        out.append(f'<circle cx="{f(cx)}" cy="{f(cy)}" r="{f(r - 2.6)}" fill="none" stroke="{AMBER}" stroke-width="0.8"/>')
    face_r = r - 3.4
    out.append(f'<circle cx="{f(cx)}" cy="{f(cy + (0.4 if pressed else 0))}" r="{f(face_r)}" fill="url(#face)" stroke="#000000" stroke-width="0.5"/>')
    out.append(f'<path d="M {f(cx - face_r * 0.7)} {f(cy - face_r * 0.55)} A {f(face_r)} {f(face_r)} 0 0 1 {f(cx + face_r * 0.7)} {f(cy - face_r * 0.55)}" '
               f'fill="none" stroke="#ffffff" stroke-width="0.4" opacity="0.18"/>')
    sy = cy + (0.4 if pressed else 0)
    color = AMBER_HOT if on else DIM
    arc = (f'M {f(cx - 3.3)} {f(sy - 2.6)} A 4.2 4.2 0 1 0 {f(cx + 3.3)} {f(sy - 2.6)}')
    if on:
        for width, opacity in ((3.0, 0.15), (2.0, 0.3)):
            out.append(f'<path d="{arc}" fill="none" stroke="#ff9a00" stroke-width="{width}" stroke-linecap="round" opacity="{opacity}"/>')
            out.append(f'<line x1="{f(cx)}" y1="{f(sy - 5.4)}" x2="{f(cx)}" y2="{f(sy - 0.6)}" stroke="#ff9a00" stroke-width="{width}" stroke-linecap="round" opacity="{opacity}"/>')
    out.append(f'<path d="{arc}" fill="none" stroke="{color}" stroke-width="1.2" stroke-linecap="round"/>')
    out.append(f'<line x1="{f(cx)}" y1="{f(sy - 5.4)}" x2="{f(cx)}" y2="{f(sy - 0.6)}" stroke="{color}" stroke-width="1.2" stroke-linecap="round"/>')
    return "\n".join(out)


def mode_key(x, y, w, h, label, on):
    out = [f'<rect x="{f(x + 0.3)}" y="{f(y + 0.7)}" width="{f(w - 0.3)}" height="{f(h - 0.4)}" rx="2" fill="#000000" opacity="0.55"/>',
           f'<rect x="{f(x + 0.3)}" y="{f(y + 0.3)}" width="{f(w - 0.8)}" height="{f(h - 0.9)}" rx="2" fill="url(#{"keyPressed" if on else "key"})" stroke="#07080a" stroke-width="0.5"/>']
    if not on:
        out.append(hline(x + 2, y + 0.8, w - 4.5, "#ffffff", 0.4, 0.22))
    lx, ly = x + 5, y + h / 2 - 0.2
    if on:
        out.append(f'<circle cx="{f(lx)}" cy="{f(ly)}" r="3.2" fill="url(#amberHalo)"/>')
        out.append(f'<circle cx="{f(lx)}" cy="{f(ly)}" r="1.4" fill="{AMBER}"/>')
        out.append(f'<circle cx="{f(lx - 0.35)}" cy="{f(ly - 0.4)}" r="0.5" fill="#fff6dc"/>')
        out.append(glow_text(x + 8 + (w - 9) / 2, y + h / 2 + 2.1, label, 5.6, spacing=0.3, strength=0.8))
    else:
        out.append(f'<circle cx="{f(lx)}" cy="{f(ly)}" r="1.4" fill="#2e220d" stroke="#000000" stroke-width="0.3"/>')
        out.append(text(x + 8 + (w - 9) / 2, y + h / 2 + 2.1, label, 5.6, LABEL, "middle", 0.3))
    return "\n".join(out)


def close_key(x, y, pressed):
    w = CLOSE[2]
    out = [f'<rect x="{f(x + 0.25)}" y="{f(y + 0.25)}" width="{f(w - 0.5)}" height="{f(w - 0.5)}" rx="1.2" '
           f'fill="url(#{"keyPressed" if pressed else "key"})" stroke="#07080a" stroke-width="0.5"/>']
    color = AMBER if pressed else LABEL
    out.append(f'<path d="M {f(x + 2.6)} {f(y + 2.6)} L {f(x + w - 2.6)} {f(y + w - 2.6)} M {f(x + w - 2.6)} {f(y + 2.6)} L {f(x + 2.6)} {f(y + w - 2.6)}" '
               f'stroke="{color}" stroke-width="1" stroke-linecap="round"/>')
    return "\n".join(out)


def background():
    out = [f'<rect x="0" y="0" width="{W}" height="{H}" fill="url(#chassis)"/>']
    # brushed grain across the chassis
    rng = random.Random(1997)
    for _ in range(140):
        y = rng.uniform(15, H - 2)
        x = rng.uniform(-40, W)
        out.append(hline(max(1.5, x), y, rng.uniform(30, 140), "#ffffff" if rng.random() < 0.5 else "#000000", 0.25, rng.uniform(0.03, 0.07)))
    # title bar: a dark strip with pin-stripes, an amber rule under it, the nameplate in the middle
    out.append(f'<rect x="1" y="1" width="{W - 2}" height="13" fill="url(#titlebar)"/>')
    for y in range(3, 12, 2):
        out.append(hline(4, y, 84, "#ffffff", 0.5, 0.06))
        out.append(hline(187, y, 70, "#ffffff", 0.5, 0.06))
    out.append(hline(1, 13.5, W - 2, "#ff9a00", 0.5, 0.45))
    out.append(hline(1, 14, W - 2, "#000000", 0.5, 0.6))
    out.append(f'<rect x="91" y="2" width="93" height="10" rx="2" fill="#0a0b0d" stroke="#000000" stroke-width="0.4"/>')
    out.append(hline(93, 11.6, 89, "#5a616b", 0.4, 0.5))
    out.append(glow_text(137.5, 9.6, "MACAMP ENHANCER", 7.2, spacing=0.9))
    out.append(close_key(*CLOSE[:2], False))
    # frame: the same bevel all round, dark outline, light inside on top and left, darker on the far sides
    out.append(f'<rect x="0.5" y="0.5" width="{W - 1}" height="{H - 1}" fill="none" stroke="#050607" stroke-width="1"/>')
    out.append(hline(1, 15, W - 2, "#ffffff", 0.5, 0.14))
    out.append(vline(1, 15, H - 16, "#ffffff", 0.5, 0.10))
    out.append(vline(W - 1.5, 15, H - 16, "#ffffff", 0.5, 0.10))
    out.append(hline(1, H - 1.5, W - 2, "#ffffff", 0.5, 0.06))

    # left: the five knobs under glass
    out.append(well(6, 18, 205, 92))
    for (_, label), y in zip(KNOBS, ROWS):
        out.append(text(82, y + 8.6, label, 6.6, LABEL, "end", 0.7))
        out.append(track(SLIDER_X, y, lit=False))
    for x in (9.5, 207.5):
        out.append(screw(x, 21.5, 1.1))
        out.append(screw(x, 106.5, 1.1))
    # right: power and output
    out.append(well(214, 18, 56, 92))
    out.append(power(*POWER[:2], on=False, pressed=False))
    out.append(text(242, 55.5, "POWER", 5.8, LABEL, "middle", 0.8))
    out.append(hline(219, 63, 46, "#000000", 0.5, 0.5))
    out.append(hline(219, 63.5, 46, "#5a616b", 0.5, 0.35))
    out.append(text(242, 72.5, "OUTPUT", 5.6, DIM, "middle", 0.9))
    for _, label, (x, y, w, h) in MODES:
        out.append(mode_key(x, y, w, h, label, on=False))
    return "\n".join(out)


def sprites():
    out = [thumb(*THUMB[:2], False), thumb(*THUMB_PRESSED, True), track(*FILL, lit=True),
           power(*POWER_ON, on=True, pressed=False), power(*POWER_PRESSED, on=True, pressed=True)]
    for (_, label, (_, _, w, h)), (x, y) in zip(MODES, MODE_ON):
        out.append(mode_key(x, y, w, h, label, on=True))
    out.append(close_key(*CLOSE_PRESSED, True))
    return "\n".join(out)


def svg(w, h, body):
    return f'<svg xmlns="http://www.w3.org/2000/svg" width="{w}" height="{h}" viewBox="0 0 {w} {h}">{defs()}\n{body}\n</svg>\n'


def preview(values):
    """The window as MacAmp assembles it: lit tracks up to each thumb, power on, Speakers picked"""
    out = [background()]
    for ((key, _), y) in zip(KNOBS, ROWS):
        frac = values[key] / 100
        tx = SLIDER_X + frac * (SLIDER_W - THUMB[2])
        mid = round(tx + THUMB[2] / 2)
        out.append(f'<clipPath id="lit{y}"><rect x="{SLIDER_X}" y="{y}" width="{mid - SLIDER_X}" height="{SLIDER_H}"/></clipPath>')
        out.append(f'<g clip-path="url(#lit{y})">{track(SLIDER_X, y, lit=True)}</g>')
        out.append(thumb(round(tx), y, False))
    out.append(power(*POWER[:2], on=True, pressed=False))
    _, label, (x, y, w, h) = MODES[0]
    out.append(mode_key(x, y, w, h, label, on=True))
    return svg(W, H, "\n".join(out))


def skin_json():
    def xywh(r):
        return list(r)
    controls = [{"type": "slider", "setting": key, "rect": [SLIDER_X, y, SLIDER_W, SLIDER_H], "thumb": xywh(THUMB),
                 "thumbPressed": list(THUMB_PRESSED), "fill": list(FILL)} for (key, _), y in zip(KNOBS, ROWS)]
    controls.append({"type": "toggle", "setting": "power", "rect": list(POWER), "on": list(POWER_ON), "pressed": list(POWER_PRESSED)})
    for (value, _, rect), on in zip(MODES, MODE_ON):
        controls.append({"type": "choice", "setting": "output", "value": value, "rect": list(rect), "on": list(on)})
    controls.append({"type": "close", "rect": list(CLOSE), "pressed": list(CLOSE_PRESSED)})
    return {"version": 1, "image": "skin.png", "size": [W, H], "background": [0, 0], "title": NAME, "controls": controls}


def rpc(port, method, **params):
    # Newer FigCraft builds guard the channel with a token the app writes at launch
    token_file = Path.home() / f"Library/Application Support/FigCraft/control/{port}.token"
    request = {"id": 1, "method": method, "params": params}
    if token_file.exists():
        request["token"] = token_file.read_text().strip()
    with socket.create_connection(("127.0.0.1", port), timeout=45) as sock:
        sock.sendall((json.dumps(request) + "\n").encode())
        with sock.makefile(encoding="utf-8") as stream:
            response = json.loads(stream.readline())
    if not response["ok"]:
        raise RuntimeError(f"{params.get('command', method)}: {response['error']}")
    return response["result"]


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--port", type=int, default=19876)
    parser.add_argument("--preview", type=Path, help="also export the assembled window here (1x and 2x)")
    args = parser.parse_args()

    def command(name, /, **params):
        return rpc(args.port, "engine.execute", command=name, params=params)

    subprocess.run(["osascript", "-e", 'tell application "System Events" to set frontmost of process "FigCraft" to true'], check=False)
    previous = rpc(args.port, "document.inspect").get("id")  # none when no tab is open
    command("file.new")
    doc = rpc(args.port, "document.inspect")
    assert doc["id"] != previous and not doc["dirty"], "Expected a new FigCraft tab"
    command("page.setBackground", color="#1E1F29")
    frames = {}
    for label, source, x, y in (
        ("01. PREVIEW (275x116)", preview({"fidelity": 30, "ambience": 0, "surround": 30, "boost": 20, "hyperbass": 40}), 0, 0),
        ("02. SKIN SHEET (275x142)", svg(W, SHEET_H, background() + "\n" + sprites()), 320, 0),
    ):
        fid = command("file.import", name=f"{label}.svg", data=base64.b64encode(source.encode()).decode(), x=x, y=y)["id"]
        command("node.set", id=fid, name=label, x=x, y=y)
        frames[label[:2]] = fid
    command("view.zoomFit")

    for scale, name in ((1, "skin.png"), (2, "skin@2x.png")):
        path = HERE / name
        command("file.export", ids=[frames["02"]], format="png", scale=scale, path=str(path))
        subprocess.run(["optipng", "-quiet", "-o7", str(path)], check=True)
    if args.preview:
        args.preview.mkdir(parents=True, exist_ok=True)
        for scale in (1, 2):
            command("file.export", ids=[frames["01"]], format="png", scale=scale, path=str(args.preview.resolve() / f"preview@{scale}x.png"))
    (HERE / "skin.json").write_text(json.dumps(skin_json(), indent=2) + "\n")
    command("file.saveAs", path=str(HERE / f"{NAME}.figcraft"))
    print(f"{NAME}: skin.png, skin@2x.png, skin.json, {NAME}.figcraft")


if __name__ == "__main__":
    main()
