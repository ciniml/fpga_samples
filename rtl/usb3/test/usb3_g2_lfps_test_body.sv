// SPDX-License-Identifier: BSL-1.0
// Copyright Kenta Ida 2026.
// Distributed under the Boost Software License, Version 1.0.
//    (See accompanying file LICENSE_1_0.txt or copy at
//          https://www.boost.org/LICENSE_1_0.txt)
// Usb3G2Lfps loopback test: the transmitter's LFPS drives the receiver's RxElecIdle (inverted)
// and the decoded SCD1 / SCD2 / LBPM events must match what was sent. 125 MHz clock.
`timescale 1ns/1ps
module usb3_g2_lfps_test_body #(parameter bit RUN = 0);
    logic clk = 0, rst = 1;
    always #4 clk = ~clk;
    logic [2:0] mode = 0;
    logic [7:0] lbpm_tx = 8'h04;
    logic lfps, burst_done, scd_done, lbpm_done, present, rx_burst, bit_valid, bit_v, scd1, scd2, lbpm_valid;
    logic [7:0] lbpm_rx;
    Usb3G2Lfps dut(.i_clk(clk), .i_rst(rst), .i_slow(1'b0), .i_rx_elecidle(~lfps), .i_tx_mode(mode), .i_lbpm_tx(lbpm_tx),
        .o_lfps(lfps), .o_tx_burst_done(burst_done), .o_tx_scd_done(scd_done), .o_tx_lbpm_done(lbpm_done),
        .o_rx_present(present), .o_rx_burst(rx_burst), .o_rx_bit_valid(bit_valid), .o_rx_bit(bit_v),
        .o_rx_scd1(scd1), .o_rx_scd2(scd2), .o_rx_lbpm_valid(lbpm_valid), .o_rx_lbpm(lbpm_rx));
    int n_burst = 0, n_scd1 = 0, n_scd2 = 0, n_lbpm = 0, n_lbpm_bad = 0, n_txscd = 0, n_txlbpm = 0, n_bits = 0;
    int errors = 0;
    always @(posedge clk) begin
        if (rx_burst) n_burst++;
        if (scd1) n_scd1++;
        if (scd2) n_scd2++;
        if (bit_valid) n_bits++;
        if (lbpm_valid) begin n_lbpm++; if (lbpm_rx !== lbpm_tx) n_lbpm_bad++; end
        if (scd_done) n_txscd++;
        if (lbpm_done) n_txlbpm++;
    end
    // burst length measurement
    // burst length in ns (8 ns clock)
    longint t_on = 0, len_min = 1_000_000_000, len_max = 0;
    always @(posedge lfps) t_on = $time;
    always @(negedge lfps) if (rst == 0) begin
        if ($time - t_on < len_min) len_min = $time - t_on;
        if ($time - t_on > len_max) len_max = $time - t_on;
    end
    task automatic check(string what, int got, int lo, int hi);
        if (got < lo || got > hi) begin $display("FAIL %s: %0d not in [%0d, %0d]", what, got, lo, hi); errors++; end
        else $display("  %s = %0d", what, got);
    endtask
    initial if (RUN) begin
        repeat (10) @(posedge clk); rst = 0;
        // ---- plain Polling.LFPS: 10 us period, 1 us bursts, no SCD
        mode = 1; #(200us);
        check("plain bursts in 200 us", n_burst, 17, 21);
        check("scd1 during plain", n_scd1, 0, 0);
        check("burst min (ns)", int'(len_min), 900, 1100);
        check("burst max (ns)", int'(len_max), 900, 1100);
        // ---- SCD1: 4 bits = 7.5 * 3 + 12.5 = 35 us per pattern
        mode = 2; n_burst = 0; #(400us);
        check("scd1 patterns tx", n_txscd, 10, 12);
        check("scd1 detected", n_scd1, 8, 12);
        check("scd2 during scd1", n_scd2, 0, 0);
        // ---- SCD2
        mode = 3; n_txscd = 0; n_scd1 = 0; #(400us);
        check("scd2 detected", n_scd2, 7, 11);
        check("scd1 during scd2", n_scd1, 0, 1);   // the switch may form one spurious pattern
        // ---- LBPM 0x04 (PHY Capability Gen 2x1): 10 slots * 2.2 us = 22 us each
        mode = 4; #(300us);
        check("lbpm tx", n_txlbpm, 11, 14);
        check("lbpm rx", n_lbpm, 10, 14);
        check("lbpm rx bad", n_lbpm_bad, 0, 0);
        lbpm_tx = 8'hA5; n_lbpm = 0; n_lbpm_bad = 0; #(100us);
        check("lbpm A5 rx", n_lbpm, 3, 5);
        check("lbpm A5 bad", n_lbpm_bad, 0, 1);   // the message in flight at the change may mix
        // ---- off
        mode = 0; #(30us);
        if (lfps !== 0) begin $display("FAIL lfps not off"); errors++; end
        if (errors == 0) begin $display("usb3_g2_lfps: PASS"); $finish; end
        else $fatal(1, "usb3_g2_lfps: %0d errors", errors);
    end
endmodule
