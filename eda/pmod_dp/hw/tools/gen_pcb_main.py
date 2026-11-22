#!/usr/bin/env python3
# SPDX-License-Identifier: BSL-1.0
# Copyright Kenta Ida 2026.
"""Generate Pmod_DP_Main.kicad_pcb (placement + main link routing).

22.0 x 39.6 mm (Dock Pmod pitch 22.86), 4 layers (JLC04161H-7628: F.Cu /
In1.Cu GND / In2.Cu 3.3 V / B.Cu GND). The DisplayPort receptacle opens on
the top edge, the Pmod header J1 is on the bottom edge (centred).

Main link (F.Cu, W 0.25 / S 0.25 ~100 ohm differential, no vias): DP pads
(P / GND / N at 0.5 mm, the pair 1 mm apart) -> jog to the pair pitch ->
straight run (N bumps for the header skew) -> coupled fan-out to lanes 3 mm
apart -> caps -> shunts -> J1 (lanes.py). The DP GND pads go to vias above
the pad row (under the receptacle body).

Right of the lanes: CONFIG1/2 pull-downs right under their pads, the ESD
(AUX_P, AUX_N, HPD flow-through), HPD 100k / 10k, the DP_PWR polyfuse, M2
holes left and right of the straight run, and the FFC (J3, opening on the
right edge) in the right column. The low-speed nets are routed by
circuitpnr afterwards (tools/build.sh); this script writes the GND / 3.3 V
vias of every pad itself.
"""
import math
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import pcbnew  # noqa: E402

import pcblib as L  # noqa: E402
from pcblib import P, PN, place, track, via, pvia, plen, offset_polyline, bumps  # noqa: E402
from lanes import Lanes, SKEW_TARGET  # noqa: E402

NAME = 'Pmod_DP_Main'
W, H = 22.0, 39.6
W_L, S_L = 0.25, 0.25
PP = W_L + S_L
CX = W / 2                    # DP receptacle centre
Y_DP = 12.8                   # receptacle origin (front at the edge)
Y_PAD = Y_DP + 0.3667         # pad row centre (pads 12.07 .. 14.27)
Y_JOG = 14.45                 # pads -> pair pitch
Y_BUMP = 15.6                 # N bumps (skew) in the straight run
Y_FAN = 20.8                  # fan-out to the lanes
Y_CAP = 24.6
HOLES = ((2.5, 16.7), (19.5, 16.7))
LOW_SPEED = ['AUX_P', 'AUX_N', 'HPD', 'HPD_INT_N', 'CONFIG1', 'CONFIG2', 'DP_PWR', 'VCM']


def FP_PADS(ref, num):
    out = []
    for p in L.FP[ref].Pads():
        if p.GetNumber() == num:
            q = p.GetPosition()
            out.append((pcbnew.ToMM(q.x) - L.X0, pcbnew.ToMM(q.y) - L.Y0))
    return out


def strip_courtyard(fp):
    """remove the courtyard of an alternative footprint (fitted instead of another one in the same place)"""
    for g in list(fp.GraphicalItems()):
        if g.GetLayer() in (pcbnew.F_CrtYd, pcbnew.B_CrtYd):
            fp.Remove(g)
    fp.SetAllowMissingCourtyard(True)


def dp_x(n):
    return CX - 6.0 + 0.5 * n


def main():
    L.HIDE_REFS = {f'R{i}' for i in range(1, 17)} | {f'C{i}' for i in range(1, 9)}
    L.init(NAME)
    L.outline(W, H)
    lanes = Lanes(W, H, W_L, S_L, Y_CAP)
    lanes.place_j1()
    place('J2', CX, Y_DP, 180)

    lengths = {}
    for i in range(4):
        pn, nn_ = f'L{i}P', f'L{i}N'
        cpt, cnt = lanes.lane(i, pn, nn_)
        xc = dp_x(2 + 3 * i)               # the GND pad between P and N
        hp, hn = dp_x(1 + 3 * i), dp_x(3 + 3 * i)
        lx = lanes.lane_x[i]
        xp, xn = lx - PP / 2, lx + PP / 2
        p_a = [(hp, Y_PAD), (hp, Y_JOG), (xc - PP / 2, Y_JOG + (xc - PP / 2 - hp)), (xc - PP / 2, Y_FAN)]
        n_a = [(hn, Y_PAD), (hn, Y_JOG), (xc + PP / 2, Y_JOG + (hn - xc - PP / 2)), (xc + PP / 2, Y_FAN)]
        dx = lx - xc
        centre = [(xc, Y_FAN - 0.01), (xc, Y_FAN), (lx, Y_FAN + abs(dx)), (lx, Y_FAN + abs(dx) + 0.01)]
        p_b = offset_polyline(centre, -PP / 2)
        n_b = offset_polyline(centre, +PP / 2)
        yj_p = cpt[1] - (xp - cpt[0])
        yj_n = cnt[1] - (cnt[0] - xn)
        p_1 = p_a[:-1] + p_b[1:-1] + [(xp, yj_p), cpt]
        n_1 = n_a[:-1] + n_b[1:-1] + [(xn, yj_n), cnt]
        lp = plen(p_1) + lanes.len_pmod[i][0]
        ln0 = plen(n_1) + lanes.len_pmod[i][1]
        bp = bumps(xc + PP / 2, Y_BUMP if i < 3 else 16.75, SKEW_TARGET - (ln0 - lp), side=+1)
        assert bp[-1][1] < Y_FAN - 0.3, bp[-1]
        n_1 = n_1[:3] + bp + n_1[3:]
        ln_ = plen(n_1) + lanes.len_pmod[i][1]
        track(p_1, pn, W_L)
        track(n_1, nn_, W_L)
        lengths[i] = (lp, ln_)
        # GND pad between the pair: via above the pad row
        x, y = P('J2', str(2 + 3 * i))
        track([(x, y), (x, 11.6)], 'GND', 0.25)
        via(x, 11.6, 'GND')
    for i, (lp, ln_) in lengths.items():
        print(f'ML{i}: P {lp:.2f} mm, N {ln_:.2f} mm, N - P {ln_ - lp:+.2f}')
    for n in ('16', '19'):
        x, y = P('J2', n)
        track([(x, y), (x, 11.6)], 'GND', 0.25)
        via(x, 11.6, 'GND')

    # VCM (not fitted): bus on B.Cu along the via row; divider R17 / R18 / C9 in the left strip on an
    # F.Cu spine at x = 0.6
    yv = lanes.y_vcm
    xs = 0.6
    place('R17', 1.6, yv + 1.7, pin_target=('2', 1.6, yv + 2.7))      # +3V3 top, VCM bottom
    place('R18', 1.6, yv + 3.7, pin_target=('1', 1.6, yv + 2.7))      # VCM top, GND bottom
    place('C9', 1.6, yv + 5.7, pin_target=('1', 1.6, yv + 4.7))       # VCM top, GND bottom
    lanes.vcm_bus(xs, max(v[0] for v in lanes.vcm_vias))
    via(xs, yv, 'VCM')
    yc9 = PN('C9', 'VCM')[1]
    track([(xs, yv), (xs, yc9)], 'VCM', 0.25)
    for r in ('R17', 'R18', 'C9'):
        q = PN(r, 'VCM')
        track([(xs, q[1]), q], 'VCM', 0.25)
    pvia('R17', '+3V3', dx=0.75)
    pvia('R18', 'GND', dx=0.75)
    pvia('C9', 'GND', dx=0.75)

    # ---- right of the lanes ----
    # CONFIG1 pull-down under its pad, CONFIG2's below the ESD (circuitpnr routes CONFIG2)
    place('R21', 11.55, 15.4, pin_target=('1', 11.55, 14.8))
    pvia('R21', 'GND', dy=0.7)
    # ESD: AUX_P / AUX_N / HPD flow-through (channels at x - 1.0, - 0.5, + 0.5)
    place('U1', 13.55, 16.35, 90)
    a, b = P('U1', '3'), P('U1', '8')
    track([a, b], 'GND', 0.25)
    track([b, (13.55, 17.45)], 'GND', 0.25)
    via(13.55, 17.45, 'GND')
    place('R22', 11.9, 18.6, pin_target=('1', 11.9, 18.0))
    place('R20', 12.9, 18.6, pin_target=('1', 12.9, 18.0))      # HPD series
    place('R19', 13.9, 18.6, pin_target=('1', 13.9, 18.0))      # HPD pull-down
    pvia('R22', 'GND', dy=0.7)
    pvia('R19', 'GND', dy=0.7)
    place('F1', 16.05, 16.0, pin_target=('2', 16.05, 15.0))     # DP_PWR polyfuse
    pvia('F1', '+3V3', dy=1.0, size=L.VIA_P, w=0.4)
    # holes
    for k, (x, y) in enumerate(HOLES):
        place(f'H{k + 1}', x, y, 0)
    # FFC: opening on the right edge, pin 12 at the top
    yf = 25.3
    place('J3', W - 4.92 + 0.4, yf, 90)
    for n in ('1', '4', '6', '12'):
        x, y = P('J3', n)
        track([(x, y), (x - 0.9, y)], 'GND', 0.25)
        via(x - 0.9, y, 'GND')
    for p in FP_PADS('J3', 'MP'):
        track([p, (p[0] - 1.5, p[1])], 'GND', 0.4)
        via(p[0] - 1.5, p[1], 'GND', L.VIA_P)
    # 3.3 V decoupling at the left edge below H1
    place('C10', 1.3, 21.4, pin_target=('2', 1.3, 22.4))
    place('C11', 1.3, 24.0, pin_target=('2', 1.3, 25.0))
    pvia('C10', '+3V3', dx=1.0)
    pvia('C10', 'GND', dx=1.0)
    pvia('C11', '+3V3', dx=0.85)
    pvia('C11', 'GND', dx=0.85)
    # J4 (wire link, not fitted): the alternative to J3, under the FFC body between its tabs
    # (fit one or the other; no courtyard so that DRC accepts the overlap)
    j4 = place('J4', 20.6, yf - 2.54, 0)
    strip_courtyard(j4)

    # silkscreen
    L.silk('Pmod DisplayPort', W / 2, H - 9.0, layer=pcbnew.B_SilkS, size=1.0, thick=0.15)
    L.silk('main link (DP) Rev.A', W / 2, H - 7.6, layer=pcbnew.B_SilkS, size=0.8)
    L.silk('2026-11-22 Kenta Ida (@ciniml)', W / 2, H - 6.4, layer=pcbnew.B_SilkS, size=0.8)
    L.zone(pcbnew.In1_Cu, 'GND', W, H)
    L.zone(pcbnew.In2_Cu, '+3V3', W, H)
    L.zone(pcbnew.B_Cu, 'GND', W, H)
    L.save()
    print('saved')


if __name__ == '__main__':
    main()
