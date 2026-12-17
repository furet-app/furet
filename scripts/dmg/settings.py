# dmgbuild settings for Furet's disk image, run from the repository's root by scripts/release.sh
# with -D app=<path to Furet.app>. Icon locations are icon centers, in points from the window's
# top left corner: they match the arrow drawn in background.png (640x400, and its @2x).
import os.path

app = defines["app"]  # noqa: F821, set by dmgbuild
name = os.path.basename(app)

files = [app]
symlinks = {"Applications": "/Applications"}
background = "scripts/dmg/background.png"

format = "UDZO"
filesystem = "HFS+"
window_rect = ((200, 140), (640, 400))
icon_size = 128
text_size = 13
icon_locations = {name: (160, 140), "Applications": (480, 140)}
