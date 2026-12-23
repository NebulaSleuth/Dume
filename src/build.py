#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 Michael Hartman

"""Build Dume.

  python build.py              conversion, REU image, PRG
  python build.py --check      also run it headless and save a
                               screenshot as build/dume-check.png

Dume is a PRG plus an REU image that holds its map, textures, sprites and
palette (XRAM is the REU's memory).  Run it in the GTK fork of VICE with:

  x64sc -vicx -reu -reusize 16384 -reuimage build/dume.reu build/dume.prg

Its data is more than a disk holds, so there is no disk image.

The shared steps (packing, assembling, the MiSTer launcher, the headless
check) and the start-up and loader code are the vicx-kit, the kit/
submodule (README.md).
"""

import argparse
import os
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
REPO = HERE.parent
sys.path.insert(0, str(REPO / "kit"))
from vicxkit import build as K  # noqa: E402

BUILD = HERE / "build"
TOOLS = REPO / "tools"
HW = "v1"                           # the VIC-X version: kit/hw/v1

# the assets in the REU image: (symbol, file in build/)
ASSETS = [("DUME_DATA", "dume_xram.bin")]    # first: the converter's addresses start at XRAM 0

# Dume plays a map of the free Freedoom game data (BSD-style licence; not in
# this repository): put freedoom1.wad from https://freedoom.github.io/ in
# src/freedoom/ (git-ignored) or point DUME_WAD at it.  DUME_MAP picks the
# map (E1M1).  Each map's REU image holds its own program (at PRG_X), which
# the level before loads at its exit on an Ultimate, and the menu (at
# MENU_X), which run/stop's quit starts.  The image is build/dume.reu (the
# map built last, for VICE and the MiSTer launcher) and a copy under the
# map's name on the board, dume-e1m1.reu to dume-e4m9.reu.  A release (all
# maps, the menu as dume.prg) is tools/dume_release.py.
DUME_WAD = Path(os.environ.get("DUME_WAD", HERE / "freedoom" / "freedoom1.wad"))
DUME_MAP = os.environ.get("DUME_MAP", "E1M1").upper()
sys.path.insert(0, str(TOOLS))
import dume_conv  # noqa: E402


def dume_files():
    """build/dume_xram.bin and build/dume/dume_map.inc from the WAD's map
    (tools/dume_conv.py)."""
    if not DUME_WAD.exists():
        raise SystemExit(f"dume: no WAD at {DUME_WAD} (get freedoom1.wad from https://freedoom.github.io/, "
                         "put it in src/freedoom/ or set DUME_WAD)")
    K.run([sys.executable, TOOLS / "dume_conv.py", DUME_WAD, DUME_MAP, BUILD])
    return []


def reu_file():
    """the name of the map's REU image on the Ultimate"""
    return dume_conv.reu_name(DUME_MAP)


def pack():
    """build/dume.reu, build/dume.dat and build/dume/assets.inc (the kit's
    pack): a 16 MB image, and in the data file only the first 8 KB block,
    packed, for the loader's tables, as no disk holds Dume's data (the REU
    image is preloaded, or loaded by UCI on an Ultimate)."""
    return K.pack("dume", ASSETS, BUILD, reu_size=K.REU_16MB, data_limit=K.BLOCK,
                  reu_name=reu_file(), lines=dume_files())


def dume_program(prg, menu):
    """The program into its REU image at PRG_X and the menu at MENU_X (each
    its length, then its bytes from $0801): the level before starts the
    one, run/stop's quit the other.  A copy under the map's name."""
    image = bytearray((BUILD / "dume.reu").read_bytes())
    for at, p in ((dume_conv.PRG_X, prg), (dume_conv.MENU_X, menu)):
        code = p.read_bytes()[2:]
        assert at + 2 + len(code) <= at + 0x10000 and len(code) <= 0x7E00 - 0x0801, p   # (to ONCEMEM's end: dume.cfg, the menu's PRG_END)
        image[at:at + 2 + len(code)] = len(code).to_bytes(2, "little") + code
    (BUILD / "dume.reu").write_bytes(image)
    (BUILD / reu_file()).write_bytes(image)


# The levels the menu's MULTIPLAYER line offers: every level a co-op build
# can make (notes/dume-multiplayer.md, stage 7: the zone is the one all the
# players are in), E1M1 first, where quick match starts.
COOP_LEVELS = dume_conv.coop_levels()   # every level a co-op build can make, in game order (zones by agreement)


def relay():
    """DUME_RELAY (host[:port], default arena.nebulasleuth.com:6465): the
    relay built in, when no VICX.RLY says otherwise"""
    host, _, port = os.environ.get("DUME_RELAY", "arena.nebulasleuth.com:6465").partition(":")
    port = int(port or 6465)
    if not (1 <= len(host) <= 63 and 1 <= port <= 65535):
        raise SystemExit("DUME_RELAY: host[:port], a host of 1-63 characters")
    return host, port


def menu_program():
    """build/dume-menu.prg: the menu (dume_menu.s), which starts any level on
    an Ultimate, with the images' names as on the board: E1M1's DUME_MENU_E1M1
    (dume-e1m1.reu; a board test under its own name sets it, e.g. dume-hd.reu),
    the others dume-eXmY.reu, looked for in DUME_DIR when not
    in the folder on show; MULTIPLAYER's COOP_LEVELS, dume-mp-eXmY.reu
    (DUME_COOP=1 DUME_NET builds), with the relay built in (DUME_RELAY).  Its title picture is src/art/dume-title.png
    (tools/dume_title.py).  Its debug lines (episode, map, full kit) are left
    out unless DUME_MENU_DEBUG=1."""
    inc = BUILD / "dume"
    inc.mkdir(exist_ok=True)
    e1m1 = os.environ.get("DUME_MENU_E1M1", "dume-e1m1.reu")   # the single-player image, in a co-op build too
    host, port = relay()
    lv = ", ".join(f"${int(m[1]) * 16 + int(m[3]):02X}" for m in COOP_LEVELS)
    (inc / "dume_menu.inc").write_bytes(
        (f'GO_DIR:     .byte "{dume_conv.NEXT_DIR}"\nGO_DIR_LEN = {len(dume_conv.NEXT_DIR)}\n'
         f'GO_E1M1:    .byte "{e1m1}"\nGO_E1M1_LEN = {len(e1m1)}\n'
         f'RELAY_DEF:  .byte "{host}"\nRELAY_DEF_LEN = {len(host)}\nRELAY_DEF_PORT = {port}\n'
         f'MP_LV:      .byte {lv}    ; episode * 16 + map\nMP_NLV = {len(COOP_LEVELS)}\n').encode())
    K.run([sys.executable, TOOLS / "dume_title.py", HERE / "art" / "dume-title.png", inc / "dume_title.bin"])
    defs = [] if os.environ.get("DUME_MENU_DEBUG") == "1" else ["DUME_RELEASE"]
    return K.assemble(HERE / "dume_menu.s", BUILD / "dume-menu.prg", HW, include=(inc,), defs=defs,
                      extra=("--bin-include-dir", inc))


def net_inc():
    """build/dume/dume_net.inc, for DUME_NET builds: what a level loaded
    without the menu's MULTIPLAYER line joins with (a test): the relay (DUME_RELAY,
    host[:port], default arena.nebulasleuth.com:6465), the player's name
    (DUME_NAME, 1-8 of A-Z 0-9 -, default DUME) and the group code
    (DUME_GROUP, 1-4 of A-Z 0-9, default COOP: no quick match, since the
    group is how players agree on the level)."""
    import re
    host, port = relay()
    name = os.environ.get("DUME_NAME", "DUME").upper()
    group = os.environ.get("DUME_GROUP", "COOP").upper()
    if not re.fullmatch(r"[A-Z0-9-]{1,8}", name):
        raise SystemExit("DUME_NAME: 1-8 of A-Z, 0-9 and -")
    if not re.fullmatch(r"[A-Z0-9]{1,4}", group):
        raise SystemExit("DUME_GROUP: 1-4 of A-Z and 0-9")
    inc = BUILD / "dume"
    inc.mkdir(exist_ok=True)
    (inc / "dume_net.inc").write_text(
        f'.define RELAY_HOST "{host}"\nRELAY_PORT = {port}\n'
        f'.define NET_NAME "{name}"\n.define NET_GROUP "{group}"\n', encoding="ascii", newline="\n")


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("demo", nargs="?", choices=["dume"], help="dume (the only one; accepted as VIC-X's build.py took it)")
    ap.add_argument("--check", action="store_true", help="run it headless and save a screenshot")
    ap.add_argument("--cycles", type=int, default=12000000, help="cycles to run for --check")
    ap.add_argument("--ntsc", action="store_true", help="run --check as an NTSC machine")
    args = ap.parse_args()

    BUILD.mkdir(exist_ok=True)
    used = pack()
    net_inc()
    prg = K.assemble(HERE / "dume.s", BUILD / "dume.prg", HW, include=(HERE / "lib", BUILD / "dume"),
                     cfg=HERE / "lib" / "dume.cfg")
    menu = menu_program()
    dume_program(prg, menu)
    K.mgl("dume", BUILD)
    print(f"dume: {prg.name}, {prg.stat().st_size} bytes; dume.reu uses {used} bytes; "
          "no disk image: the data is more than a disk holds")
    print(f"dume: {menu.name}, {menu.stat().st_size} bytes: the menu, which starts any level on an Ultimate")
    if args.check:
        print(f"  screenshot: {K.check('dume', prg, BUILD, args.cycles, args.ntsc, reu_size=K.REU_16MB)}")


if __name__ == "__main__":
    main()
