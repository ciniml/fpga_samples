# SPDX-License-Identifier: BSL-1.0
# Copyright Kenta Ida 2026.
"""Small schematic writer shared by the three Pmod DisplayPort boards
(adapted from eda/pmod_dvi/hw/Pmod_DVI/tools/gen_sch.py).

Every connection is a short wire stub from the pin plus a net label (or a
power symbol), so the netlist is what the generator says; gen_pcb_*.py read
the netlist exported from the written schematic.
"""
import os
import uuid

import sexp
from sexp import q

HERE = os.path.dirname(os.path.abspath(__file__))
HW = os.path.dirname(HERE)
SYMDIR = '/usr/share/kicad/symbols'
LOCAL_SYM = os.path.join(HW, 'lib', 'pmod_dp.kicad_sym')
NS = uuid.UUID('8b0f4a7e-2c61-4d3b-9a15-6e2d7c4b1f90')

R0402 = 'Resistor_SMD:R_0402_1005Metric'
C0402 = 'Capacitor_SMD:C_0402_1005Metric'
C0603 = 'Capacitor_SMD:C_0603_1608Metric'
C0805 = 'Capacitor_SMD:C_0805_2012Metric'
F0805 = 'Fuse:Fuse_0805_2012Metric'

OUT = {0: (-1, 0, 180), 180: (1, 0, 0), 90: (0, 1, 270), 270: (0, -1, 90)}


def _libsym(lib, name):
    path = LOCAL_SYM if lib == 'pmod_dp' else f'{SYMDIR}/{lib}.kicad_sym'
    s = list(sexp.lib_symbol(path, name))
    ext = sexp.find(s, 'extends')
    if ext:
        pname = ext[1].strip('"')
        parent = list(sexp.lib_symbol(path, pname))
        props = {e[1]: e for e in s if isinstance(e, list) and e[0] == 'property'}
        body = []
        for e in parent[2:]:
            if isinstance(e, list) and e[0] == 'property' and e[1] in props:
                body.append(props.pop(e[1]))
            elif isinstance(e, list) and e[0] == 'symbol':
                sub = list(e)
                sub[1] = sub[1].replace(pname, name)
                body.append(sub)
            else:
                body.append(e)
        body += list(props.values())
        s = [s[0], s[1]] + body
    s[1] = q(f'{lib}:{name}')
    return s


def _pin_table(sym, unit=1):
    out = {}
    for sub in sexp.find_all(sym, 'symbol'):
        if sub[1].strip('"').split('_')[-2] not in ('0', str(unit)):
            continue
        for p in sexp.find_all(sub, 'pin'):
            at = sexp.find(p, 'at')
            out[sexp.find(p, 'number')[1].strip('"')] = (float(at[1]), float(at[2]), int(float(at[3])))
    return out


class Sheet:
    def __init__(self, name, parts, dnp=()):
        self.name = name
        self.parts = parts          # ref -> (LCSC, MPN)
        self.dnp = set(dnp)
        self.items = []
        self.lib = {}
        self.n_pwr = 0
        self.n_flg = 0
        self.root = self.uid('root')
        self.done = {}

    def uid(self, *k):
        return str(uuid.uuid5(NS, '/'.join(map(str, (self.name,) + k))))

    def use(self, *lib_ids):
        for lid in lib_ids:
            if lid not in self.lib:
                self.lib[lid] = _libsym(*lid.split(':'))

    @staticmethod
    def prop(name, val, x, y, hide=False, angle=0):
        h = ' (hide yes)' if hide else ''
        return f'(property {q(name)} {q(val)} (at {x:.2f} {y:.2f} {angle}) (effects (font (size 1.27 1.27)){h}))'

    def place(self, lib_id, ref, value, x, y, footprint='', ref_xy=None, val_xy=None, desc='', extra=None,
              unit=1, in_bom=True):
        self.use(lib_id)
        sym = self.lib[lib_id]
        pins = _pin_table(sym, unit)
        rx, ry = ref_xy if ref_xy else (x + 2.54, y - 2.54)
        vx, vy = val_xy if val_xy else (x + 2.54, y + 2.54)
        power = ref.startswith('#')
        props = [self.prop('Reference', ref, rx, ry, hide=power), self.prop('Value', value, vx, vy),
                 self.prop('Footprint', footprint, x, y, hide=True), self.prop('Datasheet', '~', x, y, hide=True),
                 self.prop('Description', desc, x, y, hide=True)]
        extra = dict(extra or {})
        if ref in self.parts:
            extra['LCSC'], extra['MPN'] = self.parts[ref]
        for k, v in extra.items():
            props.append(self.prop(k, v, x, y, hide=True))
        pin_s = ' '.join(f'(pin {q(n)} (uuid {self.uid(ref, "pin", n)}))' for n in pins)
        bom = 'no' if (power or not in_bom) else 'yes'
        txt = (f'(symbol (lib_id {q(lib_id)}) (at {x:.2f} {y:.2f} 0) (unit {unit}) (exclude_from_sim no) '
               f'(in_bom {bom}) (on_board {"no" if power else "yes"}) (dnp {"yes" if ref in self.dnp else "no"}) '
               f'(uuid {self.uid(ref)}) ' + ' '.join(props) + ' ' + pin_s +
               f' (instances (project {q(self.name)} (path {q("/" + self.root)} (reference {q(ref)}) (unit {unit})))))')
        self.items.append(sexp.parse(txt)[0])
        return {n: (x + px, y - py, a) for n, (px, py, a) in pins.items()}

    def wire(self, x1, y1, x2, y2):
        self.items.append(sexp.parse(f'(wire (pts (xy {x1:.2f} {y1:.2f}) (xy {x2:.2f} {y2:.2f})) '
                                     f'(stroke (width 0) (type default)) (uuid {self.uid("w", x1, y1, x2, y2)}))')[0])

    def label(self, name, x, y, angle):
        just = 'left bottom' if angle in (0, 90) else 'right bottom'
        self.items.append(sexp.parse(f'(label {q(name)} (at {x:.2f} {y:.2f} {angle}) '
                                     f'(effects (font (size 1.27 1.27)) (justify {just})) '
                                     f'(uuid {self.uid("l", name, x, y)}))')[0])

    def power(self, net, x, y):
        lid = 'power:GND' if net == 'GND' else 'power:+3V3'
        self.n_pwr += 1
        ref = f'#PWR{self.n_pwr:02d}'
        self.place(lid, ref, net, x, y, val_xy=(x, y + 5.08 if net == 'GND' else y - 5.08))

    def flag(self, net, x, y):
        """PWR_FLAG on `net` (a stub down to a label / power symbol)"""
        self.n_flg += 1
        self.place('power:PWR_FLAG', f'#FLG{self.n_flg:02d}', 'PWR_FLAG', x, y, val_xy=(x, y - 3.81))
        self.wire(x, y, x, y + 5.08)
        if net in ('GND', '+3V3'):
            self.power(net, x, y + 5.08)
        else:
            self.label(net, x, y + 5.08, 270)

    def noconn(self, x, y):
        self.items.append(sexp.parse(f'(no_connect (at {x:.2f} {y:.2f}) (uuid {self.uid("nc", x, y)}))')[0])

    def connect(self, pins, num, net, stub=2.54):
        """stub outward from a pin, then a label (None: no-connect flag). GND / +3V3 as power symbols
        where the stub points the natural way, labels otherwise"""
        x, y, a = pins[num]
        key = (round(x, 2), round(y, 2))
        if key in self.done:        # stacked pins (same point): one stub is enough
            assert self.done[key] == net, (num, net, self.done[key])
            return
        self.done[key] = net
        if net is None:
            self.noconn(x, y)
            return
        dx, dy, la = OUT[a]
        ex, ey = x + dx * stub, y + dy * stub
        self.wire(x, y, ex, ey)
        if net in ('GND', '+3V3'):
            # always a power symbol (a plain "GND" label would make a separate local net)
            self.power(net, ex, ey)
        else:
            self.label(net, ex, ey, la)

    def text(self, s, x, y, size=1.27):
        self.items.append(sexp.parse(f'(text {q(s)} (exclude_from_sim no) (at {x:.2f} {y:.2f} 0) '
                                     f'(effects (font (size {size} {size})) (justify left)) '
                                     f'(uuid {self.uid("t", s)}))')[0])

    def two(self, ref, val, x, y, n1, n2, desc, fp=R0402, lib_id='Device:R'):
        """vertical two-terminal part, pin 1 (top) on n1, pin 2 (bottom) on n2"""
        r = self.place(lib_id, ref, val, x, y, footprint=fp, ref_xy=(x + 2.54, y - 1.27),
                       val_xy=(x + 2.54, y + 1.27), desc=desc)
        self.connect(r, '1', n1)
        self.connect(r, '2', n2)

    def write(self, path, title, rev, date, comment=''):
        lib_s = '(lib_symbols ' + ' '.join(sexp.dump(s, 2) for s in self.lib.values()) + ')'
        body = '\n\t'.join(sexp.dump(it, 1) for it in self.items)
        txt = f'''(kicad_sch (version 20250114) (generator "eeschema") (generator_version "9.0")
\t(uuid {self.root})
\t(paper "A3")
\t(title_block (title {q(title)}) (date {q(date)}) (rev {q(rev)}) (company "fpga_samples / eda/pmod_dp") (comment 1 {q(comment)}))
\t{lib_s}
\t{body}
\t(sheet_instances (path "/" (page "1")))
\t(embedded_fonts no)
)
'''
        open(path, 'w').write(txt)
