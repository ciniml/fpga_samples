// SPDX-License-Identifier: BSL-1.0
// Copyright Kenta Ida 2026.
// Ddr3x4Bist on Ddr3x4Ctrl + ddr3x4_model (no read delay, no skew: lat 4, sel 15 from tb_ddr3x4).
`timescale 1ns/1ps
module tb_bist;
    logic clk = 0, rst = 1;
    always #4.942 clk = ~clk;
    wire req_valid, req_ready, req_we, rd_valid, init_done, mpr_mode;
    wire [23:0] req_addr; wire [127:0] req_wdata, rd_data; wire [15:0] refc;
    wire reset_n, cke, odt; wire [3:0] cs_n, ras_n, cas_n, we_n, dq_oe, dqs_oe;
    wire [11:0] ba; wire [55:0] a; wire [127:0] dq_out, dq_in; wire [15:0] dm_out; wire [7:0] dqs_out;
    logic [79:0] sel;
    initial for (int i = 0; i < 16; i++) sel[5*i +: 5] = 5'd15;
    logic flip = 0;   // corrupt one read bit to check the error reporting
    Ddr3x4Ctrl #(.T_RESET_PS(2_000_000), .T_CKE_PS(5_000_000)) dut (
        .i_clk(clk), .i_rst(rst), .i_req_valid(req_valid), .o_req_ready(req_ready), .i_req_we(req_we),
        .i_req_addr(req_addr), .i_req_wdata(req_wdata), .i_req_wmask(16'd0), .o_rd_valid(rd_valid), .o_rd_data(rd_data),
        .i_mrs_valid(1'b0), .o_mrs_ready(), .i_mrs_ba(3'd0), .i_mrs_a(14'd0),
        .i_rd_lat(5'd4), .i_rd_sel(sel), .i_wr_dq_ofs(3'd2), .i_wr_dqs_ofs(3'd2), .i_odt_en(1'b1), .i_tweak(2'd0),
        .o_init_done(init_done), .o_mpr_mode(mpr_mode), .o_ref_count(refc),
        .o_reset_n(reset_n), .o_cke(cke), .o_odt(odt), .o_cs_n(cs_n), .o_ras_n(ras_n), .o_cas_n(cas_n),
        .o_we_n(we_n), .o_ba(ba), .o_a(a), .o_dq_out(dq_out), .o_dq_oe(dq_oe), .o_dm_out(dm_out),
        .o_dqs_out(dqs_out), .o_dqs_oe(dqs_oe), .i_dq_in(dq_in ^ (flip ? 128'h1 << 37 : 128'h0)));
    int m_err, m_ref, m_wr, m_rd; wire m_init;
    ddr3x4_model #(.T_RESET_PS(2_000_000), .T_CKE_PS(5_000_000)) model (
        .clk(clk), .rst(rst), .rd_delay_slots(3'd0), .rd_skew(32'd0), .odt_chk(1'b1),
        .reset_n(reset_n), .cke(cke), .odt(odt), .cs_n(cs_n), .ras_n(ras_n), .cas_n(cas_n), .we_n(we_n),
        .ba(ba), .a(a), .dq_out(dq_out), .dq_oe(dq_oe), .dm_out(dm_out), .dqs_out(dqs_out), .dqs_oe(dqs_oe),
        .dq_in(dq_in), .errors(m_err), .ref_count(m_ref), .wr_bursts(m_wr), .rd_bursts(m_rd), .init_done(m_init));
    logic start = 0; logic [1:0] mode = 3; logic [4:0] log2 = 12;
    wire busy; wire [3:0] done; wire [31:0] err, wcyc, rcyc; wire [23:0] eaddr; wire [127:0] ebits, cap;
    Ddr3x4Bist bist (.i_clk(clk), .i_rst(rst), .i_start(start), .i_mode(mode), .i_log2(log2), .i_base(24'h123456),
        .i_seed(8'd7), .o_busy(busy), .o_done_cnt(done), .o_err_cnt(err), .o_err_addr(eaddr), .o_err_bits(ebits),
        .o_cap(cap), .o_wr_cyc(wcyc), .o_rd_cyc(rcyc), .o_req_valid(req_valid), .i_req_ready(req_ready),
        .o_req_we(req_we), .o_req_addr(req_addr), .o_req_wdata(req_wdata), .i_rd_valid(rd_valid), .i_rd_data(rd_data));
    int fails = 0;
    task automatic go(input logic [1:0] m);
        mode <= m; start <= 1; @(posedge clk); start <= 0;
        @(posedge clk); wait (!busy); @(posedge clk);
    endtask
    initial begin
        repeat (10) @(posedge clk); rst <= 0;
        wait (init_done); repeat (10) @(posedge clk);
        go(3);
        $display("run 1: done %0d err %0d wcyc %0d rcyc %0d (%0.3f / %0.3f bursts/pclk) cap %h", done, err, wcyc, rcyc,
                 4096.0 / wcyc, 4096.0 / rcyc, cap);
        if (done != 1 || err != 0) fails++;
        if (cap != {32'h9E3779B9 ^ 32'd7, 32'h85EBCA6B ^ (32'd7 << 8), 32'hC2B2AE35 ^ (32'd7 << 16), 32'h27D4EB2F ^ (32'd7 << 24)}) begin
            $display("FAIL: cap is not the first burst"); fails++;
        end
        go(2);
        if (done != 2 || err != 0) begin $display("FAIL: read-only pass"); fails++; end
        flip = 1;
        go(2);
        $display("run 3 (bit 37 flipped): err %0d addr %h bits %h", err, eaddr, ebits);
        if (err != 4096 || eaddr != 24'h123456 || $countones(ebits) != 1) begin $display("FAIL: error report"); fails++; end
        flip = 0;
        if (m_err) fails++;
        if (fails) $display("FAILED (%0d)", fails); else $display("PASS");
        $finish;
    end
    initial begin #20ms; $display("FAIL: timeout"); $finish; end
endmodule
