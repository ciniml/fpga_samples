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
`ifdef DBG_UART
    , output wire uart_txd
`endif
);
    wire usb_pll_lock, usb_60m, os_lock;
    wire os_f960 /* synthesis syn_keep=1 */, os_f480 /* synthesis syn_keep=1 */;
`ifdef FAB60
    localparam CLK60_FAB = 1;
`else
    localparam CLK60_FAB = 0;
`endif
`ifdef CLK_SYS
    // clk60 from the 960 MHz HCLK (CLKDIV2 + CLKDIV /8): one HCLK source for both PHY dividers.
    // (A single 50 -> 960 MHz PLL is not possible: 960 / 50 = 96 / 5 needs PFD 10 MHz, PLLA: 19..87.5)
    localparam CLK60_DIV2 = 1;
    pll_usb u_pll_usb(.lock(usb_pll_lock), .clkout0(), .clkout1(usb_60m), .clkout2(), .clkout3(),
                      .clkin(clk_in), .psdir(1'b0), .pspulse(1'b0));
    pll_hs960 u_pll_os(.lock(os_lock), .clkout0(os_f960), .clkout1(), .clkin(usb_60m));
    assign os_f480 = 1'b0;
`else
    localparam CLK60_DIV2 = 0;
    pll_usb u_pll_usb(.lock(usb_pll_lock), .clkout0(), .clkout1(usb_60m), .clkout2(), .clkout3(),
                      .clkin(clk_in), .psdir(1'b0), .pspulse(1'b0));
    pll_hs960 u_pll_os(.lock(os_lock), .clkout0(os_f960), .clkout1(os_f480), .clkin(usb_60m));
`endif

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
    wire [15:0] vreg;
    wire hist_run; wire [95:0] hist;
`ifndef DBG_UART
    assign hist_run = 1'b0;
`endif
    wire [31:0] vstat = {8'h53, 8'h4c, 14'd0, hs, configured};
    UsbDevice #(.HS_CAPABLE(HS_CAPABLE), .CLK_PER_US(60)) u_dev (
        .i_clk(clk60), .i_rst(rst),
        .o_utmi_data_out(utmi_data_out), .o_utmi_txvalid(utmi_txvalid), .i_utmi_txready(utmi_txready),
        .i_utmi_data_in(utmi_data_in), .i_utmi_rxactive(utmi_rxactive), .i_utmi_rxvalid(utmi_rxvalid),
        .i_utmi_rxerror(utmi_rxerror), .i_utmi_linestate(utmi_linestate),
        .o_utmi_opmode(utmi_opmode), .o_utmi_xcvrselect(utmi_xcvrselect), .o_utmi_termselect(utmi_termselect),
        .o_high_speed(hs), .o_configured(configured), .o_suspended(), .o_reset(),
        .o_address(), .o_frame(), .o_sof(),
        .o_vendor_reg(vreg), .i_vendor_status(vstat),   // 'SL'
        .o_rx_valid(), .o_rx_data(), .i_rx_ready(1'b0),
        .i_tx_valid(1'b0), .i_tx_data(8'd0), .o_tx_ready());
    wire phy_pullup;
    usb_phy_gowin_sl #(.CMP1(1), .CLK60_DIV2(CLK60_DIV2), .CLK60_FAB(CLK60_FAB)) u_usb_phy(
        .clk_ref_i(clk_in), .rstn_ref_i(rstn_ref), .pll_lock_i(os_lock & usb_pll_lock),
        .fclk_i(os_f960), .fclk480_i(os_f480), .pclk_o(os_pclk), .clk60_o(clk60), .rst60_o(rst60_phy), .rst_i(rst),
        .i_scan_freeze(1'b0), .i_scan_ofs(1'b0), .i_scan_class(2'd0), .i_hist_run(hist_run), .o_hist(hist),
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
`ifdef DBG_UART
    // (debug, DBG_UART=1: UTMI-level counters on the Dock UART, 115200 8N1, one line per ~0.14 s:
    //  hs pkts rxerr SETUP DATA0 IN tx lastTxPID | eye hist[0..3] (bits 23:8) | rxerrDATA txACK txDATA ACK)
    reg        d_ra = 1'b0, d_first = 1'b0, d_tv = 1'b0, d_tfirst = 1'b0, d_re = 1'b0;
    reg [15:0] c_pk = 0, c_er = 0, c_setup = 0, c_out = 0, c_in = 0, c_d0 = 0, c_d1 = 0, c_ack = 0, c_sof = 0;
    reg [15:0] c_tx = 0, c_tack = 0, c_tdat = 0, c_er_d = 0; reg [7:0] t_pid = 0, r_pid = 0;
    reg [7:0]  tb0 = 0, tb1 = 0, tb0_l = 0, tb1_l = 0, tlen = 0, tlen_l = 0, rpid_tx = 0, tpre = 0; reg [3:0] t_txr = 0;
    always @(posedge clk60) begin
        d_ra <= utmi_rxactive; d_tv <= utmi_txvalid; d_re <= utmi_rxerror;
        if (utmi_rxactive & ~d_ra) begin c_pk <= c_pk + 1'b1; d_first <= 1'b1; end
        if (utmi_rxerror & ~d_re) begin c_er <= c_er + 1'b1; if (r_pid == 8'hC3 || r_pid == 8'h4B) c_er_d <= c_er_d + 1'b1; end
        if (d_first && utmi_rxvalid) begin
            d_first <= 1'b0; r_pid <= utmi_data_in;
            case (utmi_data_in)
                8'h2D: c_setup <= c_setup + 1'b1;  8'hE1: c_out <= c_out + 1'b1;  8'h69: c_in <= c_in + 1'b1;
                8'hC3: c_d0 <= c_d0 + 1'b1;        8'h4B: c_d1 <= c_d1 + 1'b1;    8'hD2: c_ack <= c_ack + 1'b1;
                8'hA5: c_sof <= c_sof + 1'b1;      default: ;
            endcase
        end
        if (utmi_txvalid & ~d_tv) begin c_tx <= c_tx + 1'b1; d_tfirst <= 1'b1; tlen <= 0; rpid_tx <= r_pid; tpre <= utmi_data_out; end
        if (utmi_txvalid && utmi_txready) begin tlen <= tlen + 1'b1; if (tlen == 0) tb0 <= utmi_data_out; if (tlen == 1) tb1 <= utmi_data_out; end
        if (~utmi_txvalid & d_tv) begin tb0_l <= tb0; tb1_l <= tb1; tlen_l <= tlen; end
        if (d_tfirst && utmi_txvalid && utmi_txready) begin
            d_tfirst <= 1'b0;
            t_pid <= utmi_data_out;
            if (utmi_data_out == 8'hD2) c_tack <= c_tack + 1'b1;
            if (utmi_data_out == 8'hC3 || utmi_data_out == 8'h4B) c_tdat <= c_tdat + 1'b1;
        end
    end
    localparam NF = 16;
    reg [15:0] snap [0:NF-1];
    reg [22:0] d_tick = 0;
    assign hist_run = d_tick[22:21] != 2'b11;   // eye histogram window, read while low
    reg [9:0]  u_div = 0; reg [3:0] u_bit = 0; reg [9:0] u_sh = 10'h3ff; reg u_busy = 1'b0;
    reg [4:0]  f_idx = 0; reg [2:0] n_idx = 0; reg line = 1'b0;
    integer k;
    function [7:0] hexc(input [3:0] v); hexc = v < 10 ? 8'h30 + v : 8'h57 + v; endfunction
    wire [15:0] cur = snap[f_idx[3:0]];
    wire [3:0]  nib = n_idx == 0 ? cur[15:12] : n_idx == 1 ? cur[11:8] : n_idx == 2 ? cur[7:4] : cur[3:0];
    always @(posedge clk60) begin
        d_tick <= d_tick + 1'b1;
        if (&d_tick && !line) begin
            snap[0] <= {15'd0, hs}; snap[1] <= c_pk; snap[2] <= c_er; snap[3] <= c_setup; snap[4] <= c_d0;
            snap[5] <= c_in; snap[6] <= c_tx; snap[7] <= {8'd0, t_pid}; snap[8] <= {tb0_l, tb1_l}; snap[9] <= {8'd0, tlen_l};
            snap[10] <= {rpid_tx, tpre}; snap[11] <= {8'd0, utmi_data_out}; snap[12] <= c_er_d; snap[13] <= c_tack;
            snap[14] <= c_tdat; snap[15] <= c_ack;
            line <= 1'b1; f_idx <= 0; n_idx <= 0;
        end
        if (u_busy) begin
            if (u_div == 10'd520) begin u_div <= 0; u_sh <= {1'b1, u_sh[9:1]}; u_bit <= u_bit + 1'b1; if (u_bit == 4'd9) u_busy <= 1'b0; end
            else u_div <= u_div + 1'b1;
        end else if (line) begin
            // field: 4 hex digits + space; after the last field CR LF
            if (f_idx == NF) begin u_sh <= {1'b1, n_idx == 0 ? 8'h0D : 8'h0A, 1'b0}; if (n_idx == 1) line <= 1'b0; n_idx <= n_idx + 1'b1; end
            else begin
                u_sh <= {1'b1, n_idx == 4 ? 8'h20 : hexc(nib), 1'b0};
                if (n_idx == 4) begin n_idx <= 0; f_idx <= f_idx + 1'b1; end else n_idx <= n_idx + 1'b1;
            end
            u_busy <= 1'b1; u_div <= 0; u_bit <= 0;
        end
    end
    assign uart_txd = u_sh[0] | ~u_busy;
`endif
endmodule
