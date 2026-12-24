# SLogic32U3 DDR3 pin probe

A JTAG-loaded command sequencer on the DDR3 address / command balls of the Sipeed SLogic32U3
(GW5AT-LV60UG225C2/I1, Samsung K4B2G1646F x16) and an 8x oversampling capture of DQ / DQS, used to find
the DDR3 pin assignment that the factory SAMPLE statistics could not pin down. All outputs go through
OSER8; DQ / DQS / DM are driven only during a BL8 write burst.

    make GW_SH=~/gowin/1.9.12/IDE/bin/gw_sh
    python3 ../slogic16u3_probe/host/slogic_probe.py --target slogic32u3 --freq 2e5 --any-device load build/slogic32u3/impl/pnr/slogic32u3_ddr3.fs
    python3 host/ddr3_probe.py read --mr0 L10 --show        # init (MR0 CL5), ACT, READ, capture
    python3 host/ddr3_probe.py scan-mr0                      # each address ball alone in MR0
    python3 host/ddr3_probe.py wr --wdly 2 --seed 3          # write a random BL8 burst, read it back
    python3 host/ddr3_probe.py wr --wdly 2 --seed 3 --readonly   # read only: is it still there?
    python3 host/ddr3_probe.py wr --wdly 2 --seed 4 --dm 0f,f0   # DM0 masks beats 0..3, DM1 beats 4..7

CK is ~101 MHz from the internal oscillator through a PLL (P9 does not toggle without the factory
bitstream). DLL-on below its range, but reads answer (CL 5 => DQS at ~8 capture cycles).

## Result (2026-12-24)

| signal | ball | how |
|---|---|---|
| CK / CK# | N8 / M8 | factory SAMPLE |
| CS# RAS# CAS# WE# | P2 N7 R2 P1 | factory SAMPLE (command decode) |
| ODT | N1 | high on writes (factory SAMPLE) |
| RESET# | K8 | low = no answer; a 20 us low pulse after init loses the mode registers |
| CKE | R10 | low = no answer; a 20 us low pulse keeps them (power-down) |
| BA0 BA1 BA2 | N2 P11 L6 | MPR only with N2+P11 (MR3); MR1 AL change with N2; L6 with N2+P11 blocks MPR (MR7) |
| A0 A1 | L7 M11 | MR0 alone: BC4; L7 = OTF (BL8 when K10 is high in READ) |
| A2 A4 A5 A6 | N11 L10 M10 N12 | MR0 alone: CL 12 / 5 / 6 / 8 (read delay +8 / +1 / +2 / +4 against 0000) |
| A3 | N10 | MR1: AL = CL-1 (+4) |
| A10 | P13 | READ with it: a second READ without ACT is not answered (auto precharge) |
| A12 | K10 | MR1: Qoff (no output); READ with OTF: BL8 |
| A7 A8 A9 A11 A13 | N9 L8 R13 R12 R14 (order unknown) | no read-visible effect |
| (no effect) | L9 R11 high, M9 low | the factory drives them so; held low they change nothing |
| DQS0 / DQ / DM | R3 P3 / L1 L2 L3 M1 N4 M4 P5 N5 / M3 | MPR toggles all DQ but DM |
| DQS1 / DQ / DM | R8 R9 / M5 L5 R4 R6 R7 N6 M6 P7 / R5 | |

The order inside A7..A13 only matters for MR0 WR / DLL reset, MR1 Rtt_Nom A9 / write leveling, and
MR2 Rtt_WR; a controller can leave those bits 0. Which byte lane is DQ0..7 is not known (MPR shows the
same pattern on both).

Write / read (2026-12-24, CK 101 MHz, CL 5 / CWL 5, Rtt off): write delay 2 (sclk cycles from the WRITE
entry to the preamble, the sequencer's pipeline included) is the only one in 0..15 that reads back; with
it six random BL8 bursts all read back 16/16 DQ, the data is still there after a reset + init (read
only), and DM0 = M3 / DM1 = R5 mask exactly their lane's beats (the masked beats keep the old data).
