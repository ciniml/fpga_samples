// SPDX-License-Identifier: BSL-1.0
// Copyright Kenta Ida 2026.
// Distributed under the Boost Software License, Version 1.0.
//    (See accompanying file LICENSE_1_0.txt or copy at
//          https://www.boost.org/LICENSE_1_0.txt)
// Unit tests for usb3_g2_pkg: the flattened LFSR-23 updates against a bit-serial
// implementation of the same register (test/usb3_g2_ref.py prints the same values).
`timescale 1ns/1ps
module usb3_g2_prim_test_body #(parameter bit RUN = 0);
    import usb3_g2_pkg::*;
    int errors = 0;
    task automatic check(string what, logic [63:0] got, logic [63:0] exp);
        if (got !== exp) begin
            $display("FAIL %s: got %016x exp %016x", what, got, exp);
            errors++;
        end
    endtask
    function automatic logic [22:0] serial_shift(logic [22:0] l);
        logic fb = l[22];
        logic [22:0] n = {l[21:0], fb};
        n[2] ^= fb; n[5] ^= fb; n[8] ^= fb; n[16] ^= fb; n[21] ^= fb;
        return n;
    endfunction
    logic [22:0] l, m, m64;
    logic [7:0] msk;
    logic [63:0] msk64;
    initial if (RUN) begin
        // seed: 00h scrambles to 6C BD 94 98 (bit-serial model)
        l = LFSR23_INIT;
        check("mask0", lfsr23_mask(l), 8'h6C);
        l = lfsr23_adv8(l);
        check("state1", l, 23'h498C2E);
        check("mask1", lfsr23_mask(l), 8'hBD);
        // random states: adv8 / mask against the serial register, adv64 / mask64 against 8 x adv8
        for (int n = 0; n < 500; n++) begin
            l = $urandom();
            m = l; msk = '0;
            for (int i = 0; i < 8; i++) begin msk[i] = m[22]; m = serial_shift(m); end
            check("adv8", lfsr23_adv8(l), m);
            check("mask", lfsr23_mask(l), msk);
            m64 = l; msk64 = '0;
            for (int j = 0; j < 8; j++) begin msk64[8*j +: 8] = lfsr23_mask(m64); m64 = lfsr23_adv8(m64); end
            check("adv64", lfsr23_adv64(l), m64);
            check("mask64", lfsr23_mask64(l), msk64);
        end
        if (errors == 0) begin $display("usb3_g2_prim: PASS"); $finish; end
        else $fatal(1, "usb3_g2_prim: %0d errors", errors);
    end
endmodule
