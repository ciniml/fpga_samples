// Usb3G2TxFramer: link commands, header packets and data packets (several payload lengths)
// with random stalls of the block layer; the symbol stream must equal the packets of 7.2.1
// (HPSTART / DPHSTART, header, CRC-16, LCW, length replica, DPP with CRC-32 and DPPEND) each
// padded with Logical Idle to the word boundary.
module usb3_g2_framer_test_body #(parameter bit RUN = 0);
    import usb3_g2_pkg::*;
    logic clk = 0, rst = 1;
    always #3.2 clk = ~clk;
    initial if (RUN) begin repeat (400_000) @(posedge clk); $display("stuck: state %0d cnt %0d v0 %0d rd_pend %0d rem_rd %0d words %0d remain %0d pop %0d o_valid %0d got %0d exp %0d", dut.state, dut.cnt, dut.v0, dut.rd_pend, dut.rem_rd, dut.words, dut.remain, pop, o_valid, got.size(), exp_q.size()); $fatal(1, "TIMEOUT"); end

    logic        lc_valid = 0, lc_ready, hp_valid = 0, hp_ready, hp_dpp = 0, enable = 0, pop = 0, o_valid, busy;
    logic [10:0] lc_word = 0, hp_lcw = 0, hp_len = 0;
    logic [95:0] hp_hdr = 0;
    logic        dpp_rd; logic [12:0] dpp_addr; logic [63:0] dpp_data, o_data;
    logic [63:0] ram[256];
    always_ff @(posedge clk) if (dpp_rd) dpp_data <= ram[dpp_addr[8:1]];

    Usb3G2TxFramer dut(.i_clk(clk), .i_rst(rst), .i_enable(enable), .i_pop(pop),
        .i_lc_valid(lc_valid), .i_lc_word(lc_word), .o_lc_ready(lc_ready),
        .i_hp_valid(hp_valid), .i_hp_hdr(hp_hdr), .i_hp_lcw(hp_lcw), .i_hp_dpp(hp_dpp), .i_hp_dpp_len(hp_len), .i_hp_dpp_base(13'd0), .o_hp_ready(hp_ready),
        .o_dpp_rd(dpp_rd), .o_dpp_addr(dpp_addr), .i_dpp_data(dpp_data),
        .o_data(o_data), .o_valid(o_valid), .o_busy(busy));

    // reference CRCs as the spec draws them
    function automatic logic [15:0] crc16_spec(logic [7:0] b[$]);
        logic [15:0] r = 16'hFFFF, f;
        for (int i = 0; i < b.size(); i++) for (int j = 0; j < 8; j++) begin logic fb = r[15] ^ b[i][j]; r = {r[14:0], 1'b0} ^ (fb ? 16'h100B : 16'h0); end
        for (int i = 0; i < 16; i++) f[15 - i] = ~r[i];
        return f;
    endfunction
    function automatic logic [31:0] crc32_spec(logic [7:0] b[$]);
        logic [31:0] r = 32'hFFFFFFFF, f;
        for (int i = 0; i < b.size(); i++) for (int j = 0; j < 8; j++) begin logic fb = r[31] ^ b[i][j]; r = {r[30:0], 1'b0} ^ (fb ? 32'h04C11DB7 : 32'h0); end
        for (int i = 0; i < 32; i++) f[31 - i] = ~r[i];
        return f;
    endfunction
    function automatic logic [4:0] crc5_spec(logic [10:0] v);
        logic [4:0] r = 5'h1F, f;
        for (int j = 0; j < 11; j++) begin logic fb = r[4] ^ v[j]; r = {r[3:0], 1'b0} ^ (fb ? 5'h05 : 5'h0); end
        for (int i = 0; i < 5; i++) f[4 - i] = ~r[i];
        return f;
    endfunction

    // collected stream (words the block layer took), all-Idle words dropped
    logic [7:0] got[$];
    logic [7:0] exp_q[$];
    int unsigned seed = 7;
    int stall_mode = 0;   // 0 always pop, 1 random
    always @(posedge clk) begin
        pop <= stall_mode == 0 ? 1'b1 : ($urandom % 3 != 0);
        if (pop && o_valid) begin
            if (o_data != {8{8'h5A}}) for (int i = 0; i < 8; i++) got.push_back(o_data[8 * i +: 8]);
        end
        if (!o_valid && pop && o_data != {8{8'h5A}}) begin $display("FAIL: non-Idle while !o_valid"); errors++; end
        if (!o_valid && pop && dut.started && (dut.cnt != 0 || dut.pkt_active)) begin $display("FAIL: Idle word inside a packet (state %0d cnt %0d)", dut.state, dut.cnt); errors++; end
    end
    int errors = 0;
    task automatic pad8();
        while (exp_q.size() % 8 != 0) exp_q.push_back(8'h5A);
    endtask
    task automatic send_lc(logic [10:0] w);
        logic [15:0] v = {crc5_spec(w), w};
        lc_word = w; lc_valid = 1; @(posedge clk); while (!lc_ready) @(posedge clk); lc_valid = 0;
        exp_q.push_back(8'h4B); exp_q.push_back(8'h4B); exp_q.push_back(8'h4B); exp_q.push_back(8'h36);
        exp_q.push_back(v[7:0]); exp_q.push_back(v[15:8]); exp_q.push_back(v[7:0]); exp_q.push_back(v[15:8]);
    endtask
    task automatic send_hp(logic [95:0] h, logic [10:0] lcw, logic dp, int len);
        logic [7:0] b[$]; logic [15:0] c, v; logic [7:0] d[$]; logic [31:0] c32;
        d.delete(); // (Verilator keeps the queue across calls of the automatic task)
        hp_hdr = h; hp_lcw = lcw; hp_dpp = dp; hp_len = len;
        if (dp) for (int i = 0; i < len; i++) begin
            logic [7:0] x = $urandom; if (x == 8'h5A) x = 8'h5B;
            ram[i / 8][8 * (i % 8) +: 8] = x; d.push_back(x);
        end
        hp_valid = 1; @(posedge clk); while (!hp_ready) @(posedge clk); hp_valid = 0;
        b.delete(); for (int i = 0; i < 12; i++) b.push_back(h[8 * i +: 8]);
        c = crc16_spec(b); v = {crc5_spec(lcw), lcw};
        for (int i = 0; i < 3; i++) exp_q.push_back(dp ? 8'h95 : 8'h9A);
        exp_q.push_back(8'h36);
        for (int i = 0; i < 12; i++) exp_q.push_back(b[i]);
        exp_q.push_back(c[7:0]); exp_q.push_back(c[15:8]); exp_q.push_back(v[7:0]); exp_q.push_back(v[15:8]);
        if (dp) begin
            exp_q.push_back(h[55:48]); exp_q.push_back(h[63:56]); exp_q.push_back(h[55:48]); exp_q.push_back(h[63:56]);
            exp_q.push_back(8'h96); exp_q.push_back(8'h96); exp_q.push_back(8'h96); exp_q.push_back(8'h36);
            for (int i = 0; i < len; i++) exp_q.push_back(d[i]);
            c32 = crc32_spec(d);
            for (int i = 0; i < 4; i++) exp_q.push_back(c32[8 * i +: 8]);
            exp_q.push_back(8'h65); exp_q.push_back(8'h65); exp_q.push_back(8'h65); exp_q.push_back(8'h36);
        end
        pad8();
    endtask
    task automatic compare(string what);
        int n = 0;
        wait (!busy); repeat (20) @(posedge clk);
        if (got.size() != exp_q.size()) begin errors++; $display("FAIL %s: %0d symbols, expected %0d", what, got.size(), exp_q.size()); end
        else for (int i = 0; i < got.size(); i++) if (got[i] !== exp_q[i]) begin
            if (n < 5) $display("FAIL %s: symbol %0d got %02x expected %02x", what, i, got[i], exp_q[i]);
            n++; end
        if (n) errors++;
        if (!errors) $display("  %s: %0d symbols OK", what, got.size());
        got.delete(); exp_q.delete();
    endtask

    function automatic logic [95:0] dph(int len, int seq);
        return {32'h0, 16'(len), 4'h0, 4'd1, 1'b1, 1'b1, 1'b0, 5'(seq), 7'd3, 20'h0, 5'b01000};
    endfunction

    initial if (RUN) begin
        repeat (5) @(posedge clk); rst = 0; repeat (3) @(posedge clk); enable = 1; @(posedge clk);
        send_lc(11'h003); send_lc(11'h082); compare("link commands");
        send_hp(96'h0123456789ABCDEF11223344, 11'h005, 0, 0); compare("header packet");
        send_hp(dph(0, 1), 11'h001, 1, 0); compare("DP len 0");
        send_hp(dph(1, 2), 11'h002, 1, 1); compare("DP len 1");
        send_hp(dph(7, 3), 11'h003, 1, 7); compare("DP len 7");
        send_hp(dph(8, 4), 11'h004, 1, 8); compare("DP len 8");
        send_hp(dph(9, 5), 11'h005, 1, 9); compare("DP len 9");
        for (int l = 10; l <= 40; l++) begin send_hp(dph(l, 5), 11'h005, 1, l); compare($sformatf("DP len %0d", l)); end // (17..32 ran dry with a 48-symbol buffer)
        send_hp(dph(1024, 6), 11'h006, 1, 1024); compare("DP len 1024");
        stall_mode = 1;
        send_hp(dph(1024, 7), 11'h007, 1, 1024); compare("DP len 1024 stalls");
        send_hp(dph(13, 0), 11'h000, 1, 13); send_lc(11'h000); send_hp(96'hFEDCBA9876543210AABBCCDD, 11'h001, 0, 0); compare("back to back, stalls");
        send_hp(dph(100, 1), 11'h001, 1, 100); send_hp(dph(100, 2), 11'h002, 1, 100); compare("two DPs, stalls");
        if (errors == 0) $display("usb3_g2_framer: PASS"); else $fatal(1, "usb3_g2_framer: %0d errors", errors);
        $finish;
    end
endmodule
