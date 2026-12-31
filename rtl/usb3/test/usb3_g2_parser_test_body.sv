// Usb3G2TxFramer -> Usb3G2RxParser: the framer's words (with random Idle words and word-misaligning
// Idle symbol runs inserted between packets, plus stalls) must come back as the same link commands,
// header packets (CRC good) and payloads (CRC-32 good); corrupted packets must be flagged.
module usb3_g2_parser_test_body #(parameter bit RUN = 0);
    import usb3_g2_pkg::*;
    logic clk = 0, rst = 1;
    always #3.2 clk = ~clk;
    initial if (RUN) begin repeat (600_000) @(posedge clk); $display("stuck: state %0d fill %0d pos %0d qcnt %0d", dut.state, dut.fill, dut.pos_e, dut.q_cnt); $fatal(1, "TIMEOUT"); end

    // ---- framer (reference transmitter)
    logic        lc_valid = 0, lc_ready, hp_valid = 0, hp_ready, hp_dpp = 0, f_valid, f_busy, pop = 1;
    logic [10:0] lc_word = 0, hp_lcw = 0, hp_len = 0;
    logic [95:0] hp_hdr = 0;
    logic        dpp_rd; logic [12:0] dpp_addr; logic [63:0] dpp_data, f_data;
    logic [63:0] ram[256];
    always_ff @(posedge clk) if (dpp_rd) dpp_data <= ram[dpp_addr[8:1]];
    Usb3G2TxFramer txf(.i_clk(clk), .i_rst(rst), .i_enable(1'b1), .i_pop(pop),
        .i_lc_valid(lc_valid), .i_lc_word(lc_word), .o_lc_ready(lc_ready),
        .i_hp_valid(hp_valid), .i_hp_hdr(hp_hdr), .i_hp_lcw(hp_lcw), .i_hp_dpp(hp_dpp), .i_hp_dpp_len(hp_len), .i_hp_dpp_base(13'd0), .o_hp_ready(hp_ready),
        .o_dpp_rd(dpp_rd), .o_dpp_addr(dpp_addr), .i_dpp_data(dpp_data),
        .o_data(f_data), .o_valid(f_valid), .o_busy(f_busy));

    // ---- wire: a symbol queue; Idle runs inserted between packets; 8 symbols per clock to the parser
    logic [7:0] q[$];
    int ins_mode = 0;     // 0 none, 1 odd Idle runs between packets, 2 also random gaps (no word)
    int corrupt = 0;      // corrupt one symbol of the next packet body
    logic        p_valid = 0; logic [63:0] p_data; logic [63:0] p_cls;
    always @(posedge clk) begin
        if (f_valid && pop) begin
            if (f_data == {8{8'h5A}} && !f_busy) begin
                if (ins_mode != 0 && $urandom % 2) repeat ($urandom % 7 + 1) q.push_back(8'h5A);
            end else for (int i = 0; i < 8; i++) q.push_back(f_data[8 * i +: 8]);
        end
        pop <= ins_mode == 2 ? ($urandom % 4 != 0) : 1'b1;
        if (q.size() >= 8 && !(ins_mode == 2 && $urandom % 3 == 0)) begin
            for (int i = 0; i < 8; i++) begin
                logic [7:0] b = q.pop_front();
                if (corrupt > 0) begin corrupt--; if (corrupt == 0) b ^= 8'h01; end
                p_data[8 * i +: 8] = b;
                p_cls[8 * i +: 8] = g2_sym_class(b);
            end
            p_valid <= 1;
        end else p_valid <= 0;
    end

    // ---- parser
    logic lc_v, hp_v, hp_ok, hp_dp, d_start, d_valid, d_end, d_err, ovf;
    logic [10:0] lc_w; logic [95:0] hp_h; logic [15:0] hp_l; logic [63:0] d_data; logic [7:0] d_be;
    Usb3G2RxParser dut(.i_clk(clk), .i_rst(rst), .i_enable(1'b1), .i_valid(p_valid), .i_data(p_data), .i_cls(p_cls),
        .o_lc_valid(lc_v), .o_lc_word(lc_w), .o_hp_valid(hp_v), .o_hp_hdr(hp_h), .o_hp_lcw(hp_l), .o_hp_crc_ok(hp_ok), .o_hp_dp(hp_dp),
        .o_dpp_start(d_start), .o_dpp_valid(d_valid), .o_dpp_data(d_data), .o_dpp_be(d_be), .o_dpp_end(d_end), .o_dpp_err(d_err), .o_overflow(ovf), .o_lc_bad());

    // ---- collected events
    int n_lc = 0, n_hp = 0, n_hp_bad = 0, n_dp = 0, n_start = 0, n_end = 0, n_err = 0, n_ovf = 0;
    logic [10:0] lc_got[$]; logic [95:0] hp_got[$]; logic [7:0] data_got[$];
    always @(posedge clk) begin
        if (lc_v) begin n_lc++; lc_got.push_back(lc_w); end
        if (hp_v) begin n_hp++; if (!hp_ok) n_hp_bad++; if (hp_dp) n_dp++; hp_got.push_back(hp_h); end
        if (d_start) n_start++;
        if (d_valid) for (int i = 0; i < 8; i++) if (d_be[i]) data_got.push_back(d_data[8 * i +: 8]);
        if (d_end) n_end++;
        if (d_err) n_err++;
        if (ovf) n_ovf++;
    end
    int errors = 0;
    task automatic check(string what, int got, int lo, int hi);
        if (got < lo || got > hi) begin errors++; $display("FAIL %s: %0d not in [%0d, %0d]", what, got, lo, hi); end
        else $display("  %s = %0d", what, got);
    endtask
    logic [7:0] data_exp[$]; logic [95:0] hp_exp[$]; logic [10:0] lc_exp[$];
    task automatic send_lc(logic [10:0] w);
        lc_word = w; lc_valid = 1; @(posedge clk); while (!lc_ready) @(posedge clk); lc_valid = 0; lc_exp.push_back(w);
    endtask
    task automatic send_hp(logic [95:0] h, logic [10:0] lcw, logic dp, int len);
        hp_hdr = h; hp_lcw = lcw; hp_dpp = dp; hp_len = len;
        if (dp) for (int i = 0; i < len; i++) begin logic [7:0] x = $urandom; ram[i / 8][8 * (i % 8) +: 8] = x; data_exp.push_back(x); end
        hp_valid = 1; @(posedge clk); while (!hp_ready) @(posedge clk); hp_valid = 0; hp_exp.push_back(h);
    endtask
    function automatic logic [95:0] dph(int len, int seq);
        return {32'h0, 16'(len), 4'h0, 4'd1, 1'b1, 1'b1, 1'b0, 5'(seq), 7'd3, 20'h0, 5'b01000};
    endfunction
    task automatic settle();
        // the parser queues a word only when the three after it have arrived: flush with Idle words (on the wire Idle flows continuously)
        wait (!f_busy); repeat (60) @(posedge clk); while (q.size() >= 8 || p_valid) @(posedge clk);
        repeat (24) q.push_back(8'h5A); repeat (8) @(posedge clk); while (q.size() >= 8 || p_valid) @(posedge clk); repeat (40) @(posedge clk);
    endtask
    task automatic compare_all(string what);
        int bad = 0;
        settle();
        if (lc_got.size() != lc_exp.size()) begin bad++; $display("FAIL %s: %0d link commands, expected %0d", what, lc_got.size(), lc_exp.size()); end
        else for (int i = 0; i < lc_got.size(); i++) if (lc_got[i] !== lc_exp[i]) bad++;
        if (hp_got.size() != hp_exp.size()) begin bad++; $display("FAIL %s: %0d headers, expected %0d", what, hp_got.size(), hp_exp.size()); end
        else for (int i = 0; i < hp_got.size(); i++) if (hp_got[i] !== hp_exp[i]) begin bad++; $display("FAIL %s: header %0d %024x != %024x", what, i, hp_got[i], hp_exp[i]); end
        if (data_got.size() != data_exp.size()) begin bad++; $display("FAIL %s: %0d payload bytes, expected %0d", what, data_got.size(), data_exp.size()); end
        else for (int i = 0; i < data_got.size(); i++) if (data_got[i] !== data_exp[i]) begin if (bad < 5) $display("FAIL %s: byte %0d %02x != %02x", what, i, data_got[i], data_exp[i]); bad++; end
        if (bad) errors++; else $display("  %s: %0d lc, %0d hp, %0d payload bytes OK", what, lc_got.size(), hp_got.size(), data_got.size());
        lc_got.delete(); hp_got.delete(); data_got.delete(); lc_exp.delete(); hp_exp.delete(); data_exp.delete();
    endtask

    initial if (RUN) begin
        repeat (5) @(posedge clk); rst = 0; repeat (5) @(posedge clk);
        send_lc(11'h003); send_lc(11'h082); send_hp(96'h0123456789ABCDEF11223344, 11'h005, 0, 0);
        compare_all("aligned lc/hp");
        check("hp crc bad", n_hp_bad, 0, 0);
        send_hp(dph(0, 1), 11'h001, 1, 0); send_hp(dph(1, 2), 11'h002, 1, 1); send_hp(dph(7, 3), 11'h003, 1, 7);
        send_hp(dph(8, 4), 11'h004, 1, 8); send_hp(dph(9, 5), 11'h005, 1, 9); send_hp(dph(1024, 6), 11'h006, 1, 1024);
        compare_all("aligned DPs");
        check("dpp start", n_start, 6, 6); check("dpp end", n_end, 6, 6); check("dpp err", n_err, 0, 0); check("dp headers", n_dp, 6, 6);
        ins_mode = 1; n_start = 0; n_end = 0;
        for (int k = 0; k < 20; k++) begin send_hp(dph(k * 37 % 1025, k), k, 1, k * 37 % 1025); send_lc(k); if (k % 3 == 0) send_hp(96'hF00000000000000000000000 | k, k, 0, 0); end
        compare_all("misaligned packets");
        check("dpp start", n_start, 20, 20); check("dpp end", n_end, 20, 20); check("dpp err", n_err, 0, 0);
        ins_mode = 2; n_start = 0; n_end = 0;
        for (int k = 0; k < 20; k++) begin send_hp(dph(1024 - k, k), k, 1, 1024 - k); send_lc(k); if (k % 2 == 0) send_hp(96'hF00000000000000000000080 | (k << 8), k, 0, 0); end
        compare_all("misaligned + stalls");
        check("dpp start", n_start, 20, 20); check("dpp end", n_end, 20, 20); check("dpp err", n_err, 0, 0); check("overflow", n_ovf, 0, 0);
        // back-to-back link command pairs (LGOOD_n + LCRD1_x, as a host answers a header) at every word alignment,
        // also right after a header packet and around one
        ins_mode = 1;
        for (int k = 0; k < 64; k++) begin
            send_lc(11'(k % 16)); send_lc(11'h080 + 11'(k % 4));
            if (k % 4 == 1) begin send_hp(96'hA00000000000000000000004 | (k << 8), 11'(k), 0, 0); send_lc(11'(k % 16)); send_lc(11'h084 + 11'(k % 4)); end
            if (k % 4 == 2) begin send_lc(11'h400); send_lc(11'(k % 16)); send_lc(11'h080 + 11'(k % 4)); end
            repeat ($urandom % 3) @(posedge clk);
        end
        compare_all("back-to-back link commands");
        ins_mode = 2;
        for (int k = 0; k < 64; k++) begin send_lc(11'(k % 16)); send_lc(11'h080 + 11'(k % 4)); send_lc(11'h084 + 11'(k % 4)); end
        compare_all("back-to-back link commands + stalls");
        // a corrupted payload byte: CRC-32 fails
        ins_mode = 0; n_err = 0; n_end = 0; corrupt = 30;
        send_hp(dph(64, 1), 11'h001, 1, 64); settle();
        check("corrupt payload: dpp err", n_err, 1, 1); check("corrupt payload: dpp end", n_end, 0, 0);
        lc_got.delete(); hp_got.delete(); data_got.delete(); lc_exp.delete(); hp_exp.delete(); data_exp.delete();
        // a corrupted header byte: CRC-16 fails, the DPP is still tracked
        n_hp_bad = 0; n_err = 0; n_end = 0; corrupt = 6;
        send_hp(dph(64, 2), 11'h002, 1, 64); settle();
        check("corrupt header: hp crc bad", n_hp_bad, 1, 1); check("corrupt header: dpp end", n_end, 1, 1);
        if (errors == 0) $display("usb3_g2_parser: PASS"); else $fatal(1, "usb3_g2_parser: %0d errors", errors);
        $finish;
    end
endmodule
