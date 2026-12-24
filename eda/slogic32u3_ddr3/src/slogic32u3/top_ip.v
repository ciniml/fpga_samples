// SPDX-License-Identifier: BSL-1.0
// Copyright Kenta Ida 2026.
// SLogic32U3 DDR3 memory test with the Gowin DDR3 Memory Interface IP (make IP=1): DDR3-800 (CK ~405 MHz,
// 1:4, CL 6 / CWL 5), x16, 2 Gb. The IP is built from the IDE's encrypted sources with the parameter files
// in ddr3ip/ (as the IP generator does). Pin assignment from the probe (README.md).
//
// Test (clk_out ~101 MHz): after init_calib_complete, on each start (ER2 op 1, arg = log2 of the number of
// 16-byte BL8 bursts, arg[27:24] = seed): write the region from 0 with a per-address pattern, then read it
// back and compare. Cycle counts of both passes give the bandwidth.
// ER1 (IR 0x42, 198 bits): {dbg4 16, dbg3 6, dbg2 8, dbg1 8 (IP_DBG=1), rd_cyc 32, wr_cyc 32, err_cnt 32, first_err_addr 24, done_cnt 4, busy, calib, lock, 1'b0,
// magic 16'hDD3A}.
`default_nettype none
module top (
    input  wire        tck_pad_i,
    input  wire        tms_pad_i,
    input  wire        tdi_pad_i,
    output wire        tdo_pad_o,
    output wire [13:0] ddr_addr,
    output wire [2:0]  ddr_ba,
    output wire        ddr_cs_n,
    output wire        ddr_ras_n,
    output wire        ddr_cas_n,
    output wire        ddr_we_n,
    output wire        ddr_ck,
    output wire        ddr_ck_n,
    output wire        ddr_cke,
    output wire        ddr_odt,
    output wire        ddr_reset_n,
    output wire [1:0]  ddr_dm,
    inout  wire [15:0] ddr_dq,
    inout  wire [1:0]  ddr_dqs,
    inout  wire [1:0]  ddr_dqs_n,
    output wire [2:0]  ddr_tie        // L9, R11 high and M9 low, as the factory firmware drives them
);
    assign ddr_tie = 3'b011;
    wire osc;
    OSCA #(.FREQ_DIV(4)) u_osc (.OSCOUT(osc), .OSCEN(1'b1));

    wire lock, mclk_pll, refclk;
    pll_ddr3 u_pll (.lock(lock), .clkout0(mclk_pll), .clkout1(refclk), .clkin(osc));
    wire pll_stop, memory_clk;
    // pll_stop is the clock enable (the 138K examples tie it to the PLL ENCLK): DHCE CEN stops the clock when high
    DHCE u_stop (.CLKIN(mclk_pll), .CEN(!pll_stop), .CLKOUT(memory_clk));

    reg [7:0] rst_cnt = 8'd0;
    always @(posedge osc) if (!lock) rst_cnt <= 8'd0; else if (!rst_cnt[7]) rst_cnt <= rst_cnt + 8'd1;
    wire rst_n = rst_cnt[7];

    wire        clk, ddr_rst, calib;
    wire        cmd_ready, wr_rdy, rd_valid, rd_end;
    reg  [2:0]  cmd = 3'd0;
    reg         cmd_en = 1'b0;
    reg  [27:0] addr = 28'd0;
    reg         wr_en = 1'b0;
    reg  [127:0] wr_data = 128'd0;
    wire [127:0] rd_data;
    // IP_DBG=1: the IP's calibration debug vectors (DEBUG_PORT_ENABLE) in ER1 bits [197:160]
    wire [7:0] dbg1; wire [7:0] dbg2; wire [5:0] dbg3; wire [15:0] dbg4;
`ifndef DDR3_DBG
    assign {dbg1, dbg2, dbg3, dbg4} = 38'd0;
`endif
    DDR3_Memory_Interface_Top u_ddr3 (
        .clk(refclk), .pll_stop(pll_stop), .memory_clk(memory_clk), .pll_lock(lock), .rst_n(rst_n),
        .cmd_ready(cmd_ready), .cmd(cmd), .cmd_en(cmd_en), .addr(addr),
        .wr_data_rdy(wr_rdy), .wr_data(wr_data), .wr_data_en(wr_en), .wr_data_end(wr_en), .wr_data_mask(16'd0),
        .rd_data(rd_data), .rd_data_valid(rd_valid), .rd_data_end(rd_end),
        .sr_req(1'b0), .ref_req(1'b0), .sr_ack(), .ref_ack(), .init_calib_complete(calib),
        .clk_out(clk), .ddr_rst(ddr_rst), .burst(1'b1),
        .O_ddr_addr(ddr_addr), .O_ddr_ba(ddr_ba), .O_ddr_cs_n(ddr_cs_n), .O_ddr_ras_n(ddr_ras_n),
        .O_ddr_cas_n(ddr_cas_n), .O_ddr_we_n(ddr_we_n), .O_ddr_clk(ddr_ck), .O_ddr_clk_n(ddr_ck_n),
        .O_ddr_cke(ddr_cke), .O_ddr_odt(ddr_odt), .O_ddr_reset_n(ddr_reset_n), .O_ddr_dqm(ddr_dm),
`ifdef DDR3_DBG
        .dbg_vector1_out(dbg1), .dbg_vector2_out(dbg2), .dbg_vector3_out(dbg3), .dbg_vector4_out(dbg4),
`endif
        .IO_ddr_dq(ddr_dq), .IO_ddr_dqs(ddr_dqs), .IO_ddr_dqs_n(ddr_dqs_n));

    // ---- JTAG
    wire w2; wire [30:0] w2d;
    wire [197:0] cap;
    jtag_status #(.L(198), .L2(64)) u_jtag (
        .tck_pad_i(tck_pad_i), .tms_pad_i(tms_pad_i), .tdi_pad_i(tdi_pad_i), .tdo_pad_o(tdo_pad_o),
        .osc(osc), .cap(cap), .cap2({48'd0, 16'hDD3A}), .o_w2(w2), .o_w2_data(w2d), .o_seen());
    reg go_t = 1'b0; reg [4:0] go_log = 5'd10; reg [3:0] go_seed = 4'd0;
    always @(posedge osc) if (w2 && w2d[30:28] == 3'd1) begin go_t <= !go_t; go_log <= w2d[4:0]; go_seed <= w2d[27:24]; end

    // ---- test (clk domain): pattern = f(burst address, seed)
    function [127:0] pat(input [23:0] a, input [3:0] s);
        reg [31:0] x; integer k;
        begin
            x = {a, 4'h0, s} ^ 32'h9E3779B9;
            for (k = 0; k < 4; k = k + 1) begin
                x = x ^ (x << 13); x = x ^ (x >> 17); x = x ^ (x << 5);
                pat[k*32 +: 32] = x ^ {a[7:0], a[23:0]} ^ k;
            end
        end
    endfunction
    reg [2:0]  go_s = 3'd0;
    reg [2:0]  st = 3'd0;      // 0 idle, 1 write, 2 read issue, 3 drain
    reg [23:0] n = 24'd0, ca = 24'd0, ra = 24'd0, last = 24'd0;
    reg [31:0] wr_cyc = 32'd0, rd_cyc = 32'd0, err_cnt = 32'd0;
    reg [23:0] err_addr = 24'd0;
    reg [3:0]  done_cnt = 4'd0, seed = 4'd0;
    reg        pend = 1'b0;    // write: data for the command at ca still to send
    always @(posedge clk) begin
        go_s <= {go_s[1:0], go_t};
        cmd_en <= 1'b0; wr_en <= 1'b0;
        if (ddr_rst) begin
            st <= 3'd0;
        end else case (st)
        3'd0: if (go_s[2] != go_s[1] && calib) begin
                  last <= (24'd1 << go_log) - 24'd1; seed <= go_seed;
                  ca <= 24'd0; ra <= 24'd0; err_cnt <= 32'd0; err_addr <= 24'hFFFFFF;
                  wr_cyc <= 32'd0; rd_cyc <= 32'd0; st <= 3'd1;
              end
        3'd1: begin   // write: command and its data together when both are ready
                  wr_cyc <= wr_cyc + 32'd1;
                  if (cmd_ready && wr_rdy && !cmd_en) begin
                      cmd <= 3'd0; cmd_en <= 1'b1; addr <= {1'b0, ca, 3'd0};
                      wr_en <= 1'b1; wr_data <= pat(ca, seed);
                      if (ca == last) begin ca <= 24'd0; st <= 3'd2; end
                      else ca <= ca + 24'd1;
                  end
              end
        3'd2: begin   // read commands
                  rd_cyc <= rd_cyc + 32'd1;
                  if (cmd_ready && !cmd_en) begin
                      cmd <= 3'd1; cmd_en <= 1'b1; addr <= {1'b0, ca, 3'd0};
                      if (ca == last) st <= 3'd3;
                      else ca <= ca + 24'd1;
                  end
              end
        3'd3: begin
                  rd_cyc <= rd_cyc + 32'd1;
                  if (rd_cyc[27]) st <= 3'd0;   // timeout
              end
        default: st <= 3'd0;
        endcase
        if (rd_valid && (st == 3'd2 || st == 3'd3)) begin
            if (rd_data != pat(ra, seed)) begin
                err_cnt <= err_cnt + 32'd1;
                if (err_addr == 24'hFFFFFF) err_addr <= ra;
            end
            if (ra == last) begin st <= 3'd0; done_cnt <= done_cnt + 4'd1; end
            ra <= ra + 24'd1;
        end
    end

    reg [197:0] cap_s0 = 198'd0, cap_s1 = 198'd0;
    always @(posedge osc) begin
        cap_s0 <= {dbg4, dbg3, dbg2, dbg1, rd_cyc, wr_cyc, err_cnt, err_addr, done_cnt, st != 3'd0, calib, lock, 1'b0, 16'hDD3A};
        cap_s1 <= cap_s0;
    end
    assign cap = cap_s1;
endmodule
`default_nettype wire
