"""The Dew mark: each app icon's art (its sun and glass wave) without the rounded-square tile, in its Light and Dark looks.

Shown where a page has no favicon of its own (`DewMark`, `DewMarkImage`). Writes
`Sources/DewCore/DesignSystem/Resources/DesignSystem.xcassets/Dew mark/dew_mark[_<icon>][_small].imageset`.

How: the art's shape is the icon's own layers (the Icon Composer files' `sun` and `water` PNGs, placed as their icon.json
says: scale 1.5 about the centre, 28 pt down), and its colours are the rendered tiles (`Logo icon/logo_icon*.imageset`),
which carry the glass as Icon Composer draws it. Inside the shape, the tile's flat colour is taken back out of the edge
pixels, so no tile colour fringes the art. The glass wave keeps the colour it shows on its tile (Luna's is pink).

Run after an icon or a tile changes: `python3 scripts/dew-mark-art.py` (needs Pillow and numpy).
"""
import json
import sys
from pathlib import Path

import numpy as np
from PIL import Image

ROOT = Path(__file__).resolve().parent.parent
CATALOG = ROOT / "Sources/DewCore/DesignSystem/Resources/DesignSystem.xcassets"
TILES = CATALOG / "Logo icon"
OUT = CATALOG / "Dew mark"
# Dew's own icon is AppIcon.icon; the four alternates' layers are in the iOS app's icon set (the same art as the Mac's tiles),
# which only Dew's own build has. A checkout without it redraws Dew's mark and keeps the alternates' pictures as they are.
# The iOS app's resources, in Private/ or at the top of the checkout: its folder is found by what it holds.
IOS_RESOURCES = next((icon.parent for pattern in ("Private/*/App/Resources/AppIcon-Luna.icon",
                                                  "*/App/Resources/AppIcon-Luna.icon")
                      for icon in sorted(ROOT.glob(pattern))), ROOT / "Private/ios")
ICONS = {
    "dew": (ROOT / "Sources/DewApp/Resources/AppIcon.icon", "sun-light.png"),
    "luna": (IOS_RESOURCES / "AppIcon-Luna.icon", "sun.png"),
    "nebula": (IOS_RESOURCES / "AppIcon-Nebula.icon", "sun.png"),
    "neptune": (IOS_RESOURCES / "AppIcon-Neptune.icon", "sun.png"),
    "mars": (IOS_RESOURCES / "AppIcon-Mars.icon", "sun.png"),
}
TILE = 512  # the tiles' pixels: the icon's 1024 grid at half
# Layers: 1024 px, drawn at 1.5x about the centre and 28 pt down, on a tile half that size.
LAYER_SCALE, LAYER_DOWN = 0.75, 14
CROP = (74, 96, 438, 460)  # the art's box on the tile (sun and wave together), square
SIZES = {"": 96, "_small": 18}  # points: the big picture (Sign in, 44 pt; up to 96 pt) and the one drawn for a 15-18 pt row


def layer_alpha(path):
    alpha = Image.open(path).convert("RGBA").split()[3]
    side = round(1024 * LAYER_SCALE)
    alpha = alpha.resize((side, side), Image.LANCZOS)
    canvas = Image.new("L", (TILE, TILE), 0)
    offset = TILE // 2 - side // 2
    canvas.paste(alpha, (offset, offset + LAYER_DOWN))
    return np.asarray(canvas, dtype=float) / 255


def art(tile_path, shape):
    tile = np.asarray(Image.open(tile_path).convert("RGB"), dtype=float)
    fill = tile[TILE // 2, 40]  # the tile's flat colour, left of the art
    a = shape[..., None]
    colour = np.clip((tile - (1 - a) * fill) / np.maximum(a, 1e-3), 0, 255)
    pixels = np.dstack([colour, shape * 255]).round().astype(np.uint8)
    return Image.fromarray(pixels, "RGBA").crop(CROP)


def main():
    # Checked before anything is written: an icon whose art isn't in this checkout keeps the pictures it has.
    present = {icon: art_of for icon, art_of in ICONS.items() if art_of[0].is_dir()}
    if "dew" not in present:
        sys.exit(f"dew-mark-art: {ICONS['dew'][0].relative_to(ROOT)} is missing")
    for icon in [name for name in ICONS if name not in present]:
        print(f"dew-mark-art: the {icon} icon's art isn't in this checkout ({ICONS[icon][0].relative_to(ROOT)}): its mark "
              "keeps the pictures it has", file=sys.stderr)
    OUT.mkdir(parents=True, exist_ok=True)
    (OUT / "Contents.json").write_text(json.dumps({"info": {"author": "xcode", "version": 1}}, indent=2) + "\n")
    for icon, (folder, sun) in present.items():
        shape = 1 - (1 - layer_alpha(folder / "Assets" / sun)) * (1 - layer_alpha(folder / "Assets/water.png"))
        tile_name = "logo_icon" if icon == "dew" else f"logo_icon_{icon}"
        looks = {look: art(TILES / f"{tile_name}.imageset/{tile_name}{suffix}.png", shape)
                 for look, suffix in (("light", ""), ("dark", "_dark"))}
        for size_suffix, points in SIZES.items():
            name = ("dew_mark" if icon == "dew" else f"dew_mark_{icon}") + size_suffix
            folder_out = OUT / f"{name}.imageset"
            folder_out.mkdir(exist_ok=True)
            for old in folder_out.glob("*.png"):
                old.unlink()
            images = []
            for scale in (1, 2):
                for look, picture in looks.items():
                    file = f"{name}_{look}@{scale}x.png"
                    picture.resize((points * scale, points * scale), Image.LANCZOS).save(folder_out / file, optimize=True)
                    entry = {"filename": file, "idiom": "universal", "scale": f"{scale}x"}
                    if look == "dark":
                        entry = {"appearances": [{"appearance": "luminosity", "value": "dark"}], **entry}
                    images.append(entry)
            contents = {"images": images, "info": {"author": "xcode", "version": 1}}
            (folder_out / "Contents.json").write_text(json.dumps(contents, indent=2) + "\n")


if __name__ == "__main__":
    main()
