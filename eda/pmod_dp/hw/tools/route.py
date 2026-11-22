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
out = os.path.join(os.environ.get('TMPDIR', '/tmp'), name + '.routed.kicad_pcb')
cmd = [CPNR, 'route', pcb, '-o', out, '--params', json.dumps(params)]
for n in cfg['nets'] or []:
    cmd += ['--nets', n if n.startswith('+') else '/' + n]
r = subprocess.run(cmd, capture_output=True, text=True)
print(r.stdout[-3000:], r.stderr[-3000:])
if r.returncode == 0:
    shutil.copyfile(out, pcb)
    print('routed ->', pcb)
