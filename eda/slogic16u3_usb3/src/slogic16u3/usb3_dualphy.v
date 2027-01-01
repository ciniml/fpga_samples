// SPDX-License-Identifier: BSL-1.0
// Copyright Kenta Ida 2026.
// DUAL=1 (with OWNPHY=1, SLogic32U3 Q0 lane 3): our dual-rate PHY, 5 Gb/s (8b/10b, as usb3_softphy.v) and
// 10 Gb/s (128b/132b), in place of Gowin's USB 3.0 PHY soft IP. The quad's CSR is the 5 Gb/s one (20-bit x 1:2,
// pclk 125 MHz); Usb3PhyDrp (RATE_SW) rewrites the seven registers that differ for 10 Gb/s (raw 16-bit x 1:4,
// pclk 156.25 MHz, the same QPLL0 at 5 GHz) when the LTSSM asks for Rate 1, and back for Rate 0.
//
// Ports: the IP's (Gen1 PIPE, 32 bits + K), plus G2_i / G2_o (project.tcl adds them to SerDes_Top):
//   G2_i = {lane_rst, rate_hold, raw, map_inv, hdr_rev, rate, tx_datavalid, tx_startblock, tx_synchead[3:0], tx_data[63:0]}   (76 bits, pclk; rx_rst / rate_hold / raw: diagnostics)
//   G2_o = {underrun, overruns[3:0], slips[7:0], locked, rate_now, rx_datavalid, rx_startblock,
//           rx_synchead[3:0], rx_data[63:0]}                                                       (85 bits, pclk; the
//           diagnostics in the receive clock / quasi-static)
// Gen2 data at the PIPE: symbol 0 in [7:0], not scrambled (the scrambler is Usb3G2Top's, PHY_SCRAMBLE=0); block
// header bit 0 first. PipeRxDataValid / RxStatus / RxElecIdle / PhyStatus are shared; the Gen1 receive path is in
// reset at Rate 1 and the Gen2 one at Rate 0.
//
// G2_MAP: where the 64 line bits of a clock sit in the quad's 80-bit transmit / 88-bit receive words at 16-bit x 1:4
// (not documented; 0 = packed in [63:0], 1 = four 16-bit words at a stride of 20 / 22 bits). Bit 0 is sent first.
module usb3_dualphy #(
    parameter LANE = 3,
`ifdef OWNPHY_DET_ALWAYS
    parameter DET_ALWAYS = 1,
`else
    parameter DET_ALWAYS = 0,
`endif
`ifdef OWNPHY_G2_MAP
    parameter G2_MAP = `OWNPHY_G2_MAP
`else
    parameter G2_MAP = 0
`endif
    , parameter NO_G1 = 0   // 1: no Gen1 (8b/10b) path, a 10 Gb/s-only test build (Usb3DualTop G1 = 0)
    , parameter W16 = 0     // 1 / 2: the CSR's lane 3 at 16-bit width (project.tcl W16; 2 = 10 Gb/s from configuration, no rate
                            // change): the 64 line bits sit as eight bytes at [10g+7:10g] of the 80-bit words (the 8b/10b
                            // layout, [10g+9:10g+8] unused; 2026-12-25, raw words of the W16 builds), G2_i[72] gives the
                            // contiguous [63:0] instead
    , parameter G2_RX_DIAG = 1 // 0 (NO_DEBUG product build): Usb3G2PhyRx without its diagnostics (slips / overruns 0, header bit order fixed)
    , parameter G1_UCLK = 0 // 1 (W16 = 2, with NO_G1 = 0): the Gen1 path in the protocol layer's clock G1_clk (125 MHz, Usb3DualG1):
                            // 8b/10b words of 40 bits at 125 MHz = 32 Gen1 bits at pclk, every bit twice on the 10 Gb/s line
                            // (Usb3G1GearTx / Usb3G1GearRx); the PIPE ports' Gen1 data path is then unused (G1_i / G1_o instead)
) (
    input  wire        phy_resetn,
    input  wire        ref_clk,
    output wire        pclk,
    input  wire [31:0] PipeTxData,
    input  wire [3:0]  PipeTxDataK,
    output wire [31:0] PipeRxData,
    output wire [3:0]  PipeRxDataK,
    output wire        PipeRxDataValid,
    input  wire        TxDetectRx_loopback,
    input  wire        TxElecIdle,
    input  wire        RxPolarity,
    input  wire        RxEqTraining,
    input  wire        RxTermination,
    output wire        RxElecIdle,
    output wire [2:0]  RxStatus,
    input  wire        TxOnesZeros,
    input  wire [1:0]  PowerDown,
    output wire        PhyStatus,
    output wire        PowerPresent,
    input  wire        ElasticityBufferMode,
    input  wire [75:0] G2_i,
    output wire [101:0] G2_o,
    // G1_UCLK: the Gen1 PIPE in G1_clk, G1_i = {RxPolarity, PowerDown[1:0], TxDetectRx, TxElecIdle, TxDataK[3:0], TxData[31:0]},
    // G1_o = {PhyStatus, RxElecIdle, RxStatus[2:0], RxDataValid, RxDataK[3:0], RxData[31:0]}; G1_sel (pclk) = Usb3DualTop o_gen1
    input  wire        G1_clk,
    input  wire        G1_sel,
    input  wire [40:0] G1_i,
    output wire [41:0] G1_o,
    input  wire        serdes_upar_clk_i,
    output wire        serdes_upar_wren_o,
    output wire [23:0] serdes_upar_addr_o,
    output wire [31:0] serdes_upar_wrdata_o,
    output wire        serdes_upar_rden_o,
    input  wire        serdes_upar_resp_i,
    output wire [7:0]  serdes_upar_strb_o,
    input  wire [31:0] serdes_upar_rddata_i,
    input  wire        serdes_upar_rdvld_i,
    input  wire        serdes_upar_ready_i,
    input  wire        serdes_q0_qpll0_ok_i,
    input  wire        serdes_q0_qpll1_ok_i,
    input  wire        serdes_q1_qpll0_ok_i,
    input  wire        serdes_q1_qpll1_ok_i,
    input  wire        serdes_cpll_ok_i,
    output wire        serdes_fabric_rstn_o,
    input  wire        serdes_pcs_tx_clk_i,
    output wire        serdes_fabric_tx_clk_o,
    output wire        serdes_pcs_tx_rst_o,
    output wire        serdes_fabric_tx_vld_o,
    input  wire [4:0]  serdes_tx_fifo_wrusewd_i,
    output wire [79:0] serdes_txdata_o,
    input  wire        serdes_pcs_rx_clk_i,
    output wire        serdes_fabric_rx_clk_o,
    input  wire        serdes_pma_rx_lock_i,
    output wire        serdes_pcs_rx_rst_o,
    output wire        serdes_rxfifo_rd_en_o,
    input  wire        serdes_rxfifo_aempty_i,
    input  wire [4:0]  serdes_rx_fifo_rdusewd_i,
    input  wire [87:0] serdes_rxdata_i,
    input  wire        serdes_rx_vld_i,
    input  wire        serdes_rxelecidle_i,
    input  wire [5:0]  serdes_astat_i,
    input  wire        serdes_rxdet_result_i
);
    wire rclk = serdes_pcs_rx_clk_i;
    wire dclk = serdes_upar_clk_i;
    assign pclk = serdes_pcs_tx_clk_i;
    assign serdes_fabric_tx_clk_o = rclk;
    assign serdes_fabric_rx_clk_o = pclk;
    wire   lane_rst_d;   // G2_i[75] (a diagnostic, quasi-static): the quad's lane resets held (fabric, PCS transmit and receive)
    assign serdes_fabric_rstn_o = phy_resetn && !lane_rst_d;
    assign serdes_pcs_tx_rst_o = !phy_resetn || lane_rst_d;
    assign PowerPresent = 1'b1;

    // the transmit side's inputs registered (data and control alike, so they stay aligned): they come from either
    // core through Usb3DualTop's multiplexers
    reg [75:0] g2_i_r = 76'd0;
    reg [31:0] tx_d_r = 32'd0; reg [3:0] tx_k_r = 4'd0; reg tx_ei_r = 1'b1, tx_det_r = 1'b0; reg [1:0] pd_r = 2'd2;
    always @(posedge pclk) begin
        g2_i_r <= G2_i; tx_d_r <= PipeTxData; tx_k_r <= PipeTxDataK; tx_ei_r <= TxElecIdle; tx_det_r <= TxDetectRx_loopback; pd_r <= PowerDown;
    end
    assign lane_rst_d = g2_i_r[75];
    assign serdes_pcs_rx_rst_o = !phy_resetn || lane_rst_d;
    wire [63:0] g2_tx_data = g2_i_r[63:0];
    wire [3:0]  g2_tx_sh = g2_i_r[67:64];
    wire        g2_tx_start = g2_i_r[68], g2_tx_dv = g2_i_r[69], g2_rate_req = g2_i_r[70] || g2_i_r[74], g2_hdr_rev = g2_i_r[71];
    // the 80-bit word layout at 10 Gb/s: G2_MAP, inverted at run time by G2_i[72] (a diagnostic; quasi-static)
    wire        g2_map1 = (G2_MAP == 1) ^ g2_i_r[72];

    // resets, released synchronously in each domain
    reg [3:0] prs = 4'hF, rrs = 4'hF, drs = 4'hF;
    always @(posedge pclk or negedge phy_resetn) if (!phy_resetn) prs <= 4'hF; else prs <= {prs[2:0], 1'b0};
    always @(posedge rclk or negedge phy_resetn) if (!phy_resetn) rrs <= 4'hF; else rrs <= {rrs[2:0], 1'b0};
    always @(posedge dclk or negedge phy_resetn) if (!phy_resetn) drs <= 4'hF; else drs <= {drs[2:0], 1'b0};
    wire prst = prs[3], rrst = rrs[3], drst = drs[3];

    // the rate set up in the quad (Usb3PhyDrp, dclk), in pclk and rclk; each rate's data path is held in reset
    // at the other rate (and for a few clocks after a change, while the clocks settle)
    wire rate_d;
    reg [2:0] rate_ps = 3'd0, rate_rs = 3'd0;
    reg [3:0] p1_hold = 4'hF, p0_hold = 4'hF, r1_hold = 4'hF, r0_hold = 4'hF;
    always @(posedge pclk) begin
        rate_ps <= {rate_ps[1:0], rate_d};
        p1_hold <= (prst || !rate_ps[2]) ? 4'hF : {p1_hold[2:0], 1'b0};
        p0_hold <= (prst ||  rate_ps[2]) ? 4'hF : {p0_hold[2:0], 1'b0};
    end
    always @(posedge rclk) begin
        rate_rs <= {rate_rs[1:0], rate_d};
        r1_hold <= (rrst || !rate_rs[2]) ? 4'hF : {r1_hold[2:0], 1'b0};
        r0_hold <= (rrst ||  rate_rs[2]) ? 4'hF : {r0_hold[2:0], 1'b0};
    end
    wire rate_now = rate_ps[2];
    wire p_g1rst = p0_hold[3], p_g2rst = p1_hold[3], r_g1rst = r0_hold[3], r_g2rst = r1_hold[3];

    // ---- transmit (pclk)
    wire [39:0] txd1;
    wire [63:0] txd2;
    wire drive1, lfps1, drive2, lfps2, underrun;
    generate if (NO_G1 || G1_UCLK) begin : g_nog1_tx
        // no 8b/10b, but the 5 Gb/s LFPS is still needed (Polling.LFPS with a real host happens at Rate 0): three words of
        // ones and three of zeros (40-bit words at 125 MHz: 20.8 MHz, 24 ns half period), the same conditions as Usb3PhyTx
        wire lf_on = (pd_r != 2'd0) ? !tx_ei_r : (tx_ei_r && tx_det_r);
        reg [2:0] lf_cnt = 3'd0;
        reg lf_lvl = 1'b0, lf_drv = 1'b0;
        always @(posedge pclk) begin
            if (p_g1rst || !lf_on) begin lf_cnt <= 3'd0; lf_lvl <= 1'b1; end
            else if (lf_cnt == 3'd2) begin lf_cnt <= 3'd0; lf_lvl <= !lf_lvl; end
            else lf_cnt <= lf_cnt + 3'd1;
            lf_drv <= !p_g1rst && lf_on;
        end
        assign txd1 = {40{lf_lvl}}; assign drive1 = lf_drv; assign lfps1 = lf_drv;
    end else begin : g_g1_tx
    Usb3PhyTx u_tx (.i_clk(pclk), .i_rst(p_g1rst), .i_data(tx_d_r), .i_k(tx_k_r), .i_elecidle(tx_ei_r),
        .i_detectrx(tx_det_r), .i_power_down(pd_r), .o_txdata(txd1), .o_drive(drive1), .o_lfps(lfps1));
    end endgenerate
    Usb3G2PhyTx u_tx2 (.i_clk(pclk), .i_rst(p_g2rst), .i_data(g2_tx_data), .i_synchead(g2_tx_sh), .i_startblock(g2_tx_start),
        .i_datavalid(g2_tx_dv), .i_elecidle(tx_ei_r), .i_detectrx(tx_det_r), .i_power_down(pd_r),
        .i_hdr_rev(g2_hdr_rev), .o_txdata(txd2), .o_drive(drive2), .o_lfps(lfps2), .o_underrun(underrun));
    wire [79:0] txb2;
    genvar gb;
    generate for (gb = 0; gb < 8; gb = gb + 1) begin : g_txb
        assign txb2[10*gb+9:10*gb] = {2'b00, txd2[8*gb+7:8*gb]};
    end endgenerate
    wire [79:0] txw2 = (W16 != 0) ? (g2_map1 ? {16'd0, txd2} : txb2)
                     : g2_map1 ? {4'd0, txd2[63:48], 4'd0, txd2[47:32], 4'd0, txd2[31:16], 4'd0, txd2[15:0]}
                               : {16'd0, txd2};
    // (NO_G1: txd1 is the LFPS level on every bit; spread over the whole word, the W16 layouts take all eight bytes)
    wire [79:0] txw_g1; wire drive_g1; wire g1_p;   // (G1_UCLK, below)
    wire [79:0] txw = (G1_UCLK && g1_p) ? txw_g1 : rate_now ? txw2 : ((NO_G1 || G1_UCLK) ? {80{txd1[0]}} : {40'd0, txd1});
    wire drive = (G1_UCLK && g1_p) ? drive_g1 : rate_now ? drive2 : drive1;
`ifdef OWNPHY_TX_INV
    // transmit polarity inverted in the fabric (SLogic32U3: the board swaps the lane 3 TX pair, 2026-12-24)
    assign serdes_txdata_o = ~txw;
`else
    assign serdes_txdata_o = txw;
`endif
    assign serdes_fabric_tx_vld_o = !prst;

    // ---- receive (rclk)
    reg rden = 1'b0;
    always @(posedge rclk) rden <= !rrst && !serdes_rxfifo_aempty_i;
    assign serdes_rxfifo_rd_en_o = rden;
    // Gen1
    wire rxv, locked1, whigh;
    wire [31:0] rxd; wire [3:0] rxk; wire [2:0] rxst;
    wire rv1; wire [38:0] rword1;
    generate if (NO_G1 || G1_UCLK) begin : g_nog1_rx
        assign rxv = 1'b0; assign locked1 = 1'b0; assign whigh = 1'b0; assign rxd = 32'd0; assign rxk = 4'd0;
        assign rxst = 3'd0; assign rv1 = 1'b0; assign rword1 = 39'd0;
    end else begin : g_g1_rx
    Usb3PhyRx u_rx (.i_clk(rclk), .i_rst(r_g1rst), .i_rxdata(serdes_rxdata_i[39:0]), .i_valid(serdes_rx_vld_i),
        .i_polarity(RxPolarity), .i_drop(whigh), .o_valid(rxv), .o_data(rxd), .o_k(rxk), .o_status(rxst), .o_locked(locked1));
    Usb3PhyEb u_eb (.i_wclk(rclk), .i_wrst(r_g1rst), .i_wv(rxv), .i_wdata({rxst, rxk, rxd}), .o_whigh(whigh),
        .i_rclk(pclk), .i_rrst(p_g1rst), .i_run(pd_r == 2'd0), .o_rv(rv1), .o_rdata(rword1));
    end endgenerate
    // Gen2 (the received words carry 128/132 of the line rate: the reader, at the same nominal clock, catches up
    // and pauses; nothing to remove)
    reg g2_map1_r = 1'b0;   // (in rclk)
    always @(posedge rclk) g2_map1_r <= g2_map1;
    wire [63:0] rxb2;
    generate for (gb = 0; gb < 8; gb = gb + 1) begin : g_rxb
        assign rxb2[8*gb+7:8*gb] = serdes_rxdata_i[10*gb+7:10*gb];
    end endgenerate
    wire [63:0] rxw2 = (W16 != 0) ? (g2_map1_r ? serdes_rxdata_i[63:0] : rxb2)
                     : g2_map1_r ? {serdes_rxdata_i[81:66], serdes_rxdata_i[59:44], serdes_rxdata_i[37:22], serdes_rxdata_i[15:0]}
                                 : serdes_rxdata_i[63:0];
    wire rxv2, locked2, rxst2; wire [63:0] rxd2; wire [3:0] rxsh2; wire [7:0] slips; wire [3:0] overruns;
    Usb3G2PhyRx #(.DIAG(G2_RX_DIAG)) u_rx2 (.i_clk(rclk), .i_rst(r_g2rst), .i_rxdata(rxw2), .i_valid(serdes_rx_vld_i), .i_polarity(RxPolarity),
        .i_hdr_rev(g2_hdr_rev), .o_valid(rxv2), .o_data(rxd2), .o_synchead(rxsh2), .o_start(rxst2), .o_locked(locked2),
        .o_slips(slips), .o_overruns(overruns));
    // raw (G2_i[73], a diagnostic): the SerDes words as they come (all 80 bits, every valid word, no block lock) take
    // the place of the blocks; G2_o's data carries bits [63:0], G2_o[100:85] bits [79:64]
    reg g2_raw_r = 1'b0;   // (in rclk)
    always @(posedge rclk) g2_raw_r <= g2_i_r[73];
    wire rv2; wire [79:0] rword2;
    Usb3PhyEb #(.DW(80)) u_eb2 (.i_wclk(rclk), .i_wrst(r_g2rst), .i_wv(g2_raw_r ? serdes_rx_vld_i : rxv2 && locked2),
        .i_wdata(g2_raw_r ? serdes_rxdata_i[79:0] : {11'd0, rxst2, rxsh2, rxd2}), .o_whigh(),
        .i_rclk(pclk), .i_rrst(p_g2rst), .i_run(pd_r == 2'd0), .o_rv(rv2), .o_rdata(rword2));

    // ---- G1_UCLK: the Gen1 path in G1_clk (uclk), over the 10 Gb/s line
    wire [1:0] pd_g1p;
    generate if (G1_UCLK) begin : g_g1u
        wire uclk = G1_clk;
        // the hand-over in each domain; the path is held in reset without it
        reg g1_pr = 1'b0; reg [2:0] g1_rs = 3'd0, g1_us = 3'd0;
        always @(posedge pclk) g1_pr <= G1_sel && !prst;
        always @(posedge rclk) g1_rs <= {g1_rs[1:0], G1_sel};
        always @(posedge uclk) g1_us <= {g1_us[1:0], G1_sel};
        assign g1_p = g1_pr;
        wire p_rst = !g1_pr, r_rst = rrst || !g1_rs[2], u_rst = !g1_us[2];
        // the Gen1 PIPE inputs registered (uclk)
        reg [31:0] d_u = 32'd0; reg [3:0] k_u = 4'd0; reg ei_u = 1'b1, det_u = 1'b0, pol_u = 1'b0; reg [1:0] pd_u = 2'd2;
        always @(posedge uclk) begin d_u <= G1_i[31:0]; k_u <= G1_i[35:32]; ei_u <= G1_i[36]; det_u <= G1_i[37]; pd_u <= G1_i[39:38]; pol_u <= G1_i[40]; end
        reg [1:0] pd_s1 = 2'd2, pd_s2 = 2'd2;   // (quasi-static) into pclk for the register port
        always @(posedge pclk) begin pd_s1 <= pd_u; pd_s2 <= pd_s1; end
        assign pd_g1p = pd_s2;
        // transmit: 8b/10b in uclk -> FIFO -> 32 bits a pclk, doubled -> the byte layout of the W16 words
        wire [39:0] txu; wire drvu, lfpsu;
        Usb3PhyTx u_tx1 (.i_clk(uclk), .i_rst(u_rst), .i_data(d_u), .i_k(k_u), .i_elecidle(ei_u), .i_detectrx(det_u),
            .i_power_down(pd_u), .o_txdata(txu), .o_drive(drvu), .o_lfps(lfpsu));
        wire f_rv, f_ready; wire [40:0] f_rdata;
        Usb3Afifo #(.DW(41), .AW(4), .BRAM(1)) u_g1f (.i_wclk(uclk), .i_wrst(u_rst), .i_wv(1'b1), .i_wdata({drvu, txu}), .o_wfull(),
            .i_rclk(pclk), .i_rrst(p_rst), .i_ready(f_ready), .o_rv(f_rv), .o_rdata(f_rdata));
        wire [63:0] gl; wire gdrv, gund;
        Usb3G1GearTx u_gtx (.i_clk(pclk), .i_rst(p_rst), .i_rv(f_rv), .i_rdata(f_rdata), .o_ready(f_ready),
            .o_txdata(gl), .o_drive(gdrv), .o_underrun(gund));
        wire [79:0] gb;
        genvar gi;
        for (gi = 0; gi < 8; gi = gi + 1) begin : g_gb
            assign gb[10*gi+9:10*gi] = {2'b00, gl[8*gi+7:8*gi]};
        end
        assign txw_g1 = g2_map1 ? {16'd0, gl} : gb;
        assign drive_g1 = gdrv;
        // receive: the 64 line bits (as the Gen2 path takes them) -> one of each pair, 40-bit words -> 8b/10b ->
        // the elastic buffer into uclk
        wire [39:0] g40; wire gv, gphase;
        Usb3G1GearRx u_grx (.i_clk(rclk), .i_rst(r_rst), .i_data(rxw2), .i_valid(serdes_rx_vld_i), .o_data(g40), .o_valid(gv), .o_phase(gphase));
        wire rv_r, lk_r, wh_r; wire [31:0] rd_r; wire [3:0] rk_r; wire [2:0] rs_r;
        Usb3PhyRx u_rx1 (.i_clk(rclk), .i_rst(r_rst), .i_rxdata(g40), .i_valid(gv), .i_polarity(pol_u), .i_drop(wh_r),
            .o_valid(rv_r), .o_data(rd_r), .o_k(rk_r), .o_status(rs_r), .o_locked(lk_r));
        wire rv_u; wire [38:0] rw_u;
        Usb3PhyEb #(.BRAM(1)) u_eb1 (.i_wclk(rclk), .i_wrst(r_rst), .i_wv(rv_r), .i_wdata({rs_r, rk_r, rd_r}), .o_whigh(wh_r),
            .i_rclk(uclk), .i_rrst(u_rst), .i_run(pd_u == 2'd0), .o_rv(rv_u), .o_rdata(rw_u));
        // PHY control for the Gen1 core (uclk): P-state changes and RxElecIdle; it never detects a receiver (the
        // Gen2 core does Rx.Detect; Rx.Detect in the Gen1 LTSSM ends the hand-over): the request answers itself,
        // "present" (SS.Inactive's detection then keeps the LTSSM there until the host's Warm Reset, as it should)
        wire ureq, uphyst, urxei; wire [2:0] udetst;
        wire ugood = rv_u && rw_u[38:36] != 3'd4 && rw_u[38:36] != 3'd7;
        Usb3PhyCtl u_ctl1 (.i_clk(uclk), .i_rst(u_rst), .i_power_down(pd_u), .i_elecidle(ei_u), .i_detectrx(det_u),
            .i_sig(serdes_rxelecidle_i), .i_rx_good(ugood), .i_det_done(ureq), .i_det_res(1'b1),
            .o_det_req(ureq), .o_phy_status(uphyst), .o_det_status(udetst), .o_rx_elecidle(urxei));
        reg o_physt_u = 1'b0, o_rv_u = 1'b0, o_ei_u = 1'b1; reg [31:0] o_d_u = 32'd0; reg [3:0] o_k_u = 4'd0; reg [2:0] o_st_u = 3'd0;
        always @(posedge uclk) begin
            o_physt_u <= uphyst || u_rst;
            o_rv_u    <= rv_u;
            o_d_u     <= rv_u ? rw_u[31:0] : 32'd0;
            o_k_u     <= rv_u ? rw_u[35:32] : 4'd0;
            o_st_u    <= uphyst ? udetst : (rv_u ? rw_u[38:36] : 3'd0);
            o_ei_u    <= urxei;
        end
        assign G1_o = {o_physt_u, o_ei_u, o_st_u, o_rv_u, o_k_u, o_d_u};
    end else begin : g_nog1u
        assign g1_p = 1'b0; assign pd_g1p = 2'd2; assign txw_g1 = 80'd0; assign drive_g1 = 1'b0; assign G1_o = 42'd0;
    end endgenerate

    // ---- control (pclk) and the register port (dclk)
    wire det_req, det_done, det_res, phy_status;
    wire [2:0] det_status;
    wire rx_good = rate_now ? rv2 : (rv1 && rword1[38:36] != 3'd4 && rword1[38:36] != 3'd7);
    Usb3PhyCtl u_ctl (.i_clk(pclk), .i_rst(prst), .i_power_down(pd_r), .i_elecidle(tx_ei_r),
        .i_detectrx(tx_det_r), .i_sig(serdes_rxelecidle_i), .i_rx_good(rx_good), .i_det_done(det_done), .i_det_res(det_res),
        .o_det_req(det_req), .o_phy_status(phy_status), .o_det_status(det_status), .o_rx_elecidle(RxElecIdle));
    Usb3PhyDrp #(.LANE(LANE), .DET_ALWAYS(DET_ALWAYS), .RATE_SW(1)
        // the CSR's lane 3 at 16-bit width (W16 = 1: 16-bit x 1:2 at 5 Gb/s; 2: 10 Gb/s 16-bit x 1:4 and both tables the same)
        , .R0_120(W16 == 2 ? 32'h14 : W16 == 1 ? 32'h18 : 32'h1A)
        , .R0_5A0(W16 == 2 ? 32'h1170 : W16 == 1 ? 32'h3170 : 32'h3150)
        , .R0_5B8(W16 == 2 ? 32'h30 : 32'h20)
        , .R0_5C0(W16 != 0 ? 32'h310 : 32'h210)
        , .R0_600(W16 != 0 ? 32'hF11 : 32'h511)
        , .R0_618(W16 == 2 ? 32'h321A : 32'h311A)
        , .R0_638(W16 == 2 ? 32'h326 : 32'h316)
`ifdef OWNPHY_FFE
        , .FFE_P0(`OWNPHY_FFE)
`endif
    ) u_drp (.i_clk(dclk), .i_rst(drst), .i_drive(drive), .i_power_down((G1_UCLK && g1_p) ? pd_g1p : pd_r), .i_det_req(det_req),
        .i_rate(g2_rate_req), .o_rate(rate_d),
        .i_rxdet(serdes_rxdet_result_i), .o_det_done(det_done), .o_det_res(det_res), .o_rd_last(),
        .o_wren(serdes_upar_wren_o), .o_rden(serdes_upar_rden_o), .o_addr(serdes_upar_addr_o),
        .o_wrdata(serdes_upar_wrdata_o), .o_strb(serdes_upar_strb_o),
        .i_ready(serdes_upar_ready_i), .i_rdvld(serdes_upar_rdvld_i), .i_rddata(serdes_upar_rddata_i));

    // registered outputs
    reg        o_physt = 1'b0, o_rv = 1'b0, o_st2 = 1'b0;
    reg [31:0] o_d = 32'd0;
    reg [3:0]  o_k = 4'd0, o_sh = 4'd0;
    reg [2:0]  o_st = 3'd0;
    reg [63:0] o_d2 = 64'd0;
    reg [15:0] o_hi2 = 16'd0;
    always @(posedge pclk) begin
        o_physt <= phy_status || prst;   // PIPE: PhyStatus held through reset, its fall = PHY ready
        o_rv    <= rate_now ? rv2 : rv1;
        o_d     <= rv1 ? rword1[31:0] : 32'd0;
        o_k     <= rv1 ? rword1[35:32] : 4'd0;
        o_st    <= phy_status ? det_status : (!rate_now && rv1 ? rword1[38:36] : 3'd0);
        o_d2    <= rword2[63:0];
        o_sh    <= rword2[67:64];
        o_st2   <= rv2 && rword2[68];
        o_hi2   <= rword2[79:64];
    end
    assign PhyStatus = o_physt;
    assign PipeRxDataValid = o_rv;
    assign PipeRxData = o_d;
    assign PipeRxDataK = o_k;
    assign RxStatus = o_st;
    assign G2_o = {serdes_pma_rx_lock_i, o_hi2, underrun, overruns, slips, locked2, rate_now, o_rv, o_st2, o_sh, o_d2};
endmodule
