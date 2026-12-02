#!/usr/bin/env python3
# SPDX-License-Identifier: BSL-1.0
"""openEMS (FDTD) model of the DisplayPort main link, from the board (after USB3_SS_Tap/em/ss.py).
Sections: main = Pmod_DP_Main J1 -> caps -> J2; ln = Pmod_DP_TypeC J1 -> caps -> U1; ss = U1 -> J2 (USB-C).
Stackup JLC04161H-7628 without solder mask (2D: +4 ohm on Zdiff). Caps = PEC bridge; the 49.9 ohm
pull-ups are left out unless --shunts (the J1 port is the 50 ohm source), their pads and stubs stay.
All lines of the section have 50 ohm lumped ports (In1.Cu -> F.Cu); one pair is driven at the near end."""
import argparse, json, os
import numpy as np
from matplotlib.path import Path
from CSXCAD import ContinuousStructure
from openEMS import openEMS
from openEMS.physical_constants import EPS0

PP, CORE = 0.2104, 1.065
Z = {"B.Cu": 0.0, "In2.Cu": PP, "In1.Cu": PP + CORE, "F.Cu": 2 * PP + CORE}
CU_T = {"F.Cu": 35e-6, "B.Cu": 35e-6, "In1.Cu": 15.2e-6, "In2.Cu": 15.2e-6}
TAND, F_LOSS, R0 = 0.02, 5e9, 50.0
# section -> window, near part, far part, pairs: name -> ((near P, near N), (far P, far N)) net names, part pads found by net
def main_pairs(nm):
    return {f"L{i}": ((f"/{nm(i,'P')}", f"/{nm(i,'N')}"), (f"/L{i}P", f"/L{i}N")) for i in range(4)}
SEC = {
    "main": dict(win=(101.6, 91.3, 114.6, 117.2), near="J1", far="J2",
                 pairs={f"L{i}": ((f"/L{i}F_P", f"/L{i}F_N"), (f"/L{i}P", f"/L{i}N")) for i in range(4)}),
    "ln": dict(win=(101.6, 94.6, 114.8, 127.6), near="J1", far="U1",
               pairs={f"L{i}": ((f"/L{i}F_P", f"/L{i}F_N"), (f"/LN{c}P", f"/LN{c}N")) for i, c in enumerate("ABCD")}),
    "ss": dict(win=(101.2, 85.0, 110.0, 98.0), near="U1", far="J2",
               pairs={k: ((f"/{k}P", f"/{k}N"),) * 2 for k in ("CTX1", "CRX1", "CTX2", "CRX2")}),
}

def thin(lines, d=0.035):
    out = []
    for v in sorted(lines):
        if not out or v - out[-1] >= d:
            out.append(v)
    return out

def pad_gap(pads):
    p, q = pads
    if abs(p["x"] - q["x"]) > abs(p["y"] - q["y"]):
        lo, hi = sorted([p, q], key=lambda t: t["x"]); hw = min(p["h"], q["h"]) / 2
        return [lo["x"] + lo["w"] / 2, p["y"] - hw], [hi["x"] - hi["w"] / 2, p["y"] + hw], 0
    lo, hi = sorted([p, q], key=lambda t: t["y"]); hw = min(p["w"], q["w"]) / 2
    return [p["x"] - hw, lo["y"] + lo["h"] / 2], [p["x"] + hw, hi["y"] - hi["h"] / 2], 1

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("geom"); ap.add_argument("section", choices=list(SEC)); ap.add_argument("drive"); ap.add_argument("out")
    ap.add_argument("--fmax", type=float, default=10e9); ap.add_argument("--res", type=float, default=0.075)
    ap.add_argument("--threads", type=int, default=5); ap.add_argument("--end", type=float, default=1e-4)
    ap.add_argument("--maxts", type=int, default=120000); ap.add_argument("--shunts", action="store_true"); ap.add_argument("--pdelay", type=float, default=23.6, help="ps, extra delay of the Pmod header row 1 (P) over row 2 (N), outside the model: P is launched this much later and its reference plane moved out"); ap.add_argument("--nscale", type=float, default=1.0, help="N excitation over P: |a_p|/|a_n| of a run with 1.0 (the lumped ports realise different amplitudes)"); ap.add_argument("--dry", action="store_true")
    a = ap.parse_args(); os.makedirs(a.out, exist_ok=True)
    d = json.load(open(a.geom)); S = SEC[a.section]; wx0, wy0, wx1, wy1 = S["win"]
    inw = lambda x, y, m=0.0: wx0 - m <= x <= wx1 + m and wy0 - m <= y <= wy1 + m
    allnets = set(d["copper"]["F.Cu"])
    def nn(n):  # old net naming /L0P_F
        return n if n in allnets else n[:3] + n[-1] + "_F"
    pairs = {k: tuple(tuple(nn(n) for n in e) for e in v) for k, v in S["pairs"].items()}
    lane = {n for v in pairs.values() for e in v for n in e}
    pads = {}
    for ic in d["ics"]:
        for p in ic["pads"]:
            pads.setdefault((ic["ref"], p["net"]), p)
    in1 = Path.make_compound_path(*[Path(q) for q in d["copper"]["In1.Cu"]["GND"]])
    solid = lambda x, y: all(in1.contains_point((x + r * np.cos(t), y + r * np.sin(t))) for r in (0.0, 0.1) for t in np.arange(0, 2 * np.pi, np.pi / 4))

    def walk(net, p):
        """points along the F.Cu tracks of the net, starting at the pad, every 0.02 mm"""
        segs = [t for t in d["tracks"] if t["net"] == net and t["layer"] == "F.Cu"]
        at, prev, out = (p["x"], p["y"]), None, []
        for _ in range(40):
            best = None
            for i, t in enumerate(segs):
                for (a0, b0) in (((t["x0"], t["y0"]), (t["x1"], t["y1"])), ((t["x1"], t["y1"]), (t["x0"], t["y0"]))):
                    if i != prev and abs(a0[0] - at[0]) < 0.4 and abs(a0[1] - at[1]) < (0.4 if prev is None else 0.02) and abs(a0[0] - at[0]) < (0.4 if prev is None else 0.02):
                        dd = np.hypot(a0[0] - at[0], a0[1] - at[1])
                        if best is None or dd < best[0]:
                            best = (dd, i, a0, b0)
            if best is None:
                return out
            _, prev, a0, b0 = best
            L = np.hypot(b0[0] - a0[0], b0[1] - a0[1])
            out += [(a0[0] + (b0[0] - a0[0]) * s / L, a0[1] + (b0[1] - a0[1]) * s / L) for s in np.arange(0, L, 0.02)]
            at = b0
        return out

    ports_def, k = [], 1
    for pk, (near, far) in pairs.items():
        for end, ref, nets in (("near", S["near"], near), ("far", S["far"], far)):
            for j, net in enumerate(nets):
                p = pads[(ref, net)]; pos = None
                if ref == "J1":
                    for q in walk(net, p):
                        if solid(*q):
                            pos = q; break
                else:
                    for dy in (0, 0.1, -0.1, 0.2, -0.2, 0.3, -0.3):
                        if abs(dy) <= p["h"] / 2 and solid(p["x"], p["y"] + dy):
                            pos = (p["x"], p["y"] + dy); break
                    if pos is None:
                        pos = (p["x"], p["y"]); print("WARN: no solid In1 under", ref, net)
                if pos is None:
                    raise SystemExit(f"no port position {ref} {net}")
                ex = (1.0 if j == 0 else -a.nscale) if (pk == a.drive and end == "near") else 0.0
                ports_def.append((k, pos[0], pos[1], ex, f"{ref}:{net[1:]}", pk, end, j)); k += 1

    CSX = ContinuousStructure(); FDTD = openEMS(EndCriteria=a.end, NrTS=a.maxts)
    FDTD.SetGaussExcite(a.fmax / 2, a.fmax / 2); FDTD.SetBoundaryCond(["PML_8"] * 4 + ["MUR", "MUR"]); FDTD.SetCSX(CSX)
    mesh = CSX.GetGrid(); mesh.SetDeltaUnit(1e-3)
    mx, my = [wx0, wx1], [wy0, wy1]
    for _, x, y, *_r in ports_def:
        mx.append(x); my.append(y)
    for t in d["tracks"]:
        if t["net"] not in lane or not inw(t["x0"], t["y0"]):
            continue
        hw = t["w"] / 2
        if abs(t["y0"] - t["y1"]) < 0.01 and abs(t["x0"] - t["x1"]) >= 0.4: my += [t["y0"] - hw, t["y0"] + hw]
        elif abs(t["x0"] - t["x1"]) < 0.01 and abs(t["y0"] - t["y1"]) >= 0.4: mx += [t["x0"] - hw, t["x0"] + hw]
    parts = [c for c in d["parts"] if (c["ref"][0] == "C" and {p["net"] for p in c["pads"]} <= lane) or (a.shunts and c["ref"][0] == "R" and any(p["net"] in lane for p in c["pads"]))]
    for c in parts:
        s, e, ny = pad_gap(c["pads"]); mx += [s[0], e[0]]; my += [s[1], e[1]]
    mesh.AddLine("x", thin(mx)); mesh.AddLine("y", thin(my))
    mesh.SmoothMeshLines("x", a.res, 1.3); mesh.SmoothMeshLines("y", a.res, 1.3)
    ext = (0.15, 0.4, 0.8, 1.4, 2.2, 3.2, 4.4)
    for ax, lo, hi in (("x", wx0, wx1), ("y", wy0, wy1)):
        mesh.AddLine(ax, [lo - v for v in ext] + [hi + v for v in ext])
    zl = list(Z.values()) + list(np.linspace(Z["In1.Cu"], Z["F.Cu"], 4)[1:-1]) + list(np.linspace(0, Z["In2.Cu"], 4)[1:-1]) + list(np.linspace(Z["In2.Cu"], Z["In1.Cu"], 8)[1:-1])
    zl += [Z["F.Cu"] + v for v in (0.08, 0.2, 0.4, 0.7, 1.1, 1.7, 2.5, 3.5)] + [-v for v in (0.08, 0.2, 0.4, 0.7, 1.1, 1.7, 2.5)]
    mesh.AddLine("z", zl)
    gx, gy = np.array(mesh.GetLines("x")), np.array(mesh.GetLines("y"))
    sx = lambda v: float(gx[np.argmin(np.abs(gx - v))]); sy = lambda v: float(gy[np.argmin(np.abs(gy - v))])
    bx0, bx1, by0, by1 = wx0 - 4.5, wx1 + 4.5, wy0 - 4.5, wy1 + 4.5
    w = 2 * np.pi * F_LOSS * EPS0 * TAND
    for name, z0, z1, er in [("pp_bot", 0, Z["In2.Cu"], 4.4), ("core", Z["In2.Cu"], Z["In1.Cu"], 4.6), ("pp_top", Z["In1.Cu"], Z["F.Cu"], 4.4)]:
        CSX.AddMaterial(name, epsilon=er, kappa=w * er).AddBox([bx0, by0, z0], [bx1, by1, z1], priority=1)
    for layer, nets in d["copper"].items():
        cu = CSX.AddConductingSheet(f"cu_{layer[:-3]}", conductivity=5.8e7, thickness=CU_T[layer])
        for net, polys in nets.items():
            for poly in polys:
                cu.AddPolygon(np.array(poly).T, "z", Z[layer], priority=10)
    pec = CSX.AddMetal("holes")
    for h in d["holes"]:
        if not inw(h["x"], h["y"], 4.5): continue
        x, y, r = sx(h["x"]), sy(h["y"]), h["drill"] / 2
        pec.AddBox([x, y, 0], [x, y, Z["F.Cu"]], priority=20)
        pec.AddBox([h["x"] - r, h["y"] - r, 0], [h["x"] + r, h["y"] + r, Z["F.Cu"]], priority=20)
    for c in parts:
        s, e, ny = pad_gap(c["pads"]); z = Z[c["layer"]]
        start, stop = [sx(s[0]), sy(s[1]), z], [sx(e[0]), sy(e[1]), z]
        if c["ref"][0] == "C": pec.AddBox(start, stop, priority=30)
        else: CSX.AddLumpedElement(c["ref"], ny=ny, caps=True, R=float(c["value"].split()[0])).AddBox(start, stop, priority=30)
    ports = {}
    for k, x, y, ex, *_r in ports_def:
        ports[k] = FDTD.AddLumpedPort(k, R0, [sx(x), sy(y), Z["In1.Cu"]], [sx(x), sy(y), Z["F.Cu"]], "z", excite=ex, priority=40, **({"delay": a.pdelay * 1e-12} if (ex > 0 and a.section != "ss") else {}))
    g = [len(mesh.GetLines(q)) for q in "xyz"]
    print(f"mesh {g} = {np.prod(g) / 1e6:.2f} Mcells, min cell x {np.diff(gx).min():.3f} y {np.diff(gy).min():.3f}, {len(parts)} parts", [c["ref"] for c in parts])
    for k, x, y, ex, name, *_r in ports_def:
        print(f"  port {k:2d} {name:10s} ({sx(x):.3f},{sy(y):.3f}) want ({x:.3f},{y:.3f}) ex {ex:+.0f}")
    CSX.Write2XML(os.path.join(a.out, "model.xml"))
    if a.dry: return
    FDTD.Run(a.out, cleanup=True, numThreads=a.threads)
    f = np.arange(1, 501) * (a.fmax / 500); A, B = {}, {}
    for k, p in ports.items():
        p.CalcPort(a.out, f, ref_impedance=R0)
        A[k], B[k] = (p.uf_tot + R0 * p.if_tot) / 2, (p.uf_tot - R0 * p.if_tot) / 2
    if a.section != "ss":   # reference plane of the J1 P ports: behind the longer header pin
        for k, _, _, _, _, pk, e, j in ports_def:
            if e == "near" and j == 0:
                A[k] = A[k] * np.exp(2j * np.pi * f * a.pdelay * 1e-12); B[k] = B[k] * np.exp(-2j * np.pi * f * a.pdelay * 1e-12)
    num = {(pk, e, j): k for k, _, _, _, _, pk, e, j in ports_def}
    q = lambda pk, e: (num[(pk, e, 0)], num[(pk, e, 1)])
    p1, n1 = q(a.drive, "near"); p2, n2 = q(a.drive, "far")
    ad = (A[p1] - A[n1]) / np.sqrt(2)
    acd = 20 * np.log10(np.abs((A[p1] + A[n1]) / (A[p1] - A[n1])).max()); ratio = float(np.abs(A[p1] / A[n1])[124])
    dd = lambda P: (B[P[0]] - B[P[1]]) / np.sqrt(2) / ad
    cd = lambda P: (B[P[0]] + B[P[1]]) / np.sqrt(2) / ad
    res = {"f_GHz": f / 1e9, "Sdd11": dd((p1, n1)), "Sdd21": dd((p2, n2)), "Scd21": cd((p2, n2)), "Scd11": cd((p1, n1))}
    for pk in pairs:
        if pk != a.drive:
            res[f"NEXT_{pk}"], res[f"FEXT_{pk}"] = dd(q(pk, "near")), dd(q(pk, "far"))
    db = lambda s: 20 * np.log10(np.abs(s) + 1e-12)
    keys = [k for k in res if k != "f_GHz"]
    L = [f"{a.section} {a.drive} {a.geom} shunts={a.shunts}", "f GHz  " + " ".join(f"{k:>9s}" for k in keys)]
    for fg in (1, 1.35, 2, 2.5, 2.7, 4, 5, 6, 8):
        i = np.argmin(np.abs(f / 1e9 - fg)); L.append(f"{f[i]/1e9:5.2f}  " + " ".join(f"{db(res[k][i]):9.1f}" for k in keys))
    ph = np.unwrap(np.angle(res["Sdd21"])); L.append(f"drive balance: |a_p/a_n| {ratio:.4f}, common/differential {acd:.1f} dB, nscale {a.nscale}" + ("  WARN: Scd/Scd11 not usable" if acd > -40 else ""))
    L.append(f"group delay 2.5 GHz {(-np.gradient(ph, f) / 2 / np.pi)[124]*1e12:.0f} ps")
    # P/N transit-time skew is seen in Scd21; TDR 25 ps edge
    df = f[1] - f[0]; H = np.exp(-((np.pi * f * 25e-12) / 3.2) ** 2); N = 16384
    s = np.concatenate([[np.real(res["Sdd11"][0])], res["Sdd11"] * H])
    rho = np.cumsum(np.fft.irfft(s, n=N)); t = np.arange(N) / (N * df); zt = 100 * (1 + rho) / (1 - rho)
    gd = (-np.gradient(ph, f) / 2 / np.pi)[124]; end = max(2 * gd, 60e-12); i0, i1 = np.searchsorted(t, 0.03e-9), np.searchsorted(t, end)
    m, M = i0 + zt[i0:i1].argmin(), i0 + zt[i0:i1].argmax()
    L.append(f"TDR (25 ps) within the line (0.03..{end*1e9:.2f} ns): min {zt[m]:.1f} at {t[m]*1e12:.0f} ps, max {zt[M]:.1f} at {t[M]*1e12:.0f} ps (round trip)")
    L.append("TDR " + " ".join(f"{tt*1e12:.0f}:{zt[np.searchsorted(t, tt)]:.0f}" for tt in np.arange(0.02e-9, end + 0.1e-9, 0.02e-9)))
    i2 = np.searchsorted(t, 1.2e-9); res["tdr_t"], res["tdr_z"] = t[:i2], zt[:i2]
    txt = "\n".join(L); print(txt); open(os.path.join(a.out, "result.txt"), "w").write(txt + "\n"); np.savez(os.path.join(a.out, "sparams.npz"), **res)

main()
