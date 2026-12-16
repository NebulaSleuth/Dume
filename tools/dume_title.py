#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 Michael Hartman
"""dume_title.py - the menu's picture: src/art/dume-title.png to a VIC-X
4-bit bitmap, 160 x 200 double-width pixels in 16 colours.

The output (dume_title.bin, .incbin'd by dume_menu.s) is the 16 palette
entries (R, G, B, 0) and then the 16,000 bytes of the bitmap, 80 a line,
the left pixel of each pair in the high nibble.  Entry 0 is the darkest
colour: a 4-bit layer shows nothing for it (the black background shows
through).  Below the logo the picture is darkened so the menu's text
reads over it, and the 16 colours are chosen with the logo weighed most.

The picture was made with Google's Gemini image model (Nano Banana Pro)
for Dume, 2026-12-15: an original logo, nothing taken from another game.

    python dume_title.py <png> <out.bin> [<preview.png>]
"""
import sys

from PIL import Image

W, H = 160, 200
LOGO_END = 96          # lines of the logo (text rows 0-11), left as they are
DIM = 0.55             # the rest, this bright


def convert(src, out, preview=None):
    im = Image.open(src).convert("RGB").resize((W, H), Image.LANCZOS)
    px = im.load()
    for y in range(LOGO_END, H):
        f = DIM if y >= LOGO_END + 8 else 1 - (1 - DIM) * (y - LOGO_END) / 8
        for x in range(W):
            r, g, b = px[x, y]
            px[x, y] = (int(r * f), int(g * f), int(b * f))
    train = Image.new("RGB", (W, H + LOGO_END * 3))      # the colours chosen with the logo's weighed 4 times
    train.paste(im, (0, 0))
    for k in range(3):
        train.paste(im.crop((0, 0, W, LOGO_END)), (0, H + LOGO_END * k))
    q = im.quantize(palette=train.quantize(16, method=Image.MEDIANCUT, kmeans=4), dither=Image.NONE)
    pal = q.getpalette()[:48]
    pal += [0] * (48 - len(pal))
    cols = [tuple(pal[i * 3:i * 3 + 3]) for i in range(16)]
    order = sorted(range(16), key=lambda i: sum(cols[i]))       # darkest first: entry 0
    remap = {old: new for new, old in enumerate(order)}
    data = q.load()
    pix = bytearray()
    for y in range(H):
        for x in range(0, W, 2):
            pix.append(remap[data[x, y]] << 4 | remap[data[x + 1, y]])
    head = bytearray()
    for i in order:
        head += bytes(cols[i]) + b"\0"
    open(out, "wb").write(bytes(head + pix))
    if preview:
        p = Image.new("RGB", (W, H))
        pp = p.load()
        for y in range(H):
            for x in range(W):
                n = remap[data[x, y]]
                pp[x, y] = (0, 0, 0) if n == 0 else cols[order[n]]
        p.resize((W * 4, H * 2), Image.NEAREST).save(preview)


if __name__ == "__main__":
    convert(*sys.argv[1:])
