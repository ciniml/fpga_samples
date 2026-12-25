#!/usr/bin/env python3
# SPDX-License-Identifier: BSL-1.0
# Copyright Kenta Ida 2026.
"""Route the main link lanes with circuitpnr's differential-pair router, in place of the generated ones (run after
relay_lanes.py, which places the shunts / caps and the J1 antipads):
- Main: J1 -> C1-C8 (/LxP_F, /LxN_F) and C1-C8 -> DP receptacle J2 (/LxP, /LxN), from the real pads
- Type-C: J1 -> C1-C8 and C1-C8 -> HD3SS460 U1 (/LNxP, /LNxN); the USB-C J2 -> U1 section stays as it is
Each J1 -> C -> J2 / U1 run is one lane (diff_pair_lanes): N - P = SKEW_TARGET over the whole lane (the Pmod
header's row 1, P, is longer). The pairs at J1 go first, and the pairs at J2 / U1 take up what is left of the
target. The shunts R1-R16 sit on the lines (stub 0). Needs circuitpnr 9bc81ad or later (pairs named XP_F / XN_F,
lanes counted across series parts).
usage: cpnr_lanes.py Pmod_DP_Main|Pmod_DP_TypeC <board.kicad_pcb>   (edited in place; .kicad_pro / .kicad_dru beside it)"""
import json
import os
import re
import shutil
import subprocess
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import pcbnew  # noqa: E402
from lanes import SKEW_TARGET  # noqa: E402

CPNR = os.environ.get('CPNR', os.path.expanduser('~/repos/circuitpnr/target/release/cpnr'))
name, path = sys.argv[1:3]
main = name == 'Pmod_DP_Main'
head = [(f'/L{i}P_F', f'/L{i}N_F') for i in range(4)]
far = [(f'/L{i}P', f'/L{i}N') for i in range(4)] if main else [(f'/LN{c}P', f'/LN{c}N') for c in 'ABCD']
nets = {n for pr in head + far for n in pr}
tmp = os.path.join(os.environ.get('TMPDIR', '/tmp'), name + '.cpnr')
os.makedirs(tmp, exist_ok=True)

# ---- board for cpnr: the lanes without tracks
b = pcbnew.LoadBoard(path)
for t in list(b.GetTracks()):
    if t.GetNetname() in nets:
        b.Delete(t)
src, out = (os.path.join(tmp, name + s + '.kicad_pcb') for s in ('', '.routed'))
b.Save(src)
for ext in ('.kicad_pro', '.kicad_dru'):
    f = path[:-len('.kicad_pcb')] + ext
    if os.path.exists(f):
        shutil.copyfile(f, src[:-len('.kicad_pcb')] + ext)
params = {'time_limit': 300, 'feedback_rounds': 1, 'via_cost': 3, 'layers': ['F.Cu'], 'pitch': 0.05,
          'diff_pairs': True, 'diff_pair_classes': ['LANE'], 'diff_pair_gnd_net': 'GND', 'diff_pair_spacing': 0.2,
          'diff_pair_skew_max': 0.1, 'diff_pair_stub_max': 0.1, 'diff_pair_tune_style': '45',
          'diff_pair_lanes': True, 'diff_pair_skew_target': {'/L*': SKEW_TARGET},
          'diff_pair_order': ['/L?P_F', '/L?N_F']}
cmd = [CPNR, 'route', src, '-o', out, '--params', json.dumps(params)]
for n in sorted(nets):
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


res = {d['p']: d for d in find(rep)}
for p, _ in head + far:
    d = res[p]
    assert d['routed'], (p, d.get('reason'))
    assert d['vias'] == 0 and not d['gnd_vias_missing'], (p, d)
    assert all(s['length_mm'] <= 0.1 for s in d['stubs']), (p, d['stubs'])
    print(f"cpnr {p}: P {d['length_p_mm']:.2f} N {d['length_n_mm']:.2f} N - P {d['length_n_mm'] - d['length_p_mm']:+.3f}, "
          f"stubs {[round(s['length_mm'], 2) for s in d['stubs']]}")
for i, ((hp, _), (fp, _)) in enumerate(zip(head, far)):
    tot = [res[hp][k] + res[fp][k] for k in ('length_p_mm', 'length_n_mm')]
    print(f'ML{i}: P {tot[0]:.2f} N {tot[1]:.2f}, N - P {tot[1] - tot[0]:+.3f}')
    assert abs(tot[1] - tot[0] - SKEW_TARGET) < 0.1, (i, tot)

# ---- transplant the lane tracks into the board
rb = pcbnew.LoadBoard(out)
b = pcbnew.LoadBoard(path)
for t in list(b.GetTracks()):
    if t.GetNetname() in nets:
        b.Delete(t)
for t in rb.GetTracks():
    if t.GetNetname() in nets:
        assert t.GetClass() == 'PCB_TRACK' and t.GetLayer() == pcbnew.F_Cu, (t.GetNetname(), t.GetClass())
        c = pcbnew.PCB_TRACK(b)
        c.SetStart(t.GetStart()); c.SetEnd(t.GetEnd()); c.SetWidth(t.GetWidth()); c.SetLayer(pcbnew.F_Cu)
        c.SetNet(b.FindNet(t.GetNetname()))
        b.Add(c)
pcbnew.ZONE_FILLER(b).Fill(b.Zones())
b.Save(path)
