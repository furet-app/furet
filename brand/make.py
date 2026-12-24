"""Draws Furet's logo: a file list whose stepped-out row looks back at you.

Run from the repo root: python3 brand/make.py
Writes the SVG masters in brand/ and the Icon Composer layers in Apps/macOS/Furet.icon/Assets.
The mark is built from rounded bars and circles on a 256 grid, so it stays exact at any size;
the wordmark is Gabarito Bold, outlined once into brand/wordmark.path.
"""

import json
import subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
BRAND = ROOT / "brand"
ICON = ROOT / "Apps/macOS/Furet.icon/Assets"
WEBSITE = ROOT / "website"

GRAPHITE_LIGHT = "#3E4146"
GRAPHITE = "#1C1D20"
YELLOW = "#FFD04A"
INK = "#1C1D20"
NIGHT_LIGHT = "#2C2E31"
NIGHT = "#161718"
NIGHT_YELLOW = "#F5C33B"
NIGHT_ROWS = "#D5D8DC"
# The plain rows show the tile through them; the found row is solid.
ROWS_ON_TILE = 0.55
NIGHT_ROWS_ON_TILE = 0.45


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


def symbol(rows_fill, found_fill, small=False, rows_opacity=1):
    rows, found, eyes = (SMALL_ROWS, SMALL_FOUND, SMALL_EYES) if small else (ROWS, FOUND, EYES)
    opacity = f' fill-opacity="{rows_opacity:g}"' if rows_opacity < 1 else ""
    return (
        f'<path fill="{rows_fill}"{opacity} d="{rows_path(rows)}"/>'
        f'<path fill="{found_fill}" fill-rule="evenodd" d="{found_path(found, eyes)}"/>'
    )


def tile(top, bottom, inner, scale=0.78):
    """The mark on a rounded square, as the app icon reads outside macOS (web, README)."""
    t = f"translate(128 128) scale({scale}) translate(-128 -128)"
    gradient = (
        f'<defs><linearGradient id="tile" x1="0" y1="0" x2="0" y2="1">'
        f'<stop offset="0" stop-color="{top}"/><stop offset="1" stop-color="{bottom}"/></linearGradient></defs>'
    )
    return f'{gradient}<rect x="8" y="8" width="240" height="240" rx="56" fill="url(#tile)"/><g transform="{t}">{inner}</g>'


def light_tile(inner, scale=0.78):
    return tile(GRAPHITE_LIGHT, GRAPHITE, inner, scale)


def light_symbol(small=False):
    return symbol("#FFFFFF", YELLOW, small, ROWS_ON_TILE)


# Wordmark: "furet" in Gabarito Bold, outlined into brand/wordmark.path (font units, baseline 0).
WORD = (BRAND / "wordmark.path").read_text().splitlines()[-1]
WORD_LEFT, WORD_RIGHT, WORD_TOP, WORD_BOTTOM = 19.8, 2082.2, -695.1, 12.3
WORD_XH = 489


def word(fill, scale, x, baseline):
    """The wordmark scaled from font units, its left edge at x and its baseline at `baseline`."""
    t = f"translate({x - WORD_LEFT * scale:.2f} {baseline:g}) scale({scale:g})"
    return f'<path fill="{fill}" transform="{t}" d="{WORD}"/>'


WORDMARK_SCALE = 0.2
WORDMARK_PAD = 8
WORDMARK_SIZE = (
    (WORD_RIGHT - WORD_LEFT) * WORDMARK_SCALE + 2 * WORDMARK_PAD,
    (WORD_BOTTOM - WORD_TOP) * WORDMARK_SCALE + 2 * WORDMARK_PAD,
)


def wordmark(fill):
    return word(fill, WORDMARK_SCALE, WORDMARK_PAD, WORDMARK_PAD - WORD_TOP * WORDMARK_SCALE)


# In the lockup, the x-height is 35% of the tile and centred on it.
LOCKUP_SCALE = 84 / WORD_XH
LOCKUP_X = 284
LOCKUP_WIDTH = LOCKUP_X + (WORD_RIGHT - WORD_LEFT) * LOCKUP_SCALE + 8


def lockup(ink):
    return light_tile(light_symbol()) + word(ink, LOCKUP_SCALE, LOCKUP_X, 128 + 42)


def icon_layer(body):
    """An Icon Composer layer: the 256 mark scaled onto the 1024 canvas, about 62% of its width."""
    s = 3.45
    t = f"translate(512 512) scale({s}) translate(-128 -128)"
    return f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024" width="1024" height="1024"><g transform="{t}">{body}</g></svg>\n'


def srgb(hex_color, alpha=1):
    r, g, b = (int(hex_color[i : i + 2], 16) / 255 for i in (1, 3, 5))
    return f"srgb:{r:.5f},{g:.5f},{b:.5f},{alpha:.5f}"


def fills(light, dark):
    return [{"value": {"solid": srgb(*light)}}, {"appearance": "dark", "value": {"solid": srgb(*dark)}}]


def icon_json():
    """Icon Composer's description: a graphite tile, translucent rows, the found row solid yellow in front.
    In dark mode the tile goes darker and the rows dim."""
    down = {"start": {"x": 0.5, "y": 0}, "stop": {"x": 0.5, "y": 1}}
    group = lambda name, light, dark, shadow: {
        "layers": [{"fill-specializations": fills(light, dark), "glass": True, "image-name": f"{name}.svg", "name": name}],
        "shadow": {"kind": "neutral", "opacity": shadow},
        "translucency": {"enabled": True, "value": 0.2},
    }
    return {
        "fill-specializations": [
            {"value": {"linear-gradient": [srgb(GRAPHITE_LIGHT), srgb(GRAPHITE)], "orientation": down}},
            {"appearance": "dark", "value": {"linear-gradient": [srgb(NIGHT_LIGHT), srgb(NIGHT)], "orientation": down}},
        ],
        "groups": [
            group("found", (YELLOW,), (NIGHT_YELLOW,), 0.5),
            group("rows", ("#FFFFFF", ROWS_ON_TILE), (NIGHT_ROWS, NIGHT_ROWS_ON_TILE), 0.25),
        ],
        "supported-platforms": {"squares": ["macOS"]},
    }


def write(path, text):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text)
    print(path.relative_to(ROOT))


def main():
    write(BRAND / "furet-symbol.svg", svg((256, 256), symbol(INK, INK, rows_opacity=0.4), "Furet"))
    write(BRAND / "furet-symbol-black.svg", svg((256, 256), symbol("#000", "#000"), "Furet"))
    write(BRAND / "furet-symbol-white.svg", svg((256, 256), symbol("#fff", "#fff"), "Furet"))
    write(BRAND / "furet-icon.svg", svg((256, 256), light_tile(light_symbol()), "Furet"))
    write(BRAND / "furet-icon-dark.svg", svg((256, 256), tile(NIGHT_LIGHT, NIGHT, symbol(NIGHT_ROWS, NIGHT_YELLOW, rows_opacity=NIGHT_ROWS_ON_TILE)), "Furet"))
    write(BRAND / "furet-icon-small.svg", svg((256, 256), light_tile(light_symbol(small=True), 0.86), "Furet"))
    write(BRAND / "furet-wordmark.svg", svg(WORDMARK_SIZE, wordmark(INK), "Furet"))
    write(BRAND / "furet-wordmark-white.svg", svg(WORDMARK_SIZE, wordmark("#fff"), "Furet"))
    write(BRAND / "furet-logo.svg", svg((LOCKUP_WIDTH, 256), lockup(INK), "Furet"))
    write(BRAND / "furet-logo-white.svg", svg((LOCKUP_WIDTH, 256), lockup("#fff"), "Furet"))
    for name in ("furet-icon.svg", "furet-logo.svg", "furet-logo-white.svg"):
        write(WEBSITE / "src/assets" / name, (BRAND / name).read_text())
    write(WEBSITE / "public/favicon.svg", (BRAND / "furet-icon-small.svg").read_text())
    rows = f'<path fill="#000" d="{rows_path(ROWS)}"/>'
    found = f'<path fill="#000" fill-rule="evenodd" d="{found_path(FOUND, EYES)}"/>'
    write(ICON / "rows.svg", icon_layer(rows))
    write(ICON / "found.svg", icon_layer(found))
    write(ICON.parent / "icon.json", json.dumps(icon_json(), indent=2) + "\n")
    # The icon as macOS draws it, glass included, for the website and press.
    developer = subprocess.run(["xcode-select", "-p"], capture_output=True, text=True).stdout.strip()
    ictool = Path(developer).parent / "Applications/Icon Composer.app/Contents/Executables/ictool"
    png = BRAND / "furet-icon-macos.png"
    subprocess.run(
        [ictool, ICON.parent, "--export-image", "--output-file", png, "--platform", "macOS", "--rendition", "Default",
         "--width", "1024", "--height", "1024", "--scale", "1"],
        check=True, capture_output=True,
    )
    print(png.relative_to(ROOT))


if __name__ == "__main__":
    main()
