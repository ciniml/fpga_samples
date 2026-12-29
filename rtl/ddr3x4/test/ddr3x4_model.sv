// SPDX-License-Identifier: BSL-1.0
// Copyright Kenta Ida 2026.
// Behavioural DDR3 SDRAM (x16) for the vector port of Ddr3x4Ctrl, synchronous to pclk = CK / 4.
//
// One pclk = 4 CK = 8 slots of half a CK. The command of CK c is vector index c; its CK edge is
// "slot" 2c + CK_ODD (see ddr3x4_ctrl.veryl). DQS slot j toggling relative to slot j - 1 is an edge in
// the middle of DQ slot j, so the write beat taken at that edge is the DQ value of slot j.
//
// Checked: RESET# / CKE / tXPR init timing, MRS values (CL, CWL, DLL on, BL8), tMRD / tMOD, ZQCL and
// tZQinit, tDLLK before the first read, ACT / RD / WR / PRE / PREA / REF with tRCD tRP tRC tRAS tRRD tFAW
// tWR tRTP tWTR tCCD RD->WR tRFC, refresh starvation (9 tREFI), the write DQS edges (exactly CWL after
// the command, preamble / postamble), DQ driven around every edge, bus contention, ODT high during
// write bursts (when odt_chk), MPR reads (MR3 A2: beats 0,1,0,1,... on every DQ, banks idle).
// Read data: beat b of DQ bit i is driven in slot edge + 2 CL + rd_delay_slots + rd_skew[2i +: 2] + b.
// Storage is sparse (associative array of 16-bit beats).
/* verilator lint_off WIDTHEXPAND */
/* verilator lint_off WIDTHTRUNC */
module ddr3x4_model #(
    parameter int ROW_BITS  = 14,
    parameter int COL_BITS  = 10,
    parameter int BANK_BITS = 3,
    parameter int CK_PS     = 2471,
    parameter int CL        = 7,
    parameter int CWL       = 6,
    parameter int CK_ODD    = 1,
    parameter int T_RCD_PS  = 13_750,
    parameter int T_RP_PS   = 13_750,
    parameter int T_RC_PS   = 52_500,
    parameter int T_RAS_PS  = 37_500,
    parameter int T_RRD_PS  = 10_000,
    parameter int T_FAW_PS  = 50_000,
    parameter int T_WR_PS   = 15_000,
    parameter int T_WTR_PS  = 7_500,
    parameter int T_RTP_PS  = 7_500,
    parameter int T_RFC_PS  = 160_000,
    parameter int T_REFI_PS = 7_800_000,
    parameter longint T_RESET_PS = 200_000_000,
    parameter longint T_CKE_PS   = 500_000_000,
    parameter bit VERBOSE   = 0
) (
    input  logic         clk,
    input  logic         rst,
    input  logic [2:0]   rd_delay_slots,
    input  logic [31:0]  rd_skew,
    input  logic         odt_chk,

    input  logic         reset_n,
    input  logic         cke,
    input  logic         odt,
    input  logic [3:0]   cs_n,
    input  logic [3:0]   ras_n,
    input  logic [3:0]   cas_n,
    input  logic [3:0]   we_n,
    input  logic [11:0]  ba,
    input  logic [55:0]  a,
    input  logic [127:0] dq_out,
    input  logic [3:0]   dq_oe,
    input  logic [15:0]  dm_out,
    input  logic [7:0]   dqs_out,
    input  logic [3:0]   dqs_oe,
    output logic [127:0] dq_in,

    output int           errors,
    output int           ref_count,
    output int           wr_bursts,
    output int           rd_bursts,
    output logic         init_done
);
    localparam int NB = 1 << BANK_BITS;
    function automatic longint ck(input longint ps);
        return (ps + CK_PS - 1) / CK_PS;
    endfunction
    function automatic longint mx(input longint x, input longint y);
        return x > y ? x : y;
    endfunction
    localparam longint K_RCD  = ck(T_RCD_PS);
    localparam longint K_RP   = ck(T_RP_PS);
    localparam longint K_RC   = ck(T_RC_PS);
    localparam longint K_RAS  = ck(T_RAS_PS);
    localparam longint K_RRD  = mx(4, ck(T_RRD_PS));
    localparam longint K_FAW  = ck(T_FAW_PS);
    localparam longint K_WR   = ck(T_WR_PS);
    localparam longint K_WTR  = mx(4, ck(T_WTR_PS));
    localparam longint K_RTP  = mx(4, ck(T_RTP_PS));
    localparam longint K_RFC  = ck(T_RFC_PS);
    localparam longint K_REFI = T_REFI_PS / CK_PS;
    localparam longint K_XPR  = mx(5, ck(T_RFC_PS + 10_000));
    localparam longint K_RESET = T_RESET_PS / CK_PS;
    localparam longint K_CKE   = T_CKE_PS / CK_PS;
    localparam longint K_MRD  = 4;
    localparam longint K_MOD  = 12;
    localparam longint K_ZQ   = 512;
    localparam longint K_DLLK = 512;

    logic [15:0] mem [longint];

    longint cycle;
    // init
    longint t_rst_lo, t_rst_hi, t_cke_hi, t_last_mrs, t_zq, t_dllrst, t_last_ref;
    logic   rst_q, cke_q, zq_done, mr_set [0:3];
    logic [13:0] mr [0:3];
    int     wr_mr;
    // banks
    logic   b_open [0:NB-1];
    logic [ROW_BITS-1:0] b_row [0:NB-1];
    longint t_act [0:NB-1], t_act_ok [0:NB-1], t_pre_ok [0:NB-1], t_ap [0:NB-1];
    longint t_acts [0:3];   // last four ACTs (tFAW)
    longint t_last_act, t_last_rd, t_last_wr, t_wr_end;
    // transfers
    typedef struct { logic v; longint t0; logic [ROW_BITS-1:0] row; logic [BANK_BITS-1:0] bank;
                     logic [COL_BITS-1:0] col; int beats; logic mpr; } xfer_t;
    xfer_t wq [0:7];
    xfer_t rq [0:7];
    // previous slot
    logic [15:0] p_dq; logic p_dq_oe; logic p_dqs; logic p_dqs_oe;
    logic [31:0] lfsr;

    task automatic err(input string m);
        errors++;
        $display("MODEL FAIL cycle %0d: %s", cycle, m);
    endtask

    function automatic longint baddr(input logic [ROW_BITS-1:0] r, input logic [BANK_BITS-1:0] b, input logic [COL_BITS-1:0] c);
        return (longint'(r) << (BANK_BITS + COL_BITS)) | (longint'(b) << COL_BITS) | longint'(c);
    endfunction

    task automatic reset_state();
        t_rst_lo = 0; t_rst_hi = -1; t_cke_hi = -1; t_last_mrs = -100000; t_zq = -1; t_dllrst = -1; t_last_ref = -1;
        rst_q = 1; cke_q = 0; zq_done = 0; init_done = 0; wr_mr = 0;
        for (int i = 0; i < 4; i++) begin mr_set[i] = 0; mr[i] = 0; t_acts[i] = -100000; end
        for (int b = 0; b < NB; b++) begin
            b_open[b] = 0; b_row[b] = 0; t_act[b] = -100000; t_act_ok[b] = 0; t_pre_ok[b] = 0; t_ap[b] = -1;
        end
        t_last_act = -100000; t_last_rd = -100000; t_last_wr = -100000; t_wr_end = -100000;
        for (int i = 0; i < 8; i++) begin wq[i].v = 0; rq[i].v = 0; end
        p_dq = 0; p_dq_oe = 0; p_dqs = 0; p_dqs_oe = 0;
    endtask

    initial begin
        errors = 0; ref_count = 0; wr_bursts = 0; rd_bursts = 0;
        lfsr = 32'h1234_5679; cycle = 0; dq_in = 0;
        reset_state();
    end

    function automatic logic all_idle(input longint n);
        for (int b = 0; b < NB; b++) if (b_open[b] || (t_ap[b] >= 0 && t_ap[b] > n)) return 0;
        return 1;
    endfunction

    task automatic do_ap(input longint n);
        for (int b = 0; b < NB; b++)
            if (t_ap[b] >= 0 && t_ap[b] <= n) begin b_open[b] = 0; t_act_ok[b] = mx(t_act_ok[b], t_ap[b] + K_RP); t_ap[b] = -1; end
    endtask

    task automatic push(ref xfer_t q [0:7], input xfer_t x);
        for (int i = 0; i < 8; i++) if (!q[i].v) begin q[i] = x; return; end
        err("transfer queue overflow");
    endtask

    // one command at CK n (index c of this cycle)
    task automatic command(input int c);
        longint n = 4 * cycle + c;
        logic [2:0] k = {ras_n[c], cas_n[c], we_n[c]};
        int b = int'(ba[3*c +: 3]);
        logic [13:0] ad = a[14*c +: 14];
        if (!reset_n || !cke || cs_n[c] || k == 3'b111) return;
        if (t_cke_hi < 0 || n - t_cke_hi < K_XPR) err("command before tXPR");
        if (t_last_ref >= 0 && n - t_last_ref < K_RFC) err("command within tRFC");
        if (k != 3'b000 && n - t_last_mrs < K_MOD) err("command within tMOD after MRS");
        if (t_zq >= 0 && n - t_zq < K_ZQ) err("command within tZQinit");
        do_ap(n);
        case (k)
        3'b000: begin // MRS
            if (n - t_last_mrs < K_MRD) err("MRS within tMRD");
            if (!all_idle(n)) err("MRS with a bank open");
            if (b > 3) err("MRS to BA > 3");
            else begin
                mr[b] = ad; mr_set[b] = 1;
                case (b)
                0: begin
                    if (ad[1:0] != 2'b00) err("MR0: BL must be fixed BL8");
                    if (ad[3]) err("MR0: sequential bursts only");
                    if ({ad[6:4], ad[2]} != {3'(CL - 4), 1'b0}) err($sformatf("MR0: CL field %b%b, expected CL %0d", ad[6:4], ad[2], CL));
                    case (ad[11:9]) 3'd1: wr_mr = 5; 3'd2: wr_mr = 6; 3'd3: wr_mr = 7; 3'd4: wr_mr = 8;
                        3'd5: wr_mr = 10; 3'd6: wr_mr = 12; 3'd7: wr_mr = 14; default: wr_mr = 16; endcase
                    if (wr_mr < K_WR) err("MR0: WR below tWR");
                    if (ad[8]) t_dllrst = n;
                end
                1: begin
                    if (ad[0]) err("MR1: DLL must be on");
                    if (ad[4:3] != 0) err("MR1: AL must be 0");
                    if (ad[7]) err("MR1: write leveling not modelled");
                    if (ad[12]) err("MR1: Qoff");
                end
                2: if (ad[5:3] != 3'(CWL - 5)) err($sformatf("MR2: CWL field %b, expected CWL %0d", ad[5:3], CWL));
                default: ;
                endcase
                if (VERBOSE) $display("[model] MR%0d = %h", b, ad);
            end
            t_last_mrs = n;
        end
        3'b110: begin // ZQCL
            if (!ad[10]) err("ZQCS not expected");
            if (!(mr_set[0] && mr_set[1] && mr_set[2] && mr_set[3])) err("ZQCL before all MRs");
            if (!all_idle(n)) err("ZQCL with a bank open");
            t_zq = n; zq_done = 1; t_last_ref = n; init_done = 1;
        end
        3'b001: begin // REF
            if (!all_idle(n)) err("REF with a bank open");
            for (int i = 0; i < NB; i++) if (n < t_act_ok[i]) err($sformatf("REF before tRP of bank %0d", i));
            if (mr[3][2]) err("REF in MPR mode");
            if (t_last_ref >= 0 && n - t_last_ref > 9 * K_REFI) err("refresh starved");
            t_last_ref = n; ref_count++;
        end
        3'b010: begin // PRE / PREA
            for (int i = 0; i < NB; i++) if ((ad[10] || i == b) && b_open[i]) begin
                if (n < t_pre_ok[i]) err($sformatf("PRE bank %0d before tRAS / tWR / tRTP", i));
                b_open[i] = 0; t_act_ok[i] = mx(t_act_ok[i], n + K_RP);
            end
        end
        3'b011: begin // ACT
            if (!zq_done) err("ACT before init");
            if (mr[3][2]) err("ACT in MPR mode");
            if (t_last_ref >= 0 && n - t_last_ref > 9 * K_REFI) err("refresh starved");
            if (b_open[b] || t_ap[b] >= 0) err($sformatf("ACT to open bank %0d", b));
            if (n < t_act_ok[b]) err($sformatf("ACT bank %0d before tRP", b));
            if (n - t_act[b] < K_RC) err($sformatf("ACT bank %0d before tRC", b));
            if (n - t_last_act < K_RRD) err("ACT before tRRD");
            if (n - t_acts[3] < K_FAW) err("tFAW");
            for (int i = 3; i > 0; i--) t_acts[i] = t_acts[i - 1];
            t_acts[0] = n; t_last_act = n;
            b_open[b] = 1; b_row[b] = ad[ROW_BITS-1:0]; t_act[b] = n; t_pre_ok[b] = n + K_RAS;
        end
        3'b101, 3'b100: begin // RD / WR
            xfer_t x;
            logic rd = k[0];
            logic mpr = mr[3][2];
            if (rd && (n - t_last_rd < 4 || n - t_last_wr < 4)) err("tCCD");
            if (!rd && (n - t_last_wr < 4)) err("tCCD");
            if (!rd && n - t_last_rd < CL + 6 - CWL) err("RD -> WR too close");
            if (rd && n < t_wr_end + K_WTR) err("tWTR");
            if (rd && (t_dllrst < 0 || n - t_dllrst < K_DLLK)) err("RD before tDLLK");
            if (ad[2:0] != 0) err("burst must start at an 8-aligned column");
            if (mpr) begin
                if (!rd) err("WR in MPR mode");
                if (!all_idle(n)) err("MPR read with a bank open");
            end else begin
                if (!b_open[b]) err($sformatf("%s to closed bank %0d", rd ? "RD" : "WR", b));
                if (n - t_act[b] < K_RCD) err("tRCD");
            end
            x.v = 1; x.row = b_row[b]; x.bank = b; x.col = ad[COL_BITS-1:0];
            x.beats = 0; x.mpr = mpr;
            if (rd) begin
                x.t0 = 2 * n + CK_ODD + 2 * CL;
                push(rq, x); rd_bursts++;
                t_last_rd = n;
                if (!mpr) t_pre_ok[b] = mx(t_pre_ok[b], n + K_RTP);
                if (!mpr && ad[10]) t_ap[b] = mx(t_pre_ok[b], n + K_RTP);
            end else begin
                x.t0 = 2 * n + CK_ODD + 2 * CWL;
                push(wq, x); wr_bursts++;
                t_last_wr = n; t_wr_end = n + CWL + 4;
                t_pre_ok[b] = mx(t_pre_ok[b], n + CWL + 4 + K_WR);
                if (ad[10]) t_ap[b] = mx(n + CWL + 4 + wr_mr, t_act[b] + K_RAS);
            end
        end
        default: err("unexpected command");
        endcase
    endtask

    task automatic slots();
        logic [127:0] nx = 0;
        for (int s = 0; s < 8; s++) begin
            longint g = 8 * cycle + s;
            logic [15:0] d = dq_out[16*s +: 16];
            logic oe = dq_oe[s/2];
            logic q = dqs_out[s];
            logic qoe = dqs_oe[s/2];
            logic [15:0] v = lfsr[15:0];
            logic [15:0] drv = 0;
            // ---- write capture: a DQS transition ----
            if (qoe && p_dqs_oe && q != p_dqs) begin
                int f = -1;
                for (int i = 0; i < 8; i++) if (wq[i].v && wq[i].beats < 8 && g == wq[i].t0 + wq[i].beats) begin f = i; break; end
                if (f < 0) err($sformatf("unexpected DQS edge at slot %0d", g));
                else begin
                    int kb = wq[f].beats;
                    longint ad = baddr(wq[f].row, wq[f].bank, wq[f].col + kb);
                    logic [15:0] old = mem.exists(ad) ? mem[ad] : 16'h0;
                    if (kb == 0 && !(p_dqs == 0 && q == 1)) err("first write DQS edge is not rising");
                    if (kb == 0 && !p_dqs_oe) err("no write preamble");
                    if (!oe) err($sformatf("DQ not driven at write beat %0d", kb));
                    if (odt_chk && !odt) err("ODT low during a write burst");
                    if (!dm_out[2*s]) old[7:0] = d[7:0];
                    if (!dm_out[2*s+1]) old[15:8] = d[15:8];
                    mem[ad] = old;
                    wq[f].beats++;
                    if (wq[f].beats == 8) wq[f].v = 0;
                end
            end
            // a write burst whose first edge did not come
            for (int i = 0; i < 8; i++) if (wq[i].v && g > wq[i].t0 + wq[i].beats) begin
                err($sformatf("write burst: DQS edge %0d missing (expected at slot %0d)", wq[i].beats, wq[i].t0 + wq[i].beats));
                wq[i].v = 0;
            end
            if (p_dqs_oe && !qoe && p_dqs) err("DQS released while high (no postamble)");
            if (qoe && !p_dqs_oe && q) err("DQS driven high without a preamble");
            // ---- read data ----
            for (int i = 0; i < 8; i++) if (rq[i].v) begin
                for (int bit_ = 0; bit_ < 16; bit_++) begin
                    longint rel = g - (rq[i].t0 + rd_delay_slots + rd_skew[2*bit_ +: 2]);
                    if (rel >= 0 && rel < 8) begin
                        logic [15:0] w;
                        longint ad = baddr(rq[i].row, rq[i].bank, rq[i].col + rel);
                        w = rq[i].mpr ? {16{rel[0]}} : (mem.exists(ad) ? mem[ad] : 16'hDEAD);
                        drv[bit_] = 1; v[bit_] = w[bit_];
                    end
                end
                if (g > rq[i].t0 + 8 + 7 + 3) rq[i].v = 0;
            end
            if (|drv && oe) err("bus contention: DQ driven during read data");
            if (|drv && qoe) err("bus contention: DQS driven during a read");
            lfsr = {lfsr[30:0], lfsr[31] ^ lfsr[21] ^ lfsr[1] ^ lfsr[0]};
            nx[16*s +: 16] = oe ? d : v;
            p_dq = d; p_dq_oe = oe; p_dqs = q; p_dqs_oe = qoe;
        end
        dq_in <= nx;
    endtask

    always @(posedge clk) begin
        if (rst) begin
            reset_state();
            cycle <= 0;
        end else begin
            longint n0 = 4 * cycle;
            // RESET# / CKE (per pclk)
            if (rst_q && !reset_n) t_rst_lo = n0;
            if (!rst_q && reset_n) begin
                t_rst_hi = n0;
                if (n0 - t_rst_lo < K_RESET) err("RESET# low too short");
            end
            if (!cke_q && cke) begin
                t_cke_hi = n0;
                if (!reset_n) err("CKE high while RESET# low");
                else if (t_rst_hi < 0 || n0 - t_rst_hi < K_CKE) err("CKE high too early after RESET#");
            end
            rst_q = reset_n; cke_q = cke;
            if (!reset_n) begin
                for (int i = 0; i < 4; i++) mr_set[i] = 0;
                zq_done = 0; init_done = 0;
            end
            for (int c = 0; c < 4; c++) command(c);
            slots();
            cycle <= cycle + 1;
        end
    end
endmodule
