#!/usr/bin/env python3
"""riscv-veryl CPU trace statistics from the 25K RVT=1 bitstream (rtl/trace rvt_stats).

Each 'V' command ends a statistics interval on the FPGA and dumps it (1488
32-bit words, see rtl/trace/rvt_stats.veryl): counts of the interval,
instruction mix, trap causes, pc hotspot histogram, the last 64 records and
the last 16 traps.

    rvt_stats.py -p /dev/ttyUSB5                        # one interval (since the last 'V')
    rvt_stats.py -p /dev/ttyUSB5 --loop 2 --map System.map
    rvt_stats.py -p /dev/ttyUSB5 --hot 0x95b00000 4 0b0001   # user space, 16 B bins
    rvt_stats.py --usb --loop 1                         # riscv-veryl trace viewer (25K, USB=1) over USB

--hot BASE SHIFT MASK sets the hotspot window first (bin = (pc - BASE) >> SHIFT,
1024 bins, MASK bit p = count privilege p: 1 U, 2 S, 8 M).
With --loop the CPU's own instruction / cycle counters (TIME packets) give
the real MIPS and the share of records the link dropped.
"""
import argparse
import bisect
import struct
import sys
import time

import serial

NW = 1488
PCLK_HZ = {"742M5": 50e6 * 89 / 48, "1G": 125e6}   # EasyCDR receive word clock (share_clk4_o)
CPU_HZ = 27e6
CLASSES = ["alu", "load", "store", "branch", "jump", "muldiv", "amo", "system"]
PRIV = ["U", "S", "H", "M"]
EXC = {0: "insn misaligned", 1: "insn access", 2: "illegal insn", 3: "breakpoint", 4: "load misaligned",
       5: "load access", 6: "store misaligned", 7: "store access", 8: "ecall U", 9: "ecall S", 11: "ecall M",
       12: "insn page fault", 13: "load page fault", 15: "store page fault"}
IRQ = {1: "S soft", 3: "M soft", 5: "S timer", 7: "M timer", 9: "S ext", 11: "M ext"}


def cause_name(c):
    return ("irq " + IRQ.get(c & 31, str(c & 31))) if c & 32 else EXC.get(c & 31, f"exc {c & 31}")


class Board:
    def __init__(self, port, baud):
        self.ser = serial.Serial(port, baud, timeout=0.2)
        self.baud = baud

    def read(self, n, timeout):
        out, t0 = b"", time.time()
        while len(out) < n and time.time() - t0 < timeout:
            out += self.ser.read(n - len(out))
        return out

    def hot(self, base, shift, mask):
        self.ser.reset_input_buffer()
        self.ser.write(b"H" + struct.pack("<IBB", base, shift, mask))
        if self.read(1, 2) != b"h":
            sys.exit("no reply to 'H' (is the RVT=1 bitstream loaded?)")

    def snapshot(self):
        self.ser.reset_input_buffer()
        self.ser.write(b"V")
        hdr = self.read(3, 2)
        if len(hdr) != 3 or hdr[0] != ord("v"):
            sys.exit(f"bad reply to 'V': {hdr!r} (is the RVT=1 bitstream loaded?)")
        n = hdr[1] | hdr[2] << 8
        data = self.read(4 * n, 4 * n * 10 / self.baud + 3)
        if len(data) != 4 * n:
            sys.exit(f"short dump {len(data)}/{4 * n}")
        return list(struct.unpack(f"<{n}I", data))


class UsbBoard:
    """The same commands over USB bulk EP1 (riscv-veryl eda/trace_viewer_25k USB=1: the viewer
    CPU answers from its last 0.5 s snapshot; replies are padded to 32-bit words)."""
    def __init__(self, vid=0x1209, pid=0x0001):
        import usb.core
        self.usb = usb.core
        self.dev = usb.core.find(idVendor=vid, idProduct=pid)
        if self.dev is None:
            sys.exit(f"USB device {vid:04x}:{pid:04x} not found")
        self.dev.set_configuration()
        self.buf = b""
        self.drain()

    def drain(self):
        self.buf = b""
        while True:
            try:
                self.dev.read(0x81, 4096, timeout=50)
            except self.usb.USBError:
                return

    def read(self, n, timeout):
        t0 = time.time()
        while len(self.buf) < n and time.time() - t0 < timeout:
            try:
                self.buf += bytes(self.dev.read(0x81, 4096, timeout=200))
            except self.usb.USBError:
                pass
        out, self.buf = self.buf[:n], self.buf[n:]
        return out

    def hot(self, base, shift, mask):
        self.drain()
        self.dev.write(0x01, b"H" + struct.pack("<IBB", base, shift, mask))
        if self.read(4, 2)[:1] != b"h":
            sys.exit("no reply to 'H' over USB")

    def snapshot(self):
        self.drain()
        self.dev.write(0x01, b"V")
        hdr = self.read(4, 2)
        if len(hdr) != 4 or hdr[0] != ord("v"):
            sys.exit(f"bad reply to 'V' over USB: {hdr!r}")
        n = hdr[1] | hdr[2] << 8
        data = self.read(4 * n, 3)
        if len(data) != 4 * n:
            sys.exit(f"short dump {len(data)}/{4 * n}")
        return list(struct.unpack(f"<{n}I", data))


class Symbols:
    def __init__(self, path):
        self.addr, self.name = [], []
        for line in open(path):
            p = line.split()
            if len(p) >= 3 and p[1].lower() in "tw":
                self.addr.append(int(p[0], 16))
                self.name.append(p[2])
        order = sorted(range(len(self.addr)), key=self.addr.__getitem__)
        self.addr = [self.addr[i] for i in order]
        self.name = [self.name[i] for i in order]

    def __call__(self, a):
        i = bisect.bisect_right(self.addr, a) - 1
        return f"{self.name[i]}+0x{a - self.addr[i]:x}" if i >= 0 else ""


def show(w, prev, args, sym):
    pclk = PCLK_HZ[args.rate]
    ivl = w[2] / pclk
    insts, traps = w[3], w[4]
    print(f"=== interval {ivl * 1000:.1f} ms: {insts} instructions decoded ({insts / ivl / 1e6:.2f} MIPS), "
          f"{traps} traps, SYNC {w[5]}, decode errors {w[6]}, lost-flagged {w[7]}, TIME {w[8]}"
          f"{'' if w[15] >> 31 else '  (NOT SYNCED)'}")
    if prev is not None and w[8] and prev[10] != w[10]:
        di, dc = (w[10] - prev[10]) & 0xFFFFFFFF, (w[11] - prev[11]) & 0xFFFFFFFF
        if dc:
            dec = sum(p[3] for p in args.since_time) if args.since_time else insts
            print(f"    CPU: {di} instructions in {dc} cycles = IPC {di / dc:.3f}, {di / dc * CPU_HZ / 1e6:.2f} MIPS "
                  f"at {CPU_HZ / 1e6:.0f} MHz; decoded {dec} ({100.0 * dec / di if di else 0:.1f} %)")
    # mix
    mix = w[16:80]
    tot = sum(mix) or 1
    print("    mix      " + " ".join(f"{c:>7}" for c in CLASSES) + "    total  (16-bit)")
    for p in range(4):
        row = [mix[p * 16 + c] + mix[p * 16 + 8 + c] for c in range(8)]
        if sum(row) == 0:
            continue
        c16 = sum(mix[p * 16 + c] for c in range(8))
        print(f"    {PRIV[p]:<8} " + " ".join(f"{100.0 * v / tot:6.1f}%" for v in row)
              + f"  {100.0 * sum(row) / tot:6.1f}%  ({100.0 * c16 / max(sum(row), 1):.0f} %)")
    # traps
    tr = [(w[80 + c], c) for c in range(64) if w[80 + c]]
    if tr:
        print("    traps: " + ", ".join(f"{cause_name(c)} {n}" for n, c in sorted(tr, reverse=True)))
    # hotspots
    base, shift, mask = w[13], w[14] & 31, (w[14] >> 12) & 15
    hot = w[144:1168]
    hin = sum(hot)
    print(f"    hotspots: window 0x{base:08x} + 1024 x {1 << shift} B, privileges "
          f"{''.join(PRIV[p] for p in range(4) if mask >> p & 1) or '-'}: {hin} in window, {w[9]} outside")
    for n, b in sorted(((n, b) for b, n in enumerate(hot) if n), reverse=True)[:args.top]:
        a = base + (b << shift)
        print(f"      0x{a:08x}  {n:8d}  {100.0 * n / max(insts, 1):5.1f}%  {sym(a) if sym else ''}")
    # recent records / traps
    rn, tn = w[15] & 127, (w[15] >> 8) & 31
    if args.recent and rn:
        print(f"    last {min(rn, args.recent)} records:")
        for k in range(64 - min(rn, args.recent), 64):
            pc, word, meta, pw = w[1168 + 4 * k:1172 + 4 * k]
            trap, priv = meta >> 14 & 1, meta >> 12 & 3
            if trap:
                txt = f"trap {cause_name(meta & 63)}" + (f" tval=0x{word:08x}" if meta >> 6 & 1 else "")
            else:
                c32, cls, wv = meta >> 11 & 1, meta >> 8 & 7, meta >> 7 & 1
                txt = (f"{word:08x}" if c32 else f"    {word:04x}") if wv else ("32-bit" if c32 else "16-bit")
                txt += f" {CLASSES[cls]}"
            # pw: stall cycles in front of it (pipeline trace): held / divide / RAW / fetch / flush
            st = (f"+{meta >> 24:3d} L{pw >> 24:<3d} D{pw >> 17 & 63:<2d} R{pw >> 15 & 3} F{pw >> 6 & 511:<3d} "
                  f"B{pw >> 3 & 7}" if meta >> 24 else "")
            print(f"      {st:26s} {PRIV[priv]} 0x{pc:08x} {txt}" + ("  LOST" if meta >> 15 & 1 else "")
                  + (f"  {sym(pc)}" if sym else ""))
    if tn:
        print(f"    last {tn} traps:")
        for k in range(16 - tn, 16):
            pc, tval, ts, meta = w[1424 + 4 * k:1428 + 4 * k]
            print(f"      {ts:10d} {PRIV[meta >> 12 & 3]} 0x{pc:08x} {cause_name(meta & 63)}"
                  + (f" tval=0x{tval:08x}" if meta >> 6 & 1 else "") + (f"  {sym(pc)}" if sym else ""))


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("-p", "--port", default="/dev/ttyUSB5")
    ap.add_argument("-b", "--baud", type=int, default=115200)
    ap.add_argument("--usb", action="store_true", help="talk to the riscv-veryl trace viewer over USB (EP1) instead of a UART")
    ap.add_argument("--rate", default="742M5", choices=PCLK_HZ, help="link rate (receive clock for durations)")
    ap.add_argument("--hot", nargs=3, metavar=("BASE", "SHIFT", "MASK"), help="set the hotspot window first")
    ap.add_argument("--loop", type=float, help="repeat every N seconds")
    ap.add_argument("--map", help="System.map (or nm output) for hotspot / record symbols")
    ap.add_argument("--top", type=int, default=12, help="hotspot bins to list")
    ap.add_argument("--recent", type=int, default=0, help="last N records to list (max 64)")
    args = ap.parse_args()
    b = UsbBoard() if args.usb else Board(args.port, args.baud)
    sym = Symbols(args.map) if args.map else None
    if args.hot:
        b.hot(int(args.hot[0], 0), int(args.hot[1], 0), int(args.hot[2], 0))
        b.snapshot()                     # start a fresh interval with the new window
        if args.loop or args.usb:        # USB: the viewer's snapshots are 0.5 s apart, skip a mixed one
            time.sleep(max(args.loop or 0, 1.2 if args.usb else 0))
    prev = None
    args.since_time = []
    while True:
        w = b.snapshot()
        if w[0] != 0x31545652:
            sys.exit(f"bad magic 0x{w[0]:08x}")
        args.since_time.append(w)
        show(w, prev, args, sym)
        if w[8]:                         # a TIME packet closes the CPU-counter window
            prev, args.since_time = w, []
        if not args.loop:
            break
        time.sleep(args.loop)


if __name__ == "__main__":
    main()
