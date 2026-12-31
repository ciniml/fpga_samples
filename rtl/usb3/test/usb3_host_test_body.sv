// SPDX-License-Identifier: BSL-1.0
// Copyright Kenta Ida 2026.
// Distributed under the Boost Software License, Version 1.0.
//    (See accompanying file LICENSE_1_0.txt or copy at
//          https://www.boost.org/LICENSE_1_0.txt)
// Host-side test: Usb3Top (DOWNSTREAM) + Usb3Host against Usb3Top + Usb3Device through the
// PIPE wire model. Link training both ways, Port Configuration by the host, then the host
// enumerates the device (descriptors, SET_ADDRESS, SET_CONFIGURATION) and runs bulk OUT / IN
// through the device's EP1 loopback.
`timescale 1ns/1ps
module usb3_host_test_body #(parameter bit RUN = 0);
    logic clk = 0;
    logic rst = 1;
    always #4 clk = ~clk;   // 125 MHz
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

    Usb3Top #(.TSEQ_COUNT(64)) dev_top(.i_clk(clk), .i_rst(rst),
        .i_rx_data(d_rx_data), .i_rx_k(d_rx_k), .i_rx_valid(d_rx_valid), .i_rx_status(d_rx_status), .i_rx_elecidle(d_rx_elecidle),
        .i_phy_status(d_phy_status), .i_power_present(1'b1),
        .o_tx_data(d_tx_data), .o_tx_k(d_tx_k), .o_tx_elecidle(d_tx_elecidle), .o_tx_detectrx(d_tx_detectrx),
        .o_power_down(d_power_down), .o_rx_polarity(d_rx_polarity), .o_rx_termination(d_rx_termination),
        .o_rx_hp_valid(d_rx_hp_valid), .o_rx_hp_hdr(d_rx_hp_hdr),
        .o_dpp_start(d_dpp_start), .o_dpp_valid(d_dpp_valid), .o_dpp_data(d_dpp_data), .o_dpp_be(d_dpp_be), .o_dpp_end(d_dpp_end), .o_dpp_err(d_dpp_err),
        .i_tx_hp_valid(d_tx_hp_valid), .i_tx_hp_hdr(d_tx_hp_hdr), .i_tx_dpp(d_tx_dpp), .i_tx_dpp_len(d_tx_dpp_len), .i_tx_dpp_base(d_tx_dpp_base),
        .o_tx_hp_ready(d_tx_hp_ready), .o_tx_hp_idle(d_tx_hp_idle),
        .o_dpp_rd(d_dpp_rd), .o_dpp_addr(d_dpp_addr), .i_dpp_data(d_dpp_rdata),
        .o_ltssm_state(d_state), .o_in_u0(d_in_u0), .o_u0_entry(d_u0_entry), .o_hot_reset(d_hot_reset), .o_warm_reset(d_warm_reset),
        .o_configured(d_configured));

    Usb3Device #(.STREAM_FLUSH_US(20)) dev(.i_clk(clk), .i_rst(rst), .i_rclk(clk),
        .i_ssp(1'b0), .i_in_u0(d_in_u0), .i_hot_reset(d_hot_reset), .i_warm_reset(d_warm_reset),
        .i_rx_hp_valid(d_rx_hp_valid), .i_rx_hp_hdr(d_rx_hp_hdr),
        .i_dpp_start(d_dpp_start), .i_dpp_valid(d_dpp_valid), .i_dpp_data(d_dpp_data), .i_dpp_be(d_dpp_be), .i_dpp_end(d_dpp_end), .i_dpp_err(d_dpp_err),
        .o_tx_hp_valid(d_tx_hp_valid), .o_tx_hp_hdr(d_tx_hp_hdr), .o_tx_dpp(d_tx_dpp), .o_tx_dpp_len(d_tx_dpp_len), .o_tx_dpp_base(d_tx_dpp_base),
        .i_tx_hp_ready(d_tx_hp_ready), .i_dpp_rd(d_dpp_rd), .i_dpp_addr(d_dpp_addr), .o_dpp_data(d_dpp_rdata), .o_dpp_data64(),
        .o_configured(dev_configured), .o_address(dev_address), .o_reset(dev_reset), .o_dbg_event(), .o_dbg_strobe(), .o_dbg_state(),
        .o_vendor_reg(vendor_reg), .i_vendor_status(32'hCAFE1234),
        .o_reg_wr(reg_wr), .o_reg_addr(reg_addr), .o_reg_wdata(reg_wdata), .i_reg_rdata(32'd0),
        .o_rx_valid(app_rx_valid), .o_rx_data(app_rx_data), .i_rx_ready(app_rx_ready),
        .i_tx_valid(app_tx_valid), .i_tx_data(app_tx_data), .o_tx_ready(app_tx_ready),
        .i_txw_valid(1'b0), .i_txw_data(32'd0), .o_txw_ready(), .i_txw_two(1'b0), .i_txw_hi(32'd0), .o_txw_two());
    // EP1 loopback through a queue, released loop_delay clocks after the first byte arrives
    // (a long delay makes the device answer a bulk IN with NRDY first, then ERDY)
    logic [7:0] loop_q[$]; int loop_delay = 0, loop_wait = 0;
    assign app_rx_ready = 1;
    always @(posedge clk) begin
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
        if (d_state != ds_q) $display("t=%0t dev  LTSSM %0d -> %0d", $time, ds_q, d_state);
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

        if (errors == 0) $display("PASS usb3_host");
        else $fatal(1, "%0d errors", errors);
        $finish;
    end
endmodule
