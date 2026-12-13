#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 Michael Hartman

"""dume_prof - an exact cycle profile of one Dume frame, from VICE's CPU history.

  dume_prof.py [--build src/build] [--skip N] [--frames K] [--start keys]
               [--end keys] [--poke ADDR=HEX,..] [--turbo MHZ] [--out prof.json]

Starts the headless VICE with its remote monitor on the build's dume.prg
and dume.reu, runs to the (N + 1)th time `start' is reached, then on to
`end', and reads the CPU history of what ran between: every instruction with
its cycle stamp.  It follows JSR, RTS and the frame IRQ through the history
and gives each routine its calls and its inclusive and exclusive cycles, a
table by stage, who calls the maths routines, the register accesses and the
cycles the CPU was stopped by a DMA.  Nothing is added to the program, so
the build measured is the one played (a DUME_SLOW build in VICE).  A few
routines leave by a JMP into another's RTS, so about 2% of a frame is shown
under "(top)" or the wrong caller; the stage table has it as "(other)".

--poke writes bytes before the measured frame (for a view: the viewer is
zero page $29-$2E).  --turbo runs VICE's emulation of the Ultimate's turbo
(Manual, at that many MHz); the stamps are then still 1 MHz cycles, so a
frame's length is real time.
"""

import argparse
import bisect
import collections
import json
import os
import re
import socket
import subprocess
import sys
import time
from pathlib import Path

VICE = os.environ.get("DUME_VICE", "D:/Repos/vice-vicx/vice/build-headless/src/x64sc.exe")
VICE_DATA = os.environ.get("DUME_VICE_DATA", "D:/Repos/vice-vicx/vice/data")
PORT = int(os.environ.get("DUME_MON_PORT", "6510"))

# Stages: a routine's own cycles go to the stage of the nearest routine on
# the call stack that has one (so lg and exp count where they are called).
STAGES = {
    "BSP walk": ["walk", "walk_child", "node_get", "node_fetch", "node_side", "bbox_vis", "subsector", "checkcoord",
                 "vatox_a"],
    "seg: facing, vertices, clip, projection": ["seg", "vertex_c", "view_vertex", "clip_v1", "clip_v2", "project",
                                                "scale_z"],
    "seg: set-up before the columns": ["uscale", "steps", "seg_prep", "rows_init", "lg_height", "tex_cache", "set_tm",
                                       "offset", "dstep"],
    "columns": ["column", "piece", "fill", "wall_fill", "row_ceil", "row_floor", "mark_solid", "new_fill",
                "fill_next"],
    "things: transform and set-up": ["ss_things", "spr_thing", "spr_world", "spr_fetch", "spr_fetch1", "spr_shade",
                                     "spr_rows"],
    "things: columns": ["spr_cols", "spr_emit", "spr_screen"],
    "weapon": ["weapon_draw"],
    "lists: flush, scatter, start, wait, flip": ["kick", "flush", "dma_drain", "flip", "poll_dma", "rec_start",
                                                  "scat_set"],
    "game: keys, move, collision": ["keys", "move", "step_dir", "try_xy", "detail_tick"],
    "game: monsters": ["things_tick", "mon_tick", "ball_tick"],
    "game: movers, lines, pick-ups, weapon, status": ["movers", "game_tick", "pickups", "weapon_tick", "hud",
                                                      "lines_hit", "ln_cross"],
    "zone switch": ["zone_go"],
    "frame IRQ": ["irq"],
}
STAGE_OF = {r: s for s, rs in STAGES.items() for r in rs}
FLAT = []                                       # every label, cheap local ones too, by address
MATHS = ["lg", "exp", "lg_signed16", "smul16", "mul16", "mul8x16", "point_angle", "th_locate", "reu_nid"]


class Mon:
    def __init__(self, build, turbo=0, extra=(), chis=6000000):
        env = dict(os.environ)
        env["PATH"] = r"C:\msys64\ucrt64\bin;" + env["PATH"]
        cmd = [VICE, "-default", "-warp", "-sounddev", "dummy", "-autostartprgmode", "1", "-directory", VICE_DATA,
               "-vicx", "-reu", "-reusize", "16384", "-reuimage", "dume.reu", "-remotemonitor",
               "-remotemonitoraddress", f"ip4://127.0.0.1:{PORT}", "-monchislines", str(chis)]
        if turbo:
            cmd += ["-u64turbo", "1", "-u64speed", str(turbo)]
        cmd += list(extra) + ["-autostart", "dume.prg"]
        self.p = subprocess.Popen(cmd, cwd=build, env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        for _ in range(100):
            try:
                self.s = socket.create_connection(("127.0.0.1", PORT), timeout=2)
                break
            except OSError:
                time.sleep(0.2)
        else:
            raise SystemExit("no monitor")
        self.s.settimeout(900)
        time.sleep(2)
        self.s.sendall(b"\n")                   # stops it: two prompts come
        time.sleep(1)
        self.s.recv(65536)

    def read(self):                             # up to the monitor's next prompt
        b = bytearray()
        while not re.search(rb"\(C:\$[0-9a-f]{4}\) $", b[-16:]):
            d = self.s.recv(1 << 20)
            if not d:
                break
            b += d
        return b.decode("latin1")

    def cmd(self, c):
        self.s.sendall(c.encode() + b"\n")
        return self.read()

    def close(self):
        self.p.kill()


def labels(path):
    by_addr, by_name = {}, {}
    FLAT.clear()
    for ln in Path(path).read_text().splitlines():
        m = re.match(r"al ([0-9A-F]{6}) \.(\S+)", ln)
        if m:
            a = int(m.group(1), 16)
            by_name[m.group(2)] = a
            FLAT.append((a, m.group(2)))
            if not m.group(2).startswith("@") and (a not in by_addr or len(m.group(2)) < len(by_addr[a])):
                by_addr[a] = m.group(2)
    FLAT.sort()
    return by_addr, by_name


def profile(text, by_addr, irq, t0):
    """Follow the history from the stamp t0 on."""
    excl = collections.Counter()
    incl = collections.Counter()
    calls = collections.Counter()
    stage = collections.Counter()
    edge = collections.Counter()
    edge_n = collections.Counter()
    reg = collections.Counter()
    stopped = collections.Counter()
    active = collections.Counter()
    flat = collections.Counter()                # own cycles by the label before the instruction
    flat_at = [a for a, _ in FLAT]
    seg_cols = collections.Counter()            # segs by the columns they walked
    in_seg = -1
    seg_tex = -1
    notex = [0, 0]                              # segs set up, and those of them with a texture
    seg_exit = collections.Counter()            # segs by the label before their RTS, and their cycles
    seg_exit_c = collections.Counter()
    stack = []                                  # (routine, sp before the call, stamp at entry, stage)
    cur, cur_stage = "(top)", "(other)"
    prev = None                                 # addr, op, sp, stamp, operand
    n = 0

    def push(name, sp, stamp):
        nonlocal cur, cur_stage
        stack.append((cur, cur_stage, name, sp, stamp))
        calls[name] += 1
        edge_n[(cur, name)] += 1
        active[name] += 1
        cur = name
        cur_stage = STAGE_OF.get(name, cur_stage)

    def pop(stamp):
        nonlocal cur, cur_stage
        pc, ps, name, sp, st = stack.pop()
        active[name] -= 1
        if not active[name]:
            incl[name] += stamp - st
        edge[(pc, name)] += stamp - st
        cur, cur_stage = pc, ps
        return sp

    for ln in text.splitlines():
        if not ln.startswith(".C:"):
            continue
        try:
            stamp = int(ln[ln.rindex(" ") + 1:])
        except ValueError:
            continue
        if stamp < t0:
            continue
        addr = int(ln[3:7], 16)
        op = int(ln[9:11], 16)
        k = ln.index("SP:")
        sp = int(ln[k + 3:k + 5], 16)
        if prev:
            paddr, pop_, psp, pstamp, pline = prev
            cost = stamp - pstamp
            excl[cur] += cost
            i = bisect.bisect_right(flat_at, paddr) - 1
            flat[(cur, FLAT[i][1] if i >= 0 else "?")] += cost
            stage[cur_stage] += cost
            if cost > 12:                       # a DMA stopped the CPU
                stopped[cur] += cost
            if len(pline) > 17 and pline[15] in "DC" and pline[9:11] in ("8D", "AD", "8E", "AE", "8C", "AC", "2C",
                                                                      "0D", "9D", "BD", "99", "B9", "CD"):
                hi, lo = int(pline[15:17], 16), int(pline[12:14], 16)
                if hi == 0xDF and lo <= 0x0A:
                    reg["REU"] += 1
                elif hi == 0xD0 and 0x40 <= lo <= 0x6F:
                    reg["VIC-X"] += 1
                elif hi == 0xDC:
                    reg["CIA"] += 1
            if pop_ == 0x20:                    # JSR
                name = by_addr.get(addr, f"${addr:04x}")
                if name == "seg":
                    if in_seg >= 0:
                        seg_cols[in_seg] += 1
                    in_seg = 0
                    seg_tex = -1
                elif name == "seg_prep":
                    seg_tex = 0
                    notex[0] += 1
                elif name in ("tex_cache", "piece") and seg_tex == 0:
                    seg_tex = 1
                    notex[1] += 1
                elif name == "column" and in_seg >= 0:
                    in_seg += 1
                push(name, psp, stamp)
            elif pop_ == 0x60:                  # RTS: back to the frame that was called with this stack
                if cur == "seg" and stack:
                    i = bisect.bisect_right(flat_at, paddr) - 1
                    k = (FLAT[i][1], "drew" if in_seg > 0 else "no column")
                    seg_exit[k] += 1
                    seg_exit_c[k] += stamp - stack[-1][4]
                while stack:
                    if pop(stamp) >= (psp + 2) & 0xFF:
                        break
            elif pop_ == 0x40:                  # RTI
                while stack:
                    name = stack[-1][2]
                    pop(stamp)
                    if name == "irq":
                        break
            elif addr == irq and pop_ not in (0x4C, 0x6C):
                push("irq", psp, stamp)
        prev = (addr, op, sp, stamp, ln)
        n += 1
    end = prev[3] if prev else t0
    while stack:
        pop(end)
    if in_seg >= 0:
        seg_cols[in_seg] += 1
    return dict(notex=notex, flat=flat, seg_cols=seg_cols, seg_exit=seg_exit, seg_exit_c=seg_exit_c, excl=excl, incl=incl, calls=calls, stage=stage, edge=edge, edge_n=edge_n, reg=reg, stopped=stopped,
                instr=n, cycles=end - t0)


def show(r, top=45, flat=()):
    tot = r["cycles"] or 1
    print(f"\n{r['cycles']:,} cycles, {r['instr']:,} instructions; register accesses "
          + ", ".join(f"{k} {v:,}" for k, v in sorted(r["reg"].items()))
          + f"; stopped by DMA {sum(r['stopped'].values()):,} cycles")
    print("\nBy stage (own cycles, the maths counted where it is called):")
    for s, c in sorted(r["stage"].items(), key=lambda kv: -kv[1]):
        print(f"  {c:>10,} {100 * c / tot:5.1f}%  {s}")
    print(f"\nBy routine, the first {top} by own cycles:")
    print(f"  {'own':>10} {'%':>5} {'inclusive':>10} {'%':>5} {'calls':>6} {'own/call':>8}")
    for name, c in r["excl"].most_common(top):
        n = r["calls"].get(name, 0)
        print(f"  {c:>10,} {100 * c / tot:5.1f} {r['incl'].get(name, 0):>10,} {100 * r['incl'].get(name, 0) / tot:5.1f} "
              f"{n:>6} {c // n if n else 0:>8}  {name}")
    if r["stopped"]:
        print("\nStopped by a DMA, by routine: " + ", ".join(f"{k} {v:,}" for k, v in r["stopped"].most_common(8)))
    if r["seg_cols"]:
        sc = r["seg_cols"]
        nseg = sum(sc.values())
        print(f"\nSegs by columns walked ({nseg} segs): " + ", ".join(
            f"{lab} {sum(v for k, v in sc.items() if lo <= k <= hi)}" for lab, lo, hi in
            [("0", 0, 0), ("1", 1, 1), ("2", 2, 2), ("3-4", 3, 4), ("5-8", 5, 8), ("9-16", 9, 16), ("17-32", 17, 32),
             ("33+", 33, 999)]))
    print(f"\nSegs set up: {r['notex'][0]}, of them with a wall texture: {r['notex'][1]}")
    if r["seg_exit"]:
        print("\nSegs by where they return (the label before the RTS): segs, cycles inclusive, cycles a seg")
        for k, n in sorted(r["seg_exit"].items(), key=lambda kv: -r["seg_exit_c"][kv[0]]):
            c = r["seg_exit_c"][k]
            print(f"  {n:>5} {c:>10,} {100 * c / tot:5.1f}% {c // n:>7}  {k[0]} ({k[1]})")
    for rt in flat:
        print(f"\nInside {rt}, own cycles by label:")
        for (c, lab), v in sorted(r["flat"].items(), key=lambda kv: -kv[1]):
            if c == rt and v * 400 > r["excl"][rt]:
                print(f"  {v:>10,} {100 * v / tot:5.1f}%  {lab}")
    print("\nWho calls the maths (inclusive cycles, calls):")
    for mth in MATHS:
        es = [(c, p) for (p, ch), c in r["edge"].items() if ch == mth]
        if es:
            print(f"  {mth}: " + ", ".join(f"{p} {c:,} ({r['edge_n'][(p, mth)]})" for c, p in sorted(es, reverse=True)[:8]))


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--build", default=str(Path(__file__).resolve().parent.parent / "src" / "build"))
    ap.add_argument("--start", default="keys")
    ap.add_argument("--end", default="keys")
    ap.add_argument("--skip", type=int, default=3, help="times `start' is passed before the measured frame")
    ap.add_argument("--frames", type=int, default=1, help="frames to measure, each shown")
    ap.add_argument("--poke", default="", help="ADDR=HEXBYTES,... written at the measured frame's start")
    ap.add_argument("--peek", default="", help="NAME:LEN,... labels to read after the frame")
    ap.add_argument("--turbo", type=int, default=0)
    ap.add_argument("--top", type=int, default=45)
    ap.add_argument("--vice", default="", help="more options for VICE, space-separated")
    ap.add_argument("--flat", default="", help="routines to break down by label, comma-separated")
    ap.add_argument("--out")
    ap.add_argument("--save", default="", help="NAME:START:END,... memory saved in the build folder after the frames")
    ap.add_argument("--shot", help="a screenshot after the last frame")
    args = ap.parse_args()

    by_addr, by_name = labels(Path(args.build) / "dume.lbl")
    a0, a1 = by_name[args.start], by_name[args.end]
    mon = Mon(args.build, args.turbo, args.vice.split())
    out = []
    try:
        mon.cmd(f"break {a0:04x}")
        if a1 != a0:
            mon.cmd(f"break {a1:04x}")
            mon.cmd("disable 2")
        for _ in range(args.skip + 1):
            r = mon.cmd("x")
        for f in range(args.frames):
            for pk in filter(None, args.poke.split(",")):
                a, v = pk.split("=")
                a = by_name[a] if a in by_name else int(a, 16)
                for i in range(0, len(v), 32):          # 16 bytes a line: the monitor's lines are short
                    mon.cmd(f"> {a + i // 2:04x} " + " ".join(v[j:j + 2] for j in range(i, min(i + 32, len(v)), 2)))
            t0 = int(r.strip().splitlines()[-2].split()[-1])
            if a1 != a0:
                mon.cmd("disable 1")
                mon.cmd("enable 2")
            r = mon.cmd("x")
            t1 = int(r.strip().splitlines()[-2].split()[-1])
            text = mon.cmd("chis 6000000")
            res = profile(text, by_addr, by_name.get("irq", -1), t0)
            res["frame_cycles"] = t1 - t0
            res["peek"] = {}
            for pk in filter(None, args.peek.split(",")):
                nm, ln = pk.split(":")
                a = by_name[nm] if nm in by_name else int(nm, 16)
                m = mon.cmd(f"m {a:04x} {a + int(ln) - 1:04x}")
                bs = re.findall(r"^>C:[0-9a-f]{4}  ((?:[0-9a-f]{2} +)+)", m, re.M)
                bs = bytes(int(x, 16) for b in bs for x in b.split())[:int(ln)]
                res["peek"][nm] = int.from_bytes(bs, "little")
            print(f"frame {f}: {t1 - t0:,} cycles between the stops; " +
                  ", ".join(f"{k} {v}" for k, v in res["peek"].items()))
            show(res, args.top, [x for x in args.flat.split(",") if x])
            out.append(res)
            if a1 != a0:
                mon.cmd("disable 2")
                mon.cmd("enable 1")
                r = mon.cmd("x")
        for sv in filter(None, args.save.split(",")):
            nm, a, b = sv.split(":")
            mon.cmd(f'bsave "{nm}" 0 {a} {b}')
        if args.shot:
            mon.cmd(f'screenshot "{args.shot}" 2')
    finally:
        mon.close()
    if args.out:
        js = [{k: ({(" > ".join(kk) if isinstance(kk, tuple) else kk): vv for kk, vv in v.items()}
                   if isinstance(v, dict) else v) for k, v in r.items()} for r in out]
        Path(args.out).write_bytes(json.dumps(js, indent=1).encode())


if __name__ == "__main__":
    sys.exit(main())
