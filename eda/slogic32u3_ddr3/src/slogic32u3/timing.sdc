// SPDX-License-Identifier: BSL-1.0
// Copyright Kenta Ida 2026.
create_clock -name tck -period 100 -waveform {0 50} [get_ports {tck_pad_i}]
create_clock -name osc -period 19.0 -waveform {0 9.5} [get_nets {osc}]
create_clock -name fclk -period 2.45 [get_nets {fclk}]
create_clock -name sclk -period 9.8 [get_nets {sclk}]
set_clock_groups -asynchronous -group [get_clocks {tck}] -group [get_clocks {osc}] -group [get_clocks {fclk sclk}]
