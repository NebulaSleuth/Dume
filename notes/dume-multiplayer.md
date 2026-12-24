# Dume multiplayer over the relay: a design note

Written 2026-12-14. Stage 1 (fixed steps) is built: see "Stage 1, fixed
steps" near the end; the rest is not. It says how Dume could play
co-op (and later deathmatch) between C64 Ultimates through the relay in
`D:\Repos\relay`, what has to change in Dume first, and in what order.
Freedoom remains the only data: its maps already have the co-op and
deathmatch starts and its sprites have the player frames.

## The relay, as far as Dume is concerned

The relay (`README.md` and `docs/guide.md` there) is a lobby and lockstep
server that Arena (`ARNA`) and X-Racer (`RACR`) already use, over UDP
through the Ultimate's command interface.

- **Lobby.** HELLO with a game code, a name and a group code (or none for
  quick match). LOBBY every half second, then START (41 bytes): the seed,
  the players, the step rate (1-50 Hz), the input delay, this machine's
  slot and every player's name.
- **Lockstep.** Each step a machine sends INPUT: one input byte (7 bits are
  the game's), the first step it lacks, and its latest checksum. The relay
  makes each step from every player's latest byte and sends STEPS. A slow
  machine never stalls the others: its byte lands in a later step. Every
  machine runs the same steps, so the game must be deterministic.
- **Desyncs.** Checksums of the game state for chosen steps; the relay
  sends DESYNC when they differ.
- **Results and statistics.** RESULT at a round's end, END from the relay,
  then HELLO again for the next match. Names, tokens and leaderboards come
  free.
- **Limits.** 2 to 4 players. A match lasts at most 1-60 minutes (set per
  game). A player silent for about 3 seconds has left: its slot is `$FF`
  from that step on.
- **Adding Dume** is one entry in the relay's `games.json`, the operator's
  own file. A first guess:

      "DUME": { "title": "Dume", "players": [2, 4], "rate": 15, "delay": 2,
                "countdown": 20, "max_minutes": 60,
                "score": "KILLS", "other": "DEATHS",
                "rank": ["wins", "score", "-other"] }

## What Dume does now, and why it does not fit yet

1. **Time is the frame's `dt`** (before stage 1; now fixed steps). `move` (`src/dume.s`) sets `dt` to the
   VIC-X frames since the last drawn frame (60 a second on the board, at
   most 8), and the player, `game_tick`, `mon_tick`, `weapon_tick`,
   `things_tick` and `movers` all advance by it. A shot starts only on a
   drawn frame. Two machines drawing at different rates compute different
   games.
2. **The random generator is stirred with the raster.** `rnd`
   (`src/dume_ai.s`) is an 8-bit LFSR that EORs `$D012` in, so no two
   machines get the same numbers.
3. **Monsters know one player.** The AI works from `mdx` = viewer - thing
   and `mdist`; sight, chasing, attacks and facing all use "the viewer".
4. **Input is read where it is used.** `move` reads `$DC00` and `keys`
   reads the keyboard (space to use, `,` `.` and C= to step sideways, 1-5
   for the weapons, F-keys for detail).
5. **The level is loaded a zone at a time** (`src/dume_zone.s`), switched
   as the viewer moves. A monster outside the loaded zone waits. Only 8
   levels are one zone: E1M1, E1M8, E2M2, E2M8, E3M1, E3M2, E3M6 and E3M8
   (`notes/dume-levels.md`).
6. **The converter keeps only the single-player things.** `dume_conv.py`
   takes things with flag 2 (medium skill) and drops those with flag 16
   (multiplayer only); it keeps start 1 and ignores starts 2-4 and the
   deathmatch starts (type 11).
7. **Memory is full** (before stage 5's first step). `notes/dume-handoff.md`: about 120 bytes free in
   `ONCE`, 200 in the BSS; new code that is not needed every frame goes in
   the overlay (`src/dume_level.s`, $D80 room, fetched from XRAM).

## The design

### Fixed steps, drawn when the machine can

The game advances in steps of a fixed length, and the drawing runs as
often as it can between them:

    loop:  while a step is due and held:  run the step (input, game_tick)
           draw a frame
           send INPUT

- 15 steps a second fits VIC-X's 60 Hz frames: a step is `dt` = 4, the
  units the code already uses, so speeds and timers keep their meaning.
- At 3 frames a second a machine runs 5 steps a drawn frame. That is
  affordable only if a step is cheap next to a frame: measure a step's
  cost first (`tools/dume_prof.py`) on the heavy view with every monster
  awake. If it is not cheap, 10 steps a second (`dt` = 6) is the fallback.
- Single player can use the same loop with the local stick as the step
  input, so there is one game loop, not two.
- Input latency is the input delay (2 steps, 133 ms) plus the time to the
  next drawn frame. On a slow view that is what the player feels most.

### Determinism

Every machine must compute exactly the same game from the seed and the
steps. Concretely:

- `rnd`: a 16-bit LFSR seeded from START, without `$D012`. Called only by
  the game logic; sound and anything local get their own generator.
- Nothing in a step may read a frame result: the drawn subsector
  (`ssbuf`, `sp_sec`), the frame counter, detail settings, or where the
  sprites were drawn. Monster heights at ledges (`dume_spr.s`) are drawing
  only and stay as they are.
- Doors, lifts and switches change only in a step, from a player's use bit
  or a walk-over line crossed in a step.
- Things taken, monsters killed and damage done are all decided in steps;
  the HUD and sounds follow from them.
- An audit of `dume_ai.s`, `dume_game.s` and `move` for anything else, with
  a test (below) that proves it.

### Several players

- A player record per slot (position, angle, health, armour, ammunition,
  weapons, keys, the weapon's timer), the local one being the viewer.
  `move` becomes "move player X by its step input".
- Monsters pick a target: the player that hurt them last, else the nearest
  one they can see, decided in a step. `mdx`/`mdist` are worked out from
  the target, not the viewer.
- Other players are drawn as things with Freedoom's player frames (the
  converter adds them to the sprite set like a monster's).
- A dead player in co-op comes back at its own start with the pistol, as
  Freedoom does; the monsters stay as they are.
- The level ends for everyone when any player uses the exit (in a step).
  Each machine sends RESULT, waits for END, loads the next level, and
  sends HELLO again with the same group. The carry-over (`$02A7`) holds
  every player's, not one.

### The input byte

Seven bits:

| Bits | Meaning |
|---|---|
| 0-3 | the stick: up, down, left, right |
| 4 | fire |
| 5 | step sideways (C= held, or `,` / `.` with left/right) |
| 6 | use (space) |

A weapon change does not fit as a bit, so it is a command: up and down
together (which a stick cannot give) mean "pick a weapon", with bits 2-4
the weapon's number, for one step. F-keys and detail stay local.

### Zones

The hard part. A zone switch changes what each machine holds, and a
monster outside the loaded zone waits, so two players in different zones
would make different games. In order of cost:

1. **One-zone levels only** to start: the 8 above. Nothing changes.
2. **Zones by agreement**: the zone loaded is the one all players are in.
   A player may not step past a zone's home sectors until every other
   player is in the next zone's (or the zone switch happens in a step when
   the last player crosses). Simple and deterministic; it keeps a co-op
   group together, which suits co-op anyway.
3. Players in different zones at once: each machine would have to hold and
   run every zone a player is in. Not possible in this memory.

### The network code and its memory

- Arena's client (`D:\Repos\Arena\src\arena_core.inc`, 2521 lines with its
  menus) has the command interface code, the socket, the messages and the
  lobby. Dume already talks to the command interface to load levels
  (`uci_send`, `uci_exec` in `src/dume_zone.s`).
- What runs every step (INPUT, reading STEPS, the step buffer) must be
  resident: a few hundred bytes and a step buffer of 16 steps x 4 players.
  Finding that room is a task of its own; candidates are the `ONCE` area
  after start-up and moving more of the frame code to the overlay.
- The lobby (name, group, waiting) runs before a level and can be a
  part of the menu (`dume-menu.prg`, which has a line for it), if the Ultimate keeps the UDP
  socket open across the load. Check that first; otherwise the lobby goes
  in the overlay.

### Checksums

Once a second (every 15th step), a 16-bit sum of the players' records,
every thing's position, health and state, the movers' heights and the
random generator's state. Sent in INPUT; DESYNC from the relay is shown on
screen and ends the match.

## How to test it

- **Determinism, in VICE.** A `DUME_JOYTEST`-style build that runs a
  recorded stream of steps (2 to 4 players' bytes) instead of the relay,
  and logs the checksum every 15 steps. Run it twice with different
  detail settings and window sizes, which change the drawn frames: the
  logs must match. This needs no network and catches nearly every bug.
- **The plumbing, with one board.** The relay's `fakeplayer.py` plays the
  other slots against a relay on the LAN (the `relay` VM or `python
  relay.py`), while the C64U plays one. A fake player sends idle inputs,
  so it proves the lobby, steps and leaving, not the game.
- **Co-op for real** needs a second Ultimate (or a second player on the
  same machine sharing the stick, not worth it).
- VICE has no command interface, so the network part is tested only on
  the board.

## The order of the work

1. **Fixed steps in single player** (`dt` = 4 a step, drawing between),
   with the step's cost measured. (Done 2026-12-14: "Stage 1" below.) Playable on its own; the game should
   feel the same. The biggest change, and needed for everything after.
2. **Determinism**: the seeded generator, the audit, the replay test in
   VICE. Done when two replays with different drawing match. (Done
   2026-12-15: "Stage 2" below.)
3. **Several player records and monster targets**, still single player
   with the other slots empty; the player sprite drawn for a second
   player driven by a recorded stream. (Done 2026-12-16: "Stage 3"
   below.)
4. **The converter** keeps starts 2-4 (and 11 for later) and the
   multiplayer-only things for co-op builds. (Done 2026-12-15: "Stage
   4" below.)
5. **The network client**: room in memory, the lobby, INPUT/STEPS,
   leaving, checksums, the level chain through RESULT/END. `DUME` in the
   relay's `games.json`. (Planned 2026-12-16: "Stage 5" below.)
6. **Co-op on the one-zone levels**, tested with a fake player and then
   two machines.
7. **Zones by agreement** for the other 28 levels.
8. **Deathmatch** later: player damage, frags as KILLS and deaths as
   DEATHS in RESULT, deathmatch starts, items that come back.

Steps 1 and 2 are worth having even without the network: a fixed step
makes the game play the same at every frame rate, which is the kind of
problem (fire rate, monster steps) seen on the board this month.

## Stage 1, fixed steps: done (2026-12-14)

Branch `claude/gameplay-features-a1d6e4`. Single player, no network.

**What it does.** `play` (`src/dume.s`) waits in `steps_due` until a step
(`STEP_DT` = 4 VIC-X frames, 15 a second at the board's 60 Hz) is due,
reads the keys and the stick once (`keys`, `inp_read`) into the input byte
`inp`, runs `move` + `game_tick` + the zone check once for each step due
(`nstep`, at most `STEP_MAX` = 8; time beyond that is dropped, so under
1.9 frames a second the game slows rather than spirals), then
`detail_tick`, `hud` and the frame. `dt` is gone: every timer and speed
uses the constant `STEP_DT`, so they keep their units (VIC-X frames).
- `inp` has the bits of the table above (bit set: pressed). Use is set
  only when space is newly pressed; a weapon key gives the pick command
  (up + down, the number in bits 2-4). Both go to the first step of a
  frame only; the others get the stick and fire again. `move` turns `inp`
  into `joy` (as `$DC00` has it), which `weapon_tick` and `game_tick` read.
  `,` and `.` are now "sideways + left/right", the same as C= with the
  stick (holding `,` and pushing left steps sideways instead of also
  turning).
- A drawn frame is waited for until a step is due, so no frame is drawn
  above 15 a second (E1M1's start on the board was 13 to 14 a second).
- Weapon: a shot starts in a step; `wlate` still carries the time a
  sequence runs over a whole step (the launcher's 34 frames). The
  chaingun's bursts (`wburst`) are gone: no weapon fires more than once a
  step while `STEP_DT` is at most 8 (asserted).
- Monsters see the viewer (th_st bit 7, set by the drawing) in every step
  until the next frame: `things_tick` puts the bit back after `mon_tick`
  clears it, `seen_clear` clears all before the frame.
- `detail_tick` (once a frame) has `fdt`, the frame's VIC-X frames held
  to 8 as `dt` was.
- After `zone_go` the clock restarts (`time_now`): the load is not played.
- `DUME_SLOW` and `DUME_JOYTEST` builds run `STEP_SLOW` = 2 steps a drawn
  frame whatever the time (8 VIC-X frames, what `dt` always was at 1 MHz),
  so VICE runs compare with older ones; `joy_script` advances once a frame
  and logs `nstep` where it logged `dt`.
- `STEP_DT` and `STEP_SLOW` can be set by a build (`VICX_DEMO_DEFS=
  "STEP_DT=6"`): `STEP_MAX` = 32 / `STEP_DT`, `STEP_SLOW` = 8 / `STEP_DT`.
  `STEP_DT=6` builds link (all three).
- Room (E1M1): MAIN free 157 -> 70 (normal), 131 -> 44 (`DUME_BENCH`),
  24 -> 5 (`DUME_BENCH DUME_PROF`); four new zero-page bytes `$E5-$E8`
  (`nstep`, `vfdraw`, `fdt`, `inp`), one BSS byte back (`dt`). To fit,
  profiling builds leave out the level clock (the end screen shows 0:00)
  and the seen bit's keeping (a monster sees the viewer in the first step
  after a frame only).

**What a step costs** (m: `tools/dume_prof.py`, `--start inp_read --end
detail_tick` times the steps exactly; 1 MHz cycles unless "64 MHz", which
is VICE's emulated turbo, real time):

| Case | A frame's drawing | A step |
|---|---|---|
| E1M1 heavy view, 1 MHz | 7.31 M cycles | 56 k (0.8%) |
| E1M1 heavy view, 64 MHz | 172 ms a frame, 2 or 3 steps | about 1% of the frame |
| E1M6 fight (the test place, 8 and 25 frames in), 1 MHz | 0.62 M (a near wall) | 21.7 k |
| E1M6 start, all 201 things set chasing, 1 MHz | about 4.2 M | 615 k (15%) |
| the same, 64 MHz | about 103 ms | about 23 ms (22%) |

In ordinary play a step is under 1% of a frame, and 5 steps a frame at 3
frames a second cost nothing that shows. The cost is in awake monsters
(`th_locate`'s BSP descent for each one that moved, a third of it REU
fetches), about 0.2 ms a monster a step at 64 MHz. With a whole zone's
120 monsters awake, a view drawn in 333 ms would take
333 / (1 - 15 x 23 / 1000) = 508 ms (2 a second, 7.6 steps a frame) at 15
steps a second, 433 ms at 10 (`STEP_DT=6`), 356 ms with one step a frame
as before (but the game then ran at 40% speed). **15 a second stays**: the
worst case is artificial, and 10 a second buys 15% there and nothing in
ordinary play. If it is ever needed, the cheaper fix is in `mon_tick`
(locate a monster only when it changes cell), not fewer steps.

**Checked in VICE** (`DUME_SLOW`, E1M6 at -352, 216, angle 16384, zone 0,
450 M cycles, death time from the end screen). VICE does not give the
same result twice for one build (16 s and 20 s, same program and image),
so these are samples:

| Build | Deaths (s) | Mean |
|---|---|---|
| before (`dt` = 8 a frame) | 18, 22, 21, 23 | 21 |
| steps, `STEP_DT=8 STEP_SLOW=1` (the old granularity) | 17, 18, 21, 22 | 19.5 |
| steps, `STEP_DT=4` (as built) | 16, 19, 16, 16, 20 | 17.4 |

The step loop at the old granularity plays as before. With steps of 4
frames the monsters' timers round up less (an attack strikes 12 frames in
rather than 16, its next one comes 2 frames sooner rather than 4), which
is how the board's old build already played at 13 frames a second (`dt`
4 to 5). In emulated 64 MHz (a normal build, the command interface check
removed in a scratch copy), the heavy view ran 2 or 3 steps a frame, the
clock 8 or 12 VIC-X frames a frame, and the E1M6 fight's light view one
step a frame, waiting for it.

**Scripted input** (`DUME_JOYTEST`, `DUME_SLOW`, E1M1's start; these
builds now leave out the sounds, as benchmark builds do, to link: they
were 29 bytes over before this change). Before and after, the same:

| Script | Before | Steps |
|---|---|---|
| 14, fire held 50 frames, the pistol | 20 rounds (50 -> 30) | 20 rounds |
| 14 with `TEST_KIT`, the launcher (34 frames a rocket) | 12 rockets (100 -> 88) | 12 rockets |
| 11, a long walk (40 frames up) | ends at (748, 256) | (748, 256) |
| 14 with `TEST_KIT`, the chaingun (`weapon` poked to 3 at every `keys` by a monitor command) | 100 bullets (100 -> 0) | 50 (100 -> 50) |

The chaingun is the one difference, and the steps are right: 50 frames
of 8 VIC-X frames are 400, a shot every 8 is 50. Before, at `dt` = 8 (1
MHz, or under 7.5 frames a second on the board) a shot started every
drawn frame *and* was a burst of 1 + 8 / 8 = 2: twice the rate, 15 a
second. (Its damage was the burst's summed, so it also did twice the
damage.)

**Not verified:** anything on the board; the keyboard (headless VICE
cannot hold a key); a zone switch during play.

**Found for stage 2 (determinism):**
- Frame results read in steps: th_st bit 7 (a monster was drawn: it sees
  the viewer, wakes, may attack and shoot) and `aim_th`/`aim_S` (what a
  shot hits: the monster under the middle of the last frame). Both must
  become step results (a line-of-sight test, and an aim worked out from
  the step's position) before two machines can agree.
- `rnd` EORs `$D012` (as known).
- `detail_tick`'s automatic detail never goes low at the default `dlow` of
  10: `dt` was held to 8 (and `fdt` is now, as before). Drawing only, but
  a latent bug since 220daba.
- The step's input is read once a frame: two steps of one frame get the
  same stick. Over the relay a step's byte would come from STEPS instead.

## Stage 2, determinism: done (2026-12-15)

Same branch, after main was merged in (the menu). Single player.

**What changed.**
- **`rnd`** (`src/dume_ai.s`) is a 16-bit xorshift (7, 9, 8), no `$D012`.
  `game_init` seeds it once a level (from `$D012` and the VIC-X frame
  counter for now: START's seed over the relay; a fixed `$ACE1` in a
  `DUME_REPLAY` build). Only the game's steps call it.
- **Sight is the step's own.** A monster used to see the viewer if the
  last frame drew it (th_st bit 7, set by `spr_thing`). Now `mon_sees`:
  within 45 degrees of the view (`view_ang`: `point_angle` of thing -
  viewer, less `ang`) and nothing between (`los`: points along the line
  under 24 units apart, each a collision-grid cell that is not solid and
  whose sector is open, as `los_short` did for a quarter of the way at
  short range; 127 points at most, so about 3000 units). Asleep, a
  monster looks every fourth step (a quarter of them each step, by
  `gclk` and its number); awake, it looks when it would start an attack
  from afar and when it fires.
- **The aim is the step's own.** A shot used to hit the nearest monster
  drawn in the middle five columns of the last frame. Now `aim`, when a
  shot starts: the nearest monster alive whose distance times its angle
  off the view is under 24 x 10430 (within 24 units of the view's line)
  and that `los` reaches. The fist's 64 units are `aim_d`.
- `game_tick` calls `trig` first, so the use key's reach, the aim and a
  rocket's direction come from the step's angle (they came from the last
  frame's `cosv`/`sinv`).
- `game_init` now clears `gclk`, `dmgt` and `wlate`, which were left as
  memory had them (two machines' memory differs).
- The drawing no longer touches the game: `spr_thing` sets no seen bit
  and no aim, `spr_emit` keeps no "drawn in the middle" flag, `render`
  clears no aim, `seen_clear` is gone.
- Room: `rocket_new`, `boom` and `boss_go` moved to the overlay
  (`rocket_ovl`, `boom_ovl`, `boss_ovl` in `src/dume_level.s`, through
  `ovl_fetch` stubs); a profiling build moves `activate` there too (the
  `ACTIVATE` macro). E1M1, MAIN free: 55 (normal), 29 (`DUME_BENCH`), 173
  (`DUME_BENCH DUME_PROF`); **the overlay has 14 bytes left** (it had 206
  after the menu): test builds (`DUME_JOYTEST`, `TEST_KIT`:
  `TEST_TEXTLESS`) leave the overlay's texts out to fit.
- Fixed on the way: a `DUME_LOW` build started with one kill counted and
  the border white (`game_init` stored the detail's 1 there).

**The replay test** (`DUME_REPLAY` with `DUME_JOYTEST=15`, `DUME_SLOW`,
`TEST_KIT`, E1M6 at the fight test's place). The script is read a step at
a time (the launcher, the shotgun, the pistol, turning, walking, use,
sideways), and every 15 steps `rp_sum` logs a 16-bit checksum of the
player, the ammunition, the seed, the weapon's timers, the kills, every
thing (all the `th_` arrays), every sector's heights, the movers' states
and the lines' kinds at `$CF00` (the count at `$CEFF`). It ends at
`rp_stop` (death or 128 checksums), where a breakpoint reads the log. Runs
(VICE, `rp.py`-style through the remote monitor):

| Run | Steps a frame | Window | Detail | Checksums |
|---|---|---|---|---|
| A | 1 (`STEP_SLOW=1`) | narrow | high | 22 (dead at step 330) |
| B | 3 (`STEP_SLOW=3`) | full (`TEST_WIDE`) | low (`DUME_LOW`) | 22, the same |
| C | 2 | narrow | high | 22, the same |

The same test on the stage 1 code (sight and aim from the drawn frame,
`rnd` with the raster): A and B differ from the first checksum, and the
player dies at different steps (17 and 24 checksums).

**Cost** (1 MHz, two steps, `--start inp_read --end detail_tick`): the
E1M6 fight 153k to 219k cycles (43k in stage 1), of which about 166k are
60 sight checks by sleeping monsters at 2.8k each (the angle 0.7k, the
rest the line's cells); every thing set chasing 1.24M to 1.49M (1.23M).
In turbo that is about 1.8 ms a step, under 3% of the machine at 15 steps
a second. Looking every eighth step instead would halve it, but a monster
would take up to half a second to notice the player.

**Still to make two machines agree (for later stages):**
- The level's state at a zone switch (one zone at a time: see "Zones").
- The sight cone is the viewer's view; with several players, "seen by
  any player" (stage 3).
- Sounds and the border are local output only and read nothing back.
- Not audited by test: the keyboard's own bits (use, picks) come through
  the input byte; F-keys stay local.

**Not verified:** on the board; the replay at 64 MHz (the normal loop's
`steps_due`); other levels than E1M6.

## Stage 3, several players: done (2026-12-16)

**Room first.** The overlay grew from $D80 to $1180 (its load copy may
reach into the records' room, empty until `zone_once` has copied it to
XRAM), and `activate` (303 bytes) and `pick` with its tables (what an
item gives, about 270) moved there. The players' arrays (`pl_rec`,
`pl_on`, `pl_inp`, `pl_th`, 110 bytes) are in the cassette buffer at
$0340, free while the game runs: in the BSS, E3M7 (whose BSS is the
largest) did not link. E1M1, MAIN free: 111 (normal), 85 (`DUME_BENCH`),
414 (`DUME_BENCH DUME_PROF`); overlay 273 left; BSS ends at $CE45.

**What it does** (`NPL` = 4 players; 1 in a profiling build, which
keeps the old one-player code):
- **Records.** `PL_FIELDS` (22 bytes: x, y, angle, fractions, sector,
  health ... rockets, the weapon's timers, the border's, the suit's and
  the floor's) for each slot in `pl_rec`. Between steps the local
  player (`me`, slot 0) is in the working set (`px` ...), so the drawing
  and the HUD are as before. `pl_in`/`pl_out` copy a record in and out.
- **A step** (`pl_steps`): each player on (`pl_on`) in slot order, in
  the working set in turn (`cur`): `move` by its byte (`pl_inp`; the
  local one's is `inp`), then `pl_tick` (its view's sine and cosine,
  pick-ups, floor, weapon, lines walked over and used). Then
  `world_tick` (monsters and fireballs, the clock, the boss lines,
  movers, the message), then `pl_after`: the dead come back, the other
  players' things follow them. `game_tick` is split into `pl_tick` and
  `world_tick`.
- **Targets.** `mon_delta` is the nearest player alive (its slot `tgt`,
  its view `tang` for `mon_sees`); `md_self` is the player in the working
  set (the shooter's `aim`). Damage from monsters, fireballs and rocket
  bursts goes through `hurt`, which swaps the target's record in.
- **Death.** With one player, as before (YOU DIED). With more, a dead
  player comes back at its own start (`respawn_ovl`: `MAP_STARTn` in a
  co-op build) with the pistol, 50 bullets and 100 health, and the level
  goes on.
- **Drawing.** Another player is a thing of kind `TK_PLAYER` (31, just
  under the monsters, so no monster code touches it) in a spare slot
  (`pl_th`), drawn as a monster is, with Freedoom's `PLAY` frames (a
  co-op build's converter adds them, `FR_PLAY`).
- Messages are the local player's only (`keymsg`).
- **A test**: `DUME_P2TEST` turns slot 1 on at its start, its input from
  a script (`p2tab`: walk, turn, fire, in a loop).

**Checked in VICE** (co-op E1M1, `DUME_P2TEST`): the second player
drawn (Freedoom's player, from behind, walking off to the left), walking
from (-416, 304) to (520, -45), the monsters' target (`tgt` 1) and
hurt (100 -> 94), firing (bullets 50 -> 34); its health poked to 0: back
at (-416, 304) with 100 health, 50 bullets, the pistol, the level going
on. Single player: E1M6's fight still ends in YOU DIED (19 s).

**Determinism with two players** (`DUME_REPLAY` + `DUME_P2TEST`, co-op
E1M6): the same 88 checksums (1320 steps) with 1 step a frame, narrow
and high, and with 3, full and low. One player: 22 the same (A, B).
Found by it: the empty slots' records were left as memory had them
(now cleared in `game_init`); and the log must end at 88 checksums,
because the play's timing block (`rbase`) is at `RESULTS + 176`.

**Not done yet (for the network and later):**
- `me` is always slot 0; the network sets it from START.
- Zones: only the local player switches zones; another player in a zone
  not loaded is not drawn, and the monsters there wait ("Zones").
- A door closing on a player turns back only for the local player
  (`mv_step` looks at `vsec`); the border's colours (hurt, suit) show any
  player's.
- Players cannot hurt each other (co-op as Freedoom has it); no
  deathmatch starts kept yet.
- A player's corpse is not left; it comes back at once.

## Stage 4, the converter: done (2026-12-15)

`DUME_COOP=1` (an environment variable, read by `tools/dume_conv.py`)
makes a co-op build: things marked multiplayer only (flag 16) are kept
too, and `dume_map.inc` gets `MAP_PLAYERS` (the starts found, 1-4),
`MAP_START2_X` ... `MAP_START4_ANG`, and `MAP_DM_STARTS` (counted, not yet
kept). Without it a build is byte for byte as before (E1M1's program and
image compared). A co-op E1M1 plays in VICE as single player.

Converted with `DUME_COOP=1`, all 36 maps (zones single player -> co-op):
every map has the four co-op starts and 4 to 10 deathmatch starts. The
extra things change the zones (a zone holds at most so many things):

- **One zone in co-op: E1M8, E2M2, E2M8, E3M1, E3M2, E3M6, E3M8** (7).
  E1M1 is not one any more (1 -> 3 zones, 204 -> 229 things).
- More zones: E1M7 10 -> 33, E4M4 16 -> 33, E4M5 6 -> 11, E2M1 3 -> 5,
  E3M7 4 -> 6, E1M9 3 -> 4, E4M1 3 -> 4; fewer: E1M3 5 -> 4, E4M2 14 ->
  12, E4M3 6 -> 5; the rest the same.
- **E4M7 and E4M9 do not convert** in co-op: 120 and 72 zones, against
  48 at most.

So "co-op on the one-zone levels first" (item 6) has 7 levels, not 8, and
E1M1 is not among them unless the zone's limit on things grows.

## Stage 5, the network client: the plan (2026-12-16)

Not built. Written from the relay's guide (`D:\Repos\relay\docs\guide.md`,
protocol 4) and Arena's client (`D:\Repos\Arena\src\arena_core.inc`,
`net_init` to `uci_collect`), which already does all of this at 25 Hz.

### What differs from Arena

Arena draws every frame and runs one command-interface command a frame
(`net_poll`): INPUT on every second frame, a READ on the others. Dume draws
3 to 20 frames a second, so a poll per drawn frame is too slow: at 3 frames
a second it would send 3 INPUTs a second against 15 steps.

So the network runs **in the frame IRQ** (`irq`, 60 a second on the
board), one command per IRQ, as Arena's state machine does:

- IRQ 0 of every 4: WRITE an INPUT (15 a second); IRQs 1-3: READ a
  datagram (45 a second; the relay sends about 15 STEPS a second).
- A READ's reply is handled in the IRQ: STEPS go into the step ring, the
  rest (START, LOBBY, DESYNC, END, REFUSED, CHALLENGE, WELCOME) are copied
  to a mailbox for the main loop.
- The input byte the IRQ sends is `linp`, which the main loop sets each
  drawn frame from the stick and keys (what `inp_read` does now). A weapon
  pick is kept in `linp` until one INPUT has carried it.
- The main loop never touches the command interface while the network is
  on, except to load a zone or the next level: then it sets `net_hold`, waits
  for the IRQ's command to finish, and clears it after.

### The steps

`steps_due` (stage 1) runs the steps the clock says are due. With the
network it runs `min(due, held - played)`, and more when `held - played`
is past the input delay + 1 (the guide's catch-up), at most `STEP_MAX` a
drawn frame. The clock (`vflast`) never runs ahead of the held steps: when
the steps are late the game waits, it does not owe them.

A step's input bytes come from the ring, one per slot (`pl_inp`), not from
`inp_read`. A slot holding `$FF` (bit 7: our bytes never set it) is a player
who left: `pl_on` cleared and its thing removed, in that step.

The ring: 32 steps x 4 bytes and a tag a step (160 bytes); STEPS beyond
`played + 32` are ignored (the relay sends them again, since `next` stays).

### Start, seed, slot

START gives the seed (into `seed`, made non-zero), the players (mask into
`pl_on`, `npl_on`), the input delay, and this machine's slot: `me` = the
slot, the view follows `me` (stage 3 assumed slot 0). Each player
respawns at its own start (`respawn_ovl` already does it by slot).

### Checksums, desync

`rp_sum` (stage 2's replay checksum) every 15th step, its step and value
in every INPUT after. DESYNC prints "DESYNC AT" and the step on the
message line; the game goes on. Step 0's sum includes the level number
and the map's size, so two machines on different levels desync at once
(see "The level" below).

### The level, the lobby and the chain

Loading a level's 16 MB image takes seconds and the relay drops a player
silent for 3 seconds, so the level must be loaded **before** HELLO, not
after START:

1. The menu gets a MULTIPLAYER line (it has "MULTIPLAYER TO COME"): the
   name, the group code, the level (only the 7 one-zone co-op builds for
   stage 6), then loads the level as now, with "network on, this name and
   group" in CARRY.
2. The level program opens the socket (Arena's `net_init`: IDENTIFY, then
   OPEN_UDP, three tries), sends HELLO with the group, shows the lobby
   (names, "STARTING IN 12") on the message line until START, then plays.
   This is in the overlay: it runs once.
3. Players agree on the level by the group: everyone in group `ABCD` picks
   the same level, or step 0 desyncs ("ANOTHER LEVEL?"). Quick match (no
   group) is not offered: it would mix levels.
4. Any player using the exit ends the level for all, in a step. Each machine
   sends RESULT (score = that player's kills, other = its deaths, winner
   `$FF`) with each INPUT until END, then loads the next level as
   `zn_next` does now, with the network, name, group, cookie and socket
   handle in CARRY, and sends HELLO again.
5. RUN/STOP sends BYE and returns to the menu.

Kills and deaths per player need two 4-byte arrays (`kills` is one count
now), set where a monster dies (by the shooter, `cur`) and where a player
dies.

### Memory

Resident (run in the IRQ or each step): the state machine, INPUT, READ,
STEPS into the ring, the mailbox, `uci_issue`/`uci_ready`/`uci_collect`.
Arena's equivalent is about 450 bytes; with the ring, a 72-byte reply
buffer (STEPS is at most 69), a 16-byte command buffer and the state,
about 750 bytes in all.

Room, measured after step 1 below (E1M1): MAIN has 2776 bytes free
(normal), 2750 (`DUME_BENCH`), 3079 (`DUME_BENCH DUME_PROF`), 2824
(`DUME_SLOW`); the overlay 273. The kit's disk loader is left out
(`DATA_NO_DISK`, vicx-kit `139b4c9`): it was 2665 bytes of MAIN and 583
of BSS, more than the 1.2 KB guessed.

- All of it goes in MAIN: the resident part (about 750 bytes with its
  buffers) and the once-only part (socket open, HELLO, lobby, START,
  RESULT/END, VICX.RLY: about 600), about 1350 of the 2776. The overlay
  (273 left) stays for what it holds.
- Pages 2 and 3 ($0200-$02A6, $02B0-$033F; CARRY is $02A7-$02AF) are a
  reserve for the buffers if MAIN gets short again.

### The order of the work

1. **Room**: the kit switch for the fast loader. (Done 2026-12-16: about
   2.7 KB in MAIN, figures above.)
2. **The step ring and the clock** in a `DUME_NET` build, tested in VICE
   by a fake ring filled from the replay script (no command interface): the
   steps run from the ring, late steps make the game wait, catch-up works,
   a `$FF` slot leaves. Replay checksums must match the stage-3 logs.
   (Done 2026-12-16: "The step ring, built" below.)
3. **The IRQ state machine** (INPUT/READ, the mailbox, `net_hold`),
   ported from Arena. (Built 2026-12-16, not run: "The IRQ state machine,
   built" below.)
4. **The lobby and START** in the overlay; seed, slot, `me`. (Built
   2026-12-16 in MAIN, not run against a relay: "The lobby, built"
   below.)
5. **RESULT, END and the chain**, kills and deaths per player, CARRY.
   (Built 2026-12-16, not run against a relay: "The level's end and the
   chain, built" below.)
6. **The menu's MULTIPLAYER line**: name, group, level; VICX.RLY and the
   name file shared with Arena and X-Racer. (Built 2026-12-16, tested in
   VICE without the command interface: "The menu's MULTIPLAYER line,
   built" below.)
7. **`DUME` in the relay's `games.json`** (the operator's file: the user's
   change, the entry above with `"players": [2, 4]`). (Done by the user:
   the live relay, the VM at 192.168.1.200, version 818b2cf, has `DUME`
   with 2-4 players, rate 15, delay 2, countdown 20, 60 minutes, checked
   2026-12-20. The relay is at protocol 5 now and still serves 4.)

### The step ring, built (2026-12-16)

`DUME_NET` (`src/dume.s`, "the step ring"): 32 steps of 4 bytes and a tag
each (`ring`, `rtag`), `held` and `played` as in the relay's guide.
`ring_put` stores a step if it is not played and the ring has room, then
moves `held` over the steps held in order; `ring_take` gives the next one
to `pl_inp` (a `$FF` slot: `pl_leave`, the player off and its thing
gone); `net_due` cuts the clock's steps to the backlog, waits for the
input delay's steps before the first, and catches up past delay + 1
(`STEP_MAX` at most). A frame with no step is not drawn: the loop waits.
`inp_read`'s byte goes to `linp`, for the IRQ (step 3) to send.

`DUME_NETTEST` (with `DUME_REPLAY`, `DUME_JOYTEST=15`) is the test's
relay (`nt_feed`): a pattern of 0-6 steps a frame, each batch put in last
first and then the first again (out of order and twice), slot 0 from the
joystick script, slot 1 from `p2tab` (`DUME_P2TEST`), `$FF` from step
`NT_LEAVE` on. Counts in `nt_cnt`. E1M6, `TEST_KIT`:

| Run | Checksums | Late | Caught up | Most held | Frames waiting |
|---|---|---|---|---|---|
| one player | 22, the same as stage 3's | 74 | 62 | 6 | 32 |
| two players | 88, the same as stage 3's | 280 | 240 | 6 | 120 |
| two, slot 1 leaves at 600 | 88, the first 40 the same | 280 | 240 | 6 | 120 |

In the last, player 2's thing is gone at step 600 and the local player,
alone now, dies at step 603 and comes back at its start: a game that began
with two or more players (`coop`, set in `game_init`) respawns a dead
player to the level's end, even when the others have left (the user's
choice, 2026-12-16; before, a lone player got YOU DIED). Room: `DUME_NET` costs 324 bytes of MAIN (2452 free)
and 173 of BSS; a build without it is byte for byte the same.

Not tested: the ring with the real clock (`DUME_NETTEST` needs
`DUME_JOYTEST`, whose clock is 2 steps a frame); `DUME_NET` alone waits
for ever until the IRQ fills the ring (step 3).

### The IRQ state machine, built (2026-12-16)

Not run anywhere yet: VICE has no command interface, and the socket is
opened only in step 4, so `nmode` stays 0 and the IRQ does nothing. It is
Arena's `net_poll` / `uci_*` / `on_steps`, moved into the frame IRQ
(`net_irq`, after the buffer flip):

- One command an IRQ. `nmode` 1 (the lobby): HELLO from `hbuf` every 30
  IRQs; 2 (the match): INPUT every 4 (15 a second); 3 (the round over):
  RESULT from `fbuf` and INPUT in turn; 4: BYE, then off. A READ (80 bytes
  at most) on every other IRQ.
- STEPS (checked: 4 bytes a step, 1-16 steps, the length) go to
  `ring_put` row by row, only in the match. Anything else goes to the
  mailbox (`mbox`, `mbox_n`) if it is empty, for the main loop (step 4).
- INPUT: `held`, `linp`, `sum_step`, `sum_val`. `linp_set` keeps a weapon
  pick or a use that no INPUT has carried yet (a frame can be shorter than
  the 4 IRQs between INPUTs); the IRQ sets `lsent`.
- `net_sum`: every 15th step a checksum (`sum_state`, shared with the
  replay's `rp_sum`) of `ns_tab`: the seed, kills, things, sectors, movers,
  lines and every player's record, not the working set (`px` ... are each
  machine's own player). Its step and value are written with interrupts
  off. In the VICE ring replay the last is after step 1319, as it should.
- `net_quiet` (in `zn_next`, before the next level's load): the IRQ leaves
  the command interface alone and a command it left running is finished.
- `ring_put` and `tag_of` use their own scratch (`rg_d`, `rg_t`): the
  IRQ calls them.

Room: `DUME_NET` now takes 1163 bytes of MAIN (1615 free) and 380 of BSS
(it ends at $CD7B). The replays (one and two players, with and without the
ring, and the leave) still give the stage-3 checksums.

Not handled yet: a pick superseded at the relay by the next INPUT before
a step was made from it (Arena has the same); errors from the command
interface beyond clearing them.

### The lobby, built (2026-12-16)

`play` in a `DUME_NET` build, after `net_start`, runs `net_lobby`:

- `net_open`: no command interface, or IDENTIFY and three OPEN_UDPs fail:
  "NO COMMAND INTERFACE: PLAYING ALONE" or "NO NETWORK: PLAYING ALONE" on
  the message line, and the game is played alone.
- HELLO (protocol 4, `DUME`, the name, the group, the token, the cookie)
  goes out from the IRQ twice a second from `hbuf`. Since step 6 its
  name, group and token, and the relay, come from the menu (`NB`, below);
  a level loaded without the menu uses the build's: `DUME_RELAY`
  (host[:port], default arena.nebulasleuth.com:6465), `DUME_NAME` (default
  DUME), `DUME_GROUP` (default COOP), in `build/dume/dume_net.inc`.
- The main loop empties the mailbox (`net_mail`), in the lobby and every
  frame of the match: CHALLENGE's cookie into HELLO; WELCOME and LOBBY on
  the message line ("PLAYERS 2, STARTING IN 12"); REFUSED: its reason,
  then alone; DESYNC: "DESYNC AT ssss"; END: "THE RELAY ENDED THE MATCH",
  then alone (step 5 ends the level instead).
- Space in the lobby sends BYE and plays alone.
- START (`net_go`): the seed's low 16 bits, the players (`pl_on`,
  `npl_on`, `coop`), the input delay, `me`, the names (`pnames`); every
  player in the match respawns at its own start with the pistol (nothing
  carried from a level before: step 5), the view is `me`'s, and the IRQ
  sends INPUT and takes STEPS.
- Alone (`nmode` 0, `net_alone`): `net_due` fills the ring with this
  machine's own steps, a pick and a use in the first only, as a build
  without the network plays.

VICE (no command interface): a `DUME_NET` build says "NO COMMAND
INTERFACE: PLAYING ALONE" and plays; E1M1's scripted walk
(`DUME_JOYTEST=12`) is at the same place after 4, 15 and 40 frames as in a
build without the network. Room: `DUME_NET` MAIN free 542 (E1M1); the
lobby's code (once only) could go to the overlay if step 5 needs room.

Not tried: anything against a relay (the board).

### The first board test: the plan (2026-12-16)

Steps 3 and 4 (the IRQ, the lobby, START) against a relay on this PC, the
C64 Ultimate as slot 0 or 1 and the relay's `fakeplayer.py` as the other.
About an hour of the board. Not done yet: it needs the user's go-ahead.

**What the user decides or does first**

1. The go-ahead to use the board (the `c64u-in-use.txt` marker, as in
   `notes/dume-handoff.md`, "The board").
2. Where the test files go: a folder of their own, `/SD/dume-net/`, not
   `/SD/vicx-demos/` (the user plays from there).
3. Windows Firewall: the relay (`python relay.py`) must receive UDP on
   port 6465 from the LAN. The first run may ask; allowing it is the
   user's call. (No inbound rule for Python was found.)
4. The board's Command Interface on and its network up (the setting has
   been found off after other sessions).

**The pieces** (nothing of the user's changed)

- The relay: `python relay.py --games <scratch>/games-dume.json --db
  <scratch>/test.db --registry <scratch>/test-reg.db --log <scratch>/logs
  --countdown 8`: a copy of `games.json` with a `DUME` entry (2-4
  players, rate 15, delay 2), and its own database, so the real
  statistics and the operator's `games.json` are untouched.
- The program: E2M2 (one zone in co-op), `DUME_COOP=1`, `DUME_MAP=E2M2`,
  `VICX_DEMO_DEFS=DUME_NET`, `DUME_RELAY=192.168.1.181:6465` (this PC on
  the LAN), `DUME_GROUP=TEST`, `DUME_NAME=C64U`, `DUME_DIR=/SD/dume-net`
  (so an exit never loads the user's files). Uploaded as
  `/SD/dume-net/dume-e2m2.prg` and `.reu`, run with `reu.load` and
  `runners:run_prg`.
- The other player: `python fakeplayer.py --relay 127.0.0.1:6465 --game
  DUME --group TEST --name BOT --no-sums`, with `--stick` for a steady
  input (0x01: it walks forward) and `--leave-at` for a leave.
- Watching: the screen's message line and memory over REST (`nmode`,
  `me`, `played`, `held`, `pl_on`, `ntick`, `nst`; addresses from the
  build's `dume.lbl`), the relay's log.

**The runs, in order**

| # | What | Expected |
|---|---|---|
| 1 | The relay started without `DUME` | "THE RELAY SAID NO: 6, PLAYING ALONE", and the game plays |
| 2 | The relay with `DUME`, the board alone in the lobby | "JOINING", then "WAITING FOR PLAYERS"; the relay's log shows the CHALLENGE and the HELLO with its cookie |
| 3 | Space in the lobby | BYE in the relay's log, "PLAYING ALONE" (nothing said yet: the game plays) |
| 4 | The fake player joins | "PLAYERS 2, STARTING IN 8", then "GO!"; `nmode` 2, `held` and `played` counting at 15 a second, the board's player at its own start |
| 5 | Play: walk, shoot, open a door | it feels as alone (input 2 steps late, 133 ms); the other player stands at its start, drawn |
| 6 | `--stick 0x01` | the other player walks forward, drawn as it moves |
| 7 | `--leave-at 600` | 40 s in: the other player is gone, the game goes on; a death respawns |
| 8 | `--steps 900` on the relay | at 60 s END: "THE RELAY ENDED THE MATCH", then alone |
| 9 | The fake player with checksums (no `--no-sums`) | its sums are Arena's, so they differ: "DESYNC AT ..." on the board |
| 10 | Slow frames: the full window, high detail | no lost steps (`held - played` stays near 2), late steps wait |

**Known gaps it may show**

- A relay that stops answering mid-match leaves the game waiting for
  steps for ever (no time-out yet).
- A weapon pick replaced at the relay by the next INPUT before a step was
  made from it is lost.
- The level's end is not step 5's yet: an exit in a match just loads the
  next level (from `/SD/dume-net`, where there is none: the level again).

### The first board test: done (2026-12-16)

The C64 Ultimate against a relay on this PC (192.168.1.181, a scratch
`games.json` with `DUME`, its own database) and `fakeplayer.py`; E2M2 in
co-op from `/SD/dume-net/`. The Windows firewall let the relay's UDP in.

Two bugs, both fixed:

- **The command interface at 64 MHz.** The first run said "NO NETWORK":
  OPEN_UDP's reply was there (state `$20`) but its data and status bits
  were not up yet when `u_collect` looked, so it acknowledged and lost
  the reply (a log of each command, `NET_DBG`, showed it). `u_collect` now
  waits for one of the two bits (4096 reads at most, under a millisecond).
  Arena runs this code at 1 MHz, where the race does not show.
- **Checksum steps.** Dume took its sums after steps 14, 29, 44, ...;
  the fake player after 0, 25, 50, ... (the guide's way), so the relay
  never had two for one step. Now after 0, 15, 30, ...

| # | Run | Result |
|---|---|---|
| 1 | relay without `DUME` | "THE RELAY SAID NO: 6, PLAYING ALONE", the game plays |
| 2 | the board alone in the lobby | joined as slot 0 (protocol 4, the cookie in HELLO), "WAITING FOR PLAYERS" |
| 3 | BYE (`nmode` set to 4 over REST: space cannot be pressed from here) | the relay: "lobby_leave ... bye"; the game plays alone |
| 4 | the fake player joins | "PLAYERS 2, STARTING IN 02", "GO!"; steps played and held at 15.0 a second, `held - played` 2-4; the names, `coop`, the starts right |
| 6 | the fake player walking (and the board as slot 1, `me` = 1) | it walks from (880,-448) to (434,-130), drawn as a player (`TK_PLAYER`); the view stays the board's own |
| 7 | the fake player stopped | the relay: leave, slot 1, step 624, silent; the board: its slot off, its thing gone, the match goes on |
| 8 | the relay's `--steps 600` | "THE RELAY ENDED THE MATCH" at step 600, then alone |
| 9 | the fake player's own sums | "DESYNC AT 0000", 004B, 0096, ... (every 75 steps, where the two meet); the relay: 8 desyncs |

Not done: run 5 (playing it: needs someone at the stick) and run 10 (the
slow detail settings: needs the F-keys). The relay received 528 of the
board's INPUTs over 600 steps (88%): an IRQ whose command still runs
skips its turn; the relay uses the latest, so nothing is lost but a
pick or use may be (the gap noted above). The relay's largest
`behind_max` for the board was 5 steps.

### The level's end and the chain, built (2026-12-16)

Step 5. Built and run in VICE where VICE can (alone, and the replays);
nothing of it is run against a relay yet.

- **Kills and deaths per slot** (`pkill`, `pdeath`, in the network's
  checksum): a monster's death is the kill of `ksrc`, the player whose
  turn of the step it is (`pl_steps`), or a rocket's player (`bown`,
  set when it is fired, read when it flies): every machine gives the same
  kill to the same slot. A death counts once (not again while dead).
- **The level's end in a match** (`net_end`, its body `netend_ovl` in the
  overlay): RESULT (the step, winner `$FF`, score = kills, other =
  deaths) with every INPUT until END, 6 s at most, "LEVEL DONE: WAITING
  FOR THE OTHERS" meanwhile. Then every player's kit (pstat's 8, the keys
  0) and START's names go to `NCARRY`, and the socket is closed
  (CLOSE_SOCKET, `$09`). The end screen then waits for fire or 5 s (the
  others are loading the next level), and the next level loads as before.
- **The socket is not carried.** Each level's program opens its own and
  closes it at the level's end or on RUN/STOP; the cookie is not kept
  (a new socket is a new port: one more CHALLENGE, half a second). So the
  open question of a socket surviving a program load does not matter.
- **`NCARRY`** (`$02B0`, 65 bytes after CARRY in page 2, which nothing of
  the KERNAL's, BASIC's or the start-up's touches): `$D3` a match to the
  level's end (the next level joins, the kits by name), `$D1` a match the
  relay ended early (joins, no kits), `$D0` alone (the next is alone too;
  no lobby), anything else (the menu clears it to 0): join, no kits.
- **START with kits** (`kits_ovl`): only if every player in START has its
  name in the table, each gets its kit; else nobody does. Every machine
  of the match before has the same table, and a newcomer has none, so all
  decide alike. Not alike: a player who left (RUN/STOP, to the menu) and
  comes back under the same name: the others give it its old kit, its own
  machine none, and step 0's checksum desyncs. Names that repeat (two
  `DUME`s) get the first one's kit, the same on every machine.
- **RUN/STOP to the menu** (`net_bye`): BYE, the socket closed, `NCARRY` 0.
- END in the match (the relay stopped it, or its longest time): "THE RELAY
  ENDED THE MATCH", the rest alone; the next level joins without kits.

The relay ends any match after the game's longest time, 10 minutes unless
`games.json` says more: a Dume level can take longer, so the `DUME` entry
(step 7) needs a longer one (30-60 minutes).

Room: the overlay grew from $1180 to $12C0 (`dume.cfg`, `OVL_ROOM`, the
menu's `PRG_END`, `build.py`): its buffers (`SCR`) still end under the
node cache and its load copy under $7C00 (both asserted), and `zn_next`
must lie past the next program's end, since that is copied over the
overlay while `zn_next` runs (asserted now). `DUME_NET` MAIN free: 346
(E1M1), 338 (E3M7), 341 (E2M2 co-op); `NET_DBG` 265; the overlay 241.
Builds without `DUME_NET`: MAIN unchanged (2778 normal).

Replays (VICE, E1M6): the ring with one player, with two, two with the
leave at 600, and the plain one- and two-player replays give the stage-3
checksums, all of them.

Known gaps: a machine more than 3 s behind could get END (the results
compared) before it reaches the exit itself: it then goes on alone and
carries no kits, while the others do (a desync at the next level's step
0). A relay that stops answering still leaves the game waiting.

### The menu's MULTIPLAYER line, built (2026-12-16)

`src/dume_menu.s`:

- Four lines under NEW GAME (above the debug lines in a debug build):
  MULTIPLAYER, NAME, GROUP and LEVEL. On NAME, letters type the name
  (A-Z, 0-9 and -, 8 at most); on GROUP, the group code (A-Z and 0-9, 4
  at most, COOP to begin with). DEL deletes. Left and right change LEVEL
  among `COOP_LEVELS` (`build.py`: E2M2, E1M8, E2M8, E3M1, E3M2, E3M6,
  E3M8, the levels that are one zone in co-op). Fire, return or space
  on any of the four plays. With no name or no group, the cursor goes
  to that line instead.
- **The files, every VIC-X game's.** The first time a MULTIPLAYER line is
  chosen, the menu reads VICX.ID (16 bytes: the name, then the relay's
  token for it, as X-Racer writes it) and VICX.RLY (one line, host[:port],
  parsed as Arena and X-Racer do). It looks at the root of /SD, then
  /Usb0, then /Usb1, then the home folder. Reading moves the DOS target to
  another folder, but the levels load from the folder on show first. So
  the menu saves that folder with GET_PATH (`$12`) and goes back to it
  with CHANGE_DIR. (COPY_UI_PATH would also do it, but `trxuci.cc`
  answers it "not implemented".) On MULTIPLAYER and LEVEL the status line
  shows the relay.
- **Saving the name.** A name that differs from VICX.ID's is written as
  a guest's (no token), at the first root that takes the file, but only
  if VICX.ID held no token. A registered name's file is never written
  here: Arena or X-Racer rename a profile with its token. A different
  name typed here plays as a guest, and VICX.ID's name sends its token in
  HELLO.
- **The images.** A co-op build is named `dume-mp-eXmY.reu`
  (`dume_conv.reu_name` with `DUME_COOP=1`, E1M1's too), and so is the
  name of the next level it loads. Single-player and co-op images can
  share a folder. The menu loads them as it loads the others: from the
  folder on show, else the home folder, else `DUME_DIR`.
- **`NB`, what the level gets** (`$0200`, page 2's BASIC input buffer:
  nothing of the game's is there, and the KERNAL is banked out once a
  level runs; `$02A6` is read, and is past it):
  - `MP`;
  - HELLO's 34 bytes: the name, the group, the token, no cookie;
  - OPEN_UDP's command, its length first, as `u_do` takes it;
  - the level chosen, for the menu's next start, which also takes the
    group from HELLO.

  `net_lobby` copies HELLO from it, and `net_open` opens the socket with
  its command. A level with no `MP` there (loaded without the menu, as
  in the first board test) puts the build's own values there first
  (`nb_t`). `NB` stays for the next levels of the chain.
- Room: the menu is 20218 bytes (20010 in a release build).
  - `DUME_NET` MAIN free: 319 (E1M1), 311 (E3M7), 308 (E2M2 co-op),
    238 with `NET_DBG`. The block's check and copy cost 27-33 bytes.
  - The overlay still has 241 free.
  - Builds without `DUME_NET`: unchanged (2778 normal, 2752 `DUME_BENCH`,
    3079 `DUME_BENCH DUME_PROF`, 2826 `DUME_SLOW`).

Checked in VICE (E2M2 co-op, `DUME_NET DUME_SLOW`, the menu loaded from
the monitor, no command interface):

- The VICX.RLY parser, 12 cases: a UTF-8 mark, spaces before, the
  built-in port, 65535, 63 characters; and refused, 65536, 0, no host,
  `12x`, `e:`, empty, 64 characters.
- The VICX.ID check, 5 cases: a guest, a token, lower case, empty, a gap.
- `NB` read back: the group and the level, and a level number out of
  range is left out.
- Typing and the level line:
  - a ninth character is refused, and DEL deletes;
  - lower case is refused, and so is a fifth group character;
  - the level goes round (E2M2 to E1M8, E2M8, then back to E1M8).
- The NB written:
  - `MP`;
  - `H 4 DUME TESTER 12AB`, then zeros;
  - `1b 03 08 41 19 arena.nebulasleuth.com 00`;
  - level 1.
- The level started and left NB as it was. A level started on its own
  filled NB with the build's values.
- The release menu's layout is right.

Not tested: anything that needs the command interface. That covers:
- reading VICX.ID and VICX.RLY;
- writing VICX.ID;
- going back to the folder on show;
- loading a `dume-mp-` image;
- a match started from the menu.

Those need the board. Until co-op agrees on zones (stage 7), the chain
from a one-zone co-op level leads to a level of several zones (E2M2 to
E2M3), which needs its own `dume-mp-` image.

### The second board test: the plan (2026-12-16)

Steps 5 and 6 (the level's end, the chain, the menu) against the relay
on this PC and `fakeplayer.py`, as in the first board test. About an
hour of the board. Not done yet: it needs the user's go-ahead.

**What the user decides or does first**

1. The go-ahead to use the board (the `c64u-in-use.txt` marker).
2. VICX.ID and VICX.RLY at the root of /SD are the user's own, shared
   with Arena and X-Racer. The plan reads them, and changes them only in
   runs 9-10. Before anything, both are downloaded to the scratchpad,
   and they are put back as they were at the end, or deleted if they
   were not there. Runs 9-10 need the user's yes on their own.
3. The firewall and the Command Interface, as in the first test
   (allowed then).
4. Optional: someone at the board's keyboard and joystick for runs 5
   and 11, which can't be done over REST.

**The pieces** (nothing of the user's changed except as in 2)

- The relay: as in the first test (a scratch `games.json` with `DUME`,
  its own database, `--countdown 8`). For `DUME`, `"players": [2, 4]`,
  rate 15, delay 2.
- The images, all in `/SD/dume-net/`, none in `/SD/vicx-demos/`:
  - `dume-mp-e2m2.reu`: `DUME_COOP=1 DUME_MAP=E2M2`,
    `VICX_DEMO_DEFS=DUME_NET`, `DUME_DIR=/SD/dume-net`,
    `DUME_RELAY=192.168.1.181:6465`. The menu built with it is
    `dume-menu.prg`. Its built-in relay is this PC, so no VICX.RLY is
    needed until run 10.
  - `dume-mp-e2m3.reu`: the next level, the same build with
    `DUME_MAP=E2M3`. It has several zones in co-op, but that is enough
    for its lobby and START. The chain's next name is `dume-mp-e2m3.reu`,
    looked for in `/SD/dume-net` as `DUME_DIR` says.
  - No `DUME_NAME`/`DUME_GROUP`: the menu gives them.
- The other player: `python fakeplayer.py --relay 127.0.0.1:6465 --game
  DUME --group TEST --name BOT --no-sums --matches 2`. It is in two
  matches, E2M2's and E2M3's.
- Keys over REST: the menu reads keys with the KERNAL's GETIN, so writing
  the keyboard buffer (`$0277`, count `$C6`) types into it, as the VICE
  test did. In a level the keys are read from the CIA, so those runs use
  memory writes instead (`gstate`, `health`, `bullets`, as noted).
- Watching:
  - the message line (`HUD_MSG`, `$07C0`, the screen row 24 text);
  - over REST: the menu's `nf`, `nl`, `oname`, `reg`, `rhlen`, `olen`,
    `opath` (from `dume-menu.lbl`), `NB` at `$0200`, and the game's
    `nmode`, `NCARRY` and `NC_NAMES`/`NC_KITS` at `$02B0`, `pkill`,
    `pdeath`, `played`, `pl_on` (from `dume.lbl`);
  - the relay's log (`hello`, `result_from`, `result`, `end` with its
    reason, `lobby_leave ... bye`).

**The runs, in order**

| # | What | Expected |
|---|---|---|
| 1 | `dume-menu.prg` run from `/SD/dume-net` (`runners:run_prg`) | the menu; NEW GAME and the four MULTIPLAYER lines |
| 2 | Cursor down to MULTIPLAYER (keyboard buffer) | "READING VICX.ID AND VICX.RLY", then "RELAY 192.168.1.181" (the built-in: no VICX.RLY yet, or the user's); `olen` > 0 and `opath` the folder the menu ran from; the user's name on NAME if VICX.ID holds one (`reg` 1 if registered) |
| 3 | GROUP: DEL x4, `TEST`; LEVEL E2M2; RETURN | NB written (`MP`, the name, `TEST`, VICX.ID's token if the name is its own, the relay's command); "LOADING E2M2" from `/SD/dume-net`; no VICX.ID written (the name unchanged) |
| 4 | The fake player joins | the relay's log: HELLO with the name and group from the menu (a registered name accepted with its token); "PLAYERS 2", "GO!"; steps at 15 a second |
| 5 | Optional, by hand: kill a few monsters, die once | `pkill` and `pdeath` of slot `me` count them |
| 6 | `health` 77, `bullets` 123 written over REST, then `gstate` 1 (the exit) | "LEVEL DONE: WAITING FOR THE OTHERS"; the relay: `result_from` the board (score `pkill`, other `pdeath`, winner 255), and after 3 s with no RESULT from BOT, `result` and `end` reason 2 (agreed); `NCARRY` = `$D3`, `NC_NAMES` the two names, `NC_KITS` the board's 77/123; the end screen for 5 s; the socket closed |
| 7 | The chain | `dume-mp-e2m3.reu` loads from `/SD/dume-net`; its lobby: HELLO again (NB kept); BOT's second match; START: the board's player starts with health 77 and 123 bullets, BOT's with its own saved kit |
| 8 | The same with `--result-at 300` for BOT | BOT's RESULT differs from the board's: `result_mismatch`, END reason 3; the board ends the level as in 6, and the kits still carry (any END while waiting) |
| 9 | Only with the user's yes, VICX.ID backed up: NAME typed anew (`DUMETEST`) and played | a guest's VICX.ID: written to `/SD/VICX.ID` (name, 8 zero bytes); a registered one: not written, HELLO with no token; the relay accepts the guest. Then the backup restored |
| 10 | Only with the user's yes, VICX.RLY backed up: `/SD/VICX.RLY` = `192.168.1.181:6465`, the menu built with the live relay as its own | "RELAY 192.168.1.181" on the status line, the match as in 4. Then the backup restored (or the file deleted) |
| 11 | Optional, by hand: RUN/STOP, Y in a match | the relay: `lobby_leave ... bye` or a leave; the menu again with GROUP `TEST` and LEVEL E2M2 (read back from NB) |

**Known gaps it may show**

- The first menu start after power-on may take seconds on CHANGE_DIR
  (each change reads the folder's listing).
- If the board is more than 3 s behind, it can get END before its own
  exit (noted in step 5's section).
- The end screen waits for `$D012` to read 0 512 times, twice a frame:
  about 5 s at 50 Hz, 4.3 s at the board's 60 Hz (the frame rate's, not
  the CPU's). Not checked on the board yet.

### The second board test: runs 1-8 done (2026-12-16)

The C64 Ultimate against the relay on this PC (scratch `games.json`, its
own database and registry) and `fakeplayer.py`. Files in
`/SD/dume-net/`. Menu keys were typed over REST into the KERNAL's
keyboard buffer; the level's exit and kit were set over REST. The user's
`/SD/VICX.ID` (a registered name) and `/SD/VICX.RLY` (`192.168.1.200`)
were read, not changed: both were downloaded before and compared after.

Three menu bugs, fixed in the same commit:

- **NAME empty after the read.** VICX.ID's name was read, but the lines
  were drawn before the read: `id_load` now redraws them.
- **GET_PATH failed** (no reply, no status), so the folder was not put
  back. It was the first command after the menu's abort (`$0C`), which
  was still going. `u_idle` now aborts and waits for the interface to be
  idle, as X-Racer does. GET_PATH then gave `/SD/`, and gets one retry.
- **The menu's own commands** (the image's open, LOAD_REU, close) used
  the kit's `uci_exec`, which reads the reply and status as soon as the
  state says done. They now go through `uci_run` (`uci_get`'s), which
  waits for those bits first, as the game's `u_collect` does.

And a build pitfall, not in the code: in Git Bash, `export
DUME_DIR=/SD/dume-net` is turned into `C:/Program Files/Git/SD/dume-net`
for Python. The menu then looked for the image in a folder that does
not exist ("THAT LEVEL'S IMAGE DID NOT LOAD", status 84). Build with
`MSYS_NO_PATHCONV=1`, and check the image for `C:/Program`.

| # | Run | Result |
|---|---|---|
| 1 | the menu from `/SD/dume-net` | up, the four lines |
| 2 | down to MULTIPLAYER | VICX.ID: the name on NAME, its token kept, `reg` set; VICX.RLY: `192.168.1.200` port 6465 on the status line; the folder `/SD/` saved |
| 3 | GROUP `TEST`, RETURN (the menu's `rhlen` set to 0 over REST, so its built-in relay, this PC) | NB: `MP`, the name, `TEST`, VICX.ID's token, no cookie, `192.168.1.181:6465`, level 0; "LOADING E2M2", the image from `/SD/dume-net`; the relay: join, slot 0, the menu's name and group (a guest: the scratch registry does not know it) |
| 4 | BOT joins | START, `nmode` 2, 15 steps a second |
| 6 | health 77, bullets 123, then `gstate` 1 | "LEVEL DONE: WAITING FOR THE OTHERS"; the relay: `result_from` slot 0 (step 250, winner 255, all 0), after 3 s `result` (reported 1 of 2) and `end` reason 2; `NCARRY` `$D3`; `NC_NAMES` MIKE and BOT, `NC_KITS` MIKE 77/123 (keys 0), BOT 90/47; the end screen, then "LOADING LEVEL" |
| 7 | the chain | **fails.** E2M3 loads from `/SD/dume-net` (the chain's name and folder are right), opens a socket (6), and sends HELLO: every WRITE answers "00", but the relay never hears it, so "JOINING THE RELAY" for good. Seen twice. The same level started from the menu joins at once |
| 8 | BOT's RESULT at step 100, the board's exit at 104 | the relay: two different results, `result_mismatch`, `end` reason 3; the board ends the level as in 6 (`NCARRY` `$D3`) and loads the next |

Runs 5 (kills and deaths) and 7's START with the kits were not reached:
5 needs someone at the board, and 7 stops at the join.

**The chain's join, what is known.** Only the first level's socket is
closed (CLOSE_SOCKET at the level's end, socket 5 the second time), and
then the next level opens a socket. That level got socket 6, not the
freed 5, and its datagrams don't reach the relay. A level started from
the menu (after `runners:run_prg`, which resets the C64 and closes the
interface's sockets) gets 5 and works. Without a packet capture (no
admin rights here) it is not clear whether lwIP or the firmware keeps the
closed socket's PCB (`MEMP_NUM_UDP_PCB` is 8, shared with the
firmware's own UDP), or whether socket 6 is bad. The plan's first
design avoids it: keep the socket open across the level's load, its
handle in `NCARRY` (one more byte, `$02F1`), and close it only on
RUN/STOP. Built since (below).

One correction: "the relay never hears it" is more than the test shows.
The relay answers a version 4 HELLO without a valid cookie with
CHALLENGE and does not log that, so a HELLO it heard and challenged
looks the same in its log as one it never got. What is known is that
the level never joined: either the datagrams did not arrive, or the
CHALLENGE did not come back on the new socket.

**The chain's fix, built.** At a match's end (`NC_JOIN` or `NC_KIT`)
`nc_keep` no longer closes the socket: it stops the IRQ (`net_quiet`,
`nmode` 0), puts the handle in `NC_SOCK` (`$02F1`, after `NC_KITS`) and
HELLO's cookie into NB's HELLO. The next level's `net_lobby` sees
`NC_JOIN` or `NC_KIT`, waits for the interface to be idle (`u_abort`) and
takes the socket from `NC_SOCK` (`net_sock`: `nsock`, BYE's and CLOSE's
byte, `nopen`) instead of IDENTIFY and OPEN_UDP. Its HELLO goes out with
the cookie of the level before, so the relay takes it without a
CHALLENGE while the cookie is good (this minute or the one before);
after that a CHALLENGE comes on the same socket that took them before.
The same address comes back to the relay: it forgets the player once
the game's END repeats are over (2 s), ignores HELLO until then, and
sends no second START to a player that sent inputs. STEPS and END left
over from the match are dropped in the lobby. A game alone (`NC_ALONE`)
still closes the socket; RUN/STOP before the next level still closes it
(`nopen` stays 1 for that); `net_bye` sets `NCARRY` 0, so a menu start
never reuses a handle, and a reset clears page 2 and closes the
interface's sockets. The level's load does not reset the C64, so the
firmware keeps the socket (only `c64_reset` closes them all).

Checked in VICE (E2M2 co-op, `DUME_NET DUME_SLOW`, routines called from
the monitor): `NC_KIT` and `NC_JOIN` keep the socket and the cookie and
stop the IRQ; `NC_ALONE` without a socket keeps nothing; `net_lobby`
after `NC_KIT` takes socket 7 from `NC_SOCK` into `nsock`, CLOSE and BYE,
`nopen` 1, HELLO with the cookie, the lobby running. Room: `DUME_NET`
MAIN free 251 (E2M2 co-op, was 308); a build without the network is
unchanged (E1M1 2778).

**Run 7 again, on the board (2026-12-17): passes.** Against the relay on
this PC with BOT (`fakeplayer.py --matches 2 --wait 600`; its default
`--wait` gave up while the board loaded). The first try was spoiled: the
X-Racer session reset the board and loaded its own REU at the level's
end, by mistake, and the whole run was done again. Then:
- E2M2 from the menu (group TEST, the built-in relay): joined on socket 5
  from port 62530, after a few slower HELLOs, and START.
- The exit with health 77 and 123 bullets: "LEVEL DONE", the relay's
  `result` (1 of 2 reported) and `end` reason 2; `NCARRY` `$D3`,
  `NC_SOCK` 5, the cookie in NB; "LOADING LEVEL".
- E2M3: its lobby on socket 5 again (`nopen` 1, no OPEN_UDP), the relay's
  `join` from the same 192.168.1.141:62530, "PLAYERS 2, STARTING IN",
  `start` game 2, `nmode` 2.
- The kits: the board's slot (MIKE) started E2M3 with 77 and 123 (61 and
  119 a little later, in play; a new game starts with 100 and 50).
  BOT's record began from its own kit, but its random input soon
  changed it, so that part can't be read back exactly.
- The user saw BOT seem to run away facing them at times: its random
  stick (0-31) includes down, which walks backwards facing forward, and
  the rotation is chosen from its facing as a monster's is. Not a bug
  as far as this shows; `--stick` with a fixed byte would show it plainly.

The relay's `behind_max` was 47 steps for the board again (2 for BOT).

**`behind_max`, explained (2026-12-17): not lag.** The relay counts it
every step as the steps it has made minus the player's `next` (the
board's `held`), over the whole match, after the level's end too. At its
exit the board sends RESULT and stops taking steps (its `held` stays at
the RESULT's step + 1), while the relay keeps making steps for
`RESULT_WAIT` (3 s, 45 steps at 15 a second) waiting for BOT's RESULT,
which never comes. Every match in the logs fits:

| Match | The board's RESULT | `held` | the relay's steps | `behind_max` |
|---|---|---|---|---|
| 2026-12-16 game 1 | 250 | 251 | 299 | 48 |
| 2026-12-16 game 2 | 94 | 95 | 142 | 47 |
| 2026-12-16 game 3 (BOT's RESULT too, END at once) | 105 | 106 | 108 | 2 |
| 2026-12-17 game 1 | 282 | 284 | 331 | 47 |
| first test, no level end | - | 600 | 600 | 3, 5 |

So in play the board is 2-5 steps behind (the input delay is 2). The
first test's 46 (2026-12-16 08:47) is the same effect with a player gone
silent. The relay could stop counting a player once it has sent RESULT
(a change in the relay, not in Dume), to keep the figure meaning lag.

Also seen:
- The board was up to 48 steps behind in the relay's figures
  (`behind_max`), against 5 in the first test. Not looked into.
- `runners:run_prg` types RUN, which lands in `$0200`, so a menu started
  that way does not find the NB of the match before (GROUP shows COOP).
  On the quit path (no reset, nothing typed) it should; untested
  (run 11).
- The images on the card still hold the menu from before the fixes (at
  `MENU_X`, used only by RUN/STOP's quit).

### Testing

- VICE: steps 2 and 6 (no command interface). Steps 3-6 need the board.
- The board with one player: a relay on this PC (`python relay.py`, with
  the `DUME` entry) and `fakeplayer.py --game DUME --group TEST --no-sums`
  for slot 1; VICX.RLY on the card pointing at the PC (read by the
  menu's MULTIPLAYER line: start from `dume-menu.prg`). Proves the lobby,
  steps, a leave (`--leave-at`), a forced desync (`--corrupt-at`, with
  sums on), RESULT/END (`--result-at`) and the next level's HELLO.
- First, on the board: does the socket survive loading the next level's
  program (it is the Ultimate's, not the C64's)? If not, the next level
  opens it again; the cookie is still good for a minute or two.
- Two machines (stage 6) need a second Ultimate.

Everything on the board needs the user's go-ahead and the `c64u-in-use.txt`
lock; nothing goes to /SD/vicx-demos.

### Questions for the user

- (Answered: the vicx-kit has the switch, `DATA_NO_DISK`.)
- (Answered: a co-op player left alone respawns until the level ends.)
- Is the level picked in the menu and agreed by group code acceptable, or
  should the level come from the relay (it has no field for it: a game
  code per level, `DUM1`..., would be the only way)?
- A relay on this PC for the board tests, or the live one after `DUME` is
  added there?

## Open questions

- (Answered above: a step is cheap enough for 15 a second except with a
  whole zone awake.)
- (Answered 2026-12-17, yes: a match's level leaves its socket open for
  the next level's program, which reuses it; run 7 on the board.) Does
  the Ultimate keep a UDP socket open while a program loads another?
- Where do the resident network code and the step buffer go?
- How to show which player is which (Freedoom's players differ only in
  colour, and Dume draws sprites shaded from the palette).

## Stage 5b: quick match, player colours, names on top: the plan (2026-12-20)

What the user asked for after the board tests, and the second machine.

**The second machine: the MiSTer.** The C64X MiSTer core has the
Ultimate's command interface since `f93b25c` (2026-12-18, branch
`turbo`): `rtl/uci_bridge.sv` with `tools/uci_bridge.py` on the
MiSTer's Linux side as its firmware, DOS targets, LOAD_REU and the
network target's UDP. Dume's level exit loads E1M2 there, and X-Racer
reached the relay's lobby. So stage 6 (two machines) can be the C64
Ultimate and the MiSTer, both on the live relay or this PC's. To learn
first: how files get onto the MiSTer's card (the core's README), its
turbo (Dume needs a fast 6502), and whether `uci_bridge.py`'s UDP keeps
a socket across a program's load as the Ultimate does (the chain
needs it).

**Quick match.** The relay's QUICK MATCH is HELLO with GROUP all `$00`:
the first public lobby of the game with room (Arena's `act_quick`,
X-Racer's menu). The relay allows it only for a game in its catalog,
and `DUME` is. In the menu: a QUICK MATCH line above the group's, which
writes NB with the group zeroed and starts the level. The catch: in a
public lobby nobody has agreed on the level, and each level is its own
image loaded before the lobby. A choice for the user:
1. Quick match always starts the co-op run at its first level (E2M2
   today, `MP_LV[0]`): simple, and every quick-match player is on the
   same map. Recommended.
2. A game code per level (`DUM1`...), registered in the relay: the
   relay keeps the lobbies apart. Needs the user's registrations.
3. A level vote in the lobby: not in the relay's protocol.
GROUP shows QUICK on the menu; the group line stays for rooms.

**Player colours.** Doom's way: slot 0 green (Freedoom's own player
sprite), 1 indigo, 2 brown, 3 red, made by a translation of the green
ramp (palette entries `$70-$7F`) to `$60-$6F`, `$40-$4F` and
`$20-$2F`. Dume's sprites are stored shaded in XRAM, so the converter
makes the PLAY frames three more times, translated, in co-op builds
only, and `TK_PLAYER`'s frame block (`mon_fr`, `mon_frh`) picks the
copy by the slot of the player drawn (`pl_th`'s owner). Cost: XRAM for
three copies of the PLAY frames (to measure: E2M3's image is already
14.6 MB of 16), a few bytes of MAIN. Your own player isn't drawn, but
its colour is yours on the top row.

**Names on top, Arena's way.** Arena's `show_names`: text row 0 as four
columns of 10, each slot's name in its colour. In Dume row 0 holds the
title ("DUME  ", `PRINT_AT 0, title` at start-up) and the frame rate
(`CPU_TEXT`, column 32). In a match: the names from START (`pnames`),
each in its slot's C64 colour (green 5, light blue 14 for indigo,
brown 9, red 2: the nearest to the sprites'), drawn at START, and a
name dimmed (grey 11) once its slot leaves. The user said the title and
the frame rate can go: decided below.

**Decided by the user (2026-12-20).**
- Quick match starts at the first co-op level (option 1). The list's
  first is E2M2 only because the board tests used it (`COOP_LEVELS`,
  build.py). The 7 one-zone co-op levels in game order are E1M8, E2M2,
  E2M8, E3M1, E3M2, E3M6, E3M8; E1M8 ends episode 1, so its exit
  chains nowhere, and E2M2 is the earliest that leads on. Once zones
  are agreed (stage 7) quick match should start at E1M1.
- The title and the frame rate go from the top row everywhere, alone
  too. The F key toggles the frame rate on row 0 (off at the start);
  in a match it shares the row with the names (column 32, as
  `CPU_TEXT` now).

**Room.** MAIN has 251 bytes free in E2M2 co-op with `DUME_NET`. The
title and frame-rate code that goes pays for part of it; the names'
drawing can go in the overlay (`ovl_kits` runs at START already).

**The order.**
1. The top row: the names in colours at START, the title and frame
   rate gone. VICE (a replay with names) then the board.
2. Player colours in the converter and the sprite's frame block. VICE
   with the stage-3 recorded player, then the board.
3. Quick match in the menu, as the user decides above.
4. Stage 6 on the board and the MiSTer: a room, then quick match, then
   the chain.

### The top row, built (2026-12-20)

Step 1 of stage 5b. The title ("DUME  ", `PRINT_AT 0, title` in `setup`)
is gone, and the frame rate shows only when F is pressed (`showfps`,
0 when a program starts; `frame` calls the kit's `cpu_end` only then).
F is column 2, row 5 of the keyboard matrix: bit `$20` of `ktest`, free
until now; `detail_tick` passes it to the overlay's `detail_keys`, which
toggles `showfps`, clears the readout's 8 columns when it goes off, and
resets the kit's `fps_on` so the first readout after it comes on is over
16 frames of its own.

In a match, START draws the names (`names_ovl`, in the overlay, from
`kits_ovl`): `pnames` in four columns of 8 (`NAME_W`; 4 x 8 = 32 leaves
columns 32-39 to the frame rate), each in its slot's colour, `nm_col`:
green 5, light blue 14, orange 8, red 2 (Doom's green, indigo, brown,
red; orange instead of brown 9, which is hard to read on black). A slot
not in the match is blank. `pl_leave` turns a leaving player's 8
columns grey (11), in `DUME_NET` builds. An 8-letter name runs straight
into the next column's: the colours keep them apart.

Checked in VICE (E2M2 co-op, `DUME_NET DUME_SLOW`, the overlay called
from a breakpoint at `detail_tick`, between frames: it runs over the
piece records): the top row blank at the start; F on, "FPS nnn" at
column 32 after 32 frames; F off, blank, and it stays so; the names
MIKE, BOT, (empty), DUMETEST in green, light blue, blank and red; slot 1
leaving turns grey; the frame rate beside the names. Room: MAIN free
2794 without the network (was 2778: the title went), 249 in E2M2 co-op
with `DUME_NET` (was 251), 168 with `NET_DBG`; `DUME_BENCH` 2768,
`DUME_BENCH DUME_PROF` 3095. Not yet on the board.

### The players' colours, built (2026-12-20)

Step 2 of stage 5b. The converter (`dume_conv.py`) makes the PLAY
frames three more times in a co-op build, recoloured: `translation(k)`
moves the sprite's green ramp (`$70-$7F`, Freedoom's player's suit)
to blue (`$C0`), brown (`$40`) or red (`$20`) for slots 1-3; slot 0
keeps the green. Not Doom's indigo (`$60`) for slot 1: on screen that is
plain grey, too near the armour and a departed player's grey name. The
`Sprites` cache is keyed by the translation too, and the four blocks of
`M_FRAMES` records are in a row (asserted), so slot n's block is
`FR_PLAY + n * M_FRAMES`. In `dume_spr.s`, a `TK_PLAYER` thing finds its
slot (the playing slot whose `pl_th` is it) and adds `slot * M_FRAMES`
to its frame, in co-op builds (`MAP_PLAYERS`) with `NPL > 1`.

Cost: about 1.15 MB of XRAM at 8 shades (0.72 MB at 5). Every co-op
level keeps its shades (before -> after, XRAM): E1M8 9.17 -> 10.32 MB,
E2M2 10.78 -> 11.93, E2M8 7.44 -> 8.59, E3M1 7.31 -> 8.47, E3M2
12.08 -> 13.24, E3M6 14.45 -> 15.60, E3M8 14.11 -> 15.27, all 8 shades;
E2M3 (the chain's next) 14.62 -> 15.33, 5 shades as before. MAIN: 211
free in E2M2 co-op with `DUME_NET` (was 249); builds that are not co-op
are unchanged.

Checked in VICE (E2M2 co-op, `DUME_SLOW`): slot 1, 2 or 3 turned on with
the viewer's record moved 110 units ahead, a thing of its own; the
screenshots show the suit blue, brown and red, the armour grey as in
green. Not yet on the board.

### Quick match, built (2026-12-20)

Step 3 of stage 5b. The menu (`dume_menu.s`) has a QUICK MATCH line
(row 13) above ROOM (the old MULTIPLAYER line, row 14), whose GROUP line
is now CODE ("ALL PLAYERS TYPE THE SAME ROOM CODE"). Lines: `L_QUICK` 1,
`L_MP` 2, `L_NAME` 3, `L_GROUP` 4, `L_LEVEL` 5 (debug lines 6-8). The
debug build's "DEBUG" heading went to make the row: its three lines are
in its orange (`C_DEBUG`) now.

`quick_play` shares `mp_play` (`quick` 1): it needs only a name (else
the cursor goes to NAME), makes NB as a room's, then zeroes the group in
NB's HELLO (the relay's quick match: its first public lobby of `DUME`
with room; `DUME` is in the live relay's catalog) and loads MP_LV's
first level (E2M2). NB_LV keeps the room's level, and `nb_read` leaves
the code typed alone when NB's group is empty, so a quick match doesn't
undo the room's settings. The level needs nothing new: it sends the
HELLO NB holds.

Checked in VICE (the debug and release menus, E2M2 co-op): QUICK MATCH
with no name goes to NAME; with MIKE, NB's HELLO is `H 4 DUME MIKE`, no
group, no token, NB_LV the room's (0), and the level starts. ROOM with
MIKE, TEST and E1M8: the group TEST, NB_LV 1. The parsers' and
`nb_read`'s 20 cases, a quick match's NB among them. Menu: 20319 bytes
(debug), 20106 (release). Not yet against a relay.


## Main merged in (2026-12-20)

Main's nine commits (the five skills, the joystick's debounce, fire only on
NEW GAME or FULL KIT, MAYHEM's rising corpses, the MiSTer's start without
the command interface, the debug lines off by default) are merged into the
network branch, so one tree builds for both machines. What the merge had
to settle:

- **Page 2:** main kept the skill at `$02B0`, where this branch's NCARRY
  block is (`$02B0`-`$02F1`). SKILL moved to `$02F2` (dume_zone.s and
  dume_menu.s, with asserts).
- **The overlay:** main loads it right after ONCE (`load = ONCEMEM, run =
  OVLMEM`); this branch had it at a fixed `$6880` with room `$12C0`. Now:
  after ONCE, room `$12C0`, ending below the loader's buffers (`LD_IN`,
  `$7C00`), which the menu's `PRG_END` follows. Its buffers (SCR) end 4
  bytes under the node cache, so the room can't grow.
- **pk_add:** main's game_init rewrites it by the skill; here the pick-up
  code and its tables are in the overlay, which is fetched afresh from XRAM,
  so pk_add moved to BSS (filled from pk_add0 at each start).
- **The rise clock** went into world_tick (this branch's split of the old
  game_tick); the detail keys' mask keeps F ($F2) with main's `ora rsp`.
- **Network builds play skill 3.** A match's machines must play the same
  game, so the menu's QUICK MATCH and ROOM set SKILL 0 whatever the SKILL
  line shows, and a DUME_NET build leaves out the other skills' code and the
  rising corpses (the overlay was 121 bytes over with them). Single-player
  images keep all five skills.
- **The menu:** this branch's layout (fields at fixed columns, typed into)
  with main's SKILL line (row 13, the skill's name), debounce and fire
  rule (not on SKILL, EPISODE or MAP). Rows: NEW GAME 12, SKILL 13, QUICK
  MATCH 14, ROOM 15, NAME 16, CODE 17, LEVEL 18; debug 19-21 over the keys'
  line. Main's centring of every line is not taken (the fields need fixed
  columns); the fixed texts below are centred.

Headroom after the merge (MAIN free; overlay of `$12C0`): E1M1 2770 and
`$11AF`; DUME_NET E1M1 248; co-op E2M2 DUME_NET 199 and `$1250`; NET_DBG
118; BENCH+PROF 3095. VICE: the menu tests (release and debug: SKILL,
QUICK, ROOM, NEW GAME at MAYHEM) pass; E1M1 plays, pk_add filled.

## Board test 3: quick match, room, the chain, after the merge (2026-12-20)

The C64 Ultimate against the relay on this PC (scratch `games.json`, test
database and registry) and `fakeplayer.py` (BOT). Images from the merged
tree (7abd4fe and the menu fix below) in `/SD/dume-net`; the menu's relay
set to its built-in one (this PC) over REST, as before. The user's
`/SD/VICX.ID` and `VICX.RLY` were read, not changed (compared after).

| Run | Result |
|---|---|
| QUICK MATCH, RETURN at once | "THAT LEVEL'S IMAGE DID NOT LOAD", status "84"; again at once: loaded. Reproduced, fixed below |
| QUICK MATCH (BOT `--version 4`, no group) | the relay: MIKE and BOT joined `public`, START game 1; the top row `MIKE    BOT`, no title, no FPS; skill 0 |
| E2M2's end (gstate 1 over REST) | RESULT agreed, END reason 2, desyncs 0; NCARRY `$D3`, NC_SOCK 5; E2M3 joined `public` from the same port (62518), START game 2; the top row `BOT     MIKE` (BOT slot 0 this time) |
| ROOM, CODE `TEST`, E2M2 | joined group TEST, START game 3, "GO!" |
| QUICK MATCH, RETURN at once, twice, with the fix | both loaded and joined `public` |

- **The fix:** the menu's `load` tries twice, half a second apart. A load
  started right after `id_load`'s VICX reads (the last a CHANGE_DIR back)
  failed every open with "84", even GO_DIR's; half a second later the
  same load works.
- **The fake player needs `--version 4`** to be in Dume's quick match: the
  relay's public lobbies are by protocol version (BOT at 5 sat alone in its
  own). Every Dume speaks 4, so players are not split.
- **Not seen over REST:** the names' and the other player's colours
  (colour RAM reads as 0 through readmem) and the F key (the CIA). VICE
  showed both; they want a look at the screen.
- A 16 MB image takes about 45-60 s from the card.

## The package on the MiSTer: single player (2026-12-20)

The package (`pkg/pkg-build.sh`, 1fe2a5b: menu, 36 single-player images,
7 `dume-mp-` images) installed by the MiSTer session in
`games/C64X/vicx-demos` (checksums all match), launched from
`_VIC-X/Dume.mgl`. Its report:

- The menu draws; SKILL to MAYHEM!; at QUICK MATCH, VICX.ID's name and
  "RELAY 192.168.1.200" (GET_PATH, CHANGE_DIR /SD, both files read,
  CHANGE_DIR back: all "00").
- NEW GAME: `dume-hd.reu` is not there (folder on show, home, then
  `/SD/vicx-demos` "83,NO SUCH DIRECTORY"), twice with the retry; then
  `dume.reu` opens in the folder on show, 16 MB in about 10 s, E1M1 plays.
  (The retry costs half a second when a name is missing; harmless.)
- A level's end loads `dume-e1m2.reu` from the folder on show; run/stop's
  quit returns to the menu from the image's copy.
- Not yet: the co-op images and the network on the MiSTer.

## The first two-machine match: DESYNC, and its two causes (2026-12-20)

The C64 Ultimate and the MiSTer in one quick match on the live relay
(192.168.1.200): both joined, the top row showed both names, and then
"DESYNC AT 002D" (step 45), and on every checksum after, also with
byte-identical images. The fakeplayer runs never compared checksums
(`--no-sums`), so this was the first real comparison. Two things each
machine did from its own point of view (`me`), both in the checksum:

- **The players' things:** `pl_after` moved every other player's thing
  but not the local one's. Each machine's thing table differed in its own
  player's entry. Now every player's thing is kept on every machine, the
  local one's too; it is not drawn, being at the eye (`spr_thing`'s
  too-near test).
- **A door coming down on a player** turned back only for the local
  player (`mv_step` looked at `vsec`, a known gap from stage 3). Now
  `on_sec` looks at every player's record.

**The test** (VICE, `DUME_NETTEST` + `DUME_P2TEST`, co-op E1M6, without
`TEST_KIT` and the test start, which apply to the local player): new
switches `TEST_NS` (the replay log takes the network's checksum, `ns_tab`)
and `TEST_ME=1` (slot 1 local). The same inputs with `me` 0 and 1: the 35
checksums both runs have are the same (they end at different steps: a
replay stops when the local player dies). Scripts: scratchpad `me.sh`,
`rptool/rp3.sh`.

**Input lag** (the user, watching the match): the relay's input delay
for DUME is 2 steps (133 ms; X-Racer's is 1), the frame rate is 8 to 15,
and a match runs at the slower machine's pace (the MiSTer wrote 12.7
steps a second where the rate is 15).

### After the fix: a later desync, and what is known (2026-12-20)

With 21f9f24's images on both machines (live relay, quick match): no
desync for about 108 s, then the relay's checksum verdicts (`44 <step>
<v>`, first at step 1620) and "DESYNC AT 06F9" on the board, "2607" later
on the MiSTer. From the MiSTer's bridge log (READ bytes, in
`/media/fat/vicx-backup/uci_bridge-dume-fix1.log` on the MiSTer):

- Both players' input bytes were 00 around the desync: nobody moving. The
  MiSTer player never moved in the whole match; the user played on the
  board earlier in it.
- The verdicts alternate in runs (v 02 and 01), so the states differ, then
  agree again, then differ: a transient difference, not one that stays.
- INPUT is sent every 4th IRQ; the MiSTer's raster IRQ is 50 Hz (the core is
  PAL), so 12.5 INPUTs a second there and step numbers skipped in its
  packets: by design (the relay takes the latest byte), not the cause.

**The VICE test now passes on E2M2:** `TEST_ME` sets the slots up as
`net_go` does (every player at its start, then the local one) and runs
with slot 0 and with slot 1 local, both players moving and firing: all 88
checksums (1320 steps) the same. So nothing found in the code depends on
which player is local any more.

Ruled out by reading: the network IRQ (its own variables and the ring
only), the step's arithmetic (all in software: mul16's tables), `rnd`
(only in step code), the weapon keys (through the input byte).

**Still open, in order:**
1. A replay of a desynced match in VICE: the relay's recorded inputs
   for every slot, fed step by step (a `DUME_REPLAY` mode that reads them),
   the checksums compared with each machine's INPUT sums (the MiSTer's
   bridge log has its own; the relay's replay or log the board's). The
   machine that disagrees with VICE has the fault; then a state dump on
   it at that step.
2. Suspects by kind: the REU's DMA in step code (`cell_at` reads the
   grid through it), the MiSTer's 50 Hz IRQ against the board's 60 (any
   step code that reads a frame-paced value), the board's REST polling
   (only in tests).
3. Input lag: the relay's DUME delay 2 → 1 (the VM's games.json, the
   user's call), the joystick read in the IRQ at each INPUT (now once a
   frame, 8 a second at worst), the MiSTer on NTSC (60 Hz IRQ: 15 INPUTs
   a second).

### The desync probe, the lag, and the user's play test (2026-12-20)

**The late desync, probed.** `DUME_DUMP` (40576ab, a test build's
probe): at each checksum the step and 13 sums of the thing arrays go out
as a GET_PATH the MiSTer's bridge logs, and into RESULTS on the board.
v1 (8 parts) caught one desync at step $1D97 with the user playing: only
the things differed, and the kills/deaths changed in that window. v2 (13
arrays) ran 20 minutes, 1,146 checkpoints in common: no difference, and
the user saw no desync. Not reproduced since; the probe stays for when
it is.

**Input lag: half a second, now gone (4c03d5d).** Three parts: each
machine held the input delay (2-3 steps, 133-200 ms) back before playing
a step; the stick was read once a drawn frame (8-15 a second); and a
frame waited on the clock with steps already in. In a match the relay is
now the clock: every step held is played at once (`STEP_MAX` at most;
the drawn frame takes the jitter), the main loop reads the stick while
it waits for a step, and the IRQ reads it again as it sends INPUT (the
keys' part as the frame read it; a weapon's pick as it is). Alone, the
clock as before. The relay's delay is untouched. The user, on the board
against BOT: "lag is gone".

**The menu (9d9e868):** MULTIPLAYER on the main page opens a page of its
own (QUICK MATCH, ROOM with NAME, CODE, LEVEL, and BACK; RUN/STOP goes
back too); a match quit back to the menu comes back on that page. VICE:
34 checks (`scratchpad quick3.py` back / quick / room).

**Every message centred (70129d7):** the menu's status line (the relay's
line made whole first), the game's message line (`msg_ctr`; the level's
loading line and its bar as one), the end screen's headline and PRESS
FIRE.

**The lobby's line no longer flashes (fdfb6e6):** WELCOME, the relay's
answer to each HELLO, showed WAITING FOR PLAYERS over LOBBY's countdown
twice a second. LOBBY's line alone now; its texts are in the overlay.

**Stuck in E2M2's gutters (fdfb6e6, 2005dc1).** Dume took the floor
under the viewer's middle, so it fell into gaps narrower than itself
(sector 103 by the first stairs, 16 wide, floor 0 between steps at 32 and
48; sector 121 by the second, floor -72) and could not climb back. Now,
as in Doom, the floor is the highest under the viewer's box (16 units
each way) that is no higher than where it stands (`box_floor`), and the
16-units-ahead check (`radius_ok`) is made from that floor. VICE walks
(`DUME_JOYTEST=9`, from -522,230 and from -30,-240 south-west, then
back): in and out of both; before, stuck in each.

**Aim (0081abf):** a step turns 1600 (8.8 degrees); past about 300 units
that moves the view's line further than a monster's 48, so a monster
could sit between two views. `aim` now also takes a monster within 768 of
the view (half a turn), nearest first. The user: works.

**Monsters no longer stack.** `mon_clear` (in `mon_try`): a step that
ends within 32 units (each way) of another monster alive, and nearer to
it than now, is not taken; one away is, so a pair too close can part.
MAIN is full in a network build, so it is in HICODE, a segment loaded
after the overlay and copied at start (`zone_once`) to after the
variables ($CDB7-$CE73 in a network build; under RESULTS, or PROF in a
profiling build), with `msg_ctr`.

**Testing on the board, learned again:** the menu loads a level from the
command interface's current folder first, which is the user's
`/SD/vicx-demos`, not the folder the menu was run from; a test build for
`/SD/dume-net` needs `DUME_DIR=/SD/dume-net`. The user's play folder has
an old menu (18,429 bytes, 2026-12-20).

**The package on the MiSTer (6cf8b6a, then 248f619), by the MiSTer
session, against BOT on the live relay.** 6cf8b6a: single player (NEW
GAME's dume.reu fallback, a level change, quit), the MULTIPLAYER page, a
quick match (each INPUT back in the next or second STEPS: 67-133 ms, 12-13
INPUTs a second at 50 Hz), and the E2M2 -> E2M3 chain on one socket
(RESULT until END, the next image, HELLO again on socket 2 with its
cookie, START, co-op) all pass. Its findings, fixed in 248f619: SPACE in
the lobby left the socket open (now `net_bye`: BYE, CLOSE); RUN/STOP did
nothing there (now QUIT TO THE MENU?, `ovl_quit`); back on the
MULTIPLAYER page the name and relay line were blank until the cursor
moved (now read at once). 248f619 on the MiSTer: all three pass, the
bridge back to 0 sockets each time.

**Still open:** stage 7 (zones by agreement) before the 28 multi-zone
levels can be played in a match; deathmatch; the package in the board's
play folder `/SD/vicx-demos` (the user's call: it holds the old menu).

## Stage 7, zones by agreement: done in VICE (2026-12-23)

**Decided by the user (2026-12-23).**
- A teleporter into another zone takes **every player along** (the whole
  group lands at its destination, and the zone switches).
- A player who dies when the group is past the start's zone comes back
  **beside a player who is alive** (every level's starts are in zone 0).
- A player at a zone's edge is **stopped there**, without a message, until
  the others are across.

**The design.**
- `zn_agree` (after every step, in place of the local player's check):
  the zone changes only when every living player is out of this zone's
  home sectors and in the same zone's. The dead do not count. Until then
  the one in front can step into the next zone's sectors this zone holds,
  and no further: a cell of no sector stops a move (`try_xy`).
- `zn_fix` (the end of every zone switch): every player's `vsec` in the
  new zone's numbering. Before, only the working set's was, and the other
  players kept the old zone's sector numbers.
- `tp_all` (a teleporter into another zone): the other players get its
  destination (x, y, angle; the fractions 0), then the zone switches.
- `rs_here` (a respawn): the start if it is home in the zone loaded, else
  the place of the first other player alive; with nobody alive, the start.
- Every machine of a match reads the same records, so every machine
  switches at the same step. A co-op image played alone works as before.

**Memory** (the co-op network build had 15 bytes of MAIN, 6 of overlay):
- `zn_agree` runs under the KERNAL after the vertex cache (`$FFC0`,
  58 bytes there, segment KCODE), `tp_all` after the node cache (`$97C0`,
  64 bytes, segment GCODE). Both are copied there by `zone_once`, and
  their asserts check both ends.
- `zn_fix` and `rs_here` are in the overlay, whose room is now the piece
  records' whole room (`$1340`, was `$12C0`).
- The program file may end at `$7E00` (ONCEMEM, the menu's `PRG_END`,
  `build.py`): nothing uses LD_IN (`$7C00`) before `zone_once` has copied
  the file's parts out (`load_data` only checks the REU's signature, or
  has the Ultimate load the REU). `rx` and `zn_next`, which copy the next
  level's program over this one, are asserted past the file's end.
- The main loop's check (now a `jsr zn_agree`) gave MAIN back 11 bytes.
  Every co-op level builds with 15 to 31 bytes of MAIN free, HICODE ends
  by `$CEEE` (E3M7), and the overlay is `$132E` of `$1340`.

**The levels.** 34 of the 36 build as co-op images (`dume_conv.coop_levels`,
`build.py`'s `COOP_LEVELS`, `pkg/pkg-build.sh`): E4M7 and E4M9 do not
(120 and 72 zones with the co-op things, 48 at most). The chain in a
co-op build skips them (`next_map`: E4M6 goes to E4M8; E4M9 is a secret
level, which the chain never reaches). Quick match starts at E1M1, as the
user decided on 2026-12-20, and ROOM's LEVEL line has all 34.

**Tested in VICE.**
- E2M3 co-op (`DUME_P2TEST`, the scripted player held still, the sectors
  poked): one player out of the zone, no switch; the two out to different
  zones, none; both out to zone 1, the switch (and the local player's
  sector looked up again); the second player killed in zone 1, back at
  the first one's place with 100 health.
- E2M3 co-op, a teleporter into another zone (line 1376, zone 1 to zone
  0; the test start in front of it, the zone forced to 1 by poked
  sectors, the door it is behind opened by its ceiling): the scripted
  player walks into it, and at that step both players are at its
  destination (352, 32), the zone is 0 and both have the destination's
  sector. A death in zone 1 came back beside the other player there too.
- The E1M6 replay (one player): the same 22 checksums as before.
- Co-op E1M6 (`DUME_NETTEST`, the same inputs with slot 0 and slot 1
  local, `me.sh`): all 88 checksums the same, after the fix below.

**A desync found on the way (fixed, fa0e39b).** The co-op replay parted
at step 930, before stage 7's code too. During `world_tick` the working
set is the local player; when a monster hurt it, `hurt` changed only the
working set, and its record (which `mon_delta` reads to pick each
monster's nearest player alive) waited for `pl_after`. So on the machine
whose player died, the monsters after the killing one still saw it alive
and went for it, while on the others they went for someone else. `hurt`
now writes the record at once. This may be the desync the user saw in a
match (2026-12-20).

**Not tested yet:** a two-machine match on a level of several zones
(quick match now starts at E1M1, which is one zone; E1M2 is three), and
the chain from a one-zone level into one of several on the board.

