# Dume: which VIC-X features would speed it up most

A study (2026-12-09) of where Dume's frame time goes and what VIC-X
hardware would take away. Nothing in the cores, VICE or the engine was
changed. Every number is marked **(m)** measured or **(e)** estimated.

## Ranked summary

Gains are the share of a frame's 6502 time removed, in the heavy view
(x 996, y 919, angle $0D90) as it is played, in turbo. The typical view
(a mid frame of the camera path) is within 2 points for every row unless
shown. Rows 1 and 2 are alternatives; row 4 overlaps rows 1 to 3 (they
remove the same maths).

| # | Feature | Gain, heavy view | Hardware cost (e) | Engine work |
|---|---|---|---|---|
| 1 | **Wall primitive**: the DMA engine takes a seg (ends, scales, heights, textures) and does the column loop itself, keeping the per-column clips | **about 53%** (e) | large: 1,800-2,500 LUT, 4-6 DSP, a divider, 160-entry clip RAM; about the DMA engine and blitter again | large: `steps`, `rows_init`, `column`, `piece`, `fill` go; sprites and `bbox_vis` read the clips back |
| 2 | **Column table generator** (lighter alternative to 1): hardware writes S, texture step, u and the four rows for columns c1..c2 into C64 RAM; the 6502 still clips and writes records | **about 37%** (e) | medium: 900-1,300 LUT, 2-4 DSP, a divider; no state | medium: `steps`, `rows_init`, `uscale` and the per-column maths go; `column` keeps its clip logic |
| 3 | **Seg transform on the subsector fetch**: the fetch from XRAM also gives each seg's facing, view-space ends, screen x and scale | **about 24%** (e) | medium: 500-800 LUT, 2-4 DSP, a divider, 10 bytes of viewer registers | small to medium: backface test, `vertex_c`, `project`, `scale_z` become table reads; near clip stays |
| 4 | **Maths unit** (v2 X6) | **-5% to 0** with today's 1 us registers; **25-30%** (e) if registers answer at CPU speed | exists in v2 (1 DSP multiply, 18-clock divide); wants 32/16 divide for Dume | large: every log/exp site rewritten |
| 5 | **BSP ops in the unit of row 3**: box-in-view and node-side tests | about 5% (7% typical) (e) | small on top of row 3 | small |
| 6 | **Map data without REU round trips**: XRAM windows working in turbo, or a one-write indexed fetch | 1.4% at 1 MHz (m); 13.7% in VICE's turbo (m); 4-14% on the board (e, the REU's rate in turbo there is not measured) | none in VIC-X for windows (a TRX64 core fix, issue 10); small for an indexed fetch | small to medium (memory map for a window) |
| 7 | **Registers at CPU speed** (issue 5) | 2-3% in turbo (e); makes row 4 worth having | core timing only | none |
| 8 | **Scaled copy with a per-column clip** for sprites (issue 17) | up to 3% (e) | small to medium | small |
| 9 | **Larger record limits, lists straight from C64 RAM** | under 1% (m: scatter and start are 0.1% at 1 MHz, about 1.5 ms a frame on the board) | small | small; it is a picture gain (this view hits the fill limit), not a speed gain |

Together: rows 1 + 3 + 5 remove about 82% (e), a frame 5.5 times
shorter; rows 2 + 3 + 5 about 66% (e), 3 times shorter.

Software-only changes found on the way (last section) are worth about
15% in the heavy view and 20% in the typical one (e), cost no hardware,
and should come first. Two of them (the vertex cache, the cheaper
backface test) are made redundant by row 3.

The main finding besides the ranking: **in turbo a register access costs
as much as about 50 cycles of ordinary code** (1 us against 0.02 us), so
help that is called through registers once per product is slower than
the tables Dume uses now. Help must take a whole seg or a whole list per
register write, with its data moved by DMA.

## How it was measured

- Build: `VICX_DEMO_DEFS="DUME_BENCH DUME_BENCHFIX TEST_X=996 TEST_Y=919
  TEST_A=3472"`, without `DUME_PROF`, so there is no timing code in it.
  The benchmark sets the full 160-column window; far walls flat (F5) is
  on; things and the weapon are drawn.
- VICE (`D:\Repos\vice-vicx\vice\build-headless\src\x64sc.exe`, 1 MHz,
  16 MB REU), `-monchislines 4500000`, a checkpoint on `add_stats` whose
  command is `chis`: the CPU history of one whole frame, 2,792,576
  instructions with cycle stamps. A script follows JSR/RTS through it
  and gives every routine its inclusive and exclusive cycles, call
  counts and register accesses, exactly, with no overhead. (Monitor
  numbers are hex: `ignore 1 24` skips 36 hits.)
- The same for frame 37 of the camera path (`DUME_BENCH` alone), which
  at 2,665,629 cycles is the path's average frame (2,685,070 over the 64
  frames, m).
- Turbo: the heavy build in VICE with `-u64turbo 1 -u64speed 64`.

Counts of the two frames (m):

| | Heavy view | Typical (path frame 37) |
|---|---|---|
| 6502 cycles at 1 MHz | 9,358,822 | 2,665,629 |
| BSP nodes visited / subsectors | 248 / 213 | 84 / 46 |
| Segs fetched | 534 | 137 |
| of which facing away | 247 | 55 |
| facing, but off screen or behind | 57 | 19 |
| set up for drawing | 230 | 63 |
| of which drew no column (all hidden already) | 14 | 16 |
| Columns walked / drawn | 2,381 / 2,284 | 742 / 482 |
| Columns drawn per set-up seg, median | 3 | 3 |
| `view_vertex` calls / distinct vertices | 578 / 320 | 159 / 98 |
| `lg` / `exp` calls | 9,867 / 9,136 | 2,824 / 2,610 |
| Register accesses: REU / VIC-X / CIA | 4,419 / 1,313 / 30 | 1,026 / 469 / 30 |
| REU transfers, cycles the CPU is stopped | 491, 19,484 | 114, 5,100 |
| VIC-X DMA starts, cycles stopped | 4, 9,328 | 4, 4,366 |

The heavy view is heavy because it has four times the segs, and most
segs are a few columns wide: half of the segs that are set up draw three
columns or fewer.

## Where a frame goes

By stage, cycles at 1 MHz (m). Each routine's time is counted in one
stage only.

| Stage | Heavy | % | Typical | % |
|---|---|---|---|---|
| BSP walk: `walk`, `node_get`, `node_side`, `bbox_vis`, fetch set-up | 969,556 | 10.4 | 310,693 | 11.7 |
| Things and the weapon | 517,770 | 5.5 | 134,251 | 5.0 |
| Seg: backface test (two signed 16x16 products) | 598,607 | 6.4 | 151,331 | 5.7 |
| Seg: `vertex_c` / `view_vertex` | 1,198,747 | 12.8 | 348,823 | 13.1 |
| Seg: near clip, `project`, `scale_z`, column range | 678,359 | 7.2 | 182,451 | 6.8 |
| Seg set-up before the first column: `uscale`, `steps`, `seg_prep`, `rows_init` | 1,865,141 | 19.9 | 506,172 | 19.0 |
| Columns: `column` and all it calls, and the stepping between columns | 3,506,187 | 37.5 | 1,016,964 | 38.2 |
| The rest of the frame (scatter, list start, flip) | 24,455 | 0.3 | 14,944 | 0.6 |

Per unit (heavy, m): 1,121 cycles to reject a seg facing away; 2,050 for
a `view_vertex`; 8,109 to set up a seg before its first column; 1,535 a
column drawn (1,230 in `column`, 259 stepping the six accumulators, the
rest loop overhead). A three-column seg costs more to set up than to
draw.

Inside the column stage (heavy, m): `column`'s own code 1,009,596;
`lg` 464,809 and `exp` 419,037 (1.39 pairs a column: the texture step and
u); `row_ceil` 271,566 and `row_floor` 177,272; `piece` 324,393 for 872
calls; `fill` 140,846 for 933 calls; stepping 616,895.

By primitive, over all callers (heavy, m):

| | Cycles | % | Calls | Cycles a call |
|---|---|---|---|---|
| `lg` | 1,462,038 | 15.6 | 9,867 | 148 |
| `exp` | 1,252,580 | 13.4 | 9,136 | 137 |
| 16x16 products (`smul16`, `mul16`) | 667,193 | 7.1 | 1,557 | 329 (435 signed) |
| 8x16 products (`mul8x16`) | 112,026 | 1.2 | 747 | 150 |
| Sign and 32-bit add helpers (`acc_add`, `acc_sub`, `er_sign`, `neg_er`, `lg_signed16`'s own) | 405,281 | 4.3 | | |
| All of it | 3,899,118 | 41.7 | | |

The earlier rough profile had `view_vertex` at 1.9 s and `rows_init` at
1.2 s; without the timing code they are 1.18 s and 0.72 s.

## Turbo and the cost of a register access

- The heavy frame in VICE's emulated turbo (64 MHz setting): 185.0 ms
  (m), 5.4 a second, 50.6 times shorter than at 1 MHz. From the CPU
  history of one such frame (m): ordinary code 149.5 ms (62 cycles a
  microsecond); 3,928 REU register accesses 5.3 ms (1.34 us each); the
  491 REU transfers 20.0 ms (as long as at 1 MHz); 398 VIC-X register
  accesses 0.7 ms; the scatter 9.2 ms. So 19% of the emulated turbo
  frame is register accesses and stopped-CPU transfers, against 0.6% at
  1 MHz. (There are fewer VIC-X accesses than at 1 MHz because the frame
  IRQ comes fewer times in a shorter frame.)
- On the board the earlier measurements (`notes/dume-issues.md`) give 56
  times for the camera path against "about 60" for plain RAM code, and a
  7 KB scatter from C64 RAM stopping the CPU for 1.2 ms in turbo, about
  0.17 us a byte (m, by an earlier session). The REU's byte rate in
  turbo on the board has not been measured; VICE's turbo emulation runs
  it at 1 us a byte.
- So in what follows a register access in turbo is taken as 50 cycles of
  ordinary code (e: 1 us at the 48 MHz the game is played at; VICE at
  its 64 MHz setting makes it 84), and a byte moved by VIC-X's DMA to or
  from C64 RAM as 8 (e, from 0.17 us; 50 and more if the board turns out
  like VICE).
- Dume makes 5,762 register accesses in the heavy frame at 1 MHz (m) and
  about 4,300 in turbo (m, VICE): 4 to 6 ms of a 185 ms frame, 3%. Most
  are the REU's, 9 a fetch.

What this does to a register-driven maths unit: a product through v2's
unit is 3-4 operand bytes, the start, and 2-3 result bytes, 7 accesses.
At 1 MHz that is about 50 cycles against 137-435 for the tables. In turbo
it is 7 us against 2.7-8.7 us: slower than `exp` or `lg` plus `exp`,
barely faster than `mul16`.

## The features

### 1. Wall primitive: the column loop in hardware

What: one DMA operation per seg. Its parameter block (in C64 RAM, read by
DMA, about 40 bytes) holds the column range, the scale and u x scale at
each end (or their steps), two or four heights, the texture addresses,
column lengths and masks of up to three pieces, the two flat colours,
the light row and the flags `seg_prep` works out. For each column the
hardware steps S and u x S, works out u (a divide), the texture step
2^20 / S (a divide), the rows of each height (accumulators, as
`rows_init` sets them up now), clips them against a ceiling and a floor
clip kept per column, draws or queues the fills and the scaled-copy
pieces, updates the clips and marks columns solid.

Gain: the column stage (37.5%, m) and the set-up stage (19.9%, m) go,
57.4%. Left over (e): `seg_prep` without its four `lg` calls (1.8%),
writing the block (about 500 cycles a seg, 1.2%), two register accesses a
seg (0.25% in turbo), and reading back what the 6502 still needs (the
count of solid columns to end the walk; the solid flags for `bbox_vis`, a
20-byte bitmap by DMA; the clip rows for sprites, 320 bytes when a
subsector has things), about 1%. Net about 53% heavy, 52% typical.

Also gone: the per-frame record limits, the 32 KB of VRAM lists and the
scatter. Fills would no longer be merged across columns, so the drawing
itself has more, smaller operations; it takes under 15 ms a frame now.

Hardware (e, scaled from the measured table in `hdl/README.md`, where the
whole DMA engine with the blitter is 1,730 LUT, 877 FF, 4 DSP): six
32-bit accumulators (one shared adder), set-up products (h x S, h x dS:
one or two DSP shared), two divides a column (an iterative 24-bit
divider, about 26 clocks each), two 8x16 products for the texture
address, the clip RAM (160 x 17 bits, LUT RAM), a sequencer of 40-60
states: 1,800-2,500 LUT, 4-6 DSP. VIC-X is 9,550 LUT now, 29% of the
C64U's XC7A50T, and its 77 MHz timing has 0.05 ns to spare, so this is
the feature most likely not to fit or to need pipeline work.

Open design point: the 6502 needs the clips before the next seg, but not
the pixels. The cheap form computes the clips while the CPU is stopped
(about 1 us a column) and writes ordinary descriptors into the VRAM
lists, drawn at the end of the frame as now; then the limits stay, set
by VRAM.

Engine: `steps`, `rows_init`, `column`, `piece`, `fill`, `wall_fill` and
the record buffers are replaced by filling the block; the model
(`tools/dume_model.py`) and VICE must follow the hardware's rounding,
which will not be the log tables'.

### 2. Column table generator

What: the same interpolation without the clips or the drawing. Given the
column range, both ends' scale and u x scale and the heights, the
hardware writes about 9 bytes a column into C64 RAM: the shade index,
the texture step, u, and the four rows already rounded and held to the
view (what `row_ceil` and `row_floor` return). `column` then starts at
its clip logic.

Gain (heavy): `steps` 5.5% + `rows_init` 7.7% + `uscale` 2.4% +
`lg_height` 2.3% (m) = 17.9% of set-up; per column `lg` and `exp` 9.4% +
the row routines 4.8% + stepping 6.6% + the operand set-up in `column`
about 1.5% (m, the last e) = 22.3%. Costs (e): the block, 0.9%; three
register accesses a seg, 0.4% in turbo; the table by DMA, 21 KB a frame,
about 2% in turbo at the board's rate (11% at VICE's). Net about 37%
heavy, 36% typical.

Hardware (e): the interpolators, one divider, one or two DSP, no memory:
900-1,300 LUT. No state shared with the 6502, so it is far easier to
specify and test than row 1, and doors, sprites and the low-detail and
narrow-window modes keep working as they do.

### 3. Seg transform on the subsector fetch

What: the fetch that brings a subsector's seg records from XRAM (now the
REU's) is done by VIC-X, which also, for each seg, computes from the two
vertices in the record and the viewer's position, sine and cosine (10
bytes of registers written once a frame): whether it faces the viewer,
the view-space X and Z of each end, and for an end in front of the near
plane its screen x (8.8) and scale. The results follow each seg record
in C64 RAM, 20 bytes or so.

Gain (heavy, m for what goes): the backface test 6.4%, `vertex_c` 12.8%,
`project`, `scale_z` and the inline code round them 7.2%, 26.4% in all;
left (e) are copying the results (1.5%) and the near-clipped segs, which
still project in software (6 of 534 here, 0.1%). Net about 24%, heavy
and typical. It also needs 6 register writes a subsector where the REU
fetch needs 9.

Hardware (e): four 16x16 products and two divides a vertex; with one or
two shared DSP and one iterative divider a seg takes about 110 clocks,
1.4 us, 0.75 ms for the heavy frame's 534 segs, while the CPU is stopped
for the fetch anyway. 500-800 LUT, 2-4 DSP. Rows 1 and 2 need the same
divider and multipliers, which can be shared.

A simpler form with the same gain: transform the map's whole vertex
table once a frame into a table in C64 RAM (one command; about 470
vertices x 12 bytes, 5.6 KB, 1 ms by DMA in turbo). It needs vertex
numbers in the seg records (a converter change) and 5.6 KB of C64 RAM,
which Dume does not have spare today.

Engine: the top of `seg` down to the column range becomes reads of the
result record; `clip_v1`/`clip_v2` stay. The software vertex cache below
gives a third of this gain for nothing.

### 4. Maths unit (v2 X6: 16x16 multiply, 16/16 divide, registers $D061-$D069)

Gain at 1 MHz, or with registers at CPU speed (e): 11,440 results a frame
(9,136 `exp`, 1,557 `mul16`, 747 `mul8x16`, m) at about 80 cycles each
with their sign handling, 0.92 M, replace 3.90 M (m): 32%. Dume's values
are 24 bits wide in many places (view coordinates, u x S, the steps),
and a 16/16 divide gives no fraction bits, so some results need two
operations: 25-30%.

Gain in turbo with today's registers (e): 11,440 x 7 accesses x 50 cycles
= 4.0 M, plus glue, against 3.9 M removed: about 5% slower.

So the unit is worth having for Dume only together with row 7, or if its
registers are also reachable somewhere the turbo CPU reads at full speed
(for instance a register page in an XRAM-window slot). It overlaps rows
1-3: after rows 1 and 3 about a tenth of today's maths is left.

For Dume the unit would want a 32/16 divide with a 32-bit quotient, and
operands that stay loaded between operations (they do in v2).

### 5. BSP tests in the transform unit

`bbox_vis` is 5.6% heavy, 7.5% typical (m), 2,147 cycles a call, mostly
two `point_angle` calls; `node_side` is 2.1% (m), two signed products.
With the unit of row 3 taking two points from C64 RAM and returning
their columns, and a cross-product sign, at 4-5 register accesses a call
(e): about 5% heavy, 7% typical. If row 1 keeps the solid flags in
hardware the whole box test can be one operation.

### 6. Map data without REU round trips

Now (heavy, m): 491 transfers, 17.7 KB, 4,419 register accesses. At
1 MHz the address arithmetic, the register writes and the stopped cycles
come to about 130,000 cycles, 1.4%. In VICE's turbo (m) the register
writes are 5.3 ms and the transfers 20.0 ms, 13.7% of the frame. On the
board the register writes should be about 4 ms (e); the transfers add 3
to 20 ms depending on the REU's byte rate in turbo, which is not
measured there.

- XRAM windows that work in turbo (issue 10): seg and node records are
  read in place, no copy and no register traffic beyond a page write
  when the 8 KB page changes. All of the above goes. No new VIC-X logic;
  the engine must free an 8 KB slot, which the memory map does not have
  today.
- Or an indexed fetch: one 16-bit record number and a start (3 accesses
  instead of 9) into a fixed buffer. Saves two thirds of the register
  time, 1.6% in turbo (e). Row 3 includes this.

First step: time the REU in turbo on the board (a loop of 22-byte
fetches against the same loop without the start write).

### 7. Registers at CPU speed

About 4,300 accesses a frame in turbo (m, VICE) would cost under 0.1 ms
instead of 4 to 6 ms: 2-3% of the heavy frame (e), nothing at 1 MHz. Its value is in
what it allows: row 4, and cheap polling.

### 8. Sprites: a scaled copy with a per-column clip

Things and the weapon are 5.5% (m); of that the per-column part
(`spr_world`, `spr_emit`, `spr_screen`) is 3.4% (m), the rest is the
transform of 55 things. A scaled copy that takes a clip table (top and
bottom row for each destination column) would remove most of the
per-column part, up to 3% (e), and the 255-record limit with it. Row 1's
clip RAM is that table.

### 9. Record limits and lists from C64 RAM

Scatter and list start are 11,143 cycles of 9,358,822 at 1 MHz (m), 0.1%,
and 1.2-1.5 ms a frame on the board (m, earlier): under 1% of a heavy
frame, 2-3% of a 60 ms one. A list read straight from C64 RAM would stop
the CPU for the same bytes, so little is gained in time. What it buys is
room: this view fills all 320 fill records (m), and with far walls
textured instead of flat also all 448 piece records (273 with them flat,
measured by the dume-game session), so
some of the picture is dropped. The limits come from C64 RAM (11 + 3
bytes a piece, 7 + 1 a fill) and VRAM (32 bytes a descriptor, 32 KB).
A packed list format (the 8-14 bytes that differ, over a template) run
from VRAM would double the limits in the same memory. Row 1 removes the
question.

## Software-only gains

Found while measuring; none needs hardware.

| | What | Heavy | Typical |
|---|---|---|---|
| S1 | **A per-frame vertex cache.** `vertex_c` remembers one vertex and hits 51 times in 573 (m). Of 578 `view_vertex` calls only 320 are distinct vertices (m). Keyed by vertex number (the converter would add it to the seg record) 258 calls go: 529,000 cycles. Keeping screen x and scale with it saves about as many `project` and `scale_z` calls (e). | 5.7% (m) + 2.4% (e) | 4.9% + 2% |
| S2 | **Segs set up, then nothing drawn.** A seg whose columns are all solid already is found out only in the column loop, after `uscale`, `steps`, `seg_prep` and `rows_init` (8,109 cycles). 14 of 230 segs in the heavy view, 16 of 63 in the typical one (m). Test `solid[c1..c2]` first, and start and stop the loop at the first and last open column (260 solid columns are stepped over in the typical frame at 259 cycles each). | 1.4% (e) | 7-10% (e) |
| S3 | **Backface test on axis-aligned segs.** `seg` does two signed 16x16 products (1,121 cycles) for every seg; `node_side` already has the cheap path for a line along an axis, `seg` does not. 160 of 534 segs are axis-aligned in the heavy view, 101 of 137 in the typical one (m). | 1.7% (e) | 3.8% (e) |
| S4 | **Loops in the helpers.** `acc_add`, `acc_sub`, `er_sign`/`neg_er` and `smul16`'s negate are 4-byte loops, 85-93 cycles a call for what takes about 40 unrolled; 3,541 calls, 344,000 cycles (m). | 2% (e) | 2% (e) |
| S5 | **Stepping between columns.** Ten 32-bit additions for a two-sided seg, 259 cycles a column, 6.6% (m). Three bytes are enough for the rows. | 1-1.5% (e) | the same |
| S6 | **`exp` for the texture step.** One call a column with a fixed 8.8 result could skip the general shift, about 40 of 137 cycles. | 1% (e) | 1% (e) |
| S7 | **Seg set-up for narrow segs.** With a median of three columns, a seg under about five columns could take its scale, u and rows at each column directly from the two ends by halving, without `steps` and half of `rows_init`. Not sized. | a few % | a few % |

S1 and S3 disappear under row 3, S5 and S6 under rows 1 and 2.

## What was not measured

- Anything on the board: it was in use. The turbo figures come from
  VICE's turbo emulation and from the earlier board measurements in
  `notes/dume-issues.md`. The REU's byte rate in turbo decides row 6.
- The game's own work each frame (keys, movers, monsters): the benchmark
  does not run it.
- Hardware sizes are estimates against the measured sizes in
  `hdl/README.md`; nothing was synthesised.
- Each gain is what the profile says is removed, less an estimate of
  what replaces it; the replacements (block writes, result copies) were
  not written or timed.
