#!/usr/bin/env python3
# SPDX-License-Identifier: BSL-1.0
# Copyright Kenta Ida 2026.
"""Route the low-speed nets of a board with circuitpnr (F.Cu / B.Cu only, keepouts over the
hand-routed high-speed lanes), then copy the result over the board.
usage: route.py <board dir name>"""
import json, os, shutil, subprocess, sys
HERE = os.path.dirname(os.path.abspath(__file__))
HW = os.path.dirname(HERE)
CPNR = os.environ.get('CPNR', os.path.expanduser('~/repos/circuitpnr/target/release/cpnr'))
name = sys.argv[1]
sys.path.insert(0, HERE)
cfg = __import__('route_cfg').CFG[name]
X0, Y0 = 100.0, 80.0
ko = [{'layers': k.get('layers', ['F.Cu']), 'polygon': [[X0 + x, Y0 + y] for x, y in k['poly']],
       'tracks': True, 'vias': k.get('vias', True)} for k in cfg['keepouts']]
params = {'layers': ['F.Cu', 'B.Cu'], 'keepouts': ko, 'time_limit': cfg.get('time_limit', 120),
          'feedback_rounds': 3, 'via_cost': cfg.get('via_cost', 3.0), 'pitch': 0.05}
pcb = os.path.join(HW, name, name + '.kicad_pcb')
tmp = os.environ.get('TMPDIR', '/tmp')
src = os.path.join(tmp, name + '.unrouted.kicad_pcb')
shutil.copyfile(pcb, src)
out = os.path.join(tmp, name + '.routed.kicad_pcb')


def unconnected(path):
    rpt = os.path.join(tmp, name + '.route_check.rpt')
    subprocess.run(['kicad-cli', 'pcb', 'drc', '--refill-zones', '-o', rpt, path], capture_output=True)
    t = open(rpt).read()
    return t.count('[unconnected_items]')


# the result depends on the time limit (negotiation is cut off by time), so try a few variations
for attempt, (tl, vc) in enumerate(((cfg.get('time_limit', 120), cfg.get('via_cost', 3.0)),
                                    (cfg.get('time_limit', 120) * 2, 2.0), (cfg.get('time_limit', 120) * 2, 4.0),
                                    (cfg.get('time_limit', 120) * 3, 3.0))):
    params.update(time_limit=tl, via_cost=vc)
    cmd = [CPNR, 'route', src, '-o', out, '--params', json.dumps(params)]
    for n in cfg['nets'] or []:
        cmd += ['--nets', n if n.startswith('+') else '/' + n]
    r = subprocess.run(cmd, capture_output=True, text=True)
    if r.returncode != 0:
        print(r.stdout[-2000:], r.stderr[-2000:])
        sys.exit(1)
    n_open = unconnected(out)
    print(f'attempt {attempt + 1}: time_limit {tl}, via_cost {vc}: {n_open} unconnected')
    if n_open == 0:
        break
shutil.copyfile(out, pcb)
print('routed ->', pcb)
