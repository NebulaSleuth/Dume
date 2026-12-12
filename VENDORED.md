# Vendored files

These files are copies from the VIC-X repository
(https://github.com/NebulaSleuth/VIC-X, GPL-3), taken from branch
`claude/dume-game-27d910` at commit
`f98e00671b0a3855c9ee32995ab315cbcefc6e6c` (2026-12-10). They are
byte-identical to the blobs there; update them by hand from VIC-X.

| File here | VIC-X source path | VIC-X commit |
|---|---|---|
| `include/vicx.inc` | `include/vicx.inc` | f98e006 |
| `include/vicxlib.inc` | `include/vicxlib.inc` | f98e006 |
| `src/lib/demo.inc` | `demos/lib/demo.inc` | f98e006 |
| `src/lib/uci.inc` | `demos/lib/uci.inc` | f98e006 |
| `src/lib/fastload.inc` | `demos/lib/fastload.inc` | f98e006 |
| `tools/lzpack.py` | `tools/lzpack.py` | f98e006 |
| `tools/pngio.py` | `tools/pngio.py` | f98e006 |
| `LICENSE` | `LICENSE` | f98e006 |

`src/build.py` comes from VIC-X's `demos/build.py` at the same commit,
trimmed to Dume (the other demos' tables, artwork and disk images taken
out); it builds the same files for Dume, byte for byte.

`tools/pngio.py` is not used by the build: `tools/dume_model.py` and
`tools/dume_zones.py` (its zone maps) read and write PNGs with it.

Dume's own files (`src/dume*.s`, `src/lib/dume.cfg`, `tools/dume_*.py`,
`tools/wad.py`, `notes/dume-*`) came over with their history from that
branch, `demos/` renamed `src/`.
