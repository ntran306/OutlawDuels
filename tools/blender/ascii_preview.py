"""Prints PNG pictures as text in the CI log, so a shape can be checked without opening the
artifact (docs/AIM_AND_VISUALS.md §7.1). Needs Pillow.

    python3 tools/blender/ascii_preview.py build/models/*.png
"""

import sys

from PIL import Image

COLUMNS = 48

for path in sys.argv[1:]:
    image = Image.open(path).convert("RGBA")
    rows = max(1, int(COLUMNS * image.height / image.width / 2))
    small = image.resize((COLUMNS, rows))
    print(f"--- {path} ({image.width} x {image.height})")
    for y in range(rows):
        line = ""
        for x in range(COLUMNS):
            alpha = small.getpixel((x, y))[3]
            line += "#" if alpha > 170 else ("+" if alpha > 60 else ".")
        print(line)
