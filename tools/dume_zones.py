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
sys.path.insert(1, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "kit", "vicxkit"))  # pngio (the vicx-kit)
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


def ways(m, adj, parts=None):
    """where the viewer can go from each sector: its neighbours, and from a
    teleporter's sector the sectors it leads to (parts: a split sector's
    parts, by the sector)"""
    parts = parts or {}
    way = [set(a) for a in adj]
    for ld in m.lines:
        if ld.special in TELEPORT and ld.right != 0xFFFF:
            dest = set()
            for k, sec in enumerate(m.sectors):
                if sec.tag == ld.tag:
                    dest |= set(parts.get(k, [k]))
            for a in parts.get(m.sides[ld.right].sector, [m.sides[ld.right].sector]):
                way[a] |= dest
    return way


class Split:
    """A sector that sees more than a zone holds is cut by position into
    parts, each a few of its subsectors, with what each part can see worked
    out by casting rays over a raster of the map (8 units a cell; one-sided
    walls stop a ray, heights are not looked at, so a part sees too much
    rather than too little), kept to what the REJECT table lets the sector
    see, with every sector next to a seen one added (rays can miss a narrow
    opening).  The parts are numbered after the map's sectors.

    vss[k]: subsector k's sector or part; vbase[v]: the map's sector of v;
    sees, adj: as reject() and touching(), over sectors and parts;
    parts: {sector: [its parts]}; failed: sectors no split brought under
    the limit."""

    CELL = 8

    def __init__(self, m, sees, limit=LIMIT, log=None, prev=None, keep=()):
        ns = len(m.sectors)
        adj = touching(m)
        self.m = m
        ss_sec = []
        for ss in m.subsectors:
            sg = m.segs[ss.first]
            ld = m.lines[sg.line]
            ss_sec.append(m.sides[ld.right if sg.side == 0 else ld.left].sector)
        self.vss = list(ss_sec)
        self.vbase = list(range(ns))
        self.parts = {}
        self.failed = []
        big = [s for s in range(ns) if len(sees[s] | adj[s]) > limit and s not in keep]
        vsees = [set(x) for x in sees]
        vadj = [set(x) for x in adj]
        self.vcache = {}
        if big:
            try:
                import numpy
            except ImportError:
                raise SystemExit(f"{m.name}: sectors {big} see more than {limit}; cutting them needs numpy")
            self.np = numpy
        if prev is not None and hasattr(prev, "wall"):      # (the rasters and rays of an earlier cut)
            self.vcache = prev.vcache
            for k in ("ox", "oy", "W", "H", "ssr", "secr", "wall"):
                setattr(self, k, getattr(prev, k))
        elif big:
            self.raster()
        for s in big:
            groups = self.cut_sector(s, [k for k in range(len(ss_sec)) if ss_sec[k] == s], sees, adj, limit)
            ids = [s] + list(range(len(self.vbase), len(self.vbase) + len(groups) - 1))
            self.parts[s] = ids
            self.vbase += [s] * (len(groups) - 1)
            vsees += [set() for _ in groups[1:]]
            vadj += [set() for _ in groups[1:]]
            for v, (g, vis) in zip(ids, groups):
                for k in g:
                    self.vss[k] = v
                vsees[v] = set(vis)
                vadj[v] = set(adj[s])
            worst = max(len(vis) for g, vis in groups) + len(groups) - 1
            if worst > limit:
                self.failed.append(s)
            if log:
                log(f"sector {s} (sees {len(sees[s] | adj[s])}): {len(groups)} parts, each seeing at most {worst}")
        # a part in the sets of others: every part of its sector, both ways
        for s, ids in self.parts.items():
            for v in range(len(vsees)):
                for x in (vsees[v], vadj[v]):
                    if s in x:
                        x |= set(ids)
            for v in ids:
                vsees[v] |= set(ids)
                vadj[v] |= set(ids) - {v}
                for t in vadj[v]:
                    vadj[t].add(v)
        self.sees, self.adj = vsees, vadj

    def raster(self):
        np, m, C = self.np, self.m, self.CELL
        xs = [v.x for v in m.vertices]
        ys = [v.y for v in m.vertices]
        self.ox, self.oy = min(xs) - 2 * C, min(ys) - 2 * C
        self.W = (max(xs) - self.ox) // C + 3
        self.H = (max(ys) - self.oy) // C + 3
        gx, gy = np.meshgrid(np.arange(self.W), np.arange(self.H))
        px = (self.ox + gx * C + C // 2).ravel()
        py = (self.oy + gy * C + C // 2).ravel()
        nd = m.nodes
        NX = np.array([n.x for n in nd]); NY = np.array([n.y for n in nd])
        DX = np.array([n.dx for n in nd]); DY = np.array([n.dy for n in nd])
        RC = np.array([n.right for n in nd]); LC = np.array([n.left for n in nd])
        cur = np.full(px.shape, len(nd) - 1)
        out = np.full(px.shape, -1)
        live = np.ones(px.shape, bool)
        while live.any():
            i = np.nonzero(live)[0]
            n = cur[i]
            left = (py[i] - NY[n]) * DX[n] >= DY[n] * (px[i] - NX[n])   # the side as locate() has it
            c = np.where(left, LC[n], RC[n])
            leaf = (c & 0x8000) != 0
            out[i[leaf]] = c[leaf] & 0x7FFF
            live[i[leaf]] = False
            cur[i[~leaf]] = c[~leaf]
        self.ssr = out.reshape(self.H, self.W)
        sec = np.array([0] * len(m.subsectors))
        for k, ss in enumerate(m.subsectors):
            sg = m.segs[ss.first]
            ld = m.lines[sg.line]
            sec[k] = m.sides[ld.right if sg.side == 0 else ld.left].sector
        self.secr = sec[self.ssr]
        wall = np.zeros((self.H, self.W), bool)
        for ld in m.lines:
            if ld.left != 0xFFFF and ld.right != 0xFFFF:
                continue
            a, b = m.vertices[ld.v1], m.vertices[ld.v2]
            n = int(max(abs(b.x - a.x), abs(b.y - a.y)) // 2) + 2
            t = np.linspace(0, 1, n)
            wall[((a.y + (b.y - a.y) * t - self.oy) // C).astype(int),
                 ((a.x + (b.x - a.x) * t - self.ox) // C).astype(int)] = True
        self.wall = wall

    def visible(self, group):
        """the map's sectors rays from the subsectors of the group reach"""
        seen = set()
        for k in group:
            if k not in self.vcache:
                self.vcache[k] = self.visible_ss(k)
            seen |= self.vcache[k]
        return seen

    def visible_ss(self, k):
        np = self.np
        cells = np.argwhere(self.ssr == k)
        src = cells[(cells[:, 0] % 6 == 0) & (cells[:, 1] % 6 == 0)]
        if len(src) == 0 and len(cells):
            src = cells[len(cells) // 2:len(cells) // 2 + 1]
        ang = np.linspace(0, 2 * np.pi, 1024, endpoint=False)
        dx, dy = np.cos(ang), np.sin(ang)
        steps = np.arange(1, int(np.hypot(self.W, self.H)))                 # a cell a step
        seen = set()
        for cy, cx in src:
            fx = cx + 0.5 + dx[:, None] * steps[None, :]
            fy = cy + 0.5 + dy[:, None] * steps[None, :]
            ix = np.clip(fx.astype(int), 0, self.W - 1)
            iy = np.clip(fy.astype(int), 0, self.H - 1)
            out = (fx < 0) | (fy < 0) | (fx >= self.W) | (fy >= self.H)
            stop = self.wall[iy, ix] | out
            first = np.where(stop.any(axis=1), stop.argmax(axis=1), stop.shape[1])
            ok = np.arange(stop.shape[1])[None, :] < first[:, None]
            seen |= set(np.unique(self.secr[iy[ok], ix[ok]]).tolist())
        return seen

    def cut_sector(self, s, sss, sees, adj, limit):
        """sector s's subsectors in groups, each with what it needs loaded"""
        m = self.m
        mid = {}
        for k in sss:
            ss = m.subsectors[k]
            vs = [m.vertices[m.segs[i].v1] for i in range(ss.first, ss.first + ss.count)]
            mid[k] = (sum(v.x for v in vs) / len(vs), sum(v.y for v in vs) / len(vs))
        out, todo = [], [sss]
        while todo:
            g = todo.pop()
            seen = self.visible(g) & sees[s]
            near = set()
            for t in seen:
                near |= adj[t]
            vis = seen | (near & sees[s]) | adj[s] | {s}
            if len(vis) + 8 <= limit or len(g) == 1:   # (8: room for the other parts)
                out.append((g, vis))
                continue
            xs = [mid[k][0] for k in g]
            ys = [mid[k][1] for k in g]
            axis = 0 if max(xs) - min(xs) >= max(ys) - min(ys) else 1
            g = sorted(g, key=lambda k: mid[k][axis])
            todo += [g[:len(g) // 2], g[len(g) // 2:]]
        return out


def cut(m, sees, start=0, limit=LIMIT, adj=None, way=None, weight=None, wlimit=None, fit=None):
    """-> zones [dict(home=set, loaded=set)], primary [zone of each sector], too_big [sectors that cannot be home]

    A zone grows from a seed by the neighbour that adds the fewest loaded
    sectors, until none fits; the next seed is a sector next to a zone
    already made.  Then each zone takes as home the sectors of its
    neighbours that touch it, while they fit.  Fitting is limit sectors
    loaded at most, and (weight: a number for each sector, the things in
    it) a total weight of wlimit at most; or, given fit, what fit(sectors)
    says."""
    ns = len(sees)                                      # (with a split, more than the map's sectors)
    if adj is None:
        adj = touching(m)
    need = [sees[s] | adj[s] for s in range(ns)]        # what must be loaded with s as home

    def fits(secs):
        if len(secs) > limit:
            return False
        if fit is not None:
            return fit(secs)
        return weight is None or sum(weight[k] for k in secs) <= wlimit
    # only sectors the viewer can walk to from the start are ever home; the
    # others (seen only, or reached by a teleporter the engine does not
    # have) are loaded where they are seen and need no zone of their own
    if way is None:
        way = ways(m, adj)
    reach, todo = {start}, [start]
    while todo:
        for t in way[todo.pop()]:
            if t not in reach:
                reach.add(t)
                todo.append(t)
    small = [fits(need[s]) for s in range(ns)]
    too_big = [s for s in range(ns) if not small[s] and s in reach]
    primary = [-1] * ns
    zones = []
    order = [start] + [s for s in range(ns) if s != start and s in reach]
    frontier = []
    while True:
        seed = next((s for s in frontier if primary[s] < 0 and small[s]), None)
        if seed is None:
            seed = next((s for s in order if primary[s] < 0 and small[s]), None)
        if seed is None:
            break
        home, loaded = {seed}, set(need[seed])
        primary[seed] = len(zones)
        while True:
            best, cost = None, None
            for h in home:
                for t in way[h]:
                    if primary[t] >= 0 or not small[t] or t not in reach:
                        continue
                    c = len(need[t] - loaded)
                    if (cost is None or c < cost) and fits(loaded | need[t]):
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
                    if t in z["home"] or not small[t] or t not in reach:
                        continue
                    if t in z["own"] or not fits(z["loaded"] | need[t]):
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
