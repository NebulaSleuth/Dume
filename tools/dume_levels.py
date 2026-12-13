#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 Michael Hartman

"""The table of notes/dume-levels.md, from a build of every level.

  python tools/dume_levels.py WAD STATS > table.md

STATS is a folder with, for each map, <MAP>.json (the converter's
build/dume_map.json) and <MAP>.log (the output of build.py: "built" when it
ends in a PRG).  Per level it prints a row of zone and size figures and a
line of what still stops the level being played as Freedoom has it.
"""

import json
import os
import sys
from collections import Counter

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import dume_conv as C  # noqa: E402
import wad as W  # noqa: E402

MAPS = [f"E{e}M{n}" for e in range(1, 5) for n in range(1, 10)]

# the things the engine does not have, by kind (map thing type -> name)
MONSTERS = {3006: "lost soul", 3005: "cacodemon", 3003: "baron", 16: "cyberdemon", 7: "spider mastermind"}
WEAPONS = {2002: "chaingun", 2003: "rocket launcher", 2004: "plasma gun", 2006: "BFG", 2005: "chainsaw"}
AMMO = {2010: "rocket", 2046: "box of rockets", 2047: "cell", 17: "cell pack"}
POWER = {8: "backpack", 2022: "invulnerability", 2023: "berserk", 2024: "invisibility", 2025: "radiation suit",
         2026: "computer map", 2045: "light amplification"}
# line specials (the ones a level here has that the converter leaves out)
SPECIAL_NAMES = {
    3: "W1 door close", 5: "W1 floor up to lowest ceiling", 6: "W1 fast crusher", 16: "W1 door close, opens after 30 s",
    18: "S1 floor up to next", 20: "S1 floor up to next, change texture", 22: "W1 floor up to next, change texture",
    25: "W1 crusher", 33: "D1 red door, stays open", 36: "W1 floor down to highest + 8, fast",
    38: "W1 floor down to lowest", 53: "W1 perpetual platform", 56: "W1 floor up to ceiling - 8, crushing",
    61: "SR door open, stays", 62: "SR lift", 68: "SR floor up to next, change texture", 69: "SR floor up to next",
    77: "WR fast crusher", 107: "WR fast door close", 119: "W1 floor up to next", 123: "SR fast lift",
    127: "S1 fast stairs 16", 130: "W1 floor up to next, fast", 141: "W1 silent crusher"}
EXITS = (11, 51, 52, 124)


def names(types, table):
    return [table[t] for t in sorted(types, key=lambda t: list(table).index(t)) if t in table]


def level(w, mp, stats):
    m = w.map(mp)
    info = json.load(open(os.path.join(stats, mp + ".json")))
    assert info["map"] == mp, (mp, info["map"])
    log = open(os.path.join(stats, mp + ".log"), errors="replace").read()
    built = "built" if "dume: dume.prg" in log else "FAILED"
    zs = info["zones"]
    row = [mp, built, f"{info['nzones']} ({info['zone_limit']})", max(z["loaded"] for z in zs),
           f"{max(z['textures'] for z in zs)}/{len(info['textures'])}", info["nshades"],
           f"{max(z['movers'] for z in zs)}/{info['level_movers']}",
           f"{max(z['lines'] for z in zs)}/{info['level_lines']}",
           f"{max(z['things'] for z in zs)}/{info['level_things']}",
           " + ".join(str(p[2]) for p in info["ram_parts"]), f"{info['xram_len'] / 2**20:.1f}"]

    # what stops it: from the map itself, as the converter sees it
    things = [t for t in m.things if t.flags & 2 and not t.flags & 16]
    kinds = Counter(t.type for t in things)
    _, _, _, skipped = C.specials(m)
    unknown = sorted({ld.special for ld in m.lines if ld.special and ld.special not in C.SPECIALS
                      and ld.special not in C.SPECIALS_NONE})
    exits = sorted({ld.special for ld in m.lines if ld.special in EXITS})
    out = []
    mons = [f"{MONSTERS[t]} ({kinds[t]})" for t in MONSTERS if kinds[t] and t not in C.MONSTERS]
    if mons:
        out.append("monsters left out: " + ", ".join(mons))
    if any(s.tag == 666 for s in m.sectors) and C.BOSSES.get(mp, (0, ""))[1] != "lower":
        out.append("a boss's death lowers the sectors tagged 666: not done, they stay up")
    if not exits and C.BOSSES.get(mp, (0, ""))[1] != "exit":
        out.append("no exit line: the level ends when its boss dies (not done)")
    for label, table in (("weapons", WEAPONS), ("their ammunition", AMMO), ("power-ups", POWER)):
        got = names([t for t in kinds if t in table and t not in C.ITEMS], table)
        if got:
            out.append(f"{label} left out: " + ", ".join(got))
    if unknown:
        out.append("line specials not done: " + ", ".join(f"{s} ({SPECIAL_NAMES.get(s, '?')})" for s in unknown))
    if skipped:
        out.append("specials skipped, their sector has a mover with another end: "
                   + ", ".join(f"{s} ({SPECIAL_NAMES.get(s, '?')})" for s in skipped))
    nmon = sum(n for t, n in kinds.items() if t in C.MONSTERS)
    allmon = nmon + sum(kinds[t] for t in MONSTERS if t not in C.MONSTERS)
    if allmon > 255:
        out.append(f"{allmon} monsters: the end screen counts them in a byte, as 255 at most")
    if 51 in exits or 124 in exits:
        out.append("the secret exit leads to the next level, not the secret one")
    return row, out, info.get("report", [])


def main():
    wadpath, stats = sys.argv[1], sys.argv[2]
    w = W.Wad(wadpath)
    rows, notes = [], []
    for mp in MAPS:
        row, out, report = level(w, mp, stats)
        rows.append("| " + " | ".join(str(c) for c in row) + " |")
        notes.append(f"- {mp}: " + ("; ".join(report + out) + "." if report or out else "nothing left out."))
    print("| Map | Built | Zones (sectors at most) | Most loaded | Textures zone/level | Shades | "
          "Movers zone/level | Lines zone/level | Things zone/level | RAM image parts (bytes) | XRAM MB |")
    print("|---|---|---|---|---|---|---|---|---|---|---|")
    print("\n".join(rows))
    print()
    print("\n".join(notes))


if __name__ == "__main__":
    main()
