// GEN2=1 variant: Gowin USB 3.1 PHY IP (ip_g2, Q0 Lane 3 = Console USB-A port 1P). pclk is constrained at 156.25 MHz (10 Gb/s, 64-bit PIPE); at Rate = 0 it may run at 125 MHz.
// Tang Console 60K USB 3.0: PHY pclk 125 MHz, ref_clk 125 MHz (PLLA from sys_clk), sys_clk 50 MHz (UART / JTAG status).
// The USB 3.0 PHY IP also runs logic on the lane's recovered receive clock and on the register-port clock
// of its upar arbiter; both cross to pclk inside the IP.
create_clock -name sys_clk -period 20 -waveform {0 10} [get_ports {sys_clk}]
create_clock -name pclk -period 6.4 -waveform {0 3.2} [get_nets {pclk}]
create_clock -name rx_clk -period 6.4 -waveform {0 3.2} [get_nets {u_serdes/q0_lane3_fabric_rx_clk}]
create_clock -name drp_clk -period 10 -waveform {0 5} [get_nets {dbg_drp_clk_Z}]
create_clock -name tck -period 100 -waveform {0 50} [get_ports {tck_pad_i}]
set_clock_groups -asynchronous -group [get_clocks {pclk}] -group [get_clocks {rx_clk}] -group [get_clocks {drp_clk}] -group [get_clocks {sys_clk}] -group [get_clocks {tck}]
// (ref_clk 125 MHz -> pclk 156.25 MHz crosses only through synchronisers (the PHY reset); the PLL clock is not visible to the SDC here)
// phy_rst_cnt (ref_clk 125 MHz) releases the PHY reset and feeds the pclk reset synchroniser (prn_s): asynchronous by design
set_false_path -from [get_pins {phy_rst_cnt_16_s1/Q}]
