"""Shared drawing kit for plug-in window skins (window.skin, plugins/SDK.md) built as editable FigCraft vectors.

One family look for MacAmp's own plug-ins: a graphite chassis with a pin-striped title bar and an amber-lit nameplate,
wells under smoked glass, keys with an amber LED. A skin's builder script draws its window with these pieces and calls
`build()`, which imports the preview and the sprite sheet into a new FigCraft tab, exports skin.png (1x) and
skin@2x.png, writes skin.json and saves the editable .figcraft next to the script.

FigCraft must run with local automation, the repository readable and the output (or --stage) folder writable:

  /Applications/FigCraft.app/Contents/MacOS/FigCraft --control 19876 \\
      --automation-read-root <repo> --automation-write-root <folder>
"""
import argparse
import base64
import json
import random
import shutil
import socket
import subprocess
from pathlib import Path

FONT = "DIN Condensed, Avenir Next Condensed, Helvetica Neue, sans-serif"
AMBER, AMBER_HOT, AMBER_DEEP = "#ffb224", "#ffe3a3", "#e86f00"
RED = "#ff3b2a"  # a REC lamp
LABEL, DIM = "#b9c0cb", "#646b76"
CLOSE_SIZE = 9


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
    <radialGradient id="redHalo" cx="0.5" cy="0.5" r="0.5">
      <stop offset="0%" stop-color="#ff2a1a" stop-opacity="0.6"/><stop offset="100%" stop-color="#ff2a1a" stop-opacity="0"/>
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
    <linearGradient id="lcd" x1="0" y1="0" x2="0" y2="1">
      <stop offset="0%" stop-color="#0b0905"/><stop offset="100%" stop-color="#17120a"/>
    </linearGradient>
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


def well(x, y, w, h, r=2.5, fill="plate"):
    """A recessed plate under smoked glass: dark rim above, a light lip below, a sheen across the top"""
    return "\n".join([
        f'<rect x="{f(x)}" y="{f(y)}" width="{f(w)}" height="{f(h)}" rx="{f(r)}" fill="url(#{fill})"/>',
        f'<rect x="{f(x + 0.5)}" y="{f(y + 0.5)}" width="{f(w - 1)}" height="{f(h - 1)}" rx="{f(r - 0.5)}" fill="none" stroke="#050607" stroke-width="1"/>',
        hline(x + r, y + 1, w - 2 * r, "#000000", 0.6, 0.5),
        hline(x + r, y + h, w - 2 * r, "#5a616b", 0.6, 0.55),
        f'<rect x="{f(x + 1)}" y="{f(y + 1)}" width="{f(w - 2)}" height="{f(h - 2)}" rx="{f(r - 1)}" fill="url(#glassSheen)"/>',
    ])


def key(x, y, w, h, label, on, size=5.6, red=False):
    """A dark key with an amber (or red, `red`) LED on the left; on: sunk, LED and label lit"""
    out = [f'<rect x="{f(x + 0.3)}" y="{f(y + 0.7)}" width="{f(w - 0.3)}" height="{f(h - 0.4)}" rx="2" fill="#000000" opacity="0.55"/>',
           f'<rect x="{f(x + 0.3)}" y="{f(y + 0.3)}" width="{f(w - 0.8)}" height="{f(h - 0.9)}" rx="2" fill="url(#{"keyPressed" if on else "key"})" stroke="#07080a" stroke-width="0.5"/>']
    if not on:
        out.append(hline(x + 2, y + 0.8, w - 4.5, "#ffffff", 0.4, 0.22))
    lx, ly = x + 5, y + h / 2 - 0.2
    if on:
        out.append(f'<circle cx="{f(lx)}" cy="{f(ly)}" r="3.2" fill="url(#{"redHalo" if red else "amberHalo"})"/>')
        out.append(f'<circle cx="{f(lx)}" cy="{f(ly)}" r="1.4" fill="{RED if red else AMBER}"/>')
        out.append(f'<circle cx="{f(lx - 0.35)}" cy="{f(ly - 0.4)}" r="0.5" fill="#fff6dc"/>')
        out.append(glow_text(x + 8 + (w - 9) / 2, y + h / 2 + size * 0.375, label, size, spacing=0.3, strength=0.8))
    else:
        out.append(f'<circle cx="{f(lx)}" cy="{f(ly)}" r="1.4" fill="{"#2e0f0b" if red else "#2e220d"}" stroke="#000000" stroke-width="0.3"/>')
        out.append(text(x + 8 + (w - 9) / 2, y + h / 2 + size * 0.375, label, size, LABEL, "middle", 0.3))
    return "\n".join(out)


def close_key(x, y, pressed):
    w = CLOSE_SIZE
    out = [f'<rect x="{f(x + 0.25)}" y="{f(y + 0.25)}" width="{f(w - 0.5)}" height="{f(w - 0.5)}" rx="1.2" '
           f'fill="url(#{"keyPressed" if pressed else "key"})" stroke="#07080a" stroke-width="0.5"/>']
    color = AMBER if pressed else LABEL
    out.append(f'<path d="M {f(x + 2.6)} {f(y + 2.6)} L {f(x + w - 2.6)} {f(y + w - 2.6)} M {f(x + w - 2.6)} {f(y + 2.6)} L {f(x + 2.6)} {f(y + w - 2.6)}" '
               f'stroke="{color}" stroke-width="1" stroke-linecap="round"/>')
    return "\n".join(out)


def close_rect(w):
    """Where chassis() puts the close key: the top right corner"""
    return (w - 13, 3, CLOSE_SIZE, CLOSE_SIZE)


def chassis(w, h, title, plate_w):
    """Brushed graphite, the title bar with its amber nameplate, the close key and the frame bevel"""
    out = [f'<rect x="0" y="0" width="{w}" height="{h}" fill="url(#chassis)"/>']
    rng = random.Random(1997)
    for _ in range(int(140 * w * h / (275 * 116))):
        y = rng.uniform(15, h - 2)
        x = rng.uniform(-40, w)
        out.append(hline(max(1.5, x), y, rng.uniform(30, 140), "#ffffff" if rng.random() < 0.5 else "#000000", 0.25, rng.uniform(0.03, 0.07)))
    plate_x = (w - plate_w) / 2
    close = close_rect(w)
    out.append(f'<rect x="1" y="1" width="{w - 2}" height="13" fill="url(#titlebar)"/>')
    for y in range(3, 12, 2):
        out.append(hline(4, y, plate_x - 7, "#ffffff", 0.5, 0.06))
        out.append(hline(plate_x + plate_w + 3, y, close[0] - 5 - (plate_x + plate_w + 3), "#ffffff", 0.5, 0.06))
    out.append(hline(1, 13.5, w - 2, "#ff9a00", 0.5, 0.45))
    out.append(hline(1, 14, w - 2, "#000000", 0.5, 0.6))
    out.append(f'<rect x="{f(plate_x)}" y="2" width="{f(plate_w)}" height="10" rx="2" fill="#0a0b0d" stroke="#000000" stroke-width="0.4"/>')
    out.append(hline(plate_x + 2, 11.6, plate_w - 4, "#5a616b", 0.4, 0.5))
    out.append(glow_text(w / 2, 9.6, title, 7.2, spacing=0.9))
    out.append(close_key(*close[:2], False))
    # frame: the same bevel all round, dark outline, light inside on top and left, darker on the far sides
    out.append(f'<rect x="0.5" y="0.5" width="{w - 1}" height="{h - 1}" fill="none" stroke="#050607" stroke-width="1"/>')
    out.append(hline(1, 15, w - 2, "#ffffff", 0.5, 0.14))
    out.append(vline(1, 15, h - 16, "#ffffff", 0.5, 0.10))
    out.append(vline(w - 1.5, 15, h - 16, "#ffffff", 0.5, 0.10))
    out.append(hline(1, h - 1.5, w - 2, "#ffffff", 0.5, 0.06))
    return "\n".join(out)


def svg(w, h, body):
    return f'<svg xmlns="http://www.w3.org/2000/svg" width="{w}" height="{h}" viewBox="0 0 {w} {h}">{defs()}\n{body}\n</svg>\n'


def skin_doc(title, size, controls):
    return {"version": 1, "image": "skin.png", "size": list(size), "background": [0, 0], "title": title, "controls": controls}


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


def build(name, here, size, sheet_h, preview_svg, sheet_svg, skin, doc=__doc__):
    """Command line of a skin builder: FigCraft tab with the preview and the sheet, PNG exports, skin.json, .figcraft"""
    parser = argparse.ArgumentParser(description=doc, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--port", type=int, default=19876)
    parser.add_argument("--preview", type=Path, help="also export the assembled window here (1x and 2x)")
    parser.add_argument("--stage", type=Path, help="FigCraft writes here (a write root it was started with), then the files are copied next to the script")
    args = parser.parse_args()
    stage = (args.stage or here).resolve()
    stage.mkdir(parents=True, exist_ok=True)

    def command(cmd, /, **params):
        return rpc(args.port, "engine.execute", command=cmd, params=params)

    subprocess.run(["osascript", "-e", 'tell application "System Events" to set frontmost of process "FigCraft" to true'], check=False)
    previous = rpc(args.port, "document.inspect").get("id")  # none when no tab is open
    command("file.new")
    current = rpc(args.port, "document.inspect")
    assert current["id"] != previous and not current["dirty"], "Expected a new FigCraft tab"
    command("page.setBackground", color="#1E1F29")
    w, h = size
    frames = {}
    for label, source, x in ((f"01. PREVIEW ({w}x{h})", preview_svg, 0), (f"02. SKIN SHEET ({w}x{sheet_h})", sheet_svg, w + 45)):
        fid = command("file.import", name=f"{label}.svg", data=base64.b64encode(source.encode()).decode(), x=x, y=0)["id"]
        command("node.set", id=fid, name=label, x=x, y=0)
        frames[label[:2]] = fid
    command("view.zoomFit")

    outputs = ["skin.png", "skin@2x.png", f"{name}.figcraft"]
    for scale, out in ((1, outputs[0]), (2, outputs[1])):
        command("file.export", ids=[frames["02"]], format="png", scale=scale, path=str(stage / out))
        subprocess.run(["optipng", "-quiet", "-o7", str(stage / out)], check=True)
    if args.preview:
        args.preview.mkdir(parents=True, exist_ok=True)
        for scale in (1, 2):
            command("file.export", ids=[frames["01"]], format="png", scale=scale, path=str(args.preview.resolve() / f"preview@{scale}x.png"))
    command("file.saveAs", path=str(stage / outputs[2]))
    command("file.close")  # a tab left open would block the next run's saveAs of the same file
    if stage != here.resolve():
        for out in outputs:
            shutil.copyfile(stage / out, here / out)
    (here / "skin.json").write_text(json.dumps(skin, indent=2) + "\n")
    print(f"{name}: skin.png, skin@2x.png, skin.json, {name}.figcraft")
