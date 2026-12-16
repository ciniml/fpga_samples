// Usb3G2Top in self-loopback through a PIPE model: the LFPS negotiation (SCD1,
// SCD2, LBPM) and the 128b/132b training (TSEQ -> TS1 -> TS2 -> SDS -> Idle)
// must reach U0 against a mirror image of itself.
module usb3_g2_top_test_body #(parameter RUN = 0);
    timeunit 1ns; timeprecision 1ps;
    logic clk = 0, rst = 1;
    always #3.2 clk = ~clk;

    logic [63:0] tx_data; logic [3:0] tx_sh; logic tx_sb, tx_dv;
    logic [1:0] pd; logic tx_ei, det, rxterm, rate;
    logic phy_status = 0; logic [2:0] rx_status = 0;
    logic [4:0] st; logic in_u0; logic [7:0] lfps_dbg;
    logic rx_valid, ts_valid, rx_sync, rx_skp, rx_sds, rx_bad; logic [1:0] ts_type; logic [7:0] ts_cfg;

    // PIPE model: 2 clock latency, electrical idle -> RxElecIdle, LFPS by TxElecIdle in P2
    logic [63:0] d1, d2; logic [3:0] sh1, sh2; logic sb1, sb2, dv1, dv2, ei1, ei2;
    always @(posedge clk) begin
        d1 <= tx_data; sh1 <= tx_sh; sb1 <= tx_sb; dv1 <= tx_dv; ei1 <= tx_ei;
        d2 <= d1; sh2 <= sh1; sb2 <= sb1; dv2 <= dv1; ei2 <= ei1;
    end
    logic rx_elecidle; assign rx_elecidle = ei2;

    // PowerDown / detect handshake
    logic [1:0] pd_q; int phy_delay = 40; logic det_pending = 0; // PhyStatus once after reset (PCLK stable) logic det_pending = 0;
    always @(posedge clk) begin
        phy_status <= 0; rx_status <= 0; pd_q <= pd;
        if (pd_q != pd) phy_delay <= 8;
        if (pd != 2'b00 && det && !det_pending) begin det_pending <= 1; phy_delay <= 20; end
        if (phy_delay > 0) begin
            phy_delay <= phy_delay - 1;
            if (phy_delay == 1) begin phy_status <= 1; if (det_pending) begin rx_status <= 3'b011; det_pending <= 0; end end
        end
    end

    Usb3G2Top #(.CLK_HZ(156_250_000), .TSEQ_COUNT(64)) dut (
        .i_clk(clk), .i_rst(rst),
        .o_tx_data(tx_data), .o_tx_synchead(tx_sh), .o_tx_startblock(tx_sb), .o_tx_datavalid(tx_dv),
        .i_rx_data(d2), .i_rx_synchead(sh2), .i_rx_startblock(sb2), .i_rx_datavalid(dv2 && !ei2),
        .o_power_down(pd), .o_tx_elecidle(tx_ei), .o_tx_detectrx(det), .o_rx_termination(rxterm), .o_rate(rate),
        .i_phy_status(phy_status), .i_rx_status(rx_status), .i_rx_elecidle(rx_elecidle), .i_power_present(1'b1),
        .o_ltssm_state(st), .o_in_u0(in_u0), .o_lfps_dbg(lfps_dbg), .o_lfps_mon(),
        .o_rx_valid(rx_valid), .o_rx_word(), .o_rx_cls(), .o_rx_ts_valid(ts_valid), .o_rx_ts_type(ts_type), .o_rx_ts_cfg(ts_cfg),
        .o_rx_sync(rx_sync), .o_rx_skp(rx_skp), .o_rx_sds(rx_sds), .o_rx_bad(rx_bad),
        .o_rx_hp_valid(), .o_rx_hp_hdr(), .o_dpp_start(), .o_dpp_valid(), .o_dpp_data(), .o_dpp_be(), .o_dpp_end(), .o_dpp_err(),
        .i_tx_hp_valid(1'b0), .i_tx_hp_hdr(96'd0), .i_tx_dpp(1'b0), .i_tx_dpp_len(11'd0), .i_tx_dpp_base(13'd0),
        .o_tx_hp_ready(), .o_tx_hp_idle(), .o_dpp_rd(), .o_dpp_addr(), .i_dpp_data(64'd0),
        .o_u0_entry(), .o_hot_reset(), .o_warm_reset(), .o_configured(), .o_dbg_parser());

    int errors = 0;
    task automatic check(string what, int got, int lo, int hi);
        if (got < lo || got > hi) begin errors++; $display("FAIL %s: %0d not in [%0d, %0d]", what, got, lo, hi); end
        else $display("  %s = %0d", what, got);
    endtask

    logic [4:0] st_q = 0; int n_dbg = 0, n_bad = 0, n_sds = 0, n_ts1 = 0, n_ts2 = 0;
    longint t_rxeq = 0, t_u0 = 0;
    always @(posedge clk) begin
        if (st != st_q) begin $display("t=%0t LTSSM %0d -> %0d lfps_dbg=%02x", $time, st_q, st, lfps_dbg); st_q <= st;
            if (st == 7 && t_rxeq == 0) t_rxeq = $time;
            if (st == 11 && t_u0 == 0) t_u0 = $time; end
        if (rx_bad) n_bad++;
        if (rx_sds) n_sds++;
        if (ts_valid && ts_type == 1) n_ts1++;
        if (ts_valid && ts_type == 2) n_ts2++;
    end

    int n_dbgp = 0;
    always @(posedge clk) if (n_dbgp < 60) begin
        if (dut.go_recovery) begin n_dbgp++; $display("t=%0t link: go_recovery (ltssm %0d) rx_hsn %0d ack %0d adv_rx %0d cred %0d/%0d txb_cnt %0d", $time, st, dut.u_link.rx_hsn, dut.u_link.ack_hsn, dut.u_link.adv_rx, dut.u_link.cred_rx, dut.u_link.cred2_rx, dut.u_link.txb_cnt); end
        if (dut.go_disabled) begin n_dbgp++; $display("t=%0t link: go_disabled", $time); end
        if (dut.go_inactive) begin n_dbgp++; $display("t=%0t link: go_inactive", $time); end
        if (dut.p_lc_valid) begin n_dbgp++; $display("t=%0t rx LC %03x", $time, dut.p_lc_word); end
        if (dut.p_hp_valid) begin n_dbgp++; $display("t=%0t rx HP %024x lcw %04x ok %0d", $time, dut.p_hp_hdr, dut.p_hp_lcw, dut.p_hp_crc_ok); end
        if (st != st_q) begin n_dbgp++; $display("t=%0t LTSSM %0d -> %0d", $time, st_q, st); end
    end
    always @(posedge clk) if ($time > 560980 && $time < 561100) begin
        if (dut.u_parser.pop != 0 || dut.u_parser.q_rd || dut.u_parser.hb_v)
            $display("t=%0t parser state %0d pos %0d fill %0d pop %0d q_cnt %0d q_rd %0d shift %0d v %016x hb_v %0d hdr_a %016x hdr_b %016x", $time, dut.u_parser.state, dut.u_parser.pos, dut.u_parser.fill, dut.u_parser.pop, dut.u_parser.q_cnt, dut.u_parser.q_rd, dut.u_parser.shift, dut.u_parser.v_data[63:0], dut.u_parser.hb_v, dut.u_parser.hdr_a, dut.u_parser.hdr_b);
    end
    int n_dbgw = 0;
    always @(posedge clk) if (n_dbgw < 80 && in_u0) begin
        if (dut.data_pop && dut.fr_data != {8{8'h5A}}) begin n_dbgw++; $display("t=%0t TX word %016x", $time, dut.fr_data); end
        if (dut.rx_valid && dut.rx_word != {8{8'h5A}}) begin n_dbgw++; $display("t=%0t RX word %016x", $time, dut.rx_word); end
    end

    initial if (RUN) begin
        repeat (20) @(posedge clk); rst = 0;
        fork
            begin wait (in_u0); end
            begin #2_000_000; $display("TIMEOUT in state %0d", st); errors++; end
        join_any
        disable fork;
        repeat (2000) @(posedge clk);
        check("in U0", in_u0, 1, 1);
        check("rate", rate, 1, 1);
        check("ts1 received", n_ts1, 8, 100000);
        check("ts2 received", n_ts2, 8, 100000);
        check("sds received", n_sds, 1, 1);
        check("U0 entry us", (t_u0 / 1000), 20, 1000);
        check("bad blocks", n_bad, 0, 0);
        check("RxEQ entry us", (t_rxeq / 1000), 20, 700);   // SCD1/SCD2/LBPM handshakes in loopback
        if (errors == 0) $display("usb3_g2_top: PASS"); else $fatal(1, "usb3_g2_top: %0d errors", errors);
        $finish;
    end
endmodule
