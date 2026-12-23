#!/bin/bash
# Builds the whole Dume package into pkg/: the menu, dume.prg, the 36 single-player
# images (dume-e1m1.reu ..., and E1M1 again as dume.reu, for the MiSTer launcher) and the co-op images (COOP_LEVELS, DUME_NET).
set -u
cd "$(dirname "$0")/.."
export MSYS_NO_PATHCONV=1 DUME_WAD=D:/Repos/Dume/src/freedoom/freedoom1.wad
unset DUME_DIR DUME_RELAY DUME_COOP VICX_DEMO_DEFS DUME_MENU_DEBUG
out=pkg; log=pkg/build.log; : > $log
for e in 1 2 3 4; do for m in 1 2 3 4 5 6 7 8 9; do [ $e$m = 11 ] && continue
  map=E${e}M${m}
  DUME_MAP=$map python src/build.py >> $log 2>&1 || echo "FAIL $map" >> $log
  cp src/build/dume-$(echo $map | tr A-Z a-z).reu $out/ || echo "NOCOPY $map" >> $log
done; done
for map in $(python -c "import sys; sys.path.insert(0, 'tools'); import dume_conv; print(' '.join(dume_conv.coop_levels()))"); do
  DUME_MAP=$map DUME_COOP=1 VICX_DEMO_DEFS=DUME_NET python src/build.py >> $log 2>&1 || echo "FAIL coop $map" >> $log
  cp src/build/dume-mp-$(echo $map | tr A-Z a-z).reu $out/ || echo "NOCOPY coop $map" >> $log
done
DUME_MAP=E1M1 python src/build.py >> $log 2>&1 || echo "FAIL E1M1" >> $log   # last: build/dume.reu is E1M1
cp src/build/dume-e1m1.reu $out/ || echo "NOCOPY E1M1" >> $log
cp src/build/dume.reu src/build/dume.prg src/build/dume-menu.prg $out/
git rev-parse --short HEAD > $out/VERSION
(cd $out && sha256sum *.reu *.prg > SHA256SUMS)
echo DONE >> $log
