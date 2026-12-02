#!/usr/bin/env python3
# SPDX-License-Identifier: BSL-1.0
# Copyright Kenta Ida 2026.
"""Generate the schematics of the two-board Pmod DisplayPort (see ../DESIGN.md):

- Pmod_DP_Main:  main link Pmod -> DisplayPort receptacle (HPD, DP_PWR, CONFIG1/2)
- Pmod_DP_TypeC: main link Pmod -> HD3SS460 -> USB-C, FUSB302B, VBUS load switch
- Pmod_DP_AUX:   AUX Pmod (passives only) -> FFC to either main board

Main link Pmod (both main boards, the pinout of the old TangFPGAExtensions
board): 1..4 = ML0..ML3 P, 7..10 = ML0..ML3 N. Per line: 49.9R to 3.3 V on
the FPGA side (fitted; source-end termination of the old board), 10k to VCM
(not fitted; VCM = 10k / 10k + 100 nF, not fitted), 100 nF AC coupling.

FFC (XUNPU FPC-0.5AL-12PB, 12 pins 0.5 mm, vertical: the cable leaves upwards and arcs
over to the other board; the same part and rotation on every board, so a
reversed-contact (type B) cable gives pin n <-> pin n):
1 GND 2 AUX_P 3 AUX_N 4 GND 5 EN 6 GND 7 HPD_INT_N 8 SCL 9 SDA 10 POL 11 VBUS_EN 12 GND
Wire header (2x6 / 2x3, not fitted): 1 GND 2 GND 3 AUX_P 4 AUX_N 5 GND 6 HPD_INT_N
7 SDA 8 SCL 9 EN 10 POL 11 VBUS_EN 12 GND.
"""
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from schgen import Sheet, R0402, C0402, C0603, C0805, F0805  # noqa: E402

HW = os.path.dirname(HERE)
DATE, REV = '2026-11-22', 'A'

# ---------------------------------------------------------------- parts (JLC basic where there is one)
R49R9 = ('C25120', 'UNI-ROYAL 0402WGF499JTCE')
R10K = ('C25744', 'UNI-ROYAL 0402WGF1002TCE')
R100K = ('C25741', 'UNI-ROYAL 0402WGF1003TCE')
R4K7 = ('C25900', 'UNI-ROYAL 0402WGF4701TCE')
R5K1 = ('C25905', 'UNI-ROYAL 0402WGF5101TCE')
R20K = ('C25765', 'UNI-ROYAL 0402WGF2002TCE')
R1M = ('C26083', 'UNI-ROYAL 0402WGF1004TCE')
C100N = ('C1525', 'Samsung CL05B104KO5NNNC')
C1U = ('C52923', 'Samsung CL05A105KA5NQNC')
C10U_0603 = ('C19702', 'Samsung CL10A106KP8NNNC')
C10U_0805 = ('C15850', 'Samsung CL21A106KAYNNNE')
C470P = ('C1537', 'FH 0402B471K500NT')
PTC500 = ('C20978', 'BHFUSE SMD0805P050TF')
ESD4 = ('C138714', 'TI TPD4E05U06DQAR')
FFC12 = ('C3446047', 'XUNPU FPC-0.5AL-12PB')
DPCONN = ('C7425333', 'HDGC DP-GD-120PWB')
USBC = ('C134092', 'Molex 1054500101')
USBC_PWR = ('C165948', 'HRO TYPE-C-31-M-12')
HD3SS460 = ('C2150882', 'TI HD3SS460RHRT')
FUSB302B = ('C132291', 'onsemi FUSB302BMPX')
TPS25221 = ('C470965', 'TI TPS25221DBVR')

FP_PMOD = 'pmod_dp:Conn_Pmod_Spec_B_Thin'
FP_PMOD_HS = 'pmod_dp:Conn_Pmod_Spec_B_Thin_HS'  # main link: no inner-layer pads on the lane pins
FP_FFC = 'pmod_dp:FPC_0.5mm_12P_Vertical_XUNPU_FPC-0.5AL-12PB'
FP_HOLE = 'MountingHole:MountingHole_2.2mm_M2_Pad_Via'
FP_ESD = 'Package_SON:USON-10_2.5x1.0mm_P0.5mm'

FFC_NETS = {1: 'GND', 2: 'AUX_P', 3: 'AUX_N', 4: 'GND', 5: 'EN', 6: 'GND', 7: 'HPD_INT_N', 8: 'SCL',
            9: 'SDA', 10: 'POL', 11: 'VBUS_EN', 12: 'GND'}
HDR_NETS = {1: 'GND', 2: 'GND', 3: 'AUX_P', 4: 'AUX_N', 5: 'GND', 6: 'HPD_INT_N', 7: 'SDA', 8: 'SCL',
            9: 'EN', 10: 'POL', 11: 'VBUS_EN', 12: 'GND'}


def pmod_main(s, x, y):
    """J1: main link Pmod"""
    j1 = s.place('Connector_Generic:Conn_02x06_Top_Bottom', 'J1', 'Pmod (main link)', x, y, footprint=FP_PMOD_HS,
                 ref_xy=(x + 1.27, y - 10.16), val_xy=(x + 1.27, y + 10.16),
                 desc='Pmod 2x6 right angle (main link: 1-4 ML0-3 P, 7-10 ML0-3 N)')
    for i in range(4):
        s.connect(j1, str(1 + i), f'L{i}P_F', stub=5.08)
        s.connect(j1, str(7 + i), f'L{i}N_F', stub=5.08)
    for n, net in (('5', 'GND'), ('11', 'GND'), ('6', '+3V3'), ('12', '+3V3')):
        s.connect(j1, n, net, stub=5.08)


def lane_network(s, x0, y0, cap_out):
    """per line: 49.9R pull-up (R1-R8), 10k to VCM (R9-R16, DNP), 100 nF (C1-C8) to cap_out(i, pol);
    VCM divider R17 / R18 + C9 (DNP)"""
    for i in range(4):
        for k, pol in enumerate('PN'):
            n = 2 * i + k
            x, y = x0 + n * 30.48, y0
            f = f'L{i}{pol}_F'
            s.two(f'R{1 + n}', '49.9', x, y, '+3V3', f, f'49.9R 1% 0402 (ML{i} {pol}: pull-up to 3.3 V, source termination)')
            s.two(f'R{9 + n}', '10k', x + 10.16, y, 'VCM', f, f'10k 1% 0402 (ML{i} {pol}: bias to VCM, not fitted)')
            s.two(f'C{1 + n}', '100n', x + 20.32, y, f, cap_out(i, pol), f'100 nF 16 V X7R 0402 (ML{i} {pol} AC coupling)',
                  fp=C0402, lib_id='Device:C')
    s.two('R17', '10k', x0, y0 + 25.4, '+3V3', 'VCM', '10k 1% 0402 (VCM divider, not fitted)')
    s.two('R18', '10k', x0 + 10.16, y0 + 25.4, 'VCM', 'GND', '10k 1% 0402 (VCM divider, not fitted)')
    s.two('C9', '100n', x0 + 20.32, y0 + 25.4, 'VCM', 'GND', '100 nF 16 V X7R 0402 (VCM, not fitted)', fp=C0402,
          lib_id='Device:C')


def lane_parts(parts):
    for n in range(8):
        parts[f'R{1 + n}'] = R49R9
        parts[f'R{9 + n}'] = R10K
        parts[f'C{1 + n}'] = C100N
    parts['R17'] = parts['R18'] = R10K
    parts['C9'] = C100N


LANE_DNP = {f'R{9 + n}' for n in range(8)} | {'R17', 'R18', 'C9'}


def ffc(s, ref, x, y, nets):
    j = s.place('Connector_Generic_MountingPin:Conn_01x12_MountingPin', ref, 'FFC 12P 0.5mm', x, y, footprint=FP_FFC,
                ref_xy=(x - 2.54, y - 17.78), val_xy=(x - 2.54, y + 22.86),
                desc='FFC 12 pins 0.5 mm, vertical (top entry) (AUX link): 1 GND 2 AUX_P 3 AUX_N 4 GND 5 EN 6 GND '
                     '7 HPD_INT_N 8 SCL 9 SDA 10 POL 11 VBUS_EN 12 GND')
    for n in range(1, 13):
        s.connect(j, str(n), nets.get(n), stub=5.08)
    s.connect(j, 'MP', 'GND')


def header(s, ref, x, y, n_pins, nets):
    lid = f'Connector_Generic:Conn_02x0{n_pins // 2}_Odd_Even'
    fp = f'Connector_PinHeader_2.54mm:PinHeader_2x0{n_pins // 2}_P2.54mm_Vertical'
    j = s.place(lid, ref, 'Wire link', x, y, footprint=fp, ref_xy=(x + 1.27, y - 10.16), val_xy=(x + 1.27, y + 12.7),
                desc='2.54 mm header for jumper wires instead of the FFC (not fitted)', in_bom=False)
    for n in range(1, n_pins + 1):
        s.connect(j, str(n), nets.get(n), stub=5.08)


def holes(s, x, y):
    for k in range(2):
        h = s.place('Mechanical:MountingHole_Pad', f'H{k + 1}', 'M2', x + k * 10.16, y, footprint=FP_HOLE,
                    desc='M2 mounting hole (spacer to hold the board level)', in_bom=False)
        s.connect(h, '1', 'GND')


def esd(s, ref, x, y, nets):
    """TPD4E05U06 (flow-through): nets for channels (1/10, 2/9, 4/7, 5/6)"""
    u = s.place('Power_Protection:TPD4E05U06DQA', ref, 'TPD4E05U06DQA', x, y, footprint=FP_ESD,
                ref_xy=(x - 5.08, y - 15.24), val_xy=(x - 5.08, y + 15.24), desc='4-channel ESD protection, 0.5 pF, USON-10')
    for (p, q_), net in zip((('1', '10'), ('2', '9'), ('4', '7'), ('5', '6')), nets):
        s.connect(u, p, net)
        s.connect(u, q_, net)
    s.connect(u, '3', 'GND')
    s.connect(u, '8', 'GND')


def flags(s, nets, x=25.4, y=22.86):
    for k, net in enumerate(nets):
        s.flag(net, x + k * 12.7, y)


# ================================================================ Pmod_DP_Main
def main_dp():
    parts = {}
    lane_parts(parts)
    parts.update({'J2': DPCONN, 'R19': R100K, 'R20': R10K, 'R21': R1M, 'R22': R1M, 'F1': PTC500, 'U1': ESD4,
                  'C10': C10U_0603, 'C11': C100N, 'J3': FFC12})
    s = Sheet('Pmod_DP_Main', parts, dnp=LANE_DNP | {'J4'})
    pmod_main(s, 33.02, 76.2)
    lane_network(s, 63.5, 60.96, lambda i, pol: f'L{i}{pol}')

    # DisplayPort receptacle
    j2 = s.place('pmod_dp:DisplayPort', 'J2', 'DisplayPort', 330.2, 101.6,
                 footprint='pmod_dp:DisplayPort_HDGC-DP-GD-120PWB', ref_xy=(330.2, 71.12), val_xy=(330.2, 132.08),
                 desc='DisplayPort receptacle, right angle SMD (HDGC DP-GD-120PWB)')
    jn = {'1': 'L0P', '3': 'L0N', '4': 'L1P', '6': 'L1N', '7': 'L2P', '9': 'L2N', '10': 'L3P', '12': 'L3N',
          '2': 'GND', '5': 'GND', '8': 'GND', '11': 'GND', '16': 'GND', '19': 'GND', 'FG': 'GND',
          '13': 'CONFIG1', '14': 'CONFIG2', '15': 'AUX_P', '17': 'AUX_N', '18': 'HPD', '20': 'DP_PWR'}
    for n, net in jn.items():
        s.connect(j2, n, net, stub=5.08)

    # HPD: 100k pull-down at the connector, 10k series to the FFC (the old board pulled it up: fixed)
    s.two('R19', '100k', 76.2, 152.4, 'HPD', 'GND', '100k 1% 0402 (HPD pull-down)')
    s.two('R20', '10k', 88.9, 152.4, 'HPD', 'HPD_INT_N', '10k 1% 0402 (HPD series to the FFC)')
    # CONFIG1 / 2: "connected to ground through a pull-down device" (DP 1.2 Table 4-4 note 1)
    s.two('R21', '1M', 101.6, 152.4, 'CONFIG1', 'GND', '1M 1% 0402 (CONFIG1 pull-down)')
    s.two('R22', '1M', 114.3, 152.4, 'CONFIG2', 'GND', '1M 1% 0402 (CONFIG2 pull-down)')
    # DP_PWR: 3.3 V through a 500 mA polyfuse
    s.two('F1', '500mA', 127.0, 152.4, '+3V3', 'DP_PWR', 'polyfuse 500 mA 0805 (DP_PWR from 3.3 V)', fp=F0805,
          lib_id='Device:Polyfuse')
    esd(s, 'U1', 157.48, 157.48, ('AUX_P', 'AUX_N', 'HPD', None))
    s.two('C10', '10u', 182.88, 152.4, '+3V3', 'GND', '10 uF 10 V X5R 0603 (3.3 V)', fp=C0603, lib_id='Device:C')
    s.two('C11', '100n', 193.04, 152.4, '+3V3', 'GND', '100 nF 16 V X7R 0402 (3.3 V)', fp=C0402, lib_id='Device:C')

    ffc(s, 'J3', 233.68, 160.02, {n: v for n, v in FFC_NETS.items() if v in ('GND', 'AUX_P', 'AUX_N', 'HPD_INT_N')})
    # wire link (not fitted): 1x3 at the board edge, 1 AUX_P 2 AUX_N 3 HPD (GND from the Pmod)
    j4 = s.place('Connector_Generic:Conn_01x03', 'J4', 'Wire link', 274.32, 157.48,
                 footprint='Connector_PinHeader_2.54mm:PinHeader_1x03_P2.54mm_Vertical',
                 desc='2.54 mm header for jumper wires instead of the FFC (not fitted): 1 AUX_P 2 AUX_N 3 HPD',
                 in_bom=False)
    for n, net in (('1', 'AUX_P'), ('2', 'AUX_N'), ('3', 'HPD_INT_N')):
        s.connect(j4, n, net, stub=5.08)
    holes(s, 302.26, 152.4)
    flags(s, ['+3V3', 'GND'])

    notes = [
        'Pmod DisplayPort, main link board (DP receptacle). J1 = any Pmod: 1-4 ML0-3 P, 7-10 ML0-3 N (old board pinout).',
        'Main link: 49.9R pull-ups to 3.3 V on the FPGA side (R1-R8, fitted), 10k to VCM (R9-R16, R17/R18/C9: not fitted), 100 nF AC coupling.',
        'AUX link on J3 (FFC) to Pmod_DP_AUX: AUX_P / AUX_N straight through (AC coupling and bias are on the AUX board), HPD on FFC 7.',
        'HPD: 100k pull-down, 10k series. CONFIG1/2: 1M pull-downs. DP_PWR: 3.3 V through F1 (500 mA).',
    ]
    for i, t in enumerate(notes):
        s.text(t, 25.4, 241.3 + i * 3.81)
    s.write(os.path.join(HW, 'Pmod_DP_Main', 'Pmod_DP_Main.kicad_sch'),
            'Pmod DisplayPort main link (DP receptacle)', REV, DATE,
            'Main link on any Pmod, AUX link on the FFC to Pmod_DP_AUX')


# ================================================================ Pmod_DP_AUX
def aux():
    parts = {'R1': R100K, 'R2': R100K, 'R3': R100K, 'R4': R100K, 'R5': R49R9, 'R6': R49R9, 'R7': R100K, 'R8': R100K,
             'C1': C100N, 'C2': C100N, 'C3': C100N, 'J2': FFC12}
    s = Sheet('Pmod_DP_AUX', parts, dnp={'R5', 'R6', 'J3'})
    x, y = 33.02, 76.2
    j1 = s.place('Connector_Generic:Conn_02x06_Top_Bottom', 'J1', 'Pmod (AUX link)', x, y, footprint=FP_PMOD,
                 ref_xy=(x + 1.27, y - 10.16), val_xy=(x + 1.27, y + 10.16),
                 desc='Pmod 2x6 right angle (1 AUX_P 2 HPD/INT_N 3 VBUS_EN 4 SDA 7 AUX_N 8 POL 9 EN 10 SCL)')
    for n, net in (('1', 'AUX_P_F'), ('2', 'HPD_INT_N'), ('3', 'VBUS_EN'), ('4', 'SDA'), ('5', 'GND'), ('6', '+3V3'),
                   ('7', 'AUX_N_F'), ('8', 'POL'), ('9', 'EN'), ('10', 'SCL'), ('11', 'GND'), ('12', '+3V3')):
        s.connect(j1, n, net, stub=5.08)
    # FPGA side: 100k / 100k mid bias (Type-C Rev.B), 49.9R pull-ups not fitted (the old DP board)
    for k, (pol, xx) in enumerate((('P', 76.2), ('N', 132.08))):
        f = f'AUX_{pol}_F'
        s.two(f'R{1 + 2 * k}', '100k', xx, 60.96, '+3V3', f, f'100k 1% 0402 (AUX {pol} bias, FPGA side, to 3.3 V)')
        s.two(f'R{2 + 2 * k}', '100k', xx + 10.16, 60.96, f, 'GND', f'100k 1% 0402 (AUX {pol} bias, FPGA side, to GND)')
        s.two(f'R{5 + k}', '49.9', xx + 20.32, 60.96, '+3V3', f, f'49.9R 1% 0402 (AUX {pol} pull-up, not fitted: old DP board option)')
        s.two(f'C{1 + k}', '100n', xx + 30.48, 60.96, f, f'AUX_{pol}', f'100 nF 16 V X7R 0402 (AUX {pol} AC coupling)',
              fp=C0402, lib_id='Device:C')
    # line side: AUX+ pulled down, AUX- pulled up (source side, DP spec)
    s.two('R7', '100k', 76.2, 91.44, 'AUX_P', 'GND', '100k 1% 0402 (AUX+ line side pull-down)')
    s.two('R8', '100k', 88.9, 91.44, '+3V3', 'AUX_N', '100k 1% 0402 (AUX- line side pull-up)')
    s.two('C3', '100n', 101.6, 91.44, '+3V3', 'GND', '100 nF 16 V X7R 0402 (3.3 V)', fp=C0402, lib_id='Device:C')
    ffc(s, 'J2', 233.68, 81.28, FFC_NETS)
    header(s, 'J3', 274.32, 78.74, 12, HDR_NETS)
    flags(s, ['+3V3', 'GND'])
    notes = [
        'Pmod DisplayPort, AUX link board (passives only). J1 = any Pmod: 1 AUX_P 7 AUX_N 2 HPD / INT_N 3 VBUS_EN 4 SDA 10 SCL 8 POL 9 EN.',
        'AUX: FPGA-side 100k / 100k bias (R1-R4), 49.9R pull-ups not fitted (R5/R6), 100 nF AC coupling, line side AUX+ 100k down / AUX- 100k up.',
        'The other signals pass straight to the FFC (J2); their pull-ups / pull-downs are on the main boards.',
        'Same pins as the old DP board J2 (1 AUX_P, 7 AUX_N, 2 HPD) and the Type-C Rev.B J2 except pin 3 (AMSEL -> VBUS_EN).',
    ]
    for i, t in enumerate(notes):
        s.text(t, 25.4, 241.3 + i * 3.81)
    s.write(os.path.join(HW, 'Pmod_DP_AUX', 'Pmod_DP_AUX.kicad_sch'), 'Pmod DisplayPort AUX link (passives)', REV, DATE,
            'AUX_CH bias / AC coupling and the Type-C control lines, FFC to the main boards')


# ================================================================ Pmod_DP_TypeC
def typec():
    parts = {}
    lane_parts(parts)
    parts.update({'U1': HD3SS460, 'C10': C100N, 'C11': C1U, 'R19': R10K, 'R20': R10K, 'R21': R10K, 'R22': R10K,
                  'R23': R1M, 'R24': R1M, 'U2': FUSB302B, 'C12': C100N, 'C13': C1U, 'C14': C470P, 'C15': C470P,
                  'R25': R4K7, 'R26': R4K7, 'R27': R4K7, 'J2': USBC, 'J3': USBC_PWR, 'R28': R5K1,
                  'R29': R5K1, 'U4': TPS25221, 'R30': R20K, 'R31': R100K, 'C16': C10U_0603, 'C17': C10U_0603,
                  'R32': R10K, 'C18': C10U_0603, 'J4': FFC12})
    s = Sheet('Pmod_DP_TypeC', parts, dnp=LANE_DNP | {'R22', 'J5'})
    pmod_main(s, 33.02, 76.2)
    ln = 'ABCD'
    lane_network(s, 63.5, 60.96, lambda i, pol: f'LN{ln[i]}{pol}')

    # HD3SS460
    x, y = 101.6, 152.4
    u1 = s.place('pmod_dp:HD3SS460', 'U1', 'HD3SS460', x, y,
                 footprint='Package_DFN_QFN:WQFN-28-1EP_3.5x5.5mm_P0.5mm_EP2.05x4.05mm', ref_xy=(x, y - 25.4),
                 val_xy=(x, y + 25.4), desc='USB-C alt mode 4-lane cross-point mux (SS + SBU), WQFN-28 RHR')
    un = {'16': 'LNAP', '15': 'LNAN', '19': 'LNBP', '18': 'LNBN', '21': 'LNCP', '20': 'LNCN', '24': 'LNDP',
          '23': 'LNDN', '1': 'CRX1P', '2': 'CRX1N', '4': 'CTX1P', '5': 'CTX1N', '6': 'CTX2P', '7': 'CTX2N',
          '9': 'CRX2P', '10': 'CRX2N', '11': 'SBU1', '12': 'SBU2', '13': 'AUX_P', '14': 'AUX_N',
          '3': 'POL', '8': 'AMSEL', '17': 'EN', '22': '+3V3', '29': 'GND',
          '25': None, '26': None, '27': None, '28': None}
    for n, net in un.items():
        s.connect(u1, n, net, stub=5.08)
    s.two('C10', '100n', 139.7, 132.08, '+3V3', 'GND', '100 nF 16 V X7R 0402 (HD3SS460 VCC)', fp=C0402, lib_id='Device:C')
    s.two('C11', '1u', 149.86, 132.08, '+3V3', 'GND', '1 uF 25 V X5R 0402 (HD3SS460 VCC)', fp=C0402, lib_id='Device:C')
    # 3-level controls (FPGA drives EN / POL open drain; H = released to 3.3 V)
    s.two('R19', '10k', 139.7, 157.48, '+3V3', 'EN', '10k 1% 0402 (HD3SS460 EN pull-up)')
    s.two('R20', '10k', 149.86, 157.48, '+3V3', 'POL', '10k 1% 0402 (HD3SS460 POL pull-up)')
    s.two('R21', '10k', 160.02, 157.48, '+3V3', 'AMSEL', '10k 1% 0402 (AMSEL strap: H = 4-lane DP, pin assignment C/E)')
    s.two('R22', '10k', 170.18, 157.48, 'AMSEL', 'GND',
          '10k 1% 0402 (AMSEL strap to GND, not fitted: L = 2-lane DP + USB3 (D/F); both fitted = M)')
    s.two('R23', '1M', 180.34, 157.48, 'SBU1', 'GND', '1M 1% 0402 (CSBU1 pull-down, HD3SS460 Figure 14)')
    s.two('R24', '1M', 190.5, 157.48, 'SBU2', 'GND', '1M 1% 0402 (CSBU2 pull-down, HD3SS460 Figure 14)')

    # FUSB302B
    x, y = 101.6, 213.36
    u2 = s.place('Interface_USB:FUSB302BMPX', 'U2', 'FUSB302BMPX', x, y,
                 footprint='Package_DFN_QFN:WQFN-14-1EP_2.5x2.5mm_P0.5mm_EP1.45x1.45mm', ref_xy=(x + 5.08, y - 12.7),
                 val_xy=(x + 5.08, y + 12.7), desc='USB PD PHY (CC, VCONN), I2C')
    for n, net in {'1': 'CC2', '14': 'CC2', '10': 'CC1', '11': 'CC1', '2': 'VBUS', '12': 'VBUS', '13': 'VBUS',
                   '3': '+3V3', '4': '+3V3', '5': 'HPD_INT_N', '6': 'SCL', '7': 'SDA', '8': 'GND', '9': 'GND',
                   '15': 'GND'}.items():
        s.connect(u2, n, net, stub=5.08)
    s.two('C12', '100n', 139.7, 203.2, '+3V3', 'GND', '100 nF 16 V X7R 0402 (FUSB302B VDD)', fp=C0402, lib_id='Device:C')
    s.two('C13', '1u', 149.86, 203.2, '+3V3', 'GND', '1 uF 25 V X5R 0402 (FUSB302B VDD)', fp=C0402, lib_id='Device:C')
    s.two('C14', '470p', 160.02, 203.2, 'CC1', 'GND', '470 pF 50 V X7R 0402 (CC1)', fp=C0402, lib_id='Device:C')
    s.two('C15', '470p', 170.18, 203.2, 'CC2', 'GND', '470 pF 50 V X7R 0402 (CC2)', fp=C0402, lib_id='Device:C')
    s.two('R25', '4.7k', 139.7, 228.6, '+3V3', 'SDA', '4.7k 1% 0402 (SDA pull-up)')
    s.two('R26', '4.7k', 149.86, 228.6, '+3V3', 'SCL', '4.7k 1% 0402 (SCL pull-up)')
    s.two('R27', '4.7k', 160.02, 228.6, '+3V3', 'HPD_INT_N', '4.7k 1% 0402 (INT_N pull-up)')

    # USB-C receptacle (alt mode)
    x, y = 279.4, 106.68
    j2 = s.place('Connector:USB_C_Receptacle', 'J2', 'USB-C', x, y,
                 footprint='Connector_USB:USB_C_Receptacle_Molex_105450-0101', ref_xy=(x, y - 45.72),
                 val_xy=(x, y + 50.8), desc='USB-C receptacle, 24 pins, mid mount (Molex 105450-0101)')
    jn = {'A1': 'GND', 'A12': 'GND', 'B1': 'GND', 'B12': 'GND', 'SH': 'GND',
          'A4': 'VBUS', 'A9': 'VBUS', 'B4': 'VBUS', 'B9': 'VBUS', 'A5': 'CC1', 'B5': 'CC2',
          'A6': None, 'A7': None, 'B6': None, 'B7': None, 'A8': 'SBU1', 'B8': 'SBU2',
          'A2': 'CTX1P', 'A3': 'CTX1N', 'B2': 'CTX2P', 'B3': 'CTX2N',
          'B11': 'CRX1P', 'B10': 'CRX1N', 'A11': 'CRX2P', 'A10': 'CRX2N'}
    for n, net in jn.items():
        s.connect(j2, n, net, stub=5.08)

    # VBUS: power-only USB-C (5.1k Rd: asks the adapter for 5 V) -> TPS25221 -> VBUS
    x, y = 205.74, 25.4 + 30.48
    j3 = s.place('Connector:USB_C_Receptacle_USB2.0_16P', 'J3', 'USB-C 5V in', x, y,
                 footprint='Connector_USB:USB_C_Receptacle_HRO_TYPE-C-31-M-12',
                 ref_xy=(x, y - 27.94), val_xy=(x, y + 27.94),
                 desc='USB-C power input, 16 pins (5 V for VBUS / VCONN; USB 2.0 pins not connected)')
    for n, net in {'A4': 'VIN', 'A9': 'VIN', 'B4': 'VIN', 'B9': 'VIN', 'A5': 'CC_IN1', 'B5': 'CC_IN2',
                   'A1': 'GND', 'A12': 'GND', 'B1': 'GND', 'B12': 'GND', 'SH': 'GND',
                   'A6': None, 'B6': None, 'A7': None, 'B7': None, 'A8': None, 'B8': None}.items():
        s.connect(j3, n, net, stub=5.08)
    s.two('R28', '5.1k', 236.22, 43.18, 'CC_IN1', 'GND', '5.1k 1% 0402 (Rd, power input CC1)')
    s.two('R29', '5.1k', 246.38, 43.18, 'CC_IN2', 'GND', '5.1k 1% 0402 (Rd, power input CC2)')
    x, y = 205.74, 101.6
    u4 = s.place('pmod_dp:TPS25221', 'U4', 'TPS25221DBVR', x, y, footprint='Package_TO_SOT_SMD:SOT-23-6',
                 ref_xy=(x - 7.62, y - 10.16), val_xy=(x, y + 12.7),
                 desc='current-limited load switch, active-high EN (VBUS)')
    for n, net in {'1': 'VIN', '3': 'VBUS_EN', '2': 'GND', '6': 'VBUS', '4': None, '5': 'ILIM'}.items():
        s.connect(u4, n, net, stub=5.08)
    s.two('R30', '20k', 233.68, 116.84, 'ILIM', 'GND', '20k 1% 0402 (TPS25221 current limit 2.56-2.88 A)')
    s.two('R31', '100k', 182.88, 121.92, 'VBUS_EN', 'GND', '100k 1% 0402 (VBUS_EN pull-down: no VBUS before configuration)')
    s.two('C16', '10u', 182.88, 76.2, 'VIN', 'GND', '10 uF 10 V X5R 0603 (VBUS switch input)', fp=C0603, lib_id='Device:C')
    s.two('C17', '10u', 248.92, 91.44, 'VBUS', 'GND', '10 uF 10 V X5R 0603 (VBUS)', fp=C0603, lib_id='Device:C')
    s.two('R32', '10k', 259.08, 91.44, 'VBUS', 'GND', '10k 1% 0402 (VBUS bleeder: ~0.2 s to 0.8 V after VBUS_EN low)')
    s.two('C18', '10u', 160.02, 132.08, '+3V3', 'GND', '10 uF 10 V X5R 0603 (3.3 V)', fp=C0603, lib_id='Device:C')

    # 5 V input on a 2.54 mm header instead of J3 (not fitted; like J5 pin 1 of Rev.B)
    j5 = s.place('Connector_Generic:Conn_01x02', 'J5', '5V in', 162.56, 55.88,
                 footprint='Connector_PinHeader_2.54mm:PinHeader_1x02_P2.54mm_Vertical',
                 desc='2.54 mm header for a 5 V supply instead of J3 (not fitted): 1 VIN 2 GND', in_bom=False)
    for n, net in (('1', 'VIN'), ('2', 'GND')):
        s.connect(j5, n, net, stub=5.08)
    ffc(s, 'J4', 335.28, 165.1, FFC_NETS)
    holes(s, 335.28, 213.36)
    flags(s, ['+3V3', 'GND', 'VIN'])
    notes = [
        'Pmod DisplayPort, main link board (USB-C alt mode, 4-lane DP). J1 = any Pmod: 1-4 ML0-3 P, 7-10 ML0-3 N.',
        'Main link: 49.9R pull-ups (R1-R8), 10k to VCM not fitted, 100 nF AC coupling -> HD3SS460 LnA-D = ML0-3 (Rev.B wiring, TI Table 2).',
        'HD3SS460 EN / POL / AMSEL are 3-level inputs: drive EN / POL open drain (H = released to the 10k pull-ups). AMSEL strap: R21 (H, fitted) / R22 (L).',
        'VBUS: J3 (USB-C 5 V in) or J5 (header, not fitted) -> U4 TPS25221 (EN = VBUS_EN, 100k pull-down, FFC 11) -> VBUS; FUSB302B VCONN from VBUS. FW must drive VBUS_EN high.',
        'AUX link on J4 (FFC): AUX_P / AUX_N -> HD3SS460 SBU1 / SBU2 (AC coupling and bias on Pmod_DP_AUX), INT_N, SDA / SCL, EN, POL, VBUS_EN.',
    ]
    for i, t in enumerate(notes):
        s.text(t, 25.4, 254.0 + i * 3.81)
    s.write(os.path.join(HW, 'Pmod_DP_TypeC', 'Pmod_DP_TypeC.kicad_sch'),
            'Pmod DisplayPort main link (USB-C alt mode)', REV, DATE,
            'HD3SS460 + FUSB302B + TPS25221, AUX link on the FFC to Pmod_DP_AUX')


if __name__ == '__main__':
    for d in ('Pmod_DP_Main', 'Pmod_DP_TypeC', 'Pmod_DP_AUX'):
        os.makedirs(os.path.join(HW, d), exist_ok=True)
    main_dp()
    aux()
    typec()
    print('wrote the three schematics')
