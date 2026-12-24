#!/usr/bin/env python3
# SPDX-License-Identifier: BSL-1.0
# Copyright Kenta Ida 2026.
"""SLogic32U3 DDR3 pin probe host (src/slogic32u3/top.v over JTAG, CMSIS-DAP / FT2232).

  ddr3_probe.py status
  ddr3_probe.py read --mr0 N10 [--rst L9] [--show]     init, MR0 = the listed balls high, ACT + READ, capture
  ddr3_probe.py scan-mr0                               every address candidate alone in MR0: who answers when
  ddr3_probe.py mpr --a2 BALL [--ba3 L6,L8]            MR3 MPR enable (A2 + two BA balls high), then READ

Known (SAMPLE statistics of the factory firmware, 2026-12-24): CS# P2, RAS# N7, CAS# R2, WE# P1, ODT N1,
CK N8/M8. BA0..2 among L6 / L8 / P11; CKE / RESET# among L9 / K8 / R10 / R11 (always high); M9 always low.
MR1 / MR2 / MR3 are cleared without knowing the bank order: an MRS with all address balls low goes to
every non-zero combination of the three BA candidates (BA2 = 1 hits the reserved MR4..MR7).
"""
import argparse, itertools, os, sys, time
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', '..', 'slogic16u3_probe', 'host'))
import slogic_probe as sp  # noqa: E402

OUT = ['P2', 'N7', 'R2', 'P1', 'N1', 'L9', 'K8', 'R10', 'R11', 'M9', 'N2', 'N9', 'L6', 'L7', 'L8', 'P11', 'N11',
       'N10', 'M10', 'R13', 'R12', 'N12', 'M11', 'L10', 'K10', 'R14', 'P13']
IN = ['R3', 'P3', 'R8', 'R9', 'L1', 'L2', 'M3', 'L3', 'M1', 'N4', 'M4', 'P5', 'N5', 'M5', 'L5', 'R4', 'R5', 'R6',
      'R7', 'N6', 'M6', 'P7']
CS, RAS, CAS, WE, ODT = 'P2', 'N7', 'R2', 'P1', 'N1'
CKRST = ['L9', 'K8', 'R10', 'R11']
BA = ['L6', 'L8', 'P11']
ADDR = [b for b in OUT if b not in (CS, RAS, CAS, WE, ODT, 'M9') and b not in CKRST and b not in BA]
L1, L2 = 225, 64
MAGIC = 0xDD03
NCAP = 128


class Dev:
    def __init__(self, a):
        class Args:
            sim = None
            cable = a.cable
            serial = a.serial
            freq = a.freq
            any_device = True
        self.j = sp.open_jtag(Args())
        # jtag_status.v oversamples TCK: the registers come out delayed by a bit or so (as usb3_trace.find_off)
        self.j.ir(0x42)
        raw = self.j.dr(L1 + 8, 0)
        for off in range(8):
            if (raw >> off) & 0xFFFF == MAGIC:
                self.off = off
                break
        else:
            raise SystemExit(f'ER1 magic not found (0x{raw & 0xFFFFFF:06x}): is slogic32u3_ddr3.fs loaded?')

    def w2(self, op, arg):
        self.j.ir(0x43)
        v = (1 << (L2 - 1)) | ((((op & 7) << 28) | (arg & 0xFFFFFFF)) << 32)
        self.j.dr(L2 + self.off, v << self.off)

    def er1(self):
        self.j.ir(0x42)
        r = self.j.dr(L1 + self.off, 0) >> self.off
        if r & 0xFFFF != MAGIC:
            raise IOError(f'ER1 magic 0x{r & 0xFFFF:04x}: is slogic32u3_ddr3.fs loaded?')
        return {'lock': (r >> 16) & 1, 'done': (r >> 17) & 3, 'running': (r >> 19) & 1, 'cap_done': (r >> 20) & 1,
                'rd_idx': (r >> 21) & 0x7F, 'sclk_cnt': (r >> 28) & 0x1FFFFF, 'data': r >> 49}

    def load(self, prog):
        if len(prog) > 64:
            raise SystemExit(f'{len(prog)} entries (max 64)')
        self.w2(1, 0)
        for e in prog:
            self.w2(2, e & 0xFFFFFF)
            self.w2(3, (e >> 24) & 0xFFFFFF)

    def run(self, prog, timeout=2.0):
        d0 = self.er1()['done']
        self.load(prog)
        self.w2(4, len(prog) - 1)
        t0 = time.time()
        while True:
            s = self.er1()
            if s['done'] != d0 and not s['running']:
                return s
            if time.time() - t0 > timeout:
                raise IOError('sequencer did not finish')

    def set_wl(self, wdly, dqs_pat):
        self.w2(7, wdly | (1 << 4) | ((dqs_pat & 0xFF) << 8))

    def set_write(self, pat, wdly):
        """pat[p] = 8 beats (bit b = beat b) for DQ/DM pin IN[4 + p]"""
        v = 0
        for p, x in enumerate(pat):
            v |= (x & 0xFF) << (p * 8)
        for w in range(6):
            self.w2(6, (w << 24) | ((v >> (24 * w)) & 0xFFFFFF))
        self.w2(7, wdly)

    def capture(self):
        rows = []
        for i in range(NCAP):
            self.w2(5, i)
            s = self.er1()
            if s['rd_idx'] != i:
                s = self.er1()
            rows.append(s['data'])
        return rows


def entry(pins, count=0, trig=False, wr=False):
    v = 0
    for i, b in enumerate(OUT):
        if pins.get(b, 0):
            v |= 1 << i
    return v | (int(trig) << 27) | (int(wr) << 28) | ((count & 0x7FFFF) << 29)


class Seq:
    def __init__(self, rst, low=()):
        self.rst = rst
        self.low = set(low)
        self.base = {CS: 1, RAS: 1, CAS: 1, WE: 1}
        self.p = []

    def ck(self, cke):
        d = dict(self.base)
        for b in CKRST:
            d[b] = 1 if (b == self.rst or cke) and b not in self.low else 0
        return d

    def des(self, n, trig=False):
        self.p.append(entry(self.ck(True), n - 1, trig))

    def cmd(self, cs, ras, cas, we, hi=(), trig=False, odt=None, wr=False):
        d = self.ck(True)
        d.update({CS: cs, RAS: ras, CAS: cas, WE: we, ODT: self.base.get(ODT, 0) if odt is None else odt})
        for b in hi:
            d[b] = 1
        self.p.append(entry(d, 0, trig, wr))

    def init(self, mr0_hi, mr_extra=()):
        d = dict(self.base)
        for b in CKRST:
            d[b] = 0
        self.p.append(entry(d, 20000 - 1))                        # RESET# / CKE low 200 us
        self.p.append(entry(self.ck(False), 50000 - 1))            # RESET# high, CKE low 500 us
        self.des(200)                                               # CKE high, tXPR
        for k in range(1, 8):                                       # MR1/2/3 (and reserved 4..7) = 0
            self.cmd(0, 0, 0, 0, [BA[i] for i in range(3) if (k >> i) & 1])
            self.des(16)
        for hi in mr_extra:
            self.cmd(0, 0, 0, 0, hi)
            self.des(16)
        self.cmd(0, 0, 0, 0, mr0_hi)                                # MR0 (BA all 0)
        self.des(16)
        self.cmd(0, 1, 1, 0, ['N2'])                                # ZQCL (A10 = N2 assumed)
        self.des(1000)                                              # tZQinit / tDLLK

    def pulse(self, ball):
        d = self.ck(True)
        d[ball] = 0
        self.p.append(entry(d, 2000 - 1))                           # 20 us low
        self.des(2000)

    def write_read(self, gap=20):
        self.cmd(0, 0, 1, 1)                                        # ACT bank 0 row 0
        self.des(8)
        self.cmd(0, 1, 0, 0, wr=True)                               # WRITE bank 0 col 0 (BL8)
        self.des(gap)
        self.cmd(0, 1, 0, 1, trig=True)                             # READ it back
        self.des(150)
        return self.p

    def wl(self, odt=False):
        """write leveling: DQS bursts only (no command); the capture covers them"""
        if odt:
            self.base[ODT] = 1
        self.des(100)
        d = self.ck(True)
        self.p.append(entry(d, 0, trig=True, wr=True))
        self.des(60)
        d = self.ck(True)
        self.p.append(entry(d, 0, trig=False, wr=True))
        self.des(60)
        return self.p

    def read(self, hi=(), rd2=False, odt=False):
        if odt:                                                     # ODT high from here on (Rtt_Nom test)
            self.base[ODT] = 1
            self.des(100)
        self.cmd(0, 0, 1, 1, trig=odt)                              # ACT bank 0 row 0
        self.des(8)
        self.cmd(0, 1, 0, 1, hi, trig=not odt)                      # READ bank 0 col 0 (+ the balls in hi)
        if rd2:                                                     # a second READ without ACT (A10 test)
            self.des(40)
            self.cmd(0, 1, 0, 1)
        self.des(150)
        return self.p


def analyse(rows):
    """per input pin: transitions and the first capture cycle with a transition (in samples)."""
    res = {}
    for p, b in enumerate(IN):
        bits = []
        for r in rows:
            v = (r >> (p * 8)) & 0xFF
            bits += [(v >> k) & 1 for k in range(8)]
        tr = [i for i in range(1, len(bits)) if bits[i] != bits[i - 1]]
        res[b] = (bits, tr)
    return res


def beats(res, start=None):
    """read data per DQ/DM pin: 8 beats sampled 2 samples after each DQS0 / DQS1 edge (edge aligned)"""
    out = {}
    for lane, dqs, pins in ((0, 'R3', IN[4:13]), (1, 'R8', IN[13:22])):
        tr = res[dqs][1]
        if len(tr) < 8:
            for b in pins:
                out[b] = None
            continue
        e = tr[:8]
        for b in pins:
            bits = res[b][0]
            out[b] = sum(bits[t + 2] << k for k, t in enumerate(e))
    return out


def show(res, pins=None, c0=0, c1=40):
    for b in (pins or IN):
        bits = res[b][0]
        print(f'{b:4s} ' + ' '.join(''.join(str(x) for x in bits[c * 8:(c + 1) * 8]) for c in range(c0, c1)))


def summary(res):
    s = []
    for b in IN:
        bits, tr = res[b]
        s.append(f'{b}:{len(tr)}' + (f'@{tr[0] / 8:.1f}' if tr else ''))
    return ' '.join(s)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('--cable', default='dap')
    ap.add_argument('--serial', default=None)
    ap.add_argument('--freq', type=float, default=2e5)
    sub = ap.add_subparsers(dest='cmd', required=True)
    sub.add_parser('status')
    s = sub.add_parser('read')
    s.add_argument('--mr0', default='', help='comma-separated balls high in MR0')
    s.add_argument('--extra', action='append', default=[], help='an extra MRS (balls high, comma-separated)')
    s.add_argument('--rst', default='L9')
    s.add_argument('--pulse', default='', help='after the init, take this ball low for 20 us (CKE or RESET#?)')
    s.add_argument('--odt', action='store_true', help='ODT high after the init; the capture starts at ACT')
    s.add_argument('--low', default='', help='CKE / RESET# candidates held low throughout')
    s.add_argument('--rdhi', default='', help='balls high in the READ command')
    s.add_argument('--rd2', action='store_true', help='second READ 41 cycles later, no ACT in between')
    s.add_argument('--show', action='store_true')
    s.add_argument('--c1', type=int, default=40)
    s = sub.add_parser('wr', help='write a BL8 pattern and read it back, for each write delay')
    s.add_argument('--wdly', default='0-15')
    s.add_argument('--rst', default='K8')
    s.add_argument('--seed', type=int, default=1)
    s.add_argument('--readonly', action='store_true', help='no WRITE: compare what is stored with the seed pattern')
    s.add_argument('--dm', default='0,0', help='DM0,DM1 beat masks (hex; a 1 masks that beat)')
    s.add_argument('--show', action='store_true')
    s = sub.add_parser('wl', help='write leveling: MR1 = BA0 + each A7 candidate, DQS bursts, which DQ the DRAM drives')
    s.add_argument('--rst', default='K8')
    s.add_argument('--cand', default='N9,L8,R13,R12,R14')
    s.add_argument('--dqs', default='3c,f0,c0,0f', help='DQS patterns (hex, bit 0 first)')
    s.add_argument('--odt', action='store_true', help='ODT high during the bursts')
    s = sub.add_parser('scan-mr0')
    s.add_argument('--rst', default='L9')
    s.add_argument('--base', default='', help='balls always high in MR0 besides the scanned one')
    a = ap.parse_args()
    d = Dev(a)
    st = d.er1()
    print(f"lock {st['lock']}  sclk {st['sclk_cnt'] / ((1 << 20) / 52.79e6) / 1e6:.2f} MHz (osc 52.79 MHz assumed)")
    if a.cmd == 'status':
        return
    if a.cmd == 'read':
        q = Seq(a.rst, [b for b in a.low.split(',') if b])
        q.init([b for b in a.mr0.split(',') if b], [[b for b in e.split(',') if b] for e in a.extra])
        if a.pulse:
            q.pulse(a.pulse)
        d.run(q.read([b for b in a.rdhi.split(',') if b], a.rd2, a.odt))
        res = analyse(d.capture())
        print(summary(res))
        if a.show:
            show(res, c1=a.c1)
    elif a.cmd == 'wr':
        import random
        rnd = random.Random(a.seed)
        pat = [0 if b in ('M3', 'R5') else rnd.randrange(256) for b in IN[4:]]
        dm0, dm1 = (int(x, 16) for x in a.dm.split(','))
        pat[IN[4:].index('M3')], pat[IN[4:].index('R5')] = dm0, dm1
        lo, hi = (int(x) for x in a.wdly.split('-')) if '-' in a.wdly else (int(a.wdly),) * 2
        for wd in range(lo, hi + 1):
            d.set_write(pat, wd)
            q = Seq(a.rst)
            q.init(['L10'])
            d.run(q.read() if a.readonly else q.write_read())
            res = analyse(d.capture())
            got = beats(res)
            ok = sum(1 for p, b in enumerate(IN[4:]) if b not in ('M3', 'R5') and got[b] == pat[p])
            if dm0 or dm1:
                lanes = {b: (dm0 if p < 9 else dm1) for p, b in enumerate(IN[4:])}
                ok = sum(1 for p, b in enumerate(IN[4:]) if b not in ('M3', 'R5') and got[b] is not None
                         and (got[b] & ~lanes[b] & 0xFF) == (pat[p] & ~lanes[b] & 0xFF))
                print('(DM: comparing the unmasked beats only)')
            print(f'wdly {wd:2d}: {ok}/16 DQ match  ' + ' '.join(
                f'{b}:{"--" if got[b] is None else format(got[b], "02x")}/{pat[p]:02x}' for p, b in enumerate(IN[4:])))
            if a.show:
                show(res, c1=30)
    elif a.cmd == 'wl':
        for x in [None] + a.cand.split(','):
            for dp in a.dqs.split(','):
                d.set_wl(2, int(dp, 16))
                q = Seq(a.rst)
                q.init(['L10'], [['N2'] + (x.split('+') if x else [])])
                d.run(q.wl(a.odt))
                res = analyse(d.capture())
                dq = ' '.join(f'{b}:{sum(res[b][0]) * 100 // len(res[b][0]):3d}' for b in IN[4:])
                print(f'{x or "-":4s} dqs {dp}: R3 tr {len(res["R3"][1]):2d}  high% {dq}')
    elif a.cmd == 'scan-mr0':
        base = [b for b in a.base.split(',') if b]
        for x in [None] + ADDR:
            q = Seq(a.rst)
            q.init(base + ([x] if x else []))
            d.run(q.read())
            res = analyse(d.capture())
            print(f'{x or "-":4s} {summary(res)}')


if __name__ == '__main__':
    main()
