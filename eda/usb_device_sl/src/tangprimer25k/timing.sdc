// SPDX-License-Identifier: BSL-1.0
// Copyright Kenta Ida 2026.
// 50 MHz -> pll_usb 60 MHz -> pll_hs960 960 / 480 MHz -> CLKDIV /8: os_pclk 120 MHz, clk60 60 MHz (synchronous pair)
create_clock -name clk_in -period 20 -waveform {0 10} [get_ports {clk_in}]
create_clock -name usb_60m -period 16.6667 -waveform {0 8.3333} [get_nets {usb_60m}]
create_clock -name os_f960 -period 1.0417 -waveform {0 0.5208} [get_nets {os_f960}]
create_clock -name os_f480 -period 2.0833 -waveform {0 1.0417} [get_nets {os_f480}]
create_clock -name os_pclk -period 8.3333 -waveform {0 4.1667} [get_nets {u_usb_phy/pclk}]
create_clock -name clk60   -period 16.6667 -waveform {0 8.3333} [get_nets {clk60}]
set_clock_groups -asynchronous -group [get_clocks {clk_in}] -group [get_clocks {usb_60m os_f960 os_f480 os_pclk clk60}]
set_false_path -from [get_clocks {os_pclk}] -to [get_clocks {os_f960 os_f480}]
