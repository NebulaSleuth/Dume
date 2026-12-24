# Dume

A first-person game for the Commodore 64 with VIC-X, on an engine of its
own for Doom-format maps. It plays the maps of the free Freedoom data
(Phase 1), one after another: textured walls with upper and lower parts,
sector heights, flat-coloured floors and ceilings, light levels; doors,
lifts and the exit switch; the map's things and monsters as sprites; fist,
pistol, shotgun and chaingun, the backpack; a status bar; sound effects on the SID's three voices.

It draws the way id Tech 1 does, front to back through the map's BSP tree,
but every pixel is put down by VIC-X's DMA engine: the 6502 walks the BSP
(nodes and subsectors fetched from XRAM by REU DMA), turns each visible
wall into per-column scaled copies from pre-shaded textures in XRAM and
each floor or ceiling span into fills, and 2D DMA scatters those records
into descriptor lists in VRAM that VIC-X runs into the back buffer. The
VIC-II text screen in front of the bitmap is the status bar.

## Hardware

Dume runs on VIC-X: the C64 graphics extension specified and built in
https://github.com/NebulaSleuth/VIC-X (the hardware and its spec, not a
build dependency of this repository). It needs:

- an REU of 16 MB (`-reusize 16384`; on a MiSTer or an Ultimate, REU size
  16 MB): wall textures and sprites are stored full size in pre-shaded
  light levels (3 to 8, as many as fit), up to 15.8 MB in all, so it has
  an REU image and no disk image;
- a fast 6502: on an Ultimate, Turbo Control "U64 Turbo Registers" (Dume
  then sets the fastest speed itself) or "Manual" at the highest CPU
  speed; on a MiSTer, the C64X core with the fast CPU (from 2026-12-18;
  VIC-X v2.0, 2026-12-22, adds the maths unit Dume uses) and Turbo mode
  "U64 Registers" (32 MHz there: about 12 frames a second at E1M1's start,
  against 14 to 15 on a C64 Ultimate at 64 MHz). At 1 MHz it
  says so and returns to BASIC;
- the command interface, for the exit to load the next level: on an
  Ultimate, turned on; on a MiSTer, the C64X core's, with `uci_bridge.py`
  running (the VIC-X package starts it). Without it (VICE) Dume runs, and
  the exit starts the level again.

Where it cannot run it says what to set and returns to BASIC. VICE has no
turbo and no command interface, so run a build made with
`VICX_DEMO_DEFS=DUME_SLOW` there.

## Freedoom data

Dume needs Freedoom's `freedoom1.wad` (free, BSD-style licence, not in
this repository): get it from https://freedoom.github.io/ and put it in
`src/freedoom/` (git-ignored), or set `DUME_WAD` to its path. `DUME_MAP`
picks the map (default E1M1; every map of Phase 1 builds, see
`notes/dume-levels.md` for what each has and lacks).

## Building

Clone with the kit (the `kit/` submodule):

    git clone --recursive https://github.com/NebulaSleuth/Dume.git
    git submodule update --init      # after a plain clone

`kit/` is [vicx-kit](https://github.com/NebulaSleuth/vicx-kit), the VIC-X
games' shared start-up, loader, VIC-X headers (`kit/hw/v1`) and build steps.

Needs Python 3 and cc65 (ca65, ld65). The build finds them as VIC-X's
did:

| Variable | What | Default |
|---|---|---|
| `VICX_CC65` | the folder with `ca65` and `ld65` | `D:\Repos\TimeWarrior\tools\cc65\bin` |
| `DUME_WAD` | Freedoom's `freedoom1.wad` | `src/freedoom/freedoom1.wad` |
| `DUME_MAP` | the map to build | `E1M1` |
| `VICX_DEMO_DEFS` | symbols for ca65 (`DUME_SLOW`, `DUME_BENCH`, `DUME_JOYTEST`) | none |
| `VICX_X64SC` | the VIC-X fork of VICE's `x64sc`, for `--check` | `D:\Repos\vice-vicx\vice\build-headless\src\x64sc.exe` |
| `VICX_DLLDIR` | DLLs that x64sc needs (msys2) | `C:\msys64\ucrt64\bin` |

    python src/build.py              # src/build/dume.prg and src/build/dume.reu
    python src/build.py --check      # also runs it headless: src/build/dume-check.png

`src/build/` gets `dume.prg`, `dume.reu` (the REU image, with the program
in it too, for the level chain), `dume-menu.prg` (the menu), `dume.mgl` (a
MiSTer launcher) and a copy of the image under the map's name on the board
(`dume-e1m1.reu` to `dume-e4m9.reu`). `dume.reu` is the map built last.

### A release

    python tools/dume_release.py     # dist/dume-<version>/ and dist/dume-<version>.zip

builds all 36 maps in one run (a normal build: no `DUME_SLOW`,
`DUME_BENCH` or menu debug lines) and the 34 co-op levels (`DUME_COOP=1`,
`DUME_NET`; every map but E4M7 and E4M9), checks that every image is whole,
signed, and holds a program and the same menu, and that each exit's next
image is there, then collects:

| File | What |
|---|---|
| `dume.prg` | the menu: the one to run |
| `dume-e1m1.reu` … `dume-e4m9.reu` | each map's REU image (its program and the menu in it) |
| `dume-mp-e1m1.reu` … `dume-mp-e4m8.reu` | each co-op level's image, for the menu's MULTIPLAYER |
| `dume.mgl` | the MiSTer launcher: E1M1's image, then the menu |
| `README.txt` | what it needs and how to start it |
| `LICENSE`, `FREEDOOM-COPYING.txt`, `FREEDOOM-CREDITS.txt` | Dume's licence, and Freedoom's with its contributors: the images hold its data |

Freedoom's licence is the `COPYING.txt` of Freedoom's release zip (and
its `CREDITS.txt`), put next to `freedoom1.wad` (or `--freedoom-licence`); without it the release
is refused. `--board-dir` sets where on the Ultimate the images are looked
for last (`DUME_DIR`, `/SD/dume` in a release; the folder `dume.prg` runs
from and the home folder come first), `--version` the name, `--maps
E1M1,E1M2` a quick test of some maps (no zip). The build logs go to
`dist/dume-<version>-logs/`.

## Running

In the VIC-X fork of VICE:

    x64sc -vicx -reu -reusize 16384 -reuimage src/build/dume.reu src/build/dume.prg

(with a `DUME_SLOW` build). On an Ultimate, put each map's REU image
(`dume-e1m1.reu`, `dume-e1m2.reu` and so on, each built with its
`DUME_MAP`; a release has them all) on the USB stick; the exit loads the next one through the
command interface, with health, armour, ammunition and weapons carried
over. Where the next image is not there, and in VICE, the level starts
again, as it does after dying. `dume-menu.prg` is the menu: it starts any
level (the images under the names above; `DUME_MENU_E1M1` gives E1M1's
another name, for a test copy on the board), and run/stop in the game asks whether to
quit back to it, and offers five skills by Freedoom's names (1 and 2 the
maps' easy things, 3 to 5 the medium ones; 1 halves the damage and doubles
ammunition, 4 and 5 make monsters attack more often, 5 also faster and with
double ammunition, and its dead monsters rise again). Its MULTIPLAYER line opens a
page whose QUICK MATCH and ROOM lines play a co-op level with others over
the relay (BACK or run/stop returns to the main page). QUICK MATCH needs only a name: it joins the first
open match of Dume on the relay, at E1M1. ROOM is for
friends: type a name and a room code (every player in a match types the
same one), pick the level, and play. A match plays every level but E4M7
(and the secret E4M9), and goes on from one to the next as the game does,
E4M6 to E4M8. A level of several zones keeps the group together: the next
zone loads only when everyone is in it (until then the one in front waits
at its edge), a teleporter into another zone takes everyone along, and a
player who dies comes back beside one who is alive. The co-op images are
`dume-mp-eXmY.reu` (built with `DUME_COOP=1` and `DUME_NET` in
`VICX_DEMO_DEFS`). The name is read from and saved to `VICX.ID`, and the
relay can be changed with `VICX.RLY` (one line, `host[:port]`). Both are
the files Arena and X-Racer use, at the root of `/SD`, `/Usb0` or `/Usb1`,
else in the Ultimate's home folder. Its episode, map and full-kit lines are for debugging
and are left out unless it is built with `DUME_MENU_DEBUG=1`. The Ultimate's command interface must be on. On a MiSTer, `dume.mgl` loads the C64X
core, `dume-e1m1.reu` and the menu from `/media/fat/dume`, the folder the
MiSTer's command interface (`uci_bridge.py`) shows as `/SD/dume`, where the
levels look for each other; its paths are from `games/C64X/`, so they start
`../../dume/`. Without the command interface the menu plays the level the
REU holds.

Press F7 as the program starts to run the benchmark first (the 1 MHz pass
takes over two minutes), or build with `VICX_DEMO_DEFS=DUME_BENCH` to
always run it; it leaves `$D031` at `$8F`. `tools/dume_results.py` reads
the results it leaves at `$CF00`, from a dump or from a C64 Ultimate over
REST (that needs the TRX64 tools' `c64u` module: `TRX64_TOOLS`).

| Control | Does |
|---|---|
| Joystick (port 2) up, down | walk |
| Joystick left, right | turn; step sideways while C= is held |
| Fire | shoot (the fist, when the ammunition is out) |
| Space | use: doors, lifts, switches |
| `,` and `.` | step sideways |
| `1` - `5` | fist, pistol, shotgun, chaingun, rocket launcher (all but the first two have to be found) |
| F1 | detail: automatic, high, low (low draws every second column two wide) |
| F3 | window: narrow (128 of the 160 columns; it starts so) or full |
| F5 | far walls: textured (it starts so), or flat, in their texture's average colour |
| F | the frame rate on the top row, or not (it starts off) |
| + and - | test keys: the frame rate at which automatic detail goes low |
| X | test key: monsters in full detail when the walls are in low detail (it starts so), or as the walls |

The blue doors need the blue key. The exit switch ends the level and
shows the time and the kills; fire goes on to the next level.

## Layout

- `src/dume.s` the engine; `dume_game.s`, `dume_spr.s`, `dume_ai.s` the
  game; `dume_zone.s` zones and the level chain; `src/lib/dume.cfg` the
  memory map. (In VIC-X these were in `demos/`; older notes and commit
  messages say `demos/`.)
- `tools/dume_conv.py` converts a map of the WAD (`tools/wad.py` reads
  it); `tools/dume_zones.py` cuts a map with more than 254 sectors into
  zones; `tools/dume_model.py` is the same engine in Python, to check this
  one; `tools/dume_results.py` reads the benchmark; `tools/dume_release.py`
  builds a release.
- `notes/` the plan, the issues and frame rates, the levels, and which
  VIC-X features would speed Dume up.
- `kit/` the vicx-kit (submodule): VIC-X's headers, the start-up and
  loader (`kit.inc`), and the Python build steps `src/build.py` uses.

## Licence

GPL-3.0-or-later (`LICENSE`). Freedoom's data is under its own BSD-style
licence and is not part of this repository; the zone maps in `notes/` are
drawn from Freedoom's map geometry.
