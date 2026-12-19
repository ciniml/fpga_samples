// rvt_decoder -> rvt_stats -> rvt_host test body: replays a vector
// (test/rvt/<VEC>_in.mem), takes a snapshot with 'V' over the host byte
// interface (random tx back-pressure, slower host clock) and checks the dump
// against counts computed from the expected records (<VEC>_exp.mem):
// scalars, instruction mix, trap causes, hotspot bins (default window
// 0xC000_0000 >> 12, S-mode) and the last 64 records. A second snapshot right
// after must be empty (counts are per interval).
`timescale 1ns/1ps
module rvt_stats_body #(
    parameter string VEC = "kernel",
    parameter bit    RUN = 0
) ();
    localparam int MAXW = 16384, MAXR = 8192, NW = 1488;
    logic clk = 0, hclk = 0, rst = 1;
    always #5 clk = ~clk;
    always #9 hclk = ~hclk;

    logic [9:0]   win [MAXW];
    logic [113:0] exp_r [MAXR];
    logic         in_valid = 0, in_err = 0;
    logic [8:0]   in_word = 0;

    logic        rv, rtrap, rc32, rwv, rtv, rlost, flush, tv, sync, err, synced, twm;
    logic [31:0] rpc, rword, rtval, ticount, tcycle;
    logic [1:0]  rpriv;
    logic [2:0]  rcls;
    logic [5:0]  rcause;
    logic        tpm, stv;
    logic [2:0]  stwhy;
    logic [8:0]  stn;
    rvt_decoder dec (
        .clk(clk), .rst(rst), .in_valid(in_valid), .in_word(in_word), .in_err(in_err),
        .o_rec_valid(rv), .o_rec_trap(rtrap), .o_rec_pc(rpc), .o_rec_priv(rpriv), .o_rec_c32(rc32),
        .o_rec_cls(rcls), .o_rec_wv(rwv), .o_rec_word(rword), .o_rec_cause(rcause), .o_rec_tv(rtv),
        .o_rec_tval(rtval), .o_rec_lost(rlost), .o_flush(flush),
        .o_time_valid(tv), .o_time_icount(ticount), .o_time_cycle(tcycle), .o_time_wmode(twm),
        .o_time_pmode(tpm), .o_stall_valid(stv), .o_stall_why(stwhy), .o_stall_n(stn),
        .o_sync(sync), .o_err(err), .o_synced(synced));

    logic        snap, done, h_rx_valid = 0, tx_valid, tx_ready = 0, tx_busy;
    logic [7:0]  h_rx_data = 0, tx_data;
    logic [31:0] hot_base, h_data;
    logic [4:0]  hot_shift;
    logic [3:0]  hot_mask;
    logic [10:0] h_addr;
    rvt_stats st (
        .clk(clk), .rst(rst),
        .i_rec_valid(rv), .i_rec_trap(rtrap), .i_rec_pc(rpc), .i_rec_priv(rpriv), .i_rec_c32(rc32),
        .i_rec_cls(rcls), .i_rec_wv(rwv), .i_rec_word(rword), .i_rec_cause(rcause), .i_rec_tv(rtv),
        .i_rec_tval(rtval), .i_rec_lost(rlost), .i_time_valid(tv), .i_time_icount(ticount),
        .i_time_cycle(tcycle), .i_time_wmode(twm), .i_time_pmode(tpm),
        .i_stall_valid(stv), .i_stall_why(stwhy), .i_stall_n(stn),
        .i_sync(sync), .i_err(err), .i_synced(synced),
        .hclk(hclk), .hrst(rst), .h_snap(snap), .h_done(done),
        .h_hot_base(hot_base), .h_hot_shift(hot_shift), .h_hot_mask(hot_mask),
        .h_addr(h_addr), .h_data(h_data));
    rvt_host #(.NWORDS(NW)) host (
        .clk(hclk), .rst(rst), .h_rx_valid(h_rx_valid), .h_rx_data(h_rx_data),
        .o_tx_valid(tx_valid), .o_tx_data(tx_data), .i_tx_ready(tx_ready), .o_tx_busy(tx_busy),
        .o_snap(snap), .i_done(done), .o_hot_base(hot_base), .o_hot_shift(hot_shift),
        .o_hot_mask(hot_mask), .o_addr(h_addr), .i_data(h_data));

    // host side byte sink with random back-pressure
    byte unsigned rxq[$];
    always @(posedge hclk) begin
        if (tx_valid && tx_ready) rxq.push_back(tx_data);
        tx_ready <= ($urandom % 3) != 0;
    end

    int fails = 0;
    task automatic check(input string what, input longint got, input longint want);
        if (got != want) begin
            if (fails < 10) $display("[rvt_stats %s] %s: got %0d expected %0d", VEC, what, got, want);
            fails++;
        end
    endtask

    task automatic snapshot(output logic [31:0] w [NW]);
        @(posedge hclk); h_rx_valid <= 1; h_rx_data <= 8'h56;
        @(posedge hclk); h_rx_valid <= 0;
        wait (rxq.size() >= 3 + 4 * NW);
        if (rxq[0] != 8'h76 || rxq[1] != NW[7:0] || rxq[2] != NW[15:8]) begin
            $display("[rvt_stats %s] bad reply header %h %h %h", VEC, rxq[0], rxq[1], rxq[2]); fails++;
        end
        for (int i = 0; i < NW; i++)
            w[i] = {rxq[3 + 4*i + 3], rxq[3 + 4*i + 2], rxq[3 + 4*i + 1], rxq[3 + 4*i]};
        rxq.delete();
    endtask

    logic [31:0] w [NW];
    initial if (RUN) begin
        int fd, nw = 0, nexp = 0, ninst = 0, ntrap = 0, nlost = 0, noor = 0;
        int unsigned mix[64], trp[64], hot[1024];
        fd = $fopen({VEC, "_in.mem"}, "r");
        while (!$feof(fd) && nw < MAXW) if ($fscanf(fd, "%h\n", win[nw]) == 1) nw++;
        $fclose(fd);
        fd = $fopen({VEC, "_exp.mem"}, "r");
        while (!$feof(fd) && nexp < MAXR) if ($fscanf(fd, "%h\n", exp_r[nexp]) == 1) nexp++;
        $fclose(fd);
        foreach (mix[i]) mix[i] = 0;
        foreach (trp[i]) trp[i] = 0;
        foreach (hot[i]) hot[i] = 0;
        for (int i = 0; i < nexp; i++) begin
            logic [113:0] e = exp_r[i];
            if (e[104]) nlost++;
            if (e[113]) begin ntrap++; trp[e[37:32]]++; end
            else begin
                logic [31:0] off;
                ninst++;
                mix[{e[112:111], e[110], e[109:107]}]++;
                off = (e[103:72] - 32'hC000_0000) >> 12;
                if (off < 1024 && e[112:111] == 2'd1) hot[off]++; else noor++;
            end
        end
        repeat (3) @(posedge clk);
        rst <= 0;
        repeat (10) @(posedge clk);
        for (int i = 0; i < nw; i++) begin
            @(posedge clk);
            in_valid <= 1; in_err <= win[i][9]; in_word <= win[i][8:0];
            if (($urandom % 4) == 0) begin @(posedge clk); in_valid <= 0; end
        end
        @(posedge clk); in_valid <= 0;
        repeat (10) @(posedge clk);
        snapshot(w);
        check("magic", w[0], 32'h3154_5652);
        check("instructions", w[3], ninst);
        check("traps", w[4], ntrap);
        check("lost", w[7], nlost);
        check("hot out of range", w[9], noor);
        check("hot base", w[13], 32'hC000_0000);
        for (int i = 0; i < 64; i++) check($sformatf("mix[%0d]", i), w[16 + i], mix[i]);
        for (int i = 0; i < 64; i++) check($sformatf("trap[%0d]", i), w[80 + i], trp[i]);
        for (int i = 0; i < 1024; i++) check($sformatf("hot[%0d]", i), w[144 + i], hot[i]);
        begin
            int rn = w[15][6:0];
            check("recent_n", rn, nexp < 64 ? nexp : 64);
            for (int k = 0; k < rn; k++) begin
                logic [113:0] e = exp_r[nexp - rn + k];
                int slot = 64 - rn + k;
                check($sformatf("recent[%0d].pc", k), w[1168 + 4*slot], e[103:72]);
                check($sformatf("recent[%0d].trap", k), w[1168 + 4*slot + 2][14], e[113]);
            end
        end
        begin
            // trap log: the newest traps_n traps, oldest first, in slots 16-n..15
            int tn = w[15][12:8], k = 0;
            check("traps_n", tn, ntrap < 16 ? ntrap : 16);
            for (int i = 0; i < nexp; i++) if (exp_r[i][113]) begin
                if (k >= ntrap - tn) begin
                    int slot = 16 - tn + (k - (ntrap - tn));
                    check($sformatf("traplog[%0d].pc", slot), w[1424 + 4*slot], exp_r[i][103:72]);
                    check($sformatf("traplog[%0d].tval", slot), w[1424 + 4*slot + 1], exp_r[i][105] ? exp_r[i][31:0] : 0);
                    check($sformatf("traplog[%0d].cause", slot), w[1424 + 4*slot + 3][5:0], exp_r[i][37:32]);
                end
                k++;
            end
        end
        // pipeline trace vectors: per-reason STALL cycles (words 1490..1497, beyond the
        // 'V' dump, read from the latched registers) and the per-record gap in meta
        fd = $fopen({VEC, "_stall.mem"}, "r");
        if (fd != 0) begin
            int r;
            logic [43:0] gap [MAXR];
            for (int i = 0; i < 8; i++) begin
                longint unsigned want;
                r = $fscanf(fd, "%h\n", want);
                check($sformatf("stall[%0d]", i), st.st_s[i], want);
            end
            $fclose(fd);
            check("pmode", w[15][29], 1);
            fd = $fopen({VEC, "_gap.mem"}, "r");
            for (int i = 0; i < nexp; i++) r = $fscanf(fd, "%h\n", gap[i]);
            $fclose(fd);
            for (int k = 0; k < int'(w[15][6:0]); k++) begin
                int rn, slot;
                rn = w[15][6:0];
                slot = 64 - rn + k;
                check($sformatf("recent[%0d].gap", k), w[1168 + 4*slot + 2][31:24], gap[nexp - rn + k][43:36]);
                check($sformatf("recent[%0d].gwhy", k), w[1168 + 4*slot + 2][23:21], gap[nexp - rn + k][34:32]);
                check($sformatf("recent[%0d].pw", k), w[1168 + 4*slot + 3], gap[nexp - rn + k][31:0]);
            end
        end
        $display("[rvt_stats %s] snapshot: %0d instructions, %0d traps, %0d SYNC, %0d errors, %0d TIME, hot in window %0d",
                 VEC, w[3], w[4], w[5], w[6], w[8], w[3] - w[9]);
        // second snapshot: nothing happened in between
        snapshot(w);
        check("2nd instructions", w[3], 0);
        for (int i = 0; i < 1024; i++) check($sformatf("2nd hot[%0d]", i), w[144 + i], 0);
        if (fails != 0) $fatal(1, "[rvt_stats %s] FAIL (%0d)", VEC, fails);
        $display("[rvt_stats %s] PASS", VEC);
        $finish;
    end
endmodule
