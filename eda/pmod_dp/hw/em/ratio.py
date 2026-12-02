#!/usr/bin/env python3
# SPDX-License-Identifier: BSL-1.0
"""ratio.py <run dir>: |a_p| / |a_n| of the driven pair in a dp.py run (from its port_ut_* / port_it_* and the log).
The lumped ports realise slightly different amplitudes (up to 30 % here, depending on how the mesh falls on them),
which leaks common mode into the differential drive and spoils Scd21 / Scd11; dp.py --nscale <this> balances it."""
import os, re, sys
import numpy as np
R0 = 50.0

def wave(d, k, f):
    u, i = (np.loadtxt(f'{d}/port_{q}t_{k}', comments='%') for q in 'ui')
    ft = lambda x: np.array([np.sum(x[:, 1] * np.exp(-2j * np.pi * g * x[:, 0])) for g in f])
    return (ft(u) + R0 * ft(i)) / 2

d = sys.argv[1].rstrip('/'); f = np.array([1e9])
a = {int(m[3]): wave(d, int(m[1]), f) for m in re.finditer(r'port +(\d+) (\S+) +\(.*ex ([+-]\d)', open(d + '.log').read()) if int(m[3])}
print(f'{abs(a[1] / a[-1])[0]:.5f}')
