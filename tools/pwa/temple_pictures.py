#!/usr/bin/env python3
# Copyright 2026 Walter Luo
# SPDX-License-Identifier: Apache-2.0
"""Crops and blue tint of the pictures of the PWA style "temple" (public domain; sources in docs/v2/PWA_Pictures_and_Details.md).

  python3 tools/pwa/temple_pictures.py SOURCE_DIR OUT_DIR        (needs Pillow)

SOURCE_DIR holds the two files of Wikimedia Commons named there: jackson1899.jpg as the 1920 pixel wide copy, winter.png as the
original; the sermon is a crop of apps/pwa/public/app/img/menu.webp.
"""
import sys
from pathlib import Path

from PIL import Image, ImageEnhance, ImageOps

SIZE = (1200, 526)
CROPS = {"t-temple": ("jackson1899.jpg", (0, 230, 1920, 1072), .30), "t-tabernacle": ("jackson1899.jpg", (20, 640, 1110, 1118), .30),
         "t-wagons": ("winter.png", (0, 129, 600, 392), .35), "t-sermon": ("menu.webp", (0, 236, 830, 600), .55)}


def main():
    src, out = Path(sys.argv[1]), Path(sys.argv[2])
    menu = Path(__file__).resolve().parents[2] / "apps/pwa/public/app/img"
    for name, (file, box, keep) in CROPS.items():
        im = Image.open((menu if file == "menu.webp" else src) / file).convert("RGB").crop(box).resize(SIZE, Image.LANCZOS)
        blue = ImageOps.colorize(ImageOps.autocontrast(im.convert("L"), cutoff=1), "#00182b", "#d9eef6", mid="#33708f")
        ImageEnhance.Contrast(Image.blend(blue, im, keep)).enhance(1.04).save(out / f"{name}.webp", quality=74, method=6)


if __name__ == "__main__":
    main()
