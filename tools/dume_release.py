#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 Michael Hartman

"""Build a Dume release: every map of Freedoom Phase 1 in one run.

  python tools/dume_release.py                  dist/dume-<version>/ and its zip
  python tools/dume_release.py --version 1.0    under that name
  python tools/dume_release.py --no-zip         the folder only

It builds each map with src/build.py (DUME_MAP E1M1 ... E4M9, a normal
build: no DUME_SLOW, DUME_BENCH or menu debug lines), and each co-op
level (dume_conv.coop_levels(): every map but E4M7 and E4M9) as a co-op
build (DUME_COOP=1, DUME_NET), checks the images belong together, and puts
in dist/dume-<version>/:

  dume.prg              the menu: the one to run
  dume-e1m1.reu ...     each map's REU image (its program and the menu in it)
  dume-e4m9.reu
  dume-mp-e1m1.reu ...  each co-op level's image, for the menu's MULTIPLAYER
  dume.mgl              the MiSTer launcher: E1M1's image, then the menu
  README.txt            what it needs and how to start it
  LICENSE               GPL-3.0 (Dume)
  FREEDOOM-COPYING.txt  Freedoom's licence: the images hold its data
  FREEDOOM-CREDITS.txt  Freedoom's contributors, as its licence asks

Freedoom's licence comes from the COPYING.txt of Freedoom's release zip
(with its CREDITS.txt), next to freedoom1.wad (or --freedoom-licence); a release is refused without
it, as the images redistribute Freedoom's data.  The build logs go to
dist/dume-<version>-logs/.
"""

import argparse
import hashlib
import os
import shutil
import subprocess
import sys
import time
import zipfile
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
SRC = REPO / "src"
BUILD = SRC / "build"
DIST = REPO / "dist"
sys.path.insert(0, str(REPO / "tools"))
import dume_conv  # noqa: E402

MAPS = [f"E{e}M{m}" for e in range(1, 5) for m in range(1, 10)]
SIG_X = 0xFFFFF0                    # the image's signature, "DUME" first (dume_menu.s)
IMAGE_SIZE = 16 << 20
# environment variables that change what a build makes: a release sets them itself
CLEARED = ("DUME_MAP", "VICX_DEMO_DEFS", "DUME_MENU_DEBUG", "DUME_MENU_E1M1", "DUME_DIR", "DUME_COOP", "DUME_RELAY")

README = """\
Dume {version}
{line}

A first-person game for the Commodore 64 with VIC-X, playing the maps of
Freedoom Phase 1.  https://github.com/NebulaSleuth/Dume

What it needs
-------------
- VIC-X: a C64 Ultimate, or a MiSTer with the C64X core.
- An REU of 16 MB.
- A fast CPU.  On an Ultimate: Turbo Control "U64 Turbo Registers" (Dume
  sets the fastest speed itself) or "Manual" at the highest speed.  On a
  MiSTer: the C64X core with the fast CPU and Turbo mode "U64 Registers".
- On an Ultimate, the command interface on: the menu and the exits load
  the levels' images through it.

Where it cannot run it says what to set and returns to BASIC.

C64 Ultimate
------------
Copy every file into one folder on the SD card or USB stick (for example
{board_dir}).  Run dume.prg from that folder.  The menu starts a new game
at the skill chosen; each level's exit loads the next image from the same
folder (or the home folder, or {board_dir}), carrying over health, armour,
ammunition and weapons.  Run/stop in the game asks whether to go back to
the menu.

MiSTer
------
Copy the files into {mister_dir} on the SD card (the folder {board_dir} is
on the MiSTer: the levels look for each other there), and dume.mgl also
into a folder the menu shows (_VIC-X or the SD card's top folder, for
example).  dume.mgl starts the C64X core, loads E1M1's image into the REU
and starts the menu.  The exits load the next level's image through the
command interface (the VIC-X package's uci_bridge.py); without it the exit
starts the level again.

Multiplayer
-----------
The menu's MULTIPLAYER line plays a level together, up to four players,
over the relay (arena.nebulasleuth.com; VICX.RLY, one line host[:port], at
the root of /SD, /Usb0 or /Usb1 names another).  QUICK MATCH joins the
first open match, at E1M1; ROOM is for friends: every player types the same
room code and the level is picked.  Every map but E4M7 and E4M9 can be
played so; the levels are the dume-mp-eXmY.reu images, in the same folder.
The name is kept in VICX.ID, as Arena and X-Racer keep it.  It needs the
network: on an Ultimate its Ethernet or WiFi, on a MiSTer the C64X core's
command interface (uci_bridge.py).

Controls
--------
Joystick (port 2)   up, down walk; left, right turn (step sideways with C=)
Fire                shoot
Space               use: doors, lifts, switches
, and .             step sideways
1 - 5               fist, pistol, shotgun, chaingun, rocket launcher
F1                  detail: automatic, high, low
F3                  window: narrow or full
F5                  far walls: textured or flat

Licences
--------
Dume is GPL-3.0-or-later (LICENSE).  The REU images hold Freedoom's data,
which is under its own licence (FREEDOOM-COPYING.txt; its contributors
are in FREEDOOM-CREDITS.txt).

Files
-----
{files}
"""


def version_default():
    """the commit, as git describe gives it (with -dirty for changes not committed)"""
    try:
        v = subprocess.run(["git", "describe", "--always", "--dirty", "--tags"], cwd=REPO,
                           capture_output=True, text=True, check=True).stdout.strip()
    except (OSError, subprocess.CalledProcessError):
        v = "unknown"
    if v.startswith("dume-"):                           # a tag such as dume-2026-12-19: it has the date
        return v[len("dume-"):]
    return time.strftime("%Y%m%d") + "-" + v


def find_licence(arg):
    if arg:
        return Path(arg)
    wad = Path(os.environ.get("DUME_WAD", SRC / "freedoom" / "freedoom1.wad"))
    for name in ("COPYING.txt", "COPYING.adoc", "COPYING"):
        if (wad.parent / name).exists():
            return wad.parent / name
    return wad.parent / "COPYING.txt"


def block(image, at):
    """a program as build.py stores it in the image: its length, then its bytes"""
    n = int.from_bytes(image[at:at + 2], "little")
    return image[at:at + 2 + n], n


def build_map(name, board_dir, logs, coop=False):
    env = {k: v for k, v in os.environ.items() if k not in CLEARED}
    env.update(DUME_MAP=name, VICX_DEMO_DEFS="", DUME_DIR=board_dir)
    if coop:
        env.update(DUME_COOP="1", VICX_DEMO_DEFS="DUME_NET")
    t = time.time()
    with open(logs / (f"mp-{name}.log" if coop else f"{name}.log"), "w") as log:
        r = subprocess.run([sys.executable, SRC / "build.py"], cwd=REPO, env=env,
                           stdout=log, stderr=subprocess.STDOUT)
    if r.returncode:
        raise SystemExit(f"release: {name} did not build (see {logs / (name + '.log')})")
    return time.time() - t


def check_image(name, image, menu_block):
    """the image is whole, signed, holds a program and this build's menu"""
    problems = []
    if len(image) != IMAGE_SIZE:
        problems.append(f"{len(image)} bytes, not 16 MB")
    if image[SIG_X:SIG_X + 4] != b"DUME":
        problems.append("no DUME signature")
    prg, n = block(image, dume_conv.PRG_X)
    if not 0 < n <= 0x7E00 - 0x0801:                 # build.py's limit (ONCEMEM's end)
        problems.append(f"no program at PRG_X (length {n})")
    if block(image, dume_conv.MENU_X)[0] != menu_block:
        problems.append("its menu is not the release's dume.prg")
    if problems:
        raise SystemExit(f"release: {dume_conv.reu_name(name)}: " + "; ".join(problems))
    return hashlib.sha1(prg).hexdigest()[:10]


def mister_dir(board_dir):
    """The MiSTer's folder for the files: the one its command interface
    shows as board_dir (/SD/... is /media/fat/...), so the levels find each
    other there as on an Ultimate."""
    if not board_dir.upper().startswith("/SD/"):
        raise SystemExit(f"release: --board-dir {board_dir}: a folder on /SD/, which the MiSTer has too")
    return board_dir[4:].strip("/")


def write_mgl(path, folder):
    """dume.mgl: a file's path is from games/C64X/, so ../../ is the SD card's top"""
    path.write_text(
        "<mistergamedescription>\n"
        "  <rbf>_Computer/C64X</rbf>\n"
        f'  <file delay="2" type="f" index="1" path="../../{folder}/{dume_conv.reu_name("E1M1")}"/>\n'
        f'  <file delay="4" type="f" index="1" path="../../{folder}/dume.prg"/>\n'
        "</mistergamedescription>\n", newline="\n")


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--version", default=None, help="the release's name (default: date and commit)")
    ap.add_argument("--board-dir", default="/SD/dume",
                    help="the Ultimate's folder the images are looked for in last (DUME_DIR; default /SD/dume)")
    ap.add_argument("--freedoom-licence", default=None,
                    help="Freedoom's COPYING.txt (default: next to the WAD)")
    ap.add_argument("--maps", default=None, help="only these maps, comma separated (a test: no zip)")
    ap.add_argument("--no-zip", action="store_true", help="the folder only")
    args = ap.parse_args()

    version = args.version or version_default()
    licence = find_licence(args.freedoom_licence)
    maps = MAPS if not args.maps else [m.strip().upper() for m in args.maps.split(",")]
    test = maps != MAPS
    if not licence.exists() and (test or args.no_zip):
        print(f"release: warning: no Freedoom licence at {licence}: not for distribution", flush=True)
    elif not licence.exists():
        raise SystemExit(f"release: no Freedoom licence at {licence}: put the COPYING.txt of Freedoom's "
                         "release zip next to freedoom1.wad, or name it with --freedoom-licence")
    if "E1M1" not in maps:
        raise SystemExit("release: E1M1 is needed (the menu's new game, the MiSTer launcher)")

    out = DIST / f"dume-{version}"
    logs = DIST / f"dume-{version}-logs"
    for d in (out, logs):
        if d.exists():
            shutil.rmtree(d)
        d.mkdir(parents=True)

    menu = None
    programs = {}
    for name in maps:
        secs = build_map(name, args.board_dir, logs)
        if menu is None:                                # the menu is the same in every build
            code = (BUILD / "dume-menu.prg").read_bytes()
            (out / "dume.prg").write_bytes(code)
            menu = len(code[2:]).to_bytes(2, "little") + code[2:]
        reu = dume_conv.reu_name(name)
        image = (BUILD / reu).read_bytes()
        programs[name] = check_image(name, image, menu)
        shutil.copyfile(BUILD / reu, out / reu)
        print(f"{name}: {reu}, program {programs[name]}, {secs:.0f} s", flush=True)

    coop = [m for m in dume_conv.coop_levels() if m in maps]
    for name in coop:                                   # the co-op levels: the menu's MULTIPLAYER
        secs = build_map(name, args.board_dir, logs, coop=True)
        reu = f"dume-mp-{name.lower()}.reu"             # dume_conv.reu_name in a co-op build
        image = (BUILD / reu).read_bytes()
        check_image(name, image, menu)
        shutil.copyfile(BUILD / reu, out / reu)
        print(f"{name}: {reu} (co-op), {secs:.0f} s", flush=True)

    for name in maps:                                   # the chain: each exit's image is in the release
        nxt = dume_conv.next_map(name)
        if nxt and nxt not in maps and not test:
            raise SystemExit(f"release: {name}'s exit leads to {nxt}, which is not built")

    write_mgl(out / "dume.mgl", mister_dir(args.board_dir))
    shutil.copyfile(REPO / "LICENSE", out / "LICENSE")
    if licence.exists():
        shutil.copyfile(licence, out / "FREEDOOM-COPYING.txt")
        credits = licence.parent / "CREDITS.txt"        # the licence names it
        if credits.exists():
            shutil.copyfile(credits, out / "FREEDOOM-CREDITS.txt")
        elif not (test or args.no_zip):
            raise SystemExit(f"release: no Freedoom CREDITS.txt next to {licence} (its licence names it)")
    files = sorted(p.name for p in out.iterdir()) + ["README.txt"]
    (out / "README.txt").write_text(README.format(
        version=version, line="=" * (5 + len(version)), board_dir=args.board_dir,
        mister_dir="/media/fat/" + mister_dir(args.board_dir) + "/", files="\n".join(sorted(files))), newline="\r\n")

    print(f"release: {out} ({len(maps)} maps, {len(coop)} co-op)")
    if test or args.no_zip:
        if test:
            print("release: a test of some maps only: no zip")
        return
    z = DIST / f"dume-{version}.zip"
    with zipfile.ZipFile(z, "w", zipfile.ZIP_DEFLATED, compresslevel=6) as zf:
        for p in sorted(out.iterdir()):
            zf.write(p, f"dume/{p.name}")
    print(f"release: {z}, {z.stat().st_size / (1 << 20):.0f} MB")


if __name__ == "__main__":
    main()
