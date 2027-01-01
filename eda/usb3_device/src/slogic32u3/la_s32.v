// SPDX-License-Identifier: BSL-1.0
// Copyright Kenta Ida 2026.
// SLogic32U3 logic analyzer front (usb3_device TARGET=slogic32u3 LA=1): rtl/la LaCore on the USB 3.0 pclk.
//
//   pclk 125 MHz (QPLL on the board's 200 MHz REFCLK1) -> pll_la400 (eda/slogic16u3_la) -> fclk 400 MHz
//   -> CLKDIV /4 -> sclk 100 MHz; IDES8 on fclk (DDR: 800 MS/s, 8 samples per sclk) per channel.
//   LaCore NG = 4: groups A..D = CH0..7, CH8..15, CH16..23, CH24..31. The board has no separate clock inputs: the
//   clock input of group g is its own CH7 (CH7 / CH15 / CH23 / CH31; ck_sel = 1 takes the partner group's).
//   Threshold: F15's PWM is inverted and filtered on the board into the bank VREFs (VREF ~ 3.3 V x (1 - d),
//   threshold ~ 6.6 V x (1 - d): 2026-12-24 against sigrok), so LaCore's PWM goes out inverted: register 0x10
//   then means threshold ~ 6.6 V x duty, as on the SLogic16U3.
//   Stream (two 32-bit words a clock, pclk) through a 4-word queue to Usb3Device's word input.
//   LA_DDR: LaCore DDR = 1, the group streams through the board's DDR3 (256 MiB; ../slogic32u3_ddr3 ddr3x4_sys.v,
//   CK 405 MHz from the internal oscillator). Vendor registers: 0x40 W op word [15:0], 0x41 W op word [30:16]
//   and go (ddr3x4_sys.v operations, host/ddr3x4.py --usb), 0x42 W status word index (0..12); R 0x40..0x4F
//   that 32-bit word of the 416-bit status (word 0 = the low bits).
//   LaCore's 0x30 [0] puts the LA on the memory (once calibrated).
`default_nettype none
module la_s32 (
    input  wire        pclk,
    input  wire        prst,
    input  wire [31:0] la_ch,
    output wire        vref_pwm,
    input  wire        reg_wr,
    input  wire [7:0]  reg_addr,
    input  wire [15:0] reg_wdata,
    output wire [31:0] reg_rdata,
    output wire        dw_valid,
    output wire [31:0] dw_data,
    input  wire        dw_ready,
    output wire        dw_two,      // dw_hi is the word after dw_data (Usb3Device i_txw_two)
    output wire [31:0] dw_hi,
    input  wire        dw_two_ok,   // the device takes both words when ready (o_txw_two)
    output wire        active,
    output wire        s_lock,
    output wire        srst
`ifdef LA_DDR
    , input  wire        osc
    , output wire [13:0] ddr_addr, output wire [2:0] ddr_ba, output wire ddr_cs_n, output wire ddr_ras_n
    , output wire ddr_cas_n, output wire ddr_we_n, output wire ddr_ck, output wire ddr_cke, output wire ddr_odt
    , output wire ddr_reset_n, output wire [1:0] ddr_dm, inout wire [15:0] ddr_dq, inout wire [1:0] ddr_dqs
    , output wire [2:0] ddr_tie
`endif
);
    // ---------------------------------------------------------------- sample clocks
    wire fclk_pll;
    pll_la400 u_pll_la (.lock(s_lock), .clkout0(fclk_pll), .clkin(pclk), .reset(prst));
    reg [7:0] lock_cnt = 8'd0;   // pclk
    always @(posedge pclk) begin
        if (prst || !s_lock) lock_cnt <= 8'd0;
        else if (!lock_cnt[7]) lock_cnt <= lock_cnt + 8'd1;
    end
    wire div_resetn = lock_cnt[7];
    wire fclk, sclk /* synthesis syn_keep=1 */;
    DHCE u_dhce (.CLKIN(fclk_pll), .CEN(1'b0), .CLKOUT(fclk));
    CLKDIV u_clkdiv (.HCLKIN(fclk), .RESETN(div_resetn), .CALIB(1'b0), .CLKOUT(sclk));
    defparam u_clkdiv.DIV_MODE = "4";
    reg [2:0]  dr_s = 3'd0;
    reg [10:0] srst_cnt = 11'd0;
    always @(posedge sclk or negedge div_resetn) begin
        if (!div_resetn) begin dr_s <= 3'd0; srst_cnt <= 11'd0; end
        else begin
            dr_s <= {dr_s[1:0], 1'b1};
            if (dr_s[2] && !srst_cnt[10]) srst_cnt <= srst_cnt + 11'd1;
        end
    end
    assign srst = !srst_cnt[10];

    // ---------------------------------------------------------------- input samplers (Q0 = earliest sample)
    wire [7:0] q [0:31];
    genvar c;
    generate for (c = 0; c < 32; c = c + 1) begin : g_ides
        IDES8 u_ides (.D(la_ch[c]), .FCLK(fclk), .PCLK(sclk), .CALIB(1'b0), .RESET(srst),
            .Q0(q[c][0]), .Q1(q[c][1]), .Q2(q[c][2]), .Q3(q[c][3]), .Q4(q[c][4]), .Q5(q[c][5]), .Q6(q[c][6]), .Q7(q[c][7]));
    end endgenerate
    // LaCore's layout: group g's sample i in raw[g][8i+7:8i], channel c of the group in bit c; clock input = its CH7
    reg [3:0][63:0] raw = 256'd0;
    reg [3:0][7:0]  ck = 32'd0;
    integer g, i, k;
    always @(posedge sclk) begin
        for (g = 0; g < 4; g = g + 1) begin
            for (i = 0; i < 8; i = i + 1)
                for (k = 0; k < 8; k = k + 1)
                    raw[g][i*8 + k] <= q[g*8 + k][i];
            ck[g] <= q[g*8 + 7];
        end
    end

    // ---------------------------------------------------------------- core
    wire la_tvalid, la_tready, la_tlast, la_two; wire [31:0] la_tdata, la_tdata_hi;
    reg [2:0] slock_s = 3'd0;
    always @(posedge pclk) slock_s <= {slock_s[1:0], !srst};
    wire la_pwm;
`ifndef LA_TIMEOUT
`define LA_TIMEOUT 2500
`endif
`ifdef LA_DDR
    // ---------------------------------------------------------------- DDR3 (ddr3x4_sys.v)
    assign ddr_tie = 3'b011;
    reg        op_t = 1'b0;
    reg [15:0] op_lo = 16'd0;
    reg [30:0] op_w = 31'd0;
    always @(posedge pclk) begin
        if (reg_wr && reg_addr == 8'h40) op_lo <= reg_wdata;
        if (reg_wr && reg_addr == 8'h41) begin op_w <= {reg_wdata[14:0], op_lo}; op_t <= !op_t; end
    end
    wire [415:0] d_status;
    wire dclk, drst, d_ready, mem_en, mq_valid, mq_ready, mq_we, md_valid;
    wire [23:0] mq_addr; wire [127:0] mq_wdata, md_data;
`ifdef DDR_NO_BIST
    ddr3x4_sys #(.NO_BIST(1)) u_ddr (   // (a parameter: ddr3x4_sys.v is compiled before defines_gen.v)
`else
    ddr3x4_sys u_ddr (
`endif
        .osc(osc), .pll_ref(osc), .i_op_t(op_t), .i_op_w(op_w), .o_status(d_status),
        .o_pclk(dclk), .o_rst(drst), .o_ready(d_ready),
        .i_user(mem_en), .i_req_valid(mq_valid), .o_req_ready(mq_ready), .i_req_we(mq_we), .i_req_addr(mq_addr),
        .i_req_wdata(mq_wdata), .o_rd_valid(md_valid), .o_rd_data(md_data),
        .ddr_addr(ddr_addr), .ddr_ba(ddr_ba), .ddr_cs_n(ddr_cs_n), .ddr_ras_n(ddr_ras_n), .ddr_cas_n(ddr_cas_n),
        .ddr_we_n(ddr_we_n), .ddr_ck(ddr_ck), .ddr_cke(ddr_cke), .ddr_odt(ddr_odt), .ddr_reset_n(ddr_reset_n),
        .ddr_dm(ddr_dm), .ddr_dq(ddr_dq), .ddr_dqs(ddr_dqs));
    // status (quasi-static) sampled into pclk; the register read picks a word
    reg [415:0] d_st = 416'd0;
    always @(posedge pclk) d_st <= d_status;
    // status word: written index (0x42), read back at any of 0x40..0x4F (a register: the read mux stays 2:1)
    reg  [3:0]  d_idx = 4'd0;
    reg  [31:0] d_word = 32'd0;
    always @(posedge pclk) begin
        if (reg_wr && reg_addr == 8'h42) d_idx <= reg_wdata[3:0];
        d_word <= d_st[32 * (d_idx > 4'd12 ? 4'd12 : d_idx) +: 32];
    end
    wire [31:0] la_rdata;
    // registered: Usb3Device takes the read data at least two clocks after wIndex settles (the SETUP
    // packet's second word, then its end, then the request decode)
    reg  [31:0] rdata_r = 32'd0;
    always @(posedge pclk) rdata_r <= (reg_addr[7:4] == 4'h4) ? d_word : la_rdata;
    assign reg_rdata = rdata_r;
`else
    wire [31:0] la_rdata;
    assign reg_rdata = la_rdata;
    wire dclk = 1'b0, drst = 1'b1, d_ready = 1'b0, mq_ready = 1'b0, md_valid = 1'b0;
    wire [127:0] md_data = 128'd0;
    wire mem_en, mq_valid, mq_we; wire [23:0] mq_addr; wire [127:0] mq_wdata;
`endif
    LaCore #(.NG(4), .FIFO_AW(11), .BLK(256), .TIMEOUT(`LA_TIMEOUT), .W2(1'b1)
`ifdef LA_DDR
        , .DDR(1'b1), .ABITS(24)
`endif
    ) u_la (
        .i_uclk(pclk), .i_urst(prst),
        .i_reg_wr(reg_wr), .i_reg_addr(reg_addr), .i_reg_wdata(reg_wdata), .o_reg_rdata(la_rdata),
        .o_tvalid(la_tvalid), .o_tdata(la_tdata), .o_tdata_hi(la_tdata_hi), .o_two(la_two), .o_tlast(la_tlast), .i_tready(la_tready),
        .o_pwm(la_pwm), .o_active(active), .i_salive(slock_s[2]),
        .i_sclk(sclk), .i_srst(srst), .i_raw(raw), .i_ck(ck),
        .i_dclk(dclk), .i_drst(drst), .i_mready(d_ready), .o_mreq_valid(mq_valid), .i_mreq_ready(mq_ready),
        .o_mreq_we(mq_we), .o_mreq_addr(mq_addr), .o_mreq_wdata(mq_wdata), .i_mrd_valid(md_valid), .i_mrd_data(md_data),
        .o_mem_en(mem_en));
    assign vref_pwm = ~la_pwm;

    // word queue (4 words): LaCore gives a beat (two words) or a header word a clock, Usb3Device takes two
    // words or one (o_txw_two: only at an even word of its buffer). LaCore's ready is the registered fill
    // (room for two), so the device's ready does not run through LaFramer into the FIFO pointers.
    reg [31:0] wq0 = 32'd0, wq1 = 32'd0, wq2 = 32'd0, wq3 = 32'd0;   // (registers: two writes a clock)
    reg [1:0] wq_rp = 2'd0, wq_wp = 2'd0; reg [2:0] wq_n = 3'd0;
    wire wq_push = la_tvalid && la_tready;
    wire [1:0] wq_pn = !wq_push ? 2'd0 : la_two ? 2'd2 : 2'd1;
    wire wq_pop = dw_valid && dw_ready;
    wire [1:0] wq_qn = !wq_pop ? 2'd0 : (dw_two && dw_two_ok) ? 2'd2 : 2'd1;
    assign la_tready = wq_n <= 3'd2;
    assign dw_valid = wq_n != 3'd0;
    assign dw_two = wq_n >= 3'd2;
    wire [1:0] wq_rp1 = wq_rp + 2'd1, wq_wp1 = wq_wp + 2'd1;
    assign dw_data = wq_rp == 2'd0 ? wq0 : wq_rp == 2'd1 ? wq1 : wq_rp == 2'd2 ? wq2 : wq3;
    assign dw_hi = wq_rp1 == 2'd0 ? wq0 : wq_rp1 == 2'd1 ? wq1 : wq_rp1 == 2'd2 ? wq2 : wq3;
    always @(posedge pclk) begin
        if (wq_push && wq_wp == 2'd0) wq0 <= la_tdata; else if (wq_push && la_two && wq_wp1 == 2'd0) wq0 <= la_tdata_hi;
        if (wq_push && wq_wp == 2'd1) wq1 <= la_tdata; else if (wq_push && la_two && wq_wp1 == 2'd1) wq1 <= la_tdata_hi;
        if (wq_push && wq_wp == 2'd2) wq2 <= la_tdata; else if (wq_push && la_two && wq_wp1 == 2'd2) wq2 <= la_tdata_hi;
        if (wq_push && wq_wp == 2'd3) wq3 <= la_tdata; else if (wq_push && la_two && wq_wp1 == 2'd3) wq3 <= la_tdata_hi;
        if (prst) begin
            wq_rp <= 2'd0; wq_wp <= 2'd0; wq_n <= 3'd0;
        end else begin
            wq_wp <= wq_wp + wq_pn;
            wq_rp <= wq_rp + wq_qn;
            wq_n <= wq_n + wq_pn - wq_qn;
        end
    end
endmodule
`default_nettype wire
