# Dume as a game: plan

What turns the Dume engine (`demos/dume.s`) into a playable first level
of Freedoom (E1M1): a use key and the map's line specials, the things and
their sprites, enemies, weapons and a status bar. Freedoom's data only.

## Where it starts

- The program has about 400 bytes left of `$0801-$43FF`, and both rooms of
  the RAM image are full. Nothing below fits until memory is found.
- No line specials, no things, no sprites, no HUD. Fire means "step
  sideways", and fire held at start runs the benchmark.
- E1M1 has 42 lines with specials: doors (1 x20, 26 x4 blue key, 2 x6,
  117 x1), lifts (88 x5, 62 x4), a floor (23 x1) and the exit switch
  (11, linedef 407). 292 things.

## Steps

0. **Memory.** BSP nodes (15 KB) move from C64 RAM to XRAM; the walk
   fetches each into a stack of node records with the REU, as subsectors
   already are. `$6000-$9A6F` becomes room for code and game data.
1. **View and status bar.** The 3D view becomes 160x168; the bottom four
   text rows are a VIC-II text status bar in front of the bitmap (health,
   armour, ammo, weapon, keys). No VRAM, no DMA, pokes only when a value
   changes.
2. **Use and line specials.** A table of the special lines in RAM. Use
   (space) tests the lines within reach in front; walking tests the lines
   crossed. Doors move a sector's ceiling, lifts and the floor special its
   floor, a few units a frame; the engine already reads sector heights
   from RAM each frame. The converter keeps the textures a moving sector
   uncovers, and the engine works out their top texel at run time for
   segs next to a moving sector. The collision test looks at headroom and
   step height. The exit switch ends the level: a "level complete" screen
   with kills and time.
3. **Things.** The converter writes thing records (position, type, angle,
   skill flags) and the sprite frames used (half size, column by column,
   pre-shaded like the textures) to XRAM. Sprites are drawn as ordinary
   piece records after the walls, far to near, one scaled copy a column,
   clipped against a per-column depth kept while the walls are drawn.
   Pickups: health, armour, ammo, weapons, the blue key.
4. **Weapons.** Fist, pistol, shotgun: a sprite at the bottom of the view
   (piece records), fire with the joystick button, switch with 1-3.
   Hitscan against the things in front, by angle and distance, stopped by
   solid columns.
5. **Enemies.** Troopers, sergeants, imps, demons, the spectre: asleep
   until they see the player or hear a shot, then chase, attack (hitscan,
   fireball, bite), pain, die. Logic runs for things near the player only.
6. **Frame rate.** The benchmark after each step; the costs go into
   `notes/dume-issues.md`.

## Where it is (2026-12-05)

Steps 0 to 5 are in, checked in VICE (screenshots and memory dumps of test
builds, `DUME_JOYTEST`); the costs are in `notes/dume-issues.md`. Different
from the plan above:

- Sprite records do not share the walls' buffer: they have 255 of their
  own in the RAM under the I/O.
- The weapon hits the monster the renderer drew under the middle of the
  view, so no separate line-of-sight test was needed.
- Troopers drop a clip and sergeants a shotgun: on skill 3 the map has no
  shotgun lying about.
- The data is full size since 2026-12-08 and needs a 16 MB REU: wall
  textures and sprite frames are no longer halved, and seven light levels
  fit where three did (15.3 MB of XRAM). The frame cost is the same.
- It runs on the C64U: 16.8 fps on the benchmark at the 48 MHz manual
  setting (the engine alone: about 18).
- Still to do: the list under "Open in the game" in
  `notes/dume-issues.md`.

## Controls

- Joystick port 2: up/down walk, left/right turn, fire shoots.
- Keys: space = use, `,` and `.` = step sideways, 1-3 = weapon. C= held
  with left/right also steps sideways.
- The benchmark: built with `DUME_BENCH`, or F7 held at start (fire no
  longer starts it, since fire shoots).
- Test builds: `VICX_DEMO_DEFS="DUME_JOYTEST=n TEST_X=.. TEST_Y=.. TEST_A=.."`
  starts at a place and plays a script of joystick and keys.

## Not modelled

`tools/dume_model.py` follows the renderer (nodes in XRAM, the 168-row
view). The game logic is 6502 only.
