// SPDX-License-Identifier: BSL-1.0
// Copyright Kenta Ida 2026.
// SLogic32U3 DDR3 with the own controller (make X4=1): ddr3x4_sys.v (rtl/ddr3x4 Ddr3x4Ctrl + Ddr3x4PhyGw5a at
// a 1:4 ratio, CK ~405 MHz, and Ddr3x4Bist), set and read over JTAG (host/ddr3x4.py): ER2 (IR 0x43) writes
// the operation words of ddr3x4_sys.v, ER1 (IR 0x42, LSB first) reads its 416-bit status.
`default_nettype none
module top (
    input  wire        tck_pad_i,
    input  wire        tms_pad_i,
    input  wire        tdi_pad_i,
`ifdef X4_REF_P9
    input  wire        clk_p9,         // P9: 60 MHz from the board MCU
`endif
    output wire        tdo_pad_o,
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
    inout  wire [1:0]  ddr_dqs,
    output wire [2:0]  ddr_tie        // L9, R11 high and M9 low, as the factory firmware drives them
);
    assign ddr_tie = 3'b011;
    wire osc;
    OSCA #(.FREQ_DIV(4)) u_osc (.OSCOUT(osc), .OSCEN(1'b1));

    // build options (project.tcl): X4_CKPH / X4_CKODD / X4_2T / X4_CKSRC / X4_DQSSRC / X4_BANK8 / X4_REF_P9
`ifndef X4_CKPH
`define X4_CKPH 6
`endif
`ifndef X4_CKODD
`define X4_CKODD 1
`endif
`ifndef X4_2T
`define X4_2T 0
`endif
`ifndef X4_CKSRC
`define X4_CKSRC 0
`endif
`ifndef X4_DQSSRC
`define X4_DQSSRC 1
`endif
`ifdef X4_BANK8
    localparam [25:0] BANK8 = `X4_BANK8;     // from the pin file (project.tcl)
`else
    localparam [25:0] BANK8 = 26'b00_1111_0011_1111_1001_0000_0011; // bits 0 1 8 11..17 20..23
`endif
`ifdef X4_REF_P9
    wire pll_ref = clk_p9;      // 60 MHz from the board MCU (project.tcl X4_REF=p9)
`else
    wire pll_ref = osc;
`endif

    // ---- JTAG (osc domain): the ER2 write holds the op word and toggles
    wire w2; wire [30:0] w2d;
    wire [415:0] cap, status;
    jtag_status #(.L(416), .L2(64)) u_jtag (
        .tck_pad_i(tck_pad_i), .tms_pad_i(tms_pad_i), .tdi_pad_i(tdi_pad_i), .tdo_pad_o(tdo_pad_o),
        .osc(osc), .cap(cap), .cap2({48'd0, 16'hDD34}), .o_w2(w2), .o_w2_data(w2d), .o_seen());
    reg op_t = 1'b0; reg [30:0] op_w = 31'd0;
    always @(posedge osc) if (w2) begin op_w <= w2d; op_t <= !op_t; end

    ddr3x4_sys #(.CKPH(`X4_CKPH), .CKODD(`X4_CKODD), .CMD2T(`X4_2T), .CKSRC(`X4_CKSRC), .DQSSRC(`X4_DQSSRC),
        .BANK8(BANK8)) u_ddr (
        .osc(osc), .pll_ref(pll_ref), .i_op_t(op_t), .i_op_w(op_w), .o_status(status),
        .o_pclk(), .o_rst(), .o_ready(),
        .i_user(1'b0), .i_req_valid(1'b0), .o_req_ready(), .i_req_we(1'b0), .i_req_addr(24'd0), .i_req_wdata(128'd0),
        .o_rd_valid(), .o_rd_data(),
        .ddr_addr(ddr_addr), .ddr_ba(ddr_ba), .ddr_cs_n(ddr_cs_n), .ddr_ras_n(ddr_ras_n), .ddr_cas_n(ddr_cas_n),
        .ddr_we_n(ddr_we_n), .ddr_ck(ddr_ck), .ddr_cke(ddr_cke), .ddr_odt(ddr_odt), .ddr_reset_n(ddr_reset_n),
        .ddr_dm(ddr_dm), .ddr_dq(ddr_dq), .ddr_dqs(ddr_dqs));

    // ---- status to ER1 (quasi-static, sampled twice in the osc domain)
    reg [415:0] cap_s0 = 416'd0, cap_s1 = 416'd0;
    always @(posedge osc) begin
        cap_s0 <= status;
        cap_s1 <= cap_s0;
    end
    assign cap = cap_s1;
endmodule
`default_nettype wire
