#!/usr/bin/env python3
# SPDX-License-Identifier: BSL-1.0
# Copyright Kenta Ida 2026.
"""Route the pairs connector / mux -> caps (Main: J2 -> C1-C8, Type-C: U1 Ln -> C1-C8) with circuitpnr's
differential-pair router, in place of the generated ones (run after relay_lanes.py).
- Main: cpnr cannot leave the DP pads (P / GND / N at 0.5 mm) coupled, so it starts at virtual pads where the
  pair has come together (y 95.1); the jog from the J2 pads is drawn here
- cpnr makes P and N equal; here N gets 45 degree bumps until N - P = SKEW_TARGET on the whole board
  (the Pmod header's row 1 is longer; caps -> J1 comes from lanes.py)
usage: cpnr_lanes.py Pmod_DP_Main|Pmod_DP_TypeC <board.kicad_pcb>   (edited in place; .kicad_pro / .kicad_dru beside it)"""
import json
import math
import os
import re
import shutil
import subprocess
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import pcbnew  # noqa: E402
import pcblib as L  # noqa: E402
from lanes import SKEW_TARGET  # noqa: E402

CPNR = os.environ.get('CPNR', os.path.expanduser('~/repos/circuitpnr/target/release/cpnr'))
name, path = sys.argv[1:3]
MM = pcbnew.FromMM
main = name == 'Pmod_DP_Main'
pairs = [(f'/L{i}P', f'/L{i}N') for i in range(4)] if main else [(f'/LN{c}P', f'/LN{c}N') for c in 'ABCD']
top = {n for pr in pairs for n in pr}
tmp = os.path.join(os.environ.get('TMPDIR', '/tmp'), name + '.cpnr')
os.makedirs(tmp, exist_ok=True)
Y_V, PP = 95.1, 0.5

# ---- board for cpnr
b = pcbnew.LoadBoard(path)
for t in list(b.GetTracks()):
    if t.GetNetname() in top:
        b.Delete(t)
xv = {}
if main:
    for p in b.FindFootprintByReference('J2').Pads():
        m = re.match(r'^/L(\d)([PN])$', p.GetNetname())
        if m:
            x = L.X0 + 11.0 - 6.0 + 0.5 * (2 + 3 * int(m[1])) + (-PP / 2 if m[2] == 'P' else PP / 2)
            xv[p.GetNetname()] = (pcbnew.ToMM(p.GetX()), pcbnew.ToMM(p.GetY()), x)
            p.SetShape(pcbnew.F_Cu, pcbnew.PAD_SHAPE_RECT)
            p.SetSize(pcbnew.F_Cu, pcbnew.VECTOR2I(MM(0.25), MM(0.3)))
            p.SetPosition(pcbnew.VECTOR2I(MM(x), MM(Y_V)))
src, out = (os.path.join(tmp, name + s + '.kicad_pcb') for s in ('', '.routed'))
b.Save(src)
for ext in ('.kicad_pro', '.kicad_dru'):
    f = path[:-len('.kicad_pcb')] + ext
    if os.path.exists(f):
        shutil.copyfile(f, src[:-len('.kicad_pcb')] + ext)
params = {'time_limit': 200, 'feedback_rounds': 1, 'via_cost': 3, 'layers': ['F.Cu'], 'pitch': 0.05, 'diff_pairs': True,
          'diff_pair_classes': ['LANE'], 'diff_pair_gnd_net': 'GND', 'diff_pair_skew_max': 0.1, 'diff_pair_spacing': 0.2,
          'diff_pair_order': ['/LND*', '/LNC*', '/LNB*', '/LNA*']}
cmd = [CPNR, 'route', src, '-o', out, '--params', json.dumps(params)]
for n in sorted(top):
    cmd += ['--nets', n]
r = subprocess.run(cmd, capture_output=True, text=True, check=True)
rep = json.JSONDecoder().raw_decode(r.stdout[r.stdout.index('{'):])[0]


def find(o):
    if isinstance(o, dict):
        if isinstance(o.get('diff_pairs'), list):
            return o['diff_pairs']
        for v in o.values():
            f = find(v)
            if f is not None:
                return f


for d in find(rep):
    print(f"cpnr {d['p']}: routed {d['routed']}, P {d['length_p_mm']:.2f} N {d['length_n_mm']:.2f} skew {d['skew_mm']:.3f}, "
          f"vias {d['vias']}, taps {len(d['stubs'])}, GND vias missing {len(d['gnd_vias_missing'])}")
    assert d['routed'], d.get('reason')

# ---- transplant
rb = pcbnew.LoadBoard(out)
seg = {n: [] for n in top}
for t in rb.GetTracks():
    if t.GetNetname() in top:
        assert t.GetClass() == 'PCB_TRACK' and t.GetLayer() == pcbnew.F_Cu, t.GetClass()
        seg[t.GetNetname()].append(tuple((pcbnew.ToMM(q.x), pcbnew.ToMM(q.y)) for q in (t.GetStart(), t.GetEnd())))


def chain(segs):
    """the track of a net as one polyline from the top to the bottom"""
    ends = [q for s in segs for q in s]
    near = lambda a, c: math.hypot(a[0] - c[0], a[1] - c[1]) < 1e-3
    at = min((q for q in ends if sum(near(q, e) for e in ends) == 1), key=lambda q: q[1])
    pts, left = [at], list(segs)
    while left:
        s = next(s for s in left if near(s[0], at) or near(s[1], at))
        left.remove(s)
        at = s[1] if near(s[0], at) else s[0]
        pts.append(at)
    return pts


b = pcbnew.LoadBoard(path)
for t in list(b.GetTracks()):
    if t.GetNetname() in top:
        b.Delete(t)
lower = {}
for t in b.GetTracks():
    if re.match(r'^/L\d[PN]_F$', t.GetNetname()):
        lower[t.GetNetname()] = lower.get(t.GetNetname(), 0) + pcbnew.ToMM(t.GetLength())
w = 0.25
for i, (pn, nn) in enumerate(pairs):
    P, N = chain(seg[pn]), chain(seg[nn])
    if main:
        for n, c in ((pn, P), (nn, N)):
            px, py, x = xv[n]
            c[0] = (x, Y_V)
            c[:0] = [(px, py), (px, Y_V - 0.4 - abs(px - x)), (x, Y_V - 0.4)]
    lp, ln_ = (L.plen(c) + lower[f'/L{i}{q}_F'] for c, q in ((P, 'P'), (N, 'N')))
    extra = SKEW_TARGET - (ln_ - lp)
    # bumps on N's longest vertical run, away from P, from the top of the run on
    k = max((k for k in range(len(N) - 1) if abs(N[k][0] - N[k + 1][0]) < 1e-3), key=lambda k: N[k + 1][1] - N[k][1])
    side = -1 if min(q[0] for q in (P[0],)) > N[0][0] else 1
    y0 = max(N[k][1] + 0.3, 96.75 if main and i == 3 else 0)   # (ML3: below R21)
    bp = L.bumps(N[k][0], y0, extra, hmax=0.5, side=side, even=True)
    assert not bp or bp[-1][1] < N[k + 1][1] - 0.2, (nn, bp, N[k], N[k + 1])
    N[k + 1:k + 1] = bp
    for n, c in ((pn, P), (nn, N)):
        for a, q in zip(c, c[1:]):
            if math.hypot(a[0] - q[0], a[1] - q[1]) < 1e-4:
                continue
            t = pcbnew.PCB_TRACK(b)
            t.SetStart(pcbnew.VECTOR2I(MM(a[0]), MM(a[1]))); t.SetEnd(pcbnew.VECTOR2I(MM(q[0]), MM(q[1])))
            t.SetWidth(MM(w)); t.SetLayer(pcbnew.F_Cu); t.SetNet(b.FindNet(n))
            b.Add(t)
    print(f'ML{i}: P {lp:.2f} N {L.plen(N) + lower[f"/L{i}N_F"]:.2f}, {len(bp) // 4} bumps, N - P {L.plen(N) + lower[f"/L{i}N_F"] - lp:+.2f}')
pcbnew.ZONE_FILLER(b).Fill(b.Zones())
b.Save(path)
