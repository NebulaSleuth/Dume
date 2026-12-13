# Dume: the levels of Freedoom Phase 1

Every map of `freedoom1.wad` (E1M1-E4M9) converts and assembles:
`DUME_MAP=E2M4 python src/build.py` builds `src/build/dume.reu` and a copy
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
docstring has the layout); `src/dume_zone.s` switches them, keeps the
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

Regenerated 2026-12-13 (chaingun and backpack) from a build of every level (all 36 assemble and
link; again after the zone fix, the barons, and the cacodemon and lost
soul) by
`tools/dume_levels.py`: build each map, keep its `build/dume_map.json`
and the build's output as `<MAP>.json` and `<MAP>.log` in a folder, then
`python tools/dume_levels.py WAD folder`.

(Zones (sectors at most): the zones and the sector limit they were cut
to. Textures, movers, lines, things: the most in one zone / the level's.
RAM image parts: the two rooms and the game's tables.)

| Map | Built | Zones (sectors at most) | Most loaded | Textures zone/level | Shades | Movers zone/level | Lines zone/level | Things zone/level | RAM image parts (bytes) | XRAM MB |
|---|---|---|---|---|---|---|---|---|---|---|
| E1M1 | built | 1 (254) | 182 | 105/114 | 7 | 20/20 | 44/44 | 203/203 | 10240 + 5446 + 3433 | 14.6 |
| E1M2 | built | 4 (208) | 208 | 97/126 | 4 | 23/40 | 46/74 | 152/267 | 10219 + 4956 + 2817 | 12.4 |
| E1M3 | built | 5 (254) | 207 | 81/100 | 7 | 36/50 | 52/93 | 174/297 | 10240 + 5382 + 3248 | 14.6 |
| E1M4 | built | 2 (254) | 202 | 71/93 | 8 | 16/22 | 39/66 | 207/292 | 10240 + 5232 + 3413 | 14.8 |
| E1M5 | built | 2 (254) | 169 | 60/66 | 8 | 7/8 | 21/23 | 219/238 | 10217 + 4335 + 3320 | 11.6 |
| E1M6 | built | 6 (254) | 208 | 64/85 | 6 | 15/21 | 36/51 | 207/342 | 10184 + 4626 + 3376 | 14.5 |
| E1M7 | built | 10 (254) | 254 | 69/106 | 5 | 33/65 | 42/99 | 191/513 | 10219 + 4974 + 3360 | 13.1 |
| E1M8 | built | 1 (254) | 97 | 49/50 | 8 | 10/10 | 43/43 | 28/28 | 10227 + 3540 + 1078 | 8.3 |
| E1M9 | built | 3 (254) | 192 | 87/124 | 6 | 21/29 | 50/66 | 191/269 | 10240 + 5328 + 3344 | 13.9 |
| E2M1 | built | 3 (254) | 198 | 89/109 | 5 | 32/34 | 42/48 | 191/221 | 10179 + 4886 + 3341 | 14.5 |
| E2M2 | built | 1 (254) | 133 | 61/61 | 8 | 9/9 | 29/29 | 65/65 | 10225 + 4058 + 1418 | 9.9 |
| E2M3 | built | 4 (208) | 205 | 109/137 | 5 | 23/27 | 35/51 | 121/166 | 10240 + 5674 + 2310 | 13.6 |
| E2M4 | built | 10 (254) | 254 | 77/113 | 5 | 25/40 | 31/64 | 135/276 | 10197 + 5124 + 2460 | 13.4 |
| E2M5 | built | 4 (254) | 251 | 54/70 | 8 | 33/46 | 53/86 | 182/304 | 10224 + 4870 + 3347 | 13.3 |
| E2M6 | built | 7 (254) | 218 | 64/85 | 6 | 31/56 | 47/98 | 175/316 | 10184 + 4706 + 3212 | 13.5 |
| E2M7 | built | 8 (254) | 254 | 51/93 | 6 | 26/64 | 39/99 | 168/383 | 10197 + 4760 + 2970 | 13.5 |
| E2M8 | built | 1 (254) | 54 | 32/34 | 8 | 7/7 | 14/14 | 30/30 | 10213 + 2887 + 793 | 4.7 |
| E2M9 | built | 23 (254) | 254 | 90/134 | 3 | 36/63 | 58/115 | 158/379 | 10184 + 5163 + 3100 | 13.7 |
| E3M1 | built | 1 (254) | 111 | 25/25 | 8 | 3/3 | 8/8 | 100/100 | 10240 + 3438 + 1615 | 6.6 |
| E3M2 | built | 1 (254) | 139 | 33/37 | 8 | 22/22 | 39/39 | 151/151 | 10209 + 3590 + 2721 | 11.1 |
| E3M3 | built | 5 (254) | 252 | 72/118 | 5 | 28/74 | 88/204 | 141/420 | 10240 + 4985 + 3147 | 14.7 |
| E3M4 | built | 6 (254) | 176 | 33/60 | 8 | 28/42 | 80/135 | 157/308 | 10212 + 3883 + 3275 | 14.9 |
| E3M5 | built | 3 (254) | 247 | 84/113 | 5 | 17/27 | 34/61 | 175/292 | 10239 + 5138 + 2966 | 14.8 |
| E3M6 | built | 1 (254) | 183 | 57/61 | 8 | 20/20 | 54/54 | 144/144 | 10193 + 4414 + 2790 | 13.1 |
| E3M7 | built | 4 (254) | 188 | 44/57 | 5 | 52/68 | 81/145 | 122/236 | 10240 + 4280 + 3058 | 14.1 |
| E3M8 | built | 1 (254) | 33 | 27/28 | 8 | 9/9 | 11/11 | 56/56 | 10240 + 2852 + 1115 | 8.3 |
| E3M9 | built | 5 (254) | 252 | 82/103 | 5 | 15/26 | 32/58 | 207/389 | 10227 + 5158 + 3354 | 13.7 |
| E4M1 | built | 3 (254) | 222 | 69/84 | 8 | 36/46 | 59/99 | 182/253 | 10240 + 5370 + 3422 | 14.6 |
| E4M2 | built | 13 (254) | 218 | 66/115 | 4 | 33/85 | 67/218 | 159/637 | 10216 + 4574 + 3194 | 13.0 |
| E4M3 | built | 4 (254) | 251 | 55/69 | 8 | 27/44 | 71/101 | 175/362 | 10233 + 4880 + 3388 | 12.2 |
| E4M4 | built | 13 (254) | 223 | 58/77 | 7 | 17/29 | 42/77 | 207/424 | 10201 + 4686 + 3450 | 14.9 |
| E4M5 | built | 7 (254) | 215 | 61/75 | 7 | 27/35 | 45/61 | 190/378 | 10225 + 4652 + 3323 | 13.8 |
| E4M6 | built | 8 (254) | 189 | 60/94 | 5 | 16/37 | 31/72 | 207/520 | 10224 + 4305 + 3345 | 12.9 |
| E4M7 | built | 24 (254) | 248 | 60/111 | 4 | 43/110 | 53/192 | 191/896 | 10240 + 4955 + 3448 | 15.0 |
| E4M8 | built | 37 (254) | 205 | 51/81 | 6 | 46/60 | 57/112 | 211/276 | 10197 + 4368 + 3452 | 13.4 |
| E4M9 | built | 35 (254) | 162 | 70/122 | 4 | 22/71 | 62/157 | 197/714 | 10176 + 4226 + 3447 | 14.2 |

- E1M1: weapons left out: chainsaw; their ammunition left out: rocket, cell; power-ups left out: berserk.
- E1M2: power-ups left out: computer map.
- E1M3: weapons left out: rocket launcher, chainsaw; their ammunition left out: box of rockets; power-ups left out: invisibility; the secret exit leads to the next level, not the secret one.
- E1M4: weapons left out: rocket launcher; their ammunition left out: box of rockets; power-ups left out: radiation suit.
- E1M5: weapons left out: rocket launcher, chainsaw; their ammunition left out: rocket, box of rockets.
- E1M6: weapons left out: rocket launcher, plasma gun, chainsaw; their ammunition left out: rocket, box of rockets, cell; power-ups left out: berserk, invisibility, radiation suit; specials skipped, their sector has a mover with another end: 107 (WR fast door close).
- E1M7: weapons left out: rocket launcher, chainsaw; their ammunition left out: rocket, box of rockets, cell; power-ups left out: invisibility, radiation suit; line specials not done: 53 (W1 perpetual platform); specials skipped, their sector has a mover with another end: 61 (SR door open, stays).
- E1M8: weapons left out: rocket launcher; their ammunition left out: box of rockets, cell pack.
- E1M9: weapons left out: rocket launcher, plasma gun, chainsaw; their ammunition left out: rocket; power-ups left out: invisibility, radiation suit.
- E2M1: power-ups left out: radiation suit.
- E2M2: weapons left out: rocket launcher.
- E2M3: weapons left out: rocket launcher, chainsaw; their ammunition left out: rocket, box of rockets, cell, cell pack; power-ups left out: berserk, radiation suit; line specials not done: 77 (WR fast crusher).
- E2M4: weapons left out: rocket launcher, chainsaw; their ammunition left out: rocket, box of rockets; power-ups left out: invulnerability, berserk, invisibility, computer map.
- E2M5: weapons left out: rocket launcher, plasma gun, chainsaw; their ammunition left out: rocket, box of rockets, cell; power-ups left out: light amplification; line specials not done: 53 (W1 perpetual platform), 141 (W1 silent crusher); specials skipped, their sector has a mover with another end: 123 (SR fast lift); the secret exit leads to the next level, not the secret one.
- E2M6: weapons left out: rocket launcher, plasma gun, chainsaw; their ammunition left out: rocket, box of rockets, cell, cell pack; power-ups left out: berserk, computer map.
- E2M7: weapons left out: rocket launcher, chainsaw; their ammunition left out: rocket, box of rockets; power-ups left out: berserk, radiation suit, computer map; specials skipped, their sector has a mover with another end: 36 (W1 floor down to highest + 8, fast).
- E2M8: monsters left out: cyberdemon (2); no exit line: the level ends when its boss dies (not done); weapons left out: rocket launcher, plasma gun; their ammunition left out: box of rockets, cell.
- E2M9: sector 712 sees too much: cut by position into 7 parts; weapons left out: plasma gun, chainsaw; their ammunition left out: rocket, box of rockets, cell, cell pack; power-ups left out: berserk, radiation suit; line specials not done: 6 (W1 fast crusher); specials skipped, their sector has a mover with another end: 18 (S1 floor up to next).
- E3M1: weapons left out: rocket launcher; their ammunition left out: rocket; power-ups left out: berserk.
- E3M2: weapons left out: rocket launcher; power-ups left out: computer map.
- E3M3: weapons left out: rocket launcher, chainsaw; their ammunition left out: rocket, box of rockets, cell pack; power-ups left out: berserk, invisibility; line specials not done: 25 (W1 crusher), 53 (W1 perpetual platform); specials skipped, their sector has a mover with another end: 18 (S1 floor up to next), 33 (D1 red door, stays open).
- E3M4: monsters left out: cyberdemon (1); weapons left out: rocket launcher, plasma gun, BFG; their ammunition left out: rocket, box of rockets, cell, cell pack; power-ups left out: berserk, radiation suit, computer map.
- E3M5: monsters left out: cyberdemon (1); weapons left out: rocket launcher, plasma gun, BFG, chainsaw; their ammunition left out: rocket, box of rockets, cell, cell pack; power-ups left out: berserk, radiation suit.
- E3M6: weapons left out: rocket launcher, chainsaw; their ammunition left out: rocket, box of rockets; power-ups left out: berserk; line specials not done: 6 (W1 fast crusher); specials skipped, their sector has a mover with another end: 18 (S1 floor up to next), 22 (W1 floor up to next, change texture), 127 (S1 fast stairs 16); the secret exit leads to the next level, not the secret one.
- E3M7: monsters left out: cyberdemon (1); weapons left out: rocket launcher, plasma gun, BFG, chainsaw; their ammunition left out: rocket, box of rockets, cell, cell pack; power-ups left out: berserk, invisibility, computer map; specials skipped, their sector has a mover with another end: 123 (SR fast lift), 130 (W1 floor up to next, fast).
- E3M8: monsters left out: spider mastermind (1); no exit line: the level ends when its boss dies (not done); weapons left out: rocket launcher, plasma gun; their ammunition left out: rocket, box of rockets, cell.
- E3M9: weapons left out: rocket launcher; their ammunition left out: rocket, box of rockets.
- E4M1: weapons left out: chainsaw; power-ups left out: berserk.
- E4M2: weapons left out: rocket launcher, chainsaw; their ammunition left out: rocket, box of rockets, cell; power-ups left out: berserk, invisibility, radiation suit; line specials not done: 56 (W1 floor up to ceiling - 8, crushing); specials skipped, their sector has a mover with another end: 5 (W1 floor up to lowest ceiling), 18 (S1 floor up to next), 20 (S1 floor up to next, change texture), 62 (SR lift), 68 (SR floor up to next, change texture), 69 (SR floor up to next), 130 (W1 floor up to next, fast); 324 monsters: the end screen counts them in a byte, as 255 at most; the secret exit leads to the next level, not the secret one.
- E4M3: weapons left out: rocket launcher, plasma gun, chainsaw; their ammunition left out: rocket, box of rockets; power-ups left out: invisibility, light amplification; specials skipped, their sector has a mover with another end: 3 (W1 door close).
- E4M4: weapons left out: rocket launcher; their ammunition left out: rocket, box of rockets; power-ups left out: radiation suit, computer map.
- E4M5: weapons left out: rocket launcher, plasma gun, chainsaw; their ammunition left out: rocket, box of rockets, cell; power-ups left out: berserk; line specials not done: 6 (W1 fast crusher), 16 (W1 door close, opens after 30 s); specials skipped, their sector has a mover with another end: 20 (S1 floor up to next, change texture).
- E4M6: weapons left out: rocket launcher, plasma gun, chainsaw; their ammunition left out: rocket, box of rockets, cell; power-ups left out: berserk, invisibility, radiation suit; line specials not done: 56 (W1 floor up to ceiling - 8, crushing); specials skipped, their sector has a mover with another end: 62 (SR lift).
- E4M7: sector 936 sees too many things: a zone of its own, with room for 183 of its 191 (the rest wait); weapons left out: rocket launcher, plasma gun, chainsaw; their ammunition left out: rocket, box of rockets, cell; power-ups left out: berserk, invisibility; line specials not done: 56 (W1 floor up to ceiling - 8, crushing); specials skipped, their sector has a mover with another end: 38 (W1 floor down to lowest), 119 (W1 floor up to next); 448 monsters: the end screen counts them in a byte, as 255 at most.
- E4M8: sector 29 sees too many things: a zone of its own, with room for 180 of its 176 (the rest wait); sector 38 sees too many things: a zone of its own, with room for 180 of its 180 (the rest wait); sector 154 sees too many things: a zone of its own, with room for 180 of its 211 (the rest wait); monsters left out: cyberdemon (4), spider mastermind (1); weapons left out: rocket launcher, plasma gun, BFG; their ammunition left out: rocket, box of rockets, cell; power-ups left out: invulnerability, berserk, radiation suit, computer map; line specials not done: 6 (W1 fast crusher).
- E4M9: sector 90 sees too many things: a zone of its own, with room for 185 of its 197 (the rest wait); sector 140 sees too many things: a zone of its own, with room for 185 of its 178 (the rest wait); sector 289 sees too many things: a zone of its own, with room for 185 of its 182 (the rest wait); sector 531 sees too many things: a zone of its own, with room for 185 of its 177 (the rest wait); sector 536 sees too many things: a zone of its own, with room for 185 of its 184 (the rest wait); sector 537 sees too many things: a zone of its own, with room for 185 of its 179 (the rest wait); weapons left out: rocket launcher, chainsaw; their ammunition left out: rocket, box of rockets, cell; power-ups left out: invulnerability, berserk, invisibility, radiation suit; line specials not done: 25 (W1 crusher), 56 (W1 floor up to ceiling - 8, crushing); specials skipped, their sector has a mover with another end: 3 (W1 door close); 359 monsters: the end screen counts them in a byte, as 255 at most.

Since the table before (`c580430`): keys of every colour, key doors,
teleporters, walk-over exits and most line specials are in (`5133e82`),
so zones, movers and lines grew (E4M8 from 7 zones to 29, E4M7 from 15
to 20, E4M9 from 11 to 24) and some levels lost a shade.

What stops a level being played to its end, over all of them:

- **Monsters**: barons, cacodemons and lost souls are in (2026-12-12):
  E1M8's 666 block lowers when the last of its three barons dies. Left
  out: the cyberdemon (E3M4, E3M5, E3M7, E4M8) and the spider mastermind
  (E3M8, E4M8). E2M8 and E3M8 have no exit line: they end when the boss
  dies, and there is no boss.
- **Sprite frames**: a level holds only its own monsters' frames; the
  monsters' are numbered in 16 bits, the rest below 256. The most is 339.
- **Sectors home in no zone**: none. E3M7, E4M7, E4M8 and E4M9 each had
  one after `5133e82`: not for the sectors it sees but for its things.
  The game's tables (`$6880-$75FF`) are as long as the most movers, lines
  and things in any zone, and one zone busy with lines left the others
  too little room for things. Now such a map is cut again with three
  limits (things, lines, movers) and each zone held to all of them
  (`capped_cut`): E3M7 (3 zones now, not 7) and E4M7 fit. Where no limits
  fit (E4M8's sector 154, E4M9's 90), the sector is a zone of its own
  and the things beyond the tables' room wait in the level's state, as
  monsters outside a zone do (the level's last ones in that zone,
  whatever they are). With lost souls and cacodemons counted as things
  (2026-12-12) there are more such zones: E4M7's sector 936 (6 of 189
  wait), E4M8's 38 and 154 (30 of 210 wait), E4M9's 90 (11 of 196) and
  140, 289, 531, 536, 537 (all of theirs fit, but no cut with the others
  held to the limits). Tested in VICE before that: E4M8 from inside
  sector 154 draws and plays.
- **Line specials not done** (the line does nothing): 6, 25, 77, 141
  (crushers), 56 (floor up to crush), 53 (perpetual platform), 16 (door
  that opens again after 30 s). In 12 levels.
- **Skipped specials**: a sector has one mover, and a second special that
  wants another end for it is left out. In 14 levels; E4M2 has seven.
- Weapons, their ammunition and power-ups left out make levels harder,
  not impossible.
- The end screen counts monsters in a byte: E4M2, E4M7 and E4M9 have
  more than 255 (counted at the middle skill, left-out ones too).
- A secret exit leads to the next level, not the secret level.

A found problem that was there before: the collision grid gives a cell
the sector the BSP gives its centre, also in the void just behind a wall,
so the viewer can step into a sliver behind a pit's wall (seen on E1M7
at -760, 1808).
