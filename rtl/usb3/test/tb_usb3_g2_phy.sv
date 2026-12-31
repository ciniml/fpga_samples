// SPDX-License-Identifier: BSL-1.0
// Copyright Kenta Ida 2026.
// Test of the soft USB 3.2 Gen2 PHY datapath (test/run_g2_phy.sh, Verilator --binary):
//  1. Usb3G2PhyTx: words as Usb3G2TxBlock gives them (2-word blocks, 3-word SKP OS, TxDataValid
//     dropped after every 16th block) must leave as the exact bit stream header + data, bit 0 first.
//  2. Usb3G2PhyRx: a random block stream (data blocks, control blocks, SKP OS of 8..40 symbols)
//     after OFS bits of garbage, optionally inverted (undone by RxPolarity), fed 64 bits a clock
//     with random clocks without data, must lock and give back every block word after the lock:
//     start word with the header, the rest of the block, the last SKP word compared in its low half.
`timescale 1ns / 1ps
module tb_usb3_g2_phy;
    parameter int OFS = 37;   // bits of garbage in front of the block stream
    parameter int INV = 0;
    parameter int GAP = 10;   // percent of clocks without input data
    parameter int NBLK = 4000;

    logic clk = 0, rst = 1;
    always #3.2 clk = ~clk;

    // ------------------------------------------------------------------ 1. transmit gearbox
    logic [63:0] t_data; logic [3:0] t_sh; logic t_start, t_dv;
    logic [63:0] t_out; logic t_drive, t_lfps, t_urun;
    Usb3G2PhyTx u_tx (.i_clk(clk), .i_rst(rst), .i_data(t_data), .i_synchead(t_sh), .i_startblock(t_start),
        .i_datavalid(t_dv), .i_elecidle(1'b0), .i_detectrx(1'b0), .i_power_down(2'd0), .i_hdr_rev(1'b0),
        .o_txdata(t_out), .o_drive(t_drive), .o_lfps(t_lfps), .o_underrun(t_urun));

    bit exp_bits[$];
    bit got_bits[$];

    task automatic run_tx();
        int nb = 0, words = 0;
        t_dv = 0; t_start = 0; t_data = 0; t_sh = 0;
        @(posedge clk);
        for (int b = 0; b < 600; b++) begin
            int nw = (b % 41 == 40) ? 3 : 2;   // a SKP OS (24 symbols) now and then
            logic [3:0] h = ($urandom % 2) ? 4'b0011 : 4'b1100;
            for (int w = 0; w < nw; w++) begin
                logic [63:0] d = {$urandom, $urandom};
                t_dv <= 1; t_start <= w == 0; t_sh <= h; t_data <= d;
                if (w == 0) for (int i = 0; i < 4; i++) exp_bits.push_back(h[i]);
                for (int i = 0; i < 64; i++) exp_bits.push_back(d[i]);
                @(posedge clk);
                if (t_urun) $fatal(1, "tx underrun at block %0d", b);
            end
            nb++;
            if (nb == 16) begin nb = 0; t_dv <= 0; t_start <= 0; @(posedge clk); end
        end
        t_dv <= 0;
        repeat (3) @(posedge clk);
    endtask

    // capture the transmit output from the first clock with data on
    logic t_run = 0;
    always @(posedge clk) begin
        if (t_dv) t_run <= 1;
        if (t_run && got_bits.size() < 200000) for (int i = 0; i < 64; i++) got_bits.push_back(t_out[i]);
    end

    // ------------------------------------------------------------------ 2. receive alignment
    logic [63:0] r_in = 0; logic r_v = 0;
    logic r_ov, r_os, r_lk; logic [63:0] r_od; logic [3:0] r_osh; logic [7:0] r_slips;
    logic rrst = 1;
    Usb3G2PhyRx u_rx (.i_clk(clk), .i_rst(rrst), .i_rxdata(r_in), .i_valid(r_v), .i_polarity(INV[0]), .i_hdr_rev(1'b0),
        .o_valid(r_ov), .o_data(r_od), .o_synchead(r_osh), .o_start(r_os), .o_locked(r_lk), .o_slips(r_slips), .o_overruns());

    // expected words: {start, header, data, half}
    typedef struct { bit st; logic [3:0] sh; logic [63:0] d; bit half; } word_t;
    word_t ew[$];
    word_t gw[$];
    bit rx_bits[$];

    task automatic make_stream();
        for (int i = 0; i < OFS; i++) rx_bits.push_back($urandom % 2);
        for (int b = 0; b < NBLK; b++) begin
            int kind = $urandom % 20;   // 0..13 data, 14..18 control, 19 SKP (links send one in 40)
            logic [7:0] sym[$];
            logic [3:0] h;
            sym = {};
            if (kind < 19) begin
                h = kind < 14 ? 4'b0011 : 4'b1100;
                for (int i = 0; i < 16; i++) sym.push_back($urandom);
                if (h == 4'b1100 && sym[0] == 8'hCC) sym[0] = 8'h1E;
            end else begin
                int n = 4 * (1 + $urandom % 8);   // 4..32 SKP symbols
                h = 4'b1100;
                for (int i = 0; i < n; i++) sym.push_back(8'hCC);
                sym.push_back(8'h33);
                for (int i = 0; i < 3; i++) sym.push_back($urandom);
            end
            for (int i = 0; i < 4; i++) rx_bits.push_back(h[i]);
            foreach (sym[i]) for (int j = 0; j < 8; j++) rx_bits.push_back(sym[i][j]);
            for (int w = 0; w * 8 < sym.size(); w++) begin
                word_t e;
                e.st = w == 0; e.sh = h; e.d = 0; e.half = (w * 8 + 4 == sym.size());
                for (int i = 0; i < 8 && w * 8 + i < sym.size(); i++) e.d[i * 8 +: 8] = sym[w * 8 + i];
                ew.push_back(e);
            end
        end
    endtask

    always @(posedge clk) if (r_ov) begin
        word_t g; g.st = r_os; g.sh = r_osh; g.d = r_od; g.half = 0;
        gw.push_back(g);
    end

    task automatic run_rx();
        int pos = 0;
        rrst = 1; repeat (4) @(posedge clk); rrst <= 0;
        while (pos + 64 <= rx_bits.size()) begin
            if ($urandom % 100 < GAP) begin
                r_v <= 0; r_in <= {$urandom, $urandom};
            end else begin
                logic [63:0] x;
                for (int i = 0; i < 64; i++) x[i] = rx_bits[pos + i] ^ INV[0];
                pos += 64;
                r_v <= 1; r_in <= x;
            end
            @(posedge clk);
        end
        r_v <= 0;
        repeat (20) @(posedge clk);
    endtask

    task automatic check_rx();
        int k = -1, n = 0;
        if (gw.size() == 0) $fatal(1, "rx: no words (locked=%0d slips=%0d)", r_lk, r_slips);
        // the first start word out (not a SKP OS: those are all alike): find it in the expected list
        for (int i = 0; i < gw.size() && k < 0; i++) if (gw[i].st && gw[i].d[7:0] != 8'hCC) begin
            for (int j = 0; j < ew.size(); j++)
                if (ew[j].st && ew[j].sh == gw[i].sh && ew[j].d == gw[i].d) begin k = j; break; end
            if (k < 0) $fatal(1, "rx: first start word %h/%b not in the stream", gw[i].d, gw[i].sh);
            gw = gw[i:$];
        end
        for (int i = 0; i < gw.size(); i++) begin
            word_t e = ew[k + i], g = gw[i];
            logic [63:0] m = e.half ? 64'h00000000FFFFFFFF : '1;
            if (g.st != e.st || (e.st && g.sh != e.sh) || ((g.d ^ e.d) & m) != 0) begin
                for (int q = (i > 8 ? i - 8 : 0); q <= i; q++)
                    $display("  %0d: got st%0d %b %h / want st%0d %b %h half%0d", q, gw[q].st, gw[q].sh, gw[q].d, ew[k+q].st, ew[k+q].sh, ew[k+q].d, ew[k+q].half);
                $fatal(1, "rx word %0d (block word %0d): got st%0d %b %h, want st%0d %b %h", i, k + i, g.st, g.sh, g.d, e.st, e.sh, e.d);
            end
            n++;
        end
        if (k + n < ew.size() - 8) $fatal(1, "rx: only %0d of %0d words after word %0d", n, ew.size() - k, k);
        $display("rx OFS=%0d INV=%0d GAP=%0d: locked after %0d of %0d words, %0d words checked, bit phase steps %0d",
            OFS, INV, GAP, k, ew.size(), n, r_slips);
    endtask

    initial begin
        repeat (4) @(posedge clk);
        rst <= 0;
        run_tx();
        for (int i = 0; i < exp_bits.size(); i++)
            if (got_bits[i] != exp_bits[i]) $fatal(1, "tx bit %0d: got %0d want %0d", i, got_bits[i], exp_bits[i]);
        $display("tx: %0d bits as expected", exp_bits.size());
        make_stream();
        run_rx();
        check_rx();
        $display("PASS");
        $finish;
    end
endmodule
