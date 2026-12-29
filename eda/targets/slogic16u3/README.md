# Sipeed SLogic16U3 (GW5AT-LV15MG132C1/I0)

No public schematic (dl.sipeed.com only has firmware). The pins below were found with the JTAG probe tools in
`../../slogic16u3_probe` (pull classification, SAMPLE, PWM per channel) and confirmed by the working designs in
`../../slogic16u3_la` (logic analyzer), `../../slogic16u3_usb2` and `../../slogic16u3_usb3`; the constraint files
there (`src/slogic16u3/pins.cst`) are the reference.

## Pin assignment

| Signal | Ball | Notes |
|---|---|---|
| LA CH0..CH7 | J14 J13 N14 P14 N13 P13 N12 P12 | bank 1, `IO_TYPE=SSTL33_I VREF=vref_ext` (not LVCMOS33: the input is divided by ~2 on the board) |
| LA CH8..CH15 | N11 P11 N10 P10 N9 P9 N8 P8 | same |
| LA CK0 / CK1 (rear header) | H13 / G13 | GCLKT_1 / GCLKC_1, not divided (threshold ≈ 3.3 V × duty); `PULL_MODE=DOWN`, keep below 3.3 V |
| External VREF of bank 1 | M8 | `USE_VREF_DRIVER vref_ext M8;` — J12's PWM through an RC |
| Threshold PWM | J12 | LVCMOS33 out; CH threshold ≈ 6.7 V × duty (1/1024 steps in `slogic16u3_la`, default 252 ≈ 1.65 V) |
| USB-C SS RX | A2 / A1 = Q0 LN0 RXP / RXM | from the VL162 Type-C switch (flips the orientation itself) |
| USB-C SS TX | B3 / C3 = Q0 LN0 TXP / TXM | |
| SerDes reference | A8 / A7 = Q0 REFCLK0 | 125 MHz oscillator |
| 125 MHz oscillator OE | D14 | drive high (pulled down: no reference) |
| USB 2.0 D+ | K3 (dx), P2 (term), H3 (comparator, H2 = its VREF) | Gowin USB 2.0 SoftPHY "Single LVDS" wiring |
| USB 2.0 D- | K2 (dx), P1 (term), M2 (comparator, M1 = its VREF) | dx = K3/K2, term = P2/P1 (confirmed at HS) |
| USB 2.0 1.5 kΩ pull-up | C14 | high = on |
| ACT LED (red) | G14 | high = on |
| DONE LED (green) | L3 (DONE) | |
| UART TX / RX (JTAG connector) | F14 / E14 | unused by the factory app; `slogic16u3_usb3` TRACE=1 uses them as an LVCMOS33D pair |
| JTAG TCK / TMS / TDI / TDO | G2 / G3 / J3 / J2 | bank 4 dual-purpose (no JTAGSEL_N) |
| SPI flash CCLK / MCS_N / MOSI / MISO / D02 / D03 | L14 / L13 / M13 / K14 / K13 / M14 | |
| RECONFIG_N | M3 | cannot be a GPIO on the GW5AT-15 |

- **Never drive D13 low**: it reconfigures the FPGA from flash, the same as the MODE button (D13 reads high).
- The CH balls declared as plain LVCMOS33 (as in litex-boards `platforms/sipeed_slogic16u3.py`) never see a 3.3 V
  signal: the board divides the input to ~1.64 V, below VIH and below the internal VREF. Bank 1 takes only one
  external VREF, so all 16 channels share one threshold.
- The comparator pairs H3/H2 and M2/M1 must be declared as ports (LVDS25 inputs) even when unused: left as unused
  pins, the default weak pull-up lifts D-.
- MODE button: reloads from flash (about 1 s); USERCODE alternates 0xEA60 / 0xE9DC.

## Other facts

- On-board JTAG + UART connector: JST SH1.0 8-pin, pin 1..8 = 5V0, TMS, TDO, TCK, TDI, RX, TX, GND (the Tang Primer
  20K / Mega 138K core board order).
- IDCODE 0x0001681B. Factory flow (sipeed/slogic16u3-tools): app image at flash 0x0, DFU (golden) image at 0x800000,
  eFuse AES key written and locked; a plain bitstream still loads into SRAM over JTAG.
- The part takes at most 42 user ports including the 4 JTAG pads when GW_JTAG is used.
- The quad takes its static settings as a .csr through `.gprj.user` (see `../../slogic16u3_usb3`).
- Package pin list: `~/gowin/<ver>/IDE/data/device/GW5AT-15A/MBGA132.json`.
