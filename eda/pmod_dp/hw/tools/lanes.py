# SPDX-License-Identifier: BSL-1.0
# Copyright Kenta Ida 2026.
"""Main link section shared by the two main boards: Pmod J1 (bottom edge) ->
49.9R pull-up / 10k to VCM (stacked shunts beside each line) -> 100 nF caps.

Everything on F.Cu over the In1.Cu ground, no vias in the lines. Per line:
the shunts are vertical 0402s on the outer side of the pair, facing pads on
one stub (10k above with its VCM pad on top, 49.9R below with its 3.3 V pad at
the bottom, each with its own via: VCM on a B.Cu bus, 3.3 V into In2.Cu).
The caps sit on the pair at the 0402 pad pitch. At the Pmod, P lands on
row 1 (pins 1-4) from above; N passes between the row-1 pins and enters its
pin (7-10) from between the rows (from eda/pmod_dvi/hw/Pmod_DVI). The
right-angle header's row 1 is ~2 x 2.54 mm longer than row 2, so N is made
SKEW_TARGET longer than P on the board (bumps added by the caller).
"""
import math

import pcbnew

import pcblib as L
from pcblib import P, PN, pad_of, place, track, via, offset_polyline, plen, VIA_S

SKEW_TARGET = 4.13
CH = 0.3


class Lanes:
    def __init__(self, W, H, w, s, y_cap, d_shunt=None, mirror=False):
        self.W, self.H = W, H
        self.w, self.s = w, s
        self.p = w + s
        self.px0 = (W - 12.7) / 2              # Pmod pin 1 x (header centred on the board)
        self.yt = H - 6.35                     # Pmod row 1 (row 2 at +2.54, towards the edge)
        self.lane_x = [self.px0 + 3.81 + 3.0 * (i - 1.5) for i in range(4)]
        self.pm_x = [self.px0 + 2.54 * i for i in range(4)]
        self.d_shunt = d_shunt or (w / 2 + 0.525)
        self.y_cap = y_cap
        self.y_ru = y_cap + 2.5
        self.y_rd = self.y_ru + 1.9
        self.y_conv = self.y_rd + 1.65
        assert abs(self.y_conv + 2.55 - self.yt) < 0.6, (self.y_conv, self.yt)
        self.y_vcm = self.y_ru - 0.48 - 0.695
        self.vcm_vias = []
        self.pwr_vias = []
        self.mirror = mirror              # True: P on the right of each pair (N passes left of the row-1 pin)
        self.len_pmod = {}

    def place_j1(self):
        place('J1', self.px0, self.yt, 90)

    def shunts(self, rtop, rbot, line_net, x_line, side):
        """10k (rtop, VCM on top) / 49.9R (rbot, 3.3 V at the bottom) beside a line; returns the joint y"""
        x = x_line + side * self.d_shunt
        place(rtop, x, self.y_ru, pin_target=(pad_of(rtop, line_net), x, self.y_ru + 1))
        place(rbot, x, self.y_rd, pin_target=(pad_of(rbot, line_net), x, self.y_rd - 1))
        a, b = PN(rtop, line_net), PN(rbot, line_net)
        ym = round((a[1] + b[1]) / 2, 4)
        track([a, (x, ym), b], line_net, self.w)
        track([(x_line, ym), (x, ym)], line_net, self.w)
        dv = 0.27 + 0.2 + VIA_S[0] / 2
        t, bt = PN(rtop, 'VCM'), PN(rbot, '+3V3')
        track([t, (t[0], t[1] - dv)], 'VCM', 0.25)
        via(t[0], t[1] - dv, 'VCM')
        self.vcm_vias.append((t[0], t[1] - dv))
        track([bt, (bt[0], bt[1] + dv)], '+3V3', 0.3)
        via(bt[0], bt[1] + dv, '+3V3')
        self.pwr_vias.append((bt[0], bt[1] + dv))
        return ym

    def lane(self, i, dest_p, dest_n):
        """place C / R of lane i and route caps -> Pmod; returns the cap top pads (P, N) and stores the
        lengths cap top pad -> Pmod pin (P, N) in len_pmod[i]"""
        lx, px = self.lane_x[i], self.pm_x[i]
        sg = -1 if self.mirror else 1            # side of N relative to P
        xp, xn = lx - sg * self.p / 2, lx + sg * self.p / 2
        xcp, xcn = lx - sg * 0.51, lx + sg * 0.51
        fpn, fnn = f'L{i}P_F', f'L{i}N_F'
        cp, cn = f'C{2 * i + 1}', f'C{2 * i + 2}'
        place(cp, xcp, self.y_cap, pin_target=(pad_of(cp, dest_p), xcp, self.y_cap - 1))
        place(cn, xcn, self.y_cap, pin_target=(pad_of(cn, dest_n), xcn, self.y_cap - 1))
        ybp = self.shunts(f'R{9 + 2 * i}', f'R{1 + 2 * i}', fpn, xp, -sg)
        ybn = self.shunts(f'R{10 + 2 * i}', f'R{2 + 2 * i}', fnn, xn, +sg)
        rp, rn = PN(cp, fpn), PN(cn, fnn)
        yk = rp[1] + 0.09
        p_3 = [rp, (xcp, yk), (xp, yk + abs(xp - xcp)), (xp, ybp), (xp, self.y_conv - 0.3)]
        n_3 = [rn, (xcn, yk), (xn, yk + abs(xcn - xn)), (xn, ybn), (xn, self.y_conv - 0.3)]
        j1p, j1n = P('J1', str(1 + i)), P('J1', str(7 + i))
        d = j1p[0] - xp
        xch = px + sg * 1.27
        ymid = self.yt + 1.27
        tail = [(xch, ymid - CH), (xch - sg * CH, ymid), (j1n[0] + sg * CH, ymid), (j1n[0], ymid + CH), j1n]
        yc = self.y_conv
        if sg * d > 0.05:
            # both lines turn towards N's side: a coupled bend until P reaches its pin
            c = [(lx, yc - 1.0), (lx, yc), (lx + d, yc + abs(d)), (lx + d, yc + abs(d) + 1.0)]
            pc, ncl = offset_polyline(c, -sg * self.p / 2), offset_polyline(c, +sg * self.p / 2)
            p_e = [(xp, yc - 0.3), pc[1], pc[2], j1p]
            rest = abs(xch - ncl[2][0])
            n_e = [(xn, yc - 0.3), ncl[1], (xch, ncl[2][1] + rest)] + tail
        else:
            p_e = [(xp, yc - 0.3), (xp, yc), (j1p[0], yc + abs(d)), j1p]
            n_e = [(xn, yc - 0.3), (xn, yc), (xch, yc + abs(xch - xn))] + tail
        p_3, n_3 = p_3 + p_e[1:], n_3 + n_e[1:]
        track(p_3, fpn, self.w)
        track(n_3, fnn, self.w)
        # cap: count the pad-to-pad gap as length
        cpt, cnt = PN(cp, dest_p), PN(cn, dest_n)
        self.len_pmod[i] = (plen([cpt] + p_3), plen([cnt] + n_3))
        return cpt, cnt

    def bus(self, vias, netname, x_left, x_right, width=0.25):
        """a B.Cu track along a row of vias (all at one y), from x_left to x_right"""
        ys = {round(v[1], 3) for v in vias}
        assert len(ys) == 1, ys
        y = ys.pop()
        track([(x_left, y), (x_right, y)], netname, width, pcbnew.B_Cu)
        return y

    def vcm_bus(self, x_left, x_right):
        """VCM on B.Cu along the via row, from x_left to x_right (where the divider sits)"""
        ys = {round(v[1], 3) for v in self.vcm_vias}
        assert len(ys) == 1, ys
        y = ys.pop()
        track([(x_left, y), (x_right, y)], 'VCM', 0.25, pcbnew.B_Cu)
        return y
