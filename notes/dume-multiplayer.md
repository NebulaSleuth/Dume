# Dume multiplayer over the relay: a design note

Written 2026-12-14. Nothing here is built. It says how Dume could play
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

1. **Time is the frame's `dt`.** `move` (`src/dume.s`) sets `dt` to the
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
7. **Memory is full.** `notes/dume-handoff.md`: about 120 bytes free in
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
  program of its own, like `dume-go.prg`, if the Ultimate keeps the UDP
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
   with the step's cost measured. Playable on its own; the game should
   feel the same. The biggest change, and needed for everything after.
2. **Determinism**: the seeded generator, the audit, the replay test in
   VICE. Done when two replays with different drawing match.
3. **Several player records and monster targets**, still single player
   with the other slots empty; the player sprite drawn for a second
   player driven by a recorded stream.
4. **The converter** keeps starts 2-4 (and 11 for later) and the
   multiplayer-only things for co-op builds.
5. **The network client**: room in memory, the lobby, INPUT/STEPS,
   leaving, checksums, the level chain through RESULT/END. `DUME` in the
   relay's `games.json`.
6. **Co-op on the one-zone levels**, tested with a fake player and then
   two machines.
7. **Zones by agreement** for the other 28 levels.
8. **Deathmatch** later: player damage, frags as KILLS and deaths as
   DEATHS in RESULT, deathmatch starts, items that come back.

Steps 1 and 2 are worth having even without the network: a fixed step
makes the game play the same at every frame rate, which is the kind of
problem (fire rate, monster steps) seen on the board this month.

## Open questions

- Is a step cheap enough for 15 a second at 3 frames a second?
- Does the Ultimate keep a UDP socket open while a program loads another?
- Where do the resident network code and the step buffer go?
- How to show which player is which (Freedoom's players differ only in
  colour, and Dume draws sprites shaded from the palette).
