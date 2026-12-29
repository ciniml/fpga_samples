# usb3_device — USB 3.2 Gen1 device on the Tang Console 60K

The `rtl/usb3` SuperSpeed device (Veryl) on the Gowin USB 3.0 PHY IP, target `tangconsole60k`
(GW5AT-60B). Status and the full bring-up notes: `eda/targets/tangconsole60k/README.md`.

```
GW_SH=~/gowin/1.9.12.03/IDE/bin/gw_sh DISPLAY= QT_QPA_PLATFORM=offscreen make LANE=3   # USB-A port 1P (Q0 Lane 3)
openFPGALoader --board tangconsole --busdev-num <bus:dev> build/tangconsole60k_ln3/impl/pnr/usb3_device.fs
python3 ../slogic16u3_usb3/host/usb3_status.py --cable ftdi --serial <BL616 serial> --osc-hz 50e6   # LTSSM / counters over JTAG
../slogic16u3_usb3/host/usb3_prbs_async -s 10 -q 4                                                  # EP1 IN PRBS throughput
```

- Port 1P is SerDes Q0 **Lane 3** (`LANE=3`, IP set `src/tangconsole60k/ip_ln3`), port 2P is Lane 2 (default, `ip`).
  Confirmed on hardware 2026-12-16 (Sipeed: P1 = Ln3, P2 = Ln2, the reverse of the 138K).
- Reference: MS5351 125 MHz on Q0 REFCLK1, QPLL0. `ip_ln3/serdes.csr` is Sipeed's known-good Lane 3 CSR with the
  REFCLK selection changed from REFCLK0 to REFCLK1 (their original: `ip_ln3/serdes_sipeed.{csr,ipc}`).
- Result: enumerates at 5 Gb/s through a hub, bulk IN PRBS 446 MB/s, 0 byte errors over 60 s (26.8 GB).
- IDE 1.9.12.03 (1.9.12.04 has a SerDes CSR generation bug per Sipeed).
- Makefile variables (`REF`, `LANE`, `FORCE_*`, `LTSSM_*`, `CSR_FILE`, `TAG`, ...) are the diagnostic variants used
  during the bring-up; see the comments in `Makefile` and `project.tcl`.

## SLogic32U3 (`TARGET=slogic32u3`)

The same design on the Sipeed SLogic32U3 (GW5AT-LV60UG225C2/I1), loaded into SRAM over its JTAG header
(an RPi Pico with rust-dap as the CMSIS-DAP probe; `eda/slogic16u3_probe/host/slogic_probe.py --target slogic32u3
--freq 2e5 --any-device load <fs>`). Status over JTAG with `usb3_status.py --cable dap --any-device --osc-hz 52.79e6`.

```
make TARGET=slogic32u3 OWNPHY=1 LANE=3          # USB 3.0 device: 1209:0001, PRBS IN 374 MB/s, 0 errors (2026-12-24)
make TARGET=slogic32u3 OWNPHY=1 LANE=3 LA=1     # the 32-channel logic analyzer (below)
```

- USB 3.0 SuperSpeed on Q0 Lane 3 (RX polarity inverted on the board, corrected by the PHY), reference = the
  board's 200 MHz oscillator on Q0 REFCLK1 (QPLL0 x25/1, `REF_MHZ` default 200), our PHY (`OWNPHY=1`).
- **CSR 0x808760 must be 0x00015010** (project.tcl applies it to every slogic32u3 CSR; `S32_REFSEL=0` turns it off).
  With Sipeed's Tang Console value 0x00015410 the quad's reference (CMU0 ck_ref) counts 193.6..196.9 MHz instead
  of 200, the QPLL runs 1.5..2.5 % slow and wanders, and the host never takes our TS1/TS2. Found with live register
  writes over JTAG (`../slogic16u3_usb3/host/usb3_drp.py --cable dap`, JTAG_FREQ=2e5 ANY_DEVICE=1).
- The internal oscillator (~52.8 MHz) is the status clock; the TCK pad reads as a constant in the fabric on this
  board, so the status block samples GW_JTAG's tck_o (`JTAG_TCK_O`, default here).
- `LA=1`: `src/slogic32u3/la_s32.v` + `rtl/la` LaCore with NG = 4 (groups A..D = CH0..31, 8 channels each),
  IDES8 at 800 MS/s from a 400 MHz PLL on pclk, CH0..31 as SSTL33_I against the bank VREFs (E5 / B13 / G13 / H11),
  threshold PWM on F15 (inverted on the board: driven inverted, register 0x10 = threshold ~6.6 V x duty). The
  clock input of each group is its own CH7 (CH7 / 15 / 23 / 31). Host: `../slogic16u3_la/host/la_stream.c`
  (`-a`..`-d`, `-T`). 2026-12-24: pclk 124.2 MHz (-0.05 ns on one USB setup path), sclk 112.8 MHz, logic 31 %;
  `la_stream -T` 24 of 24 PASS (100 MS/s x 32 ch, 200 x 16, 400 x 8, 800 x 4: 400.6 MB/s), the Pico's 125 kHz PWM on
  CH24..31 reads period 6400 samples at 800 MS/s and duty (k + 1) / 9 on CH24 + k.
- `LA=1 LA_DDR=1`: the board's DDR3 (256 MiB, Samsung K4B2G1646F x16) behind the group FIFOs, so a capture rate above
  the USB rate keeps going until the memory fills (`make TARGET=slogic32u3 OWNPHY=1 LANE=3 LA=1 LA_DDR=1`). The
  controller is our own (`rtl/ddr3x4`, `../slogic32u3_ddr3/src/slogic32u3/ddr3x4_sys.v`, CK 405 MHz from the internal
  oscillator); `rtl/la` LaDdrBuf keeps one ring per group (the 256 MiB split 1 / 2 / 4 ways by the enabled groups).
  The memory is off after loading; calibrate it and turn it on over USB, then capture as usual:
  ```
  python3 ../slogic32u3_ddr3/host/ddr3x4.py --usb cal                    # read eye, latency, write offsets -> host/ddr3x4_cal.json
  python3 ../slogic32u3_ddr3/host/ddr3x4.py --usb mem on                 # apply the calibration, LaCore register 0x30 = 1
  ../slogic16u3_la/host/la_stream ...                                    # as without the memory (mem off: the BSRAM FIFOs only)
  ```
  2026-12-25: `la_stream -T` 24 of 24 PASS with and without the memory; 800 MB/s in total (8 ch x 800 MS/s,
  16 ch x 400 MS/s, 32 ch x 200 MS/s) for 0.6 s (until the 256 MiB are full) with no data errors. Above about 1 GB/s in
  total the DDR3 bandwidth runs out and the capture overflows. The DDR3 alone: 256 MiB with 0 errors, 1.56 GB/s
  (`../slogic32u3_ddr3/README.md`).
- Diagnostics used in the bring-up (`FMEAS`, `CLK_HUNT`, `SSC_MON`, `REFMON`, `P9_*`, `GPIO_REF`, `DRV_PINS`,
  `DDR_HIGH`, `FFE`, `REF_MHZ` pPfN entries): see `Makefile` / `project.tcl`.
