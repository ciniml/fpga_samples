// SPDX-License-Identifier: BSL-1.0
// Copyright Kenta Ida 2026.
// Distributed under the Boost Software License, Version 1.0.
//    (See accompanying file LICENSE_1_0.txt or copy at
//          https://www.boost.org/LICENSE_1_0.txt)
// Dual-rate device against a Gen1 host: Usb3Top (DOWNSTREAM) + Usb3Host against Usb3DualTop +
// Usb3Device through the PIPE wire model (Gen1 data only). The Gen2 LTSSM of the device does
// Rx.Detect and Polling.LFPS (SCD1), sees the host's plain Polling.LFPS and hands the port over
// to the Gen1 core, which starts in Polling.RxEQ; then the host test of usb3_host_test_body:
// enumeration, bulk OUT / IN through the EP1 loopback.
`timescale 1ns/1ps
module usb3_dual_test_body #(parameter bit RUN = 0, parameter bit CDC = 0, parameter bit EXT = 0);
    // EXT: the Gen1 core outside Usb3DualTop (G1_EXT), as Usb3DualG1 between the link side and Usb3Device (the
    // device's second read port G1_RD), its PIPE selected in front of the wire model while it has the port
    logic dclk_c = 0;
    always #3.95 dclk_c = ~dclk_c;   // CDC: the device clock, 126.6 MHz (beats against clk)
    logic clk = 0;
    logic rst = 1;
    always #4 clk = ~clk;   // 125 MHz
    wire dclk = CDC ? dclk_c : clk;
    initial if (RUN) begin repeat (8_000_000) @(posedge clk); $fatal(1, "TIMEOUT at stage %s", stage); end
    string stage = "init";

    // ---------------------------------------------------------------- host side
    logic [31:0] h_rx_data, h_tx_data; logic [3:0] h_rx_k, h_tx_k; logic h_rx_valid; logic [2:0] h_rx_status;
    logic h_rx_elecidle, h_phy_status, h_tx_elecidle, h_tx_detectrx, h_rx_polarity, h_rx_termination; logic [1:0] h_power_down;
    logic h_rx_hp_valid; logic [95:0] h_rx_hp_hdr;
    logic h_dpp_start, h_dpp_valid, h_dpp_end, h_dpp_err; logic [31:0] h_dpp_data; logic [3:0] h_dpp_be;
    logic h_tx_hp_valid, h_tx_dpp, h_tx_hp_ready, h_tx_hp_idle; logic [95:0] h_tx_hp_hdr; logic [10:0] h_tx_dpp_len; logic [12:0] h_tx_dpp_base;
    logic h_dpp_rd; logic [12:0] h_dpp_addr; logic [31:0] h_dpp_rdata;
    logic [4:0] h_state; logic h_in_u0, h_u0_entry, h_hot_reset, h_warm_reset, h_configured;
    logic cmd_valid = 0; logic [1:0] cmd_kind = 0; logic [6:0] cmd_addr = 0; logic [3:0] cmd_ep = 0; logic [11:0] cmd_len = 0; logic [63:0] cmd_setup = 0;
    logic h_busy, h_done; logic [3:0] h_result; logic [11:0] h_rx_len; logic [15:0] h_dbg;
    logic buf_we = 0; logic [9:0] buf_waddr = 0, buf_raddr = 0; logic [31:0] buf_wdata = 0, buf_rdata;

    Usb3Top #(.TSEQ_COUNT(64), .DOWNSTREAM(1)) host(.i_clk(clk), .i_rst(rst),
        .i_rx_data(h_rx_data), .i_rx_k(h_rx_k), .i_rx_valid(h_rx_valid), .i_rx_status(h_rx_status), .i_rx_elecidle(h_rx_elecidle),
        .i_phy_status(h_phy_status), .i_power_present(1'b1),
        .o_tx_data(h_tx_data), .o_tx_k(h_tx_k), .o_tx_elecidle(h_tx_elecidle), .o_tx_detectrx(h_tx_detectrx),
        .o_power_down(h_power_down), .o_rx_polarity(h_rx_polarity), .o_rx_termination(h_rx_termination),
        .o_rx_hp_valid(h_rx_hp_valid), .o_rx_hp_hdr(h_rx_hp_hdr),
        .o_dpp_start(h_dpp_start), .o_dpp_valid(h_dpp_valid), .o_dpp_data(h_dpp_data), .o_dpp_be(h_dpp_be), .o_dpp_end(h_dpp_end), .o_dpp_err(h_dpp_err),
        .i_tx_hp_valid(h_tx_hp_valid), .i_tx_hp_hdr(h_tx_hp_hdr), .i_tx_dpp(h_tx_dpp), .i_tx_dpp_len(h_tx_dpp_len), .i_tx_dpp_base(h_tx_dpp_base),
        .o_tx_hp_ready(h_tx_hp_ready), .o_tx_hp_idle(h_tx_hp_idle),
        .o_dpp_rd(h_dpp_rd), .o_dpp_addr(h_dpp_addr), .i_dpp_data(h_dpp_rdata),
        .o_ltssm_state(h_state), .o_in_u0(h_in_u0), .o_u0_entry(h_u0_entry), .o_hot_reset(h_hot_reset), .o_warm_reset(h_warm_reset),
        .o_configured(h_configured));

    Usb3Host #(.TIMEOUT_US(2000)) hc(.i_clk(clk), .i_rst(rst), .i_in_u0(h_in_u0),
        .i_rx_hp_valid(h_rx_hp_valid), .i_rx_hp_hdr(h_rx_hp_hdr),
        .i_dpp_start(h_dpp_start), .i_dpp_valid(h_dpp_valid), .i_dpp_data(h_dpp_data), .i_dpp_be(h_dpp_be), .i_dpp_end(h_dpp_end), .i_dpp_err(h_dpp_err),
        .o_tx_hp_valid(h_tx_hp_valid), .o_tx_hp_hdr(h_tx_hp_hdr), .o_tx_dpp(h_tx_dpp), .o_tx_dpp_len(h_tx_dpp_len), .o_tx_dpp_base(h_tx_dpp_base),
        .i_tx_hp_ready(h_tx_hp_ready), .i_dpp_rd(h_dpp_rd), .i_dpp_addr(h_dpp_addr), .o_dpp_data(h_dpp_rdata),
        .i_cmd_valid(cmd_valid), .i_cmd_kind(cmd_kind), .i_cmd_addr(cmd_addr), .i_cmd_ep(cmd_ep), .i_cmd_len(cmd_len), .i_cmd_setup(cmd_setup),
        .o_busy(h_busy), .o_done(h_done), .o_result(h_result), .o_rx_len(h_rx_len), .o_dbg_state(h_dbg),
        .i_buf_we(buf_we), .i_buf_waddr(buf_waddr), .i_buf_wdata(buf_wdata), .i_buf_raddr(buf_raddr), .o_buf_rdata(buf_rdata));

    // ---------------------------------------------------------------- device side
    logic [31:0] d_rx_data, d_tx_data; logic [3:0] d_rx_k, d_tx_k; logic d_rx_valid; logic [2:0] d_rx_status;
    logic d_rx_elecidle, d_phy_status, d_tx_elecidle, d_tx_detectrx, d_rx_polarity, d_rx_termination; logic [1:0] d_power_down;
    logic d_rx_hp_valid; logic [95:0] d_rx_hp_hdr;
    logic d_dpp_start, d_dpp_valid, d_dpp_end, d_dpp_err; logic [31:0] d_dpp_data; logic [3:0] d_dpp_be;
    logic d_tx_hp_valid, d_tx_dpp, d_tx_hp_ready, d_tx_hp_idle; logic [95:0] d_tx_hp_hdr; logic [10:0] d_tx_dpp_len; logic [12:0] d_tx_dpp_base;
    logic d_dpp_rd; logic [12:0] d_dpp_addr; logic [31:0] d_dpp_rdata;
    logic [4:0] d_state; logic d_in_u0, d_u0_entry, d_hot_reset, d_warm_reset, d_configured;
    logic dev_configured, dev_reset; logic [6:0] dev_address; logic [15:0] vendor_reg;
    logic reg_wr; logic [7:0] reg_addr; logic [15:0] reg_wdata;
    logic app_rx_valid, app_rx_ready, app_tx_valid, app_tx_ready; logic [7:0] app_rx_data, app_tx_data;

    logic [63:0] d_dpp_rdata64; logic d_gen1;
    // link-side copies of the protocol interface: straight through, or through Usb3ProtoCdc (CDC = 1: the device
    // on its own clock dclk, its DPP read port in the link clock)
    logic l_rx_hp_valid, l_dpp_start, l_dpp_valid, l_dpp_end, l_dpp_err, l_tx_hp_valid, l_tx_dpp, l_tx_hp_ready, l_hot_reset, l_warm_reset, l_in_u0;
    logic [95:0] l_rx_hp_hdr, l_tx_hp_hdr; logic [31:0] l_dpp_data; logic [3:0] l_dpp_be; logic [10:0] l_tx_dpp_len; logic [12:0] l_tx_dpp_base;
    logic [31:0] t_tx_data; logic [3:0] t_tx_k; logic t_tx_elecidle, t_tx_detectrx, t_rx_polarity, t_rx_termination; logic [1:0] t_power_down;
    logic [31:0] x_tx_data; logic [3:0] x_tx_k; logic x_tx_elecidle, x_tx_detectrx, x_rx_polarity, x_rx_termination; logic [1:0] x_power_down;
    logic [4:0] x_state; logic x_in_u0, x_configured;
    Usb3DualTop #(.CLK_HZ(125_000_000), .CLK_G1_HZ(125_000_000), .TSEQ_COUNT(64), .G1_TSEQ(64), .G1_EXT(EXT)) dev_top(.i_clk(clk), .i_rst(rst),
        .i_g1_state(x_state), .i_g1_in_u0(x_in_u0), .i_g1_configured(x_configured),
        .o_rx_hp_valid(l_rx_hp_valid), .o_rx_hp_hdr(l_rx_hp_hdr),
        .o_dpp_start(l_dpp_start), .o_dpp_valid(l_dpp_valid), .o_dpp_data(l_dpp_data), .o_dpp_be(l_dpp_be), .o_dpp_end(l_dpp_end), .o_dpp_err(l_dpp_err),
        .i_tx_hp_valid(l_tx_hp_valid), .i_tx_hp_hdr(l_tx_hp_hdr), .i_tx_dpp(l_tx_dpp), .i_tx_dpp_len(l_tx_dpp_len), .i_tx_dpp_base(l_tx_dpp_base),
        .o_tx_hp_ready(l_tx_hp_ready), .o_tx_hp_idle(d_tx_hp_idle),
        .o_dpp_rd(d_dpp_rd), .o_dpp_addr(d_dpp_addr), .i_dpp_data64(d_dpp_rdata64),
        .o_u0_entry(d_u0_entry), .o_hot_reset(l_hot_reset), .o_warm_reset(l_warm_reset), .o_configured(d_configured), .o_in_u0(l_in_u0),
        .o_g1_tx_data(t_tx_data), .o_g1_tx_k(t_tx_k), .i_g1_rx_data(d_rx_data), .i_g1_rx_k(d_rx_k), .i_g1_rx_valid(d_rx_valid),
        .o_g2_tx_data(), .o_g2_tx_synchead(), .o_g2_tx_startblock(), .o_g2_tx_datavalid(),
        .i_g2_rx_data(64'd0), .i_g2_rx_synchead(4'd0), .i_g2_rx_startblock(1'b0), .i_g2_rx_datavalid(1'b0),
        .o_power_down(t_power_down), .o_tx_elecidle(t_tx_elecidle), .o_tx_detectrx(t_tx_detectrx), .o_rx_termination(t_rx_termination),
        .o_rx_polarity(t_rx_polarity), .o_rate(), .i_rate_now(1'b0),
        .i_phy_status(d_phy_status), .i_rx_status(d_rx_status), .i_rx_elecidle(d_rx_elecidle), .i_power_present(1'b1), .i_diag(3'b000),
        .o_gen1(d_gen1), .o_ltssm_state(d_state), .o_g2_state(), .o_lfps_dbg(), .o_lfps_mon(), .o_dbg_link(), .o_dbg_lc(), .o_dbg_parser());
    wire pipe_x = EXT && d_gen1;
    assign d_tx_data = pipe_x ? x_tx_data : t_tx_data; assign d_tx_k = pipe_x ? x_tx_k : t_tx_k;
    assign d_tx_elecidle = pipe_x ? x_tx_elecidle : t_tx_elecidle; assign d_tx_detectrx = pipe_x ? x_tx_detectrx : t_tx_detectrx;
    assign d_power_down = pipe_x ? x_power_down : t_power_down; assign d_rx_termination = pipe_x ? x_rx_termination : t_rx_termination;
    assign d_rx_polarity = pipe_x ? x_rx_polarity : t_rx_polarity;
    if (CDC) begin : g_cdc
        Usb3ProtoCdc u_cdc(.i_lclk(clk), .i_lrst(rst), .i_dclk(dclk), .i_drst(rst),
            .i_rx_hp_valid(l_rx_hp_valid), .i_rx_hp_hdr(l_rx_hp_hdr), .i_dpp_start(l_dpp_start), .i_dpp_valid(l_dpp_valid), .i_dpp_data(l_dpp_data),
            .i_dpp_be(l_dpp_be), .i_dpp_end(l_dpp_end), .i_dpp_err(l_dpp_err), .i_hot_reset(l_hot_reset), .i_warm_reset(l_warm_reset), .i_in_u0(l_in_u0),
            .o_tx_hp_valid(l_tx_hp_valid), .o_tx_hp_hdr(l_tx_hp_hdr), .o_tx_dpp(l_tx_dpp), .o_tx_dpp_len(l_tx_dpp_len), .o_tx_dpp_base(l_tx_dpp_base),
            .i_tx_hp_ready(l_tx_hp_ready), .o_overflow(),
            .o_rx_hp_valid(d_rx_hp_valid), .o_rx_hp_hdr(d_rx_hp_hdr), .o_dpp_start(d_dpp_start), .o_dpp_valid(d_dpp_valid), .o_dpp_data(d_dpp_data),
            .o_dpp_be(d_dpp_be), .o_dpp_end(d_dpp_end), .o_dpp_err(d_dpp_err), .o_hot_reset(d_hot_reset), .o_warm_reset(d_warm_reset), .o_in_u0(d_in_u0),
            .i_tx_hp_valid(d_tx_hp_valid), .i_tx_hp_hdr(d_tx_hp_hdr), .i_tx_dpp(d_tx_dpp), .i_tx_dpp_len(d_tx_dpp_len), .i_tx_dpp_base(d_tx_dpp_base),
            .o_tx_hp_ready(d_tx_hp_ready));
    end else begin : g_direct
        assign d_rx_hp_valid = l_rx_hp_valid; assign d_rx_hp_hdr = l_rx_hp_hdr; assign d_dpp_start = l_dpp_start; assign d_dpp_valid = l_dpp_valid;
        assign d_dpp_data = l_dpp_data; assign d_dpp_be = l_dpp_be; assign d_dpp_end = l_dpp_end; assign d_dpp_err = l_dpp_err;
        assign d_hot_reset = l_hot_reset; assign d_warm_reset = l_warm_reset; assign d_in_u0 = l_in_u0;
        assign l_tx_hp_valid = d_tx_hp_valid; assign l_tx_hp_hdr = d_tx_hp_hdr; assign l_tx_dpp = d_tx_dpp; assign l_tx_dpp_len = d_tx_dpp_len;
        assign l_tx_dpp_base = d_tx_dpp_base; assign d_tx_hp_ready = l_tx_hp_ready;
    end


    // EP1 IN word stream (i_txw, as the LA / PRBS sources): a counter while wstream is set
    // (two words offered in stretches of the count, so that both the 64-bit writes and the single words
    // that leave the fill at an odd word are exercised)
    logic wstream = 0, txw_ready, txw_two_ok; logic [31:0] wcnt = 0;
    wire  txw_two = wcnt[5] == 1'b0 || wcnt[2:0] == 3'd5;
    always @(posedge dclk) if (wstream && txw_ready) wcnt <= wcnt + (txw_two_ok ? 32'd2 : 32'd1);
    // device side of the link: straight to Usb3Device, or (EXT) through Usb3DualG1 (the Gen1 core and the multiplexer)
    logic e_rx_hp_valid, e_dpp_start, e_dpp_valid, e_dpp_end, e_dpp_err, e_hot_reset, e_warm_reset, e_in_u0, e_tx_hp_valid, e_tx_hp_ready;
    logic [95:0] e_rx_hp_hdr; logic [31:0] e_dpp_data; logic [3:0] e_dpp_be;
    logic x_dpp_rd; logic [12:0] x_dpp_addr; logic [31:0] x_dpp_rdata;
    if (EXT) begin : g_ext
        Usb3DualG1 #(.TSEQ_COUNT(64)) u_dg1(.i_clk(dclk), .i_rst(rst), .i_sel(d_gen1), .o_sel(),
            .o_tx_data(x_tx_data), .o_tx_k(x_tx_k), .o_tx_elecidle(x_tx_elecidle), .o_tx_detectrx(x_tx_detectrx), .o_power_down(x_power_down),
            .o_rx_polarity(x_rx_polarity), .o_rx_termination(x_rx_termination),
            .i_rx_data(d_rx_data), .i_rx_k(d_rx_k), .i_rx_valid(d_rx_valid), .i_rx_status(d_rx_status), .i_rx_elecidle(d_rx_elecidle), .i_phy_status(d_phy_status),
            .o_state(x_state), .o_in_u0(x_in_u0), .o_configured(x_configured),
            .i_c_rx_hp_valid(d_rx_hp_valid), .i_c_rx_hp_hdr(d_rx_hp_hdr), .i_c_dpp_start(d_dpp_start), .i_c_dpp_valid(d_dpp_valid), .i_c_dpp_data(d_dpp_data),
            .i_c_dpp_be(d_dpp_be), .i_c_dpp_end(d_dpp_end), .i_c_dpp_err(d_dpp_err), .i_c_hot_reset(d_hot_reset), .i_c_warm_reset(d_warm_reset), .i_c_in_u0(d_in_u0),
            .i_c_tx_hp_ready(d_tx_hp_ready), .o_c_tx_hp_valid(d_tx_hp_valid),
            .o_rx_hp_valid(e_rx_hp_valid), .o_rx_hp_hdr(e_rx_hp_hdr), .o_dpp_start(e_dpp_start), .o_dpp_valid(e_dpp_valid), .o_dpp_data(e_dpp_data),
            .o_dpp_be(e_dpp_be), .o_dpp_end(e_dpp_end), .o_dpp_err(e_dpp_err), .o_hot_reset(e_hot_reset), .o_warm_reset(e_warm_reset), .o_in_u0_dev(e_in_u0),
            .i_tx_hp_valid(e_tx_hp_valid), .i_tx_hp_hdr(d_tx_hp_hdr), .i_tx_dpp(d_tx_dpp), .i_tx_dpp_len(d_tx_dpp_len), .i_tx_dpp_base(d_tx_dpp_base),
            .o_tx_hp_ready(e_tx_hp_ready), .o_dpp_rd(x_dpp_rd), .o_dpp_addr(x_dpp_addr), .i_dpp_data(x_dpp_rdata));
    end else begin : g_noext
        assign e_rx_hp_valid = d_rx_hp_valid; assign e_rx_hp_hdr = d_rx_hp_hdr; assign e_dpp_start = d_dpp_start; assign e_dpp_valid = d_dpp_valid;
        assign e_dpp_data = d_dpp_data; assign e_dpp_be = d_dpp_be; assign e_dpp_end = d_dpp_end; assign e_dpp_err = d_dpp_err;
        assign e_hot_reset = d_hot_reset; assign e_warm_reset = d_warm_reset; assign e_in_u0 = d_in_u0;
        assign d_tx_hp_valid = e_tx_hp_valid; assign e_tx_hp_ready = d_tx_hp_ready;
        assign x_tx_data = 0; assign x_tx_k = 0; assign x_tx_elecidle = 1; assign x_tx_detectrx = 0; assign x_power_down = 2;
        assign x_rx_polarity = 0; assign x_rx_termination = 0; assign x_state = 0; assign x_in_u0 = 0; assign x_configured = 0;
        assign x_dpp_rd = 0; assign x_dpp_addr = 0;
    end
    Usb3Device #(.STREAM_FLUSH_US(20), .G1_RD(EXT)) dev(.i_clk(dclk), .i_rst(rst), .i_rclk(clk),
        .i_ssp(1'b0), .i_in_u0(e_in_u0), .i_hot_reset(e_hot_reset), .i_warm_reset(e_warm_reset),
        .i_rx_hp_valid(e_rx_hp_valid), .i_rx_hp_hdr(e_rx_hp_hdr),
        .i_dpp_start(e_dpp_start), .i_dpp_valid(e_dpp_valid), .i_dpp_data(e_dpp_data), .i_dpp_be(e_dpp_be), .i_dpp_end(e_dpp_end), .i_dpp_err(e_dpp_err),
        .o_tx_hp_valid(e_tx_hp_valid), .o_tx_hp_hdr(d_tx_hp_hdr), .o_tx_dpp(d_tx_dpp), .o_tx_dpp_len(d_tx_dpp_len), .o_tx_dpp_base(d_tx_dpp_base),
        .i_tx_hp_ready(e_tx_hp_ready), .i_dpp_rd(d_dpp_rd), .i_dpp_addr(d_dpp_addr), .o_dpp_data(d_dpp_rdata), .o_dpp_data64(d_dpp_rdata64), .i_g1_rd(x_dpp_rd), .i_g1_addr(x_dpp_addr), .o_g1_data(x_dpp_rdata),
        .o_configured(dev_configured), .o_address(dev_address), .o_reset(dev_reset), .o_dbg_event(), .o_dbg_strobe(), .o_dbg_state(),
        .o_vendor_reg(vendor_reg), .i_vendor_status(32'hCAFE1234),
        .o_reg_wr(reg_wr), .o_reg_addr(reg_addr), .o_reg_wdata(reg_wdata), .i_reg_rdata(32'd0),
        .o_rx_valid(app_rx_valid), .o_rx_data(app_rx_data), .i_rx_ready(app_rx_ready),
        .i_tx_valid(app_tx_valid), .i_tx_data(app_tx_data), .o_tx_ready(app_tx_ready),
        .i_txw_valid(wstream), .i_txw_data(wcnt), .o_txw_ready(txw_ready),
        .i_txw_two(txw_two), .i_txw_hi(wcnt + 32'd1), .o_txw_two(txw_two_ok));
    // EP1 loopback through a queue, released loop_delay clocks after the first byte arrives
    // (a long delay makes the device answer a bulk IN with NRDY first, then ERDY)
    logic [7:0] loop_q[$]; int loop_delay = 0, loop_wait = 0;
    assign app_rx_ready = 1;
    always @(posedge dclk) begin
        if (app_rx_valid) begin loop_q.push_back(app_rx_data); if (loop_q.size() == 1) loop_wait = loop_delay; end
        if (app_tx_valid && app_tx_ready) void'(loop_q.pop_front());
        if (loop_wait > 0) loop_wait--;
        app_tx_valid <= loop_q.size() != 0 && loop_wait == 0;
        app_tx_data  <= loop_q.size() != 0 ? loop_q[0] : 8'h0;
    end

    usb3_pipe_wire wire_(.clk(clk),
        .a_tx_data(h_tx_data), .a_tx_k(h_tx_k), .a_tx_elecidle(h_tx_elecidle), .a_tx_detectrx(h_tx_detectrx), .a_power_down(h_power_down), .a_rx_termination(h_rx_termination),
        .a_rx_data(h_rx_data), .a_rx_k(h_rx_k), .a_rx_valid(h_rx_valid), .a_rx_status(h_rx_status), .a_rx_elecidle(h_rx_elecidle), .a_phy_status(h_phy_status),
        .b_tx_data(d_tx_data), .b_tx_k(d_tx_k), .b_tx_elecidle(d_tx_elecidle), .b_tx_detectrx(d_tx_detectrx), .b_power_down(d_power_down), .b_rx_termination(d_rx_termination),
        .b_rx_data(d_rx_data), .b_rx_k(d_rx_k), .b_rx_valid(d_rx_valid), .b_rx_status(d_rx_status), .b_rx_elecidle(d_rx_elecidle), .b_phy_status(d_phy_status));

`ifdef USB3_DBG
    logic [4:0] hs_q, ds_q;
    always @(posedge clk) begin
        if (h_state != hs_q) $display("t=%0t host LTSSM %0d -> %0d", $time, hs_q, h_state);
        if (d_state != ds_q) $display("t=%0t dev  LTSSM %0d -> %0d (gen1 %0d)", $time, ds_q, d_state, d_gen1);
        hs_q <= h_state; ds_q <= d_state;
        if (h_rx_hp_valid) $display("t=%0t host: HP %024x", $time, h_rx_hp_hdr);
        if (h_tx_hp_valid && h_tx_hp_ready) $display("t=%0t host: send HP %024x dpp=%0d len=%0d", $time, h_tx_hp_hdr, h_tx_dpp, h_tx_dpp_len);
    end
`endif

    int errors = 0;
    task automatic fail(string m); $display("FAIL [%s] %s", stage, m); errors++; endtask
    task automatic wait_clk(int n); repeat (n) @(posedge clk); endtask

    // command helpers
    task automatic run_cmd(logic [1:0] kind, logic [6:0] addr, logic [3:0] ep, logic [11:0] len, logic [63:0] setup, output int res, output int rxlen);
        @(posedge clk);
        cmd_kind <= kind; cmd_addr <= addr; cmd_ep <= ep; cmd_len <= len; cmd_setup <= setup; cmd_valid <= 1;
        @(posedge clk); cmd_valid <= 0;
        while (!h_done) @(posedge clk);
        res = h_result; rxlen = h_rx_len;
    endtask
    task automatic control(logic [7:0] bmreq, logic [7:0] breq, logic [15:0] wvalue, logic [15:0] windex, logic [15:0] wlength, logic [6:0] addr, output int res, output int rxlen);
        run_cmd(0, addr, 0, wlength[11:0], {wlength, windex, wvalue, breq, bmreq}, res, rxlen);
    endtask
    task automatic buf_write(int widx, logic [31:0] v);
        @(posedge clk); buf_we <= 1; buf_waddr <= widx; buf_wdata <= v; @(posedge clk); buf_we <= 0;
    endtask
    task automatic buf_read(int widx, output logic [31:0] v);
        @(posedge clk); buf_raddr <= widx; @(posedge clk); @(posedge clk); v = buf_rdata;
    endtask
    function automatic logic [7:0] bufb(logic [31:0] w, int i); return w[8 * i +: 8]; endfunction

    int res, rxlen; logic [31:0] w, w2;
    initial if (RUN) begin
        wait_clk(5); @(negedge clk); rst = 0; wait_clk(5);
        stage = "linkup";
        begin int n = 0; while (!(h_configured && d_configured) && n < 600000) begin @(posedge clk); n++; end end
        if (!h_configured) fail("host link not configured");
        if (!d_configured) fail("device link not configured");
        if (!d_gen1) fail("the Gen1 core does not have the port");
        wait_clk(200);

        stage = "get device";
        control(8'h80, 8'h06, 16'h0100, 0, 18, 0, res, rxlen);
        if (res != 0 || rxlen != 18) fail($sformatf("res %0d len %0d", res, rxlen));
        buf_read(0, w); buf_read(2, w2);
        if (bufb(w, 0) != 18 || bufb(w, 1) != 1 || {bufb(w2, 1), bufb(w2, 0)} != 16'h1209) fail($sformatf("descriptor %08x %08x", w, w2));
        // short read
        control(8'h80, 8'h06, 16'h0100, 0, 8, 0, res, rxlen);
        if (res != 0 || rxlen != 8) fail($sformatf("short: res %0d len %0d", res, rxlen));

        stage = "set address";
        control(8'h00, 8'h05, 16'd5, 0, 0, 0, res, rxlen);
        if (res != 0) fail($sformatf("res %0d", res));
        wait_clk(10);
        if (dev_address != 5) fail($sformatf("address %0d", dev_address));

        stage = "get config";
        control(8'h80, 8'h06, 16'h0200, 0, 255, 5, res, rxlen);
        if (res != 0 || rxlen != 44) fail($sformatf("res %0d len %0d", res, rxlen));
        stage = "get bos (multi packet)";
        control(8'h80, 8'h06, 16'h0F00, 0, 70, 5, res, rxlen);
        if (res != 0 || rxlen != 70) fail($sformatf("res %0d len %0d", res, rxlen));
        stage = "stall";
        control(8'h80, 8'h06, 16'h0600, 0, 10, 5, res, rxlen);
        if (res != 1) fail($sformatf("res %0d", res));
        stage = "set config";
        control(8'h00, 8'h09, 16'd1, 0, 0, 5, res, rxlen);
        if (res != 0) fail($sformatf("res %0d", res));
        wait_clk(10);
        if (!dev_configured) fail("device not configured");

        stage = "bulk out";
        for (int i = 0; i < 8; i++) buf_write(i, 32'h01010101 * (i + 1) + 32'h10203040);
        run_cmd(1, 5, 1, 32, 0, res, rxlen);
        if (res != 0) fail($sformatf("res %0d", res));
        stage = "bulk in";
        run_cmd(2, 5, 1, 1024, 0, res, rxlen);
        if (res != 0 || rxlen != 32) fail($sformatf("res %0d len %0d", res, rxlen));
        for (int i = 0; i < 8; i++) begin
            buf_read(i, w);
            if (w != 32'h01010101 * (i + 1) + 32'h10203040) fail($sformatf("word %0d = %08x", i, w));
        end
        // nothing queued yet when the IN is requested: NRDY, then ERDY once the data is there
        stage = "bulk in nrdy";
        loop_delay = 4000;
        buf_write(0, 32'hDEADBEEF);
        run_cmd(1, 5, 1, 4, 0, res, rxlen);
        if (res != 0) fail($sformatf("out res %0d", res));
        run_cmd(2, 5, 1, 1024, 0, res, rxlen);
        if (res != 0 || rxlen != 4) fail($sformatf("res %0d len %0d", res, rxlen));
        buf_read(0, w);
        if (w != 32'hDEADBEEF) fail($sformatf("word %08x", w));
        loop_delay = 0;

        // full packets from the word stream, back to back
        stage = "bulk in stream";
        wstream = 1;
        begin
            logic [31:0] exp = 0; int bad = 0;
            for (int p = 0; p < 6; p++) begin
                run_cmd(2, 5, 1, 1024, 0, res, rxlen);
                if (res != 0 || rxlen != 1024) fail($sformatf("packet %0d: res %0d len %0d", p, res, rxlen));
                for (int i = 0; i < 256; i++) begin
                    buf_read(i, w);
                    if (w != exp && bad < 4) begin fail($sformatf("packet %0d word %0d = %08x, want %08x", p, i, w, exp)); bad++; end
                    exp = exp + 1;
                end
            end
        end
        wstream = 0;

        if (errors == 0) $display("PASS usb3_dual");
        else $fatal(1, "%0d errors", errors);
        $finish;
    end
endmodule
