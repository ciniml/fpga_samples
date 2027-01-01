// SPDX-License-Identifier: BSL-1.0
// Copyright Kenta Ida 2027.
// Distributed under the Boost Software License, Version 1.0.
//    (See accompanying file LICENSE_1_0.txt or copy at
//          https://www.boost.org/LICENSE_1_0.txt)
// Gen1 over the 10 Gb/s lane (usb3_dualphy.v W16 = 2 with the Gen1 core on uclk): Usb3PhyTx (uclk 125 MHz) ->
// Usb3Afifo -> Usb3G1GearTx (pclk 156.25 MHz, every bit twice) -> the line, delayed by SHIFT line bits ->
// Usb3G1GearRx (pclk as the receive clock) -> Usb3PhyRx -> Usb3PhyEb -> uclk. The bytes that come out must be
// the bytes sent (from some byte on: the symbol / word boundaries are found by the receiver), without decode
// or disparity errors; an odd SHIFT makes the receiver take the other pair phase.
`timescale 1ns/1ps
module usb3_g1_gear_test_body #(parameter bit RUN = 0, parameter int SHIFT = 0);
    logic uclk = 0, pclk = 0, rst = 1;
    always #4.0 uclk = ~uclk;
    always #3.2 pclk = ~pclk;
    initial if (RUN) begin #200us; $fatal(1, "TIMEOUT"); end

    // ---- transmit (uclk): a COM word every 16, else counting bytes
    logic [31:0] td = 0; logic [3:0] tk = 0; int tn = 0;
    byte unsigned sent_b[$]; bit sent_k[$];
    always @(posedge uclk) if (!rst) begin
        tn <= tn + 1;
        if (tn % 16 == 0) begin td <= 32'hBCBCBCBC; tk <= 4'hF; end
        else begin td <= {8'(4*tn+3), 8'(4*tn+2), 8'(4*tn+1), 8'(4*tn)}; tk <= 4'h0; end
    end
    // what Usb3PhyTx encodes this clock (its input, registered inside: recorded as given)
    always @(posedge uclk) if (!rst) for (int i = 0; i < 4; i++) begin sent_b.push_back(td[8*i +: 8]); sent_k.push_back(tk[i]); end
    wire [39:0] txd1; wire drive1, lfps1;
    Usb3PhyTx u_tx(.i_clk(uclk), .i_rst(rst), .i_data(td), .i_k(tk), .i_elecidle(1'b0), .i_detectrx(1'b0),
        .i_power_down(2'd0), .o_txdata(txd1), .o_drive(drive1), .o_lfps(lfps1));
    wire f_rv, f_ready; wire [40:0] f_rdata;
    Usb3Afifo #(.DW(41), .AW(4)) u_f(.i_wclk(uclk), .i_wrst(rst), .i_wv(1'b1), .i_wdata({drive1, txd1}), .o_wfull(),
        .i_rclk(pclk), .i_rrst(rst), .i_ready(f_ready), .o_rv(f_rv), .o_rdata(f_rdata));
    wire [63:0] line; wire gdrive, under;
    Usb3G1GearTx u_gtx(.i_clk(pclk), .i_rst(rst), .i_rv(f_rv), .i_rdata(f_rdata), .o_ready(f_ready),
        .o_txdata(line), .o_drive(gdrive), .o_underrun(under));

    // ---- the line: SHIFT bits late (bit 0 first)
    logic [63:0] lprev = 0;
    always @(posedge pclk) lprev <= line;
    wire [127:0] lcat = {line, lprev};
    wire [63:0] rline = lcat[64 - SHIFT +: 64];

    // ---- receive (pclk as the lane's clock)
    wire [39:0] g40; wire gv, phase;
    Usb3G1GearRx u_grx(.i_clk(pclk), .i_rst(rst), .i_data(rline), .i_valid(1'b1), .o_data(g40), .o_valid(gv), .o_phase(phase));
    wire rxv, locked, whigh; wire [31:0] rxd; wire [3:0] rxk; wire [2:0] rxst;
    Usb3PhyRx u_rx(.i_clk(pclk), .i_rst(rst), .i_rxdata(g40), .i_valid(gv), .i_polarity(1'b0), .i_drop(whigh),
        .o_valid(rxv), .o_data(rxd), .o_k(rxk), .o_status(rxst), .o_locked(locked));
    wire rv1; wire [38:0] rw1;
    Usb3PhyEb u_eb(.i_wclk(pclk), .i_wrst(rst), .i_wv(rxv), .i_wdata({rxst, rxk, rxd}), .o_whigh(whigh),
        .i_rclk(uclk), .i_rrst(rst), .i_run(1'b1), .o_rv(rv1), .o_rdata(rw1));

    // ---- check (uclk)
    int errors = 0, words = 0, bad_st = 0, under_n = 0, matched = 0;
    int base = -1;   // index in sent_b of the next byte expected
    byte unsigned rb[$]; bit rk[$];
    always @(posedge pclk) if (under) under_n++;
    always @(posedge uclk) if (!rst && rv1) begin
        words++;
        if (words > 800) begin   // (after the first phase decision, 256 receive clocks, and the relock after it)
            if (rw1[38:36] == 3'd4 || rw1[38:36] == 3'd7) bad_st++;
            for (int i = 0; i < 4; i++) begin rb.push_back(rw1[8*i +: 8]); rk.push_back(rw1[32 + i]); end
        end
    end

    initial if (RUN) begin
        repeat (5) @(posedge uclk); rst = 0;
        repeat (4000) @(posedge uclk);
        // find the first 16 received bytes in the sent stream (the counting bytes make them unique)
        for (int s = 0; s + 16 < sent_b.size() && base < 0; s++) begin
            bit ok = 1;
            for (int j = 0; j < 16; j++) if (sent_b[s + j] != rb[j] || sent_k[s + j] != rk[j]) begin ok = 0; break; end
            if (ok) base = s;
        end
        if (base < 0) begin $display("FAIL: received bytes not found in the sent stream (shift %0d)", SHIFT); errors++; end
        else begin
            for (int j = 0; j < rb.size() && base + j < sent_b.size(); j++) begin
                if (sent_b[base + j] != rb[j] || sent_k[base + j] != rk[j]) begin
                    if (errors < 5) $display("FAIL: byte %0d: %02x/%0d, sent %02x/%0d", j, rb[j], rk[j], sent_b[base + j], sent_k[base + j]);
                    errors++;
                end else matched++;
            end
        end
        if (bad_st != 0) begin $display("FAIL: %0d words with a decode / disparity error", bad_st); errors++; end
        if (under_n != 0) begin $display("FAIL: %0d transmit underruns", under_n); errors++; end
        if (!locked) begin $display("FAIL: receiver not locked"); errors++; end
        if (phase != (SHIFT % 2)) begin $display("FAIL: pair phase %0d for shift %0d", phase, SHIFT); errors++; end
        if (matched < 4000) begin $display("FAIL: only %0d bytes compared", matched); errors++; end
        if (errors == 0) $display("PASS: shift %0d, %0d bytes, phase %0d", SHIFT, matched, phase);
        else $fatal(1, "%0d errors", errors);
        $finish;
    end
endmodule
