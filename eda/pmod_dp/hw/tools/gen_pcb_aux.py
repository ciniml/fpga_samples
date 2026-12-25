#!/usr/bin/env python3
# SPDX-License-Identifier: BSL-1.0
# Copyright Kenta Ida 2026.
"""Generate Pmod_DP_AUX.kicad_pcb (placement only; circuitpnr routes it, tools/build.sh).

20.32 x 26 mm (one Pmod slot), 2 layers, GND pours on both. The FFC (J2,
vertical) is at the right, the wire header J3 (2x6, not fitted) at the left,
the AUX passives between them; the Pmod header (J1) is on the bottom edge.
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
    L.HIDE_REFS = set()
    L.REF_SIZE = 0.8
    L.init(NAME, layers=2)
    L.outline(W, H)
    px0, yt = (W - 12.7) / 2, H - 6.35
    place('J1', px0, yt, 90)
    # FFC (vertical, the same rotation as on the main boards) at the right, wire header J3 (2x6) at the left
    L.place_ffc('J2', 17.4, 8.4)
    place('J3', 3.0, 2.4, 0)
    # AUX passives in three columns between them
    cols = (9.2, 11.0, 12.8)
    rows = [3.4 + 2.05 * k for k in range(4)]
    order = (('R1', '+3V3'), ('R2', 'AUX_P_F'), ('R5', '+3V3'), ('C1', 'AUX_P'),
             ('R7', 'AUX_P'), ('C2', 'AUX_N'), ('R8', '+3V3'), ('R3', '+3V3'),
             ('R4', 'AUX_N_F'), ('R6', '+3V3'), ('C3', '+3V3'))
    for k, (ref, top) in enumerate(order):
        vpart(ref, cols[k // 4], rows[k % 4], top)
    # ground stitching (the pours on both layers)
    for x, y in ((14.3, 1.0), (19.6, 1.0), (14.3, 16.0), (19.6, 16.0), (8.4, 16.4), (1.0, 17.3),
                 (1.0, 22.0), (19.3, 22.0)):
        via(x, y, 'GND')
    # silkscreen (back)
    for k, t in enumerate(('Pmod DP AUX', 'Rev.A 2026-11-22', 'J1 1 AUX+ 7 AUX-', '2 HPD/INT 3 VBEN',
                           '4 SDA 10 SCL', '8 POL 9 EN')):
        L.silk(t, 12.6, 1.5 + 1.25 * k, layer=pcbnew.B_SilkS, size=0.8)
    for r in ('J1', 'J2'):
        L.clip_silk(L.FP[r], W, H)
    L.zone(pcbnew.F_Cu, 'GND', W, H)
    L.zone(pcbnew.B_Cu, 'GND', W, H)
    L.save()
    print('saved')


if __name__ == '__main__':
    main()
