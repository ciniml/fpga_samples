// SPDX-License-Identifier: BSL-1.0
// Copyright Kenta Ida 2026.
// Distributed under the Boost Software License, Version 1.0.
//    (See accompanying file LICENSE_1_0.txt or copy at
//          https://www.boost.org/LICENSE_1_0.txt)
// Device-level test: Usb3Top + Usb3Device against the PIPE host model.
// Enumeration (descriptors, address, configuration), vendor requests,
// STALL, EP1 bulk OUT / IN byte streams with NRDY/ERDY flow control.
`timescale 1ns/1ps
// RUN: Verilator runs every test body of include_files as an implicit top in every test, so the
// body only acts when instantiated with RUN = 1 (TbUsb3Prim's test wrappers); it ends with $finish
// on success, $fatal on failure (veryl test counts a $finish as success)
// DG1 = 1: Usb3DualG1 (the dual-rate device's Gen1 core on the protocol clock, as the SLogic32U3 G1_UCLK build:
// START_RXEQ, NO_CREDIT_TMO, the registered multiplexer) in place of Usb3Top, Usb3Device's second read port (G1_RD).
// STRESS = 1: then the la_stream -T model (see the end).
module usb3_device_test_body #(parameter bit RUN = 0, parameter bit DG1 = 0, parameter bit STRESS = 0);
    logic clk = 0;
    logic rst = 1;
    always #4 clk = ~clk;
    initial if (RUN) begin repeat (STRESS ? 60_000_000 : 6_000_000) @(posedge clk); $fatal(1, "TIMEOUT at stage %s", stage); end
    string stage = "init";

    logic [31:0] rx_data, tx_data; logic [3:0] rx_k, tx_k; logic rx_valid; logic [2:0] rx_status;
    logic rx_elecidle, phy_status, power_present, tx_elecidle, tx_detectrx, rx_polarity, rx_termination;
    logic [1:0] power_down;
    logic rx_hp_valid; logic [95:0] rx_hp_hdr;
    logic dpp_start, dpp_valid, dpp_end, dpp_err; logic [31:0] dpp_data; logic [3:0] dpp_be;
    logic tx_hp_valid, tx_dpp, tx_hp_ready, tx_hp_idle; logic [95:0] tx_hp_hdr; logic [10:0] tx_dpp_len; logic [12:0] tx_dpp_base;
    logic dpp_rd; logic [12:0] dpp_addr; logic [31:0] dpp_rdata;
    logic [4:0] ltssm_state; logic in_u0, u0_entry, hot_reset, warm_reset, link_configured;
    logic dev_configured, dev_reset; logic [6:0] dev_address; logic [15:0] vendor_reg;
    logic [31:0] vendor_status = 32'hCAFE1234;
    // register port: a small register file (32 x 16 bits), read back as {~addr, value}
    logic reg_wr; logic [7:0] reg_addr; logic [15:0] reg_wdata; logic [15:0] regs[32];
    wire [31:0] reg_rdata = {8'(~reg_addr), 8'h0, regs[reg_addr[4:0]]};
    always @(posedge clk) if (reg_wr) regs[reg_addr[4:0]] <= reg_wdata;
    logic app_rx_valid, app_rx_ready = 1, app_tx_valid = 0, app_tx_ready; logic [7:0] app_rx_data, app_tx_data = 0;
    logic app_txw_valid = 0, app_txw_ready; logic [31:0] app_txw_data = 0;
    logic [7:0] q2_short[$];

    logic in_u0_dev; logic [31:0] g1_rdata, m_rdata; logic [15:0] g1_dbg2; logic [3:0] link_rec;
    if (DG1) begin : g_core
        Usb3DualG1 #(.TSEQ_COUNT(64)) dut(.i_clk(clk), .i_rst(rst), .i_sel(1'b1), .o_sel(),
            .o_tx_data(tx_data), .o_tx_k(tx_k), .o_tx_elecidle(tx_elecidle), .o_tx_detectrx(tx_detectrx), .o_power_down(power_down),
            .o_rx_polarity(rx_polarity), .o_rx_termination(rx_termination),
            .i_rx_data(rx_data), .i_rx_k(rx_k), .i_rx_valid(rx_valid), .i_rx_status(rx_status), .i_rx_elecidle(rx_elecidle), .i_phy_status(phy_status),
            .o_state(ltssm_state), .o_in_u0(in_u0), .o_configured(link_configured), .o_dbg(), .o_dbg2(g1_dbg2),
            .i_c_rx_hp_valid(1'b0), .i_c_rx_hp_hdr(96'd0), .i_c_dpp_start(1'b0), .i_c_dpp_valid(1'b0), .i_c_dpp_data(32'd0),
            .i_c_dpp_be(4'd0), .i_c_dpp_end(1'b0), .i_c_dpp_err(1'b0), .i_c_hot_reset(1'b0), .i_c_warm_reset(1'b0), .i_c_in_u0(1'b0),
            .i_c_tx_hp_ready(1'b0), .o_c_tx_hp_valid(),
            .o_rx_hp_valid(rx_hp_valid), .o_rx_hp_hdr(rx_hp_hdr), .o_dpp_start(dpp_start), .o_dpp_valid(dpp_valid), .o_dpp_data(dpp_data),
            .o_dpp_be(dpp_be), .o_dpp_end(dpp_end), .o_dpp_err(dpp_err), .o_hot_reset(hot_reset), .o_warm_reset(warm_reset), .o_in_u0_dev(in_u0_dev),
            .i_tx_hp_valid(tx_hp_valid), .i_tx_hp_hdr(tx_hp_hdr), .i_tx_dpp(tx_dpp), .i_tx_dpp_len(tx_dpp_len), .i_tx_dpp_base(tx_dpp_base),
            .o_tx_hp_ready(tx_hp_ready), .o_dpp_rd(dpp_rd), .o_dpp_addr(dpp_addr), .i_dpp_data(g1_rdata));
        assign u0_entry = 0; assign tx_hp_idle = 0; assign dpp_rdata = g1_rdata;
        assign link_rec = dut.u_g1.u_link.rec_why;
    end else begin : g_core
        Usb3Top #(.TSEQ_COUNT(64), .NO_CREDIT_TMO(STRESS)) dut(.i_clk(clk), .i_rst(rst),
            .i_rx_data(rx_data), .i_rx_k(rx_k), .i_rx_valid(rx_valid), .i_rx_status(rx_status), .i_rx_elecidle(rx_elecidle),
            .i_phy_status(phy_status), .i_power_present(power_present),
            .o_tx_data(tx_data), .o_tx_k(tx_k), .o_tx_elecidle(tx_elecidle), .o_tx_detectrx(tx_detectrx),
            .o_power_down(power_down), .o_rx_polarity(rx_polarity), .o_rx_termination(rx_termination),
            .o_rx_hp_valid(rx_hp_valid), .o_rx_hp_hdr(rx_hp_hdr),
            .o_dpp_start(dpp_start), .o_dpp_valid(dpp_valid), .o_dpp_data(dpp_data), .o_dpp_be(dpp_be), .o_dpp_end(dpp_end), .o_dpp_err(dpp_err),
            .i_tx_hp_valid(tx_hp_valid), .i_tx_hp_hdr(tx_hp_hdr), .i_tx_dpp(tx_dpp), .i_tx_dpp_len(tx_dpp_len), .i_tx_dpp_base(tx_dpp_base),
            .o_tx_hp_ready(tx_hp_ready), .o_tx_hp_idle(tx_hp_idle),
            .o_dpp_rd(dpp_rd), .o_dpp_addr(dpp_addr), .i_dpp_data(dpp_rdata),
            .o_ltssm_state(ltssm_state), .o_in_u0(in_u0), .o_u0_entry(u0_entry), .o_hot_reset(hot_reset), .o_warm_reset(warm_reset),
            .o_configured(link_configured));
        assign in_u0_dev = in_u0; assign dpp_rdata = m_rdata;
        assign link_rec = dut.u_link.rec_why;
`ifdef USB3_DBG
        always @(posedge clk) if (dut.u_framer.state >= 8) $display("t=%0t framer st=%0d data=%08x rdata=%08x", $time, dut.u_framer.state, dut.u_framer.o_data, dpp_rdata);
`endif
    end

    logic txw_two = 0, txw_two_ok; logic [31:0] txw_hi = 0;
    Usb3Device #(.STREAM_FLUSH_US(20), .G1_RD(DG1)) dev(.i_clk(clk), .i_rst(rst), .i_rclk(clk),
        .i_ssp(1'b0), .i_in_u0(in_u0_dev), .i_hot_reset(hot_reset), .i_warm_reset(warm_reset),
        .i_rx_hp_valid(rx_hp_valid), .i_rx_hp_hdr(rx_hp_hdr),
        .i_dpp_start(dpp_start), .i_dpp_valid(dpp_valid), .i_dpp_data(dpp_data), .i_dpp_be(dpp_be), .i_dpp_end(dpp_end), .i_dpp_err(dpp_err),
        .o_tx_hp_valid(tx_hp_valid), .o_tx_hp_hdr(tx_hp_hdr), .o_tx_dpp(tx_dpp), .o_tx_dpp_len(tx_dpp_len), .o_tx_dpp_base(tx_dpp_base),
        .i_tx_hp_ready(tx_hp_ready), .i_dpp_rd(dpp_rd && !DG1), .i_dpp_addr(dpp_addr), .o_dpp_data(m_rdata),
        .i_g1_rd(dpp_rd && DG1), .i_g1_addr(dpp_addr), .o_g1_data(g1_rdata),
        .o_configured(dev_configured), .o_address(dev_address), .o_reset(dev_reset),
        .o_vendor_reg(vendor_reg), .i_vendor_status(vendor_status),
        .o_reg_wr(reg_wr), .o_reg_addr(reg_addr), .o_reg_wdata(reg_wdata), .i_reg_rdata(reg_rdata),
        .o_rx_valid(app_rx_valid), .o_rx_data(app_rx_data), .i_rx_ready(app_rx_ready),
        .i_tx_valid(app_tx_valid), .i_tx_data(app_tx_data), .o_tx_ready(app_tx_ready),
        .i_txw_valid(app_txw_valid), .i_txw_data(app_txw_data), .o_txw_ready(app_txw_ready), .i_txw_two(txw_two), .i_txw_hi(txw_hi), .o_txw_two(txw_two_ok));

    usb3_host_bfm host(.clk(clk), .rst(rst),
        .d_tx_data(tx_data), .d_tx_k(tx_k), .d_tx_elecidle(tx_elecidle), .d_tx_detectrx(tx_detectrx),
        .d_power_down(power_down), .d_rx_polarity(rx_polarity), .d_rx_termination(rx_termination),
        .d_rx_data(rx_data), .d_rx_k(rx_k), .d_rx_valid(rx_valid), .d_rx_status(rx_status), .d_rx_elecidle(rx_elecidle),
        .d_phy_status(phy_status), .d_power_present(power_present));

    // application side
    logic [7:0] app_rx_q[$];
    always @(posedge clk) if (app_rx_valid && app_rx_ready) app_rx_q.push_back(app_rx_data);
    task automatic app_send(logic [7:0] b[$]);
        for (int i = 0; i < b.size(); i++) begin
            app_tx_data = b[i]; app_tx_valid = 1;
            @(posedge clk); while (!app_tx_ready) @(posedge clk);
        end
        app_tx_valid = 0;
    endtask
    // the same through the 32-bit entry (length a multiple of 4)
    // the same through the 32-bit entry (length a multiple of 4): a clocked valid/ready driver fed
    // from a queue (a task stepping clock edges itself raced the DUT's flops)
    logic [31:0] txw_q[$];
    // STRESS: wmode = a counter word stream (as the logic analyzer's) while wstream is set, two words per clock
    // where Usb3Device takes them (i_txw_two), with random gaps
    logic wmode = 0, wstream = 0; logic [31:0] wcnt = 0; int wgap = 0;
    always @(posedge clk) begin
        if (wmode) begin
            logic [31:0] wn; logic v;
            wn = wcnt + ((app_txw_valid && app_txw_ready) ? (txw_two_ok ? 32'd2 : 32'd1) : 32'd0);
            v = wstream && ($urandom % 100) >= wgap;
            wcnt <= wn; app_txw_valid <= v; app_txw_data <= wn; txw_hi <= wn + 32'd1; txw_two <= v;
        end else begin
            if (app_txw_valid && app_txw_ready) void'(txw_q.pop_front());
            if (txw_q.size() > (app_txw_valid && app_txw_ready ? 0 : 0)) begin
                app_txw_valid <= 1; app_txw_data <= txw_q[0];
            end else begin
                app_txw_valid <= 0;
            end
        end
    end
    task automatic app_send_words(logic [7:0] b[$]);
        for (int i = 0; i < b.size(); i += 4) txw_q.push_back({b[i + 3], b[i + 2], b[i + 1], b[i]});
        do @(posedge clk); while (txw_q.size() != 0);
    endtask
    // background helpers (Verilator's fork/join is not reliable with nested tasks)
    logic [7:0] app_q[$];
    int app_go = 0, app_delay = 0, app_done = 0;
    initial if (RUN) forever begin
        @(posedge clk);
        if (app_go) begin
            app_go = 0;
            repeat (app_delay) @(posedge clk);
            app_send(app_q);
            app_done = 1;
        end
    end
    int ready_after = 0;
    initial if (RUN) forever begin
        @(posedge clk);
        if (ready_after > 0) begin
            ready_after--;
            if (ready_after == 0) app_rx_ready = 1;
        end
    end

`ifdef USB3_DBG
    logic [4:0] st_q;
    always @(posedge clk) begin
        if (ltssm_state != st_q) $display("t=%0t LTSSM %0d -> %0d", $time, st_q, ltssm_state);
        st_q <= ltssm_state;
        if (rx_hp_valid) $display("t=%0t dev: HP %024x", $time, rx_hp_hdr);
        if (tx_hp_valid && tx_hp_ready) $display("t=%0t dev: send HP %024x dpp=%0d len=%0d base=%03x", $time, tx_hp_hdr, tx_dpp, tx_dpp_len, tx_dpp_base);
        if (dpp_rd) $display("t=%0t dev: dpp_rd addr %03x (rom_q %08x) -> next rdata", $time, dpp_addr, dev.rom_q);
    end
`endif

    int errors = 0;
    task automatic fail(string m); $display("FAIL [%s] %s", stage, m); errors++; endtask
    logic [7:0] d[$], q[$];
    int res;

    // ---------------------------------------------------------------- STRESS: an xHC's EP1 IN endpoint (la_stream -T)
    // Transfers of x_xpkts packets are queued (x_tq: their deadlines); the endpoint takes up to x_np packets per
    // ACK, ACKs every good data packet, completes a transfer at a short packet or when full, and goes on with the
    // next one. A transfer still open at its deadline times out: the host stops the endpoint (data packets and
    // ERDYs arriving meanwhile are dropped), resubmits it while x_run is set, and restarts the endpoint later with
    // an ACK for the next SeqNum it expects (packets the device thinks in flight may have been dropped: a data
    // packet past that SeqNum gets an ACK with Retry). Checked: the data (the counter stream, in order), no data
    // packet beyond the NumP window the host granted, none while flow controlled (NRDY .. the ACK after ERDY).
    longint x_clk = 0;
    always @(posedge clk) x_clk++;
    int  x_run = 0, x_np = 8, x_xpkts = 16, x_tmo = 60000;
    longint x_tq[$];
    longint x_restart_at = 0;
    int  x_left = 0, x_xbytes = 0, x_lastbytes = 0;
    int  xs = 0, x_hi = 0;                 // unwrapped SeqNums: the next one expected, the end of the granted window
    bit  x_flow = 0, x_stopped = 1, x_rty = 0, x_short = 0;
    int  x_aborts = 0, x_resets = 0;
    int  x_viol = 0, x_dropped = 0, x_ooo = 0, x_xfers = 0, x_tmos = 0, x_pkts = 0, x_erdy_drop = 0, x_erdy_unexp = 0, x_nrdy = 0;
    logic [31:0] x_wexp = 0;
    int  x_trace = 0;
    function automatic int x_min(int a, int b); return a < b ? a : b; endfunction
    int  x_ackdly = 0, x_pause_pct = 0, x_abort = 0;
    bit  x_paused = 0; longint x_resume_at = 0;
    // an ACK for the packets the host takes now: NumP 0 now and then (no room: resumed later with an ACK for the
    // same SeqNum), after a delay of up to x_ackdly clocks
    task automatic x_ack_more(int want);
        if (x_ackdly != 0) repeat ($urandom % x_ackdly) @(posedge clk);
        if (want != 0 && !x_paused && ($urandom % 100) < x_pause_pct) begin
            x_paused = 1; x_resume_at = x_clk + 50 + $urandom % 2000;
        end
        x_ack(x_paused ? 0 : want);
    endtask
    task automatic x_ack(int nump, bit rty = 0);
        if (x_trace) $display("t=%0t xhc: ACK seq %0d nump %0d rty %0d", $time, xs, nump, rty);
        host.send_hp(host.h_tp(4'b0001, 1, 1, 5'(nump), 5'(xs), rty));
        if (xs + nump > x_hi) x_hi = xs + nump;
    endtask
    task automatic x_submit(int n, longint tmo);
        bit was_empty = x_tq.size() == 0;
        for (int i = 0; i < n; i++) x_tq.push_back(x_clk + tmo);
        if (was_empty) begin x_left = x_xpkts; x_xbytes = 0; x_stopped = 1; x_restart_at = x_clk + 20 + $urandom % 200; end
    endtask
    task automatic x_done_xfer();    // the head transfer completed
        x_xfers++; x_lastbytes = x_xbytes;
        void'(x_tq.pop_front());
        if (x_run) x_tq.push_back(x_clk + x_tmo);
        x_left = x_xpkts; x_xbytes = 0;
    endtask
    initial if (RUN && STRESS) forever begin
        logic [95:0] h;
        @(posedge clk);
        // the head transfer timed out: cancelled (WinUSB: the endpoint is stopped), resubmitted while running
        if (x_tq.size() != 0 && x_clk >= x_tq[0]) begin
            x_tmos++; x_lastbytes = x_xbytes;
            if (x_trace) $display("t=%0t xhc: transfer timed out (%0d bytes), %0d queued", $time, x_xbytes, x_tq.size() - 1);
            void'(x_tq.pop_front());
            if (x_run) x_tq.push_back(x_clk + x_tmo);
            x_left = x_xpkts; x_xbytes = 0;
            x_stopped = 1; x_flow = 0; x_rty = 0;
            x_restart_at = x_clk + 100 + $urandom % 3000;
        end
        if (x_stopped && x_tq.size() != 0 && x_clk >= x_restart_at) begin
            x_stopped = 0; x_flow = 0; x_rty = 0; x_paused = 0;
            x_ack(x_min(x_np, x_left), x_abort == 2 && $urandom % 2);
        end
        if (x_paused && !x_stopped && x_tq.size() != 0 && x_clk >= x_resume_at) begin
            x_paused = 0;
            if (!x_flow) x_ack(x_min(x_np, x_left));
        end
        // WinUSB AbortPipe: every queued transfer cancelled at once (the endpoint stopped), the queue
        // resubmitted later while running
        if (x_abort != 0 && x_tq.size() != 0 && !x_stopped && ($urandom % 30000) == 0) begin
            int n = x_tq.size();
            if (x_trace) $display("t=%0t xhc: abort (%0d transfers)", $time, n);
            x_tmos += n; x_tq.delete(); x_stopped = 1; x_flow = 0; x_rty = 0; x_paused = 0; x_aborts++;
            if (x_run) begin
                for (int i = 0; i < n; i++) x_tq.push_back(x_clk + x_tmo);
                x_left = x_xpkts; x_xbytes = 0; x_restart_at = x_clk + 100 + $urandom % 3000;
            end
        end
        while (host.rx_tp1.size() != 0) begin
            h = host.rx_tp1.pop_front();
            if (h[4:0] == 5'b01000) begin
                int n, dseq, dd; logic g; logic [7:0] pl[$];
                if (host.dpq1_len.size() == 0) begin fail("xhc: DP without DPP"); continue; end
                n = host.dpq1_len.pop_front(); g = host.dpq1_ok.pop_front();
                pl.delete(); for (int i = 0; i < n; i++) pl.push_back(host.dpq1_bytes.pop_front());
                dseq = h[36:32];
                dd = (dseq - xs) & 31; dd = dd < 16 ? xs + dd : xs + dd - 32;
                if (x_trace) $display("t=%0t xhc: DP seq %0d (%0d, exp %0d, hi %0d) len %0d%s", $time, dseq, dd, xs, x_hi, n, x_stopped || x_tq.size() == 0 ? " dropped" : "");
                if (x_stopped || x_tq.size() == 0) begin x_dropped++; continue; end
                if (x_flow) begin x_viol++; fail($sformatf("xhc: DP seq %0d while flow controlled", dseq)); end
                if (dd >= x_hi) begin x_viol++; fail($sformatf("xhc: DP seq %0d beyond the NumP window (exp %0d, hi %0d)", dseq, xs, x_hi)); end
                if (dd < xs) continue;                       // sent before a retry
                if (dd > xs || !g) begin
                    if (!x_rty) begin x_ooo++; x_rty = 1; x_ack(x_min(x_np, x_left), 1); end
                    continue;
                end
                x_rty = 0;
                if (n % 4 != 0) fail($sformatf("xhc: packet length %0d", n));
                for (int i = 0; i + 3 < n; i += 4) begin
                    logic [31:0] w = {pl[i + 3], pl[i + 2], pl[i + 1], pl[i]};
                    if (w != x_wexp) begin fail($sformatf("xhc: data word %08x exp %08x (seq %0d)", w, x_wexp, dseq)); x_wexp = w; end
                    x_wexp++;
                end
                xs++; x_pkts++; x_left--; x_xbytes += n;
                if (n < 1024) x_short = 1;
                if (n < 1024 || x_left == 0) begin
                    x_done_xfer();
                    x_ack_more(x_tq.size() != 0 ? x_min(x_np, x_left) : 0);
                end else x_ack_more(x_min(x_np, x_left));
            end else if (h[35:32] == 4'b0010) begin      // NRDY
                if (x_trace) $display("t=%0t xhc: NRDY", $time);
                x_nrdy++;
                if (!x_stopped && x_tq.size() != 0) x_flow = 1;
            end else if (h[35:32] == 4'b0011) begin      // ERDY
                if (x_trace) $display("t=%0t xhc: ERDY%s", $time, x_stopped || x_tq.size() == 0 ? " dropped" : "");
                if (x_stopped || x_tq.size() == 0) x_erdy_drop++;
                else begin
                    if (!x_flow) x_erdy_unexp++;
                    x_flow = 0; x_paused = 0;
                    x_ack_more(x_min(x_np, x_left));
                end
            end else begin
                fail($sformatf("xhc: unexpected EP1 header %024x", h));
            end
        end
    end
    // a slow host: LCRD_x held back now and then
    int hold_min = 0, hold_max = 0, hold_gap_min = 2000, hold_gap_max = 20000, holds = 0;
    initial if (RUN && STRESS) forever begin
        @(posedge clk);
        if (hold_max != 0) begin
            repeat ($urandom_range(hold_gap_min, hold_gap_max)) @(posedge clk);
            if (hold_max != 0) begin
                host.lcrd_hold = 1; holds++;
                repeat ($urandom_range(hold_min, hold_max)) @(posedge clk);
                host.lcrd_hold = 0;
            end
        end
    end
    int ncap = 6;
    int ocheck = 1;   // (+ocheck=0: overruns not checked, to see what they lead to)
    initial if (RUN && STRESS) void'($value$plusargs("ocheck=%d", ocheck));
    // late data: a few words from the source after a delay (in the background), e.g. while the endpoint is stopped
    int late_at = -1, late_len = 0;
    initial if (RUN && STRESS) forever begin
        @(posedge clk);
        if (late_at >= 0) begin
            int a = late_at, l = late_len;
            late_at = -1;
            repeat (a) @(posedge clk);
            wstream = 1; repeat (l) @(posedge clk); wstream = 0;
        end
    end
    // (+dbg0=1: EP0 traffic and Usb3Device's transmit queue as seen at the device)
    int dbg0 = 0;
    initial if (RUN && STRESS) void'($value$plusargs("dbg0=%d", dbg0));
    always @(posedge clk) if (dbg0 != 0) begin
        if (rx_hp_valid && rx_hp_hdr[43:40] == 0 && (rx_hp_hdr[4:0] == 5'b00100 || rx_hp_hdr[4:0] == 5'b01000))
            $display("t=%0t dev rx EP0 %024x", $time, rx_hp_hdr);
        if (tx_hp_valid && tx_hp_ready) $display("t=%0t dev tx %024x (rq_n %0d)", $time, tx_hp_hdr, dev.rq_n);
        if (dpp_end || dpp_err) $display("t=%0t dev dpp %s", $time, dpp_end ? "end" : "err");
        if (dev.dbg_ev) $display("t=%0t dev dbg_ev", $time);
    end
    // STRESS: the link must stay in U0 (this host model does no Recovery): report a go_recovery and its cause
    logic stress_on = 0;
    always @(posedge clk) if (stress_on && link_rec != 0 && link_rec != 9)   // (9: a CREDIT_HP timeout ignored)
        fail($sformatf("link: go_recovery, cause %0d (Usb3Link rec_why)", link_rec));
    initial if (RUN && STRESS) begin
        wait (stress_on && errors != 0);
        repeat (2000) @(posedge clk);
        $fatal(1, "FAIL usb3_device (stress): %0d errors", errors);
    end
    logic [15:0] dbg2_q; logic hold_q;
    always @(posedge clk) if (dbg0 != 0) begin
        dbg2_q <= g1_dbg2; hold_q <= host.lcrd_hold;
        if (DG1 && g1_dbg2 != dbg2_q) $display("t=%0t link: ctmo %0d credits %0d pending %0d retry %0d txb %0d", $time, g1_dbg2[15:8], g1_dbg2[7:5], g1_dbg2[4], g1_dbg2[3], g1_dbg2[2:0]);
        if (host.lcrd_hold != hold_q) $display("t=%0t host: lcrd_hold %0d (owed %0d)", $time, host.lcrd_hold, host.lcrd_owed, host.kept_total);
    end
    task automatic la_capture(int cap);
        int t;
        // reg_wr(0x00, 0): stop, drain
        stage = $sformatf("la %0d stop/drain", cap);
        if ($urandom % 2) begin late_at = $urandom % 2000; late_len = 1 + $urandom % 300; end
        host.control_xfer(8'h40, 8'h03, 16'h0000, 16'h0000, 0, d, res);
        if (res != 0) begin fail($sformatf("capture %0d: first control transfer (reg_wr 0x00) failed: res %0d", cap, res)); return; end
        // drain: 64 KiB reads until one times out
        x_run = 0; x_xpkts = 64;
        do begin
            x_submit(1, 4000 + $urandom % 4000);
            while (x_tq.size() != 0) @(posedge clk);
        end while (x_lastbytes != 0);
        // group registers, start
        stage = $sformatf("la %0d setup", cap);
        for (int i = 0; i < 4; i++) begin
            host.control_xfer(8'h40, 8'h03, 16'($urandom), 16'h0002 + 16'(i), 0, d, res);
            if (res != 0) fail($sformatf("capture %0d: group reg %0d res %0d", cap, i, res));
        end
        x_run = 1; x_xpkts = 16; x_short = 0;
        x_submit(8, x_tmo);
        host.control_xfer(8'h40, 8'h03, 16'h0001, 16'h0001, 0, d, res);
        if (res != 0) fail($sformatf("capture %0d: start reg res %0d", cap, res));
        stage = $sformatf("la %0d stream", cap);
        wstream = 1;
        repeat ($urandom_range(20000, 80000)) @(posedge clk);
        // stop while streaming, let the device flush its last packet
        stage = $sformatf("la %0d stop", cap);
        host.control_xfer(8'h40, 8'h03, 16'h0000, 16'h0000, 0, d, res);
        if (res != 0) fail($sformatf("capture %0d: stop reg res %0d", cap, res));
        wstream = 0;
        t = 0; while (!x_short && t < 200000) begin @(posedge clk); t++; end
        if (!x_short) fail($sformatf("capture %0d: no short packet at the end", cap));
        // the rest of the transfers time out
        repeat ($urandom_range(0, 3000)) @(posedge clk);
        x_run = 0;
        while (x_tq.size() != 0) @(posedge clk);
        if ($urandom % 2) begin late_at = $urandom % 3000; late_len = 1 + $urandom % 300; end
        // now and then a pipe reset (CLEAR_FEATURE(ENDPOINT_HALT) on 0x81): both sides start again at SeqNum 0
        if (x_abort == 2 && $urandom % 3 == 0) begin
            repeat ($urandom_range(0, 3000)) @(posedge clk);
            host.control_xfer(8'h02, 8'h01, 16'h0000, 16'h0081, 0, d, res);
            if (res != 0) fail($sformatf("capture %0d: CLEAR_FEATURE res %0d", cap, res));
            xs = 0; x_hi = 0; x_resets++;
        end
        if (host.buf_overrun != 0 && ocheck) fail($sformatf("host header buffers overrun %0d times (the device sent more headers than it had credits)", host.buf_overrun));
        $display("t=%0t capture %0d: pkts %0d xfers %0d tmos %0d aborts %0d resets %0d dropped %0d ooo %0d nrdy %0d erdy dropped %0d unexp %0d holds %0d",
                 $time, cap, x_pkts, x_xfers, x_tmos, x_aborts, x_resets, x_dropped, x_ooo, x_nrdy, x_erdy_drop, x_erdy_unexp, holds);
        repeat ($urandom_range(0, 5000)) @(posedge clk);
    endtask

    task automatic wait_clk(int n); repeat (n) @(posedge clk); endtask

    initial if (RUN) begin
        wait_clk(5); @(negedge clk); rst = 0; wait_clk(5);
        stage = "linkup";
        host.link_up(64, DG1);
        begin int n = 0; while (!link_configured && n < 20000) begin @(posedge clk); n++; end end
        if (!link_configured) fail("link not configured");
        wait_clk(100);

        // ---------------------------------------------------------------- device descriptor
        stage = "get device";
        host.control_xfer(8'h80, 8'h06, 16'h0100, 0, 18, d, res);
        if (res != 0) fail($sformatf("result %0d", res));
        if (d.size() != 18) fail($sformatf("len %0d", d.size()));
        else begin
            $display("device descriptor: %p", d);
            if (d[0] != 18 || d[1] != 1 || {d[3], d[2]} != 16'h0320 || d[7] != 9) fail("device descriptor fields");
            if ({d[9], d[8]} != 16'h1209 || {d[11], d[10]} != 16'h0001) fail("vid/pid");
        end
        // short read
        host.control_xfer(8'h80, 8'h06, 16'h0100, 0, 8, d, res);
        if (res != 0 || d.size() != 8) fail("short device descriptor");

        // ---------------------------------------------------------------- address
        stage = "set address";
        host.control_xfer(8'h00, 8'h05, 16'd5, 0, 0, d, res);
        if (res != 0) fail("set address");
        wait_clk(10);
        if (dev_address != 5) fail($sformatf("address %0d", dev_address));
        host.dev_address = 5;

        // ---------------------------------------------------------------- configuration / BOS / strings
        stage = "get config";
        host.control_xfer(8'h80, 8'h06, 16'h0200, 0, 9, d, res);
        if (res != 0 || d.size() != 9 || {d[3], d[2]} != 44) fail("config header");
        host.control_xfer(8'h80, 8'h06, 16'h0200, 0, 255, d, res);
        if (res != 0 || d.size() != 44) fail($sformatf("config full %0d", d.size()));
        else begin
            if (d[9] != 9 || d[10] != 4) fail("interface");
            if (d[18] != 7 || d[19] != 5 || d[20] != 8'h01 || {d[23], d[22]} != 1024) fail("ep out");
            if (d[25] != 6 || d[26] != 8'h30) fail("ep companion");
            if (d[31] != 7 || d[33] != 8'h81) fail("ep in");
        end
        stage = "get bos";
        host.control_xfer(8'h80, 8'h06, 16'h0F00, 0, 5, d, res);
        if (res != 0 || d.size() != 5 || d[1] != 8'h0F || {d[3], d[2]} != 70 || d[4] != 4) fail("bos header");
        host.control_xfer(8'h80, 8'h06, 16'h0F00, 0, 70, d, res);
        if (res != 0 || d.size() != 70) fail("bos full");
        // USB 2.0 Extension (7), SuperSpeed (10), SuperSpeedPlus (20: 1 SSID, 2 attributes, 10 Gb/s RX/TX), MS OS 2.0 (28)
        else if (d[5] != 7 || d[7] != 2 || d[12] != 10 || d[14] != 3 || d[22] != 20 || d[24] != 8'h0A || d[26] != 1 ||
                 {d[37], d[36], d[35], d[34]} != 32'h000A4030 || {d[41], d[40], d[39], d[38]} != 32'h000A40B0 || d[42] != 28 || d[44] != 5) fail("bos capabilities");
        stage = "get string";
        host.control_xfer(8'h80, 8'h06, 16'h0300, 0, 255, d, res);
        if (res != 0 || d.size() != 4 || {d[3], d[2]} != 16'h0409) fail("string 0");
        host.control_xfer(8'h80, 8'h06, 16'h0302, 16'h0409, 255, d, res);
        if (res != 0 || d.size() != 28 || d[2] != "U") fail("string 2");
        // unsupported descriptor -> STALL
        stage = "stall";
        host.control_xfer(8'h80, 8'h06, 16'h0600, 0, 10, d, res);
        if (res != 1) fail($sformatf("qualifier not stalled (%0d)", res));
        host.control_xfer(8'h80, 8'h06, 16'h0100, 0, 18, d, res);   // still works afterwards
        if (res != 0 || d.size() != 18) fail("after stall");

        // ---------------------------------------------------------------- configure
        stage = "set config";
        host.control_xfer(8'h00, 8'h09, 16'd1, 0, 0, d, res);
        if (res != 0) fail("set configuration");
        wait_clk(10);
        if (!dev_configured) fail("not configured");
        host.control_xfer(8'h80, 8'h08, 0, 0, 1, d, res);
        if (res != 0 || d.size() != 1 || d[0] != 1) fail("get configuration");
        host.control_xfer(8'h80, 8'h00, 0, 0, 2, d, res);
        if (res != 0 || d.size() != 2 || d[0] != 0) fail("get status");
        d.delete(); for (int i = 0; i < 6; i++) d.push_back(i);
        host.control_xfer(8'h00, 8'h30, 0, 0, 6, d, res);   // SET_SEL with 6 bytes OUT
        if (res != 0) fail("set sel");
        host.control_xfer(8'h00, 8'h31, 16'd40, 0, 0, d, res);
        if (res != 0) fail("set isoch delay");
        host.control_xfer(8'h00, 8'h03, 16'd48, 0, 0, d, res); // U1_ENABLE
        if (res != 0) fail("u1 enable");

        // ---------------------------------------------------------------- vendor requests
        stage = "vendor";
        host.control_xfer(8'h40, 8'h02, 16'hBEEF, 0, 0, d, res);
        if (res != 0 || vendor_reg != 16'hBEEF) fail("vendor out");
        host.control_xfer(8'hC0, 8'h01, 0, 0, 4, d, res);
        if (res != 0 || d.size() != 4 || {d[3], d[2], d[1], d[0]} != 32'hCAFE1234) fail("vendor in");
        // register port: write two registers, read them back
        host.control_xfer(8'h40, 8'h03, 16'h1234, 16'h0005, 0, d, res);
        if (res != 0) fail("reg write 5");
        host.control_xfer(8'h40, 8'h03, 16'hABCD, 16'h0011, 0, d, res);
        if (res != 0) fail("reg write 0x11");
        host.control_xfer(8'hC0, 8'h04, 0, 16'h0005, 4, d, res);
        if (res != 0 || d.size() != 4 || {d[3], d[2], d[1], d[0]} != 32'hFA001234) fail("reg read 5");
        host.control_xfer(8'hC0, 8'h04, 0, 16'h0011, 4, d, res);
        if (res != 0 || d.size() != 4 || {d[3], d[2], d[1], d[0]} != 32'hEE00ABCD) fail("reg read 0x11");
        host.control_xfer(8'hC0, 8'h20, 0, 7, 30, d, res);
        if (res != 0 || d.size() != 30 || d[0] != 10 || d[8] != 30) fail("ms os 2.0 set");

        // ---------------------------------------------------------------- bulk OUT
        stage = "bulk out";
        app_rx_q.delete();
        q.delete(); for (int i = 0; i < 1024; i++) q.push_back(i * 3 + 1);
        host.bulk_out(q, res);
        if (res != 0) fail($sformatf("bulk out res %0d", res));
        begin int n = 0; while (app_rx_q.size() < 1024 && n < 5000) begin @(posedge clk); n++; end end
        if (app_rx_q.size() != 1024) fail($sformatf("app got %0d bytes", app_rx_q.size()));
        else for (int i = 0; i < 1024; i++) if (app_rx_q[i] != q[i]) begin fail($sformatf("bulk out data at %0d: got %02x %02x %02x %02x exp %02x %02x %02x %02x", i, app_rx_q[i], app_rx_q[i+1], app_rx_q[i+2], app_rx_q[i+3], q[i], q[i+1], q[i+2], q[i+3])); break; end
        // flow control: app not ready -> second packet gets NRDY, then ERDY after draining
        app_rx_q.delete(); app_rx_ready = 0;
        q.delete(); for (int i = 0; i < 100; i++) q.push_back(i);
        host.bulk_out(q, res);
        if (res != 0) fail("bulk out #2");
        q.delete(); for (int i = 0; i < 50; i++) q.push_back(200 + i);
        ready_after = 2000;
        host.bulk_out(q, res);
        if (res != 0) fail($sformatf("bulk out #3 res %0d", res));
        begin int n = 0; while (app_rx_q.size() < 150 && n < 5000) begin @(posedge clk); n++; end end
        if (app_rx_q.size() != 150) fail($sformatf("app got %0d bytes (flow)", app_rx_q.size()));
        else if (app_rx_q[0] != 0 || app_rx_q[99] != 99 || app_rx_q[100] != 200 || app_rx_q[149] != 249) fail("flow data");

        // ---------------------------------------------------------------- bulk IN
        stage = "bulk in";
        // nothing queued: NRDY, then the app sends 37 bytes -> flushed after idle -> ERDY -> DP
        app_q.delete(); for (int i = 0; i < 37; i++) app_q.push_back(8'h40 + i);
        app_delay = 300; app_done = 0; app_go = 1;
        host.bulk_in(d, res);
        if (res != 0) fail($sformatf("bulk in res %0d", res));
        if (d.size() != 37) fail($sformatf("bulk in got %0d", d.size()));
        else for (int i = 0; i < 37; i++) if (d[i] != 8'h40 + i) begin fail("bulk in data"); break; end
        // 2 full packets + 10 bytes streamed while the host reads (two packet buffers)
        q.delete(); for (int i = 0; i < 2058; i++) q.push_back(i * 5 + 7);
        app_q = q; app_delay = 0; app_done = 0; app_go = 1;
        wait_clk(125 * 30);
        host.bulk_in(d, res);
        if (res != 0 || d.size() != 1024) fail($sformatf("full packet 1: res %0d len %0d", res, d.size()));
        else for (int i = 0; i < 1024; i++) if (d[i] != q[i]) begin fail("full packet 1 data"); break; end
        host.bulk_in(d, res);
        if (res != 0 || d.size() != 1024) fail($sformatf("full packet 2: res %0d len %0d", res, d.size()));
        else for (int i = 0; i < 1024; i++) if (d[i] != q[1024 + i]) begin fail("full packet 2 data"); break; end
        begin int n = 0; while (!app_done && n < 20000) begin @(posedge clk); n++; end end
        wait_clk(125 * 30);
        host.bulk_in(d, res);
        if (res != 0 || d.size() != 10) fail($sformatf("tail packet: res %0d len %0d", res, d.size()));
        else for (int i = 0; i < 10; i++) if (d[i] != q[2048 + i]) begin fail("tail data"); break; end
        // exactly one full packet, then idle: a ZLP follows
        q.delete(); for (int i = 0; i < 1024; i++) q.push_back(i);
        app_send(q);
        wait_clk(125 * 30);
        host.bulk_in(d, res);
        if (res != 0 || d.size() != 1024) fail("exact packet");
        host.bulk_in(d, res);
        if (res != 0 || d.size() != 0) fail($sformatf("zlp: res %0d len %0d", res, d.size()));
        // 32-bit entry: two full packets and a 12-byte tail, 4 bytes per clock
        stage = "bulk in words";
        q.delete(); for (int i = 0; i < 2060; i++) q.push_back(8'(i * 11 + 5));
        begin logic [7:0] q2[$]; q2 = q[0:2047]; app_send_words(q2); end   // fills both packet buffers
        wait_clk(125 * 30);
        host.bulk_in(d, res);
        if (res != 0 || d.size() != 1024) fail($sformatf("word packet 1: res %0d len %0d", res, d.size()));
        else for (int i = 0; i < 1024; i++) if (d[i] != q[i]) begin fail($sformatf("word packet 1 data at %0d", i)); break; end
        host.bulk_in(d, res);
        if (res != 0 || d.size() != 1024) fail($sformatf("word packet 2: res %0d len %0d", res, d.size()));
        else for (int i = 0; i < 1024; i++) if (d[i] != q[1024 + i]) begin fail("word packet 2 data"); break; end
        // the stream went idle after full packets: a ZLP ends that transfer first
        host.bulk_in(d, res);
        if (res != 0 || d.size() != 0) fail($sformatf("word zlp: res %0d len %0d", res, d.size()));
        begin logic [7:0] q3[$]; q3 = q[2048:2059]; app_send_words(q3); end
        wait_clk(125 * 30);
        host.bulk_in(d, res);
        if (res != 0 || d.size() != 12) fail($sformatf("word tail: res %0d len %0d", res, d.size()));
        else for (int i = 0; i < 12; i++) if (d[i] != q[2048 + i]) begin fail("word tail data"); break; end
        // bursts: 6 full packets and a 100-byte tail through the 32-bit entry (fits the 8 buffers),
        // read with NumP 4 (several packets per acknowledgement); the 3rd packet is answered with a
        // retry once, so the device resends it and the ones after it
        stage = "bulk in burst";
        q.delete(); for (int i = 0; i < 6244; i++) q.push_back(8'(i * 7 + 13));
        app_send_words(q);
        wait_clk(125 * 30);
        host.bulk_in_burst(4, 16, 2, d, res);
        if (res != 0 || d.size() != 6244) fail($sformatf("burst: res %0d len %0d", res, d.size()));
        else for (int i = 0; i < 6244; i++) if (d[i] != q[i]) begin fail($sformatf("burst data at %0d", i)); break; end
        if (host.burst_dropped == 0) fail("burst: no packets were in flight at the retry");
        // flow control within a burst: read with nothing queued (NRDY), the data arrives later (ERDY),
        // then the host's ACK - no data packet may go out before it
        stage = "bulk in burst flow";
        app_q.delete(); for (int i = 0; i < 200; i++) app_q.push_back(8'h80 + 8'(i));
        app_delay = 500; app_done = 0; app_go = 1;
        host.bulk_in_burst(4, 16, -1, d, res);
        if (res != 0 || d.size() != 200) fail($sformatf("burst flow: res %0d len %0d", res, d.size()));
        else for (int i = 0; i < 200; i++) if (d[i] != 8'h80 + 8'(i)) begin fail("burst flow data"); break; end
        if (host.proto_err != 0) fail($sformatf("host protocol errors %0d", host.proto_err));
        // a short packet inside the queued data ends the host's transfer: the device must not run
        // ahead into the next packets (the host drops them) - 2 full packets, a 100-byte short one,
        // then 3 more full ones, read with NumP 8 as two transfers
        stage = "bulk in burst short";
        q.delete(); for (int i = 0; i < 2148; i++) q.push_back(8'(i * 3 + 1));
        app_send_words(q);
        wait_clk(125 * 30);         // idle: the 100-byte tail closes as a short packet
        q2_short.delete(); for (int i = 0; i < 3072; i++) q2_short.push_back(8'(i * 5 + 2));
        app_send_words(q2_short);
        wait_clk(125 * 5);
        host.bulk_in_burst(8, 16, -1, d, res);
        if (res != 0 || d.size() != 2148) fail($sformatf("short 1: res %0d len %0d", res, d.size()));
        else for (int i = 0; i < 2148; i++) if (d[i] != q[i]) begin fail("short 1 data"); break; end
        host.bulk_in_burst(8, 3, -1, d, res);
        if (res != 0 || d.size() != 3072) fail($sformatf("short 2: res %0d len %0d (discarded %0d)", res, d.size(), host.burst_discarded));
        else for (int i = 0; i < 3072; i++) if (d[i] != q2_short[i]) begin fail("short 2 data"); break; end
        wait_clk(125 * 30);
        host.bulk_in(d, res);       // the ZLP after the idle full packets
        if (res != 0 || d.size() != 0) fail($sformatf("short zlp: res %0d len %0d", res, d.size()));
        if (host.proto_err != 0) fail($sformatf("host protocol errors %0d", host.proto_err));
        // all 16 buffers (bMaxBurst 15): 15 full packets and a 300-byte tail read with NumP 16, the
        // 10th packet answered with a retry; twice, so the 4-bit buffer indices wrap
        stage = "bulk in burst 16";
        for (int r = 0; r < 2; r++) begin
            q.delete(); for (int i = 0; i < 15660; i++) q.push_back(8'(i * 11 + r * 5 + 3));
            app_send_words(q);
            wait_clk(125 * 30);
            host.bulk_in_burst(16, 16, 9, d, res);
            if (res != 0 || d.size() != 15660) fail($sformatf("burst 16 #%0d: res %0d len %0d", r, res, d.size()));
            else for (int i = 0; i < 15660; i++) if (d[i] != q[i]) begin fail($sformatf("burst 16 #%0d data at %0d", r, i)); break; end
        end
        if (host.proto_err != 0) fail($sformatf("host protocol errors %0d", host.proto_err));
        // ClearFeature(ENDPOINT_HALT) on EP1 IN while packets are in flight (sent, never acknowledged: a
        // transfer the host gave up on): the host starts again at SeqNum 0 and gets the same packets.
        // (The device kept its in-flight count, found the packets "already sent" and answered the ACK
        // for 0 with neither a DP nor an NRDY: on hardware, the pipe stayed dead after an error.)
        stage = "clear halt in flight";
        q.delete(); for (int i = 0; i < 4096; i++) q.push_back(8'(i * 13 + 7));
        app_send_words(q);
        wait_clk(125 * 30);
        host.send_hp(host.h_tp(4'b0001, 1, 1, 5'd4, host.ep1_in_seq));
        wait_clk(125 * 20);
        if (host.rx_tp.size() == 0) fail("clear halt: no packets sent");
        while (host.rx_tp.size() != 0) begin
            if (host.rx_tp[0][4:0] == 5'b01000 && host.dpq_len.size() != 0) begin
                int m = host.dpq_len.pop_front(); void'(host.dpq_ok.pop_front());
                repeat (m) void'(host.dpq_bytes.pop_front());
            end
            void'(host.rx_tp.pop_front());
        end
        d.delete();
        host.control_xfer(8'h02, 8'h01, 16'h0000, 16'h0081, 0, d, res);
        if (res != 0) fail($sformatf("clear halt: CLEAR_FEATURE res %0d", res));
        host.ep1_in_seq = 0; host.ep1_in_eob = 0;
        host.bulk_in_burst(4, 4, -1, d, res);
        if (res != 0 || d.size() != 4096) fail($sformatf("clear halt: res %0d len %0d", res, d.size()));
        else for (int i = 0; i < 4096; i++) if (d[i] != q[i]) begin fail($sformatf("clear halt data at %0d", i)); break; end
        wait_clk(125 * 30);
        host.bulk_in(d, res);       // the ZLP after the idle full packets
        if (res != 0 || d.size() != 0) fail($sformatf("clear halt zlp: res %0d len %0d", res, d.size()));
        if (host.proto_err != 0) fail($sformatf("host protocol errors %0d", host.proto_err));
        // SeqNum wraps 31 -> 0: 34 more IN transfers (the device ignored the ACK with SeqNum 0
        // after 31 - a widened "seq + 1" compare - and the host timed out on the 33rd packet)
        stage = "seq wrap";
        for (int r = 0; r < 34; r++) begin
            q.delete(); for (int i = 0; i < 4; i++) q.push_back(8'(r * 4 + i));
            app_send(q);
            wait_clk(125 * 30);
            host.bulk_in(d, res);
            if (res != 0 || d.size() != 4 || d[0] != q[0] || d[3] != q[3]) begin
                fail($sformatf("wrap round %0d: res %0d len %0d", r, res, d.size())); break;
            end
        end
        if (host.proto_err != 0) fail($sformatf("host protocol errors %0d", host.proto_err));
        if (host.lgood_err || host.lcrd_err || host.hsn_err) fail("link ack errors");

        if (STRESS) begin
            int sd;
            if ($value$plusargs("seed=%d", sd)) void'($urandom(sd));
            if ($value$plusargs("ncap=%d", ncap)) ;
            if ($value$plusargs("xtrace=%d", x_trace)) ;
            host.split_ep = 1; host.tp_timeout = 1_000_000; stress_on = 1;
            // a header buffer the host never releases (an AMD xHC keeps the 2 of our LMPs) and LCRD_x returned
            // 0..599 clocks after the LGOOD_n: an LCRD_x landing in the clock a header is sent is what lost a
            // credit count in usb3_link (hardware: a control transfer response lost, la_stream timed out)
            host.lcrd_keep = 1;
            wmode = 1; wcnt = 0; x_wexp = 0; wgap = 10;
            xs = host.ep1_in_seq; x_hi = xs;
            hold_min = 100; hold_max = 1000;   // (shorter than PENDING_HP_TIMER: see usb3_link)
            if ($value$plusargs("hmax=%d", hold_max)) ;
            if ($value$plusargs("keep=%d", host.lcrd_keep)) ;
            x_ackdly = 100; x_pause_pct = 3; x_abort = 2;
            if ($value$plusargs("lbad=%d", host.lbad_pct)) ;
            host.overrun_drop = 1;
            host.lcrd_jit = 600;
            if ($value$plusargs("jit=%d", host.lcrd_jit)) ;
            if ($value$plusargs("odrop=%d", host.overrun_drop)) ;
            host.lbad_trace = dbg0 != 0;
            if ($value$plusargs("ackdly=%d", x_ackdly)) ;
            if ($value$plusargs("pause=%d", x_pause_pct)) ;
            if ($value$plusargs("abort=%d", x_abort)) ;
            for (int c = 0; c < ncap; c++) begin
                x_np = 4 + $urandom % 13;
                la_capture(c);
                if (errors != 0) break;
            end
            if (host.proto_err != 0) fail($sformatf("host protocol errors %0d", host.proto_err));
            if (host.lgood_err || host.lcrd_err || host.hsn_err) fail("link ack errors");
            if (host.buf_overrun != 0 && ocheck) fail($sformatf("host header buffers overrun %0d times", host.buf_overrun));
            $display("stress: LBAD sent %0d, LRTY received %0d", host.lbad_sent, host.lrty_rx);
            if (ltssm_state != 5'd11) fail($sformatf("LTSSM state %0d (not U0)", ltssm_state));
        end

        if (errors == 0) begin $display("PASS usb3_device"); $finish; end
        else $fatal(1, "FAIL usb3_device: %0d errors", errors);
        $finish;
    end
endmodule
