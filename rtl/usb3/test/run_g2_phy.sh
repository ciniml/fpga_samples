#!/bin/sh
# SPDX-License-Identifier: BSL-1.0
# Copyright Kenta Ida 2026.
# Soft USB 3.2 Gen2 PHY datapath test (tb_usb3_g2_phy.sv) with Verilator; run `veryl build` in rtl/usb3 first.
# Usage: test/run_g2_phy.sh [work dir]   (several bit offsets, inversion and input gaps)
set -e
cd "$(dirname "$0")/.."
W=${1:-${TMPDIR:-/tmp}/usb3_g2_phy_test}
mkdir -p "$W"
for cfg in "37 0 10" "0 1 0" "131 0 25" "66 1 5" "3 0 40"; do
    set -- $cfg
    verilator --binary --timing --timescale-override 1ns/1ps -Wno-fatal -Wno-lint -Wno-style --top-module tb_usb3_g2_phy \
        -GOFS=$1 -GINV=$2 -GGAP=$3 --Mdir "$W/obj_$1_$2_$3" \
        usb3_g2_phy_tx.sv usb3_g2_phy_rx.sv test/tb_usb3_g2_phy.sv >"$W/build_$1_$2_$3.log" 2>&1 \
        || { tail -20 "$W/build_$1_$2_$3.log"; exit 1; }
    "$W/obj_$1_$2_$3/Vtb_usb3_g2_phy" | grep -v '^- '
done
