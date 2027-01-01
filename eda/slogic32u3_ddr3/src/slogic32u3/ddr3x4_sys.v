// SPDX-License-Identifier: BSL-1.0
// Copyright Kenta Ida 2026.
// SLogic32U3 DDR3 subsystem with the own controller: PLL (pll_x4), the IOLOGIC start-up, rtl/ddr3x4
// Ddr3x4Ctrl + Ddr3x4PhyGw5a at a 1:4 ratio (CK ~405 MHz, DDR3-800 data rate, CL 7 / CWL 6, DLL on),
// Ddr3x4Bist, and the operation word interface of host/ddr3x4.py (used by top_x4.v over JTAG and by the
// logic analyzer, eda/usb3_device la_s32.v, over USB vendor registers).
//
// Operation word w[30:0] (held in i_op_w, announced by a toggle of i_op_t; both may come from any
// clock domain): w[30:27] = op, w[26:0] = arg:
//   1 start   arg[1:0] mode (bit 0 write pass, bit 1 read / compare pass), arg[6:2] log2 bursts, arg[14:7] seed
//   2 base    arg[23:0] first burst address
//   3 cfg     arg[4:0] rd_lat, arg[7:5] wr_dq_ofs, arg[10:8] wr_dqs_ofs, arg[11] odt_en, arg[13:12] tweak
//   4 rd_sel  arg[3:0] DQ bit, arg[8:4] slot select, arg[9] all bits
//   5 dly     arg[3:0] DQ bit, arg[11:4] IODELAY step, arg[12] all bits (loaded into the IODELAYs)
//   6 mrs     arg[16:14] BA, arg[13:0] value
//   7 reset   controller and DRAM re-init (arg ignored)
//   8 ckph    CK PLL phase steps (X4_CKSRC = 1 only): arg[0] direction, arg[8:1] count
//   10 pll    PLL reset (~1 us): everything restarts as after a load
//   11 / 12   output slot delay (bank 8 / 9 pins, one pin)   13 / 14 output IODELAY steps (banks / CK, one pin)
//   15 a8     the ball of the logical A8 swapped with A9 / A11 / A13 (arg[1:0], diagnosis)
// o_status (pclk registers, quasi-static; sample twice): {cap 128, err_bits 128, ref_count 16, rd_cyc 32,
// wr_cyc 32, err_addr 24, err_cnt 32, done_cnt 4, busy, mpr, init_done, lock, magic 16'hDD34} = 416 bits.
//
// User port (o_pclk domain): while i_user is set, the controller's request port is the user's (Ddr3x4Ctrl
// semantics, reads come back on o_rd_valid / o_rd_data in order), else the BIST's.
`default_nettype none
module ddr3x4_sys #(
    parameter CKPH  = 6,      // CK clock phase (X4_CKSRC = 1), PLL steps
    parameter CKODD = 1,      // CK pattern of the PHY
    parameter CMD2T = 0,
    parameter CKSRC = 0,      // 0 = the CK OSER8 on fclk (the CLKDIV source), 1 = on its own PLL output
    parameter DQSSRC = 1,     // 1 = DQS on fclk90
    parameter [25:0] BANK8 = 26'b00_1111_0011_1111_1001_0000_0011, // PHY output pins in bank 8
    parameter NO_BIST = 0     // 1: no Ddr3x4Bist (area; operation 1 does nothing), the user port only
) (
    input  wire        osc,            // free-running clock (the internal oscillator)
    input  wire        pll_ref,        // PLL reference (52.79 MHz for the pll_x4 settings)
    input  wire        i_op_t,
    input  wire [30:0] i_op_w,
    output wire [415:0] o_status,
    output wire        o_pclk,
    output wire        o_rst,          // o_pclk domain, controller in reset
    output wire        o_ready,        // o_pclk domain: initialised (not in MPR mode)
    input  wire        i_user,
    input  wire        i_req_valid,
    output wire        o_req_ready,
    input  wire        i_req_we,
    input  wire [23:0] i_req_addr,
    input  wire [127:0] i_req_wdata,
    output wire        o_rd_valid,
    output wire [127:0] o_rd_data,
    output wire [13:0] ddr_addr,
    output wire [2:0]  ddr_ba,
    output wire        ddr_cs_n,
    output wire        ddr_ras_n,
    output wire        ddr_cas_n,
    output wire        ddr_we_n,
    output wire        ddr_ck,
    output wire        ddr_cke,
    output wire        ddr_odt,
    output wire        ddr_reset_n,
    output wire [1:0]  ddr_dm,
    inout  wire [15:0] ddr_dq,
    inout  wire [1:0]  ddr_dqs
);
    wire lock, fclk, fclk90, fclk_ck, pclk;
    wire fclk_pll, fclk90_pll, fclk_ck_pll;
    wire ck_clk  = CKSRC  ? fclk_ck : fclk;
    wire dqs_clk = DQSSRC ? fclk90  : fclk;
    wire pll_rst;
    assign o_pclk = pclk;
    reg [77:0] out_dly = 78'd0;
    // output IODELAY of the command pins and CK: 48 steps (~0.6 ns, a quarter CK at 405 MHz) puts CK
    // on the DQS (fclk90) edges for the writes with the commands still centred on CK (2026-12-24)
    reg [207:0] out_step = {26{8'd48}};
    reg [7:0]  ck_step = 8'd48;
    reg        odly_load = 1'b0;
    reg         ps_dir = 1'b0, ps_pulse = 1'b0;
    reg [7:0]   ps_n = 8'd0;
    reg [4:0]   ps_t = 5'd0;
    pll_x4 #(.PH2_COARSE(CKPH / 8), .PH2_FINE(CKPH % 8)) u_pll (.lock(lock), .clkout0(fclk_pll), .clkout1(fclk90_pll), .clkout2(fclk_ck_pll), .clkin(pll_ref),
        .psdir(ps_dir), .pspulse(ps_pulse), .reset(pll_rst));
    // IOLOGIC start-up (the Gowin way): the fast clocks are stopped (DHCE) while CLKDIV and every
    // OSER8 / IDES8 leave reset, then started again, so all serializers begin on the same fclk edge.
    // Runs after each PLL lock (and op 10, which resets the PLL), in the osc domain.
    reg [2:0] lock_o = 3'b000;
    reg [7:0] io_seq = 8'd0;
    reg       io_rst = 1'b1, clk_stop = 1'b1;
    always @(posedge osc) begin
        lock_o <= {lock_o[1:0], lock};
        if (!lock_o[2]) begin io_seq <= 8'd0; io_rst <= 1'b1; clk_stop <= 1'b1; end
        else if (io_seq != 8'hFF) begin
            io_seq <= io_seq + 8'd1;
            if (io_seq == 8'd32) io_rst <= 1'b0;      // reset released with the clocks stopped
            if (io_seq == 8'd64) clk_stop <= 1'b0;    // then the clocks start
        end
    end
    DHCE u_ce0 (.CLKIN(fclk_pll), .CEN(clk_stop), .CLKOUT(fclk));
    DHCE u_ce1 (.CLKIN(fclk90_pll), .CEN(clk_stop), .CLKOUT(fclk90));
    DHCE u_ce2 (.CLKIN(fclk_ck_pll), .CEN(clk_stop), .CLKOUT(fclk_ck));
    CLKDIV #(.DIV_MODE("4")) u_div (.HCLKIN(fclk), .RESETN(!io_rst), .CALIB(1'b0), .CLKOUT(pclk));

    // ---- operation word: the toggle synchronised to osc (op 10) and to pclk (the rest)
    reg [2:0] op_o = 3'd0;
    always @(posedge osc) op_o <= {op_o[1:0], i_op_t};
    // op 10: PLL reset for ~1 us, everything restarts as after a load
    reg [5:0] pll_rc = 6'd63;
    always @(posedge osc) begin
        if (op_o[2] != op_o[1] && i_op_w[30:27] == 4'd10) pll_rc <= 6'd0;
        else if (pll_rc != 6'd63) pll_rc <= pll_rc + 6'd1;
    end
    assign pll_rst = pll_rc != 6'd63;
    reg [2:0] op_s = 3'd0;
    reg [30:0] op_wp = 31'd0;
    always @(posedge pclk) begin
        op_s <= {op_s[1:0], i_op_t};
        if (op_s[1] != op_s[0]) op_wp <= i_op_w;   // (held by the sender, settled a clock before)
    end
    wire op_go = op_s[2] != op_s[1];
    wire [3:0]  op  = op_wp[30:27];
    wire [26:0] arg = op_wp[26:0];

    // ---- reset: IOLOGIC start-up, op 7
    reg [7:0] rst_cnt = 8'd0;
    always @(posedge pclk or posedge io_rst) begin
        if (io_rst) rst_cnt <= 8'd0;
        else if (op_go && op == 4'd7) rst_cnt <= 8'd0;
        else if (!rst_cnt[7]) rst_cnt <= rst_cnt + 8'd1;
    end
    wire rst = !rst_cnt[7];
    assign o_rst = rst;

    // ---- configuration
    reg [4:0]   rd_lat = 5'd6;
    reg [2:0]   wr_dq_ofs = 3'd2, wr_dqs_ofs = 3'd2;
    reg         odt_en = 1'b0;
    reg  [1:0]  tweak = 2'd0;
    reg [79:0]  rd_sel = 80'd0;
    reg [127:0] dly = 128'd0;
    reg         dly_load = 1'b0;
    reg         bist_go = 1'b0;
    reg [1:0]   b_mode = 2'd3;
    reg [4:0]   b_log2 = 5'd10;
    reg [7:0]   b_seed = 8'd1;
    reg [23:0]  b_base = 24'd0;
    reg         mrs_v = 1'b0;
    reg [2:0]   mrs_ba = 3'd0;
    reg [13:0]  mrs_a = 14'd0;
    reg  [1:0]  a8_sw = 2'd0;
    wire        mrs_rdy;
    integer k;
    always @(posedge pclk) begin
        bist_go <= 1'b0; dly_load <= 1'b0; odly_load <= 1'b0;
        if (mrs_rdy) mrs_v <= 1'b0;
        if (op_go) case (op)
            4'd1: begin bist_go <= 1'b1; b_mode <= arg[1:0]; b_log2 <= arg[6:2]; b_seed <= arg[14:7]; end
            4'd2: b_base <= arg[23:0];
            4'd3: begin rd_lat <= arg[4:0]; wr_dq_ofs <= arg[7:5]; wr_dqs_ofs <= arg[10:8]; odt_en <= arg[11]; tweak <= arg[13:12]; end
            4'd4: for (k = 0; k < 16; k = k + 1) if (arg[9] || arg[3:0] == k) rd_sel[5*k +: 5] <= arg[8:4];
            4'd5: begin
                for (k = 0; k < 16; k = k + 1) if (arg[12] || arg[3:0] == k) dly[8*k +: 8] <= arg[11:4];
                dly_load <= 1'b1;
            end
            4'd6: begin mrs_v <= 1'b1; mrs_ba <= arg[16:14]; mrs_a <= arg[13:0]; end
            4'd8: begin ps_dir <= arg[0]; ps_n <= arg[8:1]; end
            4'd11: for (k = 0; k < 26; k = k + 1)
                if ((arg[3] && BANK8[k]) || (arg[4] && !BANK8[k])) out_dly[3*k +: 3] <= arg[2:0];
            4'd12: for (k = 0; k < 26; k = k + 1) if (arg[7:3] == k) out_dly[3*k +: 3] <= arg[2:0];
            4'd13: begin
                for (k = 0; k < 26; k = k + 1)
                    if ((arg[8] && BANK8[k]) || (arg[9] && !BANK8[k])) out_step[8*k +: 8] <= arg[7:0];
                if (arg[10]) ck_step <= arg[7:0];
                odly_load <= 1'b1;
            end
            4'd14: begin
                for (k = 0; k < 26; k = k + 1) if (arg[12:8] == k) out_step[8*k +: 8] <= arg[7:0];
                odly_load <= 1'b1;
            end
            4'd15: a8_sw <= arg[1:0];
            default: ;
        endcase
        // op 8: ps_n PLL phase steps of the CK clock (clkout2), 16 pclk per pulse
        ps_t <= ps_t + 5'd1;
        if (ps_t == 5'd0 && ps_n != 8'd0) ps_pulse <= 1'b1;
        if (ps_t == 5'd16 && ps_pulse) begin ps_pulse <= 1'b0; ps_n <= ps_n - 8'd1; end
    end
    // the IODELAY load a few cycles after the value (VALUE toggles in the PHY)
    reg [3:0] dly_load_d = 4'd0, odly_load_d = 4'd0;
    always @(posedge pclk) begin dly_load_d <= {dly_load_d[2:0], dly_load}; odly_load_d <= {odly_load_d[2:0], odly_load}; end

    // ---- controller, PHY, test
    wire        req_valid, req_ready, req_we, rd_valid, init_done, mpr_mode;
    wire [23:0] req_addr;
    wire [127:0] req_wdata, rd_data;
    wire [15:0] ref_count;
    wire        reset_n_v, cke_v, odt_v;
    wire [3:0]  cs_v, ras_v, cas_v, we_v, dq_oe_v, dqs_oe_v;
    wire [11:0] ba_v;
    wire [55:0] a_v;
    reg  [55:0] a_p;
    integer c;
    always @* begin
        a_p = a_v;
        for (c = 0; c < 4; c = c + 1) begin
            case (a8_sw)
                2'd1: begin a_p[14*c + 8] = a_v[14*c + 9];  a_p[14*c + 9]  = a_v[14*c + 8]; end
                2'd2: begin a_p[14*c + 8] = a_v[14*c + 11]; a_p[14*c + 11] = a_v[14*c + 8]; end
                2'd3: begin a_p[14*c + 8] = a_v[14*c + 13]; a_p[14*c + 13] = a_v[14*c + 8]; end
                default: ;
            endcase
        end
    end
    wire [127:0] dq_out_v, dq_in_v;
    wire [15:0] dm_v;
    wire [7:0]  dqs_v;
    wire        b_req_valid, b_req_we;
    wire [23:0] b_req_addr;
    wire [127:0] b_req_wdata;
    // (NO_BIST: the user port only)
    assign req_valid = i_user ? i_req_valid : b_req_valid;
    assign req_we    = (i_user || NO_BIST) ? i_req_we    : b_req_we;
    assign req_addr  = (i_user || NO_BIST) ? i_req_addr  : b_req_addr;
    assign req_wdata = (i_user || NO_BIST) ? i_req_wdata : b_req_wdata;
    assign o_req_ready = i_user && req_ready;
    wire b_req_ready = !i_user && req_ready;
    assign o_rd_valid = rd_valid && i_user;   // (the BIST's reads are its own)
    assign o_rd_data  = rd_data;
    assign o_ready = init_done && !mpr_mode && !rst;
    Ddr3x4Ctrl #(.CK_ODD(CKODD), .CMD_2T(CMD2T)) u_ctrl (
        .i_clk(pclk), .i_rst(rst),
        .i_req_valid(req_valid), .o_req_ready(req_ready), .i_req_we(req_we), .i_req_addr(req_addr),
        .i_req_wdata(req_wdata), .i_req_wmask(16'd0), .o_rd_valid(rd_valid), .o_rd_data(rd_data),
        .i_mrs_valid(mrs_v), .o_mrs_ready(mrs_rdy), .i_mrs_ba(mrs_ba), .i_mrs_a(mrs_a),
        .i_rd_lat(rd_lat), .i_rd_sel(rd_sel), .i_wr_dq_ofs(wr_dq_ofs), .i_wr_dqs_ofs(wr_dqs_ofs), .i_odt_en(odt_en), .i_tweak(tweak),
        .o_init_done(init_done), .o_mpr_mode(mpr_mode), .o_ref_count(ref_count),
        .o_reset_n(reset_n_v), .o_cke(cke_v), .o_odt(odt_v), .o_cs_n(cs_v), .o_ras_n(ras_v), .o_cas_n(cas_v),
        .o_we_n(we_v), .o_ba(ba_v), .o_a(a_v), .o_dq_out(dq_out_v), .o_dq_oe(dq_oe_v), .o_dm_out(dm_v),
        .o_dqs_out(dqs_v), .o_dqs_oe(dqs_oe_v), .i_dq_in(dq_in_v));
    Ddr3x4PhyGw5a #(.CK_ODD(CKODD)) u_phy (
        .i_pclk(pclk), .i_fclk(fclk), .i_fclk90(dqs_clk), .i_fclk_ck(ck_clk), .i_out_dly(out_dly), .i_out_step(out_step), .i_ck_step(ck_step), .i_odly_load(odly_load_d[3]),
        .i_rst(io_rst),
        .i_reset_n(reset_n_v), .i_cke(cke_v), .i_odt(odt_v), .i_cs_n(cs_v), .i_ras_n(ras_v), .i_cas_n(cas_v),
        .i_we_n(we_v), .i_ba(ba_v), .i_a(a_p), .i_dq_out(dq_out_v), .i_dq_oe(dq_oe_v), .i_dm_out(dm_v),
        .i_dqs_out(dqs_v), .i_dqs_oe(dqs_oe_v), .o_dq_in(dq_in_v), .i_dly(dly), .i_dly_load(dly_load_d[3]),
        .o_ddr_ck(ddr_ck), .o_ddr_reset_n(ddr_reset_n), .o_ddr_cke(ddr_cke), .o_ddr_odt(ddr_odt),
        .o_ddr_cs_n(ddr_cs_n), .o_ddr_ras_n(ddr_ras_n), .o_ddr_cas_n(ddr_cas_n), .o_ddr_we_n(ddr_we_n),
        .o_ddr_ba(ddr_ba), .o_ddr_a(ddr_addr), .o_ddr_dm(ddr_dm), .io_ddr_dq(ddr_dq), .io_ddr_dqs(ddr_dqs));

    wire        b_busy;
    wire [3:0]  b_done;
    wire [31:0] b_err, b_wcyc, b_rcyc;
    wire [23:0] b_eaddr;
    wire [127:0] b_ebits, b_cap;
    generate if (NO_BIST) begin : g_nobist
    assign b_busy = 1'b0; assign b_done = 4'd0; assign b_err = 32'd0; assign b_wcyc = 32'd0; assign b_rcyc = 32'd0;
    assign b_eaddr = 24'd0; assign b_ebits = 128'd0; assign b_cap = 128'd0;
    assign b_req_valid = 1'b0; assign b_req_we = 1'b0; assign b_req_addr = 24'd0; assign b_req_wdata = 128'd0;
    end else begin : g_bist
    Ddr3x4Bist u_bist (
        .i_clk(pclk), .i_rst(rst),
        .i_start(bist_go && !i_user), .i_mode(b_mode), .i_log2(b_log2), .i_base(b_base), .i_seed(b_seed),
        .o_busy(b_busy), .o_done_cnt(b_done), .o_err_cnt(b_err), .o_err_addr(b_eaddr), .o_err_bits(b_ebits),
        .o_cap(b_cap), .o_wr_cyc(b_wcyc), .o_rd_cyc(b_rcyc),
        .o_req_valid(b_req_valid), .i_req_ready(b_req_ready), .o_req_we(b_req_we), .o_req_addr(b_req_addr),
        .o_req_wdata(b_req_wdata), .i_rd_valid(rd_valid && !i_user), .i_rd_data(rd_data));
    end endgenerate

    reg [415:0] st = 416'd0;
    always @(posedge pclk)
        st <= {b_cap, b_ebits, ref_count, b_rcyc, b_wcyc, b_eaddr, b_err, b_done, b_busy, mpr_mode, init_done, lock, 16'hDD34};
    assign o_status = st;
endmodule
`default_nettype wire
