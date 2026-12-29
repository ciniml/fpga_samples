// SPDX-License-Identifier: BSL-1.0
// Copyright Kenta Ida 2026.
// Ddr3x4Ctrl + ddr3x4_model: init, read calibration (per-bit slot select, like the board will need),
// MPR read, sequential write / read streams (bandwidth), random mixed requests with byte masks.
`timescale 1ns/1ps
module tb;
    parameter int RD_DELAY = 3;      // model: extra read delay (slots)
    parameter int SKEW     = 1;      // model: per-bit extra delay 0..3 slots (pattern)
    parameter int ODT_EN   = 1;
    parameter int CK_ODD   = 1;
    parameter int CMD_2T   = 0;
    parameter int TWEAK    = 0;      // i_tweak
    localparam int ADDR_BITS = 24;

    logic clk = 0, rst = 1;
    always #4.942 clk = ~clk;        // 101.2 MHz

    logic req_valid = 0, req_we = 0;
    logic [ADDR_BITS-1:0] req_addr = 0;
    logic [127:0] req_wdata = 0;
    logic [15:0] req_wmask = 0;
    wire req_ready, rd_valid;
    wire [127:0] rd_data;
    logic mrs_valid = 0;
    logic [2:0] mrs_ba = 0;
    logic [13:0] mrs_a = 0;
    wire mrs_ready;
    logic [4:0] rd_lat = 5'd8;
    logic [79:0] rd_sel = '0;
    wire init_done, mpr_mode;
    wire [15:0] ref_cnt_c;

    wire reset_n, cke, odt;
    wire [3:0] cs_n, ras_n, cas_n, we_n;
    wire [11:0] ba; wire [55:0] a;
    wire [127:0] dq_out, dq_in; wire [3:0] dq_oe, dqs_oe; wire [15:0] dm_out; wire [7:0] dqs_out;

    Ddr3x4Ctrl #(.CK_ODD(CK_ODD), .CMD_2T(CMD_2T), .T_RESET_PS(2_000_000), .T_CKE_PS(5_000_000)) dut (
        .i_clk(clk), .i_rst(rst),
        .i_req_valid(req_valid), .o_req_ready(req_ready), .i_req_we(req_we), .i_req_addr(req_addr),
        .i_req_wdata(req_wdata), .i_req_wmask(req_wmask), .o_rd_valid(rd_valid), .o_rd_data(rd_data),
        .i_mrs_valid(mrs_valid), .o_mrs_ready(mrs_ready), .i_mrs_ba(mrs_ba), .i_mrs_a(mrs_a),
        .i_rd_lat(rd_lat), .i_rd_sel(rd_sel), .i_wr_dq_ofs(3'd2), .i_wr_dqs_ofs(3'd2), .i_odt_en(ODT_EN[0]), .i_tweak(2'(TWEAK)),
        .o_init_done(init_done), .o_mpr_mode(mpr_mode), .o_ref_count(ref_cnt_c),
        .o_reset_n(reset_n), .o_cke(cke), .o_odt(odt), .o_cs_n(cs_n), .o_ras_n(ras_n), .o_cas_n(cas_n),
        .o_we_n(we_n), .o_ba(ba), .o_a(a), .o_dq_out(dq_out), .o_dq_oe(dq_oe), .o_dm_out(dm_out),
        .o_dqs_out(dqs_out), .o_dqs_oe(dqs_oe), .i_dq_in(dq_in));

    logic [31:0] skew;
    initial for (int i = 0; i < 16; i++) skew[2*i +: 2] = SKEW ? 2'((i * 7 + 1) % 3) : 2'd0;
    int m_err, m_ref, m_wr, m_rd; wire m_init;
    ddr3x4_model #(.CK_ODD(CK_ODD), .T_RESET_PS(2_000_000), .T_CKE_PS(5_000_000)) model (
        .clk(clk), .rst(rst), .rd_delay_slots(3'(RD_DELAY)), .rd_skew(skew), .odt_chk(ODT_EN[0]),
        .reset_n(reset_n), .cke(cke), .odt(odt), .cs_n(cs_n), .ras_n(ras_n), .cas_n(cas_n), .we_n(we_n),
        .ba(ba), .a(a), .dq_out(dq_out), .dq_oe(dq_oe), .dm_out(dm_out), .dqs_out(dqs_out), .dqs_oe(dqs_oe),
        .dq_in(dq_in), .errors(m_err), .ref_count(m_ref), .wr_bursts(m_wr), .rd_bursts(m_rd), .init_done(m_init));

    // ---- read data collection ----
    logic [127:0] rq [$];
    always @(posedge clk) if (rd_valid) rq.push_back(rd_data);

    int fails = 0;
    logic rnd_on = 0;
    logic [127:0] exp_data [$];
    task automatic fail(input string m);
        fails++;
        $display("FAIL: %s", m);
    endtask

    task automatic req(input logic we, input logic [ADDR_BITS-1:0] ad, input logic [127:0] d, input logic [15:0] m);
        req_valid <= 1; req_we <= we; req_addr <= ad; req_wdata <= d; req_wmask <= m;
        do @(posedge clk); while (!req_ready);
        req_valid <= 0;
    endtask

    task automatic mrs(input logic [2:0] b, input logic [13:0] v);
        mrs_valid <= 1; mrs_ba <= b; mrs_a <= v;
        do @(posedge clk); while (!mrs_ready);
        mrs_valid <= 0;
        repeat (20) @(posedge clk);
    endtask

    task automatic drain(input int n);
        int t = 0;
        while (rq.size() < n && t < 2000) begin @(posedge clk); t++; end
    endtask

    function automatic logic [127:0] rnd128();
        return {$urandom, $urandom, $urandom, $urandom};
    endfunction

    // shadow memory for the random test
    logic [127:0] shadow [int];

    logic [127:0] cal_pat [4];
    initial begin
        int found, t0, t1, n;
        logic [15:0] got;
        repeat (10) @(posedge clk);
        rst <= 0;
        wait (init_done);
        repeat (10) @(posedge clk);
        $display("init done at %0t, model init %0d", $time, m_init);

        // ---- read calibration: 4 bursts, per bit the first slot select that matches all 32 beats ----
        for (int i = 0; i < 4; i++) begin cal_pat[i] = rnd128(); req(1, 24'h00FF00 + i, cal_pat[i], 16'h0); end
        repeat (10) @(posedge clk);
        found = 0;
        for (int lat = 1; lat < 24 && found != 16'hFFFF; lat++) begin
            for (int s = 0; s <= 16 && found != 16'hFFFF; s++) begin
                logic [15:0] ok;
                rd_lat = 5'(lat);
                for (int i = 0; i < 16; i++) if (!found[i]) rd_sel[5*i +: 5] = 5'(s);
                rq.delete();
                for (int i = 0; i < 4; i++) req(0, 24'h00FF00 + i, 0, 0);
                drain(4);
                repeat (2) @(posedge clk);
                ok = 16'hFFFF;
                if (rq.size() != 4) ok = 0;
                else for (int i = 0; i < 4; i++) for (int b = 0; b < 8; b++)
                    ok &= ~(rq[i][16*b +: 16] ^ cal_pat[i][16*b +: 16]);
                found |= ok;
            end
            if (found == 16'hFFFF) $display("calibrated: lat %0d sel %h", rd_lat, rd_sel);
            else found = 0;     // all bits with one latency
        end
        if (found != 16'hFFFF) begin fail("read calibration"); $finish; end

        // ---- MPR ----
        mrs(3'd3, 14'h0004);
        if (!mpr_mode) fail("MPR mode not entered");
        rq.delete();
        req(0, 0, 0, 0); req(0, 0, 0, 0);
        drain(2);
        foreach (rq[i]) for (int b = 0; b < 8; b++) if (rq[i][16*b +: 16] != {16{b[0]}}) fail($sformatf("MPR beat %0d = %h", b, rq[i][16*b +: 16]));
        mrs(3'd3, 14'h0000);
        if (mpr_mode) fail("MPR mode not left");

        // ---- sequential write stream (bandwidth) ----
        n = 4096;
        begin
            logic [127:0] d [];
            d = new[n];
            foreach (d[i]) d[i] = rnd128();
            @(posedge clk);
            t0 = $time;
            req_valid <= 1; req_we <= 1;
            for (int i = 0; i < n; i++) begin
                req_addr <= 24'h100000 + i; req_wdata <= d[i]; req_wmask <= 0;
                do @(posedge clk); while (!req_ready);
            end
            req_valid <= 0;
            t1 = $time;
            $display("write %0d bursts: %0.3f bursts/pclk (%0.0f MB/s at 101.2 MHz)", n, real'(n) / ((t1 - t0) / 9.884),
                     real'(n) / ((t1 - t0) / 9.884) * 16 * 101.2);
            if (real'(n) / ((t1 - t0) / 9.884) < 0.95) fail("write stream below 95 %");
            repeat (10) @(posedge clk);
            rq.delete();
            t0 = $time;
            req_valid <= 1; req_we <= 0;
            for (int i = 0; i < n; i++) begin
                req_addr <= 24'h100000 + i;
                do @(posedge clk); while (!req_ready);
            end
            req_valid <= 0;
            t1 = $time;
            $display("read  %0d bursts: %0.3f bursts/pclk", n, real'(n) / ((t1 - t0) / 9.884));
            if (real'(n) / ((t1 - t0) / 9.884) < 0.95) fail("read stream below 95 %");
            drain(n);
            if (rq.size() != n) fail($sformatf("read stream: %0d of %0d", rq.size(), n));
            for (int i = 0; i < rq.size(); i++) if (rq[i] != d[i]) begin
                fail($sformatf("read stream burst %0d: %h != %h", i, rq[i], d[i]));
                break;
            end
        end

        // ---- random mixed requests with masks ----
        begin
            int nr = 0, exp_q [$];
            rq.delete();
            rnd_on = 1;
            for (int i = 0; i < 3000; i++) begin
                int ad = ($urandom % 64) * 128 + ($urandom % 3) * 127 + ($urandom % 2) * 24'h40000 + ($urandom % 4);
                if ($urandom % 2) begin
                    logic [127:0] d = rnd128();
                    logic [15:0] m = ($urandom % 4 == 0) ? 16'($urandom) : 16'h0;
                    logic [127:0] o = shadow.exists(ad) ? shadow[ad] : 'x;
                    for (int k = 0; k < 16; k++) if (!m[k]) o[8*k +: 8] = d[8*k +: 8];
                    if (!shadow.exists(ad) && m != 0) m = 0;   // keep the shadow defined
                    if (m == 0) o = d;
                    shadow[ad] = o;
                    req(1, ad[23:0], d, m);
                end else if (shadow.exists(ad)) begin
                    exp_q.push_back(ad);
                    req(0, ad[23:0], 0, 0);
                    nr++;
                end
            end
            drain(nr);
            if (rq.size() != nr) fail($sformatf("random: %0d of %0d reads", rq.size(), nr));
            else for (int i = 0; i < nr; i++) if (rq[i] !== exp_data[i]) begin
                fail($sformatf("random read %0d (addr %h): %h", i, exp_q[i], rq[i]));
                break;
            end
        end

        // ---- RDA soon after ACT (the auto precharge waits for tRAS), then ACT of another row in the bank ----
        begin
            int nr = 0;
            rq.delete(); exp_data.delete();
            rnd_on = 1;
            for (int k = 0; k < 64; k++) begin
                int b = k % 8, r = 100 + 2 * k;
                int a0 = (r << 10) | (b << 7) | 127, a1 = ((r + 1) << 10) | (b << 7) | (k % 3), a2 = ((r + 1) << 10) | (b << 7) | 127;
                logic [127:0] d0 = rnd128(), d1 = rnd128(), d2 = rnd128();
                int a3 = ((r + 50) << 10) | (b << 7);
                logic [127:0] d3 = rnd128();
                shadow[a0] = d0; shadow[a1] = d1; shadow[a2] = d2; shadow[a3] = d3;
                req(1, a0[23:0], d0, 0); req(1, a1[23:0], d1, 0); req(1, a2[23:0], d2, 0); req(1, a3[23:0], d3, 0);
                repeat (20) @(posedge clk);
                // a row elsewhere in the bank first, so that the reads re-open these rows
                req(0, a3[23:0], 0, 0); nr++;
                req(0, a0[23:0], 0, 0); req(0, a1[23:0], 0, 0); req(0, a2[23:0], 0, 0); req(0, a0[23:0], 0, 0);
                nr += 4;
            end
            rnd_on = 0;
            drain(nr);
            if (rq.size() != nr) fail($sformatf("RDA: %0d of %0d reads", rq.size(), nr));
            else for (int i = 0; i < nr; i++) if (rq[i] !== exp_data[i] && exp_data[i] !== 'x) begin
                fail($sformatf("RDA read %0d: %h exp %h", i, rq[i], exp_data[i]));
                break;
            end
            $display("RDA after ACT: %0d reads, model errors so far %0d", nr, m_err);
        end

        // ---- LA-like rings: runs of writes at wp and reads at rp (behind it), bank bits XORed
        // with the top address bits (LaDdrBuf SWIZZLE), across many rows ----
        begin
            int nr = 0, wp = 24'h0FF0, rp = 24'h0FF0, nla = 0;
            rq.delete(); exp_data.delete(); shadow.delete();
            rnd_on = 1;
            while (nla < 60000) begin
                int len = 1 + $urandom % 32;
                if (($urandom % 2) && wp - rp < 4000) begin
                    for (int i = 0; i < len; i++) begin
                        logic [23:0] ad = 24'(wp); logic [127:0] d = rnd128();
                        ad[9:7] = ad[9:7] ^ ad[23:21];
                        shadow[int'(ad)] = d;
                        req_valid <= 1; req_we <= 1; req_addr <= ad; req_wdata <= d; req_wmask <= 0;
                        do @(posedge clk); while (!req_ready);
                        wp++; nla++;
                    end
                    req_valid <= 0;
                end else begin
                    for (int i = 0; i < len && rp < wp; i++) begin
                        logic [23:0] ad = 24'(rp);
                        ad[9:7] = ad[9:7] ^ ad[23:21];
                        req_valid <= 1; req_we <= 0; req_addr <= ad;
                        do @(posedge clk); while (!req_ready);
                        rp++; nr++; nla++;
                    end
                    req_valid <= 0;
                end
                if ($urandom % 8 == 0) repeat ($urandom % 4) @(posedge clk);
            end
            rnd_on = 0;
            drain(nr);
            begin
                int bad = 0;
                if (rq.size() != nr) fail($sformatf("LA rings: %0d of %0d reads", rq.size(), nr));
                for (int i = 0; i < rq.size(); i++) if (rq[i] !== exp_data[i]) begin
                    if (bad < 5) $display("LA rings read %0d: %h exp %h", i, rq[i], exp_data[i]);
                    bad++;
                end
                $display("LA rings: %0d reads, %0d bad", nr, bad);
                if (bad) fail("LA rings");
            end
        end

        repeat (2000) @(posedge clk);
        $display("model: errors %0d, refreshes %0d (ctrl %0d), %0d writes %0d reads", m_err, m_ref, ref_cnt_c, m_wr, m_rd);
        if (m_err != 0) fail("model errors");
        if (fails == 0) $display("PASS");
        else $display("FAILED (%0d)", fails);
        $finish;
    end

    // expected read data: the shadow at the time of the read (record it at request time)
    always @(posedge clk) if (rnd_on && req_valid && req_ready && !req_we)
        exp_data.push_back(shadow.exists(int'(req_addr)) ? shadow[int'(req_addr)] : 'x);

    initial begin
        #50ms;
        $display("FAIL: timeout");
        $finish;
    end
endmodule
