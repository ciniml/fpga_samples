#!/usr/bin/env python3
"""Read / write SerDes quad registers of the Tang Console 60K GEN2 build over JTAG (top.v ER2 commands).

  usb3_drp.py --cable ftdi --serial 2025030317 --read 0x8085d4
  usb3_drp.py --cable ftdi --serial 2025030317 --write 0x8085d4 0x00077771
  usb3_drp.py ... --csr file.csr          # replay every upar_write_driver(addr,val) line of a CSR file
  usb3_drp.py ... --diag 3                # DUAL (SLogic32U3): run-time diagnostics, [0] LFPS bypass (SerDes
                                          # loopback at 10 Gb/s), [1] receiver assumed after 200 us, [2] Gen2 block
                                          # header bit order and [3] 80-bit word layout inverted (G2_HDR_REV / G2_MAP),
                                          # [4] raw 10 Gb/s receive words in the trace (usb3_rawtrace.py), [5] PHY held
                                          # at 10 Gb/s, [6] lane resets held; 0 = off

Register values of interest (Q0 Lane 3, from serdes_toml_to_csr --comment diffs, 2026-12-17):
  manual RX EQ: 0x8009a7=0x60000000, 0x8009a2=att_boost<<16 | 0x10000, 0x8085d4=att x4 nibbles | 1, 0x8085d0=boost x4 nibbles | 1
  rx_eq_bias: 0x800ad4 bits [7:4]; squelch sr_sd_thsel: 0x80085c bits [6:4]
  manual TX FFE: 0x808534=0xF000, 0x808538=c1<<8 | cm, 0x8085d8=0x10
"""
import argparse, os, re, sys, time
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', '..', 'slogic16u3_probe', 'host'))
import slogic_probe as sp  # noqa: E402
import usb3_trace as ut    # noqa: E402

L2 = ut.L2
XIDX = 0x7F8   # entry index that shows {done count, timeout, read data}


def cmd(j, off, sub, payload):
    v = (1 << (L2 - 1)) | (((1 << 27) | (sub << 25) | (payload & 0xFFFFFF)) << (L2 - 32))
    j.dr(L2 + off, v << off)


def status(j, off):
    raw = ut.scan(j, off, XIDX)
    raw = ut.scan(j, off)           # the entry shown follows the index one capture later
    ent = (raw >> 39) & ((1 << 121) - 1)
    return (ent >> 33) & 0xFF, (ent >> 32) & 1, ent & 0xFFFFFFFF


def access(j, off, addr, val=None, timeout=1.0):
    cnt0, _, _ = status(j, off)
    cmd(j, off, 0, addr)
    if val is None:
        cmd(j, off, 3, 0)
    else:
        cmd(j, off, 1, val & 0xFFFF)
        cmd(j, off, 2, (val >> 16) & 0xFFFF)
    t0 = time.time()
    while True:
        cnt, tmo, rd = status(j, off)
        if cnt != cnt0:
            if tmo:
                raise IOError(f'register access 0x{addr:06x} timed out (no ready / rdvld from the arbiter)')
            return rd
        if time.time() - t0 > timeout:
            raise IOError(f'no completion for 0x{addr:06x} (done count stays {cnt0})')


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('--cable', default='ftdi')
    ap.add_argument('--serial', default=None)
    ap.add_argument('--read', type=lambda x: int(x, 0), nargs='+', metavar='ADDR')
    ap.add_argument('--write', type=lambda x: int(x, 0), nargs=2, action='append', metavar=('ADDR', 'VAL'))
    ap.add_argument('--csr', help='replay the writes of a CSR file')
    ap.add_argument('--diag', type=lambda x: int(x, 0), help='DUAL: run-time diagnostics [9:0] (ER2 bit 26 command; [7] Gen2 CREDIT_HP timeouts ignored, [8] Type 1 sent without credits, [9] Gen1 only: no SCD1, a 10G host falls back to 5G)')
    a = ap.parse_args()

    class Args:
        sim = None; freq = float(os.environ.get('JTAG_FREQ', '1e6')); cable = a.cable; serial = a.serial; any_device = a.cable == 'ftdi' or os.environ.get('ANY_DEVICE') == '1'
    j = sp.open_jtag(Args())
    off = ut.find_off(j)
    if a.diag is not None:
        # ER2 word: bit 30 = 0, bit 27 = 0, bit 26 = 1, [25:24] = 0, [6:0] = the diagnostics (top.v diag_o)
        v = (1 << (L2 - 1)) | (((1 << 26) | (a.diag & 1023)) << (L2 - 32))
        j.dr(L2 + off, v << off)
        print(f'diag <= {a.diag & 1023}')
    for addr, val in a.write or []:
        access(j, off, addr, val)
        print(f'wrote 0x{addr:06x} <= 0x{val:08x}')
    if a.csr:
        n = 0
        for line in open(a.csr):
            m = re.match(r'\s*upar_write_driver\((0x[0-9a-fA-F]+),(0x[0-9a-fA-F]+)\)', line)
            if m:
                access(j, off, int(m.group(1), 16), int(m.group(2), 16)); n += 1
        print(f'{n} writes replayed from {a.csr}')
    for addr in a.read or []:
        print(f'0x{addr:06x} = 0x{access(j, off, addr):08x}')


if __name__ == '__main__':
    main()
