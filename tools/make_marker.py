"""Draws App/Resources/sync_marker.png, the picture ARKit looks for on the host's screen
(PLAN.md section 6). Needs Pillow. The same seed gives the same picture, and every phone must
have the same one: do not change it without raising PROTOCOL_VERSION.

ARKit wants many corners spread over the whole picture, strong contrast in greyscale, and no
repetition or symmetry. Hence shards of many sizes and greys around an off-centre star.
"""

import math
import random
from pathlib import Path

from PIL import Image, ImageDraw

OUT = Path(__file__).resolve().parent.parent / "App" / "Resources" / "sync_marker.png"
SIZE = 1200
NIGHT, PLUM, EMBER, SUN, CREAM = "#1A0F14", "#5B1E3A", "#E2572B", "#F6B642", "#FFF1D6"


def star(cx, cy, outer, inner, points, turn):
    return [
        (cx + math.cos(turn + math.pi * i / points) * (outer if i % 2 == 0 else inner),
         cy + math.sin(turn + math.pi * i / points) * (outer if i % 2 == 0 else inner))
        for i in range(points * 2)]


def main():
    rng = random.Random(1881)
    image = Image.new("RGB", (SIZE, SIZE), CREAM)
    draw = ImageDraw.Draw(image)
    cells = 9
    step = SIZE / cells
    for row in range(cells):                    # a shard or two in every part of the picture
        for column in range(cells):
            for _ in range(rng.choice((1, 2, 2, 3))):
                cx = (column + rng.random()) * step
                cy = (row + rng.random()) * step
                radius = rng.uniform(0.25, 0.85) * step
                start = rng.uniform(0, 2 * math.pi)
                corners = sorted(rng.uniform(0, 2 * math.pi) for _ in range(rng.choice((3, 3, 4, 5))))
                shape = [(cx + math.cos(start + a) * radius * rng.uniform(0.6, 1),
                          cy + math.sin(start + a) * radius * rng.uniform(0.6, 1)) for a in corners]
                draw.polygon(shape, fill=rng.choice((NIGHT, NIGHT, NIGHT, PLUM, EMBER, SUN, CREAM, CREAM)))
    draw.polygon(star(545, 640, 330, 150, 5, -1.35), fill=NIGHT)
    draw.polygon(star(545, 640, 285, 128, 5, -1.35), fill=SUN)
    draw.ellipse((475, 570, 615, 710), fill=NIGHT)
    draw.polygon(star(545, 640, 52, 22, 6, 0.2), fill=CREAM)
    draw.rectangle((0, 0, SIZE - 1, SIZE - 1), outline=NIGHT, width=24)
    image.save(OUT, optimize=True)
    print(f"Wrote {OUT} ({OUT.stat().st_size // 1024} kB)")


if __name__ == "__main__":
    main()
