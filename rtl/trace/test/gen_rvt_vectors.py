#!/usr/bin/env python3
"""Test vectors for rvt_decoder (tb_rvt_decoder.veryl) from 25K raw captures.

    gen_rvt_vectors.py <riscv-veryl>/tools/rvt_decode.py NAME cap.kd [...]

cap.kd: "K xx" / "D xx" / "E xx" lines (riscv-veryl tools/rvt_capture25k.py)
or a riscv-veryl simulation log with "RVT k len hex" encoder entries, or an
existing test/rvt/NAME_in.mem (re-derives NAME_exp.mem, e.g. after a decoder change).
--corrupt SEED: damage ~1 % of the bytes (value changes, link-error marks,
stray K codes) to exercise the error / resync paths.
Writes test/rvt/NAME_in.mem (one input word per line, hex {err, K, byte})
(for a pipeline trace also NAME_stall.mem: STALL cycles by reason, and
NAME_gap.mem: per record {gap[7:0], 1'b0, gwhy[2:0], pw[31:0]} as rvt_stats stores them)
and test/rvt/NAME_exp.mem (one decoded record per line, hex, expected
output of the reference decoder in --resync mode):
    {trap, priv[1:0], c32, cls[2:0], wv, tv, lost, pc[31:0], word[31:0], cause[5:0] (in 8), tval[31:0]}
"""
import importlib.util
import os
import sys

spec = importlib.util.spec_from_file_location("rvt_decode", sys.argv[1])
rvt = importlib.util.module_from_spec(spec)
spec.loader.exec_module(rvt)
import random
name, src = sys.argv[2], sys.argv[3]
out = os.path.join(os.path.dirname(os.path.abspath(__file__)), "rvt")
if src.endswith("_in.mem"):
    # re-derive the expected records of an existing vector (e.g. after a decoder change)
    items = []
    for ln in open(src):
        w = int(ln, 16)
        items.append((None if w & 0x200 else bool(w & 0x100), w & 0xFF))
else:
    items = list(rvt.read_items(open(src).read().splitlines()))
if len(sys.argv) > 5 and sys.argv[4] == "--corrupt":
    rnd = random.Random(int(sys.argv[5]))
    for i in range(len(items)):
        x = rnd.random()
        if x < 0.004:
            items[i] = (False, rnd.randrange(256))
        elif x < 0.006:
            items[i] = (None, items[i][1])
        elif x < 0.008:
            items[i] = (True, rnd.choice([0xf7, 0xfb, 0x1c, 0x3c]))
with open(os.path.join(out, f"{name}_in.mem"), "w") as f:
    for k, b in items:
        f.write(f"{(0x200 if k is None else 0) | (0x100 if k else 0) | b:03x}\n")
lines = items
d = rvt.Decoder()
recs = d.decode_resync(iter(items))
with open(os.path.join(out, f"{name}_exp.mem"), "w") as f:
    for r in recs:
        trap = r.kind == "trap"
        flags = (trap << 9) | (r.priv << 7) | ((0 if trap else r.c32) << 6) | ((0 if trap else r.cls) << 3) \
            | ((r.insn is not None) << 2) | ((r.tval is not None) << 1) | int(r.lost)
        word = r.insn or 0
        cause = r.cause if trap else 0
        tval = r.tval or 0
        f.write(f"{flags:03x}{r.pc:08x}{word:08x}{cause:02x}{tval:08x}\n")
if getattr(d, "pipe_mode", False) or any(p != "R" and p != "X" for p in d.pipe):
    # pipeline trace: STALL cycles by reason, and per record the STALL cycles since
    # the previous record (saturated at 255) + the reason of the longest run
    # + the pipeline-view split {held, held_store, exbusy, raw, fetch, flush, redirect, straddle, 0}
    tot = [0] * 8
    gaps, g, gmax, gw = [], 0, 0, 0
    sp = [0] * 8          # held, hst, ex, raw, fe, fl, rd, sd

    def pw(v):
        held, hst, ex, raw, fe, fl, rd, sd = v
        return held << 24 | hst << 23 | ex << 17 | raw << 15 | fe << 6 | fl << 3 | rd << 2 | sd << 1

    for p in d.pipe:
        if p == "X":
            g, gmax, gw, sp = 0, 0, 0, [0] * 8
        elif p == "R":
            gaps.append((g, gw, pw(sp)))
            g, gmax, gw, sp = 0, 0, 0, [0] * 8
        else:
            tot[p[0]] += p[1]
            g = min(255, g + p[1])
            if p[1] > gmax:
                gmax, gw = p[1], p[0]
            why, n = p
            if why in (5, 6):
                sp[0], sp[1] = min(255, sp[0] + n), int(why == 6)
            elif why == 7:
                sp[2] = min(63, sp[2] + n)
            elif why == 2:
                sp[3] = min(3, sp[3] + n)
            elif why in (3, 4):
                sp[5] = min(7, sp[5] + n)
                sp[6] |= int(why == 4)
            else:
                sp[4] = min(511, sp[4] + n)
                sp[7] |= int(why == 1)
    with open(os.path.join(out, f"{name}_stall.mem"), "w") as f:
        f.write("".join(f"{t:x}\n" for t in tot))
    with open(os.path.join(out, f"{name}_gap.mem"), "w") as f:
        f.write("".join(f"{g:02x}{w:x}{v:08x}\n" for g, w, v in gaps))
    print(f"{name}: STALL cycles by reason {tot}")
print(f"{name}: {len(lines)} words, {len(recs)} records, {len(d.errors)} errors, {d.syncs} SYNC")
