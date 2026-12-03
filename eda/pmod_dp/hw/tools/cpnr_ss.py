#!/usr/bin/env python3
# SPDX-License-Identifier: BSL-1.0
# Copyright Kenta Ida 2026.
"""Route the USB-C SS pairs CTX1 (J2 A2/A3 -> U1 4/5) and CRX2 (J2 A11/A10 -> U1 9/10) of Pmod_DP_TypeC with
circuitpnr's differential-pair router, in place of the hand-routed ones (run after relay_lanes.py and
cpnr_lanes.py). CTX2 / CRX1 (B row, which must drop through vias in the 0.6 mm channel between the rows) stay
hand-routed and are obstacles here.
- CRX2 has P / N swapped between the ends: circuitpnr crosses it over as an X, two vias on each line.
- The lines neck down to 0.2 in front of U1 (diff_pair_neck_width), as the hand route did: CTX2P runs right
  next to U1.5.
Needs circuitpnr 8f94f06 or later.
usage: cpnr_ss.py <Pmod_DP_TypeC.kicad_pcb>   (edited in place; .kicad_pro / .kicad_dru beside it)"""
import json
import os
import shutil
import subprocess
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import pcbnew  # noqa: E402

CPNR = os.environ.get('CPNR', os.path.expanduser('~/repos/circuitpnr/target/release/cpnr'))
path = sys.argv[1]
pairs = [('/CTX1P', '/CTX1N'), ('/CRX2P', '/CRX2N')]
nets = {n for pr in pairs for n in pr}
tmp = os.path.join(os.environ.get('TMPDIR', '/tmp'), 'Pmod_DP_TypeC.cpnr_ss')
os.makedirs(tmp, exist_ok=True)

# ---- board for cpnr: the two pairs without tracks / vias
b = pcbnew.LoadBoard(path)
for t in list(b.GetTracks()):
    if t.GetNetname() in nets:
        b.Delete(t)
src, out = (os.path.join(tmp, 'Pmod_DP_TypeC' + s + '.kicad_pcb') for s in ('', '.routed'))
b.Save(src)
for ext in ('.kicad_pro', '.kicad_dru'):
    f = path[:-len('.kicad_pcb')] + ext
    if os.path.exists(f):
        shutil.copyfile(f, src[:-len('.kicad_pcb')] + ext)
params = {'time_limit': 200, 'feedback_rounds': 1, 'via_cost': 3, 'layers': ['F.Cu', 'B.Cu'], 'pitch': 0.05,
          'diff_pairs': True, 'diff_pair_classes': ['LANE'], 'diff_pair_gnd_net': 'GND', 'diff_pair_skew_max': 0.1,
          'diff_pair_spacing': 0.2, 'diff_pair_neck_width': 0.2}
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
for p, _ in pairs:
    d = res[p]
    assert d['routed'], (p, d.get('reason'))
    assert abs(d['length_p_mm'] - d['length_n_mm']) < 0.1, (p, d)
    assert all(s['length_mm'] <= 0.1 for s in d['stubs']), (p, d['stubs'])
    print(f"cpnr {p}: P {d['length_p_mm']:.2f} N {d['length_n_mm']:.2f}, vias {d['vias']}, "
          f"no GND via beside {d['gnd_vias_missing']}")
assert res['/CTX1P']['vias'] == 0 and res['/CRX2P']['vias'] == 4

# ---- transplant the tracks and vias into the board
rb = pcbnew.LoadBoard(out)
b = pcbnew.LoadBoard(path)
for t in list(b.GetTracks()):
    if t.GetNetname() in nets:
        b.Delete(t)
had = {(v.GetPosition().x, v.GetPosition().y) for v in b.GetTracks() if v.GetClass() == 'PCB_VIA'}
gnd = 0
for t in rb.GetTracks():
    # the pair tracks / vias, and the GND vias cpnr put beside the pair vias
    new_gnd = t.GetClass() == 'PCB_VIA' and t.GetNetname() == 'GND' and (t.GetPosition().x, t.GetPosition().y) not in had
    if t.GetNetname() not in nets and not new_gnd:
        continue
    gnd += new_gnd
    if t.GetClass() == 'PCB_VIA':
        c = pcbnew.PCB_VIA(b)
        c.SetPosition(t.GetPosition()); c.SetWidth(t.GetWidth(pcbnew.F_Cu)); c.SetDrill(t.GetDrill())
        c.SetLayerPair(pcbnew.F_Cu, pcbnew.B_Cu)
    else:
        assert t.GetClass() == 'PCB_TRACK', (t.GetNetname(), t.GetClass())
        c = pcbnew.PCB_TRACK(b)
        c.SetStart(t.GetStart()); c.SetEnd(t.GetEnd()); c.SetWidth(t.GetWidth()); c.SetLayer(t.GetLayer())
    c.SetNet(b.FindNet(t.GetNetname()))
    b.Add(c)
print(f'GND vias added: {gnd}')
pcbnew.ZONE_FILLER(b).Fill(b.Zones())
b.Save(path)
