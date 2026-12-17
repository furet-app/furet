"""Draws Furet's logo: a file list whose stepped-out row looks back at you.

Run from the repo root: python3 brand/make.py
Writes the SVG masters in brand/ and the Icon Composer layers in Apps/macOS/Furet.icon/Assets.
Everything is built from rounded bars and circles on a 256 grid, so it stays exact at any size.
"""

import json
import math
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
BRAND = ROOT / "brand"
ICON = ROOT / "Apps/macOS/Furet.icon/Assets"

PAPER = "#F6F1E9"
STONE = "#D8D0C3"
CINNAMON = "#D9642B"
INK = "#2A2421"
NIGHT = "#1F1C1A"
NIGHT_STONE = "#4A443E"
NIGHT_CINNAMON = "#E8763C"


def bar(x, y, w, h):
    """A horizontal bar with round ends."""
    r = h / 2
    return f"M{x + r:g} {y:g}H{x + w - r:g}A{r:g} {r:g} 0 0 1 {x + w - r:g} {y + h:g}H{x + r:g}A{r:g} {r:g} 0 0 1 {x + r:g} {y:g}Z"


def circle(cx, cy, r):
    """Counter-clockwise, so it cuts a hole in a clockwise shape."""
    return f"M{cx + r:g} {cy:g}A{r:g} {r:g} 0 1 0 {cx - r:g} {cy:g}A{r:g} {r:g} 0 1 0 {cx + r:g} {cy:g}Z"


# The mark on its 256 grid: three rows, and the found one, indented like an expanded folder.
ROWS = [(36, 38, 136, 28), (36, 82, 104, 28), (36, 186, 120, 28)]
FOUND = (68, 126, 152, 44)
EYES = [(178, 148, 8), (201, 148, 8)]

# Below 48 px: fewer, thicker rows and bigger eyes.
SMALL_ROWS = [(28, 38, 148, 40), (28, 178, 128, 40)]
SMALL_FOUND = (60, 98, 168, 60)
SMALL_EYES = [(176, 128, 11), (206, 128, 11)]


def rows_path(rows):
    return "".join(bar(*r) for r in rows)


def found_path(found, eyes):
    return bar(*found) + "".join(circle(*e) for e in eyes)


def svg(view, body, title):
    w, h = view
    return (
        f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {w:g} {h:g}" width="{w:g}" height="{h:g}" '
        f'role="img" aria-labelledby="title"><title id="title">{title}</title>{body}</svg>\n'
    )


def symbol(rows_fill, found_fill, small=False):
    rows, found, eyes = (SMALL_ROWS, SMALL_FOUND, SMALL_EYES) if small else (ROWS, FOUND, EYES)
    return (
        f'<path fill="{rows_fill}" d="{rows_path(rows)}"/>'
        f'<path fill="{found_fill}" fill-rule="evenodd" d="{found_path(found, eyes)}"/>'
    )


def tile(fill, inner, scale=0.78):
    """The mark on a rounded square, as the app icon reads outside macOS (web, README)."""
    t = f"translate(128 128) scale({scale}) translate(-128 -128)"
    return f'<rect x="8" y="8" width="240" height="240" rx="56" fill="{fill}"/><g transform="{t}">{inner}</g>'


# Wordmark: lowercase monoline letters with round ends, as heavy as the rows, built from
# segments and arcs so the master holds no text and no strokes.
WEIGHT = 26
H = WEIGHT / 2


def seg(x1, y1, x2, y2):
    dx, dy = x2 - x1, y2 - y1
    n = math.hypot(dx, dy)
    nx, ny = -dy / n * H, dx / n * H
    return (
        f"M{x1 + nx:.2f} {y1 + ny:.2f}L{x2 + nx:.2f} {y2 + ny:.2f}"
        f"A{H} {H} 0 0 0 {x2 - nx:.2f} {y2 - ny:.2f}L{x1 - nx:.2f} {y1 - ny:.2f}"
        f"A{H} {H} 0 0 0 {x1 + nx:.2f} {y1 + ny:.2f}Z"
    )


def arc(cx, cy, r, a1, a2):
    """A stroke along the circle from angle a1 to a2 (degrees, clockwise on screen), round ends."""
    span = (a2 - a1) % 360
    large = 1 if span > 180 else 0

    def p(rad, a):
        t = math.radians(a)
        return cx + rad * math.cos(t), cy + rad * math.sin(t)

    o1, o2 = p(r + H, a1), p(r + H, a2)
    i1, i2 = p(r - H, a1), p(r - H, a2)
    return (
        f"M{o1[0]:.2f} {o1[1]:.2f}A{r + H} {r + H} 0 {large} 1 {o2[0]:.2f} {o2[1]:.2f}"
        f"A{H} {H} 0 0 1 {i2[0]:.2f} {i2[1]:.2f}"
        f"A{r - H} {r - H} 0 {large} 0 {i1[0]:.2f} {i1[1]:.2f}"
        f"A{H} {H} 0 0 1 {o1[0]:.2f} {o1[1]:.2f}Z"
    )


BASE, XH, ASC = 200, 92, 44  # baseline, x-height and ascender lines


def wordmark_paths():
    parts = []
    # f
    x = 30
    parts += [seg(x, BASE, x, 82), arc(x + 34, 82, 34, 180, 270), seg(x + 34, 48, x + 46, 48), seg(x - 16, XH + 10, x + 40, XH + 10)]
    # u
    x = 104
    parts += [seg(x, XH, x, 150), arc(x + 42, 150, 42, 0, 180), seg(x + 84, XH, x + 84, BASE)]
    # r
    x = 224
    parts += [seg(x, XH, x, BASE), arc(x + 50, XH + 50, 50, 180, 270), seg(x + 50, XH, x + 60, XH)]
    # e
    cx = 356
    r = 54
    cy = (XH + BASE) / 2
    parts += [seg(cx - r, cy, cx + r, cy), arc(cx, cy, r, 45, 0)]
    # t
    x = 458
    parts += [seg(x, 56, x, 166), arc(x + 34, 166, 34, 90, 180), seg(x + 34, BASE, x + 44, BASE), seg(x - 22, XH + 10, x + 40, XH + 10)]
    return parts


WORDMARK_WIDTH = 516


def wordmark(fill):
    return "".join(f'<path fill="{fill}" d="{p}"/>' for p in wordmark_paths())


LOCKUP_SCALE = 0.7


def lockup(rows_fill, found_fill, ink):
    """Icon tile, then the wordmark on the same baseline height."""
    t = f"translate(292 {128 - LOCKUP_SCALE * (XH + BASE) / 2:g}) scale({LOCKUP_SCALE})"
    return tile(PAPER, symbol(rows_fill, found_fill)) + f'<g transform="{t}">{wordmark(ink)}</g>'


def icon_layer(body):
    """An Icon Composer layer: the 256 mark scaled onto the 1024 canvas, about 62% of its width."""
    s = 3.45
    t = f"translate(512 512) scale({s}) translate(-128 -128)"
    return f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024" width="1024" height="1024"><g transform="{t}">{body}</g></svg>\n'


def srgb(hex_color):
    r, g, b = (int(hex_color[i : i + 2], 16) / 255 for i in (1, 3, 5))
    return f"srgb:{r:.5f},{g:.5f},{b:.5f},1.00000"


def fills(light, dark):
    return [{"value": {"solid": srgb(light)}}, {"appearance": "dark", "value": {"solid": srgb(dark)}}]


def icon_json():
    """Icon Composer's description: a paper tile, the rows behind, the found row in front."""
    down = {"start": {"x": 0.5, "y": 0}, "stop": {"x": 0.5, "y": 1}}
    group = lambda name, light, dark, opacity: {
        "layers": [{"fill-specializations": fills(light, dark), "glass": True, "image-name": f"{name}.svg", "name": name}],
        "shadow": {"kind": "neutral", "opacity": opacity},
        "translucency": {"enabled": True, "value": 0.2},
    }
    return {
        "fill-specializations": [
            {"value": {"linear-gradient": [srgb("#FAF6EF"), srgb("#EFE7DB")], "orientation": down}},
            {"appearance": "dark", "value": {"linear-gradient": [srgb("#2A2623"), srgb("#171513")], "orientation": down}},
        ],
        "groups": [
            group("found", CINNAMON, NIGHT_CINNAMON, 0.5),
            group("rows", STONE, NIGHT_STONE, 0.25),
        ],
        "supported-platforms": {"squares": ["macOS"]},
    }


def write(path, text):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text)
    print(path.relative_to(ROOT))


def main():
    write(BRAND / "furet-symbol.svg", svg((256, 256), symbol(STONE, CINNAMON), "Furet"))
    write(BRAND / "furet-symbol-black.svg", svg((256, 256), symbol("#000", "#000"), "Furet"))
    write(BRAND / "furet-symbol-white.svg", svg((256, 256), symbol("#fff", "#fff"), "Furet"))
    write(BRAND / "furet-icon.svg", svg((256, 256), tile(PAPER, symbol(STONE, CINNAMON)), "Furet"))
    write(BRAND / "furet-icon-dark.svg", svg((256, 256), tile(NIGHT, symbol(NIGHT_STONE, NIGHT_CINNAMON)), "Furet"))
    write(BRAND / "furet-icon-small.svg", svg((256, 256), tile(PAPER, symbol(STONE, CINNAMON, small=True), 0.86), "Furet"))
    write(BRAND / "furet-wordmark.svg", svg((WORDMARK_WIDTH, 256), wordmark(INK), "Furet"))
    write(BRAND / "furet-wordmark-white.svg", svg((WORDMARK_WIDTH, 256), wordmark("#fff"), "Furet"))
    write(BRAND / "furet-logo.svg", svg((292 + WORDMARK_WIDTH * LOCKUP_SCALE + 8, 256), lockup(STONE, CINNAMON, INK), "Furet"))
    rows = f'<path fill="#000" d="{rows_path(ROWS)}"/>'
    found = f'<path fill="#000" fill-rule="evenodd" d="{found_path(FOUND, EYES)}"/>'
    write(ICON / "rows.svg", icon_layer(rows))
    write(ICON / "found.svg", icon_layer(found))
    write(ICON.parent / "icon.json", json.dumps(icon_json(), indent=2) + "\n")


if __name__ == "__main__":
    main()
