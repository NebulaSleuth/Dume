#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 Michael Hartman
"""Cut a map into zones for Dume, and say how it went.

Dume holds at most 254 sectors at a time (a sector is a byte, $FF none).
A zone is a set of `home' sectors, where the viewer may stand while the
zone is loaded, and with them every sector that can be seen from any of
them (the map's REJECT table) or touches one: the zone's `loaded' sectors,
254 at most.  The viewer's sector picks the zone; a sector at the edge of
a zone is home in its neighbour too, so stepping back over the edge does
not change zones again, and what is in the room with the viewer stays in
play across the change.

    dume_zones.py WAD [MAP ...] [--png DIR]

With no map, every ExMy of the WAD.  --png draws each map with its zones.
"""
import argparse
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import wad as wadlib  # noqa: E402

LIMIT = 254
TELEPORT = (39, 97, 125, 126)            # line specials that teleport


def reject(w, name, ns):
    """sees[a] = the sectors a can see (itself among them), from REJECT; all of them without one"""
    i = w.index(name)
    rj = next((w.lump(i + k) for k in range(1, 11) if w.lumps[i + k][0] == "REJECT"), b"")
    if len(rj) < (ns * ns + 7) // 8:
        return [set(range(ns)) for _ in range(ns)]
    sees = []
    for a in range(ns):
        row = set()
        for b in range(ns):
            bit = a * ns + b
            if not (rj[bit >> 3] >> (bit & 7)) & 1:
                row.add(b)
        row.add(a)
        sees.append(row)
    for a in range(ns):                                 # (seeing is mutual)
        for b in list(sees[a]):
            sees[b].add(a)
    return sees


def touching(m):
    ns = len(m.sectors)
    adj = [set() for _ in range(ns)]
    for ld in m.lines:
        if ld.left != 0xFFFF and ld.right != 0xFFFF:
            a, b = m.sides[ld.right].sector, m.sides[ld.left].sector
            if a != b:
                adj[a].add(b)
                adj[b].add(a)
    return adj


def cut(m, sees, start=0, limit=LIMIT):
    """-> zones [dict(home=set, loaded=set)], primary [zone of each sector], too_big [sectors that cannot be home]

    A zone grows from a seed by the neighbour that adds the fewest loaded
    sectors, until none fits; the next seed is a sector next to a zone
    already made.  Then each zone takes as home the sectors of its
    neighbours that touch it, while they fit."""
    ns = len(m.sectors)
    adj = touching(m)
    need = [sees[s] | adj[s] for s in range(ns)]        # what must be loaded with s as home
    # only sectors the viewer can walk to from the start are ever home; the
    # others (seen only, or reached by a teleporter the engine does not
    # have) are loaded where they are seen and need no zone of their own
    way = [set(a) for a in adj]                         # (a teleporter leads to its tagged sectors)
    for ld in m.lines:
        if ld.special in TELEPORT and ld.right != 0xFFFF:
            a = m.sides[ld.right].sector
            way[a] |= {k for k, sec in enumerate(m.sectors) if sec.tag == ld.tag}
    reach, todo = {start}, [start]
    while todo:
        for t in way[todo.pop()]:
            if t not in reach:
                reach.add(t)
                todo.append(t)
    too_big = [s for s in range(ns) if len(need[s]) > limit and s in reach]
    primary = [-1] * ns
    zones = []
    order = [start] + [s for s in range(ns) if s != start and s in reach]
    frontier = []
    while True:
        seed = next((s for s in frontier if primary[s] < 0 and len(need[s]) <= limit), None)
        if seed is None:
            seed = next((s for s in order if primary[s] < 0 and len(need[s]) <= limit), None)
        if seed is None:
            break
        home, loaded = {seed}, set(need[seed])
        primary[seed] = len(zones)
        while True:
            best, cost = None, None
            for h in home:
                for t in way[h]:
                    if primary[t] >= 0 or len(need[t]) > limit or t not in reach:
                        continue
                    c = len(need[t] - loaded)
                    if len(loaded) + c <= limit and (cost is None or c < cost):
                        best, cost = t, c
            if best is None:
                break
            home.add(best)
            loaded |= need[best]
            primary[best] = len(zones)
        zones.append(dict(home=home, loaded=loaded, own=set(home)))
        frontier = [t for z in zones for h in z["own"] for t in way[h] if primary[t] < 0 and t in reach] + frontier
    for z in zones:                                     # the edges are home on both sides
        grown = True
        while grown:
            grown = False
            for h in list(z["home"]):
                for t in adj[h]:
                    if t in z["home"] or len(need[t]) > limit or t not in reach:
                        continue
                    if t in z["own"] or len(z["loaded"] | need[t]) > limit:
                        continue
                    if not any(t in adj[o] for o in z["own"]):   # one sector deep only
                        continue
                    z["home"].add(t)
                    z["loaded"] |= need[t]
                    grown = True
    return zones, primary, too_big


def report(name, m, zones, primary, too_big):
    ns = len(m.sectors)
    homeless = [s for s in range(ns) if primary[s] < 0 and s in too_big]
    worst = max((len(z["loaded"]) for z in zones), default=0)
    small = sum(1 for z in zones if len(z["own"]) <= 2)
    state = "one zone" if len(zones) == 1 and not homeless else \
            f"{len(zones)} zones" if not homeless else f"{len(zones)} zones, {len(homeless)} sectors without one"
    return (f"{name}: {ns:4d} sectors; {state}; most loaded {worst}; "
            f"zones of 1-2 sectors {small}" + (f"; see too much: {too_big}" if too_big else ""))


def draw(path, m, zones, primary):
    import pngio
    xs = [v.x for v in m.vertices]
    ys = [v.y for v in m.vertices]
    x0, x1, y0, y1 = min(xs), max(xs), min(ys), max(ys)
    W = 1400
    sc = (W - 40) / max(1, x1 - x0)
    H = int((y1 - y0) * sc) + 40
    img = [[(16, 16, 20, 255)] * W for _ in range(H)]
    pal = [(230, 80, 80), (90, 200, 90), (90, 140, 255), (240, 210, 70), (220, 110, 230), (80, 220, 220),
           (250, 150, 60), (160, 160, 255), (180, 230, 120), (255, 130, 170), (130, 200, 255), (200, 200, 200)]

    def line(a, b, col, thick):
        ax, ay = 20 + (a.x - x0) * sc, H - 20 - (a.y - y0) * sc
        bx, by = 20 + (b.x - x0) * sc, H - 20 - (b.y - y0) * sc
        steps = int(max(abs(bx - ax), abs(by - ay))) + 1
        for k in range(steps + 1):
            x, y = int(ax + (bx - ax) * k / steps), int(ay + (by - ay) * k / steps)
            for dx in range(thick):
                for dy in range(thick):
                    if 0 <= x + dx < W and 0 <= y + dy < H:
                        img[y + dy][x + dx] = col

    for ld in m.lines:
        a, b = m.vertices[ld.v1], m.vertices[ld.v2]
        secs = [m.sides[s].sector for s in (ld.right, ld.left) if s != 0xFFFF]
        zs = {primary[s] for s in secs}
        if -1 in zs:
            col, thick = (255, 255, 255, 255), 3            # a sector with no zone
        elif len(zs) > 1:
            col, thick = (255, 255, 255, 255), 2            # a zone's edge
        else:
            col, thick = pal[zs.pop() % len(pal)] + (255,), 2 if len(secs) == 1 else 1
        line(a, b, col, thick)
    pngio.write(path, W, H, img)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("wad")
    ap.add_argument("maps", nargs="*")
    ap.add_argument("--png", default=None)
    args = ap.parse_args()
    w = wadlib.Wad(args.wad)
    maps = [n.upper() for n in args.maps] or [f"E{e}M{k}" for e in range(1, 5) for k in range(1, 10)
                                               if w.has(f"E{e}M{k}")]
    for name in maps:
        m = w.map(name)
        sees = reject(w, name, len(m.sectors))
        start = next((t for t in m.things if t.type == 1), None)
        s0 = 0
        if start is not None:
            from dume_conv import locate
            s0 = locate(m, start.x, start.y)
        zones, primary, too_big = cut(m, sees, s0)
        print(report(name, m, zones, primary, too_big))
        if args.png:
            os.makedirs(args.png, exist_ok=True)
            draw(os.path.join(args.png, f"{name.lower()}-zones.png"), m, zones, primary)


if __name__ == "__main__":
    main()
