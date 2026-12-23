# Sipeed SLogic32U3 (GW5AT-LV60UG225C2/I1)

No public schematic. Found with the JTAG probe tools in `../../slogic16u3_probe` (2026-12-24):

| Signal | Ball | How |
|---|---|---|
| LA CH0..CH7 (port 0) | E8 E6 E9 E7 F8 E10 D13 A13 | Pico PWM per channel + SAMPLE under the factory firmware |
| LA CH8..CH15 (port 1) | F10 A14 H10 B14 G12 C14 J11 G14 | same (G14 is MSPI D02: confirmed with an MSPI_GPIO=1 build) |
| LA CH16..CH23 (port 2) | H15 J15 H12 J14 J13 L15 K12 L14 | same |
| LA CH24..CH31 (port 3) | K13 K11 L13 M15 L12 N15 M13 N14 | same |
| Bank VREF inputs | bank 1 E5, bank 2 B13, bank 4 G13, bank 5 H11 | the one spare 'high' ball per LA bank; SSTL33_I against them works |
| Threshold PWM | F15 (MODE1/GCLKT_4) | its high time falls as the sigrok voltage_threshold rises |
| JTAG TCK/TMS/TDI/TDO | C15 / E15 / B15 / D15 | package (bank 12) |
| Probably a clock | P9/N9 (GCLKT_15 pair) | toggles in every build; 200 MHz oscillator on the board |

- IDCODE 0x0001481B (the same as the Tang Console 60K). Factory bitstream: STATUS 0x7002E020 (`encrypted_format`).
  A plain bitstream loads into SRAM (STATUS 0x70026020); unplugging USB brings the factory firmware back.
- Inputs: the probe's 100 kΩ (in the cable) and the board's 100 kΩ pull-down halve the signal, so a 3.3 V signal is
  about 1.65 V at the ball. The factory firmware compares it against VREF ≈ 3.3 V × (1 − d), d = F15 high time
  (Vth ≈ 6.6 V × (1 − d) at the probe tip). The probe build reproduces this with
  `LA_VREF_BANKS="1=E5 2=B13 4=G13 5=H11" VTH_PWM="F15 98" MSPI_GPIO=1` (98/128 ≈ the 1.7 V factory default).
- The 24 balls of banks 8/9 that read 0 with both pulls (class `ddr`) are probably the DDR3 address/command
  lines terminated to VTT. DDR3: Samsung K4B2G1646F-BYMA (2 Gb ×16).
- USB 2 `359f:30f2 "SLogic DFU"` is not the FPGA: it showed up while the FPGA ran the probe design, so the
  firmware update path is a separate MCU (12 MHz crystal and a QFN marked 132C on the back).
- JTAG connector: 8-pin 1.0 mm, silk VIN TMS TDO TCK TDI NC NC GND (the SLogic16U3 order). Leave VIN open.
- Package pin list: `~/gowin/<ver>/IDE/data/device/GW5AT-60B/UBGA225.json`. The part takes 102 regular
  I/Os including the 4 JTAG pads when GW_JTAG is used (+ MSPI pins with `use_mspi_as_gpio`).
- `../../slogic16u3_probe/src/slogic32u3/classify.json` / `bsrmap.json`: pull classification and SAMPLE cell map.
