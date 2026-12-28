#!/usr/bin/env python3
# Builds MacAmp/AppIcon.icon, the layered Icon Composer app icon used on macOS 26+ (Light, Dark, Clear, Tinted).
#
#   python3 scripts/build_app_icon.py           # writes MacAmp/AppIcon.icon
#   python3 scripts/build_app_icon.py --check   # fails if the committed AppIcon.icon differs from a fresh build
#
# Input:  scripts/app_icon/Winamp_2014.svg — the Winamp 2014 bolt from Wikimedia Commons
#         (https://commons.wikimedia.org/wiki/File:Winamp_2014.svg, public domain, trademarked), already split by face.
# Output: MacAmp/AppIcon.icon/{icon.json, Assets/1-sides.svg, 2-edges.svg, 3-top.svg, 4-crease.svg}.
#         The bolt keeps the size and position of MacAmp/Assets.xcassets/AppIcon.appiconset. Xcode also renders the
#         macOS 14-15 icon from AppIcon.icon, so the appiconset is not what older systems show. Preview the result with Xcode's ictool, e.g.
#         ".../Icon Composer.app/Contents/Executables/ictool" MacAmp/AppIcon.icon --export-image --output-file x.png
#           --platform macOS --rendition Dark --width 1024 --height 1024 --scale 1
import json
import re
import sys
from pathlib import Path
from typing import Any

Shape = tuple[str, str]  # (tag, attributes without fill)

ROOT = Path(__file__).resolve().parent.parent
SOURCE = ROOT / "scripts/app_icon/Winamp_2014.svg"
OUTPUT = ROOT / "MacAmp/AppIcon.icon"

# The bolt's bounding box in the source's 1568 canvas. Icon Composer's 1024 canvas is the squircle itself, so the
# bolt's 557 px height inside the old icon's 824 px squircle becomes 557 * 1024 / 824 ≈ 692, centred.
X0, X1, Y0, Y1 = 310.5, 1264.6, 219.3, 1341.6
SCALE = 692 / (Y1 - Y0)
TRANSFORM = f"translate(512 512) scale({SCALE:.5f}) translate({-(X0 + X1) / 2:.2f} {-(Y0 + Y1) / 2:.2f})"

# Face colours as in the source SVG (with no specular highlight they match the old icon, also in the macOS 14-15
# fallback Xcode renders from AppIcon.icon), and the greys that keep the bolt three-dimensional when tinted.
SIDES, EDGES, TOP = "#FDA819", "#F28A00", "#F2BA58"
TINT = {"1-sides": "#D0D0D0", "2-edges": "#A8A8A8", "3-top": "#FFFFFF", "4-crease": "#A8A8A8"}


def shapes(svg: str) -> list[tuple[str, str, str]]:
    """(tag, source fill, other attributes) for every shape, in document order."""
    out: list[tuple[str, str, str]] = []
    for match in re.finditer(r"<(path|polygon|rect)\b([^>]*)/>", svg, re.DOTALL):
        tag, attrs = match.group(1), match.group(2)
        fill = re.search(r'fill="(#[0-9A-F]{6})"', attrs)
        assert fill, f"shape without a hex fill: {tag}"
        out.append((tag, fill.group(1), " ".join(re.sub(r'\s*fill="[^"]*"', "", attrs).split())))
    # Background rect, diamond, 3 sides, edge rect, edge polygon, top face, crease.
    assert len(out) == 9, f"unexpected source SVG: {len(out)} shapes"
    return out


def layers(svg: str) -> dict[str, tuple[str, list[Shape]]]:
    """Layer name -> (colour, shapes), bottom to top."""
    all_shapes = shapes(svg)

    def by_fill(fill: str) -> list[Shape]:
        return [(t, a) for t, f, a in all_shapes if f == fill]

    edges = by_fill("#F28A00")
    assert len(edges) == 3 and by_fill("#FDA819") and by_fill("#F2BA58"), "unexpected source colours"
    return {
        "1-sides": (SIDES, by_fill("#FDA819")),
        "2-edges": (EDGES, edges[:2]),
        "3-top": (TOP, by_fill("#F2BA58")),
        "4-crease": (EDGES, edges[2:]),
    }


def layer_svg(name: str, colour: str, items: list[Shape]) -> str:
    # The two lower layers bleed a little under the ones above so no hairline seam shows where faces meet.
    bleed = f' stroke="{colour}" stroke-width="6" stroke-linejoin="round"' if name < "3" else ""
    body = "".join(f'<{tag} fill="{colour}"{bleed} {attrs}/>' for tag, attrs in items)
    return ('<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024">'
            f'<g transform="{TRANSFORM}">{body}</g></svg>\n')


def srgb(hex_colour: str) -> str:
    r, g, b = (int(hex_colour[i:i + 2], 16) / 255 for i in (1, 3, 5))
    return f"srgb:{r:.5f},{g:.5f},{b:.5f},1.00000"


def gradient(top: str, bottom: str) -> dict[str, Any]:
    return {"linear-gradient": [srgb(top), srgb(bottom)],
            "orientation": {"start": {"x": 0.5, "y": 0}, "stop": {"x": 0.5, "y": 1}}}


def icon_json(names_colours: list[tuple[str, str]]) -> dict[str, Any]:
    return {
        # White as before; graphite in Dark. Clear and Tinted are derived by the system.
        "fill-specializations": [
            {"value": gradient("#FFFFFF", "#F4F4F4")},
            {"appearance": "dark", "value": gradient("#3A3A3C", "#1C1C1E")},
        ],
        "groups": [{
            "name": "bolt",
            # Icon Composer lists layers top first.
            "layers": [{"name": name, "image-name": f"{name}.svg", "fill-specializations": [
                {"value": {"solid": srgb(colour)}},
                {"appearance": "dark", "value": {"solid": srgb(colour)}},
                {"appearance": "tinted", "value": {"solid": srgb(TINT[name])}},
            ]} for name, colour in reversed(names_colours)],
            "lighting": "combined",
            "specular": False,
            "shadow": {"kind": "neutral", "opacity": 0.5},
            # Opaque, so the oranges stay those of the old icon.
            "translucency": {"enabled": False, "value": 0.2},
        }],
        "supported-platforms": {"squares": ["macOS"]},
    }


def build() -> dict[str, str]:
    """Relative path -> file contents of the whole AppIcon.icon."""
    built = layers(SOURCE.read_text())
    files = {f"Assets/{name}.svg": layer_svg(name, colour, items) for name, (colour, items) in built.items()}
    files["icon.json"] = json.dumps(icon_json([(n, c) for n, (c, _) in built.items()]), indent=2) + "\n"
    return files


def main() -> None:
    files = build()
    if "--check" in sys.argv:
        stale = [p for p, text in files.items()
                 if not (OUTPUT / p).is_file() or (OUTPUT / p).read_text() != text]
        extra = [str(p.relative_to(OUTPUT)) for p in OUTPUT.rglob("*") if p.is_file()
                 and str(p.relative_to(OUTPUT)) not in files]
        if stale or extra:
            sys.exit(f"AppIcon.icon is out of date: {stale + extra}; run scripts/build_app_icon.py")
        print("AppIcon.icon is up to date")
        return
    for path, text in files.items():
        (OUTPUT / path).parent.mkdir(parents=True, exist_ok=True)
        (OUTPUT / path).write_text(text)
    print(f"wrote {OUTPUT.relative_to(ROOT)} ({len(files)} files)")


if __name__ == "__main__":
    main()
