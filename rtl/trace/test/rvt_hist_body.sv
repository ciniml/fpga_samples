// rvt_hist test body: random increments (with many back-to-back hits on the
// same bin) and random snapshots; after each snapshot the shadow RAM is read
// from hclk (unrelated clock) and compared with a reference model of the
// counts accumulated in that interval.
`timescale 1ns/1ps
module rvt_hist_body #(
    parameter int AW  = 6,
    parameter bit RUN = 0
) ();
    localparam int N = 1 << AW;
    logic clk = 0, hclk = 0, rst = 1;
    always #5 clk = ~clk;
    always #7 hclk = ~hclk;

    logic          inc_valid = 0, snap_req = 0, busy;
    logic [AW-1:0] inc_idx = 0, h_addr = 0;
    logic [31:0]   h_data;
    rvt_hist #(.AW(AW)) dut (
        .clk(clk), .rst(rst), .inc_valid(inc_valid), .inc_idx(inc_idx),
        .snap_req(snap_req), .snap_busy(busy),
        .hclk(hclk), .h_addr(h_addr), .h_data(h_data));

    int unsigned model [N];   // counts since the last snapshot
    int unsigned snapm [N];   // expected shadow contents
    int fails = 0, snaps = 0;
    longint total = 0;

    always @(posedge clk) if (RUN && !rst) begin
        // the increment presented in this clock belongs to the interval it
        // was accepted in: the snapshot takes effect at the same edge, so an
        // increment in the snap_req clock already goes to the new interval
        if (snap_req && !busy) begin
            for (int i = 0; i < N; i++) begin snapm[i] = model[i]; model[i] = 0; end
        end
        if (inc_valid) begin model[inc_idx]++; total++; end
    end

    initial if (RUN) begin
        repeat (3) @(posedge clk);
        rst <= 0;
        for (int round = 0; round < 12; round++) begin
            int len = 200 + $urandom % 3000;
            logic [AW-1:0] hot = $urandom;
            for (int c = 0; c < len; c++) begin
                @(posedge clk);
                inc_valid <= ($urandom % 4) != 0;
                case ($urandom % 4)
                    0, 1: inc_idx <= hot;                  // runs on one bin
                    2:    inc_idx <= hot + 1;
                    default: inc_idx <= $urandom;
                endcase
                // snapshot in the middle of traffic, sometimes twice quickly
                snap_req <= (c == len - 1) && !busy;
            end
            @(posedge clk); snap_req <= 0;
            // keep counting while the sweep runs
            while (busy || snap_req) begin
                @(posedge clk);
                inc_valid <= $urandom % 2; inc_idx <= $urandom;
            end
            snaps++;
            // read the shadow from hclk (counting goes on meanwhile)
            for (int i = 0; i < N; i++) begin
                @(posedge hclk); h_addr <= i;
                @(posedge hclk); @(negedge hclk);
                if (h_data !== snapm[i]) begin
                    if (fails < 5) $display("[rvt_hist AW=%0d] round %0d bin %0d: got %0d expected %0d", AW, round, i, h_data, snapm[i]);
                    fails++;
                end
            end
        end
        $display("[rvt_hist AW=%0d] %0d snapshots, %0d increments, %0d mismatches", AW, snaps, total, fails);
        if (fails != 0 || snaps == 0) $fatal(1, "[rvt_hist] FAIL");
        $display("[rvt_hist AW=%0d] PASS", AW);
        $finish;
    end
endmodule
