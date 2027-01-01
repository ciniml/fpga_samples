// SPDX-License-Identifier: BSL-1.0
// Copyright Kenta Ida 2026.
// Usb3DualTop in self-loopback through a model of the dual-rate PHY: the LFPS negotiation (SCD1, SCD2,
// LBPM) at 5 Gb/s (pclk 125 MHz), the rate change at the end of Polling.PortConfig (pclk 156.25 MHz once
// the PHY reports Rate 1), then 128b/132b training through the PHY's own gearboxes (Usb3G2PhyTx ->
// line bits, shifted by OFS bits -> Usb3G2PhyRx) to U0, which must hold.
module usb3_dual_loop_test_body #(parameter RUN = 0, parameter int OFS = 37, parameter bit G1 = 1, parameter bit [2:0] DIAG = 3'b000);
    timeunit 1ns; timeprecision 1ps;
    logic clk = 0, rst = 1;
    logic rate_now = 0;
    always #(rate_now ? 3.2 : 4.0) clk = ~clk;

    logic [63:0] g2_tx_data; logic [3:0] g2_tx_sh; logic g2_tx_sb, g2_tx_dv;
    logic [1:0] pd; logic tx_ei, det, rxterm, rate, pol, gen1;
    logic phy_status = 0; logic [2:0] rx_status = 0;
    logic [4:0] st, g2_st; logic in_u0;

    // rate: the PHY follows o_rate after a register sequence's time
    int rate_t = 0;
    always @(posedge clk) begin
        if (rate != rate_now) begin rate_t <= rate_t + 1; if (rate_t == 300) begin rate_now <= rate; rate_t <= 0; end end
        else rate_t <= 0;
    end
    logic prst1; assign prst1 = rst || !rate_now;

    // Gen2 data path: the PHY's gearboxes, the line delayed by OFS bits
    logic [63:0] txd; logic drive2, lfps2, underrun;
    Usb3G2PhyTx u_tx2 (.i_clk(clk), .i_rst(prst1), .i_data(g2_tx_data), .i_synchead(g2_tx_sh), .i_startblock(g2_tx_sb),
        .i_datavalid(g2_tx_dv), .i_elecidle(tx_ei), .i_detectrx(det), .i_power_down(pd), .i_hdr_rev(1'b0),
        .o_txdata(txd), .o_drive(drive2), .o_lfps(lfps2), .o_underrun(underrun));
    logic [127:0] line = 0;
    always @(posedge clk) line <= {txd, line[127:64]};
    logic [63:0] rxw; assign rxw = line[OFS +: 64];
    logic rv2, locked2, rst2; logic [63:0] rd2; logic [3:0] rsh2; logic [7:0] slips; logic [3:0] overruns;
    Usb3G2PhyRx u_rx2 (.i_clk(clk), .i_rst(prst1), .i_rxdata(rxw), .i_valid(1'b1), .i_polarity(1'b0), .i_hdr_rev(1'b0),
        .o_valid(rv2), .o_data(rd2), .o_synchead(rsh2), .o_start(rst2), .o_locked(locked2), .o_slips(slips), .o_overruns(overruns));

    // electrical idle / LFPS (as usb3_g2_top_test_body)
    logic ei1, ei2;
    always @(posedge clk) begin ei1 <= tx_ei; ei2 <= ei1; end
    logic rx_elecidle; assign rx_elecidle = ei2;

    // PowerDown / detect handshake
    logic [1:0] pd_q; int phy_delay = 40; logic det_pending = 0;
    always @(posedge clk) begin
        phy_status <= 0; rx_status <= 0; pd_q <= pd;
        if (pd_q != pd) phy_delay <= 8;
        if (pd != 2'b00 && det && !det_pending) begin det_pending <= 1; phy_delay <= 20; end
        if (phy_delay > 0) begin
            phy_delay <= phy_delay - 1;
            if (phy_delay == 1) begin phy_status <= 1; if (det_pending) begin rx_status <= 3'b011; det_pending <= 0; end end
        end
    end

    Usb3DualTop #(.CLK_HZ(156_250_000), .CLK_G1_HZ(125_000_000), .TSEQ_COUNT(64), .G1_TSEQ(64), .G1(G1)) dut (
        .i_clk(clk), .i_rst(rst),
        .o_rx_hp_valid(), .o_rx_hp_hdr(), .o_dpp_start(), .o_dpp_valid(), .o_dpp_data(), .o_dpp_be(), .o_dpp_end(), .o_dpp_err(),
        .i_tx_hp_valid(1'b0), .i_tx_hp_hdr(96'd0), .i_tx_dpp(1'b0), .i_tx_dpp_len(11'd0), .i_tx_dpp_base(13'd0),
        .o_tx_hp_ready(), .o_tx_hp_idle(), .o_dpp_rd(), .o_dpp_addr(), .i_dpp_data64(64'd0),
        .o_u0_entry(), .o_hot_reset(), .o_warm_reset(), .o_configured(), .o_in_u0(in_u0),
        .o_g1_tx_data(), .o_g1_tx_k(), .i_g1_rx_data(32'd0), .i_g1_rx_k(4'd0), .i_g1_rx_valid(1'b0),
        .o_g2_tx_data(g2_tx_data), .o_g2_tx_synchead(g2_tx_sh), .o_g2_tx_startblock(g2_tx_sb), .o_g2_tx_datavalid(g2_tx_dv),
        .i_g2_rx_data(rd2), .i_g2_rx_synchead(rsh2), .i_g2_rx_startblock(rst2), .i_g2_rx_datavalid(rv2 && locked2 && !ei2),
        .o_power_down(pd), .o_tx_elecidle(tx_ei), .o_tx_detectrx(det), .o_rx_termination(rxterm), .o_rx_polarity(pol),
        .o_rate(rate), .i_rate_now(rate_now),
        .i_phy_status(phy_status), .i_rx_status(rx_status), .i_rx_elecidle(rx_elecidle), .i_power_present(1'b1), .i_diag(DIAG),
        .o_gen1(gen1), .o_ltssm_state(st), .o_g2_state(g2_st), .o_lfps_dbg(), .o_lfps_mon(), .o_dbg_link(), .o_dbg_lc(), .o_dbg_parser());

    int errors = 0;
    task automatic check(string what, longint got, longint lo, longint hi);
        if (got < lo || got > hi) begin errors++; $display("FAIL %s: %0d not in [%0d, %0d]", what, got, lo, hi); end
        else $display("  %s = %0d", what, got);
    endtask

    logic [4:0] st_q = 0; int n_trans_u0 = 0, n_under = 0; logic was_u0 = 0; longint t_rate = 0, t_lock = 0, t_u0 = 0;
    always @(posedge clk) begin
        if (st != st_q) begin $display("t=%0t LTSSM %0d -> %0d (rate %0d gen1 %0d)", $time, st_q, st, rate_now, gen1); st_q <= st; end
        if (rate_now && t_rate == 0) t_rate = $time;
        if (locked2 && t_lock == 0) t_lock = $time;
        if (in_u0 && t_u0 == 0) t_u0 = $time;
        if (was_u0 && !in_u0) n_trans_u0++;
        was_u0 <= in_u0;
        if (underrun && g2_tx_dv) begin if (n_under == 0) $display("t=%0t first TX underrun (LTSSM %0d rate %0d)", $time, st, rate_now); n_under++; end
    end

    initial if (RUN) begin
        repeat (20) @(posedge clk); rst = 0;
        fork
            begin wait (in_u0); end
            begin #3_000_000; $display("TIMEOUT in state %0d", st); errors++; end
        join_any
        disable fork;
        repeat (40000) @(posedge clk);
        check("in U0", in_u0, 1, 1);
        check("Gen1 core", gen1, 0, 0);
        check("rate", rate_now, 1, 1);
        check("rate 1 at us", t_rate / 1000, DIAG[0] ? 0 : 20, 1000);
        check("lock at us", t_lock / 1000, DIAG[0] ? 0 : 20, 1500);
        check("U0 at us", t_u0 / 1000, DIAG[0] ? 0 : 20, 2000);
        check("U0 exits", n_trans_u0, 0, 0);
        check("RX overruns", overruns, 0, 0);
        // (LFPS bypass: the PHY switches to 10 Gb/s while Polling.RxEQ already sends, one gap in the TSEQ stream)
        check("TX underruns", n_under, 0, DIAG[0] ? 2 : 0);
        check("bit phase steps", slips, 0, 64);
        if (errors == 0) $display("usb3_dual_loop: PASS"); else $fatal(1, "usb3_dual_loop: %0d errors", errors);
        $finish;
    end
endmodule
