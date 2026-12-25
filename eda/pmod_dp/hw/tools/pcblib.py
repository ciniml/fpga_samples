# SPDX-License-Identifier: BSL-1.0
# Copyright Kenta Ida 2026.
"""Board helpers shared by gen_pcb_*.py (adapted from eda/pmod_dvi/hw/Pmod_DVI/tools/gen_pcb.py).

Board coordinates are mm from the board's top-left corner (y down); the board
sits at (X0, Y0) on the page. The netlist comes from the generated schematic.
"""
import math
import os
import subprocess

import pcbnew

import sexp

X0, Y0 = 100.0, 80.0
FPDIR = '/usr/share/kicad/footprints'
TMP = os.environ.get('TMPDIR', '/tmp')
HW = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

VIA_S = (0.45, 0.2)
VIA_P = (0.6, 0.3)

board = None
NAME = PRJ = None
COMPS, NETS = {}, {}
FP = {}
netinfo = {}
HIDE_REFS = set()
REF_SIZE = None                      # reference text height (mm); None keeps the footprint's


def mm(v):
    return pcbnew.FromMM(v)


def pt(x, y):
    return pcbnew.VECTOR2I(mm(X0 + x), mm(Y0 + y))


def read_netlist():
    net_file = os.path.join(TMP, NAME + '.net')
    subprocess.run(['kicad-cli', 'sch', 'export', 'netlist', '--format', 'kicadsexpr', '-o', net_file,
                    os.path.join(PRJ, NAME + '.kicad_sch')], check=True, capture_output=True)
    t = sexp.parse(open(net_file).read())[0]
    comps = {}
    for c in sexp.find_all(sexp.find(t, 'components'), 'comp'):
        ref = sexp.find(c, 'ref')[1].strip('"')
        comps[ref] = {
            'value': sexp.find(c, 'value')[1].strip('"'),
            'footprint': sexp.find(c, 'footprint')[1].strip('"'),
            'uuid': sexp.find(c, 'tstamps')[1].strip('"'),
            'fields': {},
            'dnp': any(sexp.find(pr, 'name')[1].strip('"') == 'dnp' for pr in sexp.find_all(c, 'property')),
            'nobom': any(sexp.find(pr, 'name')[1].strip('"') == 'exclude_from_bom' for pr in sexp.find_all(c, 'property')),
        }
        d = sexp.find(c, 'description')
        if d:
            comps[ref]['fields']['Description'] = d[1].strip('"')
        fl = sexp.find(c, 'fields')
        for f in sexp.find_all(fl or [], 'field'):
            fname = sexp.find(f, 'name')[1].strip('"')
            if fname not in ('Footprint', 'Datasheet', 'Description') and len(f) > 2:
                comps[ref]['fields'][fname] = f[2].strip('"')
    nets = {}
    for n in sexp.find_all(sexp.find(t, 'nets'), 'net'):
        name = sexp.find(n, 'name')[1].strip('"')
        for node in sexp.find_all(n, 'node'):
            nets[(sexp.find(node, 'ref')[1].strip('"'), sexp.find(node, 'pin')[1].strip('"'))] = name
    return comps, nets


def init(name, layers=4):
    global board, NAME, PRJ, COMPS, NETS
    NAME = name
    PRJ = os.path.join(HW, name)
    COMPS, NETS = read_netlist()
    board = pcbnew.NewBoard(os.path.join(PRJ, NAME + '.kicad_pcb'))
    board.SetCopperLayerCount(layers)
    ds = board.GetDesignSettings()
    ds.m_HoleClearance = mm(0.2)
    ds.m_HoleToHoleMin = mm(0.25)
    ds.m_CopperEdgeClearance = mm(0.2)
    FP.clear()
    netinfo.clear()
    return board


def net(name):
    if name not in netinfo:
        ni = pcbnew.NETINFO_ITEM(board, name)
        board.Add(ni)
        netinfo[name] = ni
    return netinfo[name]


def nn(name):
    """schematic net name as it appears in the netlist"""
    return name if name in ('GND', '+3V3') or name.startswith('/') else '/' + name


def load_fp(fpid):
    lib, name = fpid.split(':')
    path = os.path.join(HW, 'lib', 'pmod_dp.pretty') if lib == 'pmod_dp' else os.path.join(FPDIR, lib + '.pretty')
    fp = pcbnew.FootprintLoad(path, name)
    fp.SetFPID(pcbnew.LIB_ID(lib, name))
    return fp


def place(ref, x, y, rot=0, pin_target=None, side='F'):
    """place a footprint; with pin_target=(pad, x, y) try the four rotations
    and keep the one that puts that pad nearest the target"""
    c = COMPS[ref]
    fp = load_fp(c['footprint'])
    fp.SetReference(ref)
    fp.SetValue(c['value'])
    fp.SetPath(pcbnew.KIID_PATH('/' + c['uuid']))
    fp.SetSheetfile(NAME + '.kicad_sch')
    fp.SetSheetname('')
    for k, v in c['fields'].items():
        fp.SetField(k, v)
        if k != 'Description':
            fp.GetField(k).SetVisible(False)
    fp.Reference().SetVisible(ref not in HIDE_REFS)
    if REF_SIZE:
        fp.Reference().SetTextSize(pcbnew.VECTOR2I(mm(REF_SIZE), mm(REF_SIZE)))
        fp.Reference().SetTextThickness(mm(min(0.15, REF_SIZE * 0.15)))
    fp.Value().SetVisible(False)
    fp.SetDNP(c['dnp'])
    fp.SetExcludedFromBOM(c['nobom'])
    board.Add(fp)
    fp.SetPosition(pt(x, y))
    if pin_target:
        pn, tx, ty = pin_target
        best = None
        for r in (0, 90, 180, 270):
            fp.SetOrientationDegrees(r)
            p = [p for p in fp.Pads() if p.GetNumber() == pn][0].GetPosition()
            d = math.hypot(pcbnew.ToMM(p.x) - X0 - tx, pcbnew.ToMM(p.y) - Y0 - ty)
            if best is None or d < best[0] - 1e-6:
                best = (d, r)
        rot = best[1]
    fp.SetOrientationDegrees(rot)
    for p in fp.Pads():
        n = NETS.get((ref, p.GetNumber()))
        if n:
            p.SetNet(net(n))
    FP[ref] = fp
    return fp


def pad_of(ref, netname):
    for (r, n), name in sorted(NETS.items()):
        if r == ref and name.lstrip('/') == netname.lstrip('/'):
            return n
    raise KeyError((ref, netname))


def P(ref, num):
    p = [p for p in FP[ref].Pads() if p.GetNumber() == num][0].GetPosition()
    return (round(pcbnew.ToMM(p.x) - X0, 4), round(pcbnew.ToMM(p.y) - Y0, 4))


def PN(ref, netname):
    return P(ref, pad_of(ref, netname))


def track(points, netname, width, layer=pcbnew.F_Cu):
    for (x1, y1), (x2, y2) in zip(points, points[1:]):
        if abs(x1 - x2) < 1e-6 and abs(y1 - y2) < 1e-6:
            continue
        t = pcbnew.PCB_TRACK(board)
        t.SetStart(pt(x1, y1))
        t.SetEnd(pt(x2, y2))
        t.SetWidth(mm(width))
        t.SetLayer(layer)
        t.SetNet(net(nn(netname)))
        board.Add(t)


def via(x, y, netname, size=VIA_S):
    v = pcbnew.PCB_VIA(board)
    v.SetPosition(pt(x, y))
    v.SetWidth(mm(size[0]))
    v.SetDrill(mm(size[1]))
    v.SetNet(net(nn(netname)))
    board.Add(v)


def pvia(ref, netname, dx=0.0, dy=0.0, size=VIA_S, w=0.3):
    """short stub from a pad to a via at (dx, dy) from the pad centre"""
    x, y = PN(ref, netname)
    track([(x, y), (x + dx, y + dy)], netname, w)
    via(x + dx, y + dy, netname, size)
    return (x + dx, y + dy)


def plen(points):
    return sum(math.hypot(b[0] - a[0], b[1] - a[1]) for a, b in zip(points, points[1:]))


def offset_polyline(pts, d):
    """offset a polyline by d (positive = to the +x side of a downward path), miter joins"""
    def seg_off(a, b):
        dx, dy = b[0] - a[0], b[1] - a[1]
        L = math.hypot(dx, dy)
        return (dy / L * d, -dx / L * d)
    out = []
    n = len(pts)
    for i in range(n):
        if i == 0:
            o = seg_off(pts[0], pts[1])
            out.append((pts[0][0] + o[0], pts[0][1] + o[1]))
        elif i == n - 1:
            o = seg_off(pts[-2], pts[-1])
            out.append((pts[-1][0] + o[0], pts[-1][1] + o[1]))
        else:
            o1 = seg_off(pts[i - 1], pts[i])
            o2 = seg_off(pts[i], pts[i + 1])
            a1 = (pts[i - 1][0] + o1[0], pts[i - 1][1] + o1[1])
            d1 = (pts[i][0] - pts[i - 1][0], pts[i][1] - pts[i - 1][1])
            a2 = (pts[i][0] + o2[0], pts[i][1] + o2[1])
            d2 = (pts[i + 1][0] - pts[i][0], pts[i + 1][1] - pts[i][1])
            den = d1[0] * d2[1] - d1[1] * d2[0]
            if abs(den) < 1e-12:
                out.append(a2)
                continue
            t = ((a2[0] - a1[0]) * d2[1] - (a2[1] - a1[1]) * d2[0]) / den
            out.append((a1[0] + d1[0] * t, a1[1] + d1[1] * t))
    return out


def outline(W, H, c=1.0):
    poly = [(c, 0), (W - c, 0), (W, c), (W, H - c), (W - c, H), (c, H), (0, H - c), (0, c), (c, 0)]
    for a, b in zip(poly, poly[1:]):
        s = pcbnew.PCB_SHAPE(board)
        s.SetShape(pcbnew.SHAPE_T_SEGMENT)
        s.SetStart(pt(*a))
        s.SetEnd(pt(*b))
        s.SetLayer(pcbnew.Edge_Cuts)
        s.SetWidth(mm(0.05))
        board.Add(s)
    board.GetDesignSettings().SetAuxOrigin(pt(0, H))


def zone(layer, netname, W, H, poly=None, clearance=0.2, priority=0):
    z = pcbnew.ZONE(board)
    z.SetLayer(layer)
    z.SetNet(net(nn(netname)))
    if poly is None:
        c, e = 1.0, 0.3
        poly = [(c + e, e), (W - c - e, e), (W - e, c + e), (W - e, H - c - e), (W - c - e, H - e),
                (c + e, H - e), (e, H - c - e), (e, c + e)]
    ol = z.Outline()
    ol.NewOutline()
    for x, y in poly:
        ol.Append(mm(X0 + x), mm(Y0 + y))
    z.SetLocalClearance(mm(clearance))
    z.SetMinThickness(mm(0.2))
    z.SetPadConnection(pcbnew.ZONE_CONNECTION_THERMAL)
    z.SetThermalReliefGap(mm(0.25))
    z.SetThermalReliefSpokeWidth(mm(0.3))
    z.SetIslandRemovalMode(pcbnew.ISLAND_REMOVAL_MODE_ALWAYS)
    z.SetAssignedPriority(priority)
    board.Add(z)
    return z


def silk(text, x, y, layer=pcbnew.F_SilkS, size=0.8, thick=0.12, rot=0):
    t = pcbnew.PCB_TEXT(board)
    t.SetText(text)
    t.SetPosition(pt(x, y))
    t.SetLayer(layer)
    t.SetTextSize(pcbnew.VECTOR2I(mm(size), mm(size)))
    t.SetTextThickness(mm(thick))
    t.SetTextAngleDegrees(rot)
    if layer == pcbnew.B_SilkS:
        t.SetMirrored(True)
    board.Add(t)
    return t


def bumps(x0, y0, extra, flat=0.5, hmax=0.5, side=1, even=False):
    """45 degree bumps to the `side` (+1: +x) of a downward line at x0 from y0 adding `extra` mm;
    returns the points. even: as few bumps as hmax allows, all of the same height (no small last bump)"""
    pts = []
    y = y0
    k = 2 * math.sqrt(2) - 2
    h_even = extra / (math.ceil(extra / (hmax * k) - 1e-9) * k) if even and extra > 1e-3 else None
    while extra > 1e-3:
        h = h_even or min(extra / k, hmax)
        pts += [(x0, y), (x0 + side * h, y + h), (x0 + side * h, y + h + flat), (x0, y + 2 * h + flat)]
        extra -= h * k
        y += 2 * h + flat + 0.6
    return pts


def save():
    filler = pcbnew.ZONE_FILLER(board)
    filler.Fill(board.Zones())
    board.Save(os.path.join(PRJ, NAME + '.kicad_pcb'))


def strip_courtyard(fp, silk=True):
    """an alternative footprint fitted instead of another one in the same place: no courtyard (DRC accepts
    the overlap) and no silkscreen outline"""
    for g in list(fp.GraphicalItems()):
        if g.GetLayer() in (pcbnew.F_CrtYd, pcbnew.B_CrtYd) or (silk and g.GetLayer() in (pcbnew.F_SilkS, pcbnew.B_SilkS)):
            fp.Remove(g)
    fp.SetAllowMissingCourtyard(True)


def clip_silk(fp, W, H, margin=0.2):
    """remove the footprint silk segments that come closer than `margin` to the board edge (connectors that
    overhang the edge)"""
    for g in list(fp.GraphicalItems()):
        if g.GetLayer() not in (pcbnew.F_SilkS, pcbnew.B_SilkS):
            continue
        bb = g.GetBoundingBox()
        x0, y0 = pcbnew.ToMM(bb.GetLeft()) - X0, pcbnew.ToMM(bb.GetTop()) - Y0
        x1, y1 = pcbnew.ToMM(bb.GetRight()) - X0, pcbnew.ToMM(bb.GetBottom()) - Y0
        if x0 < margin or y0 < margin or x1 > W - margin or y1 > H - margin:
            fp.Remove(g)


def place_ffc(ref, xf, yf, escape_vias=False):
    """vertical FFC connector (XUNPU FPC-0.5AL-12PB) at rot 90: the long axis along y (the cable arcs
    sideways over to the neighbouring board), pin 1 at the bottom (Pmod side), odd pins in the right
    column. Ground: pin 1 / pin 12 to the mounting pads next to them, pins 4 / 6 to a via between the
    columns (beside pin 5), the mounting pads to vias beyond their outer ends."""
    place(ref, xf, yf, 90)
    p1, p12 = P(ref, '1'), P(ref, '12')
    track([p1, (p1[0], yf + 3.6)], 'GND', 0.3)
    track([p12, (p12[0], yf - 3.6)], 'GND', 0.3)
    p4, p6, p5 = P(ref, '4'), P(ref, '6'), P(ref, '5')
    v = (xf, p5[1])
    track([p4, (p4[0] + 0.7, p4[1]), v], 'GND', 0.2)
    track([p6, (p6[0] + 0.7, p6[1]), v], 'GND', 0.2)
    via(*v, 'GND')
    for s in (-1, 1):
        track([(xf, yf + s * 4.4), (xf, yf + s * 5.75)], 'GND', 0.4)
        via(xf, yf + s * 5.75, 'GND', VIA_P)
    if escape_vias:
        # the odd (right) column is boxed in by the even column: short stubs out to vias beyond it
        for n in ('3', '5', '7', '9', '11'):
            q = P(ref, n)
            if (ref, n) not in NETS:
                continue
            x = q[0] + 1.15
            track([q, (x, q[1])], NETS[(ref, n)], 0.2)
            via(x, q[1], NETS[(ref, n)])
