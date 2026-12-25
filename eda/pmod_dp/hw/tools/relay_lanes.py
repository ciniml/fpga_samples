#!/usr/bin/env python3
# SPDX-License-Identifier: BSL-1.0
# Copyright Kenta Ida 2026.
"""Re-lay the main link section of a finished board in place (2026-12-02): the lane tracks, the shunts R1-R16 and
the caps C1-C8 are replaced with the current lanes.py / gen_pcb_*.py geometry, everything else stays.
usage: relay_lanes.py Pmod_DP_Main|Pmod_DP_TypeC <in.kicad_pcb> <out.kicad_pcb>"""
import importlib
import math
import os
import re
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import pcbnew  # noqa: E402
import pcblib as L  # noqa: E402
import lanes as LA  # noqa: E402

name, src, dst = sys.argv[1:4]
G = importlib.import_module({'Pmod_DP_Main': 'gen_pcb_main', 'Pmod_DP_TypeC': 'gen_pcb_typec'}[name])
b = pcbnew.LoadBoard(src)
L.board, L.NAME = b, name
for f in b.GetFootprints():
    L.FP[f.GetReference()] = f
    for p in f.Pads():
        if p.GetNetname():
            L.NETS[(f.GetReference(), p.GetNumber())] = p.GetNetname()
            L.netinfo[p.GetNetname()] = p.GetNet()
L.net = lambda n: L.netinfo[n]


def place(ref, x, y, rot=0, pin_target=None, side='F'):
    """move the existing footprint (pcblib.place without adding one)"""
    fp = L.FP[ref]
    fp.SetPosition(L.pt(x, y))
    if pin_target:
        pn, tx, ty = pin_target

        def d(r):
            fp.SetOrientationDegrees(r)
            p = [p for p in fp.Pads() if p.GetNumber() == pn][0].GetPosition()
            return math.hypot(pcbnew.ToMM(p.x) - L.X0 - tx, pcbnew.ToMM(p.y) - L.Y0 - ty)
        rot = min((0, 90, 180, 270), key=d)
    fp.SetOrientationDegrees(rot)
    return fp


for m in (LA, G):
    m.place = place
# what goes: the lane tracks, the VCM buses (not the divider spine), the far-pad stubs and vias of R1-R16
lane = re.compile(r'^/(L\d[PN](_F)?|LN[A-D][PN])$')
far = []
for k in range(1, 17):
    for p in L.FP[f'R{k}'].Pads():
        if p.GetNetname() in ('+3V3', '/VCM'):
            far.append((pcbnew.ToMM(p.GetX()), pcbnew.ToMM(p.GetY())))
n = 0
for t in list(b.GetTracks()):
    nm = t.GetNetname()
    e = [(pcbnew.ToMM(q.x), pcbnew.ToMM(q.y)) for q in (t.GetStart(), t.GetEnd())]
    via = t.GetClass() == 'PCB_VIA'
    kill = bool(lane.match(nm))
    # +3.3 V run beside lane 0 (Type-C): its place is taken by R2 / R10; a via at its end instead (below)
    if name == 'Pmod_DP_TypeC' and nm == '+3V3' and e == [(102.25, 117.5), (102.25, 111.0)]:
        kill = True
    if nm == '/VCM' and (via or t.GetLayer() == pcbnew.B_Cu):
        kill = True
    if nm in ('+3V3', '/VCM') and any(math.hypot(q[0] - f[0], q[1] - f[1]) < (0.8 if via else 0.02) for q in e for f in far):
        kill = True
    if kill:
        b.Delete(t)
        n += 1
H = {'Pmod_DP_Main': 39.6}.get(name) or G.H
la = LA.Lanes(G.W, H, G.W_L, G.S_L, G.Y_CAP, mirror=name == 'Pmod_DP_TypeC')
res = G.lane_routes(la)
if res:
    for i, (lp, ln_) in res.items():
        print(f'ML{i}: P {lp:.2f} mm, N {ln_:.2f} mm, N - P {ln_ - lp:+.2f}')
la.vcm_bus(0.6, la.y_vcm)
if name == 'Pmod_DP_TypeC':
    L.track([(2.25, 31.0), (2.25, 31.5)], '+3V3', 0.25)
    L.via(2.25, 31.5, '+3V3')
if name == 'Pmod_DP_TypeC':
    # ---- J2 -> U1 section: 0.27 at the 0.55 mm pitch (99 ohm); GND vias beside the pair vias; In2 GND instead
    # of VBUS under the B.Cu runs of CTX2 / CRX1 / CRX2 (their reference plane), tied to the shell pins of J2
    MM = pcbnew.FromMM
    for t in b.GetTracks():
        if re.match(r'^/C[TR]X\d[PN]$', t.GetNetname()) and t.GetClass() == 'PCB_TRACK' and t.GetWidth() == MM(0.3):
            t.SetWidth(MM(0.27))
    # CC2 on B.Cu right of the new GND via; SBU2 on B.Cu 0.05 to the left
    for t in list(b.GetTracks()):
        if t.GetClass() != 'PCB_TRACK' or t.GetLayer() != pcbnew.B_Cu:
            continue
        e = [(round(pcbnew.ToMM(q.x), 3), round(pcbnew.ToMM(q.y), 3)) for q in (t.GetStart(), t.GetEnd())]
        if t.GetNetname() == '/CC2' and set(e) & {(106.05, 89.45), (106.05, 92.55)}:
            b.Delete(t)
        elif t.GetNetname() == '/SBU2':
            for q, put in zip(e, (t.SetStart, t.SetEnd)):
                if q in ((101.9, 95.2), (101.9, 88.65)):
                    put(pcbnew.VECTOR2I(MM(101.85), MM(q[1])))
    L.track([(5.4, 8.8), (6.05, 9.45), (6.05, 9.8), (6.65, 10.4), (6.65, 13.15), (6.75, 13.25)], 'CC2', 0.25, pcbnew.B_Cu)
    for x, y in ((6.15, 10.7), (2.39, 10.2), (7.17, 12.2), (8.85, 8.3)):
        L.via(x, y, 'GND')
    # CRX2N: two vias like CRX2P (the crossing), so that both lines have the same delay (Scd21)
    for t in list(b.GetTracks()):
        if t.GetNetname() == '/CRX2N' and t.GetClass() == 'PCB_TRACK':
            e = [(round(pcbnew.ToMM(q.x), 3), round(pcbnew.ToMM(q.y), 3)) for q in (t.GetStart(), t.GetEnd())]
            if sorted(e) == [(102.9, 90.275), (102.9, 92.514)]:
                b.Delete(t)
    L.track([(2.9, 10.275), (2.9, 10.95)], 'CRX2N', 0.27)
    L.track([(2.9, 10.95), (2.9, 11.75)], 'CRX2N', 0.27, pcbnew.B_Cu)
    L.track([(2.9, 11.75), (2.9, 12.514)], 'CRX2N', 0.27)
    L.via(2.9, 10.95, 'CRX2N')
    L.via(2.9, 11.75, 'CRX2N')
    # wider antipads around the B-row vias of CTX2 / CRX1 (In1, In2)
    for x0, x1 in ((2.6, 3.9), (6.85, 8.2)):
        z = pcbnew.ZONE(b)
        z.SetIsRuleArea(True)
        ls = pcbnew.LSET()
        ls.AddLayer(pcbnew.In1_Cu)
        ls.AddLayer(pcbnew.In2_Cu)
        z.SetLayerSet(ls)
        z.SetDoNotAllowZoneFills(True)
        for f in (z.SetDoNotAllowTracks, z.SetDoNotAllowVias, z.SetDoNotAllowPads, z.SetDoNotAllowFootprints):
            f(False)
        o = z.Outline()
        o.NewOutline()
        for x, y in ((x0, 6.3), (x1, 6.3), (x1, 7.3), (x0, 7.3)):
            o.Append(MM(L.X0 + x), MM(L.Y0 + y))
        b.Add(z)
    # VBUS reaches the A4 / B9 via (106.85, 89.7) from below: its island 1 mm further down
    for z in b.Zones():
        if z.GetNetname() == '/VBUS':
            o = z.Outline()
            for k in range(o.TotalVertices()):
                q = o.CVertex(k)
                if q.y == MM(93.2):
                    o.SetVertex(k, pcbnew.VECTOR2I(q.x, MM(94.2)))
    for poly in ([(0.5, 6.4), (3.85, 6.4), (3.85, 7.2), (4.4, 7.6), (6.0, 9.4), (6.4, 9.9), (6.4, 10.9), (5.95, 11.1), (5.95, 12.0), (1.5, 12.0), (1.5, 8.6), (0.5, 8.6)],
                 [(6.95, 6.4), (10.6, 6.4), (10.6, 8.0), (9.2, 8.6), (8.9, 12.9), (7.05, 12.9), (7.2, 9.3), (6.75, 8.8), (6.75, 7.2)]):
        L.zone(pcbnew.In2_Cu, 'GND', G.W, H, poly=poly, priority=2)
# header J1: no inner-layer pads on the lane pins, round antipads (In1, In2, B.Cu). With the 1.6 mm inner pads
# 0.2 mm from the planes the TDR fell to 58 ohm and Sdd11 to -9.3 dB at 2.5 GHz (Main L0); without them 68 ohm, -12.1 dB
R_ANTI = 1.05
b.FindFootprintByReference('J1').SetFPID(pcbnew.LIB_ID('pmod_dp', 'Conn_Pmod_Spec_B_Thin_HS'))
for p in b.FindFootprintByReference('J1').Pads():
    if not re.fullmatch(r'/L\dF?[PN](_F)?|/L\d[PN]_F', p.GetNetname()):
        continue
    p.SetUnconnectedLayerMode(pcbnew.UNCONNECTED_LAYER_MODE_REMOVE_EXCEPT_START_AND_END)
    z = pcbnew.ZONE(b)
    z.SetIsRuleArea(True)
    ls = pcbnew.LSET()
    for l in (pcbnew.In1_Cu, pcbnew.In2_Cu, pcbnew.B_Cu):
        ls.AddLayer(l)
    z.SetLayerSet(ls)
    z.SetDoNotAllowZoneFills(True)
    for f in (z.SetDoNotAllowTracks, z.SetDoNotAllowVias, z.SetDoNotAllowPads, z.SetDoNotAllowFootprints):
        f(False)
    o = z.Outline()
    o.NewOutline()
    c = p.GetPosition()
    for k in range(32):
        a = 2 * math.pi * k / 32
        o.Append(c.x + pcbnew.FromMM(R_ANTI * math.cos(a)), c.y + pcbnew.FromMM(R_ANTI * math.sin(a)))
    b.Add(z)
# In2 / B.Cu (no line uses them as reference here): one cut-out around both rows of lane pins, 1.25 mm
# beyond the pad centres (env SLOT_IN2=0 to leave it out)
if os.environ.get('SLOT_IN2', '1') == '1':
    lp = [p.GetPosition() for p in b.FindFootprintByReference('J1').Pads() if p.GetNetname().endswith('_F')]
    xs, ys = [q.x for q in lp], [q.y for q in lp]
    m = pcbnew.FromMM(1.25)
    z = pcbnew.ZONE(b)
    z.SetIsRuleArea(True)
    ls = pcbnew.LSET()
    ls.AddLayer(pcbnew.In2_Cu)
    ls.AddLayer(pcbnew.B_Cu)
    z.SetLayerSet(ls)
    z.SetDoNotAllowZoneFills(True)
    for f in (z.SetDoNotAllowTracks, z.SetDoNotAllowVias, z.SetDoNotAllowPads, z.SetDoNotAllowFootprints):
        f(False)
    o = z.Outline()
    o.NewOutline()
    for x, y in ((min(xs) - m, min(ys) - m), (max(xs) + m, min(ys) - m), (max(xs) + m, max(ys) + m), (min(xs) - m, max(ys) + m)):
        o.Append(x, y)
    b.Add(z)
pcbnew.ZONE_FILLER(b).Fill(b.Zones())
b.Save(dst)
print(f'relay_lanes: {n} items removed')
