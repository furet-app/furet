# Furet's logo

The mark is a file list: plain rows, and one row found and pulled out, with a ferret's two eyes in it.

`python3 brand/make.py` draws every file here and the app icon (`Apps/macOS/Furet.icon`, Icon Composer's format) from the same geometry: change the drawing there, never in the SVGs. `furet-icon-macos.png` is the icon as macOS renders it, glass included, taken from a built app.

## Files

| File | Use |
|---|---|
| `furet-logo.svg` | Icon and wordmark side by side: the default, on light backgrounds |
| `furet-icon.svg` | The icon outside macOS: web, social avatars, documents |
| `furet-icon-dark.svg` | The same on dark backgrounds |
| `furet-icon-small.svg` | Three rows instead of four, for 32 px and below (favicons) |
| `furet-symbol.svg` | The rows without the tile, in colour |
| `furet-symbol-black.svg`, `-white.svg` | One colour, for print, stamps and photos |
| `furet-wordmark.svg`, `-white.svg` | The name alone, when the icon already shows nearby |
| `furet-icon-macos.png` | The macOS icon at 1024 px, for the website and press |

## Colours

| Name | Hex | Use |
|---|---|---|
| Paper | `#F6F1E9` | Tile, light backgrounds |
| Stone | `#D8D0C3` | The plain rows |
| Cinnamon | `#D9642B` | The found row: the only accent |
| Ink | `#2A2421` | Wordmark, text |
| Night | `#1F1C1A` | Dark tile |
| Night stone | `#4A443E` | Rows on dark |
| Night cinnamon | `#E8763C` | Found row on dark |

## Rules

- Clear space around the logo: the height of the found row on every side.
- Smallest sizes: the icon at 16 px (use `furet-icon-small.svg` up to 32 px), the logo at 24 px high.
- Cinnamon goes on the found row only; the other rows never take a colour.
- Don't stretch, rotate, outline or shadow the mark, and don't set the wordmark in a font: it is drawn.
