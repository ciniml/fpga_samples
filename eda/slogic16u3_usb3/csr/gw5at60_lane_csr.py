#!/usr/bin/env python3
"""Derive a Gowin USB3 PHY SerDes CSR for Q0 lane N (GW5AT-60) from the Gowin-generated lane-2 CSR,
using the Gowin-generated lane-3 CSR to tell lane-specific writes from all-lane tables.
usage: lanecsr.py <lane2.csr> <lane3.csr> <N> > out.csr"""
import re, sys
p2, p3, N = sys.argv[1], sys.argv[2], int(sys.argv[3])
RE = re.compile(r'(\s*upar_write_driver\()(0x[0-9a-fA-F]+),(0x[0-9a-fA-F]+)(\).*)')
def load(p):
    return [(int(m.group(2), 16), int(m.group(3), 16)) for m in map(RE.match, open(p)) if m]
A3 = {a for a, v in load(p3)}
# address families of lane-specific registers: (base of lane 0, step per lane)
FAM = [(0x800200, 0x200, 0x200), (0x808200, 0x100, 0x100), (0x809000, 0x200, 0x200), (0x80a000, 0x200, 0x200),
       (0x801940, 0x30, 0x30), (0x8082dc, 0x200, 1), (0x808600, 8, 8), (0x808620, 8, 8), (0x808888, 4, 1)]
def shift(a):
    for base, step, size in FAM:
        lo = base + 2 * step
        if lo <= a < lo + size:
            return a - 2 * step + N * step
    return a
# all-lane tables: (base of lane 0, step, own value, other value)
TAB = [(0x800200, 0x200, 0x00, 0x55), (0x8082c0, 0x100, 0x210, 0x10), (0x809000, 0x200, 0x511, 0x11),
       (0x808824, 0x14, 0x13, 0x01), (0x80906c, 0x200, 0x10110, 0x20110)]
out = []
seen_tab = False
for line in open(p2):
    m = RE.match(line)
    if not m:
        out.append(line); continue
    a, v = int(m.group(2), 16), int(m.group(3), 16)
    a0, v0 = a, v
    drop = False
    if a == 0x800b91:
        v = 0xF000 | ((1 | (1 << N if N else 0)) << 8)
    elif a in A3 or a in (0x80946c,):
        done = False
        for base, step, own, other in TAB:
            for i in range(4):
                if a == base + i * step and v in (own, other) and not (base == 0x80906c and seen_tab):
                    v = own if (i == N and i != 0) or (i == N and base != 0x800200) else other
                    if base == 0x800200:
                        v = 0 if i in (0, N) else 0x55
                    done = True
        if not done and (a - 0x800202) % 0x200 == 0 and 0x800202 <= a <= 0x800802 and v == 0x550000:
            i = (a - 0x800202) // 0x200
            drop = i in (0, N)
        if a in (0x808480, 0x808484) and v == 0x14:
            a = shift(a); done = True
        if (a - 0x80906c) % 0x200 == 0 and 0x80906c <= a <= 0x80966c and v == 0x10110 and seen_tab:
            a = 0x80906c + 0x200 * N; done = True
        if not done and not drop and a not in A3:
            a = shift(a)
    else:
        a = shift(a)
        if a in (0x808610 + 8 * (N - 2) + 16,):  # placeholder, handled below
            pass
    # lane fields in values
    if a == 0x808620 + 8 * N and (v & 0xFF) == 0x16:
        v = 0x16 | (N << 8)
    if a == 0x808600 + 8 * N and (v & 0xFFF) == 0x11A:
        v = 0x11A | (N << 12)
    if a == 0x809020 + 0x200 * N and (v & 0xFF) == 0x7C:
        v = 0x80000 | (N << 8) | 0x7C
    if a == 0x80902c + 0x200 * N and (v & 0xFF) == 0x1C:
        v = 0x80000 | (N << 8) | 0x1C
    if a == 0x80966c and v in (0x10110, 0x20110):
        seen_tab = True
    if drop:
        continue
    if a0 == 0x800600 and v0 == 0 and N != 2:
        out.append(f"{m.group(1)}0x800600,0x00000055{m.group(4)}\n"); out.append(f"{m.group(1)}0x800602,0x00550000{m.group(4)}\n"); continue
    out.append(f"{m.group(1)}0x{a:06x},0x{v:08X}{m.group(4)}\n")
sys.stdout.write(''.join(out))
