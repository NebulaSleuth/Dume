# Dume: handoff (2026-12-12)

Dume is an original first-person engine for Doom-format maps on VIC-X v1,
playing the free Freedoom Phase 1 data. This note is for whoever picks the
work up next: where it stands, how to build, test and run it, what is
proven and what is not, and what to do next.

Other notes: `notes/dume-levels.md` (every level: zones, limits, what is
left out), `notes/dume-multiplayer.md` (a design for play over the
relay, not built), `notes/dume-issues.md` and `notes/dume-game-plan.md` (older),
`README.md` (controls, build), the header of `src/dume.s`.

## Where it is

- Its own repository, https://github.com/NebulaSleuth/Dume (`D:\Repos\Dume`,
  branch `main`), taken with its history from VIC-X branch
  `claude/dume-game-27d910` at `f98e006` (`demos/` there is `src/` here).
  It builds with the vicx-kit (https://github.com/NebulaSleuth/vicx-kit),
  the submodule at `kit/`: VIC-X's v1 headers (`kit/hw/v1`), the start-up
  and loader (`kit.inc`) and the Python build steps. Clone with
  `--recursive`. Push only when the user asks.
- The levels session's branch `claude/dume-levels-40b642` was merged in
  (fast-forward) before the move. `notes/dume-vicx-features.md`, the study
  of what VIC-X hardware could add for Dume, is in `notes/` here.
- The PNG maps in `notes/` and `notes/zones/` are committed here. Build
  output (`src/build/`) and the WAD are git-ignored.

## Rules the user set

- Freedoom is the only data Dume may target. Never use Doom's name, its
  WADs or its content.
- Do not push, open a PR, or change the cores or the user's turbo setting
  unless asked.
- Line endings: every file here is LF (the kit's files mix LF and CRLF).
  `sed -i` strips CR and Python text mode adds CR: edit bytes, and
  check `git diff | grep -c $'\r'` is 0 before committing.
- Commit trailer: `Co-Authored-By: <your model> <noreply@anthropic.com>`.
- The board (C64 Ultimate, 192.168.1.141) is shared. See "The board" below.

## Build

From the repository's top:

    DUME_MAP=E1M1 VICX_DEMO_DEFS="" python src/build.py

- `DUME_MAP` picks the level (default E1M1). The WAD is git-ignored:
  `src/freedoom/freedoom1.wad`, or set `DUME_WAD`.
- Output: `src/build/dume.prg`, `src/build/dume.reu` (16 MB), and for any level but
  E1M1 a copy `src/build/dume-eXmY.reu`; `src/build/dume-menu.prg`, the
  menu. `src/build/dume.lbl` has the labels.
- `VICX_DEMO_DEFS` switches: `DUME_SLOW` (runs at 1 MHz and without the
  command interface: for VICE), `DUME_BENCH` (the benchmark; a build of its
  own), `DUME_PROF` (profiling), `DUME_BENCHFIX`, `DUME_JOYTEST`,
  `TEST_X=` `TEST_Y=` `TEST_A=` (start position; angle is 65536 a turn),
  `TEST_Z=` (start zone), `FAR_S=n` (flat far walls from the start),
  `TEST_BOSS` (the boss lines at once: E1M8's 666 block lowers at start),
  `DUME_QUITTEST` (presses run/stop on the 20th frame and answers Y: the
  quit to the menu, in VICE).
- `DUME_DIR` (default `/SD/vicx-demos`): the folder on the Ultimate the game
  falls back to when looking for the next level's image.
- **Each level's image holds its own copy of the program** (at `PRG_X`,
  `$FE0000`), and a copy of the menu (at `MENU_X`, `$FF0000`), because the map's addresses and counts are assemble-time
  constants. A change to the game code therefore means rebuilding every
  level you want to chain through: 36 builds take about 40 minutes.
- After any engine change run all three builds and see each still links:
  `""`, `DUME_BENCH`, `DUME_BENCH DUME_PROF`.

### Memory is the constant constraint

| Area | Use | Free now |
|---|---|---|
| `$0801-$62FF` MAIN | program | see "Gameplay additions" below for the figures after each step |
| `$6300-$687F` ONCE | once-only start-up code and texts, then the node cache | about 120 bytes |
| `$7600` overlay (`OVL`, $E00 room; loaded after ONCE) | zone switch, level load, `game_init`, the end screen and the detail keys (`src/dume_level.s`), fetched from XRAM when needed | see below |
| `$C000-$CEFF` BSS | variables | 13 bytes below `PROF` (`$CE40`) in profiling builds, 200 otherwise |

- Profiling and benchmark builds leave out texts and the sounds to fit;
  profiling builds also the baron's and cacodemon's own damage, the
  baron's flinching and the boss lines (a baron there acts as an imp with
  125 health, a cacodemon with 100), the key texts, the floating, and the
  end screen's hundreds, the step limits, the weapon's owed time and the
  lost soul's vanishing. Their monster sound tables point at `mon_speed`.
- `setup` runs again at every level restart. Anything moved into `ONCE`
  must not be needed then (missing this once left stale list end markers
  and gave missing walls after a restart).
- New code that is not needed every frame belongs in the overlay
  (`src/dume_zone.s`), which has the room.

## Test in VICE

VICE has no turbo and no command interface, so use `DUME_SLOW` builds.
Run from `src/build` with `/c/msys64/ucrt64/bin` on PATH:

    D:/Repos/vice-vicx/vice/build-headless/src/x64sc.exe -default -warp \
      -sounddev dummy -autostartprgmode 1 \
      -directory D:/Repos/vice-vicx/vice/data -vicx -reu -reusize 16384 \
      -reuimage dume.reu -limitcycles 150000000 -exitscreenshot shot.png \
      -autostart dume.prg

- A frame takes 2 to 9 s of emulated time at 1 MHz: allow 150 to 400
  million cycles for a screenshot.
- Benchmark: a `DUME_BENCH` build, a monitor breakpoint at `play` that
  saves `$CF00-$CFFF`, then `python tools/dume_results.py res.bin --hz 50`.
  The heavy test view is `TEST_X=996 TEST_Y=919 TEST_A=3472` with
  `DUME_BENCHFIX` (needs about 6e9 cycles).
- Audio: `-sounddev wav -soundarg out.wav` records nothing at `-warp`; run
  in real time.
- Monitor `ignore` counts are hex.
- Another VICE, `D:\Repos\vice-vicx` branch `vicx-v2`, has the Ultimate's
  turbo (`-u64turbo 1 -u64speed 64`) and now the scaled copy's start
  fractions (merged locally, not pushed). Its `vice/build-headless` binary
  in the main checkout is from before the merge; the merged build is in
  `.claude/worktrees/vicx-v2-fraction-9d9c7c`. One v2 test (`t04_id_caps`
  check 22) expects the fraction bit clear and needs updating.
- `tools/dume_model.py` is the renderer in Python; keep it in step with
  changes to the drawing.

## The board

- Tools: `D:\Repos\TRX64-Ultimate-vicx\tools`, with `C64U_HOST=192.168.1.141`.
  `python tools/run_demo.py dume-hd` loads `/SD/vicx-demos/dume-hd.reu`,
  runs `dume-hd.prg` and prints the screen's text.
- **The menu (2026-12-15):** run `dume-menu.prg` (from `src/dume_menu.s`;
  it replaced `dume-go.prg`, which the card still has) from the Ultimate's
  menu. Its title picture (`src/art/dume-title.png`, an original logo
  made with Google's Gemini image model, Nano Banana Pro, on 2026-12-15)
  is cut to 160 x 200 in 16 colours by `tools/dume_title.py` and shown on
  VIC-X layer 0 as a 4-bit bitmap behind the text screen (VRAM 0, which
  the game clears; the game loads its own palette). Up and down (cursor
  keys or a joystick in port 2) choose a line: NEW GAME (E1M1), SKILL,
  then the debug lines episode, map and full kit, which are left out
  unless built with `DUME_MENU_DEBUG=1` (2026-12-19: release is the
  default, the user asked for them off); left and right change
  them; fire, return or space on NEW GAME or FULL KIT plays (on the
  other lines it does nothing). It loads that level's image through the command interface
  (`dume-hd.reu` for E1M1, else `dume-eXmY.reu`, from the folder on show,
  home or `DUME_DIR`) and starts its program, with the full kit (200
  health and armour, the backpack, 250 bullets, 100 shells, 100 rockets,
  every weapon) if chosen, kept through restarts. Before it starts a
  program it checks the REU holds a Dume level (the signature's "DUME", a
  program of the right size beginning with SYS 2061); otherwise it says
  so and stays. Without the command interface (VICE) it plays the level
  the REU holds. It sets the machine up again itself (VIC-X off, the SID
  quiet, the KERNAL's IOINIT, RESTOR and CINT), as the game starts it.
  Every line is centred, the chosen one between marks ("> MAYHEM! <";
  the skill line is the skill's name alone). The joystick is read once a frame and taken only after 3
  frames the same: its switches bounce, and each bounce was a move.
- **Skills (2026-12-16):** five, by Freedoom's own names (Doom's may not
  be used): 1 PLEASE DON'T KILL ME!, 2 WILL THIS HURT?, 3 BRING ON THE
  PAIN. (at first), 4 EXTREME CARNAGE., 5 MAYHEM!. The menu writes the
  skill to `SKILL` ($02B0, after `CARRY`: 0-4 for skills 3, 4, 5, 1, 2, so
  a cleared $02B0 is skill 3), where it stays from level to level and back
  to the menu. A level keeps two sets of things, medium (map flag 2) and
  easy (flag 1); the converter writes a start state for each (`LV0_X`,
  `LV0_X + LV0_STEP`) and `zn_level` copies the skill's. Skills 1-2 play
  the easy things, 3-5 the medium ones. The hard things (flag 4 alone)
  are left out: keeping them cost about 20 levels zones or shades (E1M1
  went from 1 zone to 3) and E4M7, E4M9 stopped building; the user chose
  easy and medium only. A zone's things are counted as the most of either
  set (a thing not in the skill's set is gone, kind 0, and the zone
  switch skips it). E4M9 cannot hold both sets (72 zones): the converter
  falls back to the medium things alone there (`SETS`), and its easy
  skills play them. Besides the things: skill 1 halves the damage taken
  and doubles ammunition picked up; 4 halves the wait between a
  monster's attacks; 5 does that, doubles ammunition and doubles the
  monsters' walking speed, and its monsters rise again (below). `game_init` (overlay) writes `skf`, `sk2`,
  the monster and boss counts, and `pk_add` and `mon_speed` from its own
  copies (doubled where the skill says), so only the half damage and the
  shorter wait cost MAIN (10 bytes, left out of `DUME_PROF` builds).
  Checked in VICE (E1M1 from the menu at skills 1, 3, 4, 5: `SKILL`,
  `skf`, `sk2`, the monster count and the monsters loaded, 17 easy and
  29 medium); not yet on the board. Changes against before: E1M4 7 shades
  (was 8), E4M7 37 zones (35); E2M5, E3M4 and E4M3 have fewer zones.
- **Monsters rise at skill 5 (2026-12-17).** A monster's corpse keeps
  the monster it was in `th_hp` (`mon_tick`, 4 bytes of MAIN) and the
  4.3 s rounds it has lain in `th_tm` (7 at death). `game_tick` counts
  the rounds in `rsp` as `gclk` wraps (`rsp_op`: `game_init` makes the
  `inc` a `bit` at the other skills, so they never fetch the overlay for
  it); `detail_tick` then fetches the overlay as for a key, and
  `detail_keys` looks at the corpses first: after 3 rounds (about 12 s,
  as in the original) one in four a round rises, where it fell (no record
  keeps the map's spot), asleep, with `mon_hp0`'s health, unless the
  viewer is within 64 units on both axes. A boss that rises is one more
  left in `bossn` unless the boss lines have run (255). Only the current
  zone's corpses count rounds; a lost soul leaves nothing to rise. Kills
  can go past the monster count, as in the original. Left out of
  `DUME_BENCH` and `DUME_PROF` builds (`DUME_RISE`, dume.s): with it,
  E3M7's and E4M9's benchmark builds were 5 and 8 bytes over. MAIN went
  from 31 to 19 free (normal, E1M1). The overlay no longer fits $D80 behind ONCE, so
  `dume.cfg` now loads ONCE and the overlay together in $6300-$75FF
  (`OVL` load = ONCEMEM, run = OVLMEM $7600, $E00): the overlay lands
  after ONCE wherever it ends (`__OVL_LOAD__`), and the two share the
  space: $507 + $DE3 of $1300 in a normal build, 22 bytes free. Before
  `zone_once` copies it to XRAM nothing may write $6300 up (BSS2). VICE
  (E1M1, `DUME_SLOW`, the rounds made a step long by the monitor): a
  trooper killed through its death frames rose at skill 5 as a trooper
  with 20 health; a corpse at the viewer's spot did not; at skill 3 the
  corpse stayed, `th_hp` 32. Not yet on the board.
- **Run/stop in the game** asks "QUIT TO THE MENU? Y OR N" in the status
  bar, the game waiting and quiet. Y copies the menu from `MENU_X` over the
  program (from the overlay, which the menu does not reach) and starts it;
  N or run/stop again goes on, the time waited not played. Run/stop is
  `ktest`'s $40 (column 7), and reaches `detail_keys` in the overlay like
  the other test keys. Checked in VICE (E1M2: the menu's keys, play from
  the menu, and `DUME_QUITTEST`'s quit back to it); not yet on the board.
  The command interface must be on for the game too: any level with a next
  one stops at start without it (E4M8 does not check).
  Room after it: MAIN had 41 bytes free (normal), 26 (`DUME_BENCH`), 4
  (`DUME_BENCH DUME_PROF`, which leaves run/stop out); the overlay
  $D80 - $CB2 = 206. The skills (2026-12-16) took 10 more of MAIN (not in
  `DUME_PROF` builds) and about 90 of the overlay. E3M7's `DUME_PROF`
  builds did not link before them either (RODATA 3 bytes over, the
  variables into the profile). The menu is 18,552 bytes (18,429 in a release
  build), most of it the picture; `quit_ask` takes one up to $7600 - $0801.
- Upload by FTP to `/SD/vicx-demos/` under your own file names. This
  session's are `dume-hd.prg`, `dume-hd.reu` (E1M1) and `dume-e1m2.reu` ...
  `dume-e4m9.reu`. `dume.prg` / `dume.reu` there belong to an older session.
- **Sharing protocol** (the user insists on it): before anything that
  resets the machine, loads the REU or changes a setting, create
  `D:\Repos\TRX64-Ultimate-vicx\dist\c64u-in-use.txt` exclusively
  (`set -o noclobber`), three lines: owner, since, until and what runs.
  Never overwrite it. Delete it when done and tell the other session by
  message what you left. The board changes hands by message, not by
  watching the marker. A "restart it" from the user does not replace the
  marker: check it first. Reading memory over REST and uploading your own
  files need no marker.
- The racer session ("Racer: traffic and nitro") and the arena session use
  the board too. The marker was free when this note was written.
- Useful REST calls (the `c64u` module): `GET /v1/machine:readmem`
  (decimal address, 256 bytes at most), `POST /v1/ops/machine.save_reu`
  `{"name": ...}` (saves the REU to `/SD/<name>.reu`: how the level-load
  failures were diagnosed), `PUT /v1/runners:run_prg`.
- The player's position is zero page `$29-$2E` (x, y, angle, 16 bits
  each); other variables by their address in `src/build/dume.lbl`.
- **Do not upload to the card while the user is about to reach an exit.**
  A level load that coincided with an upload of the same file did not
  happen (unconfirmed as the cause, but avoid it).
- The board's "Command Interface (UCI)" setting has been found switched
  off after other sessions used the board. Dume now says so at start.

## What works

Verified on the board by the user unless marked.

- E1M1 plays start to exit: doors, lifts, switches, monsters, fist, pistol,
  shotgun, pick-ups, status bar.
- Speed work (VICE, 1 MHz, draw time a frame, from `3660b54`): the path
  2675 -> 2306 ms, the heavy view 9345 -> 8327 ms. A 64-place vertex cache,
  hidden segs left before set-up, an axis-aligned facing test, unrolled
  helpers, three-byte row stepping.
- No dropped walls: when the piece or fill records fill up mid-frame they
  are drawn then and start again (`flush`). The heavy view draws 845 pieces
  and 432 fills where the limits were 448 and 320.
- Sound: 20 effects made on the SID's three voices, fitted by measurement
  to Freedoom's samples, through the low pass. The user: "much better".
- Zones: every Phase 1 level builds, cut into zones of 254 sectors at most
  and switched as the player moves. Tested in VICE on E1M2, E1M7, E2M9 by
  the levels session.
- Level chain: E1M1 into E1M2 played on the board (2026-12-12), after a
  first load through the command interface.
- Barons (2026-12-12): kind `TK_BARON` after the imp, frames
  `BOSS` (loaded only on levels that have barons), 1000 health kept in
  eighths (what it takes is divided by 8: 8-12 a shotgun blast), flinches
  one hit in five, claws for 10-66, throws the imp's fireball for 8-64
  (Freedoom's is green: the red one is drawn). On a level with barons
  and sectors tagged 666 the converter puts S1 "boss lines" first in
  every zone's lines; the last baron's death runs them (`boss_go`) and
  the floors go to the lowest around. On the board (user, E1M8 from
  `dume-go.prg`): the barons let out by the west square at (416,-224),
  killed, the 666 block down and the exit reached. E1M8's only monsters
  are the barons, shut in until that square; the east one at (2464,-224)
  opens empty closets.
- Cacodemon and lost soul (2026-12-12, VICE only): kinds `TK_CACO` (after
  the imp: throws the imp's fireball, bites for 10-66 like a baron, 400
  health in quarters) and `TK_LOST` (after the spectre: bites for 4-18 like
  a demon, at the demon's speed, 100 health, drawn unshaded as Freedoom has
  it, no charge). Both are drawn 32 units up, as a fireball is (they float
  in Freedoom; they still walk the floor's heights). A lost soul leaves
  nothing once its burst is over (its last frame hung in the air on the
  board). Seen in VICE: a cacodemon drawn, closing in and biting (E3M1); a
  lost soul drawn, biting, killed (E1M6); lost souls whose frames are
  numbered over 255 (E2M4). On the board (the user, 2026-12-12): cacodemons
  killed (E3M1), lost souls killed (E2M4).
- Monster steps (2026-12-12): a step is speed * dt, 16 to 48 units at a slow
  frame. Taken whole on each axis it went past the viewer's line, so the
  monster turned round every other frame: rotation 1, then 5, then 1 (the
  user saw them "going backward and firing away"). `mon_dir` now steps no
  further than the viewer is along that axis, and `mon_walk` stops 40 short
  of the viewer. A monster with nowhere to go faces the viewer: a trooper
  behind a ledge kept the sideways facing of its last step between shots.
  Built and run in VICE (E1M6). On the board (the user, 2026-12-13): "some
  are better"; the ledge trooper led to the last change.
- Monster heights at ledges (2026-12-13): a monster walks by the collision
  grid (a cell has the sector at its centre) but was drawn on its point's
  subsector floor. At a ledge's edge the grid let it half a cell past the
  edge, on top, while its point was over the floor below, so it showed
  down, then up again. It is now drawn on the higher of the two floors (as
  Freedoom keeps a monster on a ledge its body overlaps). VICE: drawn on
  flat floor as before (E1M3); not seen at a ledge, nor on the board.
- Monsters outside the map (2026-12-13): the grid took each cell's sector
  from the BSP, which names a sector for a point outside the map too, and
  only a band 16 units from a wall was solid. A long step at a slow frame
  could clear the band, so a monster walked out behind a wall; drawn from
  the subsector the BSP gave it, it showed through the wall, small and far
  (the board: a corpse on E1M1's exit switch). `dume_conv.grid` now makes a
  cell solid when no line crosses it and its centre is in no sector's
  outline. All 36 maps: no thing's cell turned solid, no open cell changed
  sector. Still open: a step can clear a thin wall's band between two
  rooms; no case seen.
- Weapon timing (2026-12-12): a shot starts only on a drawn frame, and the
  time a sequence ran over by was lost, so slow frames slowed the fire (the
  pistol's 0.4 s near 0.7 s at 3 frames a second). `wlate` keeps it, and the
  next sequence is that much shorter (one frame at least).
- Sprite frames (2026-12-12): a level holds only its own monsters' frames.
  Items', corpses' (`FR_C_*`, `mon_fc`) and the other sprites' frames come
  first and stay below 256 (a thing's frame is a byte); the monsters'
  blocks of 41 follow, numbered in 16 bits (`mon_fr`/`mon_frh`,
  `spr_fetch1`). The shade count comes from the real sprite bytes. The
  most is 337 frames (E2M4).
- Start-up checks with instructions: VIC-X features, a 16 MB REU, the data
  in the REU, a 6502 faster than 1 MHz, the command interface on.

### Gameplay additions (2026-12-13, branch `claude/gameplay-features-a1d6e4`)

- **Room.** `game_init` and `level_done` (with their texts) run once a
  level, so they moved to the overlay (`src/dume_level.s`; `ovl_init`,
  `ovl_done`, called after `ovl_get` / `ovl_fetch` = `dma_drain` +
  `ovl_get`). MAIN free went 138 -> 706 bytes (normal), 106 -> 674
  (`DUME_BENCH`), 51 -> 557 (`DUME_BENCH DUME_PROF`). (The 410 in the
  table above was out of date: other changes had used it.)
- **Chaingun and backpack** (VICE, E1M3). Weapon 3 (key `4`): bullets,
  a shot every 8 frames (7.5 a second), and because a shot starts only on
  a drawn frame each shot is a burst of 1 + dt / 8 bullets (3 at most),
  damage 8-15 each, summed (`wburst`). Freedoom's `CHGG`/`CHGF` frames,
  raised 16 rows (`wraise`: they sit low in Freedoom). The pickup
  (`MGUN`) gives 20 bullets. Phase 1 has no chaingunner (type 65 is in
  no level). The backpack (`BPAK`) sets bit 7 of `wowned`, doubles the
  ammunition maximums (250 at most for bullets: a byte) and gives a clip,
  4 shells and a rocket. `pick` was rewritten around `pgive` (one count,
  to its most) and `keymsg`'s name table (keys, weapons, backpack, suit).
  Seen in VICE: the chaingun taken, fired (ammunition down two a frame at
  dt 8), the burst falling back to the fist when the bullets ran out;
  the backpack taken (bullets 60, shells 4, rockets 1, `wowned` $83).
- **Kinds.** Items 16-21: chaingun, launcher, rocket, box of rockets,
  backpack, suit; `TK_DECOR` and `TK_CORPSE` moved to 22 and 23.
- **Weapons row and keys.** `1FIST 2PISTOL 3SHOTGUN 4CHAINGUN 5ROCKET`
  (`wpn_col`, `wpn_len`). Keys `4` (column 1 bit 3) and `5` (column 2
  bit 0) are read into `ktest` with the test keys, which moved: `+` $02,
  `-` $10, `X` $80, `4` $08, `5` $01; `wkey`/`wkey2` map them. Not
  pressed in VICE (headless VICE cannot hold a matrix key here).
- **CARRY is 9 bytes now**: magic, health, armour, bullets, shells, keys,
  weapons, weapon, rockets (`$02A7-$02AF`). The first 8 are as before;
  `dume_menu.s` writes all 9. A program from before reads the first 8.
- **Damaging floors and the radiation suit** (VICE, E1M4). The
  converter puts what a sector's floor does in bits 4-5 of `sec_light`
  (`FLOOR_DAMAGE`: special 7 -> 1, 5 -> 2, 16, 4 and 11 -> 3); the two
  readers of the light (`dume.s`, `dume_spr.s`) and `dume_model.py` mask
  it off. `floor_tick` (once a frame): every 55 frames (32 tics) the
  viewer's sector hurts 5, 10 or 20, through armour as any damage. The
  suit (`SUIT`) gives 66 of those steps (a minute); the 20 floors burn
  through it one step in twenty; the border is green while it is on.
  Special 4's flicker and 11's end of the level are not done (11 is in
  no Phase 1 level). Seen in VICE: standing in E1M4's sector 178
  (special 5) took health 100 -> 40; with the suit taken first, walking
  into it kept 100, border green. Not seen: the suit running out.
- **Rocket launcher** (VICE, E1M3). Weapon 4 (key `5`): rockets
  (`ROCK` 1, box `BROK` 5, the launcher `LAUN` 2), 0.57 s a rocket,
  `MISG`/`MISF` frames. `rocket_new` takes a spare thing (`spare_find`,
  split out of `spare_new`) at the viewer, 8 units a step along the view,
  `th_hp` = `OWN_VIEWER`. `ball_tick` now moves a ball only into an open
  cell (so a burst is drawn on the near side of the wall); the viewer's
  rocket looks for a live monster within 24 (`rk_hit`) instead of the
  viewer: 20-147 to it, then `boom`: every monster within 128 takes
  128 less the distance (`near128`: the longer axis and half the
  shorter), and so does the viewer. The burst (`OWN_BOOM`) shows `MISL`
  B-D for 11 frames. The sine and cosine were inline in `render`; they
  are `trig` now, which `rocket_new` calls: at a level's start no frame
  has been drawn yet, and a rocket fired then went off at a wrong angle.
  Seen in VICE (`TEST_KIT`): a rocket fired west along E1M3's room at
  (-738, 334) hit the trooper at (-995, 334) and killed it, the burst
  drawn on it, then the corpse; rockets that hit a wall next to the
  viewer took 7 health from it.
- **Cyberdemon and spider mastermind** (VICE, E2M8 and E3M8). The
  monster kinds are renumbered so the ranges still say what a monster
  does: trooper 32, sergeant 33, **spider 34** (shooters: below the
  imp), imp 35, cacodemon 36, baron 37, **cyberdemon 38** (throwers),
  demon 39, spectre 40, lost soul 41 (biters); every table by kind
  (`ssnd`, `dsnd`, `asnd`, `mon_speed`, `mon_fr`/`frh`/`fc`, and the new
  `mshift` and `mpain`) follows, and `MONSTER_ORDER` in the converter.
  Health in 32nds (4000 -> 125, 3000 -> 94), the shift by `mshift`
  (cacodemon 2, baron 3, bosses 5) instead of the cacodemon and baron
  tests; flinching by `mpain` (spider 40 in 256, baron 50, cyberdemon
  20). The cyberdemon fires a rocket instead of a claw or fireball (a
  ball with `th_hp` = `TK_CYBER`: drawn as `MISL` A1, bursts with
  `boom` on the viewer or a wall; it takes no splash itself). The spider
  shoots like a sergeant but always hits, 10-25. Frames: `CYBR` ABCD
  EFE G HJLNP, `SPID` ABCD GHG I KLNPS. Freedoom's spider frames are 256
  wide canvases; the converter trims empty columns of any frame 256 wide
  or more (a byte holds the width).
  **The boss's death** (`BOSSES` in `dume_conv.py`, by map): E1M8's
  barons and E4M8's spider lower the floors tagged 666 (boss lines, as
  before); E2M8's two cyberdemons and E3M8's spider end the level
  (`BOSS_EXIT`: `boss_go` sets `gstate`). `BOSS_TK` is the kind that
  counts (`bossn`). E4M6 (cyberdemon opens the 666 doors) is not done:
  Phase 1's E4M6 has no cyberdemon.
  Seen in VICE (`TEST_KIT`, from where nothing is in the way: the
  first start points chosen had a pillar between): E2M8's cyberdemons
  drawn, walking, firing rockets (health 100 -> 68), rockets hitting
  them; with their health poked to 1 (monitor `>`), two rockets killed
  them and the level ended (LEVEL COMPLETE, kills 2/2). E3M8's spider
  drawn, hit by rockets (94 -> 92 after one), hitting the viewer (100 ->
  69); with its health poked to 1, LEVEL COMPLETE. Not seen: a whole
  fight at full health, E4M8.
- **Map mechanics** (VICE, E1M7, E2M3, E1M6). The converter gives a
  sector as many movers as its specials want (another end or the other
  plane); `activate` stops (to rest) the sector's other movers of the
  same plane when one starts, so a door one line opens and another shuts
  works both ways. Bit 7 of `mv_st` (`MS_LOOP`) marks a crusher or a
  perpetual platform (`LN_LOOP` lines, kind 6): back at rest it goes
  again; a crusher (a ceiling mover, down to 8 above the floor) turns at
  the bottom at once, a platform (floor, down to the lowest around) waits
  3 s there. `LN_STOP` lines (kind 5: 54, 57, 74, 89) hold it, its loop
  bit kept, so its line starts it again. 56 raises the floor to 8 under
  the lowest ceiling; the donut (9: the ring up to the floor outside, the
  middle down to it) is converter-only; 16 is a ceiling lift to shut.
  `floor_tick` crushes the viewer (dt a frame) when its sector has less
  than 48 from floor to ceiling. Profiling builds leave the loop bit, the
  stop and loop lines, the others' stop and the crushing out.
  Seen in VICE: E1M7's 53 line walked over (from the high side): the
  platform went 216 -> 136, waited, back up, down again; E2M3's crushers
  (their movers poked to GO + loop: walled off by impassable lines, so the
  viewer cannot stand in them) went -8 -> -120 and back, again and again;
  a ceiling poked to 40 over the viewer on E1M1 took 8 health a frame;
  E1M6's 107 line walked over: the door held open shut (44 -> -24) and its
  open mover went back to rest. Not seen: a stop line (none in Phase 1),
  the donut (none), 56, 16, a crusher with the viewer in it in a real
  level.
- **Fixed steps** (2026-12-14, stage 1 of `notes/dume-multiplayer.md`,
  which has the details and figures). The game advances in steps of 4
  VIC-X frames (15 a second at 60 Hz) and draws a frame after the steps
  due (8 at most), so speeds, fire rates and monster timers no longer
  depend on the frame rate (they ran slow under 7.5 frames a second); no
  frame is drawn faster than 15 a second. `dt` is gone (`STEP_DT`); the
  input is one byte a step (`inp`, the note's table). `DUME_SLOW` and
  `DUME_JOYTEST` run 2 steps a drawn frame whatever the time. A step
  costs under 1% of a frame in ordinary play, 22% of one with all of
  E1M6's first zone awake (64 MHz, VICE). VICE: the E1M6 fight still ends
  in YOU DIED (16-20 s, against 18-23 before: the monsters' timers round
  less). Scripted (`DUME_JOYTEST`, which now leaves out the sounds to
  link): the pistol's and launcher's rounds fired and a walk's end the
  same as before. The chaingun now fires 7.5 a second at any frame rate:
  at `dt` = 8 its burst made it 15 (100 bullets in 400 VIC-X frames
  before, 50 now). Not on the board.
  MAIN free after it: 70 (normal), 44 (`DUME_BENCH`), 5 (`DUME_BENCH
  DUME_PROF`, which also leaves out the level clock).
- **Determinism** (2026-12-15, stage 2 of `notes/dume-multiplayer.md`,
  with details). `rnd` is a seeded 16-bit xorshift without the raster;
  monsters see the player by a step-side test (45 degrees of the view and
  a line of sight on the collision grid) and a shot's aim is worked out
  in the step, so nothing in the game reads the drawn frame. A
  `DUME_REPLAY` build logs a checksum every 15 steps: three runs with 1,
  2 and 3 steps a frame, narrow and full window, high and low detail give
  the same log (VICE, E1M6). `rocket_new`, `boom` and `boss_go` are in the
  overlay now, which has 14 bytes left; MAIN 55 free (normal), 29
  (`DUME_BENCH`), 173 (`DUME_BENCH DUME_PROF`). Not on the board.
- **Overlay room** (2026-12-15): $D80 -> $1180 (`dume.cfg`, `OVL_ROOM`,
  the menu's `PRG_END`, `build.py`'s length check). Loaded, the overlay
  now reaches past $7600 into the records' room, which is empty until
  `zone_once` has copied it to XRAM (the first thing `once` does); it
  must end below the kit loader's buffers at $7C00 (asserted), and its
  buffers (`SCR`, now to $90BC) below the node cache at $9240 (asserted).
  `activate` (303 bytes) moved there for every build. MAIN free: 349
  (normal), 323 (`DUME_BENCH`), 173 (`DUME_BENCH DUME_PROF`); the overlay
  has 732 left. VICE: the replay's checksums unchanged; doors opened by
  use (E1M1, scripts 2 and 7), E1M8's boss lines (`TEST_BOSS`) and a zone
  switch (E1M2, `TEST_Z=1`) work. Not on the board: the menu's copy of a
  longer program, and a program loaded to $7A00.
- **Several players** (2026-12-16, stage 3 of `notes/dume-multiplayer.md`
  with details): up to 4 player records (`pl_rec`), each moved by its
  own input byte in a step (`pl_steps`, `pl_tick`, `world_tick`);
  monsters go for the nearest player alive (`mon_delta`, `hurt`); in
  co-op a dead player comes back at its start; other players are drawn
  as things (`TK_PLAYER`, Freedoom's `PLAY` frames in a `DUME_COOP=1`
  build). `DUME_P2TEST` plays a scripted second player (VICE: drawn,
  targeted, hurt, back at its start). `pick` (what an item gives) is in
  the overlay now. MAIN free: 111 (normal), 85 (`DUME_BENCH`), 414
  (`DUME_BENCH DUME_PROF`, one player); overlay 273. Not on the board.
- **The kit's disk loader left out** (2026-12-16, stage 5's first step):
  `DATA_NO_DISK`, which Dume already set, now also leaves out the kit's
  disk path, fast loader, unpacker and loading screen (vicx-kit commit
  `139b4c9` on its branch `claude/no-disk-loader`, not pushed; Dume's
  `kit` points at it). Nothing Dume runs changes: with no REU image it
  still prints how to load one. MAIN free: 2776 (normal), 2750
  (`DUME_BENCH`), 3079 (`DUME_BENCH DUME_PROF`); BSS 583 bytes smaller.
- **The step ring** (2026-12-16, stage 5 step 2 of
  `notes/dume-multiplayer.md`): `DUME_NET` runs the steps from a ring of
  32 (`ring_put`, `ring_take`, `net_due`: waits for steps, catches up, a
  `$FF` slot leaves); `DUME_NETTEST` fills it from the replay scripts,
  late, out of order and twice. VICE: one- and two-player replays give
  the stage-3 checksums; a leave removes the player. 324 bytes of MAIN.
  Nothing sends or receives yet (the IRQ, step 3).
  A co-op game (`coop`: it began with two or more) respawns the dead to
  the level's end, even a player the others have left alone.
- **The relay in the frame IRQ** (2026-12-16, stage 5 step 3): `net_irq`
  sends HELLO, INPUT, RESULT or BYE, or reads a datagram, one command an
  IRQ; STEPS into the ring, the rest into `mbox`; `net_sum` every 15
  steps; `net_quiet` before the next level's load. Not run: nothing opens
  the socket yet (step 4), and VICE has no command interface. `DUME_NET`
  MAIN free: 1615.
- **The lobby** (2026-12-16, stage 5 step 4): `net_lobby` opens the
  socket and joins (`DUME_RELAY`, `DUME_NAME`, `DUME_GROUP` at build time
  for now), shows the lobby, and on START (`net_go`) puts every player at
  its start; without a relay the game is played alone (`net_alone`).
  VICE: alone, a `DUME_NET` build plays as a build without it. Not run
  against a relay. `DUME_NET` MAIN free: 542.
- **First board test of the relay** (2026-12-16): lobby, START, steps at
  15 a second, a leave, END and DESYNC all work against a relay on this PC
  and `fakeplayer.py` (`notes/dume-multiplayer.md`, "The first board
  test"). The command interface's reply bits lag its state at 64 MHz:
  `u_collect` waits for them. Test files are in `/SD/dume-net/` (not
  `/SD/vicx-demos/`). `NET_DBG` logs each command `u_do` runs (`ndbg`).
- **The level's end in a match** (2026-12-16, stage 5 step 5): RESULT
  (kills and deaths per slot) until END, every player's kit kept by name
  in `NCARRY` (`$02B0`) for the next START, the socket closed at the
  level's end and on RUN/STOP (BYE). The overlay grew to $12C0. VICE:
  replays unchanged. Not run against a relay. `DUME_NET` MAIN free: 346.
- **The menu's MULTIPLAYER line** (2026-12-16, stage 5 step 6): the name,
  the group and the level (the seven one-zone co-op levels); VICX.ID and
  VICX.RLY read as Arena and X-Racer read them, and a guest's name saved;
  co-op images are `dume-mp-eXmY.reu`. The menu leaves HELLO and the
  socket's command at `$0200` (`NB`) for the level. VICE: the parsers,
  typing and `NB` checked; nothing with the command interface yet.
  `DUME_NET` MAIN free: 319 (E1M1).
- **Second board test** (2026-12-16, runs 1-8): the menu, VICX.ID and
  VICX.RLY, the lobby, RESULT and END (agreed and mismatched) and the
  kits saved all work. Three menu bugs fixed (redraw, wait for idle after
  an abort, every command's reply waited for). **The chain's next level
  does not join** after the level before closed its socket: keep the
  socket open across the load (`notes/dume-multiplayer.md`). Build with
  `MSYS_NO_PATHCONV=1` in Git Bash, or `DUME_DIR` becomes a Windows path.
- **The chain's fix** (built, VICE only): a match's end keeps the socket
  open for the next level (`NC_SOCK`, `$02F1`) with HELLO's cookie in
  `NB`; the next lobby reuses both instead of IDENTIFY and OPEN_UDP. A
  game alone and RUN/STOP still close it. `DUME_NET` MAIN free 251 (E2M2
  co-op). Run 7 on the board (2026-12-17) passes: E2M3 joined on the
  same socket and started with the board's kit from E2M2.
- **keymsg** and its names moved to the overlay too (`ovl_keymsg`, a
  stub that keeps A and X): MAIN free after all five features: 289 bytes
  (normal), 263 (`DUME_BENCH`), 59 (`DUME_BENCH DUME_PROF`); the overlay
  has $D80 - $BC3 = 445 left; BSS is 5 bytes under `PROF` in profiling
  builds.
- **Overlay room** grew from $B00 to $D80 (`OVL_ROOM`, `dume.cfg`,
  `dume_menu.s`'s `PRG_END`): its buffers (`SCR`, up to $8CBC now) still end
  below the node cache ($9200), and it still loads below $7600. The F-key
  and test-key part of `detail_tick` moved there with its texts
  (`detail_keys`, `ovl_keys`): it runs on a key press only.
- **Test switches**: `TEST_KIT` starts with every weapon, 100 of each
  ammunition and the launcher in hand; `DUME_JOYTEST=14` stands 3 frames,
  then holds fire.
- **Tests in VICE**: `TEST_Z` is the zone the place is home in:
  `dume_map.json`'s `primary[sector]` of the build of that map (the
  top row of a `DUME_JOYTEST` build shows a digit when it switched).
  Memory can be read with `-moncommands` and a breakpoint whose
  `command` does `bsave "file" 0 start end ; del 1`.

### Controls added in this stretch

F1 detail (automatic, high, low); F3 window (narrow at start, or full);
F5 far walls textured (at start) or flat; `+` `-` the frame rate at which
automatic detail goes low (6 a second at start); `X` monsters in full
detail when the walls are in low (on at start). `+`, `-` and `X` are test
keys. The F7 benchmark at start is gone.

## Not verified

- Whether the loading bar showed, and whether health, armour, ammunition
  and weapons carried into E1M2. The user reported only "level loaded".
- Zone switches on the board (E1M2 is the first zoned level there).
- Yellow and red keys and their doors, teleporters, walk-over exits and
  the 100 or so line specials added in `5133e82`: they build and E1M2
  starts in VICE, but none has been exercised.
- The chain beyond E1M2.
- Whether removing bit 7 of `$D031` stopped an old corruption of `narrow`
  on the board (no symptom reported since).

## Known problems and gaps

- Left out (2026-12-13, see "Gameplay additions"): plasma gun, BFG,
  chainsaw, cells, berserk, invisibility, invulnerability, computer map,
  light amplification; E4M6's cyberdemon trigger (no cyberdemon there).
  Special 16 reopens after 4 s, not 30; special 4's flicker and 11's end
  of the level are not done. Crushers hurt the viewer but not monsters,
  and a crusher stops (saved at rest) when its zone is left.
- The collision grid gives a cell the sector at its centre, so the player
  can step into a sliver behind a pit's wall (seen on E1M7 at -760, 1808).
- E4M8's `DUME_BENCH DUME_PROF` build does not link ("the variables run
  into the profile"); E1M1's does. Map-dependent BSS, there before the
  zone fix of 2026-12-12.
- A monster outside the loaded zone waits; fireballs in flight are dropped
  at a zone switch.
- Samples through `$D418` are static on this board's SID (measured before,
  found again here). Do not go back to them.
- Level images are padded to 16 MB each (576 MB for the set); the used
  part is 7 to 15 MB.

## What to do next, in the order I would take it

1. With the user on the board: play from E1M1 into E1M2 and on. Confirm
   the bar and the carry-over, then the keys, a key door, a teleporter and
   a zone boundary. Read `uci_st` and the carry area (`$02A7`) if a load
   fails; save the REU to see what is in it.
2. (Done 2026-12-12: `notes/dume-levels.md` regenerated, with what still
   stops each level; `tools/dume_levels.py` remakes its table.)
3. (Done 2026-12-12: the lost soul and cacodemon. Play an episode 2 to 4
   level on the board with `dume-go.prg`, now `dume-menu.prg`.)
4. (Done 2026-12-13 on `claude/gameplay-features-a1d6e4`: a second mover
   per sector, crushers, perpetual platforms; also the chaingun, backpack,
   damaging floors, radiation suit, rocket launcher and both bosses. None
   is played on the board yet.)
5. Play E2M8 and E3M8 on the board to the boss's death; a crusher level
   (E2M5, E3M3, E3M6, E4M5).
6. Smaller: the collision grid's slivers;
   a message when a level is the last one.
7. If card space or load time matters: trim each image to its used length
   and load only that.
8. Hardware: `notes/dume-vicx-features.md` ranks what
   VIC-X could add. A wall primitive in the DMA engine is worth about half
   the frame time; a register-based maths unit is worth nothing in turbo,
   where one register access costs about 50 cycles of ordinary code.

## Things that cost time, so they need not again

- A level load that "fails" can still have filled the REU: in turbo the
  command wait ran out in 1.4 s (`UCI_PATIENCE`, now 255 for Dume).
- The program started over the network has neither the file browser's
  folder nor a home folder with the images: hence `DUME_DIR`.
- `ca65` cheap local labels (`@name`) end at the next plain label; a
  plain label in the middle of a routine cuts its `@` labels off.
- A bash heredoc passed through this tool turns `\\n` into a newline:
  build such strings with `chr(92)`.
- The 2D DMA with height 0 does nothing, in VICE and in the HDL, so empty
  lists are safe.
- `run_demo.py --help` is not a help flag: it runs a demo named `--help`.
