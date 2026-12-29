#!/usr/bin/env python3
# SPDX-License-Identifier: BSL-1.0
# Copyright Kenta Ida 2026.
"""Drive the Tang Console 60K USB 3 host build (HOST=1, Usb3Host) over JTAG (top.v ER2 host commands).

  usb3_hostctl.py --cable ftdi --serial 2025030317 --status
  usb3_hostctl.py ... --enum              # device descriptor, SET_ADDRESS 1, config / BOS / strings, SET_CONFIGURATION
  usb3_hostctl.py ... --ctrl 80 06 0100 0000 0012 [--addr N]      # one control transfer (hex fields), IN data printed
  usb3_hostctl.py ... --out EP hexbytes / --in EP [--addr N]      # one bulk packet
  usb3_hostctl.py ... --inquiry [--ep-out N --ep-in N]  # BOT (mass storage): INQUIRY, default EP1 OUT / EP2 IN, after --enum

ER2 write with bit 30 = 0, bit 27 = 0, bit 26 = 1, [25:24] sub, [23:0] payload (see top.v HOST_MODE).
Entry index 0x7F0: {done count[7:0], busy, result[3:0], rx_len[11:0], dbg[15:0], configured, in_u0}; 0x600 + i: buffer words 2i, 2i+1.
"""
import argparse, os, sys, time
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', '..', 'slogic16u3_probe', 'host'))
import slogic_probe as sp  # noqa: E402
import usb3_trace as ut    # noqa: E402
L2 = ut.L2
RESULTS = {0: 'ok', 1: 'STALL', 2: 'timeout', 3: 'protocol', 4: 'retries'}
KIND_CTRL, KIND_OUT, KIND_IN, KIND_RESET = 0, 1, 2, 3


class Host:
    def __init__(self, j, off):
        self.j, self.off = j, off

    def cmd(self, sub, payload):
        v = (1 << (L2 - 1)) | (((1 << 26) | (sub << 24) | (payload & 0xFFFFFF)) << (L2 - 32))
        self.j.dr(L2 + self.off, v << self.off)

    def entry(self, idx):
        ut.scan(self.j, self.off, idx)
        raw = ut.scan(self.j, self.off)
        return (raw >> 39) & ((1 << 121) - 1)

    def status(self):
        e = self.entry(0x7F0)
        return {'done': e & 0xFF, 'busy': (e >> 8) & 1, 'result': (e >> 9) & 0xF, 'rx_len': (e >> 13) & 0xFFF,
                'dbg': (e >> 25) & 0xFFFF, 'configured': (e >> 41) & 1, 'in_u0': (e >> 42) & 1, 'ltssm': (e >> 43) & 31,
                'link': (e >> 48) & 0xFF, 'tmo_state': (e >> 56) & 31}   # link / tmo_state: builds from 2026-12-22 (0 before)

    def buf_write(self, word, data):
        """data: bytes, written from buffer word `word`"""
        data = bytes(data) + b'\0' * (-len(data) % 4)
        self.cmd(0, word & 0x3FF)
        for i in range(0, len(data), 4):
            w = int.from_bytes(data[i:i + 4], 'little')
            self.cmd(1, w & 0xFFFF)
            self.cmd(2, w >> 16)

    def set_setup(self, setup8):
        w0 = int.from_bytes(setup8[0:4], 'little'); w1 = int.from_bytes(setup8[4:8], 'little')
        self.cmd(0, 0x1000); self.cmd(1, w0 & 0xFFFF); self.cmd(2, w0 >> 16)
        self.cmd(0, 0x1001); self.cmd(1, w1 & 0xFFFF); self.cmd(2, w1 >> 16)

    def buf_read(self, nbytes):
        out = bytearray()
        for i in range((nbytes + 7) // 8):
            e = self.entry(0x600 + i)
            out += (e & 0xFFFFFFFFFFFFFFFF).to_bytes(8, 'little')
        return bytes(out[:nbytes])

    def run(self, kind, addr, ep, length, timeout=2.0):
        before = self.status()['done']
        self.cmd(3, (kind << 22) | ((ep & 15) << 18) | ((addr & 127) << 11) | (length & 0x7FF))
        t0 = time.time()
        while True:
            s = self.status()
            if s['done'] != before and not s['busy']:
                return s
            if time.time() - t0 > timeout:
                raise IOError(f'host command did not complete: {s}')

    def control(self, addr, bmreq, breq, wvalue, windex, data=b'', wlength=None):
        """IN (bmreq bit 7): returns (result, data); OUT: sends data, returns (result, b'')"""
        if wlength is None:
            wlength = len(data) if not bmreq & 0x80 else 0
        setup = bytes([bmreq, breq]) + wvalue.to_bytes(2, 'little') + windex.to_bytes(2, 'little') + wlength.to_bytes(2, 'little')
        if not bmreq & 0x80 and data:
            self.buf_write(0, data)
        self.set_setup(setup)
        s = self.run(KIND_CTRL, addr, 0, wlength)
        if s['result'] == 0 and bmreq & 0x80:
            return s['result'], self.buf_read(s['rx_len'])
        return s['result'], b''

    def bulk_out(self, addr, ep, data):
        self.buf_write(0, data)
        return self.run(KIND_OUT, addr, ep, len(data))['result']

    def bulk_in(self, addr, ep, maxlen=1024):
        s = self.run(KIND_IN, addr, ep, maxlen)
        return s['result'], (self.buf_read(s['rx_len']) if s['result'] == 0 else b'')

    def reset_seq(self, ep=15):
        return self.run(KIND_RESET, 0, ep, 0)['result']


def enumerate_device(h, addr=1):
    r, d = h.control(0, 0x80, 6, 0x0100, 0, wlength=8)
    print(f'GET_DESCRIPTOR(device, 8) at address 0: {RESULTS.get(r, r)} {d.hex()}')
    if r:
        return None
    r, _ = h.control(0, 0x00, 5, addr, 0)
    print(f'SET_ADDRESS {addr}: {RESULTS.get(r, r)}')
    if r:
        return None
    r, d = h.control(addr, 0x80, 6, 0x0100, 0, wlength=18)
    print(f'device descriptor: {RESULTS.get(r, r)} {d.hex()}')
    if r == 0 and len(d) >= 18:
        print(f'  USB {d[3]:x}.{d[2]:02x} class {d[4]:02x} VID {int.from_bytes(d[8:10], "little"):04x} PID {int.from_bytes(d[10:12], "little"):04x} '
              f'bMaxPacketSize0 2^{d[7]} configs {d[17]}')
    r, d = h.control(addr, 0x80, 6, 0x0200, 0, wlength=9)
    print(f'config descriptor (9): {RESULTS.get(r, r)} {d.hex()}')
    total = int.from_bytes(d[2:4], 'little') if r == 0 and len(d) >= 4 else 0
    if total:
        r, d = h.control(addr, 0x80, 6, 0x0200, 0, wlength=min(total, 3072))
        print(f'config descriptor ({total}): {RESULTS.get(r, r)}')
        i = 0
        while i + 1 < len(d):
            ln, ty = d[i], d[i + 1]
            desc = d[i:i + ln]
            if ty == 4:
                print(f'  interface {desc[2]} alt {desc[3]} eps {desc[4]} class {desc[5]:02x}/{desc[6]:02x}/{desc[7]:02x}')
            elif ty == 5:
                print(f'  endpoint {desc[2]:02x} attr {desc[3]:02x} wMaxPacketSize {int.from_bytes(desc[4:6], "little")}')
            elif ty == 0x30:
                print(f'    companion: bMaxBurst {desc[2]} attr {desc[3]:02x}')
            i += max(ln, 1)
    r, d = h.control(addr, 0x80, 6, 0x0F00, 0, wlength=5)
    print(f'BOS (5): {RESULTS.get(r, r)} {d.hex()}')
    for idx in (1, 2, 3):
        r, d = h.control(addr, 0x80, 6, 0x0300 | idx, 0x0409, wlength=255)
        if r == 0 and len(d) >= 2:
            print(f'string {idx}: {d[2:d[0]].decode("utf-16-le", "replace")}')
    r, _ = h.control(addr, 0x00, 9, 1, 0)
    print(f'SET_CONFIGURATION 1: {RESULTS.get(r, r)}')
    return addr


def bot_inquiry(h, addr, ep_out=1, ep_in=2):
    """Bulk-Only Transport: CBW INQUIRY (36 bytes) -> data -> CSW"""
    cbw = b'USBC' + (0x12345678).to_bytes(4, 'little') + (36).to_bytes(4, 'little') + bytes([0x80, 0, 6]) + bytes([0x12, 0, 0, 0, 36, 0]) + b'\0' * 10
    r = h.bulk_out(addr, ep_out, cbw)
    print(f'CBW: {RESULTS.get(r, r)}')
    if r:
        return
    r, d = h.bulk_in(addr, ep_in, 36)
    print(f'INQUIRY data: {RESULTS.get(r, r)} {d.hex()}')
    if r == 0 and len(d) >= 36:
        print(f'  vendor {d[8:16].decode("ascii", "replace")!r} product {d[16:32].decode("ascii", "replace")!r} rev {d[32:36].decode("ascii", "replace")!r}')
    r, d = h.bulk_in(addr, ep_in, 13)
    print(f'CSW: {RESULTS.get(r, r)} {d.hex()}')


def bot_cmd(h, addr, ep_out, ep_in, cdb, dlen, tag=0x1234):
    """Bulk-Only Transport, one data-IN command: CBW -> data (dlen bytes, 1024 per packet) -> CSW"""
    cbw = b'USBC' + tag.to_bytes(4, 'little') + dlen.to_bytes(4, 'little') + bytes([0x80, 0, len(cdb)]) + cdb + b'\0' * (16 - len(cdb))
    r = h.bulk_out(addr, ep_out, cbw)
    if r:
        return r, b'', b''
    data = b''
    while len(data) < dlen:
        r, d = h.bulk_in(addr, ep_in, min(1024, dlen - len(data)))
        if r:
            return r, data, b''
        data += d
        if len(d) == 0:
            break
    r, csw = h.bulk_in(addr, ep_in, 13)
    return r, data, csw


def bot_read(h, addr, ep_out, ep_in, lba, blocks):
    r, d, csw = bot_cmd(h, addr, ep_out, ep_in, bytes([0x25]) + b'\0' * 9, 8)
    print(f'READ CAPACITY(10): {RESULTS.get(r, r)} {d.hex()} csw {csw.hex()}')
    if r == 0 and len(d) == 8:
        last = int.from_bytes(d[0:4], 'big'); bs = int.from_bytes(d[4:8], 'big')
        print(f'  last LBA {last} ({(last + 1) * bs / 1e9:.1f} GB), block size {bs}')
    cdb = bytes([0x28, 0]) + lba.to_bytes(4, 'big') + bytes([0]) + blocks.to_bytes(2, 'big') + bytes([0])
    r, d, csw = bot_cmd(h, addr, ep_out, ep_in, cdb, 512 * blocks)
    print(f'READ(10) LBA {lba} x{blocks}: {RESULTS.get(r, r)} {len(d)} bytes, csw {csw.hex()}')
    for i in range(0, min(len(d), 64), 16):
        print(f'  {lba * 512 + i:08x}: {d[i:i + 16].hex(" ")}')
    if len(d) >= 512:
        print(f'  ... last bytes of sector 0: {d[496:512].hex(" ")}')
    return d


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('--cable', default='ftdi')
    ap.add_argument('--serial', default=None)
    ap.add_argument('--status', action='store_true')
    ap.add_argument('--enum', action='store_true')
    ap.add_argument('--addr', type=lambda x: int(x, 0), default=1)
    ap.add_argument('--ctrl', nargs=5, metavar=('BMREQ', 'BREQ', 'WVALUE', 'WINDEX', 'WLENGTH'))
    ap.add_argument('--out', nargs=2, metavar=('EP', 'HEX'))
    ap.add_argument('--in', dest='inp', type=lambda x: int(x, 0), metavar='EP')
    ap.add_argument('--inquiry', action='store_true')
    ap.add_argument('--ep-out', type=lambda x: int(x, 0), default=1, help='bulk OUT endpoint of --inquiry (default 1)')
    ap.add_argument('--ep-in', type=lambda x: int(x, 0), default=2, help='bulk IN endpoint of --inquiry (default 2)')
    ap.add_argument('--reset-seq', action='store_true')
    ap.add_argument('--read', nargs=2, type=lambda x: int(x, 0), metavar=('LBA', 'BLOCKS'), help='BOT READ CAPACITY + READ(10) (512-byte blocks)')
    a = ap.parse_args()

    class Args:
        sim = None; freq = 1e6; cable = a.cable; serial = a.serial; any_device = a.cable == 'ftdi'
    j = sp.open_jtag(Args())
    h = Host(j, ut.find_off(j))
    if a.status or not (a.enum or a.ctrl or a.out or a.inp is not None or a.inquiry or a.reset_seq or a.read):
        s = h.status()
        print(f"host link: ltssm={s['ltssm']} in_u0={s['in_u0']} configured={s['configured']} | host: busy={s['busy']} done#={s['done']} "
              f"result={RESULTS.get(s['result'], s['result'])} rx_len={s['rx_len']} dbg=0x{s['dbg']:04x} (state {(s['dbg'] >> 4) & 31})")
        l = s['link']
        print(f"link: adv_rx={l >> 5 & 1} cred_rx={l >> 6 & 1} pending={l >> 4 & 1} retry={l >> 3 & 1} tx_queue={l & 7} | host state at the latest timeout: {s['tmo_state']}")
    if a.reset_seq:
        print('reset sequence numbers:', RESULTS.get(h.reset_seq(), '?'))
    if a.enum:
        enumerate_device(h, a.addr)
    if a.ctrl:
        bm, br, wv, wi, wl = (int(x, 16) for x in a.ctrl)
        r, d = h.control(a.addr, bm, br, wv, wi, wlength=wl)
        print(f'control: {RESULTS.get(r, r)} {d.hex()}')
    if a.out:
        r = h.bulk_out(a.addr, int(a.out[0], 0), bytes.fromhex(a.out[1]))
        print(f'bulk OUT: {RESULTS.get(r, r)}')
    if a.inp is not None:
        r, d = h.bulk_in(a.addr, a.inp)
        print(f'bulk IN: {RESULTS.get(r, r)} {d.hex()}')
    if a.inquiry:
        bot_inquiry(h, a.addr, a.ep_out, a.ep_in)
    if a.read:
        bot_read(h, a.addr, a.ep_out, a.ep_in, a.read[0], a.read[1])


if __name__ == '__main__':
    main()
