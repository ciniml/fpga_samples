// SPDX-License-Identifier: BSL-1.0
// Copyright Kenta Ida 2026.
// (acts only with RUN = 1; ends with $finish on success, $fatal on failure)
// LaCore end to end: registers -> capture -> host stream, checked sample by sample against a model
// of the test patterns (PRBS15 / PRBS17 with the test clock) and of pin patterns driven here.
`timescale 1ns/1ps
// NG = 4: groups C / D too (test patterns: PRBS15 / PRBS17 inverted), the 2-group cases first, then 4-group ones.
// DDR = 1: the group streams through LaDdrBuf and a memory model (random ready, fixed read latency),
// 2^ABITS bursts (small: the rings wrap and fill).
module la_core_test_body #(parameter RUN = 0, parameter NG = 2, parameter DDR = 0, parameter ABITS = 9, parameter W2 = 0) ();
    localparam NEVB = 1 + NG / 2;
    logic uclk = 0, sclk = 0, urst = 1, srst = 1;
    always #4 uclk = ~uclk;           // 125 MHz
    always #5 sclk = ~sclk;           // 100 MHz

    logic reg_wr = 0; logic [7:0] reg_addr = 0; logic [15:0] reg_wdata = 0; logic [31:0] reg_rdata;
    logic tvalid, tlast, tready = 0, two; logic [31:0] tdata, tdata_hi;
    logic pwm, active;
    logic [63:0] raw[4]; logic [7:0] ck[4];
    initial for (int g = 0; g < 4; g++) begin raw[g] = 0; ck[g] = 0; end
    logic [NG-1:0][63:0] raw_p; logic [NG-1:0][7:0] ck_p;
    always_comb for (int g = 0; g < NG; g++) begin raw_p[g] = raw[g]; ck_p[g] = ck[g]; end

    // memory model (dclk ~101 MHz): ready ~85 % with refresh-like gaps, reads back RLAT clocks later
    localparam RLAT = 11;
    logic dclk = 0, drst = 1;
    always #4.942 dclk = ~dclk;
    logic mreq_valid, mreq_ready = 0, mreq_we, mrd_valid = 0, mem_en; logic [ABITS-1:0] mreq_addr;
    logic [127:0] mreq_wdata, mrd_data = 0;
    logic [127:0] mem [0:(1 << ABITS) - 1];
    logic [127:0] rpipe [RLAT]; logic rpv [RLAT];
    initial for (int i = 0; i < RLAT; i++) rpv[i] = 0;
    int gap = 0; longint mwr = 0, mrd = 0;
    always @(posedge dclk) begin
        if (mreq_valid && mreq_ready) begin
            if (mreq_we) begin mem[mreq_addr] <= mreq_wdata; mwr++; end
            else mrd++;
        end
        for (int i = RLAT - 1; i > 0; i--) begin rpipe[i] <= rpipe[i - 1]; rpv[i] <= rpv[i - 1]; end
        rpv[0] <= mreq_valid && mreq_ready && !mreq_we;
        rpipe[0] <= mem[mreq_addr];
        // (while the memory is not the LA's, the controller's own reads come back too: BIST / calibration)
        mrd_valid <= rpv[RLAT - 1] || (!mem_en && ($urandom % 8) == 0); mrd_data <= rpipe[RLAT - 1];
        if (gap) gap--; else if (($urandom % 400) == 0) gap = 16;
        mreq_ready <= mem_en && !gap && (($urandom % 100) < 85);
    end

    LaCore #(.NG(NG), .FIFO_AW(6), .BLK(16), .TIMEOUT(300), .DDR(DDR), .ABITS(ABITS), .SWIZZLE(0), .W2(W2)) dut (
        .i_uclk(uclk), .i_urst(urst), .i_reg_wr(reg_wr), .i_reg_addr(reg_addr), .i_reg_wdata(reg_wdata),
        .o_reg_rdata(reg_rdata), .o_tvalid(tvalid), .o_tdata(tdata), .o_tdata_hi(tdata_hi), .o_two(two), .o_tlast(tlast), .i_tready(tready),
        .o_pwm(pwm), .o_active(active), .i_salive(1'b1),
        .i_sclk(sclk), .i_srst(srst), .i_raw(raw_p), .i_ck(ck_p),
        .i_dclk(dclk), .i_drst(drst), .i_mready(1'b1), .o_mreq_valid(mreq_valid), .i_mreq_ready(mreq_ready),
        .o_mreq_we(mreq_we), .o_mreq_addr(mreq_addr), .o_mreq_wdata(mreq_wdata), .i_mrd_valid(mrd_valid),
        .i_mrd_data(mrd_data), .o_mem_en(mem_en));

    int errors = 0;
    string stage = "";
    task automatic fail(string m);
        errors++;
        $display("FAIL [%s] %s", stage, m);
    endtask

    // ---------------------------------------------------------------- host side
    task automatic wr(input [7:0] a, input [15:0] d);
        @(posedge uclk); reg_wr <= 1; reg_addr <= a; reg_wdata <= d;
        @(posedge uclk); reg_wr <= 0;
    endtask
    task automatic rd(input [7:0] a, output [31:0] d);
        @(posedge uclk); reg_addr <= a; @(posedge uclk); #1 d = reg_rdata;
    endtask

    // stream sink with random backpressure (ready_pct %)
    int ready_pct = 100;
    string dumpdir = ""; int ncap = 0;
    initial void'($value$plusargs("dump=%s", dumpdir));
    logic [31:0] rxq[$];
    always @(posedge uclk) begin
        if (tvalid && tready) begin rxq.push_back(tdata); if (W2 && two) rxq.push_back(tdata_hi); end
        tready <= ($urandom % 100) < ready_pct;
    end

    // ---------------------------------------------------------------- pin patterns (sclk)
    // pin mode: every sample of group g is a running counter times pmul[g] (CH = counter bits); the
    // clock input of each group is a square wave of half period ck_half (low first) on the same counter
    int unsigned pin_k = 0;
    int ck_half[4] = '{8, 4, 16, 8};    // (at most one used edge per word)
    int pmul[4] = '{1, 3, 5, 7}, pinv[4] = '{1, 171, 205, 183};   // and their inverses mod 256
    always @(posedge sclk) begin
        for (int i = 0; i < 8; i++) begin
            int unsigned k = pin_k + i;
            for (int g = 0; g < 4; g++) begin
                raw[g][i*8 +: 8] <= 8'(k * pmul[g]);
                ck[g][i] <= (k / ck_half[g]) & 1;
            end
        end
        pin_k <= pin_k + 8;
    end

    // ---------------------------------------------------------------- model of the test patterns
    byte unsigned tab15[32767], tab17[131071];
    function automatic void make_tabs();
        logic [14:0] s15 = '1; logic [16:0] s17 = '1;
        for (int i = 0; i < 32767; i++) begin
            byte unsigned v = 0;
            for (int b = 0; b < 8; b++) begin logic nb = s15[14] ^ s15[13]; v[b] = nb; s15 = {s15[13:0], nb}; end
            tab15[i] = v;
        end
        for (int i = 0; i < 131071; i++) begin
            byte unsigned v = 0;
            for (int b = 0; b < 8; b++) begin logic nb = s17[16] ^ s17[13]; v[b] = nb; s17 = {s17[15:0], nb}; end
            tab17[i] = v;
        end
    endfunction

    // the raw sample positions a group takes, in order (positions count from word 0 of the capture)
    typedef struct { int cmode; int wlog; int skew; int test; int div; int thalf; int ck_sel; } cfg_t;
    function automatic longint next_pos(cfg_t c, int half, ref longint k, input longint j);
        // internal: 8 + j div; edges: the k-th sample where the clock (k / half) & 1 changes as asked
        if (c.cmode == 0) return 8 + j * c.div;
        forever begin
            int lv = (k / half) & 1, lp = ((k - 1) / half) & 1;
            longint kk = k; k++;
            if ((c.cmode == 1 && lv && !lp) || (c.cmode == 2 && !lv && lp) || (c.cmode == 3 && lv != lp))
                return kk - c.skew;
        end
    endfunction

    // ---------------------------------------------------------------- stream parsing
    // (module-level state: Verilator takes only plain variables as ref arguments)
    logic [31:0] sw[4][$];
    int s_started[4], s_ended[4], s_nseq[4], s_seqerr[4];
    logic [63:0] s_sbeat[4], s_ebeat[4];
    int s_ntrig; longint s_tpos; longint s_tcnt[4];
    function automatic void parse(input int capid);
        int i = 0;
        for (int g = 0; g < 4; g++) begin
            sw[g].delete(); s_started[g] = 0; s_ended[g] = 0; s_nseq[g] = 0; s_seqerr[g] = 0; s_sbeat[g] = 0; s_ebeat[g] = 0;
            s_tcnt[g] = -1;
        end
        s_ntrig = 0; s_tpos = -1;
        while (i < rxq.size()) begin
            logic [31:0] h = rxq[i]; int ty = h[31:28], s = h[27:26], len = h[15:0];
            if (s >= NG || h[25:24] != 0 || i + len >= rxq.size() + 1) begin
                fail($sformatf("bad header %08x at %0d of %0d", h, i, rxq.size())); return;
            end
            if (ty == 4 || ty == 5) begin
                logic [63:0] b = {rxq[i+2], rxq[i+1]};
                if (len != 2) fail($sformatf("event len %0d", len));
                if (h[23:16] != capid) fail($sformatf("capture id %0d", h[23:16]));
                if (ty == 4) begin s_started[s]++; s_sbeat[s] = b; s_nseq[s] = 0; end
                else begin s_ended[s]++; s_ebeat[s] = b; end
            end else if (ty == 1) begin
                if (!s_started[s] || s_ended[s]) fail("data outside START..END");
                if (h[23:16] != 8'(s_nseq[s])) s_seqerr[s]++;
                s_nseq[s]++;
                for (int k = 1; k <= len; k++) sw[s].push_back(rxq[i + k]);
            end else if (ty == 6) begin
                if (len != 2 * NEVB || s != 0) fail($sformatf("TRIG header %08x", h));
                if (h[23:16] != capid) fail($sformatf("TRIG capture id %0d", h[23:16]));
                s_ntrig++; s_tpos = {rxq[i+2], rxq[i+1]} & 48'hFFFF_FFFF_FFFF;
                for (int g = 0; g < NG; g++) s_tcnt[g] = rxq[i+3+g];
            end else fail($sformatf("header type %0d", ty));
            i += len + 1;
        end
    endfunction

    // the sample j of a stream from its payload words
    function automatic int get_sample(input int g, input longint j, input int wlog);
        longint bit0 = j << wlog; int W = 1 << wlog;
        return (sw[g][bit0 / 32] >> (bit0 % 32)) & ((1 << W) - 1);
    endfunction

    // checks one stream: START / END, sizes and every sample against the model
    //   mode 0: test patterns, 1: pin counter pattern
    task automatic check_stream(input int g, input cfg_t c, input int mode, input int exp_ovf);
        // (edge clocks: data from sample 8 on, i.e. edges from 8 + skew)
        longint cnt, nw, kpos = 8 + (c.cmode != 0 ? c.skew : 0); int W = 1 << c.wlog, half, step = pmul[g];
        if (s_started[g] != 1 || s_ended[g] != 1) begin
            fail($sformatf("group %0d: %0d START %0d END", g, s_started[g], s_ended[g]));
            for (int i = (rxq.size() > 12 ? rxq.size() - 12 : 0); i < rxq.size(); i++) $display("      rx[%0d] %08x", i, rxq[i]);
            return;
        end
        if (s_seqerr[g]) fail($sformatf("group %0d: %0d block sequence errors", g, s_seqerr[g]));
        if (s_sbeat[g][1:0] != c.wlog) fail($sformatf("group %0d: START cfg %h", g, s_sbeat[g]));
        cnt = s_ebeat[g][47:0];
        if (s_ebeat[g][57:56] != exp_ovf) fail($sformatf("group %0d: END flags %0d", g, s_ebeat[g][57:56]));
        // payload: the samples rounded up to 8, then to a 64-bit word
        nw = ((((cnt + 7) / 8) * 8 * W) + 63) / 64 * 2;
        if (sw[g].size() != nw) fail($sformatf("group %0d: %0d samples but %0d words (expected %0d)", g, cnt, sw[g].size(), nw));
        if (cnt < 16 && exp_ovf == 0) fail($sformatf("group %0d: only %0d samples", g, cnt));
        half = c.test ? c.thalf : ck_half[c.ck_sel ? g ^ 1 : g];
        begin
            int bad = 0, prev = 0;
            longint dk = (c.cmode == 0) ? c.div : (c.cmode == 3 ? half : 2 * half);
            for (longint j = 0; j < cnt && bad < 5; j++) begin
                longint k = next_pos(c, half, kpos, j);
                int got = get_sample(g, j, c.wlog), exp;
                if (mode == 0) begin
                    exp = tpat(g, k) & ((1 << W) - 1);
                    if (got != exp) begin bad++; fail($sformatf("group %0d sample %0d (pos %0d): %02x, expected %02x", g, j, k, got, exp)); end
                end else begin
                    // pin counter (8 channels): consecutive samples step by the sample distance
                    if (j > 0) begin
                        exp = (prev + step * dk) & 255;
                        if (got != exp) begin bad++; fail($sformatf("group %0d pin sample %0d: %02x, expected %02x", g, j, got, exp)); end
                    end
                    prev = got;
                    if (c.cmode != 0) begin
                        // taken `skew` samples before a clock edge: (counter + skew) is an edge position
                        int pos = ((got * pinv[g]) & 255) + c.skew;
                        int lv = (pos / half) & 1, lp = ((pos - 1) / half) & 1;
                        // (only below the counter wrap, where the clock phase follows the 8-bit value: 256 % (2 half) may be nonzero)
                        if (pin_wrap_ok(half) && pos >= half && pos < 256 &&
                            !((c.cmode == 1 && lv && !lp) || (c.cmode == 2 && !lv && lp) || (c.cmode == 3 && lv != lp)))
                            begin bad++; fail($sformatf("group %0d pin sample %0d: %02x not at a clock edge", g, j, got)); end
                    end
                end
            end
            // the padding is zero
            for (longint b = cnt << c.wlog; b < longint'(sw[g].size()) * 32; b++)
                if ((sw[g][b / 32] >> (b % 32)) & 1) begin fail($sformatf("group %0d: padding bit %0d set", g, b)); break; end
        end
    endtask
    function automatic int pin_wrap_ok(int half); return (256 % (2 * half)) == 0; endfunction
    // the test pattern byte of group g at position k: A / C PRBS15, B / D PRBS17, C / D inverted
    function automatic byte unsigned tpat(input int g, input longint k);
        return (g % 2 ? tab17[k % 131071] : tab15[k % 32767]) ^ (g >= 2 ? 8'hFF : 8'h00);
    endfunction

    // one capture: configure, run `clocks` sclk, stop, read everything out, check
    task automatic capture(input string name, input int groups, input cfg_t ca, input cfg_t cb, input int clocks,
                           input int mode, input int ovf_a = 0, input int ovf_b = 0, input int capid = 5,
                           input int expect_trig = 0);
        cfg_t c[4]; int ovf[4];
        c[0] = ca; c[1] = cb; c[2] = ca; c[3] = cb; ovf[0] = ovf_a; ovf[1] = ovf_b; ovf[2] = 0; ovf[3] = 0;
        capture_n(name, groups, c, clocks, mode, ovf, capid, expect_trig);
    endtask
    function automatic int gbase(int g); return g < 2 ? 2 + 8 * g : 8'h22 + 8 * (g - 2); endfunction
    task automatic capture_n(input string name, input int groups, input cfg_t c[4], input int clocks,
                             input int mode, input int ovf[4], input int capid = 5, input int expect_trig = 0);
        stage = name;
        rxq.delete();
        wr(8'h01, 16'(groups));
        for (int g = 0; g < NG; g++) begin
            wr(8'(gbase(g)), 16'({c[g].ck_sel[0], c[g].skew[2:0], c[g].test[0], c[g].cmode[1:0], c[g].wlog[1:0]}));
            wr(8'(gbase(g) + 1), c[g].div[15:0]); wr(8'(gbase(g) + 2), 16'(c[g].div[23:16])); wr(8'(gbase(g) + 3), 16'(c[g].thalf));
        end
        repeat (4) @(posedge uclk);
        wr(8'h00, 16'(capid << 8) | 16'h1);
        repeat (clocks) @(posedge sclk);
        wr(8'h00, 16'(capid << 8));
        // until both ENDs are out and the stream is quiet
        begin
            int quiet = 0;
            while (quiet < 2000) begin
                int n = rxq.size();
                @(posedge uclk);
                quiet = (rxq.size() == n) ? quiet + 1 : 0;
            end
        end
        // (+dump=DIR: the stream of each capture to DIR/capNN.bin, for host/la_stream -f)
        if (dumpdir != "") begin
            int fd = $fopen($sformatf("%s/cap%02d.bin", dumpdir, ncap), "wb");
            foreach (rxq[i]) $fwrite(fd, "%c%c%c%c", rxq[i][7:0], rxq[i][15:8], rxq[i][23:16], rxq[i][31:24]);
            $fclose(fd);
        end
        ncap++;
        parse(capid);
        $display("    state: fe %0d/%0d pk %0d/%0d wempty %b level %0d/%0d qv %b framer %0d tmo %0d/%0d",
                 dut.g_grp[0].u_fe.state, dut.g_grp[1].u_fe.state, dut.g_grp[0].u_pk.state, dut.g_grp[1].u_pk.state,
                 dut.wempty, dut.q_level[0], dut.q_level[1], dut.q_tvalid, dut.u_framer.state, dut.u_framer.tmo[0], dut.u_framer.tmo[1]);
        for (int g = 0; g < NG; g++) begin
            if (groups & (1 << g)) check_stream(g, c[g], mode, ovf[g]);
            else if (s_started[g] || sw[g].size()) fail($sformatf("group %0d disabled but sent data", g));
        end
        if (!expect_trig && s_ntrig) fail($sformatf("unexpected TRIG block (pos %0d)", s_tpos));
        $display("  %-28s A %0d, B %0d, C %0d, D %0d samples, %0d words, errors so far %0d", name,
                 s_ebeat[0][47:0], s_ebeat[1][47:0], s_ebeat[2][47:0], s_ebeat[3][47:0], rxq.size(), errors);
    endtask

    // ---------------------------------------------------------------- hardware trigger
    // condition as LaTrig takes it; the 16-bit sample at position k of the test patterns
    typedef struct { logic [31:0] mc, vc; int esel, etype, holdoff, post, astop; } trig_t;
    function automatic logic [31:0] tsample(input longint k);
        logic [31:0] v = 0;
        for (int g = 0; g < NG; g++) v[g*8 +: 8] = tpat(g, k);
        return v;
    endfunction
    function automatic longint trig_expect(input trig_t t, input longint limit);
        longint k0 = 8 * (t.holdoff > 1 ? t.holdoff : 1);
        for (longint k = k0; k < limit; k++) begin
            logic [31:0] c = tsample(k), p = tsample(k - 1);
            logic ec = c[t.esel], ep = p[t.esel];
            if (((c ^ t.vc) & t.mc) == 0 &&
                (t.etype == 0 || (t.etype[0] && !ep && ec) || (t.etype[1] && ep && !ec))) return k;
        end
        return -1;
    endfunction
    task automatic trig_cfg(input int en, input trig_t t);
        wr(8'h18, 16'({t.astop[0], en[0]}));
        wr(8'h19, t.mc[15:0]); wr(8'h1A, t.vc[15:0]); wr(8'h1B, 16'({t.esel[4], t.etype[1:0], t.esel[3:0]}));
        if (NG > 2) begin wr(8'h1C, t.mc[31:16]); wr(8'h1D, t.vc[31:16]); end
        wr(8'h1E, 16'(t.holdoff)); wr(8'h1F, 16'(t.holdoff >> 16));
        wr(8'h20, 16'(t.post)); wr(8'h21, 16'(t.post >> 16));
    endtask
    // samples a group takes before word w (test patterns)
    function automatic longint cnt_before(input cfg_t c, input longint w);
        longint kpos = 8 + (c.cmode != 0 ? c.skew : 0), n = 0;
        if (c.cmode == 0) return (8 * w - 8 + c.div - 1) / c.div;
        while (next_pos(c, c.thalf, kpos, n) < 8 * w) n++;
        return n;
    endfunction
    // a capture of test patterns (both groups) with the trigger: position and counts
    task automatic trig_capture(input string name, input trig_t t, input cfg_t a, input cfg_t b, input int clocks);
        cfg_t c[4]; c[0] = a; c[1] = b; c[2] = a; c[3] = b;
        trig_capture_n(name, t, 3, c, clocks);
    endtask
    task automatic trig_capture_n(input string name, input trig_t t, input int groups, input cfg_t cc[4], input int clocks);
        longint exp = trig_expect(t, longint'(clocks) * 8);
        int z[4] = '{0, 0, 0, 0};
        cfg_t a = cc[0], b = cc[1];
        trig_cfg(1, t);
        capture_n(name, groups, cc, clocks, 0, z, 7, 1);
        if (exp < 0) begin
            if (s_ntrig) fail($sformatf("TRIG at %0d, expected none", s_tpos));
        end else if (s_ntrig != 1) fail($sformatf("%0d TRIG blocks, expected one at %0d", s_ntrig, exp));
        else begin
            longint w = exp / 8;
            if (s_tpos != exp) fail($sformatf("TRIG at %0d, expected %0d", s_tpos, exp));
            // (a disabled group's count is left over from an earlier capture: not checked)
            for (int g = 0; g < NG; g++) if (groups & (1 << g)) begin
                longint e = cnt_before(cc[g], w);
                if (s_tcnt[g] != e) fail($sformatf("TRIG count of group %0d: %0d, expected %0d", g, s_tcnt[g], e));
            end
            if (t.astop) begin
                // ends post words after the trigger word (plus the pipeline): A's samples stop there
                longint last = 8 + (s_ebeat[0][47:0] - 1) * a.div, stopw = w + t.post + 1;
                if (last < 8 * stopw || last >= 8 * (stopw + 6))
                    fail($sformatf("auto stop: last sample at %0d, trigger word %0d + post %0d", last, w, t.post));
            end
        end
        $display("    trigger at %0d (expected %0d), counts %0d / %0d", s_tpos, exp, s_tcnt[0], s_tcnt[1]);
        trig_cfg(0, t);
    endtask

    initial if (RUN) begin
        cfg_t a, b; logic [31:0] v; trig_t t;
        make_tabs();
        repeat (5) @(posedge uclk); urst = 0;
        repeat (5) @(posedge sclk); srst = 0;
        repeat (5) @(posedge dclk); drst = 0;
        repeat (5) @(posedge uclk);
        if (DDR) begin
            repeat (300) @(posedge dclk);    // stray read data (memory not in use)
            wr(8'h30, 16'h1);
            repeat (20) @(posedge uclk);
            rd(8'h30, v); if (v[2:0] != 3'b111) fail($sformatf("DDR status %08x", v));
            if (!mem_en) fail("memory not in use");
        end
        stage = "id"; rd(8'h00, v); if (v != (NG == 2 ? 32'h02004C41 : 32'h02004C41 | (NG << 16))) fail($sformatf("id %08x", v));

        // test patterns, internal clock
        a = '{cmode: 0, wlog: 2, skew: 0, test: 1, div: 1, thalf: 4, ck_sel: 0};
        b = '{cmode: 0, wlog: 3, skew: 0, test: 1, div: 2, thalf: 4, ck_sel: 0};
        capture("A 4ch div1", 1, a, b, 300, 0);
        a.wlog = 3; a.div = 2;
        capture("A 8ch div2", 1, a, b, 300, 0, 0, 0, 6);
        a.wlog = 2; b.wlog = 2;
        capture("A+B 4ch div2", 3, a, b, 300, 0);
        a.wlog = 0; a.div = 4; b.wlog = 1; b.div = 8;
        capture("A 1ch div4, B 2ch div8", 3, a, b, 400, 0);
        a.wlog = 3; a.div = 9; b.wlog = 0; b.div = 13;
        capture("A 8ch div9, B 1ch div13", 3, a, b, 600, 0);
        a.div = 3; b.div = 8;
        capture("A div3: not supported", 3, a, b, 300, 0, 2, 0);
        a.wlog = 3; a.div = 100; b.wlog = 2; b.div = 37;
        capture("slow (timeout blocks)", 3, a, b, 3000, 0);
        // test clock
        a = '{cmode: 1, wlog: 3, skew: 2, test: 1, div: 1, thalf: 4, ck_sel: 0};
        b = '{cmode: 3, wlog: 2, skew: 0, test: 1, div: 1, thalf: 8, ck_sel: 0};
        capture("ext rise 100M / both 50M", 3, a, b, 400, 0);
        a.cmode = 2; a.thalf = 4; a.skew = 7; a.wlog = 2; b.cmode = 1; b.thalf = 16; b.skew = 4; b.wlog = 3;
        capture("ext fall 100M / rise 25M", 3, a, b, 400, 0);
        // overflow: 8 channels at 800 MS/s (800 MB/s) into a 500 MB/s stream with a slow reader
        ready_pct = 50;
        a = '{cmode: 0, wlog: 3, skew: 0, test: 1, div: 1, thalf: 4, ck_sel: 0};
        capture("overflow", 1, a, b, 2000, 0, 1, 0);
        // a burst of 800 MB/s for 6 us into a 375 MB/s reader: overflows the FIFO, not the memory
        ready_pct = 75;
        capture("burst into the memory", 1, a, b, 600, 0, DDR ? 0 : 1, 0);
        ready_pct = 50;
        // an edge clock faster than 4 samples per word: END flag bit 1 (B keeps going)
        a = '{cmode: 3, wlog: 2, skew: 0, test: 1, div: 1, thalf: 1, ck_sel: 0};
        b = '{cmode: 1, wlog: 2, skew: 0, test: 1, div: 1, thalf: 4, ck_sel: 0};
        capture("edge clock too fast", 3, a, b, 300, 0, 2, 0);
        ready_pct = 70;
        // pin patterns
        a = '{cmode: 0, wlog: 3, skew: 0, test: 0, div: 4, thalf: 1, ck_sel: 0};
        b = '{cmode: 1, wlog: 3, skew: 2, test: 0, div: 1, thalf: 1, ck_sel: 0};
        capture("pins div4 / ext rise", 3, a, b, 400, 1);
        a.cmode = 3; a.skew = 1; b.ck_sel = 1; b.cmode = 2; b.skew = 0;
        capture("pins both / B on A's clock", 3, a, b, 400, 1);
        ready_pct = 100;
        a = '{cmode: 0, wlog: 1, skew: 0, test: 1, div: 1, thalf: 4, ck_sel: 0};
        capture("again (new capture id)", 1, a, b, 200, 0, 0, 0, 9);

        // hardware trigger on the test patterns (both groups: CH0..7 PRBS15, CH8..15 PRBS17; it looks
        // at every 800 MS/s sample whatever the groups take; rates below the 500 MB/s of the stream here)
        a = '{cmode: 0, wlog: 2, skew: 0, test: 1, div: 2, thalf: 4, ck_sel: 0};
        b = '{cmode: 0, wlog: 2, skew: 0, test: 1, div: 2, thalf: 4, ck_sel: 0};
        t = '{mc: 16'h0208, vc: 16'h0200, esel: 0, etype: 1, holdoff: 20, post: 0, astop: 0};
        trig_capture("trig CH0 rise, CH3 0, CH9 1", t, a, b, 400);
        t = '{mc: 16'h00F0, vc: 16'h00A0, esel: 15, etype: 2, holdoff: 0, post: 0, astop: 0};
        b.div = 4;
        trig_capture("trig CH4..7 = 1010, CH15 fall", t, a, b, 400);
        t = '{mc: 16'h0100, vc: 16'h0100, esel: 10, etype: 3, holdoff: 7, post: 0, astop: 0};
        a.div = 9; b.div = 2;
        trig_capture("trig CH10 either, CH8 1", t, a, b, 600);
        t = '{mc: 16'h0003, vc: 16'h0003, esel: 0, etype: 0, holdoff: 30, post: 25, astop: 1};
        a.div = 1; b.div = 4;
        trig_capture("trig + auto stop", t, a, b, 2000);
        a.div = 2;
        t = '{mc: 16'h8181, vc: 16'h0101, esel: 0, etype: 0, holdoff: 0, post: 0, astop: 0};
        trig_capture("trig pattern over A and B", t, a, b, 400);
        t = '{mc: 16'h0001, vc: 16'h0001, esel: 0, etype: 2, holdoff: 0, post: 0, astop: 1};
        trig_capture("trig impossible (CH0 1, falling)", t, a, b, 300);
        // a group on an edge clock: its count is of the edges before the trigger word
        a = '{cmode: 1, wlog: 3, skew: 3, test: 1, div: 1, thalf: 4, ck_sel: 0};
        b = '{cmode: 3, wlog: 2, skew: 1, test: 1, div: 1, thalf: 16, ck_sel: 0};
        t = '{mc: 16'h0000, vc: 16'h0000, esel: 8, etype: 1, holdoff: 40, post: 0, astop: 0};
        trig_capture("trig, edge clocks", t, a, b, 400);

        if (NG == 4) begin
            cfg_t c[4]; int z[4] = '{0, 0, 0, 0}, o[4];
            // four groups, test patterns: 4 x 2ch 400 MS/s, mixed widths and rates
            for (int g = 0; g < 4; g++) c[g] = '{cmode: 0, wlog: 1, skew: 0, test: 1, div: 2, thalf: 4, ck_sel: 0};
            capture_n("ABCD 2ch div2", 15, c, 300, 0, z);
            c[0].wlog = 0; c[0].div = 4; c[1].wlog = 3; c[1].div = 16; c[2].wlog = 2; c[2].div = 8; c[3].wlog = 3; c[3].div = 9;
            capture_n("ABCD mixed", 15, c, 600, 0, z, 11);
            c[2] = '{cmode: 0, wlog: 3, skew: 0, test: 1, div: 2, thalf: 4, ck_sel: 0};
            capture_n("C only 8ch div2", 4, c, 300, 0, z);
            c[3] = '{cmode: 0, wlog: 2, skew: 0, test: 1, div: 1, thalf: 4, ck_sel: 0};
            capture_n("D only 4ch div1", 8, c, 300, 0, z);
            capture_n("B + D", 10, c, 300, 0, z);
            // test clocks on C / D
            c[2] = '{cmode: 1, wlog: 3, skew: 2, test: 1, div: 1, thalf: 4, ck_sel: 0};
            c[3] = '{cmode: 3, wlog: 2, skew: 5, test: 1, div: 1, thalf: 8, ck_sel: 0};
            capture_n("C rise 100M / D both 50M", 12, c, 400, 0, z);
            // pins: every group, C on its own clock, D on C's
            ready_pct = 70;
            c[0] = '{cmode: 0, wlog: 3, skew: 0, test: 0, div: 8, thalf: 1, ck_sel: 0};
            c[1] = '{cmode: 0, wlog: 3, skew: 0, test: 0, div: 16, thalf: 1, ck_sel: 0};
            c[2] = '{cmode: 1, wlog: 3, skew: 2, test: 0, div: 1, thalf: 1, ck_sel: 0};
            c[3] = '{cmode: 2, wlog: 3, skew: 1, test: 0, div: 1, thalf: 1, ck_sel: 1};
            capture_n("pins ABCD / C rise / D on C fall", 15, c, 400, 1, z);
            ready_pct = 100;
            // trigger over CH16..31
            for (int g = 0; g < 4; g++) c[g] = '{cmode: 0, wlog: 1, skew: 0, test: 1, div: 4, thalf: 4, ck_sel: 0};
            c[3].div = 2;
            t = '{mc: 32'h0081_0000, vc: 32'h0001_0000, esel: 27, etype: 1, holdoff: 10, post: 0, astop: 0};
            trig_capture_n("trig CH27 rise, CH16 1, CH23 0", t, 15, c, 400);
            t = '{mc: 32'h8000_0001, vc: 32'h8000_0000, esel: 18, etype: 2, holdoff: 0, post: 0, astop: 0};
            trig_capture_n("trig CH18 fall, CH31 1, CH0 0", t, 15, c, 400);
            t = '{mc: 32'h0000_0000, vc: 32'h0000_0000, esel: 31, etype: 3, holdoff: 25, post: 20, astop: 1};
            trig_capture_n("trig CH31 either + auto stop", t, 13, c, 2000);
        end
        if (DDR) $display("  memory: %0d bursts written, %0d read", mwr, mrd);
        if (errors == 0) begin $display("la_core: PASS"); $finish; end
        else $fatal(1, "la_core: FAIL (%0d errors)", errors);
    end
    initial if (RUN) begin #20ms; $fatal(1, "la_core: FAIL (timeout in %s)", stage); end
endmodule
