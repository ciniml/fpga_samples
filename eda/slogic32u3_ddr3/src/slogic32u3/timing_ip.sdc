// SPDX-License-Identifier: BSL-1.0
// Copyright Kenta Ida 2026.
create_clock -name tck -period 100 -waveform {0 50} [get_ports {tck_pad_i}]
create_clock -name osc -period 19.0 -waveform {0 9.5} [get_nets {osc}]
create_clock -name mem400 -period 2.47 [get_nets {memory_clk}]
create_clock -name refclk -period 18.9 [get_nets {refclk}]
create_clock -name clk_x1 -period 9.88 [get_nets {clk}]
set_clock_groups -asynchronous -group [get_clocks {tck}] -group [get_clocks {osc}] -group [get_clocks {clk_x1}] -group [get_clocks {mem400}] -group [get_clocks {refclk}]
