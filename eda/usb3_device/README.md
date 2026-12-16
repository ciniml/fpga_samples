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
