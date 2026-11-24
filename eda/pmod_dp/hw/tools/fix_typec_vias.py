#!/usr/bin/env python3
# SPDX-License-Identifier: BSL-1.0
# Copyright Kenta Ida 2026.
"""Pmod_DP_TypeC: no vias under 0.45 / 0.2 mm (JLC asks a paid 4-wire Kelvin test for 0.2 / 0.4 mm vias,
2026-11-25). Applied once to the routed board (the KiCad file is the master from here on; gen_pcb_typec.py
still draws the 0.3 / 0.15 version, so run this after a --regen).
- the B-row vias of the Molex 105450 sit at the A-row edge of the 0.6 mm channel between the pad rows,
  touching their own B pad (y 86.81); the pairs B2/B3 and B10/B11 spread to 0.55 mm
- B5 (CC2) has no room there: it runs along the channel to the gap of the unused A6/A7 (D+/D-) and drops
  behind the A row (x 105.4)
- B9 (VBUS) gets no via: it is tied to A4 on F.Cu the way B4 is tied to A9
- SBU2 on B.Cu moved left to clear the B2 via; the CRX2 / CTX2 crossing vias 0.05 mm further out
- every via 0.45 / 0.2
usage: fix_typec_vias.py board.kicad_pcb"""
import sys
import pcbnew
MM = pcbnew.FromMM
b = pcbnew.LoadBoard(sys.argv[1])
items = list(b.GetTracks())
P = lambda x, y: pcbnew.VECTOR2I(MM(x), MM(y))
near = lambda p, q, tol=0.02: abs(pcbnew.ToMM(p.x) - q[0]) < tol and abs(pcbnew.ToMM(p.y) - q[1]) < tol


def net(t):
    return t.GetNetname().lstrip('/')


def mv(n, old, new):
    """move the vias and track ends of net n at old to new"""
    k = 0
    for t in items:
        if net(t) != n:
            continue
        if t.GetClass() == 'PCB_VIA':
            if near(t.GetPosition(), old):
                t.SetPosition(P(*new)); k += 1
        else:
            for get, put in ((t.GetStart, t.SetStart), (t.GetEnd, t.SetEnd)):
                if near(get(), old):
                    put(P(*new)); k += 1
    assert k, (n, old)


def rm(n, layer, pts):
    """remove the tracks of net n on layer whose both ends are in pts, and its vias at pts"""
    k = 0
    for t in items:
        if net(t) != n:
            continue
        if t.GetClass() == 'PCB_VIA':
            if any(near(t.GetPosition(), q) for q in pts):
                b.Remove(t); k += 1
        elif t.GetLayerName() == layer and any(near(t.GetStart(), q) for q in pts) and any(near(t.GetEnd(), q) for q in pts):
            b.Remove(t); k += 1
    assert k, (n, pts)


def add(n, layer, pts, w):
    for p, q in zip(pts, pts[1:]):
        t = pcbnew.PCB_TRACK(b)
        t.SetStart(P(*p)); t.SetEnd(P(*q)); t.SetWidth(MM(w)); t.SetLayer(b.GetLayerID(layer)); t.SetNet(b.FindNet('/' + n))
        b.Add(t)


def via(n, p, d=0.45, h=0.2):
    v = pcbnew.PCB_VIA(b)
    v.SetPosition(P(*p)); v.SetWidth(MM(d)); v.SetDrill(MM(h)); v.SetNet(b.FindNet('/' + n))
    b.Add(v)


Y = 86.81
# B row: vias at the A-row edge of the channel
mv('CTX2P', (103.15, 86.89), (103.05, Y))
mv('CTX2N', (103.65, 86.89), (103.60, Y))
mv('VBUS', (104.15, 86.89), (104.15, Y))
mv('SBU2', (106.15, 86.89), (106.15, Y))   # also the B.Cu end at y 86.9
mv('CRX1N', (107.15, 86.89), (107.20, Y))
mv('CRX1P', (107.65, 86.89), (107.75, Y))
# CC2 (B5): along the channel to x 105.4, down through the A6/A7 gap, via behind the A row
rm('CC2', 'B.Cu', [(104.65, 86.89), (104.65, 86.9), (104.65, 88.05), (106.0, 89.4), (106.0, 92.5), (106.75, 93.25)])
add('CC2', 'F.Cu', [(104.65, 86.89), (105.4, 86.89), (105.4, 88.8)], 0.15)
via('CC2', (105.4, 88.8))
add('CC2', 'B.Cu', [(105.4, 88.8), (106.05, 89.45), (106.05, 92.55), (106.75, 93.25)], 0.25)
# B9 (VBUS): no via, tied to A4 on F.Cu; its B.Cu run to the junction at (118.2, 94.4) goes
rm('VBUS', 'B.Cu', [(106.65, 86.89), (106.65, 86.9), (106.65, 86.7), (106.95, 86.4), (107.85, 86.4), (108.8, 87.35),
                    (108.8, 88.0), (110.65, 89.85), (112.85, 89.85), (117.4, 94.4), (118.2, 94.4)])
via('VBUS', (118.2, 94.4), 0.6, 0.3)  # the junction via went with the run (it joins the F.Cu and B.Cu branches)
add('VBUS', 'F.Cu', [(106.65, 86.89), (106.9, 87.19), (106.9, 87.54)], 0.15)
mv('VBUS', (106.9, 89.7), (106.85, 89.7))   # A4 via: clear CTX1N
# SBU2 on B.Cu: further left, clear of the B2 via
rm('SBU2', 'B.Cu', [(101.9, 88.65), (102.65, 87.9), (102.65, 86.7), (105.1, 84.25)])
add('SBU2', 'B.Cu', [(101.9, 88.65), (102.4, 88.15), (102.4, 86.8), (104.95, 84.25), (105.1, 84.25)], 0.25)
# crossing vias out by 0.05 mm (0.45 mm vias)
mv('CRX2P', (102.9, 89.575), (102.9, 89.52))
mv('CRX2P', (103.45, 90.425), (103.45, 90.48))
mv('CTX2N', (105.52, 90.875), (105.52, 90.82))
mv('CTX2P', (105.52, 91.725), (105.52, 91.78))
n = 0
for v in b.GetTracks():
    if v.GetClass() == 'PCB_VIA' and v.GetWidth(pcbnew.F_Cu) < MM(0.45):
        v.SetWidth(MM(0.45)); v.SetDrill(MM(0.2)); n += 1
b.Save(sys.argv[1])
print(f'fix_typec_vias: {n} vias to 0.45 / 0.2')
