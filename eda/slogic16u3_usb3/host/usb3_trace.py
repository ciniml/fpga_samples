#!/usr/bin/env python3
# SPDX-License-Identifier: BSL-1.0
# Copyright Kenta Ida 2026.
"""Dump the U0 packet trace of the SLogic16U3 USB 3.0 device (top.v, JTAG ER2).

1024 pclk words of the PIPE receive and transmit streams around the first data packet header
received in U0. The data symbols are scrambled; the scrambler state of each direction is recovered
from the first run of logical idle (scrambled zeros) and the streams are descrambled from there.

    usb3_trace.py [-o trace.json] [--raw]

Console GEN2=1 builds (USB 3.1 PHY, 64-bit 128b/132b PIPE) store a different word:
{RxStatus, RxDataValid, RxStartBlock, RxSyncHead, RxElecIdle, TxDataValid, TxStartBlock, RxData[63:0]};
--gen2 decodes it per block (sync header, symbol 0 class, descrambled symbols with the Gen2 LFSR-23
of rtl/usb3/test/usb3_g2_ref.py; the SKP OS carries the partner's LFSR state, so a mismatch there
or in the TS1 symbols 1..13 (1Eh) shows a wrong scrambler convention).
"""
import argparse, json, os, sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', '..', 'slogic16u3_probe', 'host'))
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', '..', '..', 'rtl', 'usb3', 'test'))
import slogic_probe as sp  # noqa: E402
from usb3_ref import lfsr_adv8  # noqa: E402
from usb3_g2_ref import G2Scrambler  # noqa: E402

MAGIC = 0x5B33
K_NAMES = {0x3C: 'SKP', 0x5C: 'SDP', 0x7C: 'EDB', 0x9C: 'SUB', 0xBC: 'COM', 0xFB: 'SHP', 0xFD: 'END',
           0xFE: 'SLC', 0xF7: 'EPF'}


OSC_HZ = 51.66e6


class Args:
    sim = None
    cable = 'dap'
    serial = None
    freq = float(os.environ.get('JTAG_FREQ', '1e6'))   # SLogic32U3 on the rust-dap probe: JTAG_FREQ=2e5
    any_device = False


L2 = 192


def scan(j, off, idx=None):
    v = 0 if idx is None else ((1 << (L2 - 1)) | (idx << (L2 - 32)))
    raw = j.dr(L2 + off, v << off) >> off
    if raw & 0xFFFF != MAGIC:
        raise IOError(f'ER2 magic lost (0x{raw & 0xFFFF:04x})')
    return raw


def find_off(j):
    j.ir(0x43)
    raw = j.dr(L2 + 8)
    for off in range(8):
        if (raw >> off) & 0xFFFF == MAGIC:
            return off
    raise SystemExit(f'ER2 magic not found (0x{raw & 0xFFFFFF:06x}): is the usb3 bitstream (trace) loaded?')


def read_trace(j):
    off = find_off(j)
    r = scan(j, off)
    if not (r >> 17) & 1:
        raise SystemExit(f'trace not complete (triggered={(r >> 16) & 1})')
    wp = (r >> 18) & 0x3FF
    ent = {}
    scan(j, off, 0)
    for i in range(1024):
        r = scan(j, off, (i + 1) % 1024)
        idx = (r >> 28) & 0x7FF
        ent[idx] = (r >> 39) & ((1 << 76) - 1)
    missing = [i for i in range(1024) if i not in ent]
    if missing:   # the index register takes a moment: re-read those one at a time
        for i in missing:
            scan(j, off, i)
            for _ in range(3):
                r = scan(j, off, i)
                if (r >> 28) & 0x7FF == i:
                    ent[i] = (r >> 39) & ((1 << 76) - 1)
                    break
    words = []
    for n in range(1024):
        e = ent[(wp + n) % 1024]
        if GEN2:
            words.append({'rx_d': e & 0xFFFFFFFFFFFFFFFF, 'tx_sb': (e >> 64) & 1, 'tx_dv': (e >> 65) & 1, 'rx_ei': (e >> 66) & 1,
                          'rx_sh': (e >> 67) & 0xF, 'rx_sb': (e >> 71) & 1, 'rx_v': (e >> 72) & 1, 'rx_st': (e >> 73) & 7})
        else:
            words.append({'tx_d': e & 0xFFFFFFFF, 'tx_k': (e >> 32) & 0xF, 'rx_d': (e >> 36) & 0xFFFFFFFF,
                          'rx_k': (e >> 68) & 0xF, 'rx_v': (e >> 72) & 1, 'rx_st': (e >> 73) & 7})
    return words


GEN2 = False
G2_NAMES = {0x87: 'TSEQ', 0x1E: 'TS1', 0x2D: 'TS2', 0xCC: 'SKP', 0x33: 'SKPEND', 0xE1: 'SDS', 0x00: 'SYNC',
            0x9A: 'SHP', 0x95: 'DPHP', 0x96: 'SDP', 0x65: 'END', 0x69: 'EDB', 0x4B: 'SLC', 0x36: 'EPF', 0x5A: 'IDL'}


def gen2_blocks(words):
    """Group the valid receive words into 128b/132b blocks (RxStartBlock marks the first word of a
    block); returns a list of (index, synchead, [16 raw symbols]), partial blocks dropped."""
    blocks, cur = [], None
    for n, w in enumerate(words):
        if not w['rx_v']:
            continue
        if w['rx_sb']:
            cur = [n, w['rx_sh'], []]
        if cur is None:
            continue
        cur[2] += [(w['rx_d'] >> 8 * b) & 0xFF for b in reversed(range(8))]   # symbol 0 is PipeRxData[63:56]
        if len(cur[2]) == 16:
            blocks.append(tuple(cur)); cur = None
        elif len(cur[2]) > 16:
            cur = None
    return blocks


def gen2_decode(words, phy_descrambled=True):
    """Print the receive blocks: raw symbols and, after the first SYNC OS (the LFSR is seeded at its
    end), the descrambled ones with the bypass / advance rules of 6.3.2.3. The Gowin USB 3.1 PHY
    descrambles itself (confirmed on hardware 2026-12-17: TS1 symbols 1-13 arrive as plain 1E, the
    DC balance symbols 14/15 arrive XORed with the LFSR), so by default only the raw symbols are shown."""
    scr, seeded = G2Scrambler(), False
    for n, sh, raw in gen2_blocks(words):
        kind = 'data' if sh == 0x3 else 'ctrl' if sh == 0xC else f'sh={sh:x}?'
        name = G2_NAMES.get(raw[0], f'{raw[0]:02x}?') if kind == 'ctrl' else ''
        dec = []
        if phy_descrambled == 'skp':
            # a fabric-scrambled stream (DUAL builds' transmit log): the LFSR is seeded from the state bytes of
            # each SKP OS (Table 6-13), data blocks are scrambled in full, SKP OS neither scrambled nor advancing
            dec_note = ''
            if kind == 'ctrl' and 0x33 in raw[:-3]:
                e = raw.index(0x33)
                b0, b1, b2 = raw[e + 1:e + 4]
                st = ((b0 & 0x7F) << 16) | (b1 << 8) | b2
                if seeded and scr.lfsr != st:
                    dec_note = f'  lfsr {st:06x} (running {scr.lfsr:06x}) DIFF'
                elif seeded:
                    dec_note = f'  lfsr {st:06x} OK'
                scr = G2Scrambler(); scr.lfsr = st; seeded = True
                dec = raw[:]
            elif kind == 'data' and seeded:
                dec = [scr.symbol(b) for b in raw]
            else:
                dec = raw[:]
        elif phy_descrambled:
            dec = raw[:]
            dec_note = ''
        elif kind == 'data':
            dec = [scr.symbol(b) for b in raw]
        elif kind == 'ctrl' and name in ('TSEQ', 'TS1', 'TS2'):
            dec = [raw[0]] + [scr.symbol(b) for b in raw[1:14]] + [scr.symbol(b, scramble=raw[i] not in (0x20, 0x08, 0xDF, 0xF7)) for i, b in ((14, raw[14]), (15, raw[15]))]
        elif name in ('SKP', 'SKPEND'):
            dec = raw[:]
            exp = scr.skp_state_bytes()
            try:
                e = raw.index(0x33)
                mine = raw[e + 1:e + 4]
                dec_note = f"  lfsr bytes {' '.join(f'{b:02x}' for b in mine)} (model {' '.join(f'{b:02x}' for b in exp)}) {'OK' if mine == exp else 'DIFF'}"
            except ValueError:
                dec_note = ''
        elif name == 'SYNC':
            dec = raw[:]
            scr = G2Scrambler(); seeded = True
        elif name == 'SDS':
            dec = [scr.symbol(b) for b in raw]   # bypassed but advancing: show what the LFSR would give
            dec = raw[:]
            for _ in range(16):
                scr.mask()
        else:
            dec = raw[:]
        line = f"{n:5d} {kind} {name:6s} " + ' '.join(f'{b:02x}' for b in raw)
        if dec and dec != raw:
            line += '  -> ' + ' '.join(f'{b:02x}' for b in dec) + ('' if seeded else ' (unseeded)')
        if name in ('SKP', 'SKPEND') or phy_descrambled == 'skp':
            line += dec_note
        print(line)


def read_hlog(j):
    """Header log: [(dir, timestamp, header96)] in order."""
    off = find_off(j)
    r = scan(j, off)
    wp = (r >> 160) & 0xFF
    wrapped = (r >> 170) & 1
    n = 128 if wrapped else min(wp, 128)
    first = (wp & 0x7F) if wrapped else 0       # ring mode: the oldest entry is at the pointer
    out = []
    scan(j, off, 1024 + first)
    for k in range(n):
        i = (first + k) % 128
        for _ in range(4):
            r = scan(j, off, 1024 + ((i + 1) % 128))
            if (r >> 28) & 0x7FF == 1024 + i:
                break
            scan(j, off, 1024 + i)
        e = (r >> 39) & ((1 << 121) - 1)
        out.append(((e >> 120) & 1, (e >> 96) & 0xFFFFFF, e & ((1 << 96) - 1)))
    return out


STATES = ['PhyWait', 'Disabled', 'Inactive', 'RxDetReset', 'RxDetActive', 'RxDetQuiet', 'PollLfps', 'PollRxEq',
          'PollActive', 'PollConfig', 'PollIdle', 'U0', 'U3', 'U3Wake', 'RecActive', 'RecConfig', 'RecIdle',
          'HotRstActive', 'HotRstExit', 'PollLfpsPlus', 'PollPortMatch', 'PollPortConfig', 'Gen1']
TP_SUB = {1: 'ACK', 2: 'NRDY', 3: 'ERDY', 4: 'STATUS', 5: 'STALL', 6: 'DEV_NOTIFY', 7: 'PING', 8: 'PING_RSP'}
LMP_SUB = {1: 'SetLinkFunction', 2: 'U2InactivityTimeout', 3: 'VendorTest', 4: 'PortCapability', 5: 'PortConfiguration',
           6: 'PortConfigResponse'}


def decode_hdr(h):
    dw0, dw1, dw2 = h & 0xFFFFFFFF, (h >> 32) & 0xFFFFFFFF, (h >> 64) & 0xFFFFFFFF
    typ = dw0 & 0x1F
    addr = dw0 >> 25
    route = (dw0 >> 5) & 0xFFFFF
    if typ == 0x00:
        sub = (dw0 >> 5) & 0xF
        return f'LMP {LMP_SUB.get(sub, sub)} dw0={dw0:08x} dw1={dw1:08x} dw2={dw2:08x}'
    if typ == 0x04:
        sub = dw1 & 0xF
        return (f'TP  {str(TP_SUB.get(sub, sub)):8s} addr={addr} route={route:x} ept={(dw1 >> 8) & 0xF} dir={(dw1 >> 7) & 1} '
                f'rty={(dw1 >> 6) & 1} nump={(dw1 >> 16) & 0x1F} seq={(dw1 >> 21) & 0x1F} dw2={dw2:08x}')
    if typ == 0x08:
        return (f'DP  addr={addr} route={route:x} seq={dw1 & 0x1F} eob={(dw1 >> 6) & 1} dir={(dw1 >> 7) & 1} '
                f'ept={(dw1 >> 8) & 0xF} setup={(dw1 >> 15) & 1} len={dw1 >> 16} dw2={dw2:08x}')
    REC = {1: 'U0 1 ms without traffic', 2: 'PENDING_HP timeout', 3: 'CREDIT_HP timeout', 4: 'LGOOD out of order',
           5: 'LCRD2 out of order', 6: 'LCRD1 out of order', 7: 'three bad headers', 8: 'header sequence mismatch'}
    if typ == 0x1B:     # DUAL ring: go_recovery
        return f'*** go_recovery: {REC.get(dw1 & 0xF, dw1 & 0xF)}'
    if typ == 0x1C:
        return f'*** header with a bad CRC (DW0 {dw1:08x})'
    if typ == 0x1D:
        w = dw1 & 0x7FF
        names = {0x400: 'LUP', 0x580: 'LDN', 0x100: 'LRTY', 0x180: 'LBAD', 0x280: 'LAU', 0x300: 'LXU', 0x380: 'LPMA'}
        n = names.get(w) or (f'LGOOD_{w & 0xF}' if w >> 4 == 0 else f'LCRD{1 + (w >> 2 & 1)}_{"ABCD"[w & 3]}' if w >> 3 == 0x10 else
                             f'LGO_U{w & 3}' if w >> 2 == 0x80 else f'{w:03x}')
        return f"    LC {'TX' if dw1 >> 16 & 1 else 'rx'} {n}"
    if typ == 0x1E:
        return f'--- LTSSM {STATES[dw1 & 0x1F] if (dw1 & 0x1F) < len(STATES) else dw1 & 0x1F}'
    if typ == 0x1F:     # Usb3Device EP1 IN state (ring mode, top.v)
        st = dw2 << 32 | dw1
        return (f'    state seq_in={st & 0x1F} limit={(st >> 5) & 0x1F} nsent={(st >> 10) & 0x1F} ack={(st >> 15) & 0xF} '
                f'ready={(st >> 19) & 0xFFFF:016b} cfg={(st >> 35) & 1} stop={(st >> 36) & 1} flow={(st >> 37) & 1}')
    if typ == 0x0C:
        return f'ITP {dw0:08x}'
    return f'type {typ:02x} {dw0:08x} {dw1:08x} {dw2:08x}'


def symbols(words, d, k, valid=None):
    out = []
    for w in words:
        if valid and not w[valid]:
            continue
        for b in range(4):
            out.append(((w[d] >> 8 * b) & 0xFF, (w[k] >> b) & 1))
    return out


def mask_of(l):
    return sum(((l >> (15 - i)) & 1) << i for i in range(8))


def recover(syms, need=12):
    """Find the scrambler state at the start of the first run of `need` data symbols that are
    scrambled zeros; returns (index, lfsr) or None."""
    run = 0
    for i, (v, k) in enumerate(syms):
        run = run + 1 if not k else 0
        if run == need:
            s0 = i - need + 1
            target = [syms[s0 + t][0] for t in range(need)]
            for l in range(1, 1 << 16):
                x, ok = l, True
                for t in range(need):
                    if mask_of(x) != target[t]:
                        ok = False
                        break
                    x = lfsr_adv8(x)
                if ok:
                    return s0, l
            run = 0
    return None


def descramble(syms):
    r = recover(syms)
    out = []
    if r is None:
        return [(v, k, None) for v, k in syms]
    s0, l = r
    for i, (v, k) in enumerate(syms):
        if i < s0:
            out.append((v, k, None))
            continue
        if k and v == 0x3C:
            out.append((v, k, v))
            continue
        if k and v == 0xBC:
            l = 0xFFFF
            out.append((v, k, v))
            continue
        out.append((v, k, v ^ mask_of(l) if not k else v))
        l = lfsr_adv8(l)
    return out


def fmt_stream(ds):
    """Group descrambled symbols into lines at K-symbol framing boundaries; idle zeros collapsed."""
    lines, cur, idle = [], [], 0
    for v, k, d in ds:
        if k:
            if idle:
                cur.append(f'.{idle}'); idle = 0
            name = K_NAMES.get(v, f'K{v:02x}')
            if name in ('SHP', 'SDP', 'SLC', 'COM') and cur and not cur[-1] in ('SHP', 'SDP', 'SLC', 'COM'):
                lines.append(' '.join(cur)); cur = []
            cur.append(name)
        else:
            if d == 0:
                idle += 1
                continue
            if idle:
                cur.append(f'.{idle}'); idle = 0
            cur.append('??' if d is None else f'{d:02x}')
    if idle:
        cur.append(f'.{idle}')
    if cur:
        lines.append(' '.join(cur))
    return lines


def main():
    global OSC_HZ
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('-o', '--out')
    ap.add_argument('-i', '--input', help='decode a saved trace instead of reading the board')
    ap.add_argument('--raw', action='store_true')
    ap.add_argument('--hdr', action='store_true', help='header packet log instead of the word trace')
    ap.add_argument('--sel', choices=['rx', 'tx'], help='GEN2: choose which logged stream the dump reads (both are logged; no re-arm)')
    ap.add_argument('--nth', type=int, default=1, help='with --arm 0 (GEN2): trigger on the Nth addressed SETUP since arming (1..16)')
    ap.add_argument('--tx', action='store_true', help='with --arm (GEN2): log the transmit stream instead of the receive stream')
    ap.add_argument('--arm', type=int, choices=[0, 1, 2, 3], help='re-arm the trace (and the header log) with trigger mode '
                    '0 = after the first SETUP, 1 = U0 -> Recovery, 2 = bad DPP (DUAL: the first DP header received, or with --nth 16 the U0 entry from Polling; 10 Gb/s transmit words), 3 = Usb3Device debug event (header log as a ring, stops 64 after), then exit')
    ap.add_argument('--cable', choices=['dap', 'ftdi'], default='dap', help='JTAG cable: dap (rust-dap, SLogic16U3) or ftdi (Sipeed USB debugger, Tang Console)')
    ap.add_argument('--osc-hz', type=float, default=OSC_HZ, help='clock of the status block (SLogic: ~51.66 MHz oscillator, Console: 50 MHz sys_clk)')
    ap.add_argument('--serial', help='probe serial number when several are connected (lsusb -v / pyusb)')
    ap.add_argument('--gen2', action='store_true', help='Console GEN2=1 build: 64-bit 128b/132b trace words')
    ap.add_argument('--lfps', action='store_true', help='with --gen2: decode the LFPS burst log of trigger mode 2 (burst length / period per received burst)')
    ap.add_argument('--scrambled', action='store_true', help='with --gen2: the logged words are scrambled (DUAL builds, mode 2 transmit log): '
                    'descramble the data blocks from the LFSR state carried in each SKP OS')
    a = ap.parse_args()
    global GEN2
    GEN2 = a.gen2
    ap_serial = a.serial
    Args.cable = a.cable
    Args.serial = a.serial
    Args.any_device = a.cable == 'ftdi' or bool(os.environ.get('ANY_DEVICE'))   # the Console is a GW5AT-60; ANY_DEVICE=1 for the SLogic32U3
    OSC_HZ = a.osc_hz
    jsel = None
    if a.sel is not None:
        jsel = sp.open_jtag(Args())
        off = find_off(jsel)
        v = (1 << (L2 - 1)) | (((1 << 30) | (1 << 25) | ((1 << 26) if a.sel == 'tx' else 0)) << (L2 - 32))
        jsel.dr(L2 + off, v << off)
        print(f'trace readout: {a.sel} stream')
    if a.arm is not None:
        j = sp.open_jtag(Args())
        off = find_off(j)
        v = (1 << (L2 - 1)) | (((1 << 30) | (a.arm << 28) | ((1 << 26) if a.tx else 0) | (((a.nth - 1) & 15) << 20)) << (L2 - 32))
        j.dr(L2 + off, v << off)
        print(f'trace re-armed, mode {a.arm}' + (' (transmit stream)' if a.tx else '') + (f', SETUP #{a.nth}' if a.arm == 0 else ''))
        return
    if a.hdr:
        log = read_hlog(sp.open_jtag(Args()))
        t0 = log[0][1] if log else 0
        for d, ts, h in log:
            raw = f'  [{h & 0xFFFFFFFF:08x} {(h >> 32) & 0xFFFFFFFF:08x} {(h >> 64) & 0xFFFFFFFF:08x}]' if a.raw else ''
            print(f"{((ts - t0) & 0xFFFFFF) / 125:10.2f} us  {'TX' if d else 'RX'}  {decode_hdr(h)}{raw}")
        return
    if a.input:
        words = json.load(open(a.input))
    else:
        words = read_trace(jsel if jsel is not None else sp.open_jtag(Args()))
        if a.out:
            json.dump(words, open(a.out, 'w'))
    if GEN2 and a.lfps:
        # mode-2 log: {ltssm_state[4:0], low_t[8:0], period_t[8:0], ts[23:0], 8'd0} in the 76-bit entry
        t0 = None
        for n, w in enumerate(words):
            e = w['rx_d'] | (w['tx_sb'] << 64) | (w['tx_dv'] << 65) | (w['rx_ei'] << 66) | (w['rx_sh'] << 67) | (w['rx_sb'] << 71) | (w['rx_v'] << 72) | (w['rx_st'] << 73)
            ts = (e >> 8) & 0xFFFFFF; per = (e >> 32) & 0x1FF; low = (e >> 41) & 0x1FF; st = (e >> 50) & 0x1F
            if t0 is None:
                t0 = ts
            if e == 0:
                continue
            print(f"{n:5d} {((ts - t0) & 0xFFFFFF) / 156.25:11.2f} us  state {st:2d}  burst {low / 10:5.1f} us  period {per / 10:5.1f} us")
        return
    if GEN2 and a.raw:
        for n, w in enumerate(words):
            d = ' '.join(f"{(w['rx_d'] >> 8 * b) & 0xFF:02x}" for b in range(8))
            print(f"{n:5d} rx[v={w['rx_v']} st={w['rx_st']} ei={w['rx_ei']} sb={w['rx_sb']} sh={w['rx_sh']:x}] {d}   tx[dv={w['tx_dv']} sb={w['tx_sb']}]")
        return
    if GEN2:
        gen2_decode(words, 'skp' if a.scrambled else True)
        return
    if a.raw:
        for n, w in enumerate(words):
            rx = ' '.join(('K' if w['rx_k'] >> b & 1 else ' ') + f"{(w['rx_d'] >> 8 * b) & 0xFF:02x}" for b in range(4))
            tx = ' '.join(('K' if w['tx_k'] >> b & 1 else ' ') + f"{(w['tx_d'] >> 8 * b) & 0xFF:02x}" for b in range(4))
            print(f"{n:5d} rx[v={w['rx_v']} st={w['rx_st']}] {rx}   tx {tx}")
        return
    for name, d, k, v in (('RX', 'rx_d', 'rx_k', 'rx_v'), ('TX', 'tx_d', 'tx_k', None)):
        print(f'==== {name}')
        for line in fmt_stream(descramble(symbols(words, d, k, v))):
            print('  ' + line)


if __name__ == '__main__':
    main()
