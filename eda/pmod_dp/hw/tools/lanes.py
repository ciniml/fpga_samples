# SPDX-License-Identifier: BSL-1.0
# Copyright Kenta Ida 2026.
"""Main link section shared by the two main boards: Pmod J1 (bottom edge) ->
49.9R pull-up / 10k to VCM (stacked shunts beside each line) -> 100 nF caps.

Everything on F.Cu over the In1.Cu ground, no vias in the lines. Per line:
the shunts are horizontal 0402s outwards of the pair, the line runs over their
pads (no stub; the pad's inner edge is inside the line's, so the gap of the
pair stays). P and N side by side on one row; the 10k (VCM) rows of neighbouring
lanes are staggered, and so are the 49.9R (3.3 V) rows, because the parts reach
past the middle between the lanes. Each far pad has its own via (VCM on two B.Cu
buses, 3.3 V into In2.Cu). The caps sit on the pair at the 0402 courtyard pitch. At the Pmod, P lands on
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
        self.lane_x = [self.px0 + 3.81 - 0.175 + 2.87 * (i - 1.5) for i in range(4)]   # clear of J3 / the left strip
        self.pm_x = [self.px0 + 2.54 * i for i in range(4)]
        self.y_cap = y_cap
        self.d_tap = 0.30 - w / 2              # pad centre outwards of the line (pad 0.54: inner edge 0.03 inside the line's)
        # rows: 10k of lanes 0/2, 10k of lanes 1/3, 49.9R of lanes 0/2, 49.9R of lanes 1/3
        self.y_row = [y_cap + 1.75 + 0.95 * k for k in range(4)]
        self.y_conv = y_cap + 6.05
        assert abs(self.y_conv + 2.55 - self.yt) < 0.6, (self.y_conv, self.yt)
        self.y_vcm = y_cap + 1.325             # spine of the VCM divider
        self.vcm_vias = []
        self.pwr_vias = []
        self.mirror = mirror              # True: P on the right of each pair (N passes left of the row-1 pin)
        self.len_pmod = {}

    def place_j1(self):
        place('J1', self.px0, self.yt, 90)

    def shunt(self, ref, line_net, far_net, x_line, side, y, via_dir):
        """a shunt outwards (side) of the line at row y, the line runs over its pad; via at the far pad:
        via_dir 0 = further out, +1 / -1 = below / above the pad"""
        x = x_line + side * self.d_tap
        place(ref, x + side * 0.51, y, pin_target=(pad_of(ref, line_net), x - side, y))
        fx, fy = PN(ref, far_net)
        assert abs(PN(ref, line_net)[0] - x) < 0.01, (ref, PN(ref, line_net), x)
        v = (fx, fy + via_dir * 0.69) if via_dir else (fx + side * 0.56, fy)
        track([(fx, fy), v], far_net, 0.3)
        via(*v, far_net)
        (self.vcm_vias if far_net == 'VCM' else self.pwr_vias).append(v)

    def lane(self, i, dest_p, dest_n):
        """place C / R of lane i and route caps -> Pmod; returns the cap top pads (P, N) and stores the
        lengths cap top pad -> Pmod pin (P, N) in len_pmod[i]"""
        lx, px = self.lane_x[i], self.pm_x[i]
        sg = -1 if self.mirror else 1            # side of N relative to P
        xp, xn = lx - sg * self.p / 2, lx + sg * self.p / 2
        xcp, xcn = lx - sg * 0.47, lx + sg * 0.47
        fpn, fnn = f'L{i}P_F', f'L{i}N_F'
        cp, cn = f'C{2 * i + 1}', f'C{2 * i + 2}'
        place(cp, xcp, self.y_cap, pin_target=(pad_of(cp, dest_p), xcp, self.y_cap - 1))
        place(cn, xcn, self.y_cap, pin_target=(pad_of(cn, dest_n), xcn, self.y_cap - 1))
        y10k, y50 = self.y_row[i % 2], self.y_row[2 + i % 2]
        for pol, x, side in (('P', xp, -sg), ('N', xn, sg)):
            n, edge = f'L{i}{pol}_F', (i == 0 and side < 0) or (i == 3 and side > 0)
            k = 2 * i + (1 if pol == 'P' else 2)
            self.shunt(f'R{8 + k}', n, 'VCM', x, side, y10k, -1 if edge else 0)
            self.shunt(f'R{k}', n, '+3V3', x, side, y50, 1 if edge else 0)
        rp, rn = PN(cp, fpn), PN(cn, fnn)
        yk = rp[1] + 0.09
        p_3 = [rp, (xcp, yk), (xp, yk + abs(xp - xcp)), (xp, self.y_conv - 0.3)]
        n_3 = [rn, (xcn, yk), (xn, yk + abs(xcn - xn)), (xn, self.y_conv - 0.3)]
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

    def vcm_bus(self, xs, y_spine):
        """VCM on B.Cu: one bus per row of 10k vias (the edge vias a little above), the upper ones from the
        spine at x = xs, the lower one joined to them between the first two lanes; via at the spine"""
        rows = {}
        for x, y in self.vcm_vias:
            rows.setdefault(round(y, 3), []).append(x)
        ys = sorted(rows)
        y0, y1 = round(self.y_row[0], 3), round(self.y_row[1], 3)
        track([(xs, y_spine), (xs, y0)], 'VCM', 0.25, pcbnew.B_Cu)
        for y in ys:
            if y < y1 - 1e-3 and y <= y0:
                track([(xs if y == y0 else min(rows[y]), y), (max(rows[y]), y)], 'VCM', 0.25, pcbnew.B_Cu)
                if y != y0:                     # edge via above the row
                    track([(rows[y][0], y), (rows[y][0], y0)], 'VCM', 0.25, pcbnew.B_Cu)
            else:
                if y == y1:
                    track([(min(rows[y]), y), (max(rows[y]), y)], 'VCM', 0.25, pcbnew.B_Cu)
                else:                           # edge via between the rows
                    track([(rows[y][0], y), (rows[y][0], y1), (max(rows[y1]), y1)], 'VCM', 0.25, pcbnew.B_Cu)
        x = min(rows[y1])
        track([(x, y0), (x, y1)], 'VCM', 0.25, pcbnew.B_Cu)
        via(xs, y_spine, 'VCM')
