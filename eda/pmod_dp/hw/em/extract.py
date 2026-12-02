#!/usr/bin/env python3
# SPDX-License-Identifier: BSL-1.0
"""Copper of selected nets from a KiCad board, for the openEMS models in this directory.

Copied from ac_phantom_load/hw/em and extended: every two-pad R or C part
between the nets is recorded (parts[]), DNP parts skipped. Runs with the system Python (pcbnew). Writes JSON: per copper layer and net the merged
copper (zones + tracks + pads + via lands) as simple polygons (fractured), the plated holes
of those nets, the straight track segments (for mesh lines), every two-pad capacitor between them, and the pads of the chosen ICs.

usage: extract.py <board.kicad_pcb> <out.json> --nets GND,/HTX_P [--ics J1,J2] [--window x0,y0,x1,y1]
Coordinates in mm, KiCad page coordinates (y down).
"""
import argparse
import json

import pcbnew

MAX_ERR = pcbnew.FromMM(0.05)


def mm(v):
    return round(pcbnew.ToMM(v), 4)


def outlines(ps):
    ps.Fracture()
    out = []
    for i in range(ps.OutlineCount()):
        c = ps.COutline(i)
        out.append([[mm(c.CPoint(k).x), mm(c.CPoint(k).y)] for k in range(c.PointCount())])
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("board")
    ap.add_argument("out")
    ap.add_argument("--nets", required=True)
    ap.add_argument("--ics", default="")
    ap.add_argument("--window", default="")
    a = ap.parse_args()
    nets = a.nets.split(",")
    b = pcbnew.LoadBoard(a.board)
    layers = [l for l in b.GetEnabledLayers().CuStack()]
    win = None
    if a.window:
        x0, y0, x1, y1 = [pcbnew.FromMM(float(v)) for v in a.window.split(",")]
        win = pcbnew.SHAPE_POLY_SET()
        win.NewOutline()
        for x, y in [(x0, y0), (x1, y0), (x1, y1), (x0, y1)]:
            win.Append(x, y)

    copper = {}
    for l in layers:
        ln = b.GetLayerName(l)
        for n in nets:
            ps = pcbnew.SHAPE_POLY_SET()
            for z in b.Zones():
                if not z.GetIsRuleArea() and z.GetNetname() == n and z.IsOnLayer(l):
                    ps.Append(z.GetFilledPolysList(l))
            for t in b.GetTracks():
                if t.GetNetname() == n and t.IsOnLayer(l):
                    t.TransformShapeToPolygon(ps, l, 0, MAX_ERR, pcbnew.ERROR_INSIDE)
            for fp in b.GetFootprints():
                for p in fp.Pads():
                    if p.GetNetname() == n and p.IsOnLayer(l) and p.FlashLayer(l):
                        p.TransformShapeToPolygon(ps, l, 0, MAX_ERR, pcbnew.ERROR_INSIDE)
            if ps.OutlineCount() == 0:
                continue
            ps.Simplify()
            if win is not None:
                ps.BooleanIntersection(win)
            if ps.OutlineCount():
                copper.setdefault(ln, {})[n] = outlines(ps)

    holes = []
    for t in b.GetTracks():
        if t.GetClass() == "PCB_VIA" and t.GetNetname() in nets:
            holes.append({"net": t.GetNetname(), "x": mm(t.GetX()), "y": mm(t.GetY()), "drill": mm(t.GetDrillValue())})
    for fp in b.GetFootprints():
        for p in fp.Pads():
            if p.GetNetname() in nets and p.GetAttribute() == pcbnew.PAD_ATTRIB_PTH:
                d = p.GetDrillSize()
                holes.append({"net": p.GetNetname(), "x": mm(p.GetX()), "y": mm(p.GetY()), "drill": mm(min(d.x, d.y))})

    tracks = []
    for t in b.GetTracks():
        if t.GetClass() == "PCB_TRACK" and t.GetNetname() in nets:
            s, e = t.GetStart(), t.GetEnd()
            tracks.append({"net": t.GetNetname(), "layer": b.GetLayerName(t.GetLayer()), "x0": mm(s.x), "y0": mm(s.y), "x1": mm(e.x), "y1": mm(e.y), "w": mm(t.GetWidth())})

    caps, ics = [], []
    want = a.ics.split(",") if a.ics else []
    for fp in b.GetFootprints():
        ref = fp.GetReference()
        pads = list(fp.Pads())
        rec = lambda p: {
            "num": p.GetNumber(),
            "net": p.GetNetname(),
            "x": mm(p.GetX()),
            "y": mm(p.GetY()),
            "w": mm(p.GetBoundingBox().GetWidth()),
            "h": mm(p.GetBoundingBox().GetHeight()),
        }
        side = "B.Cu" if fp.GetLayer() == pcbnew.B_Cu else "F.Cu"
        if ref[0] in "RC" and len(pads) == 2 and {p.GetNetname() for p in pads} <= set(nets) and pads[0].GetNetname() != pads[1].GetNetname():
            if fp.IsDNP():
                continue
            caps.append({"ref": ref, "value": fp.GetValue(), "fp": str(fp.GetFPID().GetLibItemName()), "layer": side, "pads": [rec(p) for p in pads]})
        if ref in want:
            ics.append({"ref": ref, "layer": side, "pads": [rec(p) for p in pads]})

    if a.window:
        wx0, wy0, wx1, wy1 = [float(v) for v in a.window.split(",")]
        inside = lambda x, y: wx0 <= x <= wx1 and wy0 <= y <= wy1
        holes = [h for h in holes if inside(h["x"], h["y"])]
        caps = [c for c in caps if all(inside(p["x"], p["y"]) for p in c["pads"])]
        tracks = [t for t in tracks if inside(t["x0"], t["y0"]) and inside(t["x1"], t["y1"])]

    ds = b.GetDesignSettings()
    json.dump(
        {"board": a.board, "thickness": mm(ds.GetBoardThickness()), "layers": [b.GetLayerName(l) for l in layers], "copper": copper, "holes": holes, "tracks": tracks, "parts": caps, "ics": ics},
        open(a.out, "w"),
    )
    print(f"{a.out}: {sum(len(v) for d in copper.values() for v in d.values())} polygons, {len(holes)} holes, {len(caps)} R/C parts, {len(ics)} ICs")


if __name__ == "__main__":
    main()
