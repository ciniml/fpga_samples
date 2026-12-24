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
//   Stream (32 bits, pclk) through a 2-entry register slice to Usb3Device's word input.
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
    output wire        active,
    output wire        s_lock,
    output wire        srst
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
    wire la_tvalid, la_tready, la_tlast; wire [31:0] la_tdata;
    reg [2:0] slock_s = 3'd0;
    always @(posedge pclk) slock_s <= {slock_s[1:0], !srst};
    wire la_pwm;
`ifndef LA_TIMEOUT
`define LA_TIMEOUT 2500
`endif
    LaCore #(.NG(4), .FIFO_AW(11), .BLK(256), .TIMEOUT(`LA_TIMEOUT)) u_la (
        .i_uclk(pclk), .i_urst(prst),
        .i_reg_wr(reg_wr), .i_reg_addr(reg_addr), .i_reg_wdata(reg_wdata), .o_reg_rdata(reg_rdata),
        .o_tvalid(la_tvalid), .o_tdata(la_tdata), .o_tlast(la_tlast), .i_tready(la_tready),
        .o_pwm(la_pwm), .o_active(active), .i_salive(slock_s[2]),
        .i_sclk(sclk), .i_srst(srst), .i_raw(raw), .i_ck(ck));
    assign vref_pwm = ~la_pwm;

    // register slice (2 entries): Usb3Device's ready does not run through LaFramer into the FIFO pointers
    reg sk_v = 1'b0, sk2_v = 1'b0; reg [31:0] sk_d = 32'd0, sk2_d = 32'd0;
    wire sk_up = la_tvalid && !sk2_v;
    assign la_tready = !sk2_v;
    assign dw_valid = sk_v;
    assign dw_data = sk_d;
    always @(posedge pclk) begin
        if (prst) begin
            sk_v <= 1'b0; sk2_v <= 1'b0;
        end else if (!sk_v || dw_ready) begin
            if (sk2_v) begin sk_v <= 1'b1; sk_d <= sk2_d; sk2_v <= 1'b0; end
            else begin sk_v <= sk_up; if (sk_up) sk_d <= la_tdata; end
        end else if (sk_up) begin
            sk2_v <= 1'b1; sk2_d <= la_tdata;
        end
    end
endmodule
`default_nettype wire
