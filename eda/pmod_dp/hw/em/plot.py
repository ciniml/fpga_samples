#!/usr/bin/env python3
# SPDX-License-Identifier: BSL-1.0
"""plot.py <before dir> <after dir> <out dir>: per section, rows = pairs, columns = Sdd21, Sdd11, Scd21, worst crosstalk, TDR"""
import sys, os, numpy as np, matplotlib
matplotlib.use('Agg'); import matplotlib.pyplot as plt
B, A, O = sys.argv[1:4]; os.makedirs(O, exist_ok=True)
C_B, C_A, INK, MUTED, GRID = '#8a8984', '#2a78d6', '#0b0b0b', '#52514e', '#e4e3df'
db = lambda s: 20 * np.log10(np.abs(s) + 1e-12)
SEC = {'ss': ('USB-C section J2 - U1 (Pmod_DP_TypeC)', ['CTX1', 'CTX2', 'CRX1', 'CRX2']),
       'main': ('Pmod_DP_Main J1 - caps - J2', ['L0', 'L1', 'L2', 'L3']),
       'ln': ('Pmod_DP_TypeC J1 - caps - U1', ['L0', 'L1', 'L2', 'L3'])}
GUIDE = {'Sdd21': (-7.5, 'above'), 'Sdd11': (-12, 'below'), 'Scd21': (-20, 'below'), 'XT': (-30, 'below')}
plt.rcParams.update({'font.size': 8, 'axes.edgecolor': MUTED, 'axes.labelcolor': MUTED, 'xtick.color': MUTED, 'ytick.color': MUTED,
                     'axes.titlesize': 8, 'axes.titlecolor': INK, 'lines.linewidth': 1.6})
for sec, (title, pairs) in SEC.items():
    fig, ax = plt.subplots(len(pairs), 5, figsize=(15, 2.5 * len(pairs)), squeeze=False)
    for r, p in enumerate(pairs):
        for v, col, ls, lab in ((B, C_B, '--', 'before (992b1c8)'), (A, C_A, '-', 'after')):
            d = np.load(f'{v}/{sec}_{p}/sparams.npz'); f = d['f_GHz']
            xt = np.max([db(d[k]) for k in d.files if 'EXT' in k], axis=0)
            for c, (k, y) in enumerate((('Sdd21', db(d['Sdd21'])), ('Sdd11', db(d['Sdd11'])), ('Scd21', db(d['Scd21'])), ('XT', xt))):
                ax[r][c].plot(f, y, ls, color=col, label=lab)
            ax[r][4].plot(d['tdr_t'] * 1e12, d['tdr_z'], ls, color=col, label=lab)
        for c, (k, name) in enumerate((('Sdd21', 'Sdd21 (dB)'), ('Sdd11', 'Sdd11 (dB)'), ('Scd21', 'Scd21 (dB)'), ('XT', 'worst NEXT/FEXT (dB)'))):
            a = ax[r][c]; g = GUIDE[k][0]
            a.axhline(g, color=MUTED, lw=0.8, ls=':'); a.axvline(2.5, color=GRID, lw=0.8)
            a.set_xlim(0, 8); a.set_ylim((-12, 0.5) if k == 'Sdd21' else (-70, 0))
            a.set_title(f'{p}  {name}', loc='left'); a.grid(color=GRID, lw=0.5)
            if r == len(pairs) - 1: a.set_xlabel('GHz')
        a = ax[r][4]; a.axhline(100, color=MUTED, lw=0.8, ls=':'); a.set_xlim(0, 600); a.set_ylim(40, 130)
        a.set_title(f'{p}  differential TDR, 25 ps edge (ohm)', loc='left'); a.grid(color=GRID, lw=0.5)
        if r == len(pairs) - 1: a.set_xlabel('round trip ps from the driven port')
        for a in ax[r]:
            for s in ('top', 'right'): a.spines[s].set_visible(False)
    ax[0][0].legend(frameon=False, loc='lower left')
    fig.suptitle(f'{title}: openEMS, JLC04161H-7628, guides dotted (Sdd21 > -7.5, Sdd11 < -12, Scd21 < -20, crosstalk < -30 dB at 2.5 GHz)', x=0.01, ha='left', color=INK, fontsize=10)
    fig.tight_layout(rect=(0, 0, 1, 0.97)); fig.savefig(f'{O}/em_{sec}.png', dpi=110); plt.close(fig)
    print('wrote', f'{O}/em_{sec}.png')
