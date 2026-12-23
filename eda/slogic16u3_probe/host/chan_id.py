#!/usr/bin/env python3
# SPDX-License-Identifier: BSL-1.0
# Copyright Kenta Ida 2026.
"""Identify LA channels from SAMPLE snapshots taken while the factory firmware runs.

The RPi Pico (rust-dap, branch slogic-pwm-id) drives 8 LA inputs with 125 kHz PWM, input k
at duty (k + 1) / 9. A randomly timed SAMPLE snapshot reads such a pad as 1 with probability
(k + 1) / 9, so the ones fraction of each toggling cell names the input. Cells are translated
to balls with the map-bsr result (the 'follow' cell of each ball).

  chan_id.py sample.json bsrmap.json [--base 0]
"""
import argparse, json


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('sample')
    ap.add_argument('bsrmap')
    ap.add_argument('--base', type=int, default=0, help='LA channel number of the PWM input with duty 1/9')
    a = ap.parse_args()
    snaps = [int(x, 16) for x in json.load(open(a.sample))['snapshots']]
    cell_ball = {}
    for ball, v in json.load(open(a.bsrmap)).items():
        for c in v.get('follow', []):
            cell_ball.setdefault(c, []).append(ball)
    n = len(snaps)
    print(f'{n} snapshots')
    print(' cell  ball      ones   duty*9  -> channel')
    for c in range(max(x.bit_length() for x in snaps)):
        b = [(x >> c) & 1 for x in snaps]
        t = sum(b[i] != b[i + 1] for i in range(n - 1))
        if not t:
            continue
        f = sum(b) / n
        k = round(f * 9) - 1
        ch = f'CH{a.base + k}' if 0 <= k < 8 else '?'
        print(f' {c:4d}  {",".join(cell_ball.get(c, ["-"])):8s} {f:5.3f}  {f * 9:5.2f}   -> {ch}')


if __name__ == '__main__':
    main()
