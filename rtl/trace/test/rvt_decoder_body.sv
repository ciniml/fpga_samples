// rvt_decoder test body: replays a captured / simulated RVT word stream
// (test/rvt/<VEC>_in.mem, {err, K, byte} per word) with random idle gaps and
// compares every decoded record with the reference decoder's output
// (test/rvt/<VEC>_exp.mem, see test/gen_rvt_vectors.py). The .mem files are
// in Veryl.toml [test] include_files, which copies them next to the simulator.
`timescale 1ns/1ps
module rvt_decoder_body #(
    parameter string VEC = "boot",
    parameter bit    RUN = 0
) ();
    localparam int MAXW = 16384, MAXR = 8192;
    logic clk = 0, rst = 1;
    always #5 clk = ~clk;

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
    rvt_decoder dut (
        .clk(clk), .rst(rst), .in_valid(in_valid), .in_word(in_word), .in_err(in_err),
        .o_rec_valid(rv), .o_rec_trap(rtrap), .o_rec_pc(rpc), .o_rec_priv(rpriv), .o_rec_c32(rc32),
        .o_rec_cls(rcls), .o_rec_wv(rwv), .o_rec_word(rword), .o_rec_cause(rcause), .o_rec_tv(rtv),
        .o_rec_tval(rtval), .o_rec_lost(rlost), .o_flush(flush),
        .o_time_valid(tv), .o_time_icount(ticount), .o_time_cycle(tcycle), .o_time_wmode(twm),
        .o_time_pmode(tpm), .o_stall_valid(stv), .o_stall_why(stwhy), .o_stall_n(stn),
        .o_sync(sync), .o_err(err), .o_synced(synced));

    int nrec = 0, nexp = 0, nw = 0, fails = 0, ntime = 0, nerr = 0;
    longint unsigned stall[8];
    initial foreach (stall[i]) stall[i] = 0;
    always @(posedge clk) if (RUN && !rst) begin
        if (tv) ntime++;
        if (stv) stall[stwhy] += stn;
        if (err) nerr++;
        if (rv) begin
            logic [113:0] e;
            logic ok;
            e = exp_r[nrec];
            // e = {flags[9:0] = {trap, priv[1:0], c32, cls[2:0], wv, tv, lost}, pc, word, cause (8 bits), tval}
            ok = nrec < nexp && rtrap == e[113] && rpriv == e[112:111] && rpc == e[103:72] && rlost == e[104];
            if (ok && !rtrap) ok = rc32 == e[110] && rcls == e[109:107] && rwv == e[106] && (!rwv || rword == e[71:40]);
            if (ok && rtrap)  ok = rcause == e[37:32] && rtv == e[105] && (!rtv || rtval == e[31:0]);
            if (!ok) begin
                if (fails < 5) $display("[rvt_decoder %s] MISMATCH record %0d: trap=%0d priv=%0d pc=%h c32=%0d cls=%0d wv=%0d word=%h cause=%h tv=%0d tval=%h lost=%0d, expected %h",
                    VEC, nrec, rtrap, rpriv, rpc, rc32, rcls, rwv, rword, rcause, rtv, rtval, rlost, e);
                fails++;
            end
            nrec++;
        end
    end

    initial if (RUN) begin
        int fd, r;
        string line;
        fd = $fopen({VEC, "_in.mem"}, "r");
        if (fd == 0) $fatal(1, "[rvt_decoder %s] cannot open %s_in.mem", VEC, VEC);
        while (!$feof(fd) && nw < MAXW) begin
            if ($fscanf(fd, "%h\n", win[nw]) == 1) nw++;
        end
        $fclose(fd);
        fd = $fopen({VEC, "_exp.mem"}, "r");
        if (fd == 0) $fatal(1, "[rvt_decoder %s] cannot open %s_exp.mem", VEC, VEC);
        while (!$feof(fd) && nexp < MAXR) begin
            if ($fscanf(fd, "%h\n", exp_r[nexp]) == 1) nexp++;
        end
        $fclose(fd);
        repeat (3) @(posedge clk);
        rst <= 0;
        for (int i = 0; i < nw; i++) begin
            @(posedge clk);
            in_valid <= 1; in_err <= win[i][9]; in_word <= win[i][8:0];
            if (($urandom % 4) == 0) begin
                @(posedge clk); in_valid <= 0;
            end
        end
        @(posedge clk); in_valid <= 0;
        repeat (4) @(posedge clk);
        // pipeline trace vectors: STALL cycles by reason (<VEC>_stall.mem, one hex per line)
        fd = $fopen({VEC, "_stall.mem"}, "r");
        if (fd != 0) begin
            for (int i = 0; i < 8; i++) begin
                longint unsigned want;
                r = $fscanf(fd, "%h\n", want);
                if (stall[i] != want) begin
                    $display("[rvt_decoder %s] STALL reason %0d: %0d cycles, expected %0d", VEC, i, stall[i], want);
                    fails++;
                end
            end
            $fclose(fd);
            $display("[rvt_decoder %s] STALL cycles %0d %0d %0d %0d %0d %0d %0d %0d", VEC,
                     stall[0], stall[1], stall[2], stall[3], stall[4], stall[5], stall[6], stall[7]);
        end
        $display("[rvt_decoder %s] %0d words, %0d records (expected %0d), %0d TIME, %0d errors, %0d mismatches",
                 VEC, nw, nrec, nexp, ntime, nerr, fails);
        if (fails != 0 || nrec != nexp || nexp == 0) $fatal(1, "[rvt_decoder %s] FAIL", VEC);
        $display("[rvt_decoder %s] PASS", VEC);
        $finish;
    end
endmodule
