#!/usr/bin/env python3
# SPDX-License-Identifier: BSL-1.0
# Copyright Kenta Ida 2026.
"""Generate Pmod_DP_AUX.kicad_pcb (placement only; circuitpnr routes it, tools/build.sh).

20.32 x 26 mm (one Pmod slot), 2 layers, GND pours on both. The FFC (J2)
opens on the top edge, the Pmod header (J1) is on the bottom edge. The wire
header J3 (2x6, not fitted) sits across the board below the FFC, the AUX
passives in two rows above the Pmod header.
"""
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import pcbnew  # noqa: E402

import pcblib as L  # noqa: E402
from pcblib import P, PN, place, track, via, pvia  # noqa: E402

NAME = 'Pmod_DP_AUX'
W, H = 20.32, 26.0


def vpart(ref, x, y, top_net):
    place(ref, x, y, pin_target=(L.pad_of(ref, top_net), x, y - 1))


def main():
    L.init(NAME, layers=2)
    L.outline(W, H)
    px0, yt = (W - 12.7) / 2, H - 6.35
    place('J1', px0, yt, 90)
    place('J2', W / 2, 4.62, 180)             # opening on the top edge
    place('J3', W / 2 - 6.35, 12.15, 90)       # 2x6 across (pins 1 / 2 at the left end)
    # FFC ground pins: short stubs down to vias (staggered), the mounting tabs to vias beside them
    for n, dy in (('1', 1.4), ('4', 1.4), ('6', 1.4), ('12', 1.4)):
        x, y = P('J2', n)
        track([(x, y), (x, y + dy)], 'GND', 0.2)
        via(x, y + dy, 'GND')
    for p in L.FP['J2'].Pads():
        if p.GetNumber() == 'MP':
            q = p.GetPosition()
            x, y = pcbnew.ToMM(q.x) - L.X0, pcbnew.ToMM(q.y) - L.Y0
            track([(x, y), (x, y + 1.6)], 'GND', 0.4)
            via(x, y + 1.6, 'GND', L.VIA_P)
    # AUX passives: P (R1 R2 R5 C1) left, N (R3 R4 R6 C2) right, line side R7 R8, C3
    y1, y2 = 15.05, 16.95
    xs = [4.2 + 1.25 * k for k in range(9)]
    for ref, x, top in (('R1', xs[0], '+3V3'), ('R2', xs[1], 'AUX_P_F'), ('R5', xs[2], '+3V3'), ('C1', xs[3], 'AUX_P'),
                        ('R7', xs[4], 'AUX_P'),
                        ('C2', xs[5], 'AUX_N'), ('R8', xs[6], '+3V3'), ('R3', xs[7], '+3V3'), ('R4', xs[8], 'AUX_N_F')):
        vpart(ref, x, y1, top)
    vpart('R6', xs[8] + 1.25, y1, '+3V3')
    vpart('C3', xs[8] + 2.5, y1, '+3V3')
    # ground stitching (the pours on both layers)
    for x, y in ((1.3, 3.0), (19.0, 3.0), (1.3, 9.0), (19.0, 9.0), (1.3, 15.5), (19.0, 15.5), (2.5, 17.3),
                 (10.16, 17.3), (17.8, 17.3), (1.3, 22.0), (19.0, 22.0)):
        via(x, y, 'GND')
    # silkscreen (back)
    L.silk('Pmod DisplayPort AUX Rev.A', W / 2, 9.5, layer=pcbnew.B_SilkS, size=0.8)
    L.silk('2026-11-22 Kenta Ida (@ciniml)', W / 2, 10.7, layer=pcbnew.B_SilkS, size=0.7, thick=0.1)
    L.silk('J1 1 AUX+ 7 AUX- 2 HPD/INT 3 VBUS_EN', W / 2, 13.6, layer=pcbnew.B_SilkS, size=0.6, thick=0.1)
    L.silk('4 SDA 10 SCL 8 POL 9 EN', W / 2, 14.5, layer=pcbnew.B_SilkS, size=0.6, thick=0.1)
    L.zone(pcbnew.F_Cu, 'GND', W, H)
    L.zone(pcbnew.B_Cu, 'GND', W, H)
    L.save()
    print('saved')


if __name__ == '__main__':
    main()
