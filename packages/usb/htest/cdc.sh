#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="${1:-/tmp/usb2_cdc}"
rm -rf "$OUT" && mkdir -p "$OUT/b" "$OUT/ws"

if [ -z "${XR_REPOS:-}" ]; then
  for cand in "$(cd "$ROOT/../../.." && pwd)" /tmp/ws "${GITHUB_WORKSPACE:-}/.." "$HOME/xr/repos"; do
    if [ -d "$cand/xrabi" ]; then XR_REPOS="$cand"; break; fi
  done
fi
WS_SRC="${XR_REPOS:-$(cd "$ROOT/../../.." && pwd)}"
for dep in xrabi xrchan xrmath xrtrust amba xrphy; do
  [ -d "$WS_SRC/$dep" ] && ln -s "$WS_SRC/$dep" "$OUT/ws/$dep"
done
ln -s "$ROOT" "$OUT/ws/usb"

if [ -x /home/heke/xr/xirang/.venv/bin/python ]; then
  /home/heke/xr/xirang/.venv/bin/python -m xirang.cli -p "$OUT/ws" gen usb -o "$OUT/gen" >/dev/null
elif command -v xirang >/dev/null 2>&1; then
  xirang -p "$OUT/ws" gen usb -o "$OUT/gen" >/dev/null
else
  "${XR_PY:-python3}" -m xirang.cli -p "$OUT/ws" gen usb -o "$OUT/gen" >/dev/null
fi

bsc +RTS -K512m -RTS -sim -u -bdir "$OUT/b" -simdir "$OUT/b"   -p "+:$OUT/gen/hwsrc:$ROOT/hwsrc:$ROOT/htest:$OUT/ws/xrabi/hwsrc"   -g mkUsb2CdcTb "$ROOT/htest/Usb2CdcTb.bsv"
bsc +RTS -K512m -RTS -sim -bdir "$OUT/b" -simdir "$OUT/b"   -e mkUsb2CdcTb -o "$OUT/sim_cdc"
"$OUT/sim_cdc" | tee "$OUT/sim.log"
grep -q "PASS usb2_cdc" "$OUT/sim.log"
