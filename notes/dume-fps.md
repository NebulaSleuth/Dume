# Dume: where a frame goes, and how to get more of them (2026-12-13)

An investigation on branch `claude/fps-investigation-ffed7c`. Every number
is marked **(m)** measured here, **(m, earlier)** measured by an earlier
session and quoted, or **(e)** estimated from the measured profile.

## Short answer

- A frame is the 6502 working out walls. In five played views 93% to 97%
  of a frame is the BSP walk, the segs and their columns (m). Things and
  the weapon are 3% to 6%, the game's own work (keys, movers, monsters)
  under 1%, the lists and the flip under 1%.
- No one routine is the cost. The frame is many segs, each a few columns
  wide: the heavy view sets up 206 segs to fill 128 columns, and walks
  1,884 columns for them (m).
- The board already runs at 64 MHz: Turbo Control is "U64 Turbo
  Registers" with CPU speed 64, and has been for every test (the user,
  2026-12-13). So idea 1 is not a gain to come; the 3 to 8 frames a
  second are at 64 MHz. This note was first written taking the board to
  be at Manual 48 MHz, as `notes/dume-issues.md` has it for 2026-12-06.
- What gives the most for the least: not working out texture maths for
  columns that draw no wall (10%, m, done here), the seg set-up trims
  (4%, m, done here), and low detail with flat far walls sooner (21% to
  23%, m, costs picture). In VICE's emulated 64 MHz turbo (m) the heavy
  view goes from 189.1 ms to 169.7 ms with the code changes and to
  133.8 ms with low detail and flat far walls as well: 5.3, 5.9 and 7.5
  frames a second. E1M1's start: 84.6, 75.9 and 58.0 ms.
- On the board (m, 2026-12-13, `$D031` = `$0F`) the two code changes take
  the benchmark's camera path from 52.2 to 46.8 ms a frame (10.3% less)
  and the heavy view from 201.5 to 176.4 ms (12.5% less), both in the
  full window; E1M1's start as played goes from 80.2 ms to 71 to 76 ms,
  12.5 to 13 or 14 frames a second. See "On the board" below.
- Done on this branch, with the same draw records in every view checked:
  ideas 2 and 5. A frame at 1 MHz is 13% to 18% shorter (m): the heavy
  view 8,500,276 to 7,241,961 cycles, the camera path 2393 to 2075 ms.
- Below 7.5 frames a second the game also runs in slow motion: `move`
  holds `dt` to 8 VIC-X frames. Idea 6 below removes that and the long
  steps without a faster frame.

## Ranked list

Gain is the share of the frame's time removed in the heavy view (E1M1 at
996, 919, angle 3472), unless said. Ideas 2 to 5 multiply.

| # | Idea | Gain | Cost | Risk |
|---|---|---|---|---|
| 1 | **Turbo at 64 MHz** instead of 48 (Turbo Control "U64 Turbo Registers": Dume then writes `$D031` = `$0F` itself). **Already so on the board** (the user, 2026-12-13): nothing to gain | 19% to 20% less time, 1.24 times the rate (m, VICE's emulation: 233.8 to 189.1 ms heavy, 105.3 to 84.6 ms E1M1's start). On the board the camera path ran 56 times faster than 1 MHz at `$0F` and 40 times at Manual 48 MHz (m, earlier, different builds and days): 1.39 times | A menu setting. It is the user's setting: not changed here | None in the code. Not measured on the board with today's build |
| 2 | **Texture maths only for columns that draw a piece** | 10.8% heavy, 10.2% E1M1's start, 10.3% the camera path (m, 1 MHz); 7.8% in emulated turbo (m) | Done: commit `76891f3`, 30 lines moved in `src/dume.s` | Low: the draw records of the heavy view are byte for byte the same (m) |
| 3 | **Low detail and flat far walls sooner** (they exist: F1, F5, and `+` `-` for the rate at which detail drops) | Low detail 18.8%, flat far walls 9.3%, both 23.4% (m, 1 MHz); low detail 21.8% in emulated turbo (m) | A default: `dlow` (now 6 frames a second) and `FAR_START` | Picture: walls two columns wide, far walls one colour |
| 4 | **No badline stalls** | 4.4% (m, emulated turbo at 48 MHz: 233.8 to 223.5 ms; 3.6% at 64). At 1 MHz 6.3% of a frame's cycles are badline stalls (m) | Small: set bit 7 of `$D031` again and give every one-byte REU fetch a spare byte after its target (the board wrote two bytes, see `turbo_on`). Or: no VIC-II screen, the status bar drawn by VIC-X (medium) | Medium: the REU fault was seen on the board only; needs a board test. On the board `$8F` is 4.5% to 4.8% under `$0F` in the benchmark (m) |
| 5 | **Seg set-up trims** (four small changes, below) | 4.4% heavy, 4.3% E1M1's start, 3.4% the camera path (m, 1 MHz); 3.5% in emulated turbo (m). The estimate was 6% to 9% | Done: commit `799ec69`, 59 bytes of MAIN | Low: the draw records are the same in four views (m) |
| 6 | **Game time in fixed steps**: run `move` and `game_tick` several times a drawn frame, each with `dt` of 4 or less | No frame rate. Removes the slow motion under 7.5 frames a second, the long monster steps and the fire rate tied to drawn frames. Each extra step costs 0.5% of a frame in ordinary play (m: the game's work is 27,000 to 35,000 cycles of 4.9 M) | Small to medium, in `play` and `dume_ai.s` (the main session's files) | Low. With every monster of a zone awake a step is 13% of a frame (m): hold the steps to 2 then |
| 7 | **Keep the walls when the viewer has not moved** (standing and firing): run last frame's wall lists again and draw only the things | A still frame would be things, weapon and lists: 4% to 8% of a frame (m), so about 10 times shorter (e) | Large: the clip rows at each subsector with things must be kept (480 bytes each, to XRAM by the REU), and every mover, door and zone change must cancel it | High: stale pictures. Helps only while standing |
| 8 | **Texture step and u interpolated across a seg** instead of a log and exp pair twice a column | 3% to 4% (e): `col_tex` is 6.6% after idea 2 (m); only segs over two columns gain | Medium: `column`, `piece`, the model | Medium: textures swim on long near walls unless spans are held to 8 columns |
| 9 | **Less REU traffic** | In emulated turbo the seg and node fetches stop the CPU for 19.8 ms of 215.6 (9.2%, m) and their 4,700 register writes cost about 2% (e). Autoload (4 writes a fetch for 9) saves about 1% (e) | Small for autoload. First measure the REU's byte rate in turbo on the board: it decides whether more is worth doing | Low |
| 10 | **A monster finds its subsector again only when it must** | 0.25 ms a frame for each awake monster that walks (m, emulated turbo: 120 awake cost 30 ms of 169). Under 1% in ordinary play | Medium, `th_locate` in `dume_ai.s` | Medium: a monster in the wrong subsector is drawn in the wrong order |
| 11 | **Hardware** (the cores, not touched here): the wall primitive or the column table generator of `notes/dume-vicx-features.md` | About 50% and 35% (e, that study; its software list is now mostly done) | Large, in the HDL and VICE | High: fit and timing |

Not worth work now: the sprite draw (`spr_cols`, `spr_emit`: 0.9% to 2.0%
of a frame, m, and held to 255 records), the weapon (0.0%), the game
logic in ordinary play (0.3% to 0.5%), the scatter and list start (0.5%
at 1 MHz; 1.5 ms on the board, m, earlier), `poll_dma` in the walk (0.3 ms
a frame in emulated turbo, m).

## How it was measured

- `tools/dume_prof.py` (new). It starts the headless VICE
  (`D:\Repos\vice-vicx\vice\build-headless`, branch `vicx-v2`) with its
  remote monitor, stops at `keys` in the play loop, runs to the next
  `keys`, and reads the CPU history between: every instruction with its
  cycle stamp. It follows JSR, RTS and the frame IRQ and totals cycles by
  routine, by stage, by label inside a routine, and by where each seg
  returns. Nothing is added to the program. About 2% of a frame lands
  under "(other)" where a routine leaves by a JMP.
- Builds: `DUME_SLOW`, the game as played (narrow 128-column window, high
  detail, textured far walls), not the benchmark. One frame is one turn of
  the play loop: `keys`, `move`, `game_tick`, `frame`.
- Views: E1M1's start; the heavy view (`TEST_X=996 TEST_Y=919
  TEST_A=3472`); the starts of E1M6, E2M4 and E3M1; E1M6 60 frames in,
  with monsters walking up.
- Turbo: the same builds with `--turbo 48` or `64` (VICE's emulation of
  the Ultimate's turbo, Manual mode). The stamps are then microseconds.
  VICE's turbo makes the scatter far slower than the board does (16.6 ms
  for the heavy view against 1.5 ms measured on the board earlier), so
  its frame times are 15 to 20 ms long. Ratios between runs are better
  than the absolute times.
- Switches were set with `--poke` (for example `detail=02,farflat=01`),
  monsters woken by writing `th_st`.
- The board was used once, at the end, for the builds before and after
  the code changes: see "On the board". Its turbo setting cannot be read
  over REST; it is as the user gave it.

## Where a frame goes

Cycles at 1 MHz, before idea 2 (m):

| View | Cycles | Nodes | Subsectors | Segs fetched | Segs set up | Columns walked |
|---|---|---|---|---|---|---|
| E1M1 start | 3,955,412 | 118 | 89 | 288 | 105 | 899 |
| Heavy view | 8,499,567 | 241 | 205 | 512 | 206 | 1,884 |
| E1M6 start | 4,823,381 | 160 | 109 | 331 | 104 | 1,091 |
| E2M4 start | 5,290,338 | 123 | 89 | 367 | 125 | 1,476 |
| E3M1 start | 3,167,625 | 160 | 113 | 259 | 66 | 424 |

Share by stage (m). The maths routines are counted where they are called.

| Stage | E1M1 start | Heavy | E1M6 | E2M4 | E3M1 |
|---|---|---|---|---|---|
| Columns (`column`, `piece`, `fill`, the rows) | 38.9 | 36.8 | 41.3 | 44.7 | 22.3 |
| Seg: facing test, vertices, clip, projection | 26.6 | 25.5 | 25.6 | 24.8 | 33.4 |
| Seg: set-up before the columns | 17.2 | 18.6 | 13.7 | 15.7 | 15.3 |
| BSP walk | 10.4 | 12.0 | 10.5 | 7.9 | 20.5 |
| Things (transform, columns) | 4.1 | 4.0 | 3.8 | 2.8 | 5.9 |
| Lists, flip | 0.4 | 0.5 | 0.6 | 0.6 | 0.5 |
| Frame IRQ (sound) | 0.6 | 0.6 | 0.6 | 0.6 | 0.6 |
| Game: keys, move, monsters, movers | 0.3 | 0.3 | 0.5 | 0.3 | 0.2 |
| Not placed | 1.3 | 1.8 | 3.4 | 2.6 | 1.3 |

In turbo the order is the same; the BSP walk and the lists weigh more
because REU fetches and DMA take real time. Heavy view, emulated 48 MHz,
233.8 ms (m): columns 30.7%, seg 21.7%, BSP walk 18.3%, seg set-up 14.4%,
lists 10.8% (most of that is VICE's slow scatter), things 3.5%.

On the board the camera path ran 56 times faster than 1 MHz at `$D031` =
`$0F` (m, earlier, an older build), which is the setting the game is
played at. By that ratio the heavy view was about 150 ms, 6.6 frames a
second, and E1M1's start about 70 ms before this branch. VICE's emulated
64 MHz gives 189 ms and 85 ms (m), and that is the better guide: on the
board E1M1's start took 80.2 ms and the heavy view, in the full window,
201.5 ms (m, "On the board"). The 3 a second the user sees must come
from views heavier than this one.

By routine, heavy view, 1 MHz, before idea 2 (m): `lg` 16.6% (9,551 calls
at 147 cycles), `exp` 13.7% (8,458 at 137), `column`'s own code 10.8%,
`seg`'s own 7.2%, `piece` 4.6%, `rows_init` 3.1%, `bbox_vis` 2.4%. `lg`
and `exp` are already table look-ups with shift ladders; there is little
left in them. The gain is in calling them less.

### What the segs do

Heavy view (m): of 512 segs fetched, 306 walk no column.

| Where the seg ends | Segs | Cycles each | Share of the frame |
|---|---|---|---|
| Drawn | 181 | 27,500 | 59% |
| Off screen, narrower than a column, or all hidden, found after both ends were projected | 53 | 5,549 | 3.5% (6.7% E1M1's start, 6.5% E2M4) |
| Facing away, by two 16x16 products | 161 | 1,112 | 2.1% |
| Facing away, along an axis | 74 | 138 | 0.1% |
| Other early ends (behind the viewer, nothing to draw), and 21 the profiler did not place | 43 | | 1% |

Of the 206 set up, 46 walk one column and 42 two. A drawn seg costs about
10,000 cycles before its first column (7,700 of them the set-up after the
projection) and about 1,680 a column (m).

### The game's side

- Ordinary play (E1M6, 60 frames in, three monsters awake): `things_tick`
  19,462 cycles, `pickups` 7,601, the rest under 3,000: 0.6% of the
  4,892,192-cycle frame (m).
- Every monster of E1M6's first zone forced awake (120): `mon_tick`
  697,850 cycles, 12.7% of the frame, 5,800 a monster (m). Nearly all of
  it is `th_locate`: a BSP descent of 13 to 15 nodes for each monster
  that moved, a third of them fetched by the REU. In emulated turbo it is
  30 ms of a 169 ms frame, 17.6% (m).
- Things on screen: 215 sprite columns cost 2.0% and their set-up 3.2%
  (m, E1M6). `spr_emit` is 390 cycles a column, `spr_world` 1,400 to
  1,900 a thing.
- `move` holds `dt` to 8 VIC-X frames (`src/dume.s`, `move`). At 60 Hz
  that is 7.5 frames a second: under it, monsters, timers and the weapon
  run slower than the clock, in proportion.

## The ideas in detail

### 1. The turbo setting

Emulated turbo (m), ms a frame:

| | 48 MHz | 64 MHz | 48, no badline stalls | 64, no badline stalls |
|---|---|---|---|---|
| Heavy view | 233.8 | 189.1 | 223.5 | 182.3 |
| E1M1 start | 105.3 | 84.6 | 100.9 | |

64 MHz does not give 64/48 because the REU fetches, the register
accesses and the DMA do not speed up. `turbo_on` takes the fastest speed
when Turbo Control is "U64 Turbo Registers" and no speed is set, and
leaves a Manual setting alone. The earlier board figures (56 times at
`$0F`, 40 times at Manual 48 MHz) were taken on different days with
different builds, so the 1.39 is a guide.

The board is at 64 MHz already (the user, 2026-12-13), so this is the
base, not a gain. At emulated 64 MHz (m), ms a frame:

| | Before this branch | Ideas 2 and 5 | And low detail, flat far walls |
|---|---|---|---|
| Heavy view | 189.1 | 169.7 (-10.3%) | 133.8 |
| E1M1 start | 84.6 | 75.9 (-10.3%) | 58.0 |

Low detail and flat far walls on the tree before this branch: 145.1 and
62.8 ms.

### 2. Texture maths only where a piece is drawn (done)

`column` took the log of the scale, the texture step (an `exp`) and u (a
`lg` and an `exp`) for every column. A column of a two-sided seg often
draws only a strip of floor or ceiling: the heavy view walks 1,884
columns and draws 759 pieces (m). The maths is now `col_tex`, called from
`piece` for a column's first piece.

| | Before | After | |
|---|---|---|---|
| Heavy view, 1 MHz, cycles | 8,500,276 | 7,579,077 | -10.8% (m) |
| E1M1 start, 1 MHz, cycles | 3,955,486 | 3,553,398 | -10.2% (m) |
| Camera path (`DUME_BENCH`), ms a frame at 1 MHz | 2393.4 | 2146.7 | -10.3% (m) |
| Heavy view, emulated 48 MHz, ms | 233.8 | 215.6 | -7.8% (m) |
| E1M1 start, emulated 48 MHz, ms | 105.3 | 97.1 | -7.8% (m) |

Checked: the piece, fill and step records of the heavy view's frame are
identical before and after; on the camera path the counts of fills and
pieces are the same; the three builds (`""`, `DUME_BENCH`,
`DUME_BENCH DUME_PROF`) link. Not run on the board. The model
(`tools/dume_model.py`) needs no change: the values are the same.

### 3. Detail

Heavy view, 1 MHz, cycles (m, before idea 2): high detail 8,499,567; low
detail 6,899,646; flat far walls 7,711,016; both 6,513,077; the full
160-column window 9,414,207 (10.8% more than the narrow one). Low detail
halves the columns but not the segs, which is why it gives a fifth and
not a half.

### 4. Badlines

The VIC-II's text screen is on for the status bar, so the CPU waits on 25
badlines a frame, at 1 MHz and in turbo. Bit 7 of `$D031` switches the
wait off; it was taken out because a one-byte REU fetch then wrote two
bytes on the board. The collision grid's cell fetch (`cell_at`) is a
one-byte fetch, into `cellv`.

### 5. Seg set-up trims (done)

Each was built and measured on its own, on top of idea 2 and the ones
before it (m, 1 MHz, cycles a frame). After each, the piece, fill, step and
value records of both views were the same as before it.

| Trim | Heavy view | | E1M1 start | | Bytes |
|---|---|---|---|---|---|
| Before (idea 2 only) | 7,579,077 | | 3,553,277 | | |
| a. `seg_prep` first; no `uscale`, no u step and no u accumulator for a seg without a wall texture | 7,521,890 | -0.8% | 3,482,299 | -2.0% | 25 |
| b. The front sector's two height logs kept while the front sector stays the same | 7,478,660 | -0.6% | 3,457,440 | -0.7% | 16 |
| c. A seg of one column: no row steps (a log, and an `exp` a height) | 7,454,366 | -0.3% | 3,445,361 | -0.4% | 13 |
| d. Past the window's edge in view space, before `project` | 7,435,595 | -0.25% | 3,438,934 | -0.2% | 38 |
| e. `mul16`: no products for an operand's high byte that is 0 | 7,216,030 | -2.95% | 3,389,856 | -1.4% | 5 |
| Kept: a, b, c, e | 7,241,961 | -4.4% | 3,399,335 | -4.3% | 59 |

- Trim d is not kept: a quarter of a percent for 38 bytes. It tested the
  full window's edges only (X1 >= Z1, X2 <= -Z2); a form that also knew
  the narrow window's margins did not fit in MAIN (31 bytes over).
- Trim c is the exact part of what was planned. Taking a narrow seg's
  values from its two ends would change the rounding (the columns are
  sampled at their centres) for about 1% more; not done.
- Trim e is exact and needs no converter change: a seg's or a partition
  line's dx and dy are mostly under 256, so half of each 16x16 product's
  work was multiplying by 0. It also speeds `node_side` and `spr_world`.
  (The 8-bit normal first thought of would have changed the converter and
  every level's image.)
- With idea 2, against the tree before this branch (m, 1 MHz): the heavy
  view -14.8%, E1M1's start -14.1%, the camera path 2393.4 to 2074.6 ms
  (-13.3%), E1M6's start 4,817,758 to 4,225,819 (-12.3%), E2M4's start
  5,290,338 to 4,347,682 (-17.8%). In emulated 48 MHz turbo the heavy
  view is 233.8 to 207.9 ms (-11.1%).
- Checked: records identical in the heavy view, E1M1's, E1M6's and E2M4's
  starts; the camera path's fill and piece counts unchanged; `""`,
  `DUME_BENCH` and `DUME_BENCH DUME_PROF` link; E1M6, E2M4 and E4M8 build.
  Not run on the board.
- **Room.** MAIN had 138 bytes free at the start of this branch (the
  handoff's table says about 410). Idea 2 took 5 and these trims 59: 74
  are left. A `DUME_BENCH DUME_PROF` build leaves trims b and c out to
  fit, and has 16 bytes left.

### 6. Game time in fixed steps

(Done 2026-12-14, 15 steps a second: `notes/dume-multiplayer.md`, "Stage
1", has what a step costs. Below is the idea as first written.)

Not a speed-up, but it is what the slowness breaks. The play loop does
one `move` and one `game_tick` a drawn frame with `dt` up to 8. Running
them n times with `dt` of 4 or less until the elapsed VIC-X frames are
used gives monsters short steps, timers that keep the clock, and weapon
sequences that advance between drawn frames. A shot still needs a drawn
frame to know what is aimed at (`aim_th`). The cost is the game's side
again for each extra step: 0.5% of a frame in ordinary play (m).

## Experiments, and what was kept

| Experiment | Result | Kept |
|---|---|---|
| `tools/dume_prof.py`, the profiler | works at 1 MHz and in emulated turbo | yes |
| Texture maths only for columns that draw a piece | -10% (m), same records | yes: commit `76891f3` |
| Seg set-up trims a, b, c, e | -4.4% together (m), same records | yes: commit `799ec69` |
| Seg set-up trim d, the off-screen test | -0.25% (m) for 38 bytes | no |
| Turbo 48 against 64, badline stalls on and off | table in idea 1 | VICE options only, no code |
| Low detail, flat far walls, full window | idea 3 | pokes only, no code |
| Every monster awake | 12.7% of a frame | a poke only, no code |

`poll_dma` once a node was looked at as a cost and is not one: 241 calls,
0.3 ms in emulated turbo.

## On the board (2026-12-13)

Eight E1M1 builds, the tree before this branch (`2525431`) and with
ideas 2 and 5, run from a folder of their own on the card (removed
after) with the in-use marker held. Turbo Control as the user has it.

The benchmark (`DUME_BENCH`: 64 frames, the full window, timed by the
CIA), ms a frame, all four timed parts (m):

| | `$0F` before | `$0F` after | `$8F` before | `$8F` after |
|---|---|---|---|---|
| Camera path | 52.16 | 46.77 (-10.3%) | 49.68 | 44.64 |
| Heavy view (`DUME_BENCHFIX`) | 201.51 | 176.41 (-12.5%) | 192.16 | 168.50 |

- The counters are the same before and after in both (path: 136 segs,
  624 columns, 152 fills, 284 pieces a frame; heavy view: 534, 2284, 432,
  845).
- The 1 MHz pass was left out: the test programs had the first byte of
  `speeds` changed to `$0F` (in the uploaded file only). That first pass
  took 1.35 s longer than the second in every run, the end of the 4.2 s
  the Ultimate holds the C64 at 1 MHz after a reset, so the `$0F` column
  is the second pass.
- `$8F` (no badline stalls) is 4.5% to 4.8% under `$0F` (m): idea 4's
  gain on the board. The counters of the `$8F` pass match the `$0F`
  pass. That does not clear the REU fault `turbo_on` describes: it was
  not looked for.
- VICE's emulated 64 MHz had 10.3% for the heavy view and for E1M1's
  start in the narrow window; the board gives 10.3% for the path and
  12.5% for the heavy view in the full one.

As played (a normal build, the narrow window, `turbo_on` writes `$0F`),
standing at E1M1's start, frames counted for 15 s twice by reading
`vflast` over REST every 22 ms (m):

| | ms a frame | Frames a second | The screen's own FPS |
|---|---|---|---|
| Before | 80.3, 80.2 | 12.5 | 12 |
| After | 71.1, 75.8 | 14.1, 13.2 | 14 |

- VICE's emulated 64 MHz had 84.6 and 75.9 ms for this view: within 6%
  of the board.
- VIC-X's frames come at 60 a second on the board (59.4 to 60.0 against
  the PC's clock, m), so `tools/dume_results.py` wants `--hz 60` there.
- Whether a REST memory read stops the 6502 for a moment is not known;
  both builds were read the same way.
- The two play runs at the heavy view give no figure: the joystick was in
  use and the view did not hold (positions read back had moved).
- In the narrow window the heavy view is about 0.90 of the full one by
  the 1 MHz cycle counts (8.50 against 9.41 million): about 182 ms before
  and 159 ms after, 5.5 and 6.3 frames a second (e).
- The results were read one run late: the first check of `$CF00` after a
  start found the run before's finished results still in memory. Which
  figures belong to which build is certain all the same (the path's
  counters against the fixed view's, and the last build's results read
  from memory afterwards), and the table has them by build.

## The VIC-X maths unit (2026-12-22)

VIC-X v2.0 has a maths unit (X6: 16 x 16 multiply, signed and unsigned,
and 16 / 16 divide, at `$D061-$D069`). The user's board runs a core,
`c64vicx-v15f`, that has it and reads `VERSION` $16, `CAP_FEAT` $1E and
`CAP_FEAT2` $A6. Bit 7 of `CAP_FEAT`, which says `CAP_FEAT2` is valid, is
clear, so a program that follows the spec's test would think it has no
unit. A v2.0 build should read $02, $9F and $A0.

- **Detection** (`zone_once`): a test product, $1234 * $5678, with the
  busy bit given 256 reads. v1 reads $FF there, which is busy and never
  done, so the product decides, whatever the capability bits say.
- **What uses it:** `mul16`, `smul16` and `mul8x16`. When the test passes,
  `zone_once` copies `MATHHW` (98 bytes) over the table `mul16`, which is
  dead code by then, and writes a JMP into it at `mul8x16` and `smul16`.
  The code has only relative branches, so it runs where it is copied, and
  it takes no memory of its own: the first version ran after HICODE, and
  on E2M3 and E3M6, whose variables are larger, it ran into RESULTS. A
  profiling build keeps the tables, because its `smul16` is laid out
  differently. The frame rate
  then reads `FPS*`. Without the unit nothing changes and nothing is
  copied. `DUME_NOMATH` (a test) keeps the tables.
- **Determinism:** these three products are exact either way, so the
  machines of a match agree whether or not each has the unit. The replay
  test (E1M6, `DUME_REPLAY`) gives the same 22 checksums with the unit and
  with `DUME_NOMATH`.
- **Measured** (VICE, E1M1 test view, one frame at 1 MHz): 7,355,976
  cycles with the tables, 7,006,346 with the unit (-4.8%). Inclusive,
  `mul8x16` falls from 268k to 127k cycles and `smul16` from 307k to 105k.
- **Not done:** `lg` and `exp` are a quarter of the frame. Every caller
  in the profile draws (textures, projection, rows, scaling, sprites). But
  their results are not exact, and `point_angle` and `trig` also serve the
  game. Their products need 32 bits, and the unit divides only 16 by 16. Using
  the unit there means rewriting each drawing routine's maths and checking
  it on screen.
- `build.py`'s check of the program's length was stale. It assumed the
  overlay was loaded at $6880, ending at $7B3F. The limit is now ONCEMEM's
  end ($7C00, LD_IN), as the menu's `PRG_END` has it. `zn_next`'s assert
  now checks the file's real end (MATHHW's).

## Not measured

- On the board: the REU's byte rate in turbo, the REU fault with bit 7
  of `$D031`, low detail and flat far walls, the heavy view as played.
- A fight with gunfire and fireballs (VICE had no input here): monsters
  were woken by writing their state.
- Ideas 7, 8, 9 and 10 are estimates from the profile; none was written.
- Levels beyond the five views. A view worse than the heavy one may
  exist on the large open levels.

## To run the profiler

    DUME_MAP=E1M1 VICX_DEMO_DEFS="DUME_SLOW TEST_X=996 TEST_Y=919 TEST_A=3472" python src/build.py
    python tools/dume_prof.py --skip 3 --flat seg,column
    python tools/dume_prof.py --skip 3 --turbo 48 --top 20
    python tools/dume_prof.py --skip 4 --poke detail=02,farflat=01

`--frames n` profiles n frames in a row, `--peek st_segs:2` reads a
variable after the frame, `--save` and `--shot` keep memory and a
screenshot in the build folder.
