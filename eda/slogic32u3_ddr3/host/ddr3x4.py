#!/usr/bin/env python3
# SPDX-License-Identifier: BSL-1.0
# Copyright Kenta Ida 2026.
"""SLogic32U3 DDR3 with the own controller (src/slogic32u3/top_x4.v, make X4=1) over JTAG.

  ddr3x4.py status
  ddr3x4.py window [--lat N] [--dly D] [--mpr]     24-slot sample window of every DQ bit (3 single-burst reads)
  ddr3x4.py mpr-scan [--step 4]                     IODELAY sweep on the MPR pattern: per bit, where it is stable
  ddr3x4.py cal [--seed S]                          read eye (MPR), latency / slot per bit and write offsets
  ddr3x4.py test --log2 24 [--seed S] [--cal FILE]  write 2^log2 bursts, read back, compare, bandwidth
The calibration result is kept in a JSON file (--cal, default host/ddr3x4_cal.json) and applied by test.

--usb: the logic analyzer bitstream instead (eda/usb3_device LA=1 LA_DDR=1, src/slogic32u3/la_s32.v): the same
operations over its USB vendor registers (0x40 / 0x41 operation word, 0x40..0x4C status), plus
  ddr3x4.py --usb mem on|off [--cal FILE]   apply the calibration and put the LA's group streams on the DDR3
"""
import argparse, json, os, sys, time
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', '..', 'slogic16u3_probe', 'host'))
import slogic_probe as sp  # noqa: E402

L1, L2, MAGIC = 416, 64, 0xDD34
PCLK_HZ = 52.79e6 * 23 / 3 / 4
TWEAK = None   # --tweak
CAL_FILE = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'ddr3x4_cal.json')
MR3_MPR = 0x0004


def xs32(x):
    x ^= (x << 13) & 0xFFFFFFFF
    x ^= x >> 17
    x ^= (x << 5) & 0xFFFFFFFF
    return x


def seed128(s):
    return [0x27D4EB2F ^ (s << 24), 0xC2B2AE35 ^ (s << 16), 0x85EBCA6B ^ (s << 8), 0x9E3779B9 ^ s]  # lane 0 first


def pattern(seed, n):
    """the first n bursts of the BIST stream as 128-bit ints"""
    x, out = seed128(seed), []
    for _ in range(n):
        out.append(sum(v << (32 * i) for i, v in enumerate(x)))
        x = [xs32(v) for v in x]
    return out


def bit_beats(burst, i):
    """the 8 beats of DQ bit i as a list"""
    return [(burst >> (16 * b + i)) & 1 for b in range(8)]


class Dev:
    def __init__(self, a):
        class Args:
            sim = None
            cable = a.cable
            serial = a.serial
            freq = a.freq
            any_device = True
        self.j = sp.open_jtag(Args())
        self.j.ir(0x42)
        raw = self.j.dr(L1 + 8, 0)
        for off in range(8):
            if (raw >> off) & 0xFFFF == MAGIC:
                self.off = off
                break
        else:
            raise SystemExit(f'ER1 magic not found (0x{raw & 0xFFFFFF:06x}): is the X4=1 bitstream loaded?')

    def status(self):
        self.j.ir(0x42)
        return self.fields(self.j.dr(L1 + self.off, 0) >> self.off)

    @staticmethod
    def fields(r):
        f = lambda lo, w: (r >> lo) & ((1 << w) - 1)  # noqa: E731
        return {'lock': f(16, 1), 'init': f(17, 1), 'mpr': f(18, 1), 'busy': f(19, 1), 'done': f(20, 4),
                'errors': f(24, 32), 'err_addr': f(56, 24), 'wr_cyc': f(80, 32), 'rd_cyc': f(112, 32),
                'refs': f(144, 16), 'err_bits': f(160, 128), 'cap': f(288, 128)}

    def op(self, op, arg):
        self.j.ir(0x43)
        w = ((op & 0xF) << 27) | (arg & 0x7FFFFFF)
        v = (1 << (L2 - 1)) | (w << 32)
        self.j.dr(L2 + self.off, v << self.off)

    # ---- configuration
    def cfg(self, lat, dq_ofs=2, dqs_ofs=2, odt=0, tweak=0):
        self.op(3, (lat & 31) | ((dq_ofs & 7) << 5) | ((dqs_ofs & 7) << 8) | ((odt & 1) << 11) | ((tweak & 3) << 12))

    def sel(self, bit, v):
        self.op(4, (bit & 15) | ((v & 31) << 4) | ((1 << 9) if bit < 0 else 0))

    def dly(self, bit, v):
        self.op(5, (bit & 15) | ((v & 255) << 4) | ((1 << 12) if bit < 0 else 0))

    def mrs(self, ba, v):
        self.op(6, ((ba & 7) << 14) | (v & 0x3FFF))
        time.sleep(0.01)

    def ckph(self, n):
        """move the CK clock (PLL clkout2) by n PLL phase steps (VCO period / 8 each; n < 0 earlier)"""
        while n:
            k = max(-255, min(255, n))
            self.op(8, (abs(k) << 1) | (1 if k > 0 else 0))
            time.sleep(0.01)
            n -= k

    def phy_phase(self, ph):
        """re-run the PHY reset, released on fclk cycle ph (0..3) of the pclk period, then the init"""
        self.op(9, ph & 3)
        time.sleep(0.05)
        self.op(7, 0)
        time.sleep(0.3)

    def pll_reset(self):
        """PLL reset: CLKDIV, the PHY and the controller restart as after a bitstream load"""
        self.op(10, 0)
        time.sleep(0.3)

    def out_dly(self, v, bank8=True, bank9=False):
        """output slot delay (0..7) of the bank 8 / bank 9 command pins"""
        self.op(11, (v & 7) | (bank8 << 3) | (bank9 << 4))

    def out_step(self, v, bank8=False, bank9=False, ck=False):
        """output IODELAY steps (0..255, 12.8 ps) of the bank 8 / bank 9 command pins / CK"""
        self.op(13, (v & 255) | (bank8 << 8) | (bank9 << 9) | (ck << 10))
        time.sleep(0.01)

    def a8_swap(self, k):
        """logical A8 on the pin file's A8 (0) or swapped with A9 / A11 / A13 (1 / 2 / 3)"""
        self.op(15, k & 3)

    def reset(self):
        self.op(7, 0)
        time.sleep(0.05)

    def run(self, mode, log2, seed=1, base=0, timeout=30.0):
        d0 = self.status()['done']
        self.op(2, base & 0xFFFFFF)
        self.op(1, (mode & 3) | ((log2 & 31) << 2) | ((seed & 255) << 7))
        t0 = time.time()
        while True:
            st = self.status()
            if st['done'] != d0 and not st['busy']:
                return st
            if time.time() - t0 > timeout:
                raise SystemExit('test did not complete')
            time.sleep(0.002 if log2 < 16 else 0.1)

    def window(self, base=0):
        """per DQ bit: the 24 samples of the read window (sel 0, 8, 16 for all bits)"""
        w = [[0] * 24 for _ in range(16)]
        for s in (0, 8, 16):
            self.sel(-1, s)
            cap = self.run(2, 0, base=base)['cap']
            for i in range(16):
                for b, v in enumerate(bit_beats(cap, i)):
                    w[i][s + b] = v
        return w



class UsbDev(Dev):
    """the logic analyzer bitstream (eda/usb3_device LA=1 LA_DDR=1): the operation words and the status over
    the vendor requests 0x03 (register write: wValue data, wIndex address) / 0x04 (read: 4 bytes)"""
    VID, PID = 0x1209, 0x0001

    def __init__(self, a):
        import usb.core
        self.u = usb.core.find(idVendor=self.VID, idProduct=self.PID)
        if self.u is None:
            raise SystemExit(f'USB device {self.VID:04x}:{self.PID:04x} not found (LA=1 LA_DDR=1 bitstream?)')
        # hold interface 0 (Windows / WinUSB: libusb otherwise claims and releases it around every control
        # transfer, and one fails with "in use" when another program opens the device meanwhile)
        import usb.util
        usb.util.claim_interface(self.u, 0)
        if self.status_raw() & 0xFFFF != MAGIC:
            raise SystemExit(f'DDR status magic not found (0x{self.status_raw() & 0xFFFF:04x}): LA_DDR=1 bitstream?')

    def wr(self, addr, v):
        self.u.ctrl_transfer(0x40, 0x03, v & 0xFFFF, addr, None, 1000)

    def rd(self, addr):
        return int.from_bytes(bytes(self.u.ctrl_transfer(0xC0, 0x04, 0, addr, 4, 1000)), 'little')

    def status_raw(self):
        r = 0
        for i in range(13):      # 0x42 = word index, then read it (at 0x40)
            self.wr(0x42, i)
            r |= self.rd(0x40) << (32 * i)
        return r

    def status(self):
        return self.fields(self.status_raw())

    def op(self, op, arg):
        w = ((op & 0xF) << 27) | (arg & 0x7FFFFFF)
        self.wr(0x40, w & 0xFFFF)
        self.wr(0x41, w >> 16)

    def mem(self, on):
        """LaCore register 0x30: the group streams through the memory; returns its status word"""
        self.wr(0x30, 1 if on else 0)
        time.sleep(0.01)
        return self.rd(0x30)


def wstr(w):
    return ''.join(str(v) for v in w)


def find(w, pat):
    """positions p where w[p:p+8] == pat"""
    return [p for p in range(17) if w[p:p + 8] == pat]


def cmd_window(d, a):
    d.cfg(a.lat, a.dq_ofs, a.dqs_ofs, a.odt)
    d.dly(-1, a.dly)
    if a.mpr:
        d.mrs(3, MR3_MPR)
    w = d.window(a.base)
    if a.mpr:
        d.mrs(3, 0)
    for i in range(16):
        print(f'DQ{i:2d} {wstr(w[i])}')


def mpr_scan(d, lat_list, step):
    """{bit: {dly: (lat, window)}} with the MPR pattern; returns per bit the dly values where a clean alternating
    run of >= 8 samples is seen identically twice"""
    d.mrs(3, MR3_MPR)
    res = {i: {} for i in range(16)}
    for lat in lat_list:
        d.cfg(lat)
        for dl in range(0, 256, step):
            d.dly(-1, dl)
            w1 = d.window()
            w2 = d.window()
            for i in range(16):
                if w1[i] != w2[i]:
                    continue
                s = wstr(w1[i])
                for p in range(17):
                    if s[p:p + 8] in ('01010101', '10101010'):
                        res[i].setdefault(dl, []).append((lat, p, s))
                        break
    d.mrs(3, 0)
    return res


def runs(vals):
    """longest run of consecutive values (sorted list) as (start, end)"""
    best, cur = None, None
    for v in vals:
        if cur and v == cur[1] + 1:
            cur = (cur[0], v)
        else:
            cur = (v, v)
        if best is None or cur[1] - cur[0] > best[1] - best[0]:
            best = cur
    return best


def cmd_mpr_scan(d, a):
    lat = a.lat
    d.cfg(lat)
    res = mpr_scan(d, [lat], a.step)
    for i in range(16):
        ok = sorted(res[i])
        line = ''.join('#' if dl in res[i] else '.' for dl in range(0, 256, a.step))
        print(f'DQ{i:2d} {line}')


def cmd_cal(d, a):
    """1. read latency and eye per bit on the MPR pattern, 2. write offsets and slot select with written data"""
    step = a.step
    # 1. find a latency with the MPR burst inside the window for all bits at dly 0
    d.mrs(3, MR3_MPR)
    d.dly(-1, 0)
    lat_ok = None
    for lat in range(2, 20):
        d.cfg(lat)
        w = d.window()
        n = sum(1 for i in range(16) if '01010101' in wstr(w[i])[2:22] or '10101010' in wstr(w[i])[2:22])
        print(f'lat {lat:2d}: {n:2d}/16 bits see the MPR burst  ' + ' '.join(wstr(w[i]) for i in (0, 8)))
        if n == 16 and lat_ok is None:
            lat_ok = lat
    d.mrs(3, 0)
    if lat_ok is None:
        raise SystemExit('no latency with the MPR pattern on all bits')
    # take one later so that the delay sweep (up to ~2.6 slots later) stays inside the window
    lat = lat_ok
    d.cfg(lat)
    res = mpr_scan(d, [lat], step)
    eye = {}
    for i in range(16):
        dls = sorted(res[i])
        r = runs([x // step for x in dls])
        if r is None:
            raise SystemExit(f'DQ{i}: no stable MPR sampling at any delay')
        c = (r[0] + r[1]) // 2 * step
        eye[i] = c
        print(f'DQ{i:2d} stable dly {r[0] * step}..{r[1] * step} -> {c}')
    for i in range(16):
        d.dly(i, eye[i])
    # 2. write offsets: write a known stream, look for burst 0 in the window of every bit
    pat = pattern(a.seed, 1)[0]
    best = None
    for dqs_ofs in range(8):
        for dq_ofs in range(8):
            d.cfg(lat, dq_ofs, dqs_ofs, a.odt)
            d.run(1, 4, a.seed, base=0)
            w = d.window(0)
            pos = [find(w[i], bit_beats(pat, i)) for i in range(16)]
            n = sum(1 for p in pos if p)
            if n:
                print(f'dq_ofs {dq_ofs} dqs_ofs {dqs_ofs}: {n:2d}/16 bits  pos {[p[0] if p else None for p in pos]}')
            if n == 16 and best is None:
                best = (dq_ofs, dqs_ofs, [p[0] for p in pos])
    if best is None:
        raise SystemExit('no write offset gives the written data on all bits')
    dq_ofs, dqs_ofs, pos = best
    # DQ and DQS together: take the middle of the DQ offsets that work with this DQS offset
    good = []
    for o in range(8):
        d.cfg(lat, o, dqs_ofs, a.odt)
        d.run(1, 4, a.seed, base=0)
        w = d.window(0)
        if all(find(w[i], bit_beats(pat, i)) for i in range(16)):
            good.append(o)
    dq_ofs = good[len(good) // 2]
    d.cfg(lat, dq_ofs, dqs_ofs, a.odt)
    d.run(1, 4, a.seed, base=0)
    w = d.window(0)
    pos = [find(w[i], bit_beats(pat, i))[0] for i in range(16)]
    for i in range(16):
        d.sel(i, pos[i])
    st = d.run(3, 12, a.seed + 1, base=0x1000)
    print(f'lat {lat} dq_ofs {dq_ofs} (ok {good}) dqs_ofs {dqs_ofs} sel {pos} dly {[eye[i] for i in range(16)]}')
    print(f'check 64 KiB: errors {st["errors"]} err_bits {st["err_bits"]:032x}')
    cal = {'lat': lat, 'dq_ofs': dq_ofs, 'dqs_ofs': dqs_ofs, 'odt': a.odt, 'sel': pos, 'dly': [eye[i] for i in range(16)]}
    with open(a.cal, 'w') as fh:
        json.dump(cal, fh)
    print(f'saved {a.cal}')


def cmd_cal2(d, a):
    """1. read: latency, per-bit IODELAY eye and the burst start (sel) from the MPR burst itself (the idle
    bus is high around it, the burst is 0 1 0 1 ...), so the read side is right in absolute terms;
    2. write: DQ / DQS offsets with single isolated bursts (a stream can hide a shifted write behind a
    shifted read select)"""
    step = a.step
    d.mrs(3, MR3_MPR)
    lat = None
    # (the IDES sampling phase differs from load to load: at one delay every bit can sit on an edge)
    for dl0 in (0, 48, 96, 144):
        d.dly(-1, dl0)
        for lt in range(4, 20):
            d.cfg(lt)
            w = d.window()
            ps = [wstr(w[i]).find('10101010') for i in range(16)]
            print(f'dly {dl0:3d} lat {lt:2d}: burst start per bit {[p + 1 if p >= 0 else None for p in ps]}')
            found = [p for p in ps if p >= 0]
            if len(found) >= 12 and all(1 <= p <= 12 for p in found):   # some bits may sit on an edge
                lat = lt
                break
        if lat is not None:
            break
    d.mrs(3, 0)
    if lat is None:
        raise SystemExit('no latency with the MPR burst inside the window on all bits')
    d.cfg(lat)
    res = mpr_scan(d, [lat], step)
    eye = {}
    for i in range(16):
        # one eye = one burst position p in the window: across a slot boundary p moves by one, and the
        # flicker between two eyes can be narrower than the step (two eyes would merge into one wide run
        # with its centre on the boundary)
        byp = {}
        for dl, hits in res[i].items():
            byp.setdefault(hits[0][1], []).append(dl // step)
        rs = [runs(sorted(v)) for v in byp.values()]
        r = max(rs, key=lambda x: x[1] - x[0]) if rs else None
        if r is None:
            raise SystemExit(f'DQ{i}: no stable MPR sampling at any delay')
        eye[i] = (r[0] + r[1]) // 2 * step
        print(f'DQ{i:2d} stable dly {r[0] * step}..{r[1] * step} -> {eye[i]}')
    for i in range(16):
        d.dly(i, eye[i])
    d.mrs(3, MR3_MPR)
    w = d.window()
    d.mrs(3, 0)
    sel = []
    for i in range(16):
        s = wstr(w[i])
        # the burst 0 1 0 1 0 1 0 1 ends into the idle-high bus (before it the bus is high or low)
        ps = [p for p in range(16) if s[p:p + 8] == '01010101' and s[p + 8] == '1']
        if not ps:
            raise SystemExit(f'DQ{i}: MPR burst not found at the eye centre: {s}')
        sel.append(ps[-1])
        d.sel(i, ps[-1])
    print(f'lat {lat} sel {sel}')
    good = {}
    for dqs in range(8):
        for dq in range(8):
            d.cfg(lat, dq, dqs, a.odt)
            e = 0
            for seed, base in ((3, 0x40), (4, 0x1230), (5, 0x7f)):
                e += d.run(3, 0, seed, base=base)['errors']
            e += d.run(3, 2, 6, base=0x300)['errors']
            if e == 0:
                good.setdefault(dqs, []).append(dq)
    print(f'write offsets with no error (dqs: [dq]): {good}')
    if not good:
        raise SystemExit('no write offset passes the isolated burst test')
    dqs = max(good, key=lambda k: (len(good[k]), -abs(k - 2)))
    dq = good[dqs][len(good[dqs]) // 2]
    d.cfg(lat, dq, dqs, a.odt)
    # 3. read eye per bit on written random data (the MPR pattern has less ISI and looks wider)
    d.run(1, 14, a.seed + 2, base=0, timeout=60)
    # two passes: a bit with errors at its MPR centre makes every other bit's sweep fail in the first
    for i in [b for _ in range(2) for b in range(16)]:
        ok = []
        for dl in range(0, 256, 8):
            d.dly(i, dl)
            st = d.run(2, 14, a.seed + 2, base=0, timeout=60)
            if st['errors'] == 0:
                ok.append(dl // 8)
        r = runs(ok) if ok else None
        if r is None or not (r[0] * 8 <= eye[i] + 16 and eye[i] - 16 <= r[1] * 8):
            # keep the MPR centre if the data eye is not around it (another sel would be needed)
            print(f'DQ{i:2d} data eye {None if r is None else (r[0] * 8, r[1] * 8)}: keep {eye[i]}')
        else:
            eye[i] = (r[0] + r[1]) // 2 * 8
            print(f'DQ{i:2d} data eye {r[0] * 8}..{r[1] * 8} -> {eye[i]}')
        d.dly(i, eye[i])
    st = d.run(3, 16, a.seed + 1, base=0, timeout=60)
    print(f'lat {lat} dq_ofs {dq} dqs_ofs {dqs} sel {sel} dly {[eye[i] for i in range(16)]}')
    print(f'check 1 MiB: errors {st["errors"]}' + (f' first 0x{st["err_addr"]:06x}' if st['errors'] else ''))
    cal = {'lat': lat, 'dq_ofs': dq, 'dqs_ofs': dqs, 'odt': a.odt, 'sel': sel, 'dly': [eye[i] for i in range(16)]}
    with open(a.cal, 'w') as fh:
        json.dump(cal, fh)
    print(f'saved {a.cal}')


def apply_cal(d, path):
    with open(path) as fh:
        c = json.load(fh)
    d.cfg(c['lat'], c['dq_ofs'], c['dqs_ofs'], c['odt'], TWEAK if TWEAK is not None else c.get('tweak', 0))
    for i in range(16):
        d.sel(i, c['sel'][i])
        d.dly(i, c['dly'][i])
    return c


def cmd_test(d, a):
    apply_cal(d, a.cal)
    st = d.run(3, a.log2, a.seed, base=a.base, timeout=120)
    n = 1 << a.log2
    wbw = n * 16 / (st['wr_cyc'] / PCLK_HZ) / 1e6 if st['wr_cyc'] else 0
    rbw = n * 16 / (st['rd_cyc'] / PCLK_HZ) / 1e6 if st['rd_cyc'] else 0
    print(f'{n * 16 / 2**20:.1f} MiB  errors {st["errors"]} (bursts)' +
          (f' first at 0x{st["err_addr"]:06x} bits {st["err_bits"]:032x}' if st['errors'] else ''))
    print(f'write {st["wr_cyc"]} cycles = {wbw:.0f} MB/s ({n / st["wr_cyc"]:.3f} bursts/pclk), '
          f'read {st["rd_cyc"]} cycles = {rbw:.0f} MB/s ({n / st["rd_cyc"]:.3f} bursts/pclk), refreshes {st["refs"]}')


def cmd_mem(d, a):
    if not a.usb:
        raise SystemExit('mem: with --usb (the logic analyzer bitstream)')
    if a.state == 'on':
        apply_cal(d, a.cal)
    v = d.mem(a.state == 'on')
    print(f'LA memory: set {v & 1}, in use {(v >> 1) & 1}, ready {(v >> 2) & 1}, bursts held {v >> 7}')


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('--usb', action='store_true', help='the logic analyzer bitstream (USB vendor registers)')
    ap.add_argument('--cable', default='dap')
    ap.add_argument('--serial', default=None)
    ap.add_argument('--freq', type=float, default=2e5)
    ap.add_argument('--cal', default=CAL_FILE)
    ap.add_argument('--cmd-dly', default=None,
                    help='SLOT,B8,B9,CK: bank 8 slot delay and the output IODELAY steps of the bank 8 / bank 9 '
                         'command pins and CK; applied before the command, followed by a controller reset (init)')
    ap.add_argument('--tweak', type=int, default=None,
                    help='controller bring-up bits (op 3 arg[13:12]): 1 no auto precharge, 2 one more pclk on the bank timers')
    ap.add_argument('--a8', type=int, default=None, help='logical A8 swap (op 15): 0 none, 1 / 2 / 3 with A9 / A11 / A13')
    ap.add_argument('--pclk-mhz', type=float, default=None, help='pclk for the bandwidth figures (CK / 4)')
    sub = ap.add_subparsers(dest='cmd', required=True)
    sub.add_parser('status')
    s = sub.add_parser('window')
    s.add_argument('--lat', type=int, default=6)
    s.add_argument('--dly', type=int, default=0)
    s.add_argument('--dq-ofs', type=int, default=2)
    s.add_argument('--dqs-ofs', type=int, default=2)
    s.add_argument('--odt', type=int, default=0)
    s.add_argument('--base', type=int, default=0)
    s.add_argument('--mpr', action='store_true')
    s = sub.add_parser('mpr-scan')
    s.add_argument('--lat', type=int, default=6)
    s.add_argument('--step', type=int, default=4)
    s = sub.add_parser('cal')
    s.add_argument('--seed', type=int, default=5)
    s.add_argument('--step', type=int, default=4)
    s.add_argument('--odt', type=int, default=0)
    s = sub.add_parser('cal2')
    s.add_argument('--seed', type=int, default=5)
    s.add_argument('--step', type=int, default=4)
    s.add_argument('--odt', type=int, default=0)
    s = sub.add_parser('mem')
    s.add_argument('state', choices=['on', 'off'])
    s = sub.add_parser('test')
    s.add_argument('--log2', type=int, default=20)
    s.add_argument('--seed', type=int, default=1)
    s.add_argument('--base', type=int, default=0)
    a = ap.parse_args()
    global TWEAK
    TWEAK = a.tweak
    global PCLK_HZ
    if a.pclk_mhz:
        PCLK_HZ = a.pclk_mhz * 1e6
    d = UsbDev(a) if a.usb else Dev(a)
    if a.a8 is not None:
        d.a8_swap(a.a8)
    if a.cmd_dly:
        sl, b8, b9, ck = (int(v) for v in a.cmd_dly.split(','))
        d.out_dly(sl, True, False)
        d.out_step(b8, bank8=True)
        d.out_step(b9, bank9=True)
        d.out_step(ck, ck=True)
        d.reset()
        time.sleep(0.3)
    st = d.status()
    print(f"lock {st['lock']} init {st['init']} mpr {st['mpr']} busy {st['busy']} done {st['done']} refs {st['refs']}")
    if a.cmd == 'status':
        return
    if not st['init']:
        raise SystemExit('controller not initialised')
    {'window': cmd_window, 'mpr-scan': cmd_mpr_scan, 'cal': cmd_cal, 'cal2': cmd_cal2, 'test': cmd_test,
     'mem': cmd_mem}[a.cmd](d, a)


if __name__ == '__main__':
    main()
