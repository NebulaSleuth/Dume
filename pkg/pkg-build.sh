#!/bin/bash
# Builds the whole Dume package into pkg/, laid out as tools/dume_release.py's
# release (images looked for in /SD/dume, games/C64X/dume on the MiSTer):
# dume.prg (the menu), dume-e1m1.reu ... dume-e4m9.reu, the co-op images
# dume-mp-eXmY.reu (COOP_LEVELS, DUME_NET) and dume.mgl.
set -u
cd "$(dirname "$0")/.."
export MSYS_NO_PATHCONV=1 DUME_WAD=D:/Repos/Dume/src/freedoom/freedoom1.wad DUME_DIR=/SD/dume
unset DUME_RELAY DUME_COOP VICX_DEMO_DEFS DUME_MENU_DEBUG DUME_MENU_E1M1
out=pkg; log=pkg/build.log; : > $log
rm -f $out/*.reu $out/*.prg $out/*.mgl $out/SHA256SUMS $out/VERSION
for e in 1 2 3 4; do for m in 1 2 3 4 5 6 7 8 9; do
  map=E${e}M${m}
  DUME_MAP=$map python src/build.py >> $log 2>&1 || echo "FAIL $map" >> $log
  cp src/build/dume-$(echo $map | tr A-Z a-z).reu $out/ || echo "NOCOPY $map" >> $log
done; done
cp src/build/dume-menu.prg $out/dume.prg
for map in $(python -c "import sys; sys.path.insert(0, 'tools'); import dume_conv; print(' '.join(dume_conv.coop_levels()))"); do
  DUME_MAP=$map DUME_COOP=1 VICX_DEMO_DEFS=DUME_NET python src/build.py >> $log 2>&1 || echo "FAIL coop $map" >> $log
  cp src/build/dume-mp-$(echo $map | tr A-Z a-z).reu $out/ || echo "NOCOPY coop $map" >> $log
done
cmp -s src/build/dume-menu.prg $out/dume.prg || echo "MENU DIFFERS" >> $log   # one menu in every image
python -c "import sys; sys.path.insert(0, 'tools'); import dume_release as r; from pathlib import Path; r.write_mgl(Path('$out/dume.mgl'), 'dume')"
git rev-parse --short HEAD > $out/VERSION
(cd $out && sha256sum *.reu *.prg *.mgl > SHA256SUMS)
echo DONE >> $log
