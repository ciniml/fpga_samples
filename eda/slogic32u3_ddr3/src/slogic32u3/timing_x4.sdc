// SPDX-License-Identifier: BSL-1.0
// Copyright Kenta Ida 2026.
create_clock -name tck -period 100 -waveform {0 50} [get_ports {tck_pad_i}]
create_clock -name osc -period 19.0 -waveform {0 9.5} [get_nets {osc}]
create_clock -name fclk -period 2.471 -waveform {0 1.235} [get_nets {u_ddr/fclk}]
create_clock -name fclk90 -period 2.471 -waveform {0.618 1.853} [get_nets {u_ddr/fclk90}]
create_clock -name fclk_ck -period 2.471 [get_nets {u_ddr/fclk_ck}]
create_clock -name pclk -period 9.884 -waveform {0 4.942} [get_nets {u_ddr/pclk}]
set_clock_groups -asynchronous -group [get_clocks {tck}] -group [get_clocks {osc}] -group [get_clocks {fclk fclk90 fclk_ck pclk}]
set_false_path -from [get_regs {u_ddr/dly_*}]
set_false_path -from [get_regs {u_ddr/out_step* u_ddr/ck_step*}]
# the operation word: held by the sender, taken a clock after its toggle
set_false_path -from [get_regs {op_w*}] -to [get_regs {u_ddr/op_wp*}]
