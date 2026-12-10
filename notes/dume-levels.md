# Dume: the levels of Freedoom Phase 1

Every map of `freedoom1.wad` (E1M1-E4M9) converts and assembles:
`DUME_MAP=E2M4 python build.py dume` builds `build/dume.reu` and a copy
named for the map (`dume-e2m4.reu`; E1M1's is `dume.reu`). Each image
holds its own program (at `PRG_X`, `$FE0000`), which the level before
starts at its exit on an Ultimate; copy all of them to the USB stick
next to `dume.prg`.

## Zones

A sector is a byte to the engine (and `$FF` is none), so it holds at most
254 of a map's sectors at a time. `tools/dume_zones.py` cuts a bigger map
into zones: a zone's home sectors (where the viewer may stand while it is
loaded) and everything the REJECT table says they can see, or that
touches them. A sector at a zone's edge is home in both zones, so
stepping back does not switch again, and the room at the edge (with what
is in it) is in both. Sectors the viewer cannot reach from the start
(seen only, or behind a teleporter) are never home; a teleporter counts
as a way through when zones grow, so E3M6 is one zone.

The converter writes each zone its own data set (`tools/dume_conv.py`'s
docstring has the layout); `demos/dume_zone.s` switches them, keeps the
level's state in XRAM, and chains the levels. Zones are cut to fit: 254
sectors loaded, the RAM image's room ($9800-$BFFF and $E000-$F6FF: maths
tables, the zone's sectors and textures), the game's tables ($6880-$75FF:
movers, game lines, things), and at most 239 things a zone (a zone holds
fewer things first; then fewer sectors, which can leave a sector that
sees too much homeless).

E2M9's courtyard (sector 712) sees 334 sectors, so it could be home in
no zone. `dume_zones.Split` cuts such a sector by position: rays cast over
a raster of the map (8 units a cell, one-sided walls stop them, heights
not looked at) from each of its subsectors, kept to what REJECT lets it
see, with the neighbours of everything seen added (a ray can miss a narrow
opening); subsectors are halved by position until each part fits. 712
becomes 7 parts, each seeing at most 248, and E2M9 has no homeless
sector. No doors were added. The split needs numpy (only for such maps).

Tested in VICE (DUME_SLOW builds; `TEST_Z` starts in a zone, DUME_JOYTEST
8-13 walk across a boundary and back, the top row shows the zone, x, y
and the sector):

- E1M2 and E1M7: walks across zone boundaries both ways, with the walls
  complete either side; the same view from a sector that is home in two
  zones is pixel-identical whichever zone is loaded.
- E1M2: three armour bonuses taken in one zone stay taken after a round
  trip through another (walking back over their places takes nothing).
- E1M6: a door opened, then a walk back into another zone and on to the
  door again: the door is where it is in a run that stands still (open,
  then closing), and the demon behind it followed across.
- E1M1 (one zone) plays as before.
- E2M9: a walk through the courtyard crosses four of its parts and zones.
- The level chain (the next map's REU image by the Ultimate's command
  interface) is not tested: VICE has none, and the board was not used.

Known limits:

- A thing a zone has no room for (more than its slots) stays where it is
  in the level's state; a monster that has moved out of what a zone holds
  waits there until a zone that holds its place loads.
- A mover whose sector the zone does not hold, started from a line the
  zone has, finishes at once when the zone is left (a door closes, a
  lift is back, a floor that stays down is down).
- Fireballs in flight are dropped at a switch; up to 32 dropped clips or
  shotguns are kept in the level's state.
- The end screen shows kills and monsters in two digits: levels with 100
  monsters or more show them wrong (as before).

## The levels

(Zones (sectors at most): the zones and the sector limit they were cut
to. Textures, movers, lines: the most in one zone / the level's. Things:
the slots a zone has / the level's things. RAM image parts: the two rooms
and the game's tables. Every level has no sector without a home.)

| Map | Built | Zones (sectors at most) | Most loaded | Textures zone/level | Shades | Movers zone/level | Lines zone/level | Things slots/level | RAM image parts (bytes) | XRAM MB |
|---|---|---|---|---|---|---|---|---|---|---|
| E1M1 | built | 1 (254) | 182 | 105/114 | 7 | 20/20 | 44/44 | 203/203 | 10240 + 5446 + 3427 | 14.6 |
| E1M2 | built | 4 (208) | 208 | 95/126 | 5 | 11/15 | 17/24 | 151/264 | 10209 + 5032 + 2418 | 14.7 |
| E1M3 | built | 3 (254) | 216 | 81/100 | 7 | 27/38 | 54/79 | 189/295 | 10240 + 5454 + 3394 | 13.8 |
| E1M4 | built | 2 (254) | 208 | 74/93 | 7 | 10/13 | 23/30 | 207/289 | 10240 + 5313 + 3199 | 12.9 |
| E1M5 | built | 1 (254) | 214 | 65/66 | 8 | 5/5 | 13/13 | 233/233 | 10240 + 5262 + 3402 | 10.7 |
| E1M6 | built | 3 (254) | 249 | 68/85 | 6 | 5/8 | 13/21 | 232/334 | 10212 + 4994 + 3389 | 12.9 |
| E1M7 | built | 8 (254) | 254 | 70/106 | 6 | 19/33 | 28/60 | 203/500 | 10226 + 5054 + 3260 | 14.4 |
| E1M8 | built | 1 (254) | 97 | 49/50 | 8 | 1/0 | 1/0 | 23/23 | 10227 + 3540 + 524 | 8.8 |
| E1M9 | built | 2 (224) | 207 | 94/124 | 6 | 9/11 | 35/40 | 202/264 | 10240 + 5525 + 3247 | 13.4 |
| E2M1 | built | 2 (208) | 199 | 82/109 | 5 | 11/12 | 20/23 | 195/216 | 10227 + 4734 + 3020 | 13.9 |
| E2M2 | built | 1 (254) | 133 | 61/61 | 8 | 1/1 | 1/1 | 59/59 | 10225 + 4058 + 992 | 8.6 |
| E2M3 | built | 4 (208) | 205 | 109/137 | 5 | 14/17 | 19/27 | 112/153 | 10240 + 5674 + 1952 | 13.0 |
| E2M4 | built | 10 (254) | 254 | 77/113 | 6 | 8/11 | 13/19 | 125/255 | 10197 + 5202 + 2019 | 13.9 |
| E2M5 | built | 3 (254) | 253 | 55/70 | 8 | 8/10 | 13/17 | 188/266 | 10233 + 4896 + 2838 | 10.8 |
| E2M6 | built | 3 (254) | 253 | 71/85 | 7 | 10/13 | 17/21 | 230/291 | 10233 + 5128 + 3438 | 13.1 |
| E2M7 | built | 8 (254) | 254 | 51/93 | 7 | 10/22 | 20/40 | 160/364 | 10197 + 4812 + 2558 | 13.4 |
| E2M8 | built | 1 (254) | 54 | 32/34 | 8 | 3/3 | 4/4 | 27/27 | 10213 + 2887 + 620 | 6.9 |
| E2M9 | built | 23 (254) | 254 | 90/134 | 3 | 18/28 | 37/58 | 154/354 | 10184 + 5163 + 2706 | 13.2 |
| E3M1 | built | 1 (254) | 111 | 25/25 | 8 | 1/1 | 2/2 | 96/96 | 10240 + 3438 + 1483 | 6.9 |
| E3M2 | built | 1 (254) | 139 | 33/37 | 8 | 7/7 | 14/14 | 138/138 | 10209 + 3590 + 2191 | 8.5 |
| E3M3 | built | 4 (254) | 254 | 79/118 | 6 | 7/16 | 24/43 | 154/390 | 10209 + 5224 + 2499 | 14.1 |
| E3M4 | built | 2 (254) | 254 | 43/60 | 8 | 8/10 | 14/20 | 184/269 | 10213 + 4696 + 2796 | 11.8 |
| E3M5 | built | 3 (254) | 247 | 82/113 | 5 | 6/10 | 12/20 | 157/260 | 10227 + 5118 + 2411 | 12.6 |
| E3M6 | built | 1 (254) | 183 | 57/61 | 8 | 10/10 | 16/16 | 108/108 | 10193 + 4414 + 1842 | 12.2 |
| E3M7 | built | 3 (254) | 234 | 49/57 | 5 | 39/39 | 47/48 | 186/209 | 10240 + 4728 + 3369 | 12.6 |
| E3M8 | built | 1 (254) | 33 | 27/28 | 8 | 2/2 | 2/2 | 48/48 | 10240 + 2852 + 866 | 7.5 |
| E3M9 | built | 5 (254) | 252 | 82/103 | 6 | 11/16 | 21/31 | 189/353 | 10227 + 5241 + 2952 | 14.1 |
| E4M1 | built | 3 (254) | 222 | 69/84 | 8 | 9/13 | 16/28 | 180/249 | 10240 + 5370 + 2771 | 14.1 |
| E4M2 | built | 9 (254) | 254 | 71/115 | 5 | 19/40 | 55/134 | 175/606 | 10233 + 4992 + 3166 | 13.6 |
| E4M3 | built | 4 (254) | 253 | 55/69 | 8 | 13/18 | 30/41 | 208/357 | 10233 + 4896 + 3303 | 11.9 |
| E4M4 | built | 6 (254) | 248 | 59/77 | 8 | 5/8 | 10/17 | 235/400 | 10209 + 4956 + 3398 | 14.2 |
| E4M5 | built | 4 (254) | 248 | 67/75 | 8 | 13/16 | 18/24 | 223/364 | 10240 + 5556 + 3378 | 13.2 |
| E4M6 | built | 6 (254) | 235 | 65/94 | 7 | 7/10 | 12/18 | 222/498 | 10191 + 4918 + 3263 | 14.5 |
| E4M7 | built | 15 (254) | 254 | 63/111 | 4 | 31/55 | 41/84 | 191/851 | 10240 + 5048 + 3318 | 12.4 |
| E4M8 | built | 7 (254) | 227 | 57/81 | 8 | 27/29 | 11/34 | 207/257 | 10193 + 4766 + 3198 | 13.9 |
| E4M9 | built | 11 (254) | 196 | 83/122 | 5 | 14/27 | 23/46 | 223/676 | 10233 + 4720 + 3435 | 14.1 |

- E1M1: weapons left out: chainsaw.
- E1M2: keys not in the engine: yellow card, red card; teleporters (not done); doors for other keys (not done); other line specials not done: 19, 31, 38, 48, 58, 63, 71, 102, 103, 109, 120, 123.
- E1M3: weapons left out: chaingun, rocket launcher, chainsaw; doors for other keys (not done); other line specials not done: 7, 20, 31, 51, 103, 138.
- E1M4: keys not in the engine: yellow card; weapons left out: chaingun, rocket launcher; teleporters (not done); doors for other keys (not done); other line specials not done: 19, 31, 36, 103.
- E1M5: keys not in the engine: red card; weapons left out: chaingun, rocket launcher, chainsaw; teleporters (not done); doors for other keys (not done); other line specials not done: 31, 123.
- E1M6: keys not in the engine: yellow card, red card; monsters left out: lost soul; weapons left out: chaingun, rocket launcher, plasma gun, chainsaw; teleporters (not done); doors for other keys (not done); other line specials not done: 20, 22, 38, 48, 61, 103, 105, 107, 114, 120, 123.
- E1M7: keys not in the engine: yellow card, red card; monsters left out: lost soul; weapons left out: chaingun, rocket launcher, chainsaw; teleporters (not done); doors for other keys (not done); other line specials not done: 36, 38, 53, 61, 63, 71, 75, 103, 123.
- E1M8: monsters left out: baron; weapons left out: chaingun, rocket launcher; other line specials not done: 19, 31, 52.
- E1M9: keys not in the engine: yellow card, red card; weapons left out: chaingun, rocket launcher, plasma gun, chainsaw; doors for other keys (not done); other line specials not done: 31, 46, 71, 103, 112, 123.
- E2M1: keys not in the engine: yellow card; monsters left out: cacodemon, lost soul; weapons left out: chaingun; teleporters (not done); doors for other keys (not done); other line specials not done: 8, 18, 52, 101, 120, 123.
- E2M2: keys not in the engine: red card; monsters left out: cacodemon; weapons left out: chaingun, rocket launcher; teleporters (not done); doors for other keys (not done); other line specials not done: 13, 18, 31, 36, 48, 52, 63, 103, 105, 109, 112, 114.
- E2M3: keys not in the engine: red card, yellow skull; monsters left out: cacodemon, lost soul; weapons left out: chaingun, rocket launcher, chainsaw; teleporters (not done); doors for other keys (not done); other line specials not done: 12, 13, 35, 38, 48, 52, 77, 123, 127.
- E2M4: keys not in the engine: red skull; monsters left out: baron, cacodemon, lost soul; weapons left out: chaingun, rocket launcher, chainsaw; teleporters (not done); doors for other keys (not done); other line specials not done: 19, 31, 36, 37, 38, 52, 71, 100, 103, 109, 112, 123, 127, 130, 131.
- E2M5: keys not in the engine: red card, yellow skull; monsters left out: baron, cacodemon, lost soul; weapons left out: chaingun, rocket launcher, plasma gun, chainsaw; teleporters (not done); doors for other keys (not done); other line specials not done: 5, 7, 19, 22, 36, 38, 52, 53, 102, 103, 112, 120, 123, 124, 127, 141.
- E2M6: keys not in the engine: yellow card, red card; monsters left out: baron, cacodemon, lost soul; weapons left out: chaingun, rocket launcher, plasma gun, chainsaw; teleporters (not done); doors for other keys (not done); other line specials not done: 7, 19, 31, 36, 38, 48, 52, 61, 71, 103, 106, 120, 123.
- E2M7: keys not in the engine: yellow card, red card; monsters left out: baron, cacodemon; weapons left out: chaingun, rocket launcher, chainsaw; teleporters (not done); doors for other keys (not done); other line specials not done: 5, 19, 31, 36, 38, 40, 46, 48, 52, 71, 102, 103, 110, 112, 120, 123.
- E2M8: monsters left out: cyberdemon; weapons left out: chaingun, rocket launcher, plasma gun; other line specials not done: 40, 46, 48.
- E2M9: sector 712 sees too much: cut by position into 7 parts; keys not in the engine: red card; monsters left out: cacodemon, lost soul; weapons left out: chaingun, plasma gun, chainsaw; teleporters (not done); doors for other keys (not done); other line specials not done: 6, 18, 31, 38, 103, 109, 118.
- E3M1: monsters left out: cacodemon; weapons left out: rocket launcher; teleporters (not done); other line specials not done: 5, 48, 52.
- E3M2: keys not in the engine: red skull, yellow skull, blue skull; monsters left out: baron, cacodemon, lost soul; weapons left out: rocket launcher; teleporters (not done); doors for other keys (not done); other line specials not done: 19, 31, 37, 71, 103, 110, 118, 120, 123.
- E3M3: keys not in the engine: red card, yellow skull, blue skull; monsters left out: baron, cacodemon, lost soul; weapons left out: chaingun, rocket launcher, chainsaw; teleporters (not done); doors for other keys (not done); other line specials not done: 18, 19, 20, 25, 36, 38, 48, 53, 71, 103, 109, 110, 123.
- E3M4: keys not in the engine: red skull, yellow skull; monsters left out: cyberdemon, baron, cacodemon, lost soul; weapons left out: chaingun, rocket launcher, plasma gun, BFG; teleporters (not done); doors for other keys (not done); other line specials not done: 18, 36, 37, 38, 46, 47, 48, 52, 71, 103, 109, 112, 119, 123.
- E3M5: keys not in the engine: red skull, yellow skull, blue skull; monsters left out: cyberdemon, baron, cacodemon, lost soul; weapons left out: chaingun, rocket launcher, plasma gun, chainsaw, BFG; teleporters (not done); doors for other keys (not done); other line specials not done: 31, 37, 48, 103, 120, 123, 127.
- E3M6: keys not in the engine: red skull, yellow skull; monsters left out: baron, cacodemon, lost soul; weapons left out: chaingun, rocket launcher, chainsaw; teleporters (not done); doors for other keys (not done); other line specials not done: 6, 18, 22, 37, 40, 48, 52, 103, 119, 124, 127.
- E3M7: keys not in the engine: red skull, yellow skull, blue skull; monsters left out: cyberdemon, baron, cacodemon, lost soul; weapons left out: chaingun, rocket launcher, plasma gun, chainsaw, BFG; teleporters (not done); doors for other keys (not done); other line specials not done: 31, 37, 38, 48, 105, 109, 110, 114, 123, 130.
- E3M8: monsters left out: spider mastermind, baron, cacodemon; weapons left out: chaingun, rocket launcher, plasma gun; teleporters (not done); other line specials not done: 31, 40, 48, 103.
- E3M9: keys not in the engine: red skull, yellow skull, blue skull; monsters left out: baron, cacodemon, lost soul; weapons left out: chaingun, rocket launcher; teleporters (not done); doors for other keys (not done); other line specials not done: 38, 48, 52, 82.
- E4M1: keys not in the engine: yellow card, red card; weapons left out: chaingun, chainsaw; doors for other keys (not done); other line specials not done: 8, 31, 36, 38, 48, 63, 71, 103.
- E4M2: keys not in the engine: yellow card, red card; monsters left out: cacodemon, lost soul; weapons left out: chaingun, rocket launcher, chainsaw; teleporters (not done); doors for other keys (not done); other line specials not done: 5, 12, 13, 18, 19, 20, 31, 37, 38, 48, 51, 56, 60, 61, 63, 68, 69, 82, 102, 103, 130; 255 monsters or more: the kill count shows wrong.
- E4M3: keys not in the engine: yellow card, red card; weapons left out: chaingun, rocket launcher, plasma gun, chainsaw; doors for other keys (not done); other line specials not done: 3, 19, 31, 38, 61, 63, 71, 103, 109.
- E4M4: keys not in the engine: yellow card; monsters left out: cacodemon, lost soul; weapons left out: chaingun, rocket launcher; teleporters (not done); doors for other keys (not done); other line specials not done: 22, 31, 63, 102, 103, 109, 112, 123.
- E4M5: keys not in the engine: yellow card, red card; monsters left out: cacodemon, lost soul; weapons left out: chaingun, rocket launcher, plasma gun, chainsaw; teleporters (not done); doors for other keys (not done); other line specials not done: 6, 16, 19, 20, 31, 63, 102, 103, 109, 120.
- E4M6: keys not in the engine: yellow card, red card; monsters left out: baron, cacodemon, lost soul; weapons left out: chaingun, rocket launcher, plasma gun, chainsaw; teleporters (not done); doors for other keys (not done); other line specials not done: 20, 31, 38, 45, 56, 63, 103, 109, 123.
- E4M7: keys not in the engine: yellow card, red card; monsters left out: baron, cacodemon, lost soul; weapons left out: chaingun, rocket launcher, plasma gun, chainsaw; teleporters (not done); doors for other keys (not done); other line specials not done: 7, 18, 19, 20, 31, 35, 37, 38, 48, 56, 60, 61, 63, 103, 119, 120; 255 monsters or more: the kill count shows wrong.
- E4M8: monsters left out: spider mastermind, cyberdemon, cacodemon, lost soul; weapons left out: chaingun, rocket launcher, plasma gun, BFG; teleporters (not done); other line specials not done: 6, 14, 24, 31, 37, 48, 103, 123.
- E4M9: keys not in the engine: yellow card, red card; monsters left out: cacodemon, lost soul; weapons left out: chaingun, rocket launcher, chainsaw; teleporters (not done); doors for other keys (not done); other line specials not done: 3, 25, 31, 37, 38, 48, 52, 56, 61, 63, 71, 102, 103, 109, 123; 255 monsters or more: the kill count shows wrong.

"Not done" line specials are left as they are (the line does nothing);
keys the engine does not have leave their doors shut, so many levels
cannot be finished yet. A found problem that was there before: the
collision grid gives a cell the sector the BSP gives its centre, also in
the void just behind a wall, so the viewer can step into a sliver behind
a pit's wall (seen on E1M7 at -760, 1808).
