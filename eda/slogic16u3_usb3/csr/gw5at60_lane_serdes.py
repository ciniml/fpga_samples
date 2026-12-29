#!/usr/bin/env python3
"""serdes.v (GTR12 quad instance wrapper of the Gowin USB 3.0 PHY IP, lane 2) -> the same wiring for lane N.
usage: laneserdes.py <ip/serdes.v> <N>"""
import re, sys
src, N = open(sys.argv[1]).read(), int(sys.argv[2])
S = 2
def swap(s, a, b):
    s = s.replace(a, '\x00'); s = s.replace(b, a); return s.replace('\x00', b)
for fmt in ('ln%d', 'lane%d', 'LN%d', 'LANE%d'):
    src = swap(src, fmt % S, fmt % N)
# DRP channel slices of the arbiter
for w, lo in ((1, 0), (24, 0), (32, 0), (8, 0)):
    pass
def sl(w, n): return '[%d:%d]' % (w * n + w - 1, w * n)
out = []
for line in src.splitlines(True):
    if '({upar_arbiter_wrap' not in line:   # the arbiter's own bus concatenations list all four channels: keep them
        for w in (24, 32, 8):
            line = swap(line, sl(w, S), sl(w, N))
        line = re.sub(r'(_drp_(?:wren_i|rden_i|clk_o|resp_o|rdvld_o|ready_o))\[(\d)\]', lambda m: m.group(1) + '[' + str({S: N, N: S}.get(int(m.group(2)), int(m.group(2)))) + ']', line)
    out.append(line)
sys.stdout.write(''.join(out))
