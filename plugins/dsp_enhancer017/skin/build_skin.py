#!/usr/bin/env python3
"""Enhancer 0.17's window skin (window.skin, plugins/SDK.md) as editable vectors.

The window of Adrian Iosif's Enhancer 0.17 (Winamp DSP, 2001), remastered: the same layout, colours and lettering
places as the original, redrawn as SVG (bevels, light, lamps, smooth lettering) and rendered with resvg. Nothing of
the original's bitmap is in here: where things are was measured from it once and lives below as numbers (the *_INK and
RAMPS constants),
so the original is not needed to build or edit the skin.

Writes skin.png, skin@2x.png, skin@4x.png and thumbs/*.png (4x) next to this script. skin.json is written by hand and
depends on the layout constants below (tracks, keys, close key, sheet slots): keep them in step.

Needs Python 3 with Pillow, resvg on the PATH and the Tahoma font (it ships with macOS):

  python3 build_skin.py
"""
import io
import subprocess
from pathlib import Path

from PIL import Image

HERE = Path(__file__).resolve().parent
SCALE = 4
W, H = 275, 232
BODY = '#2b2942'
LABELS = ['Volume', 'Harmonic Bass', 'Harmonic Bass Range', 'Drum Bass', 'Drum Bass Range', 'Dry Signal',
          'Harmonic Treble', 'Harmonic Treble Range', 'Ambience', 'Ambience Range']
TRACK_X, TRACK_W, TRACK_Y0, PITCH = 13, 249, 22, 19
BUTTONS = [('power', 13, 'Power'), ('boost', 63, 'Boost'), ('presets', 114, 'Presets'), ('help', 165, 'Help'),
           ('about', 215, 'About')]
BTN_Y, BTN_W, BTN_H = 207, 47, 15
CLOSE = (265, 4, 7, 7)
MINIMIZE = (256, 4, 7, 7)
THUMB_W, THUMB_H = 25, 10
FONT, FONT_BOLD = ('Tahoma', 400), ('Tahoma', 700)  # the original's pixel lettering is Tahoma-shaped (8 pt UI font)
KEY_INK = '#2f374d'  # the original's legend colour
TITLE = 'ENHANCER 0.17'
PRESS = 0.5  # pressed content drops half a point, not the classic's full pixel
# The labels: 8 pt at their natural spacing, from the original's left edge, each one's ink ending LABEL_GAP above its
# track. The original's 7 px caps crowded the 9 points between the tracks and "Volume" ran into the panel's frame
# (alexrel/macamp#39)
LABEL_SIZE, LABEL_GAP = 8, 0.5

# What was measured from the original window once (1x pixels). Ink boxes are (left, top, right, bottom), exclusive.
LABEL_LEFT = 13  # every slider label starts at the panel's x 13
TITLE_INK = (114, 5, 162, 11)  # the ENHANCER lettering
KEYS_INK = {'power': (24, 211, 50, 218), 'boost': (74, 211, 100, 218), 'presets': (122, 211, 154, 218),
            'help': (180, 211, 198, 219), 'about': (227, 211, 252, 218)}  # each key's legend
THUMBS_INK = {'OFF': (5, 2, 20, 8), '1': (10, 2, 12, 8), '2': (10, 2, 14, 8), '3': (10, 2, 14, 8),
              '4': (10, 2, 14, 8), '5': (10, 2, 14, 8), '6': (10, 2, 14, 8), '7': (10, 2, 14, 8),
              '8': (10, 2, 14, 8), '9': (10, 2, 14, 8), '10': (9, 2, 16, 8), 'MAX': (6, 2, 20, 8)}  # in the thumb
# The navy panel's horizontal light ramps, dither smoothed away: (from x, to x, [(offset, colour)])
RAMP_STOPS: dict[str, tuple[int, int, list[tuple[float, str]]]] = {
    'title': (2, 274, [(0.0018, '#2b2942'), (0.0239, '#2c2c45'), (0.0607, '#343350'), (0.0864, '#393859'),
                       (0.2886, '#393858'), (0.3327, '#302f4a'), (0.3658, '#2b2942'), (0.6415, '#2b2a43'),
                       (0.6857, '#33324f'), (0.7151, '#393859'), (0.9283, '#393858'), (0.9871, '#2b2a43'),
                       (0.9982, '#2b2942')]),
    'sheen': (7, 271, [(0.0019, '#2c2b44'), (0.0398, '#32314e'), (0.0625, '#383757'), (0.0928, '#393859'),
                       (0.2822, '#393758'), (0.3277, '#302f4a'), (0.3617, '#2b2942'), (0.6458, '#2b2a43'),
                       (0.6951, '#343351'), (0.7216, '#393859'), (0.9337, '#393858'), (0.9905, '#2c2a43'),
                       (0.9981, '#2b2942')]),
    'keys': (7, 271, [(0.0019, '#2b2942'), (0.0777, '#2c2b44'), (0.1572, '#302f4a'), (0.2027, '#31304c'),
                      (0.2367, '#343351'), (0.3390, '#393859'), (0.4148, '#3a395a'), (0.4451, '#3e3c60'),
                      (0.5663, '#3d3b5f'), (0.5928, '#393859'), (0.7027, '#383757'), (0.7898, '#33314e'),
                      (0.8125, '#30304b'), (0.8883, '#2e2d47'), (0.9602, '#2b2942'), (0.9981, '#2b2942')]),
    'track': (15, 261, [(0.0020, '#1a1927'), (0.3313, '#2b2b43'), (0.5142, '#31314d'), (0.6443, '#30304b'),
                        (0.8272, '#28283f'), (0.9980, '#1e1e2f')]),
}

RAMPS = ''.join(
    f'<linearGradient id="{name}" gradientUnits="userSpaceOnUse" x1="{x0}" y1="0" x2="{x1}" y2="0">'
    + ''.join(f'<stop offset="{o:.4f}" stop-color="{c}"/>' for o, c in stops) + '</linearGradient>'
    for name, (x0, x1, stops) in RAMP_STOPS.items())


# ---------------------------------------------------------------- drawing and rendering

class Pen:
    """Collects SVG elements; attribute names take _ for -."""

    def __init__(self):
        self.out = []

    def raw(self, s):
        self.out.append(s)

    @staticmethod
    def _attrs(k):
        return ' '.join(f'{n.replace("_", "-")}="{v}"' for n, v in k.items())

    def R(self, x: float, y: float, w: float, h: float, r: float = 0, **k) -> None:
        self.raw(f'<rect x="{x}" y="{y}" width="{w}" height="{h}" rx="{r}" {self._attrs(k)}/>')

    def P(self, d, **k):
        self.raw(f'<path d="{d}" {self._attrs(k)}/>')


def render(w, h, defs, pen):
    """Renders the pen's drawing (w x h points) at SCALE with resvg."""
    svg = (f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {w} {h}" width="{w}" height="{h}">'
           f'<defs>{defs}</defs>{"".join(pen.out)}</svg>')
    png = subprocess.run(['resvg', '--width', str(w * SCALE), '-', '-c'], input=svg.encode(),
                         capture_output=True, check=True).stdout
    return Image.open(io.BytesIO(png)).convert('RGBA')


def cut(img, x, y, w, h):
    s = SCALE
    assert 0 <= x and 0 <= y and (x + w) * s <= img.width and (y + h) * s <= img.height, (x, y, w, h, img.size)
    return img.crop((x * s, y * s, (x + w) * s, (y + h) * s))


class Sheet:
    def __init__(self, w, h, fill=(0, 0, 0, 0)):
        self.img = Image.new('RGBA', (w * SCALE, h * SCALE), fill)

    def put(self, x, y, piece):
        assert x * SCALE + piece.width <= self.img.width and y * SCALE + piece.height <= self.img.height, (x, y)
        self.img.paste(piece, (int(x * SCALE), int(y * SCALE)))


# ---------------------------------------------------------------- lettering

class Fitter:
    """Places a string so that its rendered ink spans a given box. All strings of one style share a font size (set by
    the cap height); only the tracking is adjusted per string. resvg itself is the ruler."""
    Z = 16  # probe zoom: 1/16 px precision

    def __init__(self):
        self.sizes = {}

    def _probe(self, s, font, size, ls):
        fam, wt = font
        w, h = int(size * len(s) + 20), int(size * 2)
        svg = (f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {w} {h}" width="{w}" height="{h}">'
               f'<text x="10" y="{size * 1.4}" font-family="{fam}" font-weight="{wt}" font-size="{size}" '
               f'letter-spacing="{ls}" fill="#000">{s}</text></svg>')
        png = subprocess.run(['resvg', '--width', str(w * self.Z), '-', '-c'], input=svg.encode(),
                             capture_output=True, check=True).stdout
        a = Image.open(io.BytesIO(png)).getchannel('A').point(lambda v: 255 if v >= 128 else 0)
        x0, y0, x1, y1 = a.getbbox()
        z = self.Z
        return x0 / z - 10, y0 / z - size * 1.4, x1 / z - 10, y1 / z - size * 1.4  # relative to the text origin

    def size(self, font, cap):
        if (font, cap) not in self.sizes:
            _, y0, _, y1 = self._probe('H', font, 100, 0)
            self.sizes[font, cap] = cap * 100 / (y1 - y0)
        return self.sizes[font, cap]

    def fit(self, s, font, cap, x0, x1, baseline):
        """Returns text attributes (x, y, size, letter-spacing) whose ink runs from x0 to x1 on the given baseline."""
        size = self.size(font, cap)
        a = self._probe(s, font, size, 0)
        b = self._probe(s, font, size, 1)
        ls = ((x1 - x0) - (a[2] - a[0])) / ((b[2] - b[0]) - (a[2] - a[0])) if len(s) > 1 else 0
        return dict(x=x0 - a[0], y=baseline, size=size, ls=ls)

    def at(self, s, font, size, x0, bottom):
        """Natural spacing at a given font size, its ink starting at x0 and ending at the row `bottom`."""
        a = self._probe(s, font, size, 0)
        return dict(x=x0 - a[0], y=bottom - a[3], size=size, ls=0)

    def centre(self, s, font, cap, cx, baseline):
        size = self.size(font, cap)
        a = self._probe(s, font, size, 0)
        return dict(x=cx - (a[0] + a[2]) / 2, y=baseline, size=size, ls=0)


def write(p, s, t, font, fill, **k):
    fam, wt = font
    p.raw(f'<text x="{t["x"]:.3f}" y="{t["y"]:.3f}" font-family="{fam}" font-weight="{wt}" font-size="{t["size"]:.4f}" '
          f'letter-spacing="{t["ls"]:.4f}" fill="{fill}" {Pen._attrs(k)}>{s}</text>')


def grad(p, gid, stops, horizontal=False, **k):
    """Registers a linear gradient once per drawing; stops are (offset, colour[, opacity])."""
    ids = p.__dict__.setdefault('gradient_ids', set())
    if gid in ids:
        return f'url(#{gid})'
    ids.add(gid)
    x2, y2 = (1, 0) if horizontal else (0, 1)
    extra = ' '.join(f'{n}="{v}"' for n, v in k.items())
    s = ''.join(f'<stop offset="{st[0]}" stop-color="{st[1]}" stop-opacity="{st[2] if len(st) > 2 else 1}"/>'
                for st in stops)
    p.raw(f'<linearGradient id="{gid}" x1="0" y1="0" x2="{x2}" y2="{y2}" {extra}>{s}</linearGradient>')
    return f'url(#{gid})'


def draw_bevel(p, x, y, w, h, bands):
    """Mitered bevel rings, outermost first; each band is (top-left colour, bottom-right colour), None skips a side.
    Square corners as in the original; the diagonal miters replace its odd corner pixels."""
    for i, (tl, br) in enumerate(bands):
        a, b, c, d = x + i, y + i, x + w - i, y + h - i
        sides = ((tl, f'M{a} {b}H{c}L{c - 1} {b + 1}H{a + 1}Z'), (tl, f'M{a} {b}L{a + 1} {b + 1}V{d - 1}L{a} {d}Z'),
                 (br, f'M{c} {b}V{d}L{c - 1} {d - 1}V{b + 1}Z'), (br, f'M{a} {d}H{c}L{c - 1} {d - 1}H{a + 1}Z'))
        for col, path in sides:
            if col:
                p.P(path, fill=col)


# ---------------------------------------------------------------- the window

class Enhancer(Pen):
    def __init__(self, text):
        super().__init__()
        self.t = text

    def frame(self):
        """Navy panel: the original's horizontal light ramps under a symmetric raised rim and an engraved inner groove."""
        R = self.R
        R(0, 0, W, H, fill=BODY)
        R(2, 2, 272, 10, fill='url(#title)')   # title band
        R(2, 12, 271, 10, fill='url(#sheen)')  # sheen above the first track
        R(2, 203, 271, 28, fill='url(#keys)')  # sheen behind the keys
        # rim: dark outline, then a mitered bevel lit on all four sides (bright top-left, soft bottom-right)
        self.P(f'M0 0H{W}V{H}H0Z M1 1V{H - 1}H{W - 1}V1Z', fill='#14131e', fill_rule='evenodd')
        for d, c in ((f'M1 1H{W - 1}L{W - 2} 2H2Z', '#7a7a90'), (f'M1 1L2 2V{H - 2}L1 {H - 1}Z', '#6c6c82'),
                     (f'M{W - 1} 1V{H - 1}L{W - 2} {H - 2}V2Z', '#45445f'), (f'M1 {H - 1}H{W - 1}L{W - 2} {H - 2}H2Z', '#3e3d58')):
            self.P(d, fill=c)
        self.R(2, 2, W - 4, 0.6, fill='#ffffff', opacity=0.08)
        # engraved groove around the panel: shadowed wall 2 px, lit wall 1 px beyond it, square corners as the original
        self.R(6.5, 14.5, 265, 215, fill='none', stroke='#6a6a80', stroke_width=1)
        self.R(5, 13, 265, 215, fill='none', stroke='#15141f', stroke_width=2)
        self.R(5.9, 13.9, 263.2, 213.2, fill='none', stroke='#25243a', stroke_width=0.5)

    def tracks(self):
        R = self.R
        shade = grad(self, 'wellv', [(0, '#05050b', .92), (.3, '#05050b', .25), (.55, '#05050b', 0), (.86, '#9898b0', 0),
                                     (1, '#9898b0', .6)])
        side = grad(self, 'wellh', [(0, '#05050b', .8), (.014, '#05050b', 0), (.985, '#8a8aa2', 0), (1, '#8a8aa2', .55)],
                    horizontal=True)
        for k in range(10):
            y = TRACK_Y0 + PITCH * k
            R(13, y, 249, 10, fill='url(#track)')
            R(13, y, 249, 10, fill=shade)
            R(13, y, 249, 10, fill=side)
            R(13.25, y + .25, 248.5, 9.5, fill='none', stroke='#0b0b14', stroke_width=.5, stroke_opacity=.8)
            self.label(k, y)

    def label(self, k, y):
        t = self.t.at(LABELS[k], FONT, LABEL_SIZE, LABEL_LEFT, y - LABEL_GAP)
        write(self, LABELS[k], t, FONT, '#000000', opacity=.55, transform='translate(.3 .45)')
        # all in Volume's bright green; the original dimmed every label but Volume (#00d600)
        write(self, LABELS[k], t, FONT, '#00ff00', stroke='#00ff00', stroke_width=.12)

    def bar(self, x0, x1, active):
        """A gold pin-stripe bar, columns x0..x1, rows 4..10: two gold rods in a dark slot, square-ended as the original."""
        w = x1 - x0 + 1
        n = 'a' if active else 'i'
        self.R(x0 - .4, 3.6, w + .8, 7.8, 0, fill='#7a7a92' if active else '#5a5a6c', opacity=.55)
        self.R(x0, 4, w, 7, 0, fill='#121219')
        rod = grad(self, f'rod{n}', [(0, '#6a4e1a'), (.28, '#f0cf7e'), (.45, '#fff8dc'), (.62, '#e6c068'), (1, '#5e4416')]
                   if active else [(0, '#2f2b22'), (.28, '#7c7156'), (.45, '#9a937c'), (.62, '#73684d'), (1, '#2c271c')])
        for ry in (4.85, 7.75):
            self.R(x0 + 1.3, ry, w - 2.6, 2.2, 0, fill=rod)

    def title_text(self, active):
        """The original's ENHANCER lettering (its size and spacing) with the version after it, centred where the
        original's was: MacAmp has an Enhancer of its own (alexrel/macamp#39). Returns the ink's left and right."""
        x0, y0, x1, y1 = TITLE_INK
        t = self.t.fit('ENHANCER', FONT_BOLD, y1 - y0, x0, x1, y1)
        a = self.t._probe(TITLE, FONT_BOLD, t['size'], t['ls'])
        width = a[2] - a[0]
        t['x'] = (x0 + x1) / 2 - width / 2 - a[0]
        write(self, TITLE, t, FONT_BOLD, '#000000', opacity=.75, transform='translate(.45 .55)')
        fill = '#8a8a9c'
        if active:  # white face shading to pale steel over the cap height
            self.raw(f'<linearGradient id="tt" gradientUnits="userSpaceOnUse" x1="0" y1="{y0}" x2="0" y2="{y1}">'
                     '<stop offset="0" stop-color="#ffffff"/><stop offset=".6" stop-color="#eef0f6"/>'
                     '<stop offset="1" stop-color="#c3c8d6"/></linearGradient>')
            fill = 'url(#tt)'
        write(self, TITLE, t, FONT_BOLD, fill)
        return t['x'] + a[0], t['x'] + a[2]

    def title_key(self, x, y, lit, active, face):
        """A title key of the Winamp Base HD skin (from macamp-skins' base-2.91-hd builder), scaled from its 9x9 cell to
        the original's 7x7. Pressed: a dark tile with a gold rim; inactive bar: dimmed."""
        pressed = active and not lit
        self.raw('<linearGradient id="boltX" x1="0" y1="0" x2="1" y2="1"><stop offset="0%" stop-color="#ffe98a"/>'
                 '<stop offset="45%" stop-color="#e89a20"/><stop offset="100%" stop-color="#8c4606"/></linearGradient>')
        self.raw(f'<g transform="translate({x} {y}) scale({7 / 9})" opacity="{1 if active else .64}">')
        if pressed:
            self.R(.56, .56, 7.88, 7.88, .7, fill='#211a13')
        self.raw(f'<g opacity="{.78 if pressed else 1}">')
        face()
        self.raw('</g>')
        if pressed:
            self.R(.63, .63, 7.74, 7.74, .72, fill='none', stroke='url(#boltX)', stroke_width=.71)
        self.raw('</g>')

    def close_face(self):
        """The gold X."""
        self.P('M2.57 2.56 6.43 6.44M6.43 2.56 2.57 6.44', stroke='#805417', stroke_width=1.54, stroke_linecap='round')
        self.P('M2.57 2.56 6.43 6.44M6.43 2.56 2.57 6.44', stroke='url(#boltX)', stroke_width=1.06, stroke_linecap='round')
        self.P('M2.56 2.32 6.43 6.2M6.42 2.32 2.57 6.2', stroke='#ffe692', stroke_width=.26, stroke_linecap='round')

    def minimize_face(self):
        """The gold bar over the silver one."""
        self.R(1.65, 1.72, 5.7, 2.46, .48, fill='url(#boltX)')
        silver = grad(self, 'silver', [(0, '#f0f6fa'), (.34, '#b2bfca'), (.68, '#768493'), (1, '#4a5767')])
        self.R(1.65, 4.82, 5.7, 2.46, .48, fill=silver)
        self.P('M2.04 5.15H6.96', stroke='#f4f8fd', stroke_opacity=.8, stroke_width=.26)

    def title(self, active=True, keys_lit=True):
        x0, x1 = self.title_text(active)
        self.bar(6, round(x0) - 15, active)     # the original's 14-point gaps either side of the title
        self.bar(round(x1) + 14, MINIMIZE[0] - 3, active)
        self.title_key(*MINIMIZE[:2], keys_lit, active, self.minimize_face)
        self.title_key(*CLOSE[:2], keys_lit, active, self.close_face)

    def button(self, name, x, label, pressed=False, led=None):
        """The original's Win95 key, 47 x 15, drawn as vectors: a sharp rectangle with a light grey face and its
        three-ring bevel (teal-grey and white lit edges, grey and blue-grey shaded ones). Pressed, the bevel inverts and
        the legend drops half a point; the lamp seat stays where it is."""
        y, w, h = BTN_Y, BTN_W, BTN_H
        face = grad(self, 'kface', [(0, '#c8c8c8'), (.5, '#c0c0c0'), (1, '#bababa')])
        self.R(x, y, w, h, fill=face)
        if pressed:
            draw_bevel(self, x, y, w, h, [('#406080', '#a0c0c0'), ('#808080', '#ffffff'), ('#a0c0c0', None)])
            self.R(x + 3, y + 3, w - 5, 1, fill='#000000', opacity=.06)  # soft shade under the sunk top edge
        else:
            draw_bevel(self, x, y, w, h, [('#a0c0c0', '#406080'), ('#ffffff', '#808080'), (None, '#a0c0c0')])
            self.R(x + 2, y + 2, w - 5, 3.5, fill='#ffffff', opacity=.1)  # faint sheen where the face meets the light
        if led:  # the original's seat: 5 x 4 at (+4, +4), dark top-left edge, pale blue bottom-right, 3 x 2 lens
            lx, ly = x + 4, y + 4
            self.R(lx, ly, 5, 4, fill='#d5def2')
            self.P(f'M{lx} {ly}H{lx + 5}L{lx + 4} {ly + 1}H{lx + 1}V{ly + 4}L{lx} {ly + 4}Z', fill='#4a5a6b')
            lens = grad(self, 'ledon', [(0, '#7dff5a'), (.5, '#00d600'), (1, '#00a800')]) if led == 'on' else \
                grad(self, 'ledoff', [(0, '#0c4204'), (1, '#16680a')])
            self.R(lx + 1, ly + 1, 3, 2, fill=lens)
            self.R(lx + 1.25, ly + 1.2, 1.4, .45, fill='#ffffff', opacity=.75 if led == 'on' else .22)  # lens catch light
        o = PRESS if pressed else 0
        x0, y0, x1, y1 = KEYS_INK[name]
        t = self.t.fit(label, FONT, 7, x0, x1, y0 + 7)
        t = dict(t, x=t['x'] + o, y=t['y'] + o)
        write(self, label, t, FONT, KEY_INK, stroke=KEY_INK, stroke_width=.14)

    def window(self, title=(True, True), leds='off', pressed=False):
        self.frame()
        self.tracks()
        self.title(*title)
        for name, x, label in BUTTONS:
            self.button(name, x, label, pressed, leds if name in ('power', 'boost') else None)
        return self


def thumb(text, label):
    """A slider thumb, 25 x 10, the original's sharp Win95 cap drawn as vectors: steel-blue face, white and pale lit
    edges, two dark rings at the bottom right. The number keeps the original's size but sits in the middle of the
    cap: the original's 1 stood 1.5 points left of it."""
    p = Pen()
    face = grad(p, 'tu', [(0, '#c6d6dd'), (1, '#b6c7cf')])
    p.R(0, 0, 25, 10, fill=face)
    draw_bevel(p, 0, 0, 25, 10, [('#adb5c6', '#4a5a6b'), ('#f9feff', '#7b8494'), (None, '#adb5c6')])
    p.R(2, 2, 20, 2, fill='#ffffff', opacity=.12)  # faint sheen under the lit edge
    x0, y0, x1, y1 = THUMBS_INK[label]
    centre, half = THUMB_W / 2, (x1 - x0) / 2
    t = text.fit(label, FONT, y1 - y0, centre - half, centre + half, y1) if len(label) > 1 else \
        text.centre(label, FONT, y1 - y0, centre, y1)
    write(p, label, t, FONT, KEY_INK, stroke=KEY_INK, stroke_width=.2)
    return render(THUMB_W, THUMB_H, '', p)


# ---------------------------------------------------------------- checks

def lettering_check(img):
    """Every label sits in its gap from the original's left edge, the title is centred on the original's, and every
    key legend keeps the original's ink box, within 0.5 px."""
    a = img.load()
    s = SCALE

    def bounds(box, pred):
        x0, y0, x1, y1 = box
        pts = [(x, y) for x in range(x0 * s, x1 * s) for y in range(y0 * s, y1 * s) if pred(a[x, y])]
        assert pts, box
        return (min(p[0] for p in pts) / s, min(p[1] for p in pts) / s, (max(p[0] for p in pts) + 1) / s,
                (max(p[1] for p in pts) + 1) / s)
    for k, name in enumerate(LABELS):
        y = TRACK_Y0 + PITCH * k
        r = bounds((12, y - 10, 140, y), lambda c: c[1] > 128 and c[0] < 110 and c[2] < 110)
        top = 15 if k == 0 else y - PITCH + 10  # the panel's frame, or the track above
        assert abs(r[0] - LABEL_LEFT) <= 0.5 and r[1] >= top + 0.25 and r[3] <= y - 0.25, \
            f'label {name} out of its gap: {r}'
    o = TITLE_INK
    r = bounds((60, 3, 215, 12), lambda c: sum(c[:3]) > 500 and abs(c[0] - c[2]) < 40)  # white lettering, not the rails
    assert abs((r[0] + r[2]) / 2 - (o[0] + o[2]) / 2) <= 0.5 and abs(r[1] - o[1]) <= 0.5 and abs(r[3] - o[3]) <= 0.5, \
        f'title {r}'
    for name, x, label in BUTTONS:
        lamp = name in ('power', 'boost')
        o = KEYS_INK[name]
        r = bounds((x + 11 if lamp else x + 2, BTN_Y + 3, x + BTN_W - 2, BTN_Y + 12), lambda c: sum(c[:3]) < 330)
        assert max(abs(r[i] - o[i]) for i in range(4)) <= 0.5, f'key {label} drifted: {r} vs {o}'


# ---------------------------------------------------------------- build

def build():
    (HERE / 'thumbs').mkdir(exist_ok=True)
    text = Fitter()

    def draw(**k):
        return render(W, H, RAMPS, Enhancer(text).window(**k))
    bg = draw()
    lit = draw(leds='on')
    down = draw(pressed=True)
    dim = draw(title=(False, False))
    shut = draw(title=(True, False))
    lettering_check(bg)

    # The sheet, 1x points; skin.json names these places
    sheet = Sheet(W, 276)
    sheet.put(0, 0, bg)
    sheet.put(0, 232, cut(dim, 0, 0, W, 14))  # title bar, inactive
    slots = iter([(0, 246), (47, 246), (94, 246), (141, 246), (188, 246), (0, 261), (47, 261)])
    for name in ('power', 'boost'):  # lamps on
        x = dict((n, x) for n, x, _ in BUTTONS)[name]
        sheet.put(*next(slots), cut(lit, x, BTN_Y, BTN_W, BTN_H))
    for name, x, _ in BUTTONS:  # pressed
        sheet.put(*next(slots), cut(down, x, BTN_Y, BTN_W, BTN_H))
    sheet.put(236, 246, cut(shut, *CLOSE))  # close and minimize keys, pressed
    sheet.put(244, 246, cut(shut, *MINIMIZE))  # (94, 261) stays clear: the invisible thumb
    img = sheet.img
    img.save(HERE / 'skin@4x.png', optimize=True)
    img.resize((W * 2, 276 * 2), Image.BOX).save(HERE / 'skin@2x.png', optimize=True)
    img.resize((W, 276), Image.BOX).save(HERE / 'skin.png', optimize=True)

    for label in ['OFF'] + [str(v) for v in range(1, 11)] + ['MAX']:
        thumb(text, label).save(HERE / 'thumbs' / f'{label.lower()}.png', optimize=True)


if __name__ == '__main__':
    build()
