# Sipeed SLogic32U3 (GW5AT-LV60UG225C2/I1)

No public schematic. The pins below were found with the JTAG probe tools in `../../slogic16u3_probe` and
`../../slogic32u3_ddr3` (2026-12-24) and are used by the working designs in `../../usb3_device` (`TARGET=slogic32u3`:
USB 3.0, the 32-channel logic analyzer `LA=1` and its DDR3 FIFO `LA_DDR=1`). The references are
`../../slogic16u3_probe/src/slogic32u3/pins.csv` (LA channels and banks, read by `usb3_device/project.tcl`) and
`../../slogic32u3_ddr3/src/slogic32u3/pins_x4.cst` (DDR3).

## Pin assignment

| Signal | Ball | Notes |
|---|---|---|
| LA CH0..CH7 (port 0) | E8 E6 E9 E7 F8 E10 D13 A13 | `IO_TYPE=SSTL33_I` against the bank VREF; found with a Pico PWM per channel + SAMPLE |
| LA CH8..CH15 (port 1) | F10 A14 H10 B14 G12 C14 J11 G14 | same (G14 is MSPI D02: needs `use_mspi_as_gpio`) |
| LA CH16..CH23 (port 2) | H15 J15 H12 J14 J13 L15 K12 L14 | same |
| LA CH24..CH31 (port 3) | K13 K11 L13 M15 L12 N15 M13 N14 | same |
| Bank VREF inputs | bank 1 E5, bank 2 B13, bank 4 G13, bank 5 H11 | `USE_VREF_DRIVER vref_bN <ball>;`, one per LA bank |
| Threshold PWM | F15 (MODE1/GCLKT_4) | inverted and filtered on the board into the four VREFs: VREF ≈ 3.3 V × (1 − duty) |
| USB-C SS RX | B11 / A11 = Q0 LN3 RXP / RXM | polarity inverted on the board (the PHY's RxPolarity corrects it) |
| USB-C SS TX | D12 / C12 = Q0 LN3 TXP / TXM | |
| SerDes reference | D10 / C10 = Q0 REFCLK1 | 200 MHz oscillator (QPLL0 x25/1); CSR 0x808760 must be 0x00015010 (`../../usb3_device`) |
| JTAG TCK / TMS / TDI / TDO | C15 / E15 / B15 / D15 | bank 12; the TCK pad reads as a constant in the fabric (use GW_JTAG's tck_o) |
| RECONFIG_N | K15 | **never drive it** (reconfigures the FPGA from flash) |
| P9 (GCLKT_15) | P9 | a 60.000 MHz clock under some builds (probably from the MCU); not used |

DDR3 (Samsung K4B2G1646F-BYMA, 2 Gb x16, 256 MiB; banks 8 / 9, SSTL15, CK / DQS differential SSTL15D):

| Signal | Ball |
|---|---|
| CK / CK# | N8 / M8 |
| CS# / RAS# / CAS# / WE# | P2 / N7 / R2 / P1 |
| ODT / CKE / RESET# | N1 / R10 / K8 |
| BA0 / BA1 / BA2 | N2 / P11 / L6 |
| A0..A6 | L7 M11 N11 N10 L10 M10 N12 |
| A7 / A8 / A10 / A12 | R13 / R14 / P13 / K10 |
| A9 / A11 / A13 | L8 / R12 / N9 as assigned in `pins_x4.cst` (the order among the three is not confirmed) |
| DQS0 / DQS0# , DM0 | R3 / P3, M3 |
| DQ0..DQ7 | L1 L2 L3 M1 N4 M4 P5 N5 |
| DQS1 / DQS1# , DM1 | R8 / R9, R5 |
| DQ8..DQ15 | M5 L5 R4 R6 R7 N6 M6 P7 |
| (tied by the factory firmware) | L9, R11 high and M9 low; held otherwise they change nothing, `ddr_tie` keeps them |

- No user LED, UART or USB 2.0 pins are known on the FPGA (USB 2 `359f:30f2 "SLogic DFU"` comes from a separate MCU).
  The status logic of the designs runs on the internal oscillator (~52.8 MHz); the DDR3 clock comes from it too
  (CK 405 MHz through a PLL).

## Other facts

- IDCODE 0x0001481B (the same as the Tang Console 60K). Factory bitstream: STATUS 0x7002E020 (`encrypted_format`).
  A plain bitstream loads into SRAM (STATUS 0x70026020); unplugging USB brings the factory firmware back.
- Inputs: the probe's 100 kΩ (in the cable) and the board's 100 kΩ pull-down halve the signal, so a 3.3 V signal is
  about 1.65 V at the ball. The factory firmware compares it against VREF ≈ 3.3 V × (1 − d), d = F15 high time
  (Vth ≈ 6.6 V × (1 − d) at the probe tip). The probe build reproduces this with
  `LA_VREF_BANKS="1=E5 2=B13 4=G13 5=H11" VTH_PWM="F15 98" MSPI_GPIO=1` (98/128 ≈ the 1.7 V factory default).
- The 24 balls of banks 8/9 that read 0 with both pulls (class `ddr`) are the DDR3 address / command lines
  terminated to VTT (table above).
- USB 2 `359f:30f2 "SLogic DFU"` is not the FPGA: it showed up while the FPGA ran the probe design, so the
  firmware update path is a separate MCU (12 MHz crystal and a QFN marked 132C on the back).
- JTAG connector: 8-pin 1.0 mm, silk VIN TMS TDO TCK TDI NC NC GND (the SLogic16U3 order). Leave VIN open.
- Package pin list: `~/gowin/<ver>/IDE/data/device/GW5AT-60B/UBGA225.json`. The part takes 102 regular
  I/Os including the 4 JTAG pads when GW_JTAG is used (+ MSPI pins with `use_mspi_as_gpio`).
- `../../slogic16u3_probe/src/slogic32u3/classify.json` / `bsrmap.json`: pull classification and SAMPLE cell map.
