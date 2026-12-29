// SPDX-License-Identifier: BSL-1.0
// Copyright Kenta Ida 2026.
// SLogic32U3 DDR3 pin probe: a JTAG-loaded command sequencer on the DDR3 address / command balls and
// an 8x oversampling capture of the DQ / DQS balls, to find the address / bank order with mode register
// writes and MPR / read responses (eda/slogic32u3_ddr3/README.md).
//
// Clocks: internal oscillator (~52.8 MHz) -> PLL ~405 MHz fclk -> CLKDIV /4 = ~101 MHz sclk. Every output goes
// through OSER8 (8 fclk-DDR bits per sclk cycle, bit 0 first), so CK / commands / DQ / DQS share one timing:
// CK = 00001111 rises in the middle of the cycle, centred on the commands (constant over the cycle).
// DQ / DQS / DM are IOBUFs: IDES8 always samples them (8 per CK period); they are driven only during a
// write burst (op 6 / 7 below).
//
// JTAG (jtag_status.v, osc ~52.8 MHz): ER2 (IR 0x43) takes 31-bit commands {op[30:28], arg[27:0]}:
//   op 1: program write pointer <= arg[5:0]
//   op 2: staging <= arg[23:0]                      (entry bits [23:0])
//   op 3: prog[ptr] <= {arg[23:0], staging}; ptr++  (entry bits [47:24])
//   op 4: run entries 0 .. arg[5:0]
//   op 5: capture read index <= arg[6:0]
//   op 6: write pattern word arg[27:24] (0..5) <= arg[23:0]: 144 bits, bit p*8+b = DQ/DM pin p (d_io[4+p]), beat b
//   op 7: write delay <= arg[3:0], DQS only (DQ / DM stay Hi-Z: write leveling) <= arg[4],
//         DQS pattern of the data cycles <= arg[15:8] (0 = the default 00001111, bit 0 first)
// An entry is {count[18:0], wr, trig, pins[26:0]}: the pins are driven for count + 1 sclk cycles; an entry
// with trig set starts a 128-cycle capture at its first cycle, one with wr starts a BL8 write burst: from
// wdly sclk cycles after the entry's first cycle, one cycle of preamble (DQS low), four data cycles (DQS
// 00001111, rising with CK; beat 2k on bits 2..5 and beat 2k+1 on bits 6..9 so the data is centred on the
// DQS edges), one postamble cycle. After the last entry the pins keep its value.
// ER1 (IR 0x42, 225 bits, LSB first) reads {cap[rd_idx] (176), sclk count (21), rd_idx (7), cap_done, running,
// done_cnt (2), lock, magic 16'hDD03}.
// cap bit p*8+k = input pin p, sample k (k = 0 first) of the sclk cycle.
`default_nettype none
module top (
    input  wire        tck_pad_i,
    input  wire        tms_pad_i,
    input  wire        tdi_pad_i,
    output wire        tdo_pad_o,
    output wire [26:0] d_o,            // address / command (order: host/ddr3_probe.py OUT)
    output wire        ck_p,           // N8
    output wire        ck_n,           // M8
    inout  wire [21:0] d_io            // DQS0 P/N, DQS1 P/N, DQ/DM (order: host/ddr3_probe.py IN)
);
    wire osc;
    OSCA #(.FREQ_DIV(4)) u_osc (.OSCOUT(osc), .OSCEN(1'b1));

    // ---- clocks
    wire lock, fclk_pll;
    pll_ddr u_pll (.lock(lock), .clkout0(fclk_pll), .clkin(osc), .reset(1'b0));
    reg [7:0] lock_cnt = 8'd0;
    always @(posedge osc) begin
        if (!lock) lock_cnt <= 8'd0;
        else if (!lock_cnt[7]) lock_cnt <= lock_cnt + 8'd1;
    end
    wire div_resetn = lock_cnt[7];
    wire fclk, sclk /* synthesis syn_keep=1 */;
    DHCE u_dhce (.CLKIN(fclk_pll), .CEN(1'b0), .CLKOUT(fclk));
    CLKDIV u_clkdiv (.HCLKIN(fclk), .RESETN(div_resetn), .CALIB(1'b0), .CLKOUT(sclk));
    defparam u_clkdiv.DIV_MODE = "4";
    reg [2:0]  dr_s = 3'd0;
    reg [7:0]  srst_cnt = 8'd0;
    always @(posedge sclk or negedge div_resetn) begin
        if (!div_resetn) begin dr_s <= 3'd0; srst_cnt <= 8'd0; end
        else begin
            dr_s <= {dr_s[1:0], 1'b1};
            if (dr_s[2] && !srst_cnt[7]) srst_cnt <= srst_cnt + 8'd1;
        end
    end
    wire srst = !srst_cnt[7];

    // ---- JTAG
    localparam integer L = 225;
    wire [L-1:0] cap;
    wire w2; wire [30:0] w2d;
    jtag_status #(.L(L), .L2(64)) u_jtag (
        .tck_pad_i(tck_pad_i), .tms_pad_i(tms_pad_i), .tdi_pad_i(tdi_pad_i), .tdo_pad_o(tdo_pad_o),
        .osc(osc), .cap(cap), .cap2({48'd0, 16'hDD03}), .o_w2(w2), .o_w2_data(w2d), .o_seen());

    reg [47:0] prog [0:63];
    reg [5:0]  wptr = 6'd0, last = 6'd0;
    reg [23:0] stage = 24'd0;
    reg [6:0]  rd_idx = 7'd0;
    reg        start_t = 1'b0;
    reg [143:0] wpat = 144'd0;
    reg [3:0]   wdly = 4'd4;
    reg         dqs_only = 1'b0;
    reg [7:0]   dqs_pat = 8'd0;
    always @(posedge osc) if (w2) begin
        case (w2d[30:28])
        3'd1: wptr <= w2d[5:0];
        3'd2: stage <= w2d[23:0];
        3'd3: begin prog[wptr] <= {w2d[23:0], stage}; wptr <= wptr + 6'd1; end
        3'd4: begin last <= w2d[5:0]; start_t <= !start_t; end
        3'd5: rd_idx <= w2d[6:0];
        3'd6: case (w2d[26:24])
              3'd0: wpat[23:0]    <= w2d[23:0];
              3'd1: wpat[47:24]   <= w2d[23:0];
              3'd2: wpat[71:48]   <= w2d[23:0];
              3'd3: wpat[95:72]   <= w2d[23:0];
              3'd4: wpat[119:96]  <= w2d[23:0];
              default: wpat[143:120] <= w2d[23:0];
              endcase
        3'd7: begin wdly <= w2d[3:0]; dqs_only <= w2d[4]; dqs_pat <= w2d[15:8]; end
        default: ;
        endcase
    end

    // ---- sequencer (sclk)
    reg [2:0]  st_s = 3'd0;
    reg [5:0]  idx = 6'd0;
    reg [19:0] cnt = 20'd0;
    reg        running = 1'b0;
    reg [1:0]  done_cnt = 2'd0;
    reg [26:0] pins = 27'd0;
    reg        cap_on = 1'b0, cap_done = 1'b0;
    reg        w_on = 1'b0, w_go = 1'b0;
    reg [3:0]  w_t = 4'd0;
    reg [6:0]  cap_a = 7'd0;
    wire [47:0] ent = prog[idx];
    always @(posedge sclk) begin
        st_s <= {st_s[1:0], start_t};
        w_go <= 1'b0;
        if (srst) begin
            running <= 1'b0;
        end else if (st_s[2] != st_s[1]) begin
            running <= 1'b1; idx <= 6'd0; cnt <= 20'd0; cap_done <= 1'b0;
        end else if (running) begin
            pins <= ent[26:0];
            if (cnt == 20'd0 && ent[27]) begin cap_on <= 1'b1; cap_a <= 7'd0; end
            if (cnt == 20'd0 && ent[28]) w_go <= 1'b1;
            if (cnt == {1'b0, ent[47:29]}) begin
                cnt <= 20'd0;
                if (idx == last) begin running <= 1'b0; done_cnt <= done_cnt + 2'd1; end
                else idx <= idx + 6'd1;
            end else begin
                cnt <= cnt + 20'd1;
            end
        end
        if (cap_on) begin
            cap_a <= cap_a + 7'd1;
            if (cap_a == 7'd127) begin cap_on <= 1'b0; cap_done <= 1'b1; end
        end
    end
    // write burst: w_t counts sclk cycles from the WRITE entry; phase = w_t - wdly: 0 preamble, 1..4 data, 5 postamble
    // (pattern held in wpat during the burst: it is written over JTAG before the run)
    wire [3:0] ph = w_t - wdly;
    reg        w_oe = 1'b0;
    reg [7:0]  w_dqs = 8'd0;
    reg [7:0]  w_dq [0:17];
    integer wp;
    always @(posedge sclk) begin
        if (w_go) begin
            w_on <= 1'b1; w_t <= 4'd0;
        end else if (w_on) begin
            w_t <= w_t + 4'd1;
            if (w_t == wdly + 4'd6) w_on <= 1'b0;
        end
        w_oe  <= w_on && w_t >= wdly && w_t <= wdly + 4'd5;
        w_dqs <= (w_on && ph >= 4'd1 && ph <= 4'd4) ? (dqs_pat != 8'd0 ? dqs_pat : 8'b11110000) : 8'b00000000;   // bit 0 first
        for (wp = 0; wp < 18; wp = wp + 1) begin
            // bits 0..1: previous odd beat, 2..5: even beat 2k, 6..7: odd beat 2k+1 (k = ph - 1)
            case (ph)
            4'd1:    w_dq[wp] <= {{2{wpat[wp*8+1]}}, {4{wpat[wp*8+0]}}, {2{wpat[wp*8+0]}}};
            4'd2:    w_dq[wp] <= {{2{wpat[wp*8+3]}}, {4{wpat[wp*8+2]}}, {2{wpat[wp*8+1]}}};
            4'd3:    w_dq[wp] <= {{2{wpat[wp*8+5]}}, {4{wpat[wp*8+4]}}, {2{wpat[wp*8+3]}}};
            4'd4:    w_dq[wp] <= {{2{wpat[wp*8+7]}}, {4{wpat[wp*8+6]}}, {2{wpat[wp*8+5]}}};
            4'd5:    w_dq[wp] <= {{6{wpat[wp*8+7]}}, {2{wpat[wp*8+7]}}};
            default: w_dq[wp] <= {8{wpat[wp*8+0]}};
            endcase
        end
    end

    // ---- outputs through OSER8
    genvar c;
    generate for (c = 0; c < 27; c = c + 1) begin : g_cmd
        OSER8 u_ser (.D0(pins[c]), .D1(pins[c]), .D2(pins[c]), .D3(pins[c]), .D4(pins[c]), .D5(pins[c]), .D6(pins[c]), .D7(pins[c]),
            .TX0(1'b0), .TX1(1'b0), .TX2(1'b0), .TX3(1'b0), .PCLK(sclk), .FCLK(fclk), .RESET(srst), .Q0(d_o[c]), .Q1());
    end endgenerate
    OSER8 u_ckp (.D0(1'b0), .D1(1'b0), .D2(1'b0), .D3(1'b0), .D4(1'b1), .D5(1'b1), .D6(1'b1), .D7(1'b1),
        .TX0(1'b0), .TX1(1'b0), .TX2(1'b0), .TX3(1'b0), .PCLK(sclk), .FCLK(fclk), .RESET(srst), .Q0(ck_p), .Q1());
    OSER8 u_ckn (.D0(1'b1), .D1(1'b1), .D2(1'b1), .D3(1'b1), .D4(1'b0), .D5(1'b0), .D6(1'b0), .D7(1'b0),
        .TX0(1'b0), .TX1(1'b0), .TX2(1'b0), .TX3(1'b0), .PCLK(sclk), .FCLK(fclk), .RESET(srst), .Q0(ck_n), .Q1());

    // ---- DQS / DQ / DM: OSER8 -> IOBUF -> IDES8
    wire [7:0] q [0:21];
    generate for (c = 0; c < 22; c = c + 1) begin : g_dq
        wire [7:0] dser = c == 0 || c == 2 ? w_dqs : c == 1 || c == 3 ? ~w_dqs : w_dq[c < 4 ? 0 : c - 4];
        wire so, st, din;
        wire oe_c = w_oe && (c < 4 || !dqs_only);
        OSER8 u_ser (.D0(dser[0]), .D1(dser[1]), .D2(dser[2]), .D3(dser[3]), .D4(dser[4]), .D5(dser[5]), .D6(dser[6]), .D7(dser[7]),
            .TX0(!oe_c), .TX1(!oe_c), .TX2(!oe_c), .TX3(!oe_c), .PCLK(sclk), .FCLK(fclk), .RESET(srst), .Q0(so), .Q1(st));
        IOBUF u_io (.IO(d_io[c]), .I(so), .OEN(st), .O(din));
        IDES8 u_ides (.D(din), .FCLK(fclk), .PCLK(sclk), .CALIB(1'b0), .RESET(srst),
            .Q0(q[c][0]), .Q1(q[c][1]), .Q2(q[c][2]), .Q3(q[c][3]), .Q4(q[c][4]), .Q5(q[c][5]), .Q6(q[c][6]), .Q7(q[c][7]));
    end endgenerate
    reg [175:0] raw = 176'd0;
    integer p;
    always @(posedge sclk) for (p = 0; p < 22; p = p + 1) raw[p*8 +: 8] <= q[p];
    reg [175:0] cmem [0:127];
    always @(posedge sclk) if (cap_on) cmem[cap_a] <= raw;
    reg [175:0] rd_data = 176'd0;
    always @(posedge osc) rd_data <= cmem[rd_idx];

    // sclk frequency: sclk cycles per 2^20 osc cycles
    reg [19:0] ow = 20'd0; reg ow_t = 1'b0;
    always @(posedge osc) begin ow <= ow + 20'd1; if (ow == 20'hFFFFF) ow_t <= !ow_t; end
    reg [2:0] ow_s = 3'd0; reg [20:0] fc = 21'd0, fc_l = 21'd0;
    always @(posedge sclk) begin
        ow_s <= {ow_s[1:0], ow_t};
        if (ow_s[2] != ow_s[1]) begin fc_l <= fc; fc <= 21'd0; end
        else fc <= fc + 21'd1;
    end
    reg [5:0] fl_s0 = 6'd0, fl_s1 = 6'd0;
    always @(posedge osc) begin fl_s0 <= {cap_done, running, done_cnt, lock, 1'b0}; fl_s1 <= fl_s0; end
    assign cap = {rd_data, fc_l, rd_idx, fl_s1[5:1], 16'hDD03};
endmodule
`default_nettype wire
