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

Regenerated 2026-12-13 (chaingun, backpack, damaging floors, radiation suit, rocket launcher) from a build of every level (all 36 assemble and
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
| E1M1 | built | 1 (254) | 182 | 105/114 | 7 | 20/20 | 44/44 | 204/204 | 10240 + 5446 + 3446 | 14.7 |
| E1M2 | built | 4 (208) | 208 | 97/126 | 4 | 23/40 | 46/74 | 152/267 | 10219 + 4956 + 2817 | 12.4 |
| E1M3 | built | 5 (254) | 207 | 81/100 | 7 | 36/50 | 52/93 | 174/300 | 10240 + 5382 + 3248 | 14.6 |
| E1M4 | built | 2 (254) | 163 | 66/93 | 8 | 15/22 | 39/66 | 201/296 | 10240 + 4865 + 3328 | 15.1 |
| E1M5 | built | 2 (254) | 169 | 60/66 | 8 | 7/8 | 21/23 | 220/241 | 10217 + 4335 + 3333 | 11.7 |
| E1M6 | built | 5 (254) | 200 | 62/85 | 6 | 15/21 | 36/51 | 201/362 | 10233 + 4479 + 3298 | 14.7 |
| E1M7 | built | 10 (254) | 254 | 69/106 | 5 | 32/65 | 41/99 | 191/529 | 10219 + 4974 + 3343 | 13.1 |
| E1M8 | built | 1 (254) | 97 | 49/50 | 8 | 10/10 | 43/43 | 31/31 | 10227 + 3540 + 1117 | 8.4 |
| E1M9 | built | 3 (254) | 190 | 83/124 | 6 | 19/29 | 47/66 | 190/282 | 10233 + 4756 + 3287 | 13.9 |
| E2M1 | built | 3 (254) | 185 | 81/109 | 5 | 32/34 | 42/48 | 191/223 | 10221 + 4612 + 3341 | 14.6 |
| E2M2 | built | 1 (254) | 133 | 61/61 | 8 | 9/9 | 29/29 | 66/66 | 10225 + 4058 + 1431 | 9.9 |
| E2M3 | built | 4 (208) | 205 | 109/137 | 5 | 23/27 | 35/51 | 129/175 | 10240 + 5674 + 2414 | 13.6 |
| E2M4 | built | 10 (254) | 254 | 77/113 | 5 | 25/40 | 31/64 | 143/292 | 10197 + 5124 + 2564 | 13.6 |
| E2M5 | built | 5 (254) | 227 | 50/70 | 8 | 34/46 | 56/86 | 173/320 | 10239 + 4587 + 3267 | 13.3 |
| E2M6 | built | 8 (254) | 191 | 68/85 | 6 | 31/56 | 47/98 | 173/327 | 10212 + 4530 + 3186 | 13.7 |
| E2M7 | built | 8 (254) | 254 | 51/93 | 6 | 26/64 | 39/99 | 176/401 | 10197 + 4760 + 3074 | 13.6 |
| E2M8 | built | 1 (254) | 54 | 32/34 | 8 | 7/7 | 14/14 | 36/36 | 10213 + 2887 + 871 | 4.8 |
| E2M9 | built | 23 (254) | 254 | 90/134 | 3 | 36/63 | 58/115 | 177/411 | 10184 + 5163 + 3347 | 13.7 |
| E3M1 | built | 1 (254) | 111 | 25/25 | 8 | 3/3 | 8/8 | 104/104 | 10240 + 3438 + 1667 | 6.6 |
| E3M2 | built | 1 (254) | 139 | 33/37 | 8 | 22/22 | 39/39 | 152/152 | 10209 + 3590 + 2734 | 11.2 |
| E3M3 | built | 5 (254) | 252 | 72/118 | 5 | 28/74 | 88/204 | 147/445 | 10240 + 4985 + 3225 | 14.8 |
| E3M4 | built | 8 (254) | 160 | 33/60 | 7 | 23/42 | 80/135 | 165/339 | 10240 + 3948 + 3344 | 13.4 |
| E3M5 | built | 3 (254) | 247 | 84/113 | 5 | 17/27 | 34/61 | 182/301 | 10239 + 5138 + 3057 | 14.8 |
| E3M6 | built | 1 (254) | 183 | 57/61 | 8 | 20/20 | 54/54 | 161/161 | 10193 + 4414 + 3011 | 13.1 |
| E3M7 | built | 4 (254) | 168 | 37/57 | 5 | 50/68 | 77/145 | 140/285 | 10240 + 4008 + 3238 | 14.1 |
| E3M8 | built | 1 (254) | 33 | 27/28 | 8 | 9/9 | 11/11 | 66/66 | 10240 + 2852 + 1245 | 8.4 |
| E3M9 | built | 5 (254) | 252 | 82/103 | 5 | 15/26 | 32/58 | 207/400 | 10227 + 5158 + 3354 | 13.8 |
| E4M1 | built | 3 (254) | 222 | 69/84 | 8 | 36/46 | 59/99 | 182/253 | 10240 + 5370 + 3422 | 14.7 |
| E4M2 | built | 10 (254) | 229 | 71/115 | 4 | 36/85 | 69/218 | 175/659 | 10233 + 4720 + 3443 | 12.6 |
| E4M3 | built | 6 (254) | 247 | 55/69 | 8 | 27/44 | 71/101 | 175/377 | 10233 + 4848 + 3388 | 12.7 |
| E4M4 | built | 16 (254) | 223 | 58/77 | 6 | 15/29 | 40/77 | 208/442 | 10201 + 4627 + 3429 | 13.3 |
| E4M5 | built | 6 (254) | 215 | 61/75 | 7 | 26/35 | 45/61 | 191/392 | 10225 + 4652 + 3329 | 13.7 |
| E4M6 | built | 8 (254) | 197 | 59/94 | 5 | 15/37 | 31/72 | 207/536 | 10227 + 4350 + 3338 | 13.1 |
| E4M7 | built | 35 (254) | 225 | 57/111 | 3 | 43/110 | 53/192 | 201/935 | 10240 + 4668 + 3448 | 13.7 |
| E4M8 | built | 42 (192) | 189 | 51/81 | 6 | 39/60 | 57/112 | 237/313 | 10231 + 4206 + 3455 | 14.1 |
| E4M9 | built | 47 (254) | 154 | 69/122 | 3 | 21/71 | 62/157 | 207/740 | 10240 + 4268 + 3453 | 12.4 |

- E1M1: weapons left out: chainsaw; their ammunition left out: cell; power-ups left out: berserk.
- E1M2: power-ups left out: computer map.
- E1M3: weapons left out: chainsaw; power-ups left out: invisibility; the secret exit leads to the next level, not the secret one.
- E1M4: nothing left out.
- E1M5: weapons left out: chainsaw.
- E1M6: weapons left out: plasma gun, chainsaw; their ammunition left out: cell; power-ups left out: berserk, invisibility; specials skipped, their sector has a mover with another end: 107 (WR fast door close).
- E1M7: weapons left out: chainsaw; their ammunition left out: cell; power-ups left out: invisibility; line specials not done: 53 (W1 perpetual platform); specials skipped, their sector has a mover with another end: 61 (SR door open, stays).
- E1M8: their ammunition left out: cell pack.
- E1M9: weapons left out: plasma gun, chainsaw; power-ups left out: invisibility.
- E2M1: nothing left out.
- E2M2: nothing left out.
- E2M3: weapons left out: chainsaw; their ammunition left out: cell, cell pack; power-ups left out: berserk; line specials not done: 77 (WR fast crusher).
- E2M4: weapons left out: chainsaw; power-ups left out: invulnerability, berserk, invisibility, computer map.
- E2M5: weapons left out: plasma gun, chainsaw; their ammunition left out: cell; power-ups left out: light amplification; line specials not done: 53 (W1 perpetual platform), 141 (W1 silent crusher); specials skipped, their sector has a mover with another end: 123 (SR fast lift); the secret exit leads to the next level, not the secret one.
- E2M6: weapons left out: plasma gun, chainsaw; their ammunition left out: cell, cell pack; power-ups left out: berserk, computer map.
- E2M7: weapons left out: chainsaw; power-ups left out: berserk, computer map; specials skipped, their sector has a mover with another end: 36 (W1 floor down to highest + 8, fast).
- E2M8: monsters left out: cyberdemon (2); no exit line: the level ends when its boss dies (not done); weapons left out: plasma gun; their ammunition left out: cell.
- E2M9: sector 712 sees too much: cut by position into 7 parts; weapons left out: plasma gun, chainsaw; their ammunition left out: cell, cell pack; power-ups left out: berserk; line specials not done: 6 (W1 fast crusher); specials skipped, their sector has a mover with another end: 18 (S1 floor up to next).
- E3M1: power-ups left out: berserk.
- E3M2: power-ups left out: computer map.
- E3M3: weapons left out: chainsaw; their ammunition left out: cell pack; power-ups left out: berserk, invisibility; line specials not done: 25 (W1 crusher), 53 (W1 perpetual platform); specials skipped, their sector has a mover with another end: 18 (S1 floor up to next), 33 (D1 red door, stays open).
- E3M4: monsters left out: cyberdemon (1); weapons left out: plasma gun, BFG; their ammunition left out: cell, cell pack; power-ups left out: berserk, computer map.
- E3M5: monsters left out: cyberdemon (1); weapons left out: plasma gun, BFG, chainsaw; their ammunition left out: cell, cell pack; power-ups left out: berserk.
- E3M6: weapons left out: chainsaw; power-ups left out: berserk; line specials not done: 6 (W1 fast crusher); specials skipped, their sector has a mover with another end: 18 (S1 floor up to next), 22 (W1 floor up to next, change texture), 127 (S1 fast stairs 16); the secret exit leads to the next level, not the secret one.
- E3M7: monsters left out: cyberdemon (1); weapons left out: plasma gun, BFG, chainsaw; their ammunition left out: cell, cell pack; power-ups left out: berserk, invisibility, computer map; specials skipped, their sector has a mover with another end: 123 (SR fast lift), 130 (W1 floor up to next, fast).
- E3M8: monsters left out: spider mastermind (1); no exit line: the level ends when its boss dies (not done); weapons left out: plasma gun; their ammunition left out: cell.
- E3M9: nothing left out.
- E4M1: weapons left out: chainsaw; power-ups left out: berserk.
- E4M2: weapons left out: chainsaw; their ammunition left out: cell; power-ups left out: berserk, invisibility; line specials not done: 56 (W1 floor up to ceiling - 8, crushing); specials skipped, their sector has a mover with another end: 5 (W1 floor up to lowest ceiling), 18 (S1 floor up to next), 20 (S1 floor up to next, change texture), 62 (SR lift), 68 (SR floor up to next, change texture), 69 (SR floor up to next), 130 (W1 floor up to next, fast); 324 monsters: the end screen counts them in a byte, as 255 at most; the secret exit leads to the next level, not the secret one.
- E4M3: weapons left out: plasma gun, chainsaw; power-ups left out: invisibility, light amplification; specials skipped, their sector has a mover with another end: 3 (W1 door close).
- E4M4: power-ups left out: computer map.
- E4M5: weapons left out: plasma gun, chainsaw; their ammunition left out: cell; power-ups left out: berserk; line specials not done: 6 (W1 fast crusher), 16 (W1 door close, opens after 30 s); specials skipped, their sector has a mover with another end: 20 (S1 floor up to next, change texture).
- E4M6: weapons left out: plasma gun, chainsaw; their ammunition left out: cell; power-ups left out: berserk, invisibility; line specials not done: 56 (W1 floor up to ceiling - 8, crushing); specials skipped, their sector has a mover with another end: 62 (SR lift).
- E4M7: sector 728 sees too many things: a zone of its own, with room for 183 of its 180 (the rest wait); sector 936 sees too many things: a zone of its own, with room for 183 of its 201 (the rest wait); weapons left out: plasma gun, chainsaw; their ammunition left out: cell; power-ups left out: berserk, invisibility; line specials not done: 56 (W1 floor up to ceiling - 8, crushing); specials skipped, their sector has a mover with another end: 38 (W1 floor down to lowest), 119 (W1 floor up to next); 448 monsters: the end screen counts them in a byte, as 255 at most.
- E4M8: sector 154 sees too much: cut by position into 6 parts; sector 29 sees too many things: a zone of its own, with room for 184 of its 201 (the rest wait); sector 38 sees too many things: a zone of its own, with room for 184 of its 205 (the rest wait); sector 154 sees too many things: a zone of its own, with room for 184 of its 232 (the rest wait); sector 154 sees too many things: a zone of its own, with room for 184 of its 233 (the rest wait); sector 154 sees too many things: a zone of its own, with room for 184 of its 237 (the rest wait); sector 154 sees too many things: a zone of its own, with room for 184 of its 236 (the rest wait); sector 154 sees too many things: a zone of its own, with room for 184 of its 198 (the rest wait); sector 154 sees too many things: a zone of its own, with room for 184 of its 209 (the rest wait); monsters left out: cyberdemon (4), spider mastermind (1); weapons left out: plasma gun, BFG; their ammunition left out: cell; power-ups left out: invulnerability, berserk, computer map; line specials not done: 6 (W1 fast crusher).
- E4M9: sector 61 sees too many things: a zone of its own, with room for 186 of its 182 (the rest wait); sector 90 sees too many things: a zone of its own, with room for 186 of its 207 (the rest wait); sector 91 sees too many things: a zone of its own, with room for 186 of its 180 (the rest wait); sector 140 sees too many things: a zone of its own, with room for 186 of its 185 (the rest wait); sector 152 sees too many things: a zone of its own, with room for 186 of its 182 (the rest wait); sector 289 sees too many things: a zone of its own, with room for 186 of its 188 (the rest wait); sector 531 sees too many things: a zone of its own, with room for 186 of its 183 (the rest wait); sector 536 sees too many things: a zone of its own, with room for 186 of its 190 (the rest wait); sector 537 sees too many things: a zone of its own, with room for 186 of its 185 (the rest wait); sector 541 sees too many things: a zone of its own, with room for 186 of its 177 (the rest wait); weapons left out: chainsaw; their ammunition left out: cell; power-ups left out: invulnerability, berserk, invisibility; line specials not done: 25 (W1 crusher), 56 (W1 floor up to ceiling - 8, crushing); specials skipped, their sector has a mover with another end: 3 (W1 door close); 359 monsters: the end screen counts them in a byte, as 255 at most.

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
