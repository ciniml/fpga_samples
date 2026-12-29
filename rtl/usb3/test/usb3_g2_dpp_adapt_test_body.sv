// SPDX-License-Identifier: BSL-1.0
// Copyright Kenta Ida 2026.
// Distributed under the Boost Software License, Version 1.0.
//    (See accompanying file LICENSE_1_0.txt or copy at
//          https://www.boost.org/LICENSE_1_0.txt)
// Usb3G2DppAdapt: two back-to-back 8-byte payloads (start / word / end records, with
// a stale byte enable on the end record as the parser produces it) must come out as
// start, two 32-bit words, end -- twice, with nothing in between (r50 on the Console:
// a registered pop let the record count lag and the second SETUP payload never came out).
`timescale 1ns/1ps
module usb3_g2_dpp_adapt_test_body #(parameter bit RUN = 0);
    logic clk = 0, rst = 1;
    always #3.2 clk = ~clk;
    logic i_start = 0, i_valid = 0, i_end = 0, i_err = 0; logic [63:0] i_data = 0; logic [7:0] i_be = 0;
    logic o_start, o_valid, o_end, o_err, o_ovf; logic [31:0] o_data; logic [3:0] o_be;
    Usb3G2DppAdapt dut(.i_clk(clk), .i_rst(rst), .i_start(i_start), .i_valid(i_valid), .i_data(i_data), .i_be(i_be), .i_end(i_end), .i_err(i_err),
        .o_start(o_start), .o_valid(o_valid), .o_data(o_data), .o_be(o_be), .o_end(o_end), .o_err(o_err), .o_overflow(o_ovf));
    int errors = 0, n_start = 0, n_word = 0, n_end = 0;
    logic [31:0] words[$];
    always @(posedge clk) if (!rst) begin
        if (o_start) n_start++;
        if (o_valid) begin n_word++; words.push_back(o_data); if (o_be !== 4'hF) begin $display("FAIL be %h", o_be); errors++; end end
        if (o_end) n_end++;
        if (o_err || o_ovf) begin $display("FAIL err/ovf"); errors++; end
    end
    task automatic payload(logic [63:0] d, int gap);
        @(posedge clk); i_start <= 1; i_be <= 8'hFF; i_data <= 64'hdead_beef_dead_beef; // stale be on start, as the parser
        @(posedge clk); i_start <= 0; i_valid <= 1; i_data <= d; i_be <= 8'hFF;
        @(posedge clk); i_valid <= 0;
        repeat (gap) @(posedge clk);
        i_end <= 1;                      // stale i_be / i_data remain
        @(posedge clk); i_end <= 0;
    endtask
    initial if (RUN) begin
        repeat (3) @(posedge clk); rst <= 0; repeat (2) @(posedge clk);
        payload(64'h0000_0000_0001_0500, 3);
        repeat (2) @(posedge clk);
        payload(64'h0008_0000_0100_0680, 0);
        repeat (40) @(posedge clk);
        if (n_start != 2 || n_word != 4 || n_end != 2) begin
            $display("FAIL counts: start %0d word %0d end %0d (exp 2 4 2)", n_start, n_word, n_end); errors++;
        end
        if (words.size() == 4 && !(words[0] == 32'h00010500 && words[1] == 32'h0 && words[2] == 32'h01000680 && words[3] == 32'h00080000)) begin
            $display("FAIL words %08x %08x %08x %08x", words[0], words[1], words[2], words[3]); errors++;
        end
        if (errors == 0) $display("PASS usb3_g2_dpp_adapt"); else $display("FAIL usb3_g2_dpp_adapt: %0d errors", errors);
        $finish;
    end
endmodule
