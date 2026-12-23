#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 Michael Hartman

"""dume_conv - turn one map of a WAD (Freedoom) into the Dume demo's data.

  dume_conv.py FREEDOOM1.WAD E1M1 OUTDIR [--budget BYTES]

Writes OUTDIR/dume_xram.bin (everything the demo keeps in XRAM, loaded at
XRAM 0), OUTDIR/dume/dume_map.inc (its addresses and constants, for ca65)
and OUTDIR/dume_map.json (the same, for tools/dume_model.py).

XRAM layout (all addresses from 0):
  palette      1024 bytes, the WAD's PLAYPAL as VIC-X entries (R G B 0)
  zone table   32 bytes a zone: where its parts below are, its root node,
               how many movers and game lines it has (dume_zone.s)
  level state  what play changes, for the whole level: 16 bytes a thing
               (x, y, kind, frame, angle, health, state, timer, moved),
               then 4 a mover (state, timer, height), 1 a game line (done
               for good); a copy as the level starts, and the loaded
               zone's things' level numbers
  textures     each wall texture column by column (COLLEN texels a column:
               the texture's height, made longer where a wall needs it to
               wrap), in SHADES pre-shaded copies made with the WAD's
               COLORMAP; shared by all zones
  sprites      8-byte frame records, then the frames' pixels (Sprites)
  zones        for each zone (dume_zones.py cuts the map: at most 254
               sectors loaded, numbered from 0 in the zone):
    RAM image  copied to C64 RAM when the zone loads, in two rooms: the
               maths tables, then the zone's sectors and textures (below)
    game       copied to RAM_GAME: the zone's movers (sector, kind,
               speed, the height at rest and at the other end), the game
               lines that start them (ends, kind, mover), room for things
    numbers    the level numbers of its movers and lines (256 + 256), and
               of each level thing the subsector it starts in, if here
    subsectors from the zone's base (node and subsector numbers count from
               it), 8-byte aligned: sector, 0, then 24 bytes per seg: v1 x,
               y, v2 x, y (s16), texture x at v1 (s16), length, front and
               back sector ($FF none: a back sector the zone does not hold
               makes a one-sided wall), middle, upper and lower texture (0
               none), flags (bit 0 lower unpegged, 1 upper unpegged, 2
               two-sided, 3 next to a moving sector, 6 darker, 7
               lighter), the texel at the top of the middle, upper and
               lower wall (0-255, full res), the side's y offset (low
               byte), linedef (u16)
    nodes      the BSP without the subtrees that hold none of the zone's
               subsectors, 24 bytes a node: see node_record()
    grid       collision grid, page aligned: 256 cells a row, 16 map
               units a cell (GRID_SHIFT), the zone's sector at the cell's
               centre, or $FF where a wall is closer than RADIUS or the
               zone does not hold the sector
  Anything the engine fetches with the REU stays inside one 512 KB bank.

The RAM image (C64 RAM, from RAM_C64):
  tables       page-aligned, see tables() below
  sectors      structure of arrays, NSECT each: floor lo/hi, ceil lo/hi,
               light (0-15), floor colour, ceiling colour, flags (bit 0
               sky; bits 1-7 the zone the sector is home in + 1, 0 if it
               is home in this one)
  textures     structure of arrays, NTEX + 1 each (0 = none): XRAM address
               of shade 0 (3 bytes), shade stride (3), column length (2),
               width mask (1), height in texels (2), height in map units (2)

The demo draws a Doom-format map with its own engine; nothing here comes
from any id Software release.  Freedoom's data is under its own BSD-style
licence (COPYING.txt in the Freedoom release).
"""

import argparse
import json
import math
import os
import struct
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import wad as wadlib  # noqa: E402
import dume_zones as dz  # noqa: E402

RAM_C64 = 0x9800                 # where the RAM image goes in C64 RAM
RAM_END = 0xC000                 # first byte after the image's room ($9800-$BFFF)
RAM_HI = 0xE000                  # a second room under the KERNAL: $E000-$F6FF
RAM_HI_END = 0xF700                # (PSTEP in dume.s: the pieces' steps and the vertex cache follow)
RAM_GAME = 0x6880                # the game's tables (movers, lines, things): $6880-$75FF
RAM_GAME_END = 0x7600
SEGREC = 24
NODEREC = 22
NODESTEP = 24                    # a node record's room in XRAM (8-byte aligned)
VIEWZ = 41                       # eye height over the floor

# --- maths shared by the engine and its model --------------------------------
LOGBITS = 10                     # log2 values in 1/1024ths


def LG(v):
    """log2(v) * 1024 for 1 <= v < 2^32, the 6502's way: the 10 bits after
    the leading 1 index a 1024-entry table."""
    assert v >= 1
    n = v.bit_length() - 1
    if n >= 10:
        idx = (v >> (n - 10)) & 1023
    else:
        idx = (v << (10 - n)) & 1023
    return n * 1024 + LOGTAB[idx]


def EXP(L):
    """2^(L / 1024), as an integer (L may be negative: then 0 or small)."""
    n = L >> 10
    m = EXPTAB[L & 1023]            # 2^(f/1024) * 32768
    if n >= 15:
        return m << (n - 15)
    if n < -1:
        return 0
    return m >> (15 - n)


LOGTAB = [round(1024 * math.log2(1 + i / 1024)) for i in range(1024)]
LOGTAB = [min(v, 1023) for v in LOGTAB]
EXPTAB = [min(65535, round(32768 * 2 ** (f / 1024))) for f in range(1024)]
SINTAB = [round(16384 * math.sin(2 * math.pi * a / 1024)) for a in range(1024)]
# atan(2^-(d/1024)) in binary angle units (65536 a turn), d = 8 * i + 4
ATANTAB = [round(math.atan(2 ** (-(8 * i + 4) / 1024)) * 32768 / math.pi) for i in range(1024)]
CLIPANGLE = 0x2000               # half the field of view (45 degrees)
# the column of a view-relative angle (positive = left), angle + $2000 >> 5
VATOX = [max(0, min(160, math.floor(80 - 80 * math.tan((i * 32 - CLIPANGLE) * math.pi / 32768))))
         for i in range(513)]


def point_angle(dx, dy):
    """atan2(dy, dx) in binary angle units, the engine's way (log tables)"""
    if dx == 0 and dy == 0:
        return 0

    def at(small, big):
        if small == 0:
            return 0
        d = LG(big) - LG(small)
        if d < 8192:
            return ATANTAB[d >> 3]
        return EXP(LG(10430) - d)
    if dx >= 0:
        if dy >= 0:
            a = at(dy, dx) if dx > dy else 0x4000 - at(dx, dy)
        else:
            dy = -dy
            a = -at(dy, dx) if dx > dy else -0x4000 + at(dx, dy)
    else:
        dx = -dx
        if dy >= 0:
            a = 0x8000 - at(dy, dx) if dx > dy else 0x4000 + at(dx, dy)
        else:
            dy = -dy
            a = 0x8000 + at(dy, dx) if dx > dy else 0xC000 - at(dx, dy)
    return a & 0xFFFF


def tables():
    """The engine's tables, as (name, bytes): page-aligned in the RAM image."""
    out = []
    lo = lambda vals: bytes(v & 255 for v in vals)          # noqa: E731
    hi = lambda vals: bytes((v >> 8) & 255 for v in vals)   # noqa: E731
    # quarter squares for 8x8 multiplies: sq(n) = n*n // 4, n 0-511
    sq = [n * n // 4 for n in range(512)]
    out += [("sqr_lo", lo(sq)), ("sqr_hi", hi(sq))]
    # and for the difference, indexed by (a - b) & 511 offset by 255: sq(|n - 255|)
    sqm = [((n - 255) ** 2) // 4 for n in range(512)]
    out += [("sqm_lo", lo(sqm)), ("sqm_hi", hi(sqm))]
    out += [("log_lo", lo(LOGTAB)), ("log_hi", hi(LOGTAB))]
    out += [("exp_lo", lo(EXPTAB)), ("exp_hi", hi(EXPTAB))]
    out += [("sin_lo", lo(SINTAB)), ("sin_hi", hi(SINTAB))]
    # bit length of a byte (0 for 0)
    out += [("bitlen", bytes(v.bit_length() for v in range(256)))]
    out += [("atan_lo", lo(ATANTAB)), ("atan_hi", hi(ATANTAB))]
    out += [("vatox", bytes(VATOX))]
    return out


# --- light -------------------------------------------------------------------

def shade_levels(n):
    """The COLORMAP levels of the n pre-shaded copies (0 = full light)."""
    return [round(k * 28 / (n - 1)) for k in range(n)]


def light_table(nshades):
    """lighttab[lightnum * 64 + j]: the shade copy for a sector light class
    (0-15) at scale index j = S * 16 (0-47, S in rows per map unit), as in
    the id Tech 1 renderer's scalelight[][]."""
    levels = shade_levels(nshades)
    out = []
    for i in range(16):
        startmap = ((15 - i) * 2) * 32 // 16
        row = []
        for j in range(64):
            jj = min(j, 47)
            lev = max(0, min(31, startmap - jj // 2))
            row.append(min(range(nshades), key=lambda k: abs(levels[k] - lev)))
        out += row
    return bytes(out)


# --- conversion --------------------------------------------------------------

def nearest(pal, rgb, avoid=()):
    best, bd = 0, 1 << 30
    for i, c in enumerate(pal):
        if i in avoid:
            continue
        d = sum((c[k] - rgb[k]) ** 2 for k in range(3))
        if d < bd:
            best, bd = i, d
    return best


def node_record(nd, children, nsegs, origin, shift):
    """22 bytes: partition x, y, dx, dy (s16); right and left child (u16:
    a node's or a subsector's XRAM address / 8); right and
    left seg counts (0 = the child is a node); right and left bounding box
    (top, bottom, left, right; map units - origin, >> shift, rounded out)."""
    ox, oy = origin

    def box(b):
        top, bottom, left, right = b
        return bytes([max(0, min(255, (top - oy + (1 << shift) - 1) >> shift)),
                      max(0, min(255, (bottom - oy) >> shift)),
                      max(0, min(255, (left - ox) >> shift)),
                      max(0, min(255, (right - ox + (1 << shift) - 1) >> shift))])
    return (struct.pack("<hhhhHHBB", nd.x, nd.y, nd.dx, nd.dy, children[0], children[1], nsegs[0], nsegs[1])
            + box(nd.rbox) + box(nd.lbox))


RADIUS = 16                      # how close the viewer may come to a wall


def locate(m, x, y):
    """the sector at (x, y), by the BSP"""
    n = len(m.nodes) - 1
    while True:
        nd = m.nodes[n]
        if nd.dx == 0:
            side = int(nd.dy > 0) if x <= nd.x else int(nd.dy < 0)
        elif nd.dy == 0:
            side = int(nd.dx < 0) if y <= nd.y else int(nd.dx > 0)
        else:
            side = 0 if (y - nd.y) * nd.dx < nd.dy * (x - nd.x) else 1
        c = nd.right if side == 0 else nd.left
        if c & wadlib.NF_SUBSECTOR:
            sg = m.segs[m.subsectors[c & 0x7FFF].first]
            ld = m.lines[sg.line]
            return m.sides[ld.right if sg.side == 0 else ld.left].sector
        n = c


def sector_edges(m):
    """each sector's outline: the lines with it on one side only"""
    edges = {}
    for ld in m.lines:
        ss = [m.sides[s].sector for s in (ld.right, ld.left) if s != 0xFFFF]
        if len(ss) == 2 and ss[0] == ss[1]:
            continue
        a, b = m.vertices[ld.v1], m.vertices[ld.v2]
        for s in set(ss):
            edges.setdefault(s, []).append((a.x, a.y, b.x, b.y))
    return edges


def inside(edges, s, x, y):
    """(x, y) in sector s's outline, by the crossings of a ray to the east"""
    n = False
    for x0, y0, x1, y1 in edges.get(s, ()):
        if (y0 > y) != (y1 > y) and x < x0 + (y - y0) * (x1 - x0) / (y1 - y0):
            n = not n
    return n


def grid(m, ox, oy, sh, gw, gh):
    cell = 1 << sh
    g = [0] * (gw * gh)
    # the BSP gives a sector for a point outside the map too: a cell wholly out
    # there is solid, or a monster stepping over a wall's band walks into it.  A
    # cell no line crosses is wholly in or wholly out, as its centre is.
    edges = sector_edges(m)
    crossed = set()
    for ld in m.lines:
        a, b = m.vertices[ld.v1], m.vertices[ld.v2]
        n = int(max(abs(b.x - a.x), abs(b.y - a.y)) * 8 // cell) + 1
        for k in range(n + 1):
            x, y = a.x + (b.x - a.x) * k / n, a.y + (b.y - a.y) * k / n
            for ex in (-1, 1):                  # a point on a cell's edge: both cells
                for ey in (-1, 1):
                    crossed.add((int((x + ex - ox) // cell), int((y + ey - oy) // cell)))
    for gy in range(gh):
        for gx in range(gw):
            cx, cy = ox + gx * cell + cell // 2, oy + gy * cell + cell // 2
            s = locate(m, cx, cy)
            if (gx, gy) not in crossed and not inside(edges, s, cx, cy):
                s = 0xFFFF
            g[gy * gw + gx] = s
    for ld in m.lines:
        blocking = ld.left == 0xFFFF or not (ld.flags & wadlib.ML_TWOSIDED) or (ld.flags & 1)
        if not blocking:
            continue
        a, b = m.vertices[ld.v1], m.vertices[ld.v2]
        x0, x1 = sorted((a.x, b.x))
        y0, y1 = sorted((a.y, b.y))
        dx, dy = b.x - a.x, b.y - a.y
        ll = dx * dx + dy * dy or 1
        for gy in range(max(0, (y0 - RADIUS - oy) >> sh), min(gh, ((y1 + RADIUS - oy) >> sh) + 1)):
            for gx in range(max(0, (x0 - RADIUS - ox) >> sh), min(gw, ((x1 + RADIUS - ox) >> sh) + 1)):
                cx, cy = ox + gx * cell + cell // 2, oy + gy * cell + cell // 2
                t = max(0, min(1, ((cx - a.x) * dx + (cy - a.y) * dy) / ll))
                if math.hypot(cx - a.x - t * dx, cy - a.y - t * dy) < RADIUS:
                    g[gy * gw + gx] = 0xFFFF
    return g


# line specials.  Game line kinds: the action in bits 0-2, then flags.
LN_DOOR, LN_STAY, LN_LIFT, LN_EXIT, LN_TELE, LN_STOP, LN_LOOP = 0, 1, 2, 3, 4, 5, 6
LN_ONCE, LN_WALK, LN_BLUE, LN_YELLOW, LN_RED = 8, 16, 32, 64, 128
W1, WR, S1, SR = LN_ONCE | LN_WALK, LN_WALK, LN_ONCE, 0        # walked over or used, once or again
# special -> (trigger and key, action, what the mover's other end is, speed in
# map units a frame at 60 Hz, "behind": the sector behind the line, not the tagged ones).
# Ends: open (a door's ceiling 4 under the lowest ceiling around), shut (the
# ceiling on the floor), lowest / highest (the floor to the lowest / highest
# floor around; highest8: 8 above that), lowceil (the floor up to the lowest
# ceiling around), next (the floor up to the next higher floor around),
# up24 / up32 / up512, ceilhigh (the ceiling to the highest around), and
# stairs8 / stairs16 (the tagged sector and those after it, a step each).
# Shots (G1, GR) count as use.
SPECIALS = {}
for _trig, _act, _end, _speed, _behind, _nums in (
        (SR, LN_DOOR, "open", 1, True, (1,)), (SR | LN_BLUE, LN_DOOR, "open", 1, True, (26,)),
        (SR | LN_YELLOW, LN_DOOR, "open", 1, True, (27,)), (SR | LN_RED, LN_DOOR, "open", 1, True, (28,)),
        (SR, LN_DOOR, "open", 5, True, (117,)),
        (S1, LN_STAY, "open", 1, True, (31,)), (S1 | LN_BLUE, LN_STAY, "open", 1, True, (32,)),
        (S1 | LN_RED, LN_STAY, "open", 1, True, (33,)), (S1 | LN_YELLOW, LN_STAY, "open", 1, True, (34,)),
        (S1, LN_STAY, "open", 5, True, (118,)),
        (W1, LN_DOOR, "open", 1, False, (4,)), (S1, LN_DOOR, "open", 1, False, (29,)),
        (SR, LN_DOOR, "open", 1, False, (63,)), (WR, LN_DOOR, "open", 1, False, (90,)),
        (WR, LN_DOOR, "open", 5, False, (105,)), (W1, LN_DOOR, "open", 5, False, (108,)),
        (S1, LN_DOOR, "open", 5, False, (111,)), (SR, LN_DOOR, "open", 5, False, (114,)),
        (SR | LN_BLUE, LN_DOOR, "open", 5, False, (99,)), (SR | LN_RED, LN_DOOR, "open", 5, False, (134,)),
        (SR | LN_YELLOW, LN_DOOR, "open", 5, False, (136,)),
        (W1, LN_STAY, "open", 1, False, (2,)), (WR, LN_STAY, "open", 1, False, (86,)),
        (S1, LN_STAY, "open", 1, False, (103,)), (SR, LN_STAY, "open", 1, False, (61, 46)),
        (WR, LN_STAY, "open", 5, False, (106,)), (W1, LN_STAY, "open", 5, False, (109,)),
        (S1, LN_STAY, "open", 5, False, (112,)), (SR, LN_STAY, "open", 5, False, (115,)),
        (S1 | LN_BLUE, LN_STAY, "open", 5, False, (133,)), (S1 | LN_RED, LN_STAY, "open", 5, False, (135,)),
        (S1 | LN_YELLOW, LN_STAY, "open", 5, False, (137,)),
        (W1, LN_STAY, "shut", 1, False, (3,)), (SR, LN_STAY, "shut", 1, False, (42, 43)),
        (S1, LN_STAY, "shut", 1, False, (50, 41)), (WR, LN_STAY, "shut", 1, False, (75,)),
        (WR, LN_STAY, "shut", 5, False, (107,)), (W1, LN_STAY, "shut", 5, False, (110,)),
        (S1, LN_STAY, "shut", 5, False, (113,)), (SR, LN_STAY, "shut", 5, False, (116,)),
        (W1, LN_LIFT, "lowest", 2, False, (10,)), (S1, LN_LIFT, "lowest", 2, False, (21,)),
        (SR, LN_LIFT, "lowest", 2, False, (62,)), (WR, LN_LIFT, "lowest", 2, False, (88,)),
        (WR, LN_LIFT, "lowest", 4, False, (120,)), (W1, LN_LIFT, "lowest", 4, False, (121,)),
        (S1, LN_LIFT, "lowest", 4, False, (122,)), (SR, LN_LIFT, "lowest", 4, False, (123,)),
        (S1, LN_STAY, "lowest", 1, False, (23,)), (W1, LN_STAY, "lowest", 1, False, (38, 37)),
        (SR, LN_STAY, "lowest", 1, False, (60,)), (WR, LN_STAY, "lowest", 1, False, (82, 84)),
        (W1, LN_STAY, "highest", 1, False, (19,)), (SR, LN_STAY, "highest", 1, False, (45,)),
        (WR, LN_STAY, "highest", 1, False, (83,)), (S1, LN_STAY, "highest", 1, False, (102,)),
        (W1, LN_STAY, "highest8", 4, False, (36,)), (SR, LN_STAY, "highest8", 4, False, (70,)),
        (S1, LN_STAY, "highest8", 4, False, (71,)), (WR, LN_STAY, "highest8", 4, False, (98,)),
        (W1, LN_STAY, "lowceil", 1, False, (5,)), (S1, LN_STAY, "lowceil", 1, False, (24, 101)),
        (SR, LN_STAY, "lowceil", 1, False, (64,)), (WR, LN_STAY, "lowceil", 1, False, (91,)),
        (S1, LN_STAY, "next", 1, False, (18, 20, 47)), (W1, LN_STAY, "next", 1, False, (22, 119)),
        (SR, LN_STAY, "next", 1, False, (68, 69)), (WR, LN_STAY, "next", 1, False, (95, 128)),
        (WR, LN_STAY, "next", 4, False, (129,)), (W1, LN_STAY, "next", 4, False, (130,)),
        (S1, LN_STAY, "next", 4, False, (131,)), (SR, LN_STAY, "next", 4, False, (132,)),
        (W1, LN_STAY, "up24", 1, False, (58, 59)), (WR, LN_STAY, "up24", 1, False, (92, 93)),
        (S1, LN_STAY, "up24", 1, False, (15,)), (SR, LN_STAY, "up24", 1, False, (66,)),
        (S1, LN_STAY, "up32", 1, False, (14,)), (SR, LN_STAY, "up32", 1, False, (67,)),
        (S1, LN_STAY, "up512", 1, False, (140,)),
        (W1, LN_STAY, "ceilhigh", 1, False, (40,)),
        (S1, LN_STAY, "stairs8", 1, False, (7,)), (W1, LN_STAY, "stairs8", 1, False, (8,)),
        (W1, LN_STAY, "stairs16", 4, False, (100,)), (S1, LN_STAY, "stairs16", 4, False, (127,)),
        (S1, LN_EXIT, None, 0, False, (11, 51)), (W1, LN_EXIT, None, 0, False, (52, 124)),
        (W1, LN_TELE, None, 0, False, (39,)), (WR, LN_TELE, None, 0, False, (97,)),
        # crushers (the ceiling down to 8 above the floor and up again, until stopped) and perpetual
        # platforms (the floor down to the lowest around, a wait, and up again); their stops
        (W1, LN_LOOP, "crush", 2, False, (6,)), (W1, LN_LOOP, "crush", 1, False, (25, 141)),
        (WR, LN_LOOP, "crush", 2, False, (77,)), (WR, LN_LOOP, "crush", 1, False, (73,)),
        (S1, LN_LOOP, "crush", 1, False, (49,)),
        (W1, LN_LOOP, "lowest", 2, False, (53,)), (WR, LN_LOOP, "lowest", 2, False, (87,)),
        (W1, LN_STOP, "stop", 0, False, (54, 57)), (WR, LN_STOP, "stop", 0, False, (74, 89)),
        (W1, LN_STAY, "lowceil8", 1, False, (56,)),         # the floor up to crush
        (S1, LN_STAY, "donut", 1, False, (9,)),
        (W1, LN_LIFT, "shut", 1, False, (16,))):            # (shut, open again after the doors' wait, not 30 s)
    for _n in _nums:
        SPECIALS[_n] = (_trig | _act, _end, _speed, _behind)
# specials that change nothing the game has (lights, scrolling walls, monsters' teleporters)
SPECIALS_NONE = (12, 13, 17, 35, 48, 79, 80, 81, 104, 125, 126, 138, 139)
CEILING_ENDS = ("open", "shut", "ceilhigh", "crush")
MV_FLOOR = 1                     # mover kind: the floor moves (else the ceiling)


# the levels whose boss's death does something: (its thing type, what): the floors tagged 666 go
# down to the lowest around, or the level ends (those have no exit line)
BOSSES = {"E1M8": (3003, "lower"), "E2M8": (16, "exit"), "E3M8": (7, "exit"), "E4M8": (7, "lower")}


def specials(m):
    """The map's line specials as movers (a sector whose floor or ceiling
    travels between its height in the WAD and `act'), game lines (a line,
    what it does, the mover it starts or the place it teleports to) and
    those places (x, y, angle, sector).  A sector may have several movers
    (another end, or the other plane): the engine stops a sector's others of
    the same plane when one starts.  Crushers and perpetual platforms are
    LN_LOOP movers, which LN_STOP lines hold."""
    around = {}                                     # sector -> sectors across its two-sided lines
    for ld in m.lines:
        if ld.left != 0xFFFF and ld.right != 0xFFFF:
            a, b = m.sides[ld.right].sector, m.sides[ld.left].sector
            if a != b:
                around.setdefault(a, set()).add(b)
                around.setdefault(b, set()).add(a)
    movers, index, lines, dests, skipped, stops = [], {}, [], [], set(), []

    def end(si, what, step=0):
        sec = m.sectors[si]
        nb = [m.sectors[k] for k in around.get(si, ())]
        if what == "open":
            return min(k.ceil for k in nb) - 4 if nb else sec.ceil
        if what == "shut":
            return sec.floor
        if what == "lowest":
            return min([sec.floor] + [k.floor for k in nb])
        if what in ("highest", "highest8"):
            return (max(k.floor for k in nb) if nb else sec.floor) + (8 if what == "highest8" else 0)
        if what == "lowceil":
            return min([sec.ceil] + [k.ceil for k in nb])
        if what == "lowceil8":
            return min([sec.ceil] + [k.ceil for k in nb]) - 8
        if what == "crush":
            return sec.floor + 8
        if what == "next":
            return min([k.floor for k in nb if k.floor > sec.floor], default=sec.floor)
        if what == "ceilhigh":
            return max([sec.ceil] + [k.ceil for k in nb])
        if what.startswith("up"):
            return sec.floor + int(what[2:])
        raise AssertionError(what)

    def mover(si, floor, speed, act, loop=False):
        key = (si, floor, act, loop)
        if key not in index:
            sec = m.sectors[si]
            index[key] = len(movers)
            movers.append(dict(sector=si, floor=floor, rest=sec.floor if floor else sec.ceil, act=act, speed=speed,
                               loop=loop))
        return index[key]

    def donut(si):
        """the donut: the ring around si up to the floor outside it, si down to it"""
        def other(s, besides):
            for ld in m.lines:
                if ld.left == 0xFFFF or ld.right == 0xFFFF:
                    continue
                a, b = m.sides[ld.right].sector, m.sides[ld.left].sector
                if s in (a, b) and (b if a == s else a) not in (s, besides):
                    return b if a == s else a
            return None
        ring = other(si, None)
        out = other(ring, si) if ring is not None else None
        if out is None:
            return []
        return [(ring, m.sectors[out].floor), (si, m.sectors[out].floor)]

    def stairs(si, step):
        """the sectors of a staircase from si and the height each rises to"""
        out, h, seen = [], m.sectors[si].floor, {si}
        while True:
            h += step
            out.append((si, h))
            nxt = None
            for ld in m.lines:
                if ld.left == 0xFFFF or ld.right == 0xFFFF or m.sides[ld.right].sector != si:
                    continue
                t = m.sides[ld.left].sector
                if t not in seen and m.sectors[t].floorpic == m.sectors[si].floorpic:
                    nxt = t
                    break
            if nxt is None:
                return out
            seen.add(nxt)
            si = nxt

    for i, ld in enumerate(m.lines):
        if not ld.special or ld.special in SPECIALS_NONE:
            continue
        if ld.special not in SPECIALS:
            print(f"line {i}: special {ld.special} is not done", file=sys.stderr)
            continue
        kind, what, speed, behind = SPECIALS[ld.special]
        a, b = m.vertices[ld.v1], m.vertices[ld.v2]
        rec = dict(line=i, x1=a.x, y1=a.y, x2=b.x, y2=b.y, kind=kind, mover=0xFF, dest=None)
        act = kind & 7
        if act == LN_EXIT:
            lines.append(rec)
            continue
        if act == LN_TELE:
            to = [t for t in m.things if t.type == 14 and m.sectors[locate(m, t.x, t.y)].tag == ld.tag]
            if not to or len(dests) >= 255:
                skipped.add(ld.special)
                continue
            d = dict(x=to[0].x, y=to[0].y, ang=(to[0].angle * 256 // 360) & 255)
            if d not in dests:
                dests.append(d)
            lines.append(dict(rec, dest=dests.index(d)))
            continue
        if what == "stop":
            stops.append(rec | dict(tag=ld.tag))
            continue
        floor = what not in CEILING_ENDS
        if what == "donut":
            targets = [t for k, sec in enumerate(m.sectors) if sec.tag == ld.tag for t in donut(k)]
        elif behind:
            targets = [(m.sides[ld.left].sector, end(m.sides[ld.left].sector, what))] if ld.left != 0xFFFF else []
        elif what.startswith("stairs"):
            targets = [t for k, sec in enumerate(m.sectors) if sec.tag == ld.tag
                       for t in stairs(k, int(what[6:]))]
        else:
            targets = [(k, end(k, what)) for k, sec in enumerate(m.sectors) if sec.tag == ld.tag]
        for si, h in targets:
            lines.append(dict(rec, mover=mover(si, floor, speed, h, act == LN_LOOP)))
    for rec in stops:                               # a stop: the loop movers of its tagged sectors
        for k, mv in enumerate(movers):
            if mv["loop"] and m.sectors[mv["sector"]].tag == rec["tag"]:
                lines.append(dict(rec, mover=k))
    # a level whose boss's death lowers the floors tagged 666 (BOSSES): they go down to the lowest
    # around when the last one dies (dume_ai.s boss_go): S1 lines first in every zone's list, at no place
    boss = []
    if BOSSES.get(m.name, (0, ""))[1] == "lower":
        for si, sec in enumerate(m.sectors):
            if sec.tag != 666:
                continue
            t = mover(si, True, 1, end(si, "lowest"))
            line = next(i for i, ld in enumerate(m.lines)
                        if si in (m.sides[s].sector for s in (ld.right, ld.left) if s != 0xFFFF))
            if True:
                boss.append(dict(line=line, x1=-32768, y1=-32768, x2=-32768, y2=-32768, kind=S1 | LN_STAY,
                                 mover=t, dest=None, boss=True))
    return movers, boss + lines, dests, sorted(skipped)


# --- things and their sprites ---------------------------------------------------
# thing kinds (th_kind); the engine's TK_* constants come from here
TK = dict(NONE=0, BONUS_H=1, BONUS_A=2, STIM=3, MEDI=4, CLIP=5, AMMO=6, SHELLS=7, SBOX=8, SHOTGUN=9,
          ARMOUR1=10, ARMOUR2=11, BLUEKEY=12, SOUL=13, YELKEY=14, REDKEY=15, CHAINGUN=16, LAUNCHER=17,
          ROCKET=18, RBOX=19, BACKPACK=20, SUIT=21, DECOR=22, CORPSE=23, BALL=24, PUFF=25,
          TROOPER=32, SERGEANT=33, SPIDER=34, IMP=35, CACO=36, BARON=37, CYBER=38, DEMON=39, SPECTRE=40,
          LOST=41, PLAYER=31)   # (shooters below IMP; IMP to DEMON throw; from DEMON they bite; PLAYER: another player)
# map thing type -> (kind, sprite lump)
ITEMS = {2014: ("BONUS_H", "BON1A0"), 2015: ("BONUS_A", "BON2A0"), 2011: ("STIM", "STIMA0"),
         2012: ("MEDI", "MEDIA0"), 2007: ("CLIP", "CLIPA0"), 2048: ("AMMO", "AMMOA0"),
         2008: ("SHELLS", "SHELA0"), 2049: ("SBOX", "SBOXA0"), 2001: ("SHOTGUN", "SHOTA0"),
         2018: ("ARMOUR1", "ARM1A0"), 2019: ("ARMOUR2", "ARM2A0"), 5: ("BLUEKEY", "BKEYA0"), 40: ("BLUEKEY", "BSKUA0"), 6: ("YELKEY", "YKEYA0"),
         39: ("YELKEY", "YSKUA0"), 13: ("REDKEY", "RKEYA0"), 38: ("REDKEY", "RSKUA0"),
         2013: ("SOUL", "SOULA0"), 2002: ("CHAINGUN", "MGUNA0"), 8: ("BACKPACK", "BPAKA0"),
         2025: ("SUIT", "SUITA0"), 2003: ("LAUNCHER", "LAUNA0"), 2010: ("ROCKET", "ROCKA0"),
         2046: ("RBOX", "BROKA0"),
         2035: ("DECOR", "BAR1A0"), 47: ("DECOR", "SMITA0"), 54: ("DECOR", "TRE2A0"), 43: ("DECOR", "TRE1A0"),
         2028: ("DECOR", "COLUA0"), 48: ("DECOR", "ELECA0"), 15: ("DECOR", "PLAYN0"), 10: ("DECOR", "PLAYW0"),
         12: ("DECOR", "PLAYW0"), 24: ("DECOR", "POL5A0"), 26: ("DECOR", "POL6A0"),
         18: ("DECOR", "POSSL0"), 19: ("DECOR", "SPOSL0"), 20: ("DECOR", "TROOM0"), 21: ("DECOR", "SARGN0")}
# map thing type -> (kind, sprite, health); frames: walk, attack, pain, death
MONSTERS = {3004: ("TROOPER", "POSS", 20), 9: ("SERGEANT", "SPOS", 30), 3001: ("IMP", "TROO", 60),
            3002: ("DEMON", "SARG", 150), 58: ("SPECTRE", "SARG", 150),
            3003: ("BARON", "BOSS", 125),   # (a baron's 1000 in eighths: what it takes is divided by 8)
            3005: ("CACO", "HEAD", 100),    # (a cacodemon's 400 in quarters)
            3006: ("LOST", "SKUL", 100),
            16: ("CYBER", "CYBR", 125),     # (4000 in 32nds)
            7: ("SPIDER", "SPID", 94)}      # (3000 in 32nds)
MFRAMES = {"POSS": ("ABCD", "EFE", "G", "HIJKL"), "SPOS": ("ABCD", "EFE", "G", "HIJKL"),
           "TROO": ("ABCD", "EFG", "H", "IJKLM"), "SARG": ("ABCD", "EFG", "H", "IJKMN"),
           "BOSS": ("ABCD", "EFG", "H", "IJKMO"), "HEAD": ("AAAA", "BCD", "E", "GHIJL"),
           "SKUL": ("ABAB", "CDC", "E", "FGHIK"), "CYBR": ("ABCD", "EFE", "G", "HJLNP"),
           "SPID": ("ABCD", "GHG", "I", "KLNPS"), "PLAY": ("ABCD", "EFE", "G", "HIJKL")}
FULLBRIGHT = {"SKUL"}            # drawn unshaded, as Freedoom has them
MONSTER_ORDER = ("POSS", "SPOS", "SPID", "TROO", "HEAD", "BOSS", "CYBR", "SARG", "SKUL")   # the engine's mon_fr (TK order)
M_WALK, M_ATTACK, M_PAIN, M_DEATH, M_FRAMES = 0, 32, 35, 36, 41    # a monster's frames, from its first
# other sprites the game draws: (symbol, lump, shaded)
EXTRA = [("BALL", "BAL1A0", 0), ("BALL2", "BAL1B0", 0), ("BALLX", "BAL1C0", 0), ("BALLX2", "BAL1D0", 0),
         ("BALLX3", "BAL1E0", 0), ("PUFF", "PUFFA0", 0), ("PUFF2", "PUFFB0", 0), ("PUFF3", "PUFFC0", 0),
         ("BLOOD", "BLUDA0", 0), ("BLOOD2", "BLUDB0", 0), ("BLOOD3", "BLUDC0", 0),
         ("FIST", "PUNGA0", 0), ("FIST2", "PUNGC0", 0), ("FIST3", "PUNGD0", 0),
         ("PISTOL", "PISGA0", 0), ("PISTOL2", "PISGB0", 0), ("PISTOL3", "PISGC0", 0), ("PISTOLF", "PISFA0", 0),
         ("SHOTGUN", "SHTGA0", 0), ("SHOTGUN2", "SHTGB0", 0), ("SHOTGUN3", "SHTGC0", 0),
         ("SHOTGUN4", "SHTGD0", 0), ("SHOTGUNF", "SHTFA0", 0),
         ("CHAIN", "CHGGA0", 0), ("CHAIN2", "CHGGB0", 0), ("CHAINF", "CHGFA0", 0),
         ("LAUNCH", "MISGA0", 0), ("LAUNCH2", "MISGB0", 0), ("LAUNCHF", "MISFA0", 0),
         ("ROCKET", "MISLA1", 0), ("ROCKETB", "MISLA5", 0),
         ("BOOM", "MISLB0", 0), ("BOOM2", "MISLC0", 0), ("BOOM3", "MISLD0", 0),   # (in a row)
         ("DROP_SHOT", "SHOTA0", 1), ("DROP_CLIP", "CLIPA0", 1)]
SPARE_THINGS = 16                # slots for fireballs and what dead monsters drop
# sector special -> what its floor does to the viewer (sec_light's bits 4-5): 1 5 health, 2 10,
# 3 20 (and through the radiation suit now and then); 4 also flickers, 11 ends E1M8 (not done)
FLOOR_DAMAGE = {7: 1, 5: 2, 16: 3, 4: 3, 11: 3}


# The other players' colours, nearly Doom's way: the sprite's green ramp
# ($70-$7F, Freedoom's player's suit) moved to blue ($C0), brown ($40) or
# red ($20) for slots 1-3 of a co-op build (slot 0 keeps the green).  Doom's
# indigo ($60) is grey on screen, too near the armour and a grey name.
def translation(k):
    t = list(range(256))
    if k:
        for i in range(16):
            t[0x70 + i] = (0xC0, 0x40, 0x20)[k - 1] + i
    return t


class Sprites:
    """The sprite frames the game uses: each lump's pixels once in XRAM
    (column by column, in pre-shaded copies), and 8-byte frame records
    that point at them: address (3), columns, rows, left and top offset
    halved (signed), shades | $80 if drawn mirrored.  A frame may be in
    another player's colours (tr 1-3, translation())."""

    def __init__(self, w, cmaps, levels, pal, trans):
        self.w, self.cmaps, self.levels, self.pal, self.trans = w, cmaps, levels, pal, trans
        self.lumps = w.between(["S_START", "SS_START"], ["S_END", "SS_END"])
        self.data = bytearray()
        self.where = {}                 # (lump, shaded) -> (offset, w2, h2, left, top)
        self.frames = []                # (lump, shaded, mirrored, tr)
        self.index = {}
        self.swap = nearest(pal, pal[trans], avoid=(trans,))

    def lump_for(self, spr, frame, rot):
        """(lump name, mirrored) of a sprite's frame seen from rotation 1-8"""
        for r in (str(rot), "0"):
            for n in self.lumps:
                if n[:4] != spr:
                    continue
                if n[4:6] == frame + r:
                    return n, False
                if len(n) == 8 and n[6:8] == frame + r:
                    return n, True
        raise SystemExit(f"no sprite {spr}{frame}{rot}")

    def frame(self, lump, shaded=True, mirrored=False, again=False, tr=0):
        """the number of a frame record for the lump (a new one if `again')"""
        key = (lump, shaded, mirrored, tr)
        if key not in self.index or again:
            if (lump, shaded, tr) not in self.where:
                self.where[(lump, shaded, tr)] = self.pixels(lump, shaded, tr)
            self.frames.append(key)
            if key not in self.index:               # (a copy keeps the first one's number for the
                self.index[key] = len(self.frames) - 1  # things that share its lump: a corpse below 256)
            return len(self.frames) - 1
        return self.index[key]

    def pixels(self, lump, shaded, tr=0):
        d = self.w.lump(self.lumps[lump])
        W, H, left, top = struct.unpack_from("<HHhh", d, 0)
        _, _, cols = self.w.picture(self.lumps[lump])
        w2, h2 = W, H
        assert h2 < 256, lump
        base = []
        for x in range(w2):
            col = [None] * h2
            for row, v in cols[x]:
                col[row] = v
            base.append(col)
        if w2 > 255:                                # (the spider's frames: 256 wide, mostly empty)
            used = [x for x in range(w2) if any(v is not None for v in base[x])]
            base = base[used[0]:used[-1] + 1]
            left -= used[0]
            W = w2 = len(base)
        off = len(self.data)
        tt = translation(tr)
        for lev in (self.levels if shaded else [0]):
            cm = self.cmaps[lev]
            for col in base:
                for v in col:
                    if v is None:
                        self.data.append(self.trans)
                    else:
                        v = cm[tt[v]]
                        self.data.append(self.swap if v == self.trans else v)
        clamp = lambda v: max(-128, min(127, v))    # noqa: E731
        assert w2 < 256, lump
        return off, w2, h2, clamp(left // 2), clamp(top // 2), W

    def records(self, base):
        out = bytearray()
        for lump, shaded, mirrored, tr in self.frames:
            off, w2, h2, left, top, W = self.where[(lump, shaded, tr)]
            if mirrored:
                left = max(-128, min(127, (W - left) // 2))
            a = base + off
            n = len(self.levels) if shaded else 1
            out += bytes([a & 255, (a >> 8) & 255, a >> 16, w2, h2, left & 255, top & 255,
                          n | (0x80 if mirrored else 0)])
        return bytes(out)


def locate_ss(m, x, y):
    """the subsector at (x, y), by the BSP"""
    n = len(m.nodes) - 1
    while True:
        nd = m.nodes[n]
        if nd.dx == 0:
            side = int(nd.dy > 0) if x <= nd.x else int(nd.dy < 0)
        elif nd.dy == 0:
            side = int(nd.dx < 0) if y <= nd.y else int(nd.dx > 0)
        else:
            side = 0 if (y - nd.y) * nd.dx < nd.dy * (x - nd.x) else 1
        c = nd.right if side == 0 else nd.left
        if c & wadlib.NF_SUBSECTOR:
            return c & 0x7FFF
        n = c


# The sets of things a level keeps: medium (map flag 2, the map format's
# skill 3, which Dume's skills 3-5 play) and easy (flag 1, its skills 1-2).
# The game starts a level from its set's state (LV0_X + set * LV0_STEP),
# where the other set's things are gone (kind 0).  The hard things (flag 4
# alone) are left out: they would cost most levels zones and shades.  A
# level that cannot hold both sets keeps the medium things alone (main):
# its easy skills play them too.
SKILL_BITS = (2, 1)
SETS = SKILL_BITS                # the sets this level keeps
# A co-op build (DUME_COOP=1) keeps the things marked multiplayer only (flag
# 16) too, and writes the co-op starts 2-4 and the number of deathmatch
# starts into dume_map.inc (MAP_PLAYERS, MAP_START2_X ..., MAP_DM_STARTS).
COOP = os.environ.get("DUME_COOP") == "1"


def kept(t):
    """A thing of a set the level keeps: single player only, or co-op."""
    return t.flags & sum(SETS) and (COOP or not t.flags & 16)


def things(m, spr):
    """The map's things the game knows (easy and medium, single player), and the
    frame numbers the engine needs (FR_*).  The items', the corpses' and the
    other sprites' frames come first, numbered below 256 (a thing's frame is
    a byte); then the monsters' blocks of M_FRAMES records, for the kinds
    the map has (a frame number of 16 bits)."""
    fr = {}
    for sym, lump, shaded in EXTRA:
        fr[sym] = spr.frame(lump, bool(shaded))
    live = [t for t in m.things if kept(t)]
    for t in live:
        if t.type in ITEMS and ITEMS[t.type][1] in spr.lumps:
            spr.frame(ITEMS[t.type][1], True)
    here = {MONSTERS[t.type][1] for t in live if t.type in MONSTERS}
    for name in MONSTER_ORDER:                      # a corpse: its last death frame
        fr["C_" + name] = (spr.frame(spr.lump_for(name, MFRAMES[name][3][-1], 0)[0], name not in FULLBRIGHT)
                           if name in here else 0)
    fr["LOW"] = len(spr.frames)
    assert fr["LOW"] <= 256, f"{fr['LOW']} item and corpse frames"
    if COOP:
        here.add("PLAY")                            # (a co-op build: the other players)
    blocks = list(MONSTER_ORDER) + ["PLAY"] + (["PLAY1", "PLAY2", "PLAY3"] if COOP else [])
    for block in blocks:                            # (PLAY1-3 right after PLAY: slot n's block is
        name, tr = block[:4], int(block[4:] or 0)   # FR_PLAY + n * M_FRAMES)
        if name not in here:                        # (frames the map has no use for)
            fr[block] = 0
            continue
        shaded = name not in FULLBRIGHT
        walk, attack, pain, death = MFRAMES[name]
        ids = []
        for f in walk:                              # records in a row: M_WALK, M_ATTACK, ...
            for rot in range(1, 9):
                lump, mirrored = spr.lump_for(name, f, rot)
                ids.append(spr.frame(lump, shaded, mirrored, again=True, tr=tr))
        for f in attack + pain:
            lump, mirrored = spr.lump_for(name, f, 1)
            ids.append(spr.frame(lump, shaded, mirrored, again=True, tr=tr))
        for f in death:
            ids.append(spr.frame(spr.lump_for(name, f, 0)[0], shaded, False, again=True, tr=tr))
        fr[block] = ids
    if COOP:
        assert fr["PLAY3"][-1] == fr["PLAY"][0] + 4 * M_FRAMES - 1, "the players' blocks are not in a row"
    out = []
    for t in m.things:
        if not kept(t):
            continue
        if t.type in MONSTERS:
            kind, name, hp = MONSTERS[t.type]
            frame = 0
        elif t.type in ITEMS:
            kind, lump = ITEMS[t.type]
            if lump not in spr.lumps:
                print(f"thing {t.type}: no sprite {lump}", file=sys.stderr)
                continue
            frame, hp = spr.frame(lump, True), 0
        else:
            continue
        out.append(dict(x=t.x, y=t.y, kind=TK[kind], frame=frame, hp=hp,
                        ang=(t.angle * 256 // 360) & 255, ss=locate_ss(m, t.x, t.y), skills=t.flags & 7))
    return out, fr


def ram_layout(tabs, nsect, ntex, nshades):
    """{name: C64 address} of the RAM image's arrays, first fit in the two
    rooms, and the rooms' lengths; None if they do not fit."""
    blobs = [(n, len(b), 256) for n, b in tabs]
    blobs += [(n, nsect, 1) for n in SECT_NAMES]
    blobs += [(n, ntex + 1, 1) for n in TEX_NAMES]
    blobs.append(("tx_avg", nshades * (ntex + 1), 1))   # a flat colour for each shade: far walls
    used = [0, 0]
    syms = {}
    for name, size, align in sorted(blobs, key=lambda b: -b[1]):
        for k, (lo, hi) in enumerate(ROOMS):
            at = lo + used[k]
            pad = (-at) % align
            if at + pad + size <= hi:
                used[k] += pad + size
                syms[name] = at + pad
                break
        else:
            return None
    return syms, used


SECT_NAMES = ("fl_lo", "fl_hi", "ce_lo", "ce_hi", "sec_light", "sec_fcol", "sec_ccol", "sec_flags")
TEX_NAMES = ("tx_a0", "tx_a1", "tx_a2", "tx_s0", "tx_s1", "tx_s2", "tx_l0", "tx_l1", "tx_wmask", "tx_H0", "tx_H1")
ROOMS = ((RAM_C64, RAM_END), (RAM_HI, RAM_HI_END))
GAME_ROOM = RAM_GAME_END - RAM_GAME
LIMITS = (254, 240, 224, 208, 192, 176, 160, 144, 128, 112, 96, 80, 64)
TCAP = 255 - 16                  # things a zone may hold (SPARE_THINGS more for fireballs and drops)
DROPS = 32                       # level things for what dead monsters drop
THREC = 16                       # a level thing: x, y, kind, frame, angle, health, state, timer, moved
ZREC = 32                        # a zone's entry in the zone table
NZMAX = 48
OVL_X = 0xFD0000                 # the program's overlay (dume.s), copied there at start
PRG_X = 0xFE0000                 # the program itself (build.py), for the level chain
MENU_X = 0xFF0000                # the menu (build.py, dume_menu.s), for run/stop's quit
DATA_END = OVL_X


COOP_SKIP = {"E4M7", "E4M9"}      # too many zones for a co-op build (its things: 120 and 72 zones of 48)


def coop_levels():
    """the levels a co-op build can make (dume-mp-eXmY.reu), in game order:
    the menu's MULTIPLAYER levels (quick match starts at the first)"""
    return [f"E{e}M{k}" for e in range(1, 5) for k in range(1, 10) if f"E{e}M{k}" not in COOP_SKIP]


def next_map(name):
    """the map the exit leads to (the secret exits are not done): None after E4M8;
    in a co-op build, the next one a co-op build can make (COOP_SKIP)"""
    e, k = int(name[1]), int(name[3])
    if k == 9:
        nxt = f"E{e}M{ {1: 4, 2: 6, 3: 7, 4: 3}[e] }"
    elif k == 8:
        nxt = f"E{e + 1}M1" if e < 4 else None
    else:
        nxt = f"E{e}M{k + 1}"
    if COOP and nxt in COOP_SKIP:
        return next_map(nxt)
    return nxt


def reu_name(name):
    """the REU image of a map on the Ultimate's USB stick (build.py); a co-op
    build's (DUME_COOP=1, the multiplayer images the menu's MULTIPLAYER line
    loads) dume-mp-eXmY.reu, so both kinds can be in one folder"""
    if COOP:
        return f"dume-mp-{name.lower()}.reu"
    return "dume.reu" if name == "E1M1" else f"dume-{name.lower()}.reu"


def zone_stats(m, zones, ss_sec, glines, movers, line_secs, thing_secs, sect_tex):
    """per zone: loaded sectors (sorted), textures (at most), movers, game lines, things at the start
    (thing_secs: each skill's things' sectors; the most of any one skill)"""
    out = []
    for z in zones:
        ld = z["loaded"]
        lines = [i for i, g in enumerate(glines) if g.get("boss") or line_secs[g["line"]] & ld]
        mvs = sorted({k for k, mv in enumerate(movers) if mv["sector"] in ld}
                     | {glines[i]["mover"] for i in lines if glines[i]["mover"] != 0xFF})
        tex = set()
        for s in ld:
            tex |= sect_tex[s]
        out.append(dict(loaded=sorted(ld), home=z["home"], tex=tex, movers=mvs, lines=lines,
                        things=max(sum(1 for s in ts if s in ld) for ts in thing_secs)))
    return out


def convert(wadpath, mapname, budget):
    w = wadlib.Wad(wadpath)
    m = w.map(mapname)
    pal = w.palette()
    cmaps = w.colormaps()
    flats = {}
    ns = len(m.sectors)
    report = []

    # sectors: colours from the average of each flat, lit like the sector
    def flat_colour(name, light, ceiling):
        if name == "F_SKY1":
            return None
        if name not in flats:
            d = w.flat(name)
            rgb = [sum(pal[b][k] for b in d) / len(d) for k in range(3)]
            flats[name] = nearest(pal, rgb)
        lev = max(0, min(31, ((15 - (light >> 4)) * 2 * 32 // 16) - 10 + (2 if ceiling else 0)))   # a middle distance
        return cmaps[lev][flats[name]]

    # textures used, and how far each wall needs a texture's column to run
    names = sorted({t for s in m.sides for t in (s.upper, s.lower, s.middle) if t != "-"})
    tsize = {n: w.texture_size(n) for n in names}
    need = {n: tsize[n][1] for n in names}         # texels a column must hold (full res)
    sky = [s.ceilpic == "F_SKY1" for s in m.sectors]

    def use(tex, tmid_ref, top, height, rowoff, moving=False):
        """a wall from world height `top' down `height' units, texel 0 at
        world height tmid_ref (+ rowoff); returns the texel at its top.  Next
        to a moving sector the top texel can be anything on the way."""
        if tex == "-" or height <= 0:
            return 0
        H = tsize[tex][1]
        t0 = (tmid_ref - top + rowoff) % H
        need[tex] = max(need[tex], (H if moving else t0) + height + 2)
        return t0

    movers, glines, dests, skipped = specials(m)
    mv_of = {mv["sector"]: mv for mv in movers}
    unknown = sorted({ld.special for ld in m.lines
                      if ld.special and ld.special not in SPECIALS and ld.special not in SPECIALS_NONE}
                     | set(skipped))

    def states(si):
        """the (floor, ceiling) pairs sector si can have: as in the WAD, and
        at the other end of its mover's travel"""
        sec = m.sectors[si]
        out = [(sec.floor, sec.ceil)]
        mv = mv_of.get(si)
        if mv:
            out.append((mv["act"], sec.ceil) if mv["floor"] else (sec.floor, mv["act"]))
        return out

    # --- the segs, as the whole map has them ----------------------------------
    segs = []
    for sg in m.segs:
        ld = m.lines[sg.line]
        side = m.sides[ld.right if sg.side == 0 else ld.left]
        other = None
        if ld.flags & wadlib.ML_TWOSIDED and ld.left != 0xFFFF:
            other = m.sides[ld.left if sg.side == 0 else ld.right]
        bsec = other.sector if other else None
        dynamic = side.sector in mv_of or bsec in mv_of
        mid, up, lo = side.middle, side.upper, side.lower
        if other is None:
            up = lo = "-"
        else:
            mid = "-"                               # masked middles are not drawn
            if sky[side.sector] and sky[other.sector]:
                up = "-"
        tt = None                                   # texel at the top: mid, upper, lower
        keep_up = keep_lo = False
        for (ffl, fce) in states(side.sector):
            for (bfl, bce) in (states(bsec) if other else [(0, 0)]):
                t = [0, 0, 0]
                if other is None:
                    ref = ffl + tsize[mid][1] if (ld.flags & wadlib.ML_DONTPEGBOTTOM and mid != "-") else fce
                    t[0] = use(mid, ref, fce, fce - ffl, side.yoff, dynamic)
                else:
                    if bce < fce and up != "-":
                        ref = fce if ld.flags & wadlib.ML_DONTPEGTOP else bce + tsize[up][1]
                        t[1] = use(up, ref, fce, fce - bce, side.yoff, dynamic)
                        keep_up = True
                    if bfl > ffl and lo != "-":
                        ref = fce if ld.flags & wadlib.ML_DONTPEGBOTTOM else bfl
                        t[2] = use(lo, ref, bfl, bfl - ffl, side.yoff, dynamic)
                        keep_lo = True
                if tt is None:
                    tt = t                          # the WAD's state (a moving seg's are worked out as it runs)
        if other is not None:
            up = up if keep_up else "-"
            lo = lo if keep_lo else "-"
        v1, v2 = m.vertices[sg.v1], m.vertices[sg.v2]
        length = round(math.hypot(v2.x - v1.x, v2.y - v1.y))
        contrast = 0x40 if v1.y == v2.y else 0x80 if v1.x == v2.x else 0   # -1 / +1 light
        flags = ((1 if ld.flags & wadlib.ML_DONTPEGBOTTOM else 0) | (2 if ld.flags & wadlib.ML_DONTPEGTOP else 0)
                 | (4 if other is not None else 0) | (8 if dynamic else 0) | contrast)
        assert all(0 <= t < 256 for t in tt)
        segs.append(dict(v=(v1.x, v1.y, v2.x, v2.y), u=sg.offset + side.xoff, length=length, front=side.sector,
                         back=bsec, tex=[mid, up, lo], flags=flags, tt=tt, yoff=side.yoff, line=sg.line,
                         side=side, dynamic=dynamic, pegb=bool(ld.flags & wadlib.ML_DONTPEGBOTTOM)))
    plain = {}

    def plain_wall(i):
        """seg i as a one-sided wall: its back sector is not loaded"""
        if i not in plain:
            sg = segs[i]
            side = sg["side"]
            tex = next((t for t in (side.upper, side.lower, side.middle) if t != "-"), names[0])
            fs = m.sectors[sg["front"]]
            ref = fs.floor + tsize[tex][1] if sg["pegb"] else fs.ceil
            t0 = use(tex, ref, fs.ceil, fs.ceil - fs.floor, side.yoff, sg["dynamic"])
            plain[i] = (tex, t0)
        return plain[i]

    # --- zones ----------------------------------------------------------------
    sees = dz.reject(w, mapname, ns)
    start = next(t for t in m.things if t.type == 1)
    sect_tex0 = [set() for _ in range(ns)]
    for s in m.sides:
        sect_tex0[s.sector] |= {t for t in (s.upper, s.lower, s.middle) if t != "-"}
    split = None

    def virtual(limit):
        """sectors that see too much cut into parts (dume_zones.Split): the
        zones are made of sectors and parts, `virtual' sectors"""
        nonlocal split
        split = dz.Split(m, sees, limit, prev=split, keep={mv["sector"] for mv in movers})
        vb = split.vbase
        ls = [{v for s in (ld.right, ld.left) if s != 0xFFFF for v in split.parts.get(m.sides[s].sector,
                                                                                     [m.sides[s].sector])}
              for ld in m.lines]
        return (split.vss, vb, ls, [sect_tex0[b] for b in vb], dz.ways(m, split.adj, split.parts))
    def capped_cut(limit, s0, ss_sec, line_secs, thing_secs, sect_tex, way, primary, too_big, tproom):
        """Zones cut to three limits, for maps where one limit on things leaves
        sectors home nowhere: the game's tables are as big as the most movers,
        the most lines and the most things in any zone, so one zone busy with
        lines leaves the others less room for things.  The things a sector
        needs set the things' limit; the room left is shared by the lines and
        movers, in the proportion the sectors need them, and every zone is
        held to all three (counted as zone_stats counts them).
        -> (zones, primary, too_big, stats), or None if no limits make every
        sector a home."""
        nv = len(split.vbase)
        tw = [[0] * nv for _ in thing_secs]             # each skill's things in a sector
        for k, ts in enumerate(thing_secs):
            for v in ts:
                tw[k][v] += 1
        lines_of = [set() for _ in range(nv)]           # the game lines a loaded sector brings
        movers_of = [set() for _ in range(nv)]          # and the movers: its own, its lines'
        for i, g in enumerate(glines):
            for v in line_secs[g["line"]]:
                lines_of[v].add(i)
                if g["mover"] != 0xFF:
                    movers_of[v].add(g["mover"])
        for k, mv in enumerate(movers):                 # (a mover's sector is never split)
            movers_of[mv["sector"]].add(k)

        def count(secs):
            ln, mvs = set(), set()
            for v in secs:
                ln |= lines_of[v]
                mvs |= movers_of[v]
            return max(sum(t[v] for v in secs) for t in tw), len(ln), len(mvs)
        homes = [v for v in range(nv) if primary[v] >= 0] + list(too_big)
        needs = [count(split.sees[v] | split.adj[v]) for v in homes]
        t_most, l_most, m_most = (max(n[i] for n in needs) for i in range(3))
        room = GAME_ROOM - tproom - (t_most + SPARE_THINGS) * 13
        if t_most > TCAP or room < l_most * 10 + m_most * 7:
            return None
        f = room / (l_most * 10 + m_most * 7 or 1)
        lcap, mcap = min(255, int(l_most * f)), min(255, int(m_most * f))
        while lcap * 10 + mcap * 7 > room:
            lcap, mcap = max(l_most, lcap - 1), max(m_most, mcap - 1)

        def fit(secs):
            t, ln, mvs = count(secs)
            return t <= t_most and ln <= lcap and mvs <= mcap
        zones, primary, too_big = dz.cut(m, split.sees, s0, limit, split.adj, way, fit=fit)
        if too_big:
            return None
        return zones, primary, too_big, zone_stats(m, zones, ss_sec, glines, movers, line_secs, thing_secs, sect_tex)
    spr_lumps = w.between(["S_START", "SS_START"], ["S_END", "SS_END"])
    spots = [t for t in m.things if kept(t)
             and (t.type in MONSTERS or (t.type in ITEMS and ITEMS[t.type][1] in spr_lumps))]
    spot_ss = [locate_ss(m, t.x, t.y) for t in spots]
    left_out = sorted({t.type for t in m.things if kept(t)
                       and t.type not in MONSTERS and t.type not in ITEMS and t.type not in (1, 2, 3, 4, 11)})
    tabs = tables()
    tabs.append(("lighttab", bytes(1024)))         # (its size; filled in below)
    why = None
    for limit in LIMITS:
        ss_sec, vbase, line_secs, sect_tex, way = virtual(limit)
        s0 = ss_sec[locate_ss(m, start.x, start.y)]
        # each skill's things' sectors: a zone holds the most of any one skill
        # (a thing of another skill is gone, and the zone switch skips it)
        thing_secs = [[ss_sec[k] for k, t in zip(spot_ss, spots) if t.flags & b] for b in SETS]
        weight = [0] * len(vbase)                   # (for the cut: a sector's most of any skill)
        for ts in thing_secs:
            w1 = [0] * len(vbase)
            for v in ts:
                w1[v] += 1
            weight = [max(a, b) for a, b in zip(weight, w1)]
        tcap = TCAP
        tproom = 6 * max(1, len(dests))             # the teleporters' places, in every zone's tables
        while True:                                 # the things a zone may hold, then fewer
            zones, primary, too_big = dz.cut(m, split.sees, s0, limit, split.adj, way, weight, tcap)
            st = zone_stats(m, zones, ss_sec, glines, movers, line_secs, thing_secs, sect_tex)
            nmv = max(1, max(len(z["movers"]) for z in st))
            nln = max(1, max(len(z["lines"]) for z in st))
            nth = max(z["things"] for z in st)
            if nmv * 7 + nln * 10 + (nth + SPARE_THINGS) * 13 + tproom <= GAME_ROOM or tcap <= 64:
                break
            tcap -= 16
        if too_big:
            got = capped_cut(limit, s0, ss_sec, line_secs, thing_secs, sect_tex, way, primary, too_big, tproom)
            if got:
                zones, primary, too_big, st = got
        # the last resort: a sector still home nowhere for its things is a zone of its own,
        # whose things beyond the table's room wait in the level's state (the zone switch
        # loads MAP_NTHINGS at most), so the viewer is never in a sector its zone lacks
        crowded = []
        for v in too_big:
            nd = split.sees[v] | split.adj[v] | {v}
            if len(nd) <= limit:
                primary[v] = len(zones)
                crowded.append(len(zones))
                zones.append(dict(home={v}, loaded=nd, own={v}))
        if crowded:
            too_big = [v for v in too_big if primary[v] < 0]
            st = zone_stats(m, zones, ss_sec, glines, movers, line_secs, thing_secs, sect_tex)
        nsect = max(len(z["loaded"]) for z in st) + 1           # and a sector for movers not loaded
        ntex = max(len(z["tex"]) for z in st)
        nmv = max(1, max(len(z["movers"]) for z in st))
        nln = max(1, max(len(z["lines"]) for z in st))
        nth = max(z["things"] for z in st)
        if crowded:                                 # as many things as the room leaves, all of the other zones'
            nth = max([z["things"] for i, z in enumerate(st) if i not in crowded]
                      + [min(nth, (GAME_ROOM - nmv * 7 - nln * 10 - tproom) // 13 - SPARE_THINGS)])
        game = nmv * 7 + nln * 10 + (nth + SPARE_THINGS) * 13 + tproom
        if len(zones) > NZMAX:
            why = f"{len(zones)} zones (at most {NZMAX})"
        elif nth + SPARE_THINGS > 255:
            why = f"{nth} things in a zone (at most {255 - SPARE_THINGS})"
        elif game > GAME_ROOM:
            why = f"the game's tables take {game} bytes (room for {GAME_ROOM})"
        elif ram_layout(tabs, nsect, ntex, 8) is None:
            why = f"{nsect - 1} sectors and {ntex} textures do not fit the RAM image"
        elif max(len(z["movers"]) for z in st) > 255 or max(len(z["lines"]) for z in st) > 255:
            why = "more than 255 movers or game lines in a zone"
        else:
            why = None
            break
    if why:
        raise SystemExit(f"{mapname}: {why}, even in zones of {LIMITS[-1]} sectors")
    for sp, ids in split.parts.items():
        report.append(f"sector {sp} sees too much: cut by position into {len(ids)} parts")
    for i in crowded:
        report.append(f"sector {vbase[next(iter(zones[i]['home']))]} sees too many things: a zone of its own, "
                      f"with room for {nth} of its {st[i]['things']} (the rest wait)")
    if too_big:
        report.append(f"sectors that see more than {limit}, or too many things, and are home nowhere: "
                      f"{sorted({vbase[v] for v in too_big})}")
    # a seg's sectors as the zones have them: a split sector's part across it
    seg_front, seg_back = [None] * len(segs), [None] * len(segs)
    for k, ss in enumerate(m.subsectors):
        for i in range(ss.first, ss.first + ss.count):
            seg_front[i] = ss_sec[k]
            b = segs[i]["back"]
            if b is not None and b in split.parts:
                x1, y1, x2, y2 = segs[i]["v"]
                ln = math.hypot(x2 - x1, y2 - y1) or 1
                seg_back[i] = ss_sec[locate_ss(m, (x1 + x2) / 2 - 2 * (y2 - y1) / ln,
                                               (y1 + y2) / 2 + 2 * (x2 - x1) / ln)]
            else:
                seg_back[i] = b
    zstart = primary[s0]
    assert zstart >= 0, f"{mapname}: the start's sector {s0} has no zone"
    nz = len(zones)
    scratch = nsect - 1

    # --- each zone's segs, subsectors, nodes and grid -------------------------
    # (before the textures: a wall turned one-sided can make a column longer)
    xs = [v.x for v in m.vertices]
    ys = [v.y for v in m.vertices]
    origin = (min(xs) & ~15, min(ys) & ~15)
    shift = 4
    while ((max(max(xs) - origin[0], max(ys) - origin[1]) + (1 << shift)) >> shift) > 255:
        shift += 1
    gox, goy = min(xs) & ~15, min(ys) & ~15
    gsh = 4
    while (max(xs) - gox) >> gsh >= 256:
        gsh += 1
    gw, gh = 256, ((max(ys) - goy) >> gsh) + 1
    lgrid = grid(m, gox, goy, gsh, gw, gh)
    for i, v in enumerate(lgrid):                   # a split sector's cells: their part
        if v in split.parts:
            lgrid[i] = ss_sec[locate_ss(m, gox + (i & 255) * (1 << gsh) + (1 << gsh) // 2,
                                        goy + (i >> 8) * (1 << gsh) + (1 << gsh) // 2)]
    zdata = []
    for zi, z in enumerate(st):
        local = {s: i for i, s in enumerate(z["loaded"])}
        zss = [k for k in range(len(m.subsectors)) if ss_sec[k] in local]
        recs = {}
        ztex = set()
        for k in zss:
            ss = m.subsectors[k]
            for i in range(ss.first, ss.first + ss.count):
                sg = segs[i]
                if seg_back[i] is not None and seg_back[i] not in local:
                    tex, t0 = plain_wall(i)
                    recs[i] = dict(back=0xFF, tex=[tex, "-", "-"], tt=[t0, 0, 0], flags=sg["flags"] & ~4)
                else:
                    recs[i] = dict(back=0xFF if seg_back[i] is None else local[seg_back[i]], tex=sg["tex"],
                                   tt=sg["tt"], flags=sg["flags"])
                ztex |= {t for t in recs[i]["tex"] if t != "-"}
        tid = {n: k + 1 for k, n in enumerate(sorted(ztex))}
        block = bytearray()
        ss_addr = {}
        for k in zss:
            ss = m.subsectors[k]
            while len(block) % 8:
                block.append(0)
            ss_addr[k] = len(block)
            block += bytes([local[ss_sec[k]], 0])
            for i in range(ss.first, ss.first + ss.count):
                sg, r = segs[i], recs[i]
                block += struct.pack("<hhhhhHBBBBBBBBBBH", *sg["v"], sg["u"], sg["length"],
                                     local[seg_front[i]], r["back"], tid.get(r["tex"][0], 0),
                                     tid.get(r["tex"][1], 0), tid.get(r["tex"][2], 0), r["flags"],
                                     r["tt"][0], r["tt"][1], r["tt"][2], sg["yoff"] & 255, sg["line"])
        # the BSP without the subtrees that hold no subsector of the zone
        keep = {}

        def prune(c):
            if c & wadlib.NF_SUBSECTOR:
                return c if (c & 0x7FFF) in ss_addr else None
            if c in keep:
                return keep[c]
            nd = m.nodes[c]
            r, l = prune(nd.right), prune(nd.left)
            keep[c] = c if (r is not None and l is not None) else (r if l is None else l)
            return keep[c]
        root = prune(len(m.nodes) - 1)
        assert root is not None and not root & wadlib.NF_SUBSECTOR, f"zone {zi}: no node left"
        order = []

        def visit(c):
            if c & wadlib.NF_SUBSECTOR or c in order:
                return
            order.append(c)
            nd = m.nodes[c]
            visit(keep[nd.right] if not nd.right & wadlib.NF_SUBSECTOR else nd.right)
            visit(keep[nd.left] if not nd.left & wadlib.NF_SUBSECTOR else nd.left)
        visit(root)
        while len(block) % 8:
            block.append(0)
        node_at = {c: len(block) + i * NODESTEP for i, c in enumerate(order)}
        for c in order:
            nd = m.nodes[c]
            ch, cnt = [], []
            for c2 in (nd.right, nd.left):
                if c2 & wadlib.NF_SUBSECTOR:
                    k = c2 & 0x7FFF
                    ch.append(ss_addr[k] >> 3)
                    cnt.append(m.subsectors[k].count)
                else:
                    t = keep[c2]
                    if t & wadlib.NF_SUBSECTOR:
                        ch.append(ss_addr[t & 0x7FFF] >> 3)
                        cnt.append(m.subsectors[t & 0x7FFF].count)
                    else:
                        ch.append(node_at[t] >> 3)
                        cnt.append(0)
            block += node_record(nd, ch, cnt, origin, shift) + bytes(NODESTEP - NODEREC)
        assert len(block) < 8 * 65536, f"zone {zi}: subsector and node records past 512 KB"
        g = bytes(0xFF if v == 0xFFFF or v not in local else local[v] for v in lgrid)
        zdata.append(dict(local=local, tid=tid, block=bytes(block), root=node_at[root] >> 3, grid=g,
                          ss_addr=ss_addr, nnodes=len(order), nss=len(zss)))
    ntex = max(len(zd["tid"]) for zd in zdata)

    # --- texture data: column by column -------------------------------------
    base = {}
    for n in names:
        W, H = tsize[n]
        _, _, rows = w.texture(n)
        collen = need[n] + 1
        cols = []
        for x in range(W):
            col = [rows[y][x] for y in range(H)]
            col = [c if c is not None else 0 for c in col]
            cols.append([col[y % H] for y in range(collen)])
        base[n] = (W, H, collen, cols)
    one = sum(w2 * collen for (w2, h2, collen, cols) in base.values())
    used = set()
    for (_, _, _, cols) in base.values():
        for c in cols:
            used.update(c)

    # --- how many shades fit the budget ---------------------------------------
    lay8 = ram_layout(tabs, nsect, ntex, 8)
    ram_len = sum(lay8[1])
    lvn = len(spots) + DROPS
    lvlen = lvn * THREC + len(movers) * 4 + len(glines)
    lvstep = -(-lvlen // 256) * 256                 # (a start state for each set of things, 256-aligned)
    fixed = 1024 + nz * ZREC + lvlen + len(SETS) * lvstep + 1024 + 2048
    for zd in zdata:
        fixed += ram_len + GAME_ROOM + 512 + 2 * lvn + len(zd["block"]) + len(zd["grid"]) + 1024
    zbytes = sum(ram_len + GAME_ROOM + 512 + 2 * lvn + len(zd["block"]) for zd in zdata)
    fixed += (zbytes // 0x80000 + 1) * max(ram_len + GAME_ROOM + 512 + 2 * lvn, max(len(zd["block"]) for zd in zdata))
    est = Sprites(w, cmaps, [0], pal, 0)            # the sprite frames' bytes: one shade of the shaded, the rest
    things(m, est)
    sp_one = sum(w2 * h2 for (lump, shaded, _tr), (_, w2, h2, *_r) in est.where.items() if shaded)
    fixed += sum(w2 * h2 for (lump, shaded, _tr), (_, w2, h2, *_r) in est.where.items() if not shaded)
    nshades = max(2, min(8, (budget - fixed) // (one + sp_one + 40 * 1024)))   # (and room for keeping blocks in one bank)
    levels = shade_levels(nshades)
    allused = set()
    for lev in levels:
        allused.update(cmaps[lev][c] for c in used)
    free = [i for i in range(1, 256) if i not in allused]
    if free:
        trans = free[-1]
        remap = None
    else:
        counts = {}                                 # the rarest colour gives way to its nearest neighbour
        for (_, _, _, cols) in base.values():
            for c in cols:
                for v in c:
                    for lev in levels:
                        counts[cmaps[lev][v]] = counts.get(cmaps[lev][v], 0) + 1
        trans = min(counts, key=lambda k: counts[k] if k else 1 << 30)
        remap = nearest(pal, pal[trans], avoid=(trans,))
    tabs[-1] = ("lighttab", light_table(nshades))
    syms, rlen = ram_layout(tabs, nsect, ntex, nshades)

    # --- XRAM image -----------------------------------------------------------
    xram = bytearray()
    xram += b"".join(bytes(pal[i]) + b"\0" for i in range(256))
    zt_x = len(xram)
    xram += bytes(nz * ZREC)

    def align(n):
        while len(xram) % n:
            xram.append(0)

    def one_bank(n):
        """the next n bytes in one 512 KB bank: an REU transfer wraps
        round within its bank (the 1750's address counter is 19 bits)"""
        if len(xram) >> 19 != (len(xram) + n - 1) >> 19:
            xram.extend(bytes(-len(xram) & 0x7FFFF))
    align(256)
    one_bank(3 * 256 + lvlen + len(SETS) * lvstep + 512)
    lv_x = len(xram)                                # the level's state, as play changes it
    xram += bytes(lvlen)
    align(256)
    lv0_x = len(xram)                               # and as it starts, for each set of things
    xram += bytes(len(SETS) * lvstep)
    align(256)
    lids_x = len(xram)                              # the loaded zone's things: their level numbers
    xram += bytes(512)
    # textures
    align(256)
    tex_info = {}
    for n in names:
        w2, h2, collen, cols = base[n]
        addr = len(xram)
        for lev in levels:
            cm = cmaps[lev]
            for c in cols:
                col = bytes(cm[v] for v in c)
                if remap is not None:
                    col = col.replace(bytes([trans]), bytes([remap]))
                xram += col
        tex_info[n] = dict(addr=addr, stride=w2 * collen, collen=collen, wmask=w2 - 1, h2=h2, H=tsize[n][1])
        assert w2 & (w2 - 1) == 0 and w2 <= 256, f"{n}: width {tsize[n][0]} not a power of two up to 256"
    # sprite frames: the records, then the pixels
    spr = Sprites(w, cmaps, levels, pal, trans)
    thinglist, frames = things(m, spr)
    assert len(thinglist) == len(spots)
    align(8)
    one_bank(8 * len(spr.frames))
    sprtab_x = len(xram)
    assert len(spr.frames) <= 8192, f"{len(spr.frames)} sprite frames"
    xram += bytes(8 * len(spr.frames))
    spr_x = len(xram)
    xram += spr.data
    xram[sprtab_x:sprtab_x + 8 * len(spr.frames)] = spr.records(spr_x)

    # the level's state: things, movers, game lines
    for sk, bits in enumerate(SETS):
        lv = bytearray()
        for t in thinglist:
            kind = t["kind"] if t["skills"] & bits else TK["NONE"]
            lv += struct.pack("<hhBBBBBBB", t["x"], t["y"], kind, t["frame"], t["ang"], t["hp"], 0, 0, 0)
            lv += bytes(THREC - 11)
        lv += bytes(DROPS * THREC)
        lv_mv = len(lv)
        for mv in movers:
            lv += struct.pack("<BBh", 0, 0, mv["rest"])
        lv_ln = len(lv)
        lv += bytes(len(glines))
        assert len(lv) == lvlen
        if sk == 0:
            xram[lv_x:lv_x + lvlen] = lv
        xram[lv0_x + sk * lvstep:lv0_x + sk * lvstep + lvlen] = lv

    # the RAM image's shared part: tables and textures
    avg = {}
    for n in names:
        _, _, rows = w.texture(n)
        px = [c for r in rows for c in r if c is not None] or [0]
        avg[n] = []
        for lev in levels:
            cm = cmaps[lev]
            rgb = [sum(pal[cm[c]][j] for c in px) / len(px) for j in range(3)]
            avg[n].append(nearest(pal, rgb, avoid=(trans,)))
    sect_rows = {k: [] for k in SECT_NAMES}
    for i, s in enumerate(m.sectors):
        sect_rows["fl_lo"].append(s.floor & 255)
        sect_rows["fl_hi"].append((s.floor >> 8) & 255)
        sect_rows["ce_lo"].append(s.ceil & 255)
        sect_rows["ce_hi"].append((s.ceil >> 8) & 255)
        sect_rows["sec_light"].append(min(15, s.light >> 4) | FLOOR_DAMAGE.get(s.special, 0) << 4)
        fc = flat_colour(s.floorpic, s.light, False)
        cc = flat_colour(s.ceilpic, s.light, True)
        skycol = nearest(pal, (88, 96, 120))
        sect_rows["sec_fcol"].append(skycol if fc is None else fc)
        sect_rows["sec_ccol"].append(skycol if cc is None else cc)
        sect_rows["sec_flags"].append(1 if sky[i] else 0)
    spawn_ss = [locate_ss(m, t["x"], t["y"]) for t in thinglist]
    zinfo = []
    for zi, (z, zd) in enumerate(zip(st, zdata)):
        rooms = [bytearray(n) for n in rlen]

        def put(name, data):
            for k, (lo, hi) in enumerate(ROOMS):
                if lo <= syms[name] < hi:
                    o = syms[name] - lo
                    assert o + len(data) <= len(rooms[k]), name
                    rooms[k][o:o + len(data)] = data
                    return
            raise AssertionError(name)
        for name, b in tabs:
            put(name, b)
        local = zd["local"]
        for k in SECT_NAMES:
            row = [sect_rows[k][vbase[s]] for s in z["loaded"]]
            if k == "sec_flags":                    # bits 1-7: the zone to go to from here, + 1 (0: home)
                row = [f | (0 if s in z["home"] or primary[s] < 0 else (primary[s] + 1) << 1)
                       for f, s in zip(row, z["loaded"])]
            put(k, bytes(row + [0] * (nsect - len(row))))
        tsoa = {k: [0] * (ntex + 1) for k in TEX_NAMES}
        zavg = bytearray(nshades * (ntex + 1))
        for n, i in zd["tid"].items():
            t = tex_info[n]
            for k, v in (("tx_a", t["addr"]), ("tx_s", t["stride"])):
                tsoa[k + "0"][i] = v & 255
                tsoa[k + "1"][i] = (v >> 8) & 255
                tsoa[k + "2"][i] = (v >> 16) & 255
            tsoa["tx_l0"][i] = t["collen"] & 255
            tsoa["tx_l1"][i] = t["collen"] >> 8
            tsoa["tx_wmask"][i] = t["wmask"]
            tsoa["tx_H0"][i] = t["H"] & 255
            tsoa["tx_H1"][i] = t["H"] >> 8
            for k in range(nshades):
                zavg[k * (ntex + 1) + i] = avg[n][k]
        for k, v in tsoa.items():
            put(k, bytes(v))
        put("tx_avg", bytes(zavg))
        # the game's tables: structures of arrays, in a room of their own
        game = bytearray()
        gsyms = {}

        def gput(name, vals, n, word=False):
            vals = list(vals) + [0] * (n - len(vals))
            gsyms[name] = RAM_GAME + len(game)
            game.extend(bytes(v & 255 for v in vals))
            if word:
                game.extend(bytes((v >> 8) & 255 for v in vals))
        zmv = z["movers"]
        mvl = {k: i for i, k in enumerate(zmv)}
        gput("mv_sec", [local.get(movers[k]["sector"], scratch) for k in zmv], nmv)
        gput("mv_kind", [MV_FLOOR if movers[k]["floor"] else 0 for k in zmv], nmv)
        gput("mv_speed", [movers[k]["speed"] for k in zmv], nmv)
        gput("mv_rest", [movers[k]["rest"] for k in zmv], nmv, True)
        gput("mv_act", [movers[k]["act"] for k in zmv], nmv, True)
        zln = z["lines"]
        for k in ("x1", "y1", "x2", "y2"):
            gput("ln_" + k, [glines[i][k] for i in zln], nln, True)
        gput("ln_kind", [glines[i]["kind"] for i in zln] + [0xFF] * (nln - len(zln)), nln)
        gput("ln_mv", [glines[i]["dest"] if glines[i]["dest"] is not None else
                       0xFF if glines[i]["mover"] == 0xFF else mvl[glines[i]["mover"]] for i in zln], nln)
        ntp = max(1, len(dests))                        # where the teleporters lead: the same in every zone
        gput("tp_x", [d["x"] for d in dests], ntp, True)
        gput("tp_y", [d["y"] for d in dests], ntp, True)
        gput("tp_a", [d["ang"] for d in dests], ntp)
        gput("tp_z", [max(0, primary[ss_sec[locate_ss(m, d["x"], d["y"])]]) for d in dests], ntp)
        maxth = nth + SPARE_THINGS
        for k in ("th_x", "th_y", "th_ss"):
            gput(k, [], maxth, True)
        for k in ("th_kind", "th_frame", "th_ang", "th_hp", "th_next", "th_st", "th_tm"):
            gput(k, [], maxth)
        assert len(game) <= GAME_ROOM
        if zi == 0:
            gsyms0 = gsyms
        assert gsyms == gsyms0
        ids = bytes(zmv) + bytes(256 - len(zmv)) + bytes(zln) + bytes(256 - len(zln))
        ths = bytearray()
        for k in range(lvn):
            a = 0
            if k < len(thinglist) and spawn_ss[k] in zd["ss_addr"]:
                a = zd["ss_addr"][spawn_ss[k]] >> 3
            ths += struct.pack("<H", a)
        zinfo.append(dict(rooms=rooms, game=bytes(game), ids=ids, ths=bytes(ths)))
    syms.update(gsyms0)

    # each zone's block: its RAM image, game tables, movers' and lines' level
    # numbers, its things' subsectors at the start; then (page aligned, the
    # zone's base: node and subsector numbers count from it) subsectors and
    # nodes; then the grid
    zt = bytearray()
    for zi, (zd, zx) in enumerate(zip(zdata, zinfo)):
        align(256)
        one_bank(sum(rlen) + len(zx["game"]) + len(zx["ids"]) + len(zx["ths"]))
        r0 = len(xram)
        xram += zx["rooms"][0]
        r1 = len(xram)
        xram += zx["rooms"][1]
        gx = len(xram)
        xram += zx["game"]
        idx = len(xram)
        xram += zx["ids"]
        thx = len(xram)
        xram += zx["ths"]
        align(256)
        one_bank(len(zd["block"]))                  # (subsectors and nodes are fetched by the REU)
        nb = len(xram)
        xram += zd["block"]
        align(256)
        grx = len(xram)
        xram += zd["grid"]
        z = st[zi]
        rec = (r0.to_bytes(3, "little") + r1.to_bytes(3, "little") + gx.to_bytes(3, "little")
               + nb.to_bytes(3, "little") + zd["root"].to_bytes(2, "little") + grx.to_bytes(3, "little")
               + idx.to_bytes(3, "little") + (idx + 256).to_bytes(3, "little") + thx.to_bytes(3, "little")
               + bytes([len(z["movers"]), len(z["lines"])]))
        zt += rec + bytes(ZREC - len(rec))
        zd.update(r0=r0, r1=r1, gx=gx, nb=nb, grx=grx)
    xram[zt_x:zt_x + len(zt)] = zt
    if len(xram) > min(budget, DATA_END):
        raise SystemExit(f"{mapname}: {len(xram)} bytes of XRAM (room for {min(budget, DATA_END)})")

    z0 = zdata[zstart]
    ram_parts = [(z0["r0"], ROOMS[0][0], rlen[0]), (z0["r1"], ROOMS[1][0], rlen[1]),
                 (z0["gx"], RAM_GAME, len(zinfo[zstart]["game"]))]
    nboss = sum(1 for g in glines if g.get("boss"))
    boss_tk = TK[MONSTERS[BOSSES[mapname][0]][0]] if mapname in BOSSES else 0
    consts = dict(SPRTAB_X=sprtab_x, MAP_NTHINGS=nth, MAP_MAXTH=nth + SPARE_THINGS, BOSS_LINES=nboss,
                  BOSS_TK=boss_tk, BOSS_EXIT=int(BOSSES.get(mapname, (0, ""))[1] == "exit"),
                   M_WALK=M_WALK, M_ATTACK=M_ATTACK, M_PAIN=M_PAIN, M_DEATH=M_DEATH, M_FRAMES=M_FRAMES)
    for sk, bits in enumerate(SKILL_BITS):         # each set's monsters, and its bosses
        bits = bits if bits in SETS else SETS[0]
        mine = [t for t in thinglist if t["skills"] & bits]
        consts[f"MAP_NMONS{sk}"] = min(255, sum(1 for t in mine if t["kind"] >= TK["TROOPER"]))
        consts[f"BOSS_N{sk}"] = sum(1 for t in mine if t["kind"] == boss_tk)
    consts.update({"TK_" + k: v for k, v in TK.items()})
    consts.update({"FR_" + k: (v[0] if isinstance(v, list) else v) for k, v in frames.items()})
    for k, v in frames.items():
        if isinstance(v, list):
            assert v == list(range(v[0], v[0] + M_FRAMES)), f"{k}: frames not in a row"
    nxt = next_map(mapname)
    zones_out = [dict(home=len(z["home"]), loaded=len(z["loaded"]), textures=len(zd["tid"]),
                      movers=len(z["movers"]), lines=len(z["lines"]), things=z["things"],
                      nodes=zd["nnodes"], subsectors=zd["nss"], bytes=len(zd["block"]))
                 for z, zd in zip(st, zdata)]
    info = dict(map=mapname, ram_parts=ram_parts, ram_len=sum(rlen) + len(zinfo[0]["game"]), syms=syms,
                root=z0["root"], nbase=z0["nb"],
                start=[start.x, start.y, (start.angle * 65536 // 360) & 0xFFFF],
                coop=COOP, starts=[[t.x, t.y, (t.angle * 65536 // 360) & 0xFFFF] for p in (1, 2, 3, 4)
                                   for t in [next((u for u in m.things if u.type == p), None)] if t],
                dm_starts=sum(1 for t in m.things if t.type == 11),
                nshades=nshades, levels=levels, trans=trans, remapped=remap is not None,
                origin=list(origin), bbshift=shift, nsect=nsect, ntex=ntex,
                grid_x=z0["grx"], grid_org=[gox, goy], grid_shift=gsh, grid_h=gh,
                nmovers=nmv, nlines=nln, ntp=max(1, len(dests)), consts=consts, scratch=scratch,
                sprite_bytes=len(spr.data), nframes=len(spr.frames),
                nnodes=len(m.nodes), nsegs=len(m.segs), nssec=len(m.subsectors),
                tex_bytes_one_shade=one, xram_len=len(xram), viewz=VIEWZ,
                zones=zones_out, nzones=nz, primary=primary, vbase=vbase,
                homes=[sorted(z["home"]) for z in st], loaded=[z["loaded"] for z in st], zstart=zstart, zt_x=zt_x, zone_limit=limit,
                lv_x=lv_x, lv0_x=lv0_x, lv0_step=lvstep if len(SETS) > 1 else 0, lv_len=lvlen, lv_mv=lv_mv, lv_ln=lv_ln, lv_n=lvn, lids_x=lids_x,
                level_things=len(thinglist), level_movers=len(movers), level_lines=len(glines),
                next=nxt, next_reu=reu_name(nxt) if nxt else "", left_out=left_out, specials_not_done=unknown,
                report=report, textures={n: dict(**tex_info[n]) for n in names})
    return bytes(xram), info


# The folder the levels' REU images are in on the Ultimate, tried after the
# file browser's folder and the home folder (DUME_DIR).
NEXT_DIR = os.environ.get("DUME_DIR", "/SD/vicx-demos")


def write_inc(info, path):
    s = info["syms"]
    lines = ["; dume_map.inc - generated by tools/dume_conv.py: the converted map's",
             f"; addresses and constants ({info['map']})", ""]
    for k, (x, c, n) in enumerate(info["ram_parts"]):
        lines += [f"MAP_RAM{k}_X    = ${x:06X}     ; XRAM offset of RAM part {k} (the start zone's)",
                  f"MAP_RAM{k}_C64  = ${c:04X}",
                  f"MAP_RAM{k}_LEN  = {n}"]
    nxt = info["next_reu"]
    lines += [
              f"MAP_START_X   = {info['start'][0]}",
              f"MAP_START_Y   = {info['start'][1]}",
              f"MAP_START_ANG = ${info['start'][2]:04X}",
              *([f"MAP_PLAYERS   = {len(info['starts'])}       ; (a co-op build: DUME_COOP) the players' starts",
                 *[f"MAP_START{i + 1}_X  = {x}\nMAP_START{i + 1}_Y  = {y}\nMAP_START{i + 1}_ANG = ${a:04X}"
                   for i, (x, y, a) in enumerate(info['starts']) if i],
                 f"MAP_DM_STARTS = {info['dm_starts']}       ; deathmatch starts in the map (not kept yet)"]
                if info['coop'] else []),
              f"MAP_SHADES    = {info['nshades']}",
              f"MAP_TRANS     = {info['trans']}       ; a palette entry no texture uses",
              f"MAP_ORG_X     = {info['origin'][0]}",
              f"MAP_ORG_Y     = {info['origin'][1]}",
              f"MAP_BBSHIFT   = {info['bbshift']}",
              f"MAP_NSECT     = {info['nsect']}       ; sectors in a zone, with the one for movers not loaded",
              f"MAP_SCRATCH   = {info['scratch']}       ; that one",
              f"MAP_NTEX      = {info['ntex']}       ; textures in a zone",
              f"MAP_NMOVERS   = {info['nmovers']}       ; moving sectors in a zone",
              f"MAP_NTP       = {info['ntp']}       ; places the level's teleporters lead to",
              f"MAP_NLINES    = {info['nlines']}       ; lines that do something, in a zone",
              f"MAP_NZONES    = {info['nzones']}",
              f"MAP_ZSTART    = {info['zstart']}       ; the zone the level starts in",
              f"ZT_X          = ${info['zt_x']:06X}     ; the zone table, 32 bytes a zone",
              f"LV_X          = ${info['lv_x']:06X}     ; the level's state: things, movers, game lines",
              f"LV0_X         = ${info['lv0_x']:06X}     ; the same as the level starts, with the medium things",
              f"LV0_STEP      = ${info['lv0_step']:04X}       ; then with the easy things, this much on",
              f"LV_LEN        = {info['lv_len']}",
              f"LV_MV         = {info['lv_mv']}       ; (offsets of the movers and lines in it)",
              f"LV_LN         = {info['lv_ln']}",
              f"LV_N          = {info['lv_n']}       ; level things, with room for drops",
              f"LV_NDROP      = {DROPS}",
              f"LIDS_X        = ${info['lids_x']:06X}     ; the loaded zone's things' level numbers",
              f"OVL_X         = ${OVL_X:06X}     ; the overlay, copied there at start",
              f"PRG_X         = ${PRG_X:06X}     ; the program (build.py): length, then from $0801",
              f"MENU_X        = ${MENU_X:06X}     ; the menu (build.py): the same",
              f"VIEWZ_EYE     = {info['viewz']}",
              f"GRID_ORG_X    = {info['grid_org'][0]}",
              f"GRID_ORG_Y    = {info['grid_org'][1]}",
              f"GRID_SHIFT    = {info['grid_shift']}",
              f"GRID_H        = {info['grid_h']}",
              f"LG_20480      = {LG(20480)}       ; log2 constants, 1024ths",
              f"LG_SCALE      = {LG(160 * 16 * 4096)}",
              f"LG_10430      = {LG(10430)}",
              f"NEXT_LEN      = {len(nxt)}       ; the next level's REU image (0: the last level)",
              ".pushseg", ".rodata",
              f'next_reu:     .byte "{nxt}"' if nxt else "next_reu:",
              f'NEXT_DIR_LEN  = {len(NEXT_DIR)}       ; where the images are, if neither the folder on show nor home has them',
              f'next_dir:     .byte "{NEXT_DIR}"',
              ".popseg", ""]
    for k, v in s.items():
        lines.append(f"{k:<13} = ${v:04X}")
    lines.append("")
    for k, v in info["consts"].items():
        lines.append(f"{k:<13} = {v}")
    open(path, "w", newline="\n").write("\n".join(lines) + "\n")


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("wad")
    ap.add_argument("map")
    ap.add_argument("out")
    ap.add_argument("--budget", type=int, default=15800 * 1024,
                    help="XRAM bytes the data may use (a 16 MB REU)")
    args = ap.parse_args()
    global SETS
    try:
        xram, info = convert(args.wad, args.map.upper(), args.budget)
    except SystemExit as e:                         # too big with both sets: the medium things alone
        print(f"{e}: with the medium things alone", file=sys.stderr)
        SETS = SKILL_BITS[:1]
        xram, info = convert(args.wad, args.map.upper(), args.budget)
        info["report"].append("the easy skills play the medium things (both sets do not fit)")
    os.makedirs(os.path.join(args.out, "dume"), exist_ok=True)
    open(os.path.join(args.out, "dume_xram.bin"), "wb").write(xram)
    json.dump(info, open(os.path.join(args.out, "dume_map.json"), "w"), indent=1)
    write_inc(info, os.path.join(args.out, "dume", "dume_map.inc"))
    zs = info["zones"]
    print(f"{info['map']}: {info['nnodes']} nodes, {info['nssec']} subsectors, {info['nsegs']} segs; "
          f"{info['nzones']} zone{'s' if info['nzones'] > 1 else ''} of up to {info['zone_limit']} sectors "
          f"(loaded {max(z['loaded'] for z in zs)}, textures {info['ntex']}, movers {info['nmovers']}, "
          f"game lines {info['nlines']}, things {info['consts']['MAP_NTHINGS']}); "
          f"{len(info['textures'])} textures x {info['nshades']} shades ({info['tex_bytes_one_shade']} bytes a shade); "
          f"{info['level_things']} things, {info['nframes']} sprite frames ({info['sprite_bytes']} bytes); "
          f"RAM image {info['ram_len']} bytes; XRAM {info['xram_len']} bytes; transparent {info['trans']}"
          f"{' (one colour remapped)' if info['remapped'] else ''}")
    for r in info["report"]:
        print(f"  {r}")
    if info["left_out"]:
        print(f"  things the engine does not have, left out: {info['left_out']}")
    if info["specials_not_done"]:
        print(f"  line specials not done: {info['specials_not_done']}")


if __name__ == "__main__":
    main()
