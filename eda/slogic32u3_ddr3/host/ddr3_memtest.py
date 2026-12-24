#!/usr/bin/env python3
# SPDX-License-Identifier: BSL-1.0
# Copyright Kenta Ida 2026.
"""SLogic32U3 DDR3 IP memory test host (src/slogic32u3/top_ip.v, make IP=1) over JTAG.

  ddr3_memtest.py status
  ddr3_memtest.py run --log2 24 [--seed 3]    write 2^log2 BL8 bursts (16 bytes each) from 0, read back, compare
"""
import argparse, os, sys, time
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', '..', 'slogic16u3_probe', 'host'))
import slogic_probe as sp  # noqa: E402

L1, L2, MAGIC = 198, 64, 0xDD3A
CLK_HZ = 52.79e6 * 23 / 3 / 4      # clk_out = memory_clk / 4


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
            raise SystemExit(f'ER1 magic not found (0x{raw & 0xFFFFFF:06x}): is the IP=1 bitstream loaded?')

    def status(self):
        self.j.ir(0x42)
        r = self.j.dr(L1 + self.off, 0) >> self.off
        return {'lock': (r >> 17) & 1, 'calib': (r >> 18) & 1, 'busy': (r >> 19) & 1, 'done': (r >> 20) & 0xF,
                'err_addr': (r >> 24) & 0xFFFFFF, 'errors': (r >> 48) & 0xFFFFFFFF,
                'wr_cyc': (r >> 80) & 0xFFFFFFFF, 'rd_cyc': (r >> 112) & 0xFFFFFFFF,
                'dbg1': (r >> 144) & 0xFF, 'dbg2': (r >> 152) & 0xFF, 'dbg3': (r >> 160) & 0x3F, 'dbg4': (r >> 166) & 0xFFFF}

    def start(self, log2, seed):
        self.j.ir(0x43)
        v = (1 << (L2 - 1)) | ((((1 << 28) | ((seed & 0xF) << 24) | (log2 & 0x1F))) << 32)
        self.j.dr(L2 + self.off, v << self.off)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('--cable', default='dap')
    ap.add_argument('--serial', default=None)
    ap.add_argument('--freq', type=float, default=2e5)
    sub = ap.add_subparsers(dest='cmd', required=True)
    sub.add_parser('status')
    s = sub.add_parser('run')
    s.add_argument('--log2', type=int, default=20)
    s.add_argument('--seed', type=int, default=1)
    a = ap.parse_args()
    d = Dev(a)
    st = d.status()
    print(f"lock {st['lock']} calib {st['calib']} busy {st['busy']} done {st['done']}  dbg1 {st['dbg1']:02x}"
          f" dbg2 {st['dbg2']:02x} dbg3 {st['dbg3']:02x} dbg4 {st['dbg4']:04x}")
    if a.cmd == 'status':
        return
    if not st['calib']:
        raise SystemExit('init_calib_complete is low')
    d0 = st['done']
    d.start(a.log2, a.seed)
    t0 = time.time()
    while True:
        time.sleep(0.2)
        st = d.status()
        if st['done'] != d0 and not st['busy']:
            break
        if not st['busy'] and time.time() - t0 > 2:
            print('test ended without completing the read pass (timeout or no data)')
            break
    nbytes = 16 << a.log2
    print(f"{nbytes / 2**20:.1f} MiB  errors {st['errors']}" + (f" (first at burst 0x{st['err_addr']:06x})" if st['errors'] else ''))
    print(f"write {nbytes / (st['wr_cyc'] / CLK_HZ) / 1e6:.0f} MB/s  read {nbytes / (st['rd_cyc'] / CLK_HZ) / 1e6:.0f} MB/s"
          f"  (clk_out {CLK_HZ / 1e6:.2f} MHz assumed)")


if __name__ == '__main__':
    main()
