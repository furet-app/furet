# Furet's logo

The mark is a file list: plain rows, and one row found and pulled out, with a ferret's two eyes in it.

`python3 brand/make.py` draws every file here and the app icon (`Apps/macOS/Furet.icon`, Icon Composer's format) from the same geometry: change the drawing there, never in the SVGs. It also exports `furet-icon-macos.png`, the icon as macOS draws it, glass included, with Xcode's `ictool`, and copies the logo, the icon and the favicon into `website/`. The website's PNG icons and `og.png` are drawn from these files by hand: redo them when the logo changes.

The wordmark is "furet" in [Gabarito](https://fonts.google.com/specimen/Gabarito) Bold (SIL Open Font License), kerned and outlined once into `wordmark.path`, so no file needs the font.

## Files

| File | Use |
|---|---|
| `furet-logo.svg` | Icon and wordmark side by side: the default, on light backgrounds |
| `furet-logo-white.svg` | The same on dark backgrounds |
| `furet-icon.svg` | The icon outside macOS: web, social avatars, documents |
| `furet-icon-dark.svg` | The icon as macOS shows it in dark mode |
| `furet-icon-small.svg` | Three rows instead of four, for 32 px and below (favicons) |
| `furet-symbol.svg` | The rows without the tile, in ink |
| `furet-symbol-black.svg`, `-white.svg` | One colour, for print, stamps and photos |
| `furet-wordmark.svg`, `-white.svg` | The name alone, when the icon already shows nearby |
| `furet-icon-macos.png` | The macOS icon at 1024 px, for the website and press |

## Colours

| Name | Hex | Use |
|---|---|---|
| Yellow | `#FFD04A` | The found row, and what was found: the one accent |
| Graphite | `#3E4146` to `#1C1D20` | The tile's gradient, top to bottom |
| White | `#FFFFFF` | The other rows on the tile, at 55% |
| Ink | `#1C1D20` | Wordmark, text, text on yellow |
| Night | `#2C2E31` to `#161718` | The tile in dark mode |
| Night yellow | `#F5C33B` | The found row in dark mode |
| Night rows | `#D5D8DC` | The other rows in dark mode, at 45% |

## Rules

- Clear space around the logo: the height of the found row on every side.
- Smallest sizes: the icon at 16 px (use `furet-icon-small.svg` up to 32 px), the logo at 24 px high.
- The found row is the only solid one; the other rows stay see-through.
- Don't stretch, rotate, outline or shadow the mark, and don't retype the wordmark: use the files.
