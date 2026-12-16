// SPDX-License-Identifier: BSL-1.0
// Copyright Kenta Ida 2026.
// Distributed under the Boost Software License, Version 1.0.
//    (See accompanying file LICENSE_1_0.txt or copy at
//          https://www.boost.org/LICENSE_1_0.txt)
// Usb3G2TxBlock -> Usb3G2RxBlock loopback: training sets, SYNC / SKP insertion, the TxDataValid
// gap cadence, SDS and the data stream must come out of the receiver as they went in.
`timescale 1ns/1ps
module usb3_g2_block_test_body #(parameter bit RUN = 0);
    import usb3_g2_pkg::*;
    logic clk = 0, rst = 1;
    always #3.2 clk = ~clk;
    logic [2:0] mode = 0;
    logic [7:0] ts_cfg = 8'h00;
    logic [63:0] fr_data, tx_data, rx_data, rx_cls;
    logic [3:0] tx_sync;
    logic tx_start, tx_dv, pop, ts_done, sds_done, in_data;
    logic rx_valid, rx_ts_valid, rx_sync, rx_skp, rx_sds, rx_bad;
    logic [1:0] rx_ts_type;
    logic [7:0] rx_ts_cfg;
    Usb3G2TxBlock tx(.i_clk(clk), .i_rst(rst), .i_mode(mode), .i_ts_cfg(ts_cfg), .i_data(fr_data), .o_data_pop(pop),
        .o_tx_data(tx_data), .o_tx_synchead(tx_sync), .o_tx_startblock(tx_start), .o_tx_datavalid(tx_dv),
        .o_ts_done(ts_done), .o_sds_done(sds_done), .o_in_data(in_data));
    Usb3G2RxBlock rx(.i_clk(clk), .i_rst(rst), .i_enable(1'b1), .i_rx_data(tx_data), .i_rx_synchead(tx_sync),
        .i_rx_startblock(tx_start), .i_rx_datavalid(tx_dv), .o_valid(rx_valid), .o_data(rx_data), .o_cls(rx_cls),
        .o_ts_valid(rx_ts_valid), .o_ts_type(rx_ts_type), .o_ts_cfg(rx_ts_cfg), .o_sync(rx_sync), .o_skp(rx_skp),
        .o_sds(rx_sds), .o_bad(rx_bad));
    // framer model: a counter pattern, idle otherwise
    logic [31:0] seq_tx = 0, seq_rx = 0;
    assign fr_data = {seq_tx + 1, seq_tx};
    always @(posedge clk) if (pop) seq_tx <= seq_tx + 2;
    int n_ts = 0, n_ts1 = 0, n_tseq = 0, n_ts2 = 0, n_sync = 0, n_skp = 0, n_sds = 0, n_data = 0, n_bad = 0, n_gap = 0, n_blocks = 0, n_data_bad = 0, n_cfg_bad = 0;
    int gap_blocks = -1, gap_bad = 0, errors = 0;
    always @(posedge clk) if (!rst) begin
        if (rx_ts_valid) begin n_ts++; case (rx_ts_type) 0: n_tseq++; 1: n_ts1++; 2: n_ts2++; endcase
            if (rx_ts_type != 0 && rx_ts_cfg !== ts_cfg) begin n_cfg_bad++; if (n_cfg_bad <= 4) $display("  cfg mismatch: got %02x exp %02x (type %0d, t=%0t)", rx_ts_cfg, ts_cfg, rx_ts_type, $time); end end
        if (rx_sync) n_sync++;
        if (rx_skp) n_skp++;
        if (rx_sds) n_sds++;
        if (rx_bad) n_bad++;
        if (rx_valid) begin n_data++; if (rx_data !== {seq_rx + 1, seq_rx}) n_data_bad++; seq_rx <= seq_rx + 2; end
        if (tx_start && tx_dv) n_blocks++;
        if (!tx_dv) begin n_gap++; if (gap_blocks >= 0 && gap_blocks != 16) gap_bad++; gap_blocks = 0; end
        else if (tx_start && gap_blocks >= 0) gap_blocks++;
    end
    task automatic check(string what, int got, int lo, int hi);
        if (got < lo || got > hi) begin $display("FAIL %s: %0d not in [%0d, %0d]", what, got, lo, hi); errors++; end
        else $display("  %s = %0d", what, got);
    endtask
    initial if (RUN) begin
        repeat (5) @(posedge clk); rst = 0; repeat (3) @(posedge clk);
        gap_blocks = 0;
        // ---- 200 TS1 blocks: SYNC every 32, SKP every 40 blocks, a gap every 16 blocks
        mode = 2; ts_cfg = 8'h00;
        repeat (200) @(posedge ts_done);
        repeat (6) @(posedge clk);
        check("ts1", n_ts1, 200, 201);
        check("tseq/ts2 during ts1", n_tseq + n_ts2, 0, 0);
        check("sync during 200 ts1", n_sync, 5, 6);
        check("skp during 200 ts1", n_skp, 4, 6);
        check("gaps", n_gap, 12, 14);
        check("gap spacing errors", gap_bad, 0, 0);
        check("bad blocks", n_bad, 0, 0);
        // ---- TS2 with a cfg byte
        mode = 3; ts_cfg = 8'h5A;
        repeat (40) @(posedge ts_done); repeat (6) @(posedge clk);
        check("ts2", n_ts2, 39, 41);
        check("cfg mismatches", n_cfg_bad, 0, 2);   // the TS1 in flight (two pipeline stages) still carry the old cfg
        // ---- TSEQ
        mode = 1; ts_cfg = 8'h00;
        repeat (50) @(posedge ts_done); repeat (6) @(posedge clk);
        check("tseq", n_tseq, 49, 51);
        // ---- data stream: SDS then data blocks
        mode = 4;
        repeat (300) @(posedge clk);
        check("sds", n_sds, 1, 1);
        check("data words", n_data, 200, 290);
        check("data mismatches", n_data_bad, 0, 0);
        check("bad blocks (total)", n_bad, 0, 0);
        check("gap spacing errors (total)", gap_bad, 0, 0);
        mode = 0; repeat (10) @(posedge clk);
        if (errors == 0) begin $display("usb3_g2_block: PASS"); $finish; end
        else $fatal(1, "usb3_g2_block: %0d errors", errors);
    end
endmodule
