#!/bin/bash
# SPDX-License-Identifier: BSL-1.0
# run.sh <out dir> section:pair ...   (sections main, ln, ss; pairs L0-L3 or CTX1/CTX2/CRX1/CRX2)
# Extracts the boards in ../Pmod_DP_Main and ../Pmod_DP_TypeC (system Python with pcbnew), then per pair two
# openEMS runs (4 in parallel, 2 threads each): one to measure the P/N drive amplitude ratio, one with it balanced.
# OPENEMS_PY: Python with the openEMS / CSXCAD modules (default ~/opt/openEMS/venv/bin/python).
set -euo pipefail
E=$(cd $(dirname $0); pwd); H=$(dirname $E); D=$(realpath -m $1); shift; mkdir -p $D/cal
P=${OPENEMS_PY:-$HOME/opt/openEMS/venv/bin/python}
LF=$(for i in 0 1 2 3; do printf ",/L${i}P_F,/L${i}N_F,/L${i}P,/L${i}N"; done)
SS=$(for k in LNA LNB LNC LND CTX1 CTX2 CRX1 CRX2; do printf ",/${k}P,/${k}N"; done)
python3 $E/extract.py $H/Pmod_DP_Main/Pmod_DP_Main.kicad_pcb $D/geo_main.json --nets "GND,+3V3$LF" --ics J1,J2
python3 $E/extract.py $H/Pmod_DP_TypeC/Pmod_DP_TypeC.kicad_pcb $D/geo_typec.json --nets "GND,+3V3,/VBUS$LF$SS,/CC1,/CC2,/SBU1,/SBU2,/AMSEL,/POL,/EN" --ics J1,J2,U1
export E D P
printf '%s\n' "$@" | xargs -P 4 -I{} bash -c 'IFS=: read s p <<< "{}"; g=$D/geo_typec.json; [ $s = main ] && g=$D/geo_main.json
  nice $P $E/dp.py $g $s $p $D/cal/${s}_$p --threads 2 > $D/cal/${s}_$p.log 2>&1
  n=$($P $E/ratio.py $D/cal/${s}_$p)
  nice $P $E/dp.py $g $s $p $D/${s}_$p --threads 2 --nscale $n > $D/${s}_$p.log 2>&1; echo "done $s $p nscale $n"'
