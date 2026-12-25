#!/usr/bin/env python3
# SPDX-License-Identifier: BSL-1.0
# Copyright Kenta Ida 2026.
"""Generate Pmod_DP_TypeC.kicad_pcb (placement + high-speed routing; circuitpnr routes the rest).

22.0 x H mm, 4 layers (JLC04161H-7628): F.Cu / In1.Cu GND / In2.Cu power
(3.3 V, with a VBUS island under the USB-C receptacle) / B.Cu. The USB-C
receptacle J2 (alt mode) and the 5 V input J3 open on the top edge, the Pmod
header J1 is on the bottom edge (centred).

High speed (W 0.25 / S 0.25 ~100 ohm differential; J2 -> U1 at 0.55 mm pitch W 0.27):
- J2 -> HD3SS460 (U1, rot 270: C side on top, Ln side at the bottom). At U1
  the order is CRX2 N P | AMSEL | CTX2 N P | CTX1 N P | POL | CRX1 N P.
  CRX2N and CTX1 run on F.Cu; CRX2P hops over CRX2N on B.Cu; the B-row
  pairs (CTX2, CRX1) drop to B.Cu under the receptacle body and come back
  up above U1 (CTX2 N crosses over P's via on F.Cu under the body, which
  puts N left of P as U1 needs). The lines spread to 0.55 mm above U1 so
  that the AMSEL / POL vias fit between them, then jog into the pins.
- U1 Ln side -> caps -> shunts -> J1 (lanes.py, mirrored: P right of N,
  the order of the HD3SS460 pins; N passes left of the row-1 pins).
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

NAME = 'Pmod_DP_TypeC'
W = 22.0
W_L, S_L = 0.25, 0.25                # 100 ohm (2D, with solder mask)
PP = W_L + S_L
Y_CAP = 35.0
H = Y_CAP + 14.95
J2X, J2Y = 5.4, 4.325                # receptacle (rot 180, PCB edge line at the top edge)
J3X, J3Y = 16.6, 3.9
U1X, U1Y = 5.6, 16.8
Y_S = 13.6                           # spread row above U1
SPREAD = {'CRX2N': 3.28, 'CRX2P': 3.83, 'AMSEL': 4.40, 'CTX2N': 4.97, 'CTX2P': 5.52, 'CTX1N': 6.07,
          'CTX1P': 6.62, 'POL': 7.20, 'CRX1N': 7.77, 'CRX1P': 8.32}
B = pcbnew.B_Cu
F = pcbnew.F_Cu
LEN = {}
VIA_XS = (0.3, 0.15)                 # between the receptacle's pad rows
NETS_J2 = {'B5': 'CC2', 'B8': 'SBU2', 'B4': 'VBUS', 'B9': 'VBUS'}


def T(pts, netname, layer=F, w=W_L):
    track(pts, netname, w, layer)


def into_pin(netname, y_from):
    """from the spread line at y_from down, 45 degree jog onto the U1 pin, into the pad"""
    pin = PN('U1', netname)
    xs = SPREAD[netname]
    d = pin[0] - xs
    pts = [(xs, y_from), (xs, Y_S), (pin[0], Y_S + abs(d)), pin]
    return pts


W_JOG = 0.2


def T_pin(pts, netname, layer=F):
    """a line ending in into_pin(): full width down to Y_S, the jog into the pin at W_JOG"""
    k = max(i for i, q in enumerate(pts) if abs(q[1] - Y_S) < 1e-6)
    xs = pts[k][0]
    yn = Y_S - 0.4
    head = [q for q in pts[:k] if q[1] < yn - 1e-6] + [(xs, yn)]
    T(head, netname, layer)
    T([(xs, yn)] + pts[k:], netname, layer, w=W_JOG)


SP = 0.55                            # pair pitch from J2 to U1 (the spread pitch)
D_XV = 0.15                          # via to the X (VIA_XS)


def x_cross(xl, xr, yc):
    """P / N swap in an X centred at yc, downwards, both lines at 45 degrees (crossing at right angles):
    `f` goes from xr above to xl below on F.Cu; `b` goes from xl above to xr below on B.Cu, with vias
    D_XV above / below the X (vt, vb)"""
    h = (xr - xl) / 2
    y0, y1 = yc - h, yc + h
    vt, vb = (xl, y0 - D_XV), (xr, y1 + D_XV)
    return dict(f=[(xr, y0), (xl, y1)], b=[vt, (xl, y0), (xr, y1), vb], vt=vt, vb=vb)


def ss_routes():
    j = {n: PN('J2', n) for n in ('CRX2P', 'CRX2N', 'CTX1P', 'CTX1N', 'CTX2P', 'CTX2N', 'CRX1P', 'CRX1N')}
    # ---- CRX2: P / N swap places between J2 (P left) and U1 (N left). Up from U1 the pair runs 45 degrees
    # up-left, then P crosses under N on B.Cu (two vias): an X, both lines at 45 degrees
    xl, xr = 3.175 - SP / 2, 3.175 + SP / 2
    X = x_cross(xl, xr, 10.0)
    lower = [(3.175, X['f'][1][1]), (3.175, 12.4), (3.555, 12.78), (3.555, Y_S - 0.2)]   # centreline
    lo_n, lo_p = offset_polyline(lower, -SP / 2), offset_polyline(lower, +SP / 2)   # N left below the X
    a, b = j['CRX2N'], j['CRX2P']
    n_pts = [a, (a[0], 7.9), (xr, 7.9 + abs(xr - a[0]))] + X['f'] + lo_n[1:-1] + into_pin('CRX2N', lo_n[-2][1])[1:]
    p_top = [b, (b[0], 7.9), (xl, 7.9 + abs(xl - b[0])), X['vt']]
    p_bot = [X['vb']] + lo_p[1:-1] + into_pin('CRX2P', lo_p[-2][1])[1:]
    T_pin(n_pts, 'CRX2N')
    T(p_top, 'CRX2P'); via(*X['vt'], 'CRX2P', VIA_XS)
    T(X['b'], 'CRX2P', B); via(*X['vb'], 'CRX2P', VIA_XS)
    T_pin(p_bot, 'CRX2P')
    LEN['CRX2N'], LEN['CRX2P'] = n_pts, p_top + X['b'][1:] + p_bot[1:]
    # ---- CTX1: F.Cu, coupled: straight down past the A row, then 45 degrees to the spread lines
    cx0 = (j['CTX1N'][0] + j['CTX1P'][0]) / 2
    cx1 = (SPREAD['CTX1N'] + SPREAD['CTX1P']) / 2
    yd = 10.4
    c = [(cx0, 7.9), (cx0, yd), (cx1, yd + (cx0 - cx1)), (cx1, Y_S - 0.2)]
    pn_ = offset_polyline(c, -0.275)        # left = N (the spread pitch)
    pp_ = offset_polyline(c, +0.275)
    n_pts = [j['CTX1N']] + pn_[1:-1] + into_pin('CTX1N', pn_[-2][1])[1:]
    p_pts = [j['CTX1P']] + pp_[1:-1] + into_pin('CTX1P', pp_[-2][1])[1:]
    T_pin(n_pts, 'CTX1N'); T_pin(p_pts, 'CTX1P')
    LEN['CTX1N'], LEN['CTX1P'] = n_pts, p_pts
    # ---- B row: the receptacle keeps the area in front of the B row free of copper, so the B-row
    # pins drop to B.Cu through small vias (0.3 / 0.15) centred between the two pad rows
    YV = (P('J2', 'B2')[1] + P('J2', 'A2')[1]) / 2
    # CTX2: B.Cu P left / N right, shifted right to the spread positions, then the same X as CRX2: N comes
    # up to F.Cu just before it, P just after it (P under N on B.Cu)
    a, b = j['CTX2P'], j['CTX2N']
    vp, vn = (a[0], YV), (b[0], YV)
    xl, xr = SPREAD['CTX2N'], SPREAD['CTX2P']
    cx0, cx1 = (vp[0] + vn[0]) / 2, (xl + xr) / 2
    yc = 11.3
    c = [(cx0, YV), (cx0, 8.1), (cx1, 8.1 + (cx1 - cx0)), (cx1, yc - SP / 2 - D_XV)]
    po, no = offset_polyline(c, -SP / 2), offset_polyline(c, +SP / 2)
    # N (xr above) up to F.Cu before the X and over it on F.Cu; P under it on B.Cu, up after it
    X = x_cross(xl, xr, yc)
    vn_up = (xr, X['vt'][1])
    nb = [vn] + no[1:-1] + [vn_up]
    pb = [vp] + po[1:-1] + X['b'][1:]
    T([a, vp], 'CTX2P'); via(*vp, 'CTX2P', VIA_XS); T(pb, 'CTX2P', B); via(*X['vb'], 'CTX2P', VIA_XS)
    T([b, vn], 'CTX2N'); via(*vn, 'CTX2N', VIA_XS); T(nb, 'CTX2N', B); via(*vn_up, 'CTX2N', VIA_XS)
    n_f = [vn_up] + X['f']
    p3, n3 = into_pin('CTX2P', X['vb'][1]), into_pin('CTX2N', X['f'][1][1])
    T_pin(p3, 'CTX2P'); T_pin(n_f + n3[1:], 'CTX2N')
    LEN['CTX2P'] = [a] + pb + p3[1:]
    LEN['CTX2N'] = [b] + nb + n_f[1:] + n3[1:]
    # CRX1: B.Cu straight down under the A row, up right of CTX1
    a, b = j['CRX1P'], j['CRX1N']
    vp, vn = (a[0], YV), (b[0], YV)
    upn, upp = (SPREAD['CRX1N'], 12.2), (SPREAD['CRX1P'], 12.8)
    cx0, cx1 = (vp[0] + vn[0]) / 2, (upn[0] + upp[0]) / 2
    c = [(cx0, YV), (cx0, 9.0), (cx1, 9.0 + (cx1 - cx0)), (cx1, 12.0)]
    po, no = offset_polyline(c, +0.275), offset_polyline(c, -0.275)
    nb = [vn] + no[1:-1] + [upn]
    pb = [vp] + po[1:-1] + [upp]
    T([a, vp], 'CRX1P'); via(*vp, 'CRX1P', VIA_XS); T(pb, 'CRX1P', B); via(*upp, 'CRX1P')
    T([b, vn], 'CRX1N'); via(*vn, 'CRX1N', VIA_XS); T(nb, 'CRX1N', B); via(*upn, 'CRX1N')
    p3, n3 = into_pin('CRX1P', upp[1]), into_pin('CRX1N', upn[1])
    T_pin(p3, 'CRX1P'); T_pin(n3, 'CRX1N')
    LEN['CRX1P'] = [a] + pb + p3[1:]
    LEN['CRX1N'] = [b] + nb + n3[1:]
    # low-speed B-row pins (CC2, SBU2) and VBUS: small vias between the rows; SBU1 / CC1 below the A row
    a9 = P('J2', 'A9')
    T([a9, (a9[0], a9[1] - 0.35), (P('J2', 'B4')[0], YV)], 'VBUS', w=0.15)
    for n in ('B5', 'B8', 'B4', 'B9'):
        x, y = P('J2', n)
        T([(x, y), (x, YV)], NETS_J2[n], w=0.2)
        via(x, YV, NETS_J2[n], VIA_XS)
    x, y = P('J2', 'A8')
    T([(x, y), (x, 11.0)], 'SBU1', w=0.2)
    via(x, 11.0, 'SBU1', VIA_XS)
    x, y = P('J2', 'A5')
    T([(x, y), (x, 9.0)], 'CC1', w=0.2)
    via(x, 9.0, 'CC1')
    # AMSEL / POL: up from the pin, jog with the neighbours onto the spread position, via
    for netn, y in (('AMSEL', 12.6), ('POL', 12.9)):
        x = SPREAD[netn]
        pin = PN('U1', netn)
        T([pin, (pin[0], Y_S + abs(x - pin[0])), (x, Y_S), (x, y)], netn, w=0.15)
        via(x, y, netn)
    for k in ('CRX2', 'CTX1', 'CTX2', 'CRX1'):
        lp, ln_ = plen(LEN[k + 'P']), plen(LEN[k + 'N'])
        print(f'{k}: P {lp:.2f} N {ln_:.2f} (P - N {lp - ln_:+.2f})')


LN = 'ABCD'
Y_F0 = {3: 19.3, 2: 20.5, 1: 21.7, 0: 22.9}     # start of each pair's fan-out (D first, so that gaps open)
Y_BUMP0 = 25.0


def lane_routes(lanes):
    """U1 Ln pins -> fan-out -> straight run (N bumps) -> caps; lanes.lane() did caps -> J1"""
    for i in range(4):
        pn, nnet = f'LN{LN[i]}P', f'LN{LN[i]}N'
        cpt, cnt = lanes.lane(i, pn, nnet)
        up, un = PN('U1', pn), PN('U1', nnet)
        xc = (up[0] + un[0]) / 2
        lx = lanes.lane_x[i]
        xp, xn = lx + PP / 2, lx - PP / 2          # mirrored: P right
        y0 = Y_F0[i]
        cen = [(xc, y0 - 0.01), (xc, y0), (lx, y0 + (lx - xc)), (lx, y0 + (lx - xc) + 0.01)]
        pb, nb = offset_polyline(cen, +PP / 2), offset_polyline(cen, -PP / 2)
        yj_p = cpt[1] - abs(cpt[0] - xp)
        yj_n = cnt[1] - abs(cnt[0] - xn)
        p1 = [up, (up[0], y0 - 0.3), (pb[1][0], y0 - 0.3 + abs(pb[1][0] - up[0]))] if False else [up, (pb[1][0], up[1] + 0.45)]
        p1 = [up] + [(pb[1][0], max(up[1] + 0.45, pb[1][1] - 0.3))] + pb[1:-1] + [(xp, yj_p), cpt]
        n1 = [un] + [(nb[1][0], max(un[1] + 0.45, nb[1][1] - 0.3))] + nb[1:-1] + [(xn, yj_n), cnt]
        lp = plen(p1) + lanes.len_pmod[i][0]
        ln0 = plen(n1) + lanes.len_pmod[i][1]
        extra = SKEW_TARGET - (ln0 - lp)
        k = len(n1) - 2                 # insert the bumps before the jog into the cap
        bp = bumps(xn, max(Y_BUMP0, n1[k - 1][1] + 0.3), extra, hmax=0.5, side=-1, even=True)
        assert not bp or bp[-1][1] < yj_n - 0.2, (i, bp[-1], yj_n)
        n1 = n1[:k] + bp + n1[k:]
        ln_ = plen(n1) + lanes.len_pmod[i][1]
        T(p1, pn)
        T(n1, nnet)
        print(f'ML{i} (Ln{LN[i]}): P {lp:.2f} N {ln_:.2f} N - P {ln_ - lp:+.2f}')




def pads(ref, num):
    out = []
    for p in L.FP[ref].Pads():
        if p.GetNumber() == num:
            q = p.GetPosition()
            out.append((pcbnew.ToMM(q.x) - L.X0, pcbnew.ToMM(q.y) - L.Y0))
    return out


def vpart(ref, x, y, top_net, rot=None):
    if rot is not None:
        return place(ref, x, y, rot)
    return place(ref, x, y, pin_target=(L.pad_of(ref, top_net), x, y - 1))


def main():
    L.HIDE_REFS = {f'R{i}' for i in range(1, 19)} | {f'C{i}' for i in range(1, 10)}
    L.REF_SIZE = 0.8
    L.HIDE_REFS |= {'R25', 'R26', 'R27', 'R29', 'R30', 'R32', 'U4'}     # no room in the power section (Fab layer only)
    L.init(NAME)
    L.outline(W, H)
    place('J2', J2X, J2Y, 180)
    place('J3', J3X, J3Y, 180)
    place('U1', U1X, U1Y, 270)
    ss_routes()
    lanes = Lanes(W, H, W_L, S_L, Y_CAP, mirror=True)
    lanes.place_j1()
    lane_routes(lanes)
    # VCM (not fitted): B.Cu bus, divider in the left strip
    yv = lanes.y_vcm
    xs = 0.6
    place('R17', 1.6, yv + 1.7, pin_target=('2', 1.6, yv + 2.7))
    place('R18', 1.6, yv + 3.7, pin_target=('1', 1.6, yv + 2.7))
    place('C9', 1.6, yv + 5.7, pin_target=('1', 1.6, yv + 4.7))
    lanes.vcm_bus(xs, yv)
    yc9 = PN('C9', 'VCM')[1]
    track([(xs, yv), (xs, yc9)], 'VCM', 0.25)
    for r in ('R17', 'R18', 'C9'):
        q = PN(r, 'VCM')
        track([(xs, q[1]), q], 'VCM', 0.25)
    pvia('R17', '+3V3', dx=0.75)
    pvia('R18', 'GND', dx=0.75)
    pvia('C9', 'GND', dx=0.75)

    # ---- U1: thermal pad vias, EN / VCC vias between the diverging pairs, decoupling
    for x, y, _ in [(p[0], p[1], 0) for p in pads('U1', '29')]:
        pass
    for dx in (-1.35, 0.0, 1.35):
        via(U1X + dx, U1Y, 'GND')
    en = PN('U1', 'EN')
    T([en, (en[0], 21.9), (4.55, 22.1), (4.55, 22.4)], 'EN', w=0.15)
    via(4.55, 22.4, 'EN')
    vc = PN('U1', '+3V3')
    T([vc, (vc[0], 19.55), (7.25, 19.95), (7.25, 20.25)], '+3V3', w=0.25)
    via(7.25, 20.25, '+3V3')
    place('C10', 1.3, 26.6, pin_target=(L.pad_of('C10', '+3V3'), 1.3, 25.6))
    place('C11', 1.3, 28.5, pin_target=(L.pad_of('C11', '+3V3'), 1.3, 27.5))

    # ---- VBUS: A4-B9 and A9-B4 joined between the rows (vias in ss_routes into the In2 VBUS island)
    x, y = P('J2', 'A4')
    T([(x, y), (x, 9.7)], 'VBUS', w=0.2)
    via(x, 9.7, 'VBUS', VIA_XS)
    # J2 GND pins: B1 / B12 to A12 / A1, those to the shell pins (THT, into the planes)
    for a_, b_, sx in (('A12', 'B1', 1.08), ('A1', 'B12', 9.72)):
        pa, pb_ = P('J2', a_), P('J2', b_)
        T([pa, pb_], 'GND', w=0.3)
        T([pa, (sx, pa[1])], 'GND', w=0.3)

    # ---- hole near the receptacles, power section right of it
    place('H2', 11.8, 12.4, 0)
    place('U4', 18.2, 13.0, 0)
    vpart('C16', 21.2, 11.4, 'VIN')
    vpart('R29', 14.85, 10.3, 'CC_IN2')
    vpart('R28', 17.85, 10.3, 'CC_IN1')
    vpart('R30', 15.4, 13.2, 'ILIM')
    vpart('R31', 19.9, 15.7, 'VBUS_EN')
    vpart('C17', 21.2, 14.4, 'VBUS')
    vpart('R32', 18.9, 15.7, 'VBUS')
    for n in ('A12', 'B12'):
        pass
    # ---- FUSB302B below the hole
    place('U2', 11.6, 17.0, 90)        # I2C / INT_N on the right side, towards the FFC
    u2 = L.FP['U2'].Reference()          # placed by hand (kept by cpnr labels: build.sh KEEP)
    u2.SetTextAngleDegrees(0)
    u2.SetPosition(L.pt(14.435, 15.645))
    for ref, x, y, top in (('C14', 10.0, 19.85, 'CC1'), ('C15', 11.0, 20.2, 'CC2'), ('C12', 12.5, 19.85, '+3V3'),
                           ('C13', 13.5, 19.85, '+3V3')):
        vpart(ref, x, y, top)
    # U2 VBUS / VCONN: vias into the In2 VBUS island (extended under U2)
    p12, p13, p2 = P('U2', '12'), P('U2', '13'), P('U2', '2')
    vv = (9.45, p13[1])
    T([p12, (9.9, p12[1]), vv], 'VBUS', w=0.2)
    T([p13, vv], 'VBUS', w=0.2)
    via(*vv, 'VBUS')
    T([p2, (p2[0], 19.05)], 'VBUS', w=0.2)
    via(p2[0], 19.05, 'VBUS')
    for dx, dy in ((-0.45, -0.45), (0.45, 0.45)):
        via(11.6 + dx, 17.0 + dy, 'GND')
    vpart('R25', 15.9, 15.7, '+3V3')
    vpart('R26', 16.9, 15.7, '+3V3')
    vpart('R27', 17.9, 15.7, '+3V3')
    # ---- straps / pull-ups / pull-downs (left strip)
    # SBU pull-downs in the left strip (the strip above them stays free for the U1 low-speed pins);
    # EN / POL pull-ups and the AMSEL strap above the fan-out of lane D
    for ref, y, top in (('R23', 19.1, 'SBU1'), ('R24', 21.0, 'SBU2')):
        vpart(ref, 1.3, y, top)
    for ref, x, y, top in (('R19', 1.3, 23.0, '+3V3'), ('R21', 14.7, 21.6, '+3V3'), ('R22', 14.7, 23.6, 'AMSEL'),
                           ('R20', 15.8, 20.3, '+3V3')):
        vpart(ref, x, y, top)
    place('C18', 1.3, 31.0, pin_target=(L.pad_of('C18', '+3V3'), 1.3, 30.0))
    # ---- FFC and the second hole
    yf = 28.4
    L.place_ffc('J4', 19.0, yf, escape_vias=True)
    # EN, POL and the AUX pair by hand (the area between U2 and the FFC is too crowded for the router):
    # EN from pin 5 (escape via) west on B.Cu to R19 and the EN via below U1; POL from pin 10 to R20,
    # north on B.Cu, west below U2 / H2 to the POL via above U1; AUX_P (pin 2) / AUX_N (pin 3) west on
    # B.Cu south of EN, north along the left edge, up to F.Cu beside U1 pins 13 / 14
    ven = P('J4', '5')
    ven = (ven[0] + 1.15, ven[1])
    ye = ven[1] + 0.5
    T([ven, (ven[0] - 0.5, ye), (4.55, ye), (4.55, 22.4)], 'EN', B, w=0.2)
    r19 = PN('R19', 'EN')                       # EN pull-up in the left strip, spur on B.Cu
    v19 = (2.05, r19[1])
    T([r19, v19], 'EN', w=0.2)
    via(*v19, 'EN')
    T([v19, (4.55, v19[1])], 'EN', B, w=0.2)
    pvia('R19', '+3V3', dx=0.75)
    a2, a3 = P('J4', '2'), P('J4', '3')
    va2, va3 = (16.4, a2[1]), (a3[0] + 1.15, a3[1])
    T([a2, va2], 'AUX_P', w=0.2)
    via(*va2, 'AUX_P')
    up13, up14 = PN('U1', 'AUX_P'), PN('U1', 'AUX_N')
    vu13, vu14 = (0.7, up13[1]), (1.2, up14[1])
    T([va2, (vu13[0], va2[1]), vu13], 'AUX_P', B, w=0.2)
    T([va3, (vu14[0], va3[1]), vu14], 'AUX_N', B, w=0.2)
    via(*vu13, 'AUX_P')
    via(*vu14, 'AUX_N')
    T([vu13, up13], 'AUX_P', w=0.2)
    T([vu14, up14], 'AUX_N', w=0.2)
    # I2C / INT_N: from the FFC west on B.Cu (SDA north, INT_N south), north (INT_N westmost), up to
    # F.Cu right of U2 and straight into its right-side pins
    for pin, netn, xv in (('9', 'SDA', 15.1), ('8', 'SCL', 14.6), ('7', 'HPD_INT_N', 14.1)):
        q = P('J4', pin)
        if pin == '8':                          # even column: stub west to a via
            v0 = (16.4, q[1])
            T([q, v0], netn, w=0.2)
        else:                                   # odd column: the escape via
            v0 = (q[0] + 1.15, q[1])
        u = PN('U2', netn)
        vt = (xv, u[1])
        T([v0, (xv, v0[1]), vt], netn, B, w=0.2)
        via(*v0, netn) if pin == '8' else None
        via(*vt, netn)
        T([vt, u], netn, w=0.2)
    p10 = P('J4', '10')
    r20 = PN('R20', 'POL')
    vp = (r20[0], p10[1] - 0.2)
    T([p10, (p10[0] - 0.9, p10[1]), (vp[0] + 0.2, vp[1]), vp], 'POL', w=0.2)
    T([r20, vp], 'POL', w=0.2)
    via(*vp, 'POL')
    T([vp, (vp[0], 15.6), (7.2, 15.6), (7.2, 12.9)], 'POL', B, w=0.2)
    pvia('R20', '+3V3', dx=0.7)
    place('H1', 19.5, 37.1, 0)
    # J5 (5 V in on a 2.54 mm header, not fitted): between H1 and J1, pin 1 VIN left. No courtyard (the
    # body would overlap H1 / J1 courtyards; physically clear). VIN reaches it on In2: via below J3 ->
    # right edge (VBUS island cut back to x 20.6) -> left of the FFC -> left of H1
    j5 = place('J5', 18.3, 40.6, 90)
    L.strip_courtyard(j5)
    print('J5 pins', P('J5', '1'), P('J5', '2'))
    vx, vy = 21.4, 9.2
    T([P('J3', 'A4'), (P('J3', 'A4')[0], vy), (vx, vy)], 'VIN', w=0.4)
    T([(vx, vy), P('C16', L.pad_of('C16', 'VIN'))], 'VIN', w=0.4)
    via(vx, vy, 'VIN')
    T([(vx, vy), (vx, 17.3), (17.7, 21.0), (17.7, 31.5), (16.75, 32.45), (16.75, 39.0), P('J5', '1')],
      'VIN', layer=pcbnew.In2_Cu, w=0.5)

    # ---- silkscreen (back)
    for k, t in enumerate(('Pmod DisplayPort', 'main link (USB-C) Rev.A', '2026-11-22', 'Kenta Ida (@ciniml)',
                           'J1 1-4 ML0-3 P / 7-10 N', 'J5 1 5V in / 2 GND')):
        L.silk(t, W / 2, 23.6 + 1.3 * k + (0.25 if k else 0), layer=pcbnew.B_SilkS, size=1.0 if k == 0 else 0.8, thick=0.15 if k == 0 else 0.12)
    for r in ('J1', 'J2', 'J3', 'J4'):
        L.clip_silk(L.FP[r], W, H)
    # ---- planes: In1 GND, In2 3.3 V with a VBUS island under the receptacle / power section, B.Cu GND
    L.zone(pcbnew.In1_Cu, 'GND', W, H)
    L.zone(pcbnew.In2_Cu, '+3V3', W, H)
    L.zone(pcbnew.In2_Cu, 'VBUS', W, H, poly=[(0.3, 0.3), (10.9, 0.3), (10.9, 9.3), (20.6, 9.3),
                                             (20.6, 15.2), (14.6, 15.2), (14.6, 15.0), (12.0, 15.0), (12.0, 19.4),
                                             (9.15, 19.4), (9.15, 13.2),
                                             (0.3, 13.2)], priority=1)
    L.zone(pcbnew.B_Cu, 'GND', W, H)
    L.save()
    print('saved')


if __name__ == '__main__':
    main()
