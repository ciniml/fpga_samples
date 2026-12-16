# Tang Console 60K (GW5AT-LV60PG484AC1/I0)

Pins taken from the Console schematic (`doc/Tang_Mega_60K_Console_32001C__Schematics.pdf`,
sheet names in braces) and the Mega 60K dock pin file.

| Signal | Ball | Notes |
|---|---|---|
| sys_clk 50 MHz | V22 | SOM oscillator, LVCMOS33 |
| FPGA_UART.TX | U15 | BANK6, to the BL616 USB-UART |
| FPGA_UART.RX | V14 | BANK8 |
| EX_KEY.0/1/2 | AA13 / AB13 / Y12 | BANK9 is 1.5 V on the 60K |
| USR_CLK_IN | V10 | BANK9 |
| USB3-A port 1 (1P) | SerDes **Q0 Lane3** in the Gowin IP's numbering, USB 2.0 pair M15 (D+) / M16 (D-) BANK5 | confirmed on hardware 2026-12-16 (Sipeed: P1 = Ln3, P2 = Ln2; reverse of the 138K). The schematic net names read as Lane2 |
| USB3-A port 2 (2P) | SerDes **Q0 Lane2** | |
| SerDes REFCLK1 | F10 (P) / E10 (N) | MS5351 CLK1 (P) / CLK0 (N), AC-coupled: program both to 125 MHz, CLK0 inverted |
| SerDes REFCLK0 | F6 / E6 | PCIe connector reference clock |
| MS5351 I2C | FPGA M13 (SCL) / L13 (SDA) BANK5 = DVI_DDC, 22 R to PLL_TWI which the BL616 (DBG_TWI) also drives | address 0x60 |
| Type-C (TN710 soft USB 2.0 PHY) | see eda/usb_device notes | |

Programming: `openFPGALoader --board tangconsole --write-sram <bitstream>` (idcode 0x0001481b).
The BL616 enumerates as an FT2232-compatible JTAG + UART (`/dev/ttyUSB1` is the UART).

`gw_ide.sh` launches the Gowin IDE on an X display with the Ubuntu 24.04 workarounds;
`ip_trial/` holds the IP generation trials (USB 3.0 PHY, Customized PHY, EasyCDR).

## BL616 console and the MS5351 reference clock

Send Ctrl+X, Ctrl+C, Enter on `/dev/ttyUSB1` (115200) to get the `TangConsole60K />` prompt
(`choose uart` returns the port to the FPGA UART pass-through). `pll_switch 0` is required before
`pll_clk`/`pll` reach the MS5351 (with `1` the writes are lost and the register dump reads all
zero). `pll_clk O0=<f> O1=<f>` re-targets CLK1 at a separate divider, so follow it with
`pll O1@D0:0,1` to keep CLK1 as the inverted copy of CLK0. Settings are volatile unless `-s`
is given; `reboot` restores 125 MHz. The SerDes PCLK follows the programmed frequency.

## USB 3.0 bring-up (resolved 2026-12-16)

`eda/usb3_device`, `make LANE=3`: SuperSpeed link up on port 1P through a hub with a plain A-A cable,
enumerates at 5 Gb/s, bulk IN PRBS 446 MB/s with zero byte errors over 60 s (26.8 GB). What had been
wrong, for the next person:

1. **Lane mapping**: port 1P is Q0 Lane 3, 2P is Q0 Lane 2 (Gowin IP numbering). I had read the
   schematic net names the other way round.
2. **Reference clock**: the MS5351 125 MHz is on Q0 REFCLK1. Sipeed's SLogic configuration (shared by
   kazuhina on Discord) selects REFCLK0, which gives no pclk here; the REFCLK selection in the SerDes
   CSR (0xc00008 / 0x808104 / 0x808760) is changed to REFCLK1 (`ip_ln3/serdes.csr`, Sipeed's original in
   `ip_ln3/serdes_sipeed.{csr,ipc}`).
3. **Do not hand-edit the CSR for another lane**: the earlier "Lane 3" CSR was a Lane 2 CSR patched by
   sed and kept lane-number fields (0x808638, 0x808618, 0x809620, 0x80962c) at lane 2, so Lane 3 looked
   dead (`ip_ln3/serdes_handmade.csr`). Generate the IP for the lane.
4. IDE 1.9.12.03 (kazuhina: 1.9.12.04 has a SerDes CSR generation bug).
5. The USB 2.0 pair (M15 / M16) is left Hi-Z (board 15 k pull-downs); unused pins would get Gowin's
   default weak pull-up.

Configuration: USB 3.0 PHY IP, Q0 Lane 3, QPLL0, 125 MHz on REFCLK1, 5 Gb/s, PIPE 32 bit @ 125 MHz,
standard LTSSM (receiver detection in P2 works on Lane 3). Earlier history (2026-10-18): hub ports saw
the receiver termination but LFPS never crossed in either direction; unchanged by cable, partner,
reference 100 / 125 MHz, RX thresholds, LTSSM power-state variants; lane self-test 2P TX -> 1P RX
passed, 1P TX -> 2P RX never (consistent with the Lane 2 CSR driving the lane that is really 2P).
Sipeed publishes no USB 3.0 example for the 60K; GOWIN-FPGA/USB3.0-Device-Controller (GW5AST-138,
Q1 Lane1, 100 MHz, QPLL1) is the only other public user of the PHY IP.
