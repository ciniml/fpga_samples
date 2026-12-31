#!/usr/bin/env python3
# SPDX-License-Identifier: BSL-1.0
# Copyright Kenta Ida 2026.
"""Raw 10 Gb/s receive words of the SLogic32U3 DUAL build (top.v trace with diag bit 4, usb3_dualphy.v u_eb2):
read the 1024 trace entries {valid, SerDes word [79:0]} around the change to 10 Gb/s and look for the 128b/132b
block structure under several bit layouts of the 80-bit word: a 4-bit block header (0011 / 1100) every 132 bits.

    usb3_drp.py --cable dap --write 0x800856 0x20000 --diag 19     # LB_NES, LFPS bypass + receiver assumed + raw
    usb3_rawtrace.py [-o raw.json] [-i raw.json]
"""
import argparse, json, os, sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import usb3_trace as T  # noqa: E402

W = 81


def read_raw(j):
    off = T.find_off(j)
    r = T.scan(j, off)
    if not (r >> 17) & 1:
        raise SystemExit(f'trace not complete (triggered={(r >> 16) & 1}): has the rate changed to 10 Gb/s since the diag write?')
    wp = (r >> 18) & 0x3FF
    ent = {}
    T.scan(j, off, 0)
    for i in range(1024):
        r = T.scan(j, off, (i + 1) % 1024)
        ent[(r >> 28) & 0x7FF] = (r >> 39) & ((1 << W) - 1)
    for i in [i for i in range(1024) if i not in ent]:
        T.scan(j, off, i)
        for _ in range(3):
            r = T.scan(j, off, i)
            if (r >> 28) & 0x7FF == i:
                ent[i] = (r >> 39) & ((1 << W) - 1)
                break
    return [ent[(wp + n) % 1024] for n in range(1024)]


def layouts():
    """name -> function(word80) -> list of bits in line order"""
    def bits(v, lo, n, msb):
        b = [(v >> (lo + k)) & 1 for k in range(n)]
        return b[::-1] if msb else b
    out = {}
    for msb in (False, True):
        m = 'msb' if msb else 'lsb'
        out[f'64 {m}'] = lambda v, msb=msb: bits(v, 0, 64, msb)
        out[f'80 {m}'] = lambda v, msb=msb: bits(v, 0, 80, msb)
        out[f'4x16of20 {m}'] = lambda v, msb=msb: sum((bits(v, 20 * s, 16, msb) for s in range(4)), [])
        out[f'4x16of20hi {m}'] = lambda v, msb=msb: sum((bits(v, 20 * s + 4, 16, msb) for s in range(4)), [])
        out[f'4x16 {m}'] = lambda v, msb=msb: sum((bits(v, 16 * s, 16, msb) for s in range(4)), [])
        out[f'5x16 {m}'] = lambda v, msb=msb: sum((bits(v, 16 * s, 16, msb) for s in range(5)), [])
        out[f'4x20 {m}'] = lambda v, msb=msb: sum((bits(v, 20 * s, 20, msb) for s in range(4)), [])
    # slot order reversed (slot 3 first)
    for msb in (False, True):
        m = 'msb' if msb else 'lsb'
        out[f'4x16of20 rev {m}'] = lambda v, msb=msb: sum((bits(v, 20 * s, 16, msb) for s in (3, 2, 1, 0)), [])
        out[f'64 rev16 {m}'] = lambda v, msb=msb: sum((bits(v, 16 * s, 16, msb) for s in (3, 2, 1, 0)), [])
    return out


def score(stream):
    """best phase of a 132-bit period with a valid 4-bit header: (fraction, phase, header order)"""
    best = (0.0, 0, '')
    n = (len(stream) - 4) // 132
    if n < 4:
        return best
    for ph in range(132):
        good = 0
        for k in range(n):
            h = stream[ph + 132 * k: ph + 132 * k + 4]
            good += h in ([0, 0, 1, 1], [1, 1, 0, 0])
        f = good / n
        if f > best[0]:
            best = (f, ph, '')
    return best


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('-o', '--out')
    ap.add_argument('-i', '--input')
    a = ap.parse_args()
    if a.input:
        ent = json.load(open(a.input))
    else:
        class Args:
            sim = None; freq = float(os.environ.get('JTAG_FREQ', '2e5')); cable = 'dap'; serial = None; any_device = True
        ent = read_raw(T.sp.open_jtag(Args()))
    if a.out:
        json.dump(ent, open(a.out, 'w'))
    v = [e & ((1 << 80) - 1) for e in ent if e >> 80 & 1]
    print(f'{len(ent)} entries, {len(v)} valid; distinct words {len(set(v))}; all-zero {sum(1 for x in v if x == 0)}')
    for x in v[:6]:
        print(f'  {x:020x}')
    if len(v) < 40:
        return
    # longest run of consecutive valid entries
    run, best_run, cur = [], [], []
    for e in ent:
        if e >> 80 & 1:
            cur.append(e & ((1 << 80) - 1))
        else:
            if len(cur) > len(best_run):
                best_run = cur
            cur = []
    if len(cur) > len(best_run):
        best_run = cur
    print(f'longest valid run {len(best_run)} words')
    res = []
    for name, f in layouts().items():
        stream = sum((f(x) for x in best_run[:300]), [])
        fr, ph, _ = score(stream)
        ones = sum(stream) / max(1, len(stream))
        res.append((fr, name, ph, ones))
    for fr, name, ph, ones in sorted(res, reverse=True):
        print(f'  {name:18s} header fraction {fr:.2f} at phase {ph:3d}  (ones {ones:.2f})')


if __name__ == '__main__':
    main()
