// SPDX-License-Identifier: BSL-1.0
// Copyright Kenta Ida 2026.
// Distributed under the Boost Software License, Version 1.0.
//    (See accompanying file LICENSE_1_0.txt or copy at
//          https://www.boost.org/LICENSE_1_0.txt)
// Two PIPE PHYs and the cable between them, for back-to-back tests of two Usb3Top
// instances (host and device): receiver detection, PowerDown handshakes, LFPS as RxElecIdle,
// data words straight through (one clock late, RxValid while the partner is transmitting data).
`timescale 1ns/1ps
module usb3_pipe_wire (
    input  logic        clk,
    // port A
    input  logic [31:0] a_tx_data, input logic [3:0] a_tx_k, input logic a_tx_elecidle, input logic a_tx_detectrx,
    input  logic [1:0]  a_power_down, input logic a_rx_termination,
    output logic [31:0] a_rx_data, output logic [3:0] a_rx_k, output logic a_rx_valid, output logic [2:0] a_rx_status,
    output logic        a_rx_elecidle, output logic a_phy_status,
    // port B
    input  logic [31:0] b_tx_data, input logic [3:0] b_tx_k, input logic b_tx_elecidle, input logic b_tx_detectrx,
    input  logic [1:0]  b_power_down, input logic b_rx_termination,
    output logic [31:0] b_rx_data, output logic [3:0] b_rx_k, output logic b_rx_valid, output logic [2:0] b_rx_status,
    output logic        b_rx_elecidle, output logic b_phy_status
);
    // what each side puts on the wire
    logic a_lfps, b_lfps, a_data_on, b_data_on;
    assign a_lfps    = (a_power_down == 2'b00) ? (a_tx_elecidle && a_tx_detectrx) : !a_tx_elecidle;
    assign b_lfps    = (b_power_down == 2'b00) ? (b_tx_elecidle && b_tx_detectrx) : !b_tx_elecidle;
    assign a_data_on = a_power_down == 2'b00 && !a_tx_elecidle && !a_tx_detectrx;
    assign b_data_on = b_power_down == 2'b00 && !b_tx_elecidle && !b_tx_detectrx;

    // PHY handshakes per side
    logic [1:0] a_pd_q = 2'b10, b_pd_q = 2'b10;
    int a_delay = 0, b_delay = 0;
    logic a_det = 0, b_det = 0;
    initial begin
        a_phy_status = 0; b_phy_status = 0; a_rx_status = 0; b_rx_status = 0;
        a_rx_elecidle = 1; b_rx_elecidle = 1; a_rx_valid = 0; b_rx_valid = 0; a_rx_data = 0; b_rx_data = 0; a_rx_k = 0; b_rx_k = 0;
    end
    always @(posedge clk) begin
        a_phy_status <= 0; b_phy_status <= 0; a_rx_status <= 0; b_rx_status <= 0;
        a_pd_q <= a_power_down; b_pd_q <= b_power_down;
        if (a_pd_q != a_power_down) a_delay <= 8;
        if (b_pd_q != b_power_down) b_delay <= 8;
        if (a_power_down != 2'b00 && a_tx_detectrx && !a_det) begin a_det <= 1; a_delay <= 20; end
        if (b_power_down != 2'b00 && b_tx_detectrx && !b_det) begin b_det <= 1; b_delay <= 20; end
        if (a_delay > 0) begin
            a_delay <= a_delay - 1;
            if (a_delay == 1) begin a_phy_status <= 1; if (a_det) begin a_rx_status <= b_rx_termination ? 3'b011 : 3'b000; a_det <= 0; end end
        end
        if (b_delay > 0) begin
            b_delay <= b_delay - 1;
            if (b_delay == 1) begin b_phy_status <= 1; if (b_det) begin b_rx_status <= a_rx_termination ? 3'b011 : 3'b000; b_det <= 0; end end
        end
        // the wire
        a_rx_elecidle <= !(b_lfps || b_data_on);
        b_rx_elecidle <= !(a_lfps || a_data_on);
        a_rx_valid <= b_data_on; a_rx_data <= b_tx_data; a_rx_k <= b_tx_k;
        b_rx_valid <= a_data_on; b_rx_data <= a_tx_data; b_rx_k <= a_tx_k;
    end
endmodule
