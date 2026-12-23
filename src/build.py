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
        assert at + 2 + len(code) <= at + 0x10000 and len(code) < 0x7600 - 0x0801, p
        image[at:at + 2 + len(code)] = len(code).to_bytes(2, "little") + code
    (BUILD / "dume.reu").write_bytes(image)
    (BUILD / reu_file()).write_bytes(image)


def menu_program():
    """build/dume-menu.prg: the menu (dume_menu.s), which starts any level on
    an Ultimate, with the images' names as on the board: E1M1's DUME_MENU_E1M1
    (dume-e1m1.reu; a board test under its own name sets it, e.g. dume-hd.reu),
    the others dume-eXmY.reu, looked for in DUME_DIR when not
    in the folder on show.  Its title picture is src/art/dume-title.png
    (tools/dume_title.py).  Its debug lines (episode, map, full kit) are left
    out unless DUME_MENU_DEBUG=1."""
    inc = BUILD / "dume"
    inc.mkdir(exist_ok=True)
    e1m1 = os.environ.get("DUME_MENU_E1M1", dume_conv.reu_name("E1M1"))
    (inc / "dume_menu.inc").write_bytes(
        (f'GO_DIR:     .byte "{dume_conv.NEXT_DIR}"\nGO_DIR_LEN = {len(dume_conv.NEXT_DIR)}\n'
         f'GO_E1M1:    .byte "{e1m1}"\nGO_E1M1_LEN = {len(e1m1)}\n').encode())
    K.run([sys.executable, TOOLS / "dume_title.py", HERE / "art" / "dume-title.png", inc / "dume_title.bin"])
    defs = [] if os.environ.get("DUME_MENU_DEBUG") == "1" else ["DUME_RELEASE"]
    return K.assemble(HERE / "dume_menu.s", BUILD / "dume-menu.prg", HW, include=(inc,), defs=defs,
                      extra=("--bin-include-dir", inc))


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("demo", nargs="?", choices=["dume"], help="dume (the only one; accepted as VIC-X's build.py took it)")
    ap.add_argument("--check", action="store_true", help="run it headless and save a screenshot")
    ap.add_argument("--cycles", type=int, default=12000000, help="cycles to run for --check")
    ap.add_argument("--ntsc", action="store_true", help="run --check as an NTSC machine")
    args = ap.parse_args()

    BUILD.mkdir(exist_ok=True)
    used = pack()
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
