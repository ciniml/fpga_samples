// SPDX-License-Identifier: BSL-1.0
// Copyright Kenta Ida 2026.
// Distributed under the Boost Software License, Version 1.0.
//    (See accompanying file LICENSE_1_0.txt or copy at
//          https://www.boost.org/LICENSE_1_0.txt)
//
// usb_device_sl: rtl/usb UsbDevice (EP1 loopback) + usb_phy_gowin_sl (CMP1 = 1) on the Tang Primer
// 25K with the one-Pmod Pmod USB HS Single (eda/pmod_usb_hs) - the stand-alone bring-up of
// SINGLE_PMOD.md section 8, nothing else in the FPGA.
//   50 MHz -> pll_usb 60 MHz -> pll_hs960 960 / 480 MHz -> PHY CLKDIVs (os_pclk 120, clk60 60)
//   LEDs (active low): B2 = configured, C2 = high speed, E1 = heartbeat (clk60 / 2^25)
`timescale 1ns/1ps
`include "defines_gen.v"
module top (
    input  wire clk_in,
    output wire led_configured,
    output wire led_high_speed,
    output wire led_heartbeat,
    inout  wire usb_dp, inout wire usb_dn,       // dx pair (LVCMOS33D bidirectional)
    input  wire usb_cmp_dp, input wire usb_cmp_dp_n,  // D+ comparator pair (LVDS25 input)
    inout  wire usb_term_dp, inout wire usb_term_dn,
    output wire usb_pullup,
    input  wire vbus_det
`ifdef WITH_CDR
    , input wire i_serial_p, input wire i_serial_n
`endif
);
    wire usb_pll_lock, usb_60m, os_lock;
    wire os_f960 /* synthesis syn_keep=1 */, os_f480 /* synthesis syn_keep=1 */;
    pll_usb u_pll_usb(.lock(usb_pll_lock), .clkout0(), .clkout1(usb_60m), .clkout2(), .clkout3(),
                      .clkin(clk_in), .psdir(1'b0), .pspulse(1'b0));
    pll_hs960 u_pll_os(.lock(os_lock), .clkout0(os_f960), .clkout1(os_f480), .clkin(usb_60m));

    reg [7:0] por = 8'd0;
    always @(posedge clk_in) if (!por[7]) por <= por + 1'b1;
    wire rstn_ref = por[7];

    wire clk60 /* synthesis syn_keep=1 */;
    wire os_pclk /* synthesis syn_keep=1 */;
    wire rst60_phy;
    reg  [3:0] rst_sr = 4'hf;
    always @(posedge clk60) rst_sr <= {rst_sr[2:0], ~usb_pll_lock | ~os_lock | rst60_phy};
    wire rst = rst_sr[3];

`ifdef USB_FS_ONLY
    localparam HS_CAPABLE = 1'b0;
`else
    localparam HS_CAPABLE = 1'b1;
`endif
    wire [7:0] utmi_data_out, utmi_data_in;
    wire       utmi_txvalid, utmi_txready, utmi_rxactive, utmi_rxvalid, utmi_rxerror, utmi_termselect;
    wire [1:0] utmi_linestate, utmi_opmode, utmi_xcvrselect;
    wire       hs, configured;
    UsbDevice #(.HS_CAPABLE(HS_CAPABLE), .CLK_PER_US(60)) u_dev (
        .i_clk(clk60), .i_rst(rst),
        .o_utmi_data_out(utmi_data_out), .o_utmi_txvalid(utmi_txvalid), .i_utmi_txready(utmi_txready),
        .i_utmi_data_in(utmi_data_in), .i_utmi_rxactive(utmi_rxactive), .i_utmi_rxvalid(utmi_rxvalid),
        .i_utmi_rxerror(utmi_rxerror), .i_utmi_linestate(utmi_linestate),
        .o_utmi_opmode(utmi_opmode), .o_utmi_xcvrselect(utmi_xcvrselect), .o_utmi_termselect(utmi_termselect),
        .o_high_speed(hs), .o_configured(configured), .o_suspended(), .o_reset(),
        .o_address(), .o_frame(), .o_sof(),
        .o_vendor_reg(), .i_vendor_status({8'h53, 8'h4c, 14'd0, hs, configured}),   // 'SL'
        .o_rx_valid(), .o_rx_data(), .i_rx_ready(1'b0),
        .i_tx_valid(1'b0), .i_tx_data(8'd0), .o_tx_ready());
    wire phy_pullup;
    usb_phy_gowin_sl #(.CMP1(1)) u_usb_phy(
        .clk_ref_i(clk_in), .rstn_ref_i(rstn_ref), .pll_lock_i(os_lock & usb_pll_lock),
        .fclk_i(os_f960), .fclk480_i(os_f480), .pclk_o(os_pclk), .clk60_o(clk60), .rst60_o(rst60_phy), .rst_i(rst),
        .i_scan_freeze(1'b0), .i_scan_ofs(1'b0), .i_scan_class(2'd0), .i_hist_run(1'b0), .o_hist(),
        .o_samples(), .o_cmp_dbg(), .o_tx_oe(), .o_mon_line(),
        .utmi_data_out_i(utmi_data_out), .utmi_txvalid_i(utmi_txvalid), .utmi_txready_o(utmi_txready),
        .utmi_data_in_o(utmi_data_in), .utmi_rxactive_o(utmi_rxactive), .utmi_rxvalid_o(utmi_rxvalid),
        .utmi_rxerror_o(utmi_rxerror), .utmi_linestate_o(utmi_linestate),
        .utmi_opmode_i(utmi_opmode), .utmi_xcvrselect_i(utmi_xcvrselect), .utmi_termselect_i(utmi_termselect),
        .usb_dxp_io(usb_dp), .usb_dxn_io(usb_dn),
        .usb_rxdp_p_i(usb_cmp_dp), .usb_rxdp_n_i(usb_cmp_dp_n),
        .usb_rxdn_p_i(1'b0), .usb_rxdn_n_i(1'b1),
        .usb_pullup_en_o(phy_pullup), .usb_term_dp_o(usb_term_dp), .usb_term_dn_o(usb_term_dn),
        .usb_term_dp_i(usb_term_dp), .usb_term_dn_i(usb_term_dn));
    assign usb_pullup = phy_pullup & ~rst;

    reg [25:0] hb = 26'd0;
    always @(posedge clk60) hb <= hb + 1'b1;
    assign led_configured = ~configured;
    assign led_high_speed = ~hs;
`ifdef WITH_CDR
    // coexistence test (CDR_DIR=...): an EasyCDR receiver (742.5 Mbps IP + 4-phase PLL) on pmod0, as in
    // riscv-veryl's trace viewer; E1 = link aligned instead of the heartbeat
    wire pll_rx_lock, rxclk_0 /* synthesis syn_keep=1 */, rxclk_90, rxclk_180, rxclk_270, pclk_rx, rx_align;
`ifdef CDR_PLLRST
    reg [1:0] cfg_p = 2'b00;
    always @(posedge clk_in) cfg_p <= {cfg_p[0], configured};
    pll_rx_371m_4ph u_pll_rx(.reset(~cfg_p[1]), .lock(pll_rx_lock),
`else
    pll_rx_371m_4ph u_pll_rx(.lock(pll_rx_lock),
`endif
        .clkout0(rxclk_0), .clkout1(rxclk_90),
        .clkout2(rxclk_180), .clkout3(rxclk_270), .clkin(clk_in));
`ifdef CDR_PLL_ONLY
    // (bisection: the 4-phase PLL alone, each phase toggling a register)
    reg [3:0] ph_t /* synthesis syn_keep=1 */;
    always @(posedge rxclk_0)   ph_t[0] <= ~ph_t[0];
    always @(posedge rxclk_90)  ph_t[1] <= ~ph_t[1];
    always @(posedge rxclk_180) ph_t[2] <= ~ph_t[2];
    always @(posedge rxclk_270) ph_t[3] <= ~ph_t[3];
    assign rx_align = pll_rx_lock & ^ph_t;
`else
`ifdef CDR_HOLD
    // (bisection: the IP held in reset until the device is configured, then released)
    reg [1:0] cfg_s = 2'b00;
    always @(posedge clk_in) cfg_s <= {cfg_s[0], configured};
    wire cdr_rstn = rstn_ref & cfg_s[1];
`else
    wire cdr_rstn = rstn_ref;
`endif
    EasyCDR_Top u_cdr(
        .rxp_i(i_serial_p), .rxn_i(i_serial_n), .rstn_i(cdr_rstn),
        .pll_clkin_i(clk_in), .pll_clkout0_i(rxclk_0), .pll_clkout1_i(rxclk_90),
        .pll_clkout2_i(rxclk_180), .pll_clkout3_i(rxclk_270), .pll_lock_i(pll_rx_lock),
        .share_clk0_o(), .share_clk1_o(), .share_clk2_o(), .share_clk3_o(),
        .share_clk4_o(pclk_rx), .share_reset_o(),
        .align_flag_o(rx_align), .error_o(), .dout_o(), .dout_en_o());
`endif
    assign led_heartbeat  = ~rx_align;
`else
    assign led_heartbeat  = ~hb[25];
`endif
endmodule
