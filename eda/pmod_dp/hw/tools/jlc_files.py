#!/usr/bin/env python3
# SPDX-License-Identifier: BSL-1.0
# Copyright Kenta Ida 2026.
"""JLCPCB assembly files from the KiCad exports in fab/:
fab/<N>_bom_full.csv (kicad-cli sch export bom, with the LCSC field) and
fab/<N>_pos.csv (kicad-cli pcb export pos) ->
fab/jlc/<N>_jlc_bom.csv (Comment, Designator, Footprint, LCSC Part #) and
fab/jlc/<N>_jlc_cpl.csv (Designator, Mid X, Mid Y, Layer, Rotation).
Parts without an LCSC number (J1, the Pmod header: hand soldered) are left
out of both. JLC places its own (EasyEDA) footprint of the LCSC part at the
CPL point and angle, so where that footprint's 0 deg orientation or origin
differs from the KiCad one, ROT_FIX / ORIGIN_FIX correct the CPL (found by
matching the pad positions of both footprints by pad number, 2026-11-24).
Parts not in the tables matched KiCad as is (passives, the FFC connector)."""
import csv, math, os, re, sys
# LCSC -> degrees to add to KiCad's rotation (EasyEDA footprint at 0 deg = KiCad footprint at -ROT_FIX)
ROT_FIX = {
    'C138714': 270,    # Main U1 TPD4E05U06 USON-10: EasyEDA rows along X, KiCad along Y
    'C2150882': 270,   # TypeC U1 HD3SS460 WQFN-28
    'C132291': 270,    # TypeC U2 FUSB302B MLP-14
    'C470965': 270,    # TypeC U4 TPS25221 SOT-23-6
}
# LCSC -> (dx, dy) mm: where the EasyEDA origin lies in the KiCad footprint frame (Y up, 0 deg)
ORIGIN_FIX = {
    'C7425333': (0.0, -3.580),  # Main J2 DP receptacle HDGC DP-GD-120PWB: EasyEDA origin 3.58 mm behind the KiCad one
    'C134092': (0.0, 0.330),   # TypeC J2 USB-C receptacle (24 pins)
    'C165948': (0.0, 1.571),   # TypeC J3 USB-C power receptacle
}
N, FAB = sys.argv[1], sys.argv[2]
os.makedirs(f'{FAB}/jlc', exist_ok=True)
lcsc = {}
rows = []
with open(f'{FAB}/{N}_bom_full.csv', newline='') as f:
    for r in csv.DictReader(f):
        if not r.get('LCSC'):
            continue
        refs = []
        for x in r['Reference'].split(','):
            x = x.strip()
            m = re.fullmatch(r'([A-Z]+)(\d+)-\1?(\d+)', x)    # KiCad 10 writes ranges (C1-C8)
            refs += [f'{m[1]}{k}' for k in range(int(m[2]), int(m[3]) + 1)] if m else [x]
        for x in refs:
            lcsc[x] = r['LCSC']
        rows.append([r['Value'], ','.join(refs), r['Footprint'].split(':')[-1], r['LCSC']])
with open(f'{FAB}/jlc/{N}_jlc_bom.csv', 'w', newline='') as f:
    w = csv.writer(f)
    w.writerow(['Comment', 'Designator', 'Footprint', 'LCSC Part #'])
    w.writerows(rows)
with open(f'{FAB}/{N}_pos.csv', newline='') as f, open(f'{FAB}/jlc/{N}_jlc_cpl.csv', 'w', newline='') as g:
    w = csv.writer(g)
    w.writerow(['Designator', 'Mid X', 'Mid Y', 'Layer', 'Rotation'])
    for r in csv.DictReader(f):
        if r['Ref'] in lcsc:
            code = lcsc[r['Ref']]
            x, y, rot = float(r['PosX']), float(r['PosY']), float(r['Rot'])
            # JLC puts the EasyEDA origin at the CPL point: move it by the origin offset turned by the part angle
            dx, dy = ORIGIN_FIX.get(code, (0.0, 0.0))
            a = math.radians(rot)
            x, y = x + dx * math.cos(a) - dy * math.sin(a), y + dx * math.sin(a) + dy * math.cos(a)
            w.writerow([r['Ref'], f"{x:.4f}mm", f"{y:.4f}mm",
                        'Top' if r['Side'] == 'top' else 'Bottom', f"{(rot + ROT_FIX.get(code, 0)) % 360:g}"])
print(f'jlc: {len(lcsc)} placements, {len(rows)} BOM lines')
