#!/bin/bash
# SPDX-License-Identifier: BSL-1.0
# Build / check the Pmod DisplayPort boards and write their fabrication outputs.
#
#   tools/build.sh [--regen] [Pmod_DP_Main|Pmod_DP_TypeC|Pmod_DP_AUX ...]   (default: all three)
#
# --regen: regenerate the schematics (tools/gen_sch.py) and the boards (tools/gen_pcb_*.py: placement
# and the hand-routed high-speed lines), route the remaining nets with circuitpnr (tools/route.py) and
# place the reference designators (cpnr labels). Without it the KiCad files are checked and exported as
# they are (once a board is edited in KiCad, the KiCad file is the master and --regen would discard it).
#
# Checks: ERC, DRC with schematic parity and refilled zones, DRC of the saved fills (zones are refilled
# and saved before the export, the Gerbers plot the saved fills) (library-table warnings ignored: headless
# kicad-cli has no global tables), cpnr label-check. Outputs in <board>/fab: Gerbers + drill zip, BOM,
# placement, JLC BOM / CPL (fab/jlc), schematic PDF, board renders.
set -euo pipefail
HW="$(cd "$(dirname "$0")/.." && pwd)"
export TMPDIR=${TMPDIR:-/tmp}
CPNR=${CPNR:-$HOME/repos/circuitpnr/target/release/cpnr}
PARTS_LEDGER=${PARTS_LEDGER:-$HOME/.cargo/bin/parts-ledger}
REGEN=0
if [ "${1:-}" = "--regen" ]; then REGEN=1; shift; fi
BOARDS=("$@")
[ ${#BOARDS[@]} -eq 0 ] && BOARDS=(Pmod_DP_Main Pmod_DP_TypeC Pmod_DP_AUX)
declare -A GEN=([Pmod_DP_Main]=gen_pcb_main.py [Pmod_DP_TypeC]=gen_pcb_typec.py [Pmod_DP_AUX]=gen_pcb_aux.py)
# reference labels placed by hand, never moved by cpnr labels
# (AUX R8: its leader runs over the refilled F.Cu pour, which cpnr label-check flags; silkscreen only)
declare -A KEEP=([Pmod_DP_Main]='"U1"' [Pmod_DP_TypeC]='"U2"' [Pmod_DP_AUX]='"R8"')
declare -A LAYERS=([Pmod_DP_Main]=4 [Pmod_DP_TypeC]=4 [Pmod_DP_AUX]=2)

# true if the cpnr label-check report has findings other than on the labels placed by hand
label_findings() {
    python3 -c 'import json, sys; keep = json.loads("[" + sys.argv[2] + "]")
v = [f for f in json.load(open(sys.argv[1])).get("violations", []) if f.get("ref") not in keep]
sys.exit(0 if v else 1)' "$1" "$2"
}

[ $REGEN = 1 ] && python3 "$HW/tools/gen_sch.py"
for N in "${BOARDS[@]}"; do
    echo "=== $N"
    cd "$HW/$N"
    if [ $REGEN = 1 ]; then
        python3 "$HW/tools/${GEN[$N]}" 2>&1 | grep -v 'assert' || true
        python3 "$HW/tools/route.py" "$N" | grep -E 'routed|Error|attempt' || true
        # reference designators: cpnr labels, then trim_leaders.py; the result varies from run to run,
        # so repeat until both cpnr label-check and the silk rules of KiCad DRC are clean
        for i in 1 2 3 4 5 6 7 8; do
            "$CPNR" labels --params '{"all":true,"pad_clip":0,"via_clip":0,"min_text_height":0.8,"edge_clearance":0.5,"keep":['"${KEEP[$N]}"']}' -o $TMPDIR/$N.labels.kicad_pcb $N.kicad_pcb >/dev/null
            cp $TMPDIR/$N.labels.kicad_pcb $N.kicad_pcb
            python3 "$HW/tools/trim_leaders.py" $N.kicad_pcb 2>&1 | grep -v 'assert\|trim_leaders' || true
            kicad-cli pcb drc --severity-all -o $TMPDIR/$N.silk.rpt $N.kicad_pcb >/dev/null
            "$CPNR" label-check $N.kicad_pcb > $TMPDIR/$N.lc.json || true
            if ! label_findings $TMPDIR/$N.lc.json "${KEEP[$N]}" && ! grep -q '^\[silk' $TMPDIR/$N.silk.rpt; then
                echo "labels: pass $i clean"; break
            fi
        done
    fi
    mkdir -p fab/gerber
    # the Gerbers plot the fills stored in the file (DRC --refill-zones does not save them): refill and save
    # first, and check the saved fills with a DRC that does not refill
    python3 "$HW/tools/refill_zones.py" $N.kicad_pcb
    "$CPNR" label-check $N.kicad_pcb > fab/label_check.json || true
    kicad-cli sch erc --severity-all -o fab/erc.rpt $N.kicad_sch >/dev/null
    kicad-cli pcb drc --schematic-parity --refill-zones --severity-all -o fab/drc.rpt $N.kicad_pcb >/dev/null
    kicad-cli pcb drc --severity-error -o fab/drc_saved_fills.rpt $N.kicad_pcb >/dev/null
    fail=0
    for f in fab/erc.rpt fab/drc.rpt fab/drc_saved_fills.rpt; do
        if grep '^\[' "$f" | grep -qv 'lib_symbol_issues\|footprint_link_issues\|lib_footprint_issues'; then
            echo "== $N/$f:"; grep '^\[' "$f" | grep -v 'lib_symbol_issues\|footprint_link_issues\|lib_footprint_issues' | sort | uniq -c
            fail=1
        fi
    done
    if label_findings fab/label_check.json "${KEEP[$N]}"; then echo "== $N/fab/label_check.json has findings"; fail=1; fi
    grep -h 'unconnected\|parity' fab/drc.rpt || true
    if [ $fail = 1 ]; then echo "$N: checks failed"; exit 1; fi
    rm -f fab/gerber/*
    if [ ${LAYERS[$N]} = 4 ]; then L=F.Cu,In1.Cu,In2.Cu,B.Cu; else L=F.Cu,B.Cu; fi
    # Gerbers, drill and placement all relative to the drill / place origin (board lower-left corner),
    # so that JLCPCB lines the CPL up with the board
    kicad-cli pcb export gerbers --layers $L,F.Paste,F.Silkscreen,B.Silkscreen,F.Mask,B.Mask,Edge.Cuts \
        --subtract-soldermask --no-x2 --check-zones --use-drill-file-origin -o fab/gerber/ $N.kicad_pcb >/dev/null
    kicad-cli pcb export drill --format excellon --excellon-separate-th --drill-origin plot -o fab/gerber/ $N.kicad_pcb >/dev/null
    (cd fab/gerber && rm -f ../${N}_gerber.zip && zip -q ../${N}_gerber.zip *)
    # the zip against a refilled copy of the board, layer by layer (stale / missing copper, bridges, drills)
    if ! "$PARTS_LEDGER" queue gerber-check --zip fab/${N}_gerber.zip --pcb $N.kicad_pcb --out $TMPDIR/$N.gerber-check >/dev/null; then
        echo "$N: gerber check failed (images in $TMPDIR/$N.gerber-check)"; exit 1
    fi
    kicad-cli pcb export pos --side front --format csv --units mm --use-drill-file-origin -o fab/${N}_pos.csv $N.kicad_pcb >/dev/null
    kicad-cli sch export bom --fields 'Reference,Value,Footprint,${QUANTITY},LCSC,MPN,Description' \
        --group-by Value,Footprint --exclude-dnp -o fab/${N}_bom.csv $N.kicad_sch >/dev/null
    kicad-cli sch export bom --fields 'Reference,Value,Footprint,${QUANTITY},LCSC,MPN' \
        --group-by Value,Footprint,LCSC --exclude-dnp -o fab/${N}_bom_full.csv $N.kicad_sch >/dev/null
    python3 "$HW/tools/jlc_files.py" $N fab
    kicad-cli sch export pdf -o fab/${N}_schematic.pdf $N.kicad_sch >/dev/null
    kicad-cli pcb render --side top --width 1600 --height 1200 --perspective --rotate "-35,0,20" --zoom 1.1 \
        -o fab/${N}_3d.png $N.kicad_pcb >/dev/null
    kicad-cli pcb render --side top --width 1200 --height 1200 -o fab/${N}_top.png $N.kicad_pcb >/dev/null
    kicad-cli pcb render --side bottom --width 1200 --height 1200 -o fab/${N}_bottom.png $N.kicad_pcb >/dev/null
    echo "$N: OK"
done
