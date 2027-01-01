// SPDX-License-Identifier: BSL-1.0
// Copyright Kenta Ida 2026.
// Tang Console 60K: USB 3.2 Gen1 device sample (SerDes Q0 Lane3 = USB3-A port 1P with LANE=3, Lane2 = port 2P; REFCLK1 = MS5351 125 MHz).
// Ported from eda/slogic16u3_usb3 (the configuration proven on the SLogic16U3): same PHY handling,
// EP1 loopback / PRBS source, JTAG ER1 status + ER2 PIPE trace for the host scripts, plus a UART status line.
`default_nettype none
`ifdef SLOGIC32U3
// SLogic32U3 (GW5AT-LV60UG225C2/I1, TARGET=slogic32u3): no fabric clock pin is known yet, so the status /
// JTAG clock is the internal oscillator (~51.7 MHz on the GW5AT-15 with FREQ_DIV 4); no UART, no USB 2 pins.
module top (
    input  wire tck_pad_i,     // JTAG (8-pin connector)
    input  wire tms_pad_i,
    input  wire tdi_pad_i,
    output wire tdo_pad_o
`ifdef DBG_PINS
    , output wire [3:0] dbg_o  // SLogic32U3 LA port 2 CH16..CH19 (H15 J15 H12 J14): read back with JTAG SAMPLE
`endif
`ifdef CLK_HUNT
    , input wire [4:0] ch_p, input wire [4:0] ch_n   // GCLK pairs H5/H6 K5/J5 K4/K3 M5/L5 N8/M8 (TLVDS_IBUF): where is the 200 MHz oscillator?
    , input wire clk_p9h                             // P9 (single-ended)
`endif
`ifdef FMEAS
    , input wire [1:0] fm_in      // CH0 (E8) / CH24 (K13): the Pico's crystal-timed 125 kHz ID PWM (rust-dap slogic-pwm-id)
    , output wire vth_pwm         // F15: threshold PWM, duty 3/4 -> about 1.65 V (VREF ~0.8 V on the divided input)
`endif
`ifdef DRV_PINS
    , output wire [2:0] drv_o     // G11 / F11 / G15 (bank 3): G11 is driven high by the factory app (DRV_PINS=<G11><F11><G15>)
`endif
`ifdef DDR_HIGH
    , output wire [23:0] ddr_hi   // the 24 bank 8/9 balls the factory firmware holds high (DDR3 address / command?)
`endif
`ifdef SLOGIC_LA
    , input wire [31:0] la_ch     // LA CH0..31 (SSTL33_I against the bank VREFs E5 / B13 / G13 / H11, project.tcl LA=1)
    , output wire vref_pwm        // F15: threshold PWM -> (inverted on the board) RC -> the bank VREFs
`endif
`ifdef LA_DDR
    , output wire [13:0] ddr_addr, output wire [2:0] ddr_ba, output wire ddr_cs_n, output wire ddr_ras_n
    , output wire ddr_cas_n, output wire ddr_we_n, output wire ddr_ck, output wire ddr_cke, output wire ddr_odt
    , output wire ddr_reset_n, output wire [1:0] ddr_dm, inout wire [15:0] ddr_dq, inout wire [1:0] ddr_dqs
    , output wire [2:0] ddr_tie   // L9, R11 high and M9 low, as the factory firmware drives them
`endif
`ifdef P9_DIFF
    , input wire clk_p9_p, input wire clk_p9_n   // P9 / N9 (GCLKT_15 / GCLKC_15) as a differential input
`elsif P9_IN
    , input wire clk_p9        // P9 (GCLKT_15): toggles in every build, the board's oscillator?
`endif
);
    wire sys_clk;
`ifdef DRV_PINS
    assign drv_o = `DRV_PINS;
`endif
`ifdef FMEAS
    reg [7:0] vth_cnt = 8'd0;
    always @(posedge sys_clk) vth_cnt <= vth_cnt + 8'd1;
    assign vth_pwm = vth_cnt < 8'd192;
`endif
`ifdef DDR_HIGH
    assign ddr_hi = {24{1'b1}};
`endif
`ifdef P9_DIFF
    wire clk_p9;
    TLVDS_IBUF u_p9 (.I(clk_p9_p), .IB(clk_p9_n), .O(clk_p9));
`endif
`ifdef OSC_P9
    reg [1:0] p9_div = 2'd0;
    always @(posedge clk_p9) p9_div <= p9_div + 2'd1;
    assign sys_clk = p9_div[1];
`else
    OSCA #(.FREQ_DIV(4)) u_osc (.OSCOUT(sys_clk), .OSCEN(1'b1));
`endif
    wire uart_tx;
    wire uart_rx = 1'b1;
    wire usb_dp = 1'b0, usb_dm = 1'b0;
    wire osc = sys_clk;
`else
module top (
    input  wire sys_clk,       // 50 MHz
    input  wire tck_pad_i,     // JTAG (BL616 debugger): GW_JTAG ER1/ER2 status and trace
    input  wire tms_pad_i,
    input  wire tdi_pad_i,
    output wire tdo_pad_o,
    output wire uart_tx,
    input  wire uart_rx,
    input  wire usb_dp,        // USB-A port 1 D+ / D- (M15 / M16): not driven, no internal pull (the board has 15k pull-downs);
    input  wire usb_dm         // an unused pin would get Gowin's default weak pull-up and fight the pull-downs
);
    wire osc = sys_clk;   // status / JTAG clock (50 MHz; the SLogic used its ~51.7 MHz oscillator)
`endif

    // ---------------------------------------------------------------- reset
    reg [7:0] rst_cnt = 0;
    wire rst = rst_cnt != 8'hFF;
    always @(posedge sys_clk) if (rst) rst_cnt <= rst_cnt + 1;
`ifdef DBG_PINS
    // {pclk / 2^25, phy_resetn, !rst, sys_clk / 2^24}: is the fabric running at all?
    reg [24:0] dbg_osc_cnt = 25'd0, dbg_pclk_cnt = 25'd0;
    always @(posedge sys_clk) dbg_osc_cnt <= dbg_osc_cnt + 25'd1;
    always @(posedge pclk) dbg_pclk_cnt <= dbg_pclk_cnt + 25'd1;
    wire [3:0] jtag_seen;
    assign dbg_o = jtag_seen;   // {ER1 shift, en1 && sdc, en1, TCK edge} seen (osc / pclk / reset were alive, 2026-12-24)
`endif

    // MS5351: programmed by the BL616 (its console: Ctrl+X Ctrl+C, `pll_clk`), not from the FPGA.
    // Defaults: CLK0/CLK1 125 MHz (CLK1 inverted) = SerDes REFCLK1, CLK2 27 MHz.

    // ---------------------------------------------------------------- 125 MHz for the PHY wrapper's ref_clk (PLLA: 50 MHz x 20 / 8)
    wire ref_clk /* synthesis syn_keep=1 */, ref_lock;
    wire gw_gnd = 1'b0;
    PLLA u_pll (
        .LOCK(ref_lock), .CLKOUT0(ref_clk), .CLKOUT1(), .CLKOUT2(), .CLKOUT3(), .CLKOUT4(), .CLKOUT5(), .CLKOUT6(),
        .CLKFBOUT(), .MDRDO(), .CLKIN(sys_clk), .CLKFB(gw_gnd), .RESET(gw_gnd), .PLLPWD(gw_gnd), .RESET_I(gw_gnd), .RESET_O(gw_gnd),
        .PSSEL(3'b0), .PSDIR(gw_gnd), .PSPULSE(gw_gnd), .SSCPOL(gw_gnd), .SSCON(gw_gnd), .SSCMDSEL(7'b0), .SSCMDSEL_FRAC(3'b0),
        .MDCLK(gw_gnd), .MDOPC(2'b0), .MDAINC(gw_gnd), .MDWDI(8'b0));
    defparam u_pll.FCLKIN = "50";
    defparam u_pll.IDIV_SEL = 1;
    defparam u_pll.FBDIV_SEL = 1;
    defparam u_pll.CLKFB_SEL = "INTERNAL";
    defparam u_pll.ODIV0_SEL = 8;
    defparam u_pll.ODIV0_FRAC_SEL = 0;
    defparam u_pll.ODIV1_SEL = 8;
    defparam u_pll.ODIV2_SEL = 8;
    defparam u_pll.ODIV3_SEL = 8;
    defparam u_pll.ODIV4_SEL = 8;
    defparam u_pll.ODIV5_SEL = 8;
    defparam u_pll.ODIV6_SEL = 8;
    defparam u_pll.MDIV_SEL = 20;
    defparam u_pll.MDIV_FRAC_SEL = 0;
    defparam u_pll.CLKOUT0_EN = "TRUE";
    defparam u_pll.CLKOUT1_EN = "FALSE";
    defparam u_pll.CLKOUT2_EN = "FALSE";
    defparam u_pll.CLKOUT3_EN = "FALSE";
    defparam u_pll.CLKOUT4_EN = "FALSE";
    defparam u_pll.CLKOUT5_EN = "FALSE";
    defparam u_pll.CLKOUT6_EN = "FALSE";
    defparam u_pll.CLKOUT0_DT_DIR = 1'b1;
    defparam u_pll.CLKOUT1_DT_DIR = 1'b1;
    defparam u_pll.CLKOUT2_DT_DIR = 1'b1;
    defparam u_pll.CLKOUT3_DT_DIR = 1'b1;
    defparam u_pll.CLKOUT0_DT_STEP = 0;
    defparam u_pll.CLKOUT1_DT_STEP = 0;
    defparam u_pll.CLKOUT2_DT_STEP = 0;
    defparam u_pll.CLKOUT3_DT_STEP = 0;
    defparam u_pll.CLK0_IN_SEL = 1'b0;
    defparam u_pll.CLK0_OUT_SEL = 1'b0;
    defparam u_pll.CLK1_IN_SEL = 1'b0;
    defparam u_pll.CLK1_OUT_SEL = 1'b0;
    defparam u_pll.CLK2_IN_SEL = 1'b0;
    defparam u_pll.CLK2_OUT_SEL = 1'b0;
    defparam u_pll.CLK3_IN_SEL = 1'b0;
    defparam u_pll.CLK3_OUT_SEL = 1'b0;
    defparam u_pll.CLK4_IN_SEL = 2'b00;
    defparam u_pll.CLK4_OUT_SEL = 1'b0;
    defparam u_pll.CLK5_IN_SEL = 1'b0;
    defparam u_pll.CLK5_OUT_SEL = 1'b0;
    defparam u_pll.CLK6_IN_SEL = 1'b0;
    defparam u_pll.CLK6_OUT_SEL = 1'b0;
    defparam u_pll.DYN_DPA_EN = "FALSE";
    defparam u_pll.CLKOUT0_PE_COARSE = 0;
    defparam u_pll.CLKOUT0_PE_FINE = 0;
    defparam u_pll.CLKOUT1_PE_COARSE = 0;
    defparam u_pll.CLKOUT1_PE_FINE = 0;
    defparam u_pll.CLKOUT2_PE_COARSE = 0;
    defparam u_pll.CLKOUT2_PE_FINE = 0;
    defparam u_pll.CLKOUT3_PE_COARSE = 0;
    defparam u_pll.CLKOUT3_PE_FINE = 0;
    defparam u_pll.CLKOUT4_PE_COARSE = 0;
    defparam u_pll.CLKOUT4_PE_FINE = 0;
    defparam u_pll.CLKOUT5_PE_COARSE = 0;
    defparam u_pll.CLKOUT5_PE_FINE = 0;
    defparam u_pll.CLKOUT6_PE_COARSE = 0;
    defparam u_pll.CLKOUT6_PE_FINE = 0;
    defparam u_pll.DYN_PE0_SEL = "FALSE";
    defparam u_pll.DYN_PE1_SEL = "FALSE";
    defparam u_pll.DYN_PE2_SEL = "FALSE";
    defparam u_pll.DYN_PE3_SEL = "FALSE";
    defparam u_pll.DYN_PE4_SEL = "FALSE";
    defparam u_pll.DYN_PE5_SEL = "FALSE";
    defparam u_pll.DYN_PE6_SEL = "FALSE";
    defparam u_pll.DE0_EN = "FALSE";
    defparam u_pll.DE1_EN = "FALSE";
    defparam u_pll.DE2_EN = "FALSE";
    defparam u_pll.DE3_EN = "FALSE";
    defparam u_pll.DE4_EN = "FALSE";
    defparam u_pll.DE5_EN = "FALSE";
    defparam u_pll.DE6_EN = "FALSE";
    defparam u_pll.RESET_I_EN = "FALSE";
    defparam u_pll.RESET_O_EN = "FALSE";
    defparam u_pll.ICP_SEL = 6'bXXXXXX;
    defparam u_pll.LPF_RES = 3'bXXX;
    defparam u_pll.LPF_CAP = 2'b00;
    defparam u_pll.SSC_EN = "FALSE";


    reg [20:0] seq = 21'd0;
    always @(posedge osc) if (!seq[20]) seq <= seq + 21'd1;
    reg [2:0] start_s = 3'd0;
    reg [16:0] phy_rst_cnt = 17'd0;
    wire phy_resetn = phy_rst_cnt[16];
    always @(posedge ref_clk) begin
        start_s <= {start_s[1:0], seq[20] & ref_lock};
        if (!start_s[2]) phy_rst_cnt <= 17'd0;
        else if (!phy_resetn) phy_rst_cnt <= phy_rst_cnt + 17'd1;
    end

    // ---------------------------------------------------------------- PHY
    wire pclk /* synthesis syn_keep=1 */;
    wire [31:0] rx_data, tx_data; wire [3:0] rx_k, tx_k; wire rx_valid, rx_elecidle, phy_status, power_present;
    wire [2:0] rx_status; wire [1:0] power_down; wire tx_elecidle, tx_detectrx, rx_polarity, rx_termination;
    wire [31:0] u3_tx_data; wire [3:0] u3_tx_k; wire [1:0] u3_power_down; wire u3_tx_elecidle, u3_tx_detectrx, u3_rx_polarity, u3_rx_termination;
`ifdef FORCE_LFPS
    // diagnostic (FORCE_LFPS=1, with LANE=2ln): lane 2 idles in FD_PD with termination while lane 3 sends LFPS
    // (P2, TxElecIdle 0) into the cable between the two ports: do lane 2's receive indications react?
`ifndef FD_PD
`define FD_PD 2
`endif
    assign tx_data = 32'd0; assign tx_k = 4'd0; assign tx_elecidle = 1'b1; assign tx_detectrx = 1'b0;
    assign power_down = `FD_PD; assign rx_polarity = 1'b0; assign rx_termination = 1'b1;
    wire [1:0] ln3_power_down = 2'd2;
`ifdef LFPS_BURST
    // Polling.LFPS-like bursts: 1.0 us on, 9 us off (tBurst 0.6-1.4 us, tRepeat 6-14 us)
    reg [10:0] lb_t = 11'd0; always @(posedge pclk3) lb_t <= (lb_t == 11'd1249) ? 11'd0 : lb_t + 11'd1;
    wire ln3_tx_elecidle = !(lb_t < 11'd125);
`else
    wire ln3_tx_elecidle = 1'b0;
`endif
`elsif FORCE_DET
    // diagnostic (FORCE_DET=1): P2, then receiver detection requests every ~40 ms; counts the PHY's answers
    reg [1:0] fd_st = 2'd0; reg [21:0] fd_t = 22'd0; reg fd_detrx = 1'b0;
    reg [15:0] fd_att = 16'd0, fd_resp = 16'd0, fd_det = 16'd0;
    always @(posedge pclk) begin
        fd_t <= fd_t + 22'd1;
        case (fd_st)
            2'd0: if (&fd_t[19:0]) begin fd_st <= 2'd1; fd_t <= 22'd0; end                 // settle in P2
            2'd1: if (&fd_t[18:0]) begin fd_st <= 2'd2; fd_t <= 22'd0; fd_detrx <= 1'b1; fd_att <= fd_att + 16'd1; end
            2'd2: begin if (phy_status) begin fd_resp <= fd_resp + 16'd1; if (rx_status == 3'd3) fd_det <= fd_det + 16'd1; fd_st <= 2'd3; fd_t <= 22'd0; fd_detrx <= 1'b0; end
                        else if (&fd_t) begin fd_st <= 2'd3; fd_t <= 22'd0; fd_detrx <= 1'b0; end end  // 33 ms timeout
            2'd3: if (&fd_t[21:0]) begin fd_st <= 2'd1; fd_t <= 22'd0; end
        endcase
    end
    assign tx_data = 32'd0; assign tx_k = 4'd0; assign tx_elecidle = 1'b1; assign tx_detectrx = fd_detrx;
`ifndef FD_PD
`define FD_PD 2
`endif
    assign power_down = `FD_PD; assign rx_polarity = 1'b0; assign rx_termination = 1'b1;   // FD_PD: power state under test (P1 / P2)
`elsif FORCE_TX
    // diagnostic (FORCE_TX=1): ignore the LTSSM, hold the PHY in P0 and transmit COM + data words forever;
    // with the lane in near-end loopback (LB_NES CSR) the receive counters must show the stream
    reg [1:0] ft_cnt = 2'd0; reg [31:0] ft_data = 32'h4A4A4ABC; reg [3:0] ft_k = 4'b0001; reg [7:0] ft_lfsr = 8'h5A;
    always @(posedge pclk) begin
        ft_cnt <= ft_cnt + 2'd1; ft_lfsr <= {ft_lfsr[6:0], ft_lfsr[7] ^ ft_lfsr[5] ^ ft_lfsr[4] ^ ft_lfsr[3]};
        if (ft_cnt == 2'd3) begin ft_data <= 32'h4A4A4ABC; ft_k <= 4'b0001; end
        else begin ft_data <= {ft_lfsr, ~ft_lfsr, ft_lfsr ^ 8'h0F, ft_lfsr ^ 8'hF0}; ft_k <= 4'b0000; end
    end
    assign tx_data = ft_data; assign tx_k = ft_k; assign tx_elecidle = 1'b0; assign tx_detectrx = 1'b0;
    assign power_down = 2'd0; assign rx_polarity = 1'b0; assign rx_termination = 1'b1;
`else
    assign tx_data = u3_tx_data; assign tx_k = u3_tx_k; assign tx_elecidle = u3_tx_elecidle; assign tx_detectrx = u3_tx_detectrx;
    assign power_down = u3_power_down; assign rx_polarity = u3_rx_polarity; assign rx_termination = u3_rx_termination;
`endif
    wire dbg_cmu_ok, dbg_rx_lock, dbg_rstn, dbg_rxdet; wire [2:0] dbg_ei;
    wire rx_elecidle_eff;
`ifdef EI_RAW
    // EI_RAW=1: the LTSSM sees the quad's raw receiver electrical-idle output instead of the PHY's RxElecIdle
    reg [1:0] ei_raw_s = 2'b11; always @(posedge pclk) ei_raw_s <= {ei_raw_s[0], dbg_ei[0]};
    assign rx_elecidle_eff = `EI_RAW_INV ? !ei_raw_s[1] : ei_raw_s[1];   // EI_RAW=2: inverted (raw output is a signal-present flag)
`else
    assign rx_elecidle_eff = rx_elecidle;
`endif wire [5:0] dbg_astat; wire [12:0] dbg_lane_stat;
    // UPAR diagnostics (TAG=upar build): life clock / DRP clock frequency and PHY<->quad register traffic
    wire dbg_life_clk, dbg_drp_clk; wire [8:0] dbg_upar;
    reg [3:0] ldiv = 4'd0 /* synthesis syn_preserve=1 */; always @(posedge dbg_life_clk) ldiv <= ldiv + 4'd1;
    reg [3:0] ddiv = 4'd0 /* synthesis syn_preserve=1 */;
`ifdef RX_MON
    always @(posedge pclk) ddiv <= ddiv + 4'd1;     // RX_MON: pclk in the drp_clk counter, both counters gated (below)
`elsif P9_MON
    always @(posedge clk_p9) ddiv <= ddiv + 4'd1;   // SLogic32U3: P9's frequency in the drp_clk counter
`else
    always @(posedge dbg_drp_clk) ddiv <= ddiv + 4'd1;
`endif
    reg [2:0] lds = 3'd0, dds = 3'd0; reg [17:0] lgate = 18'd0; reg [15:0] ln = 16'd0 /* synthesis syn_preserve=1 */, lf = 16'd0, dn = 16'd0 /* synthesis syn_preserve=1 */, df = 16'd0;
`ifdef RX_MON
    reg rxm_p = 1'b0;
    reg [2:0] rxm_s = 3'd0;   // rxm_p: below, after ltssm_state
    always @(posedge osc) rxm_s <= {rxm_s[1:0], rxm_p};
`endif
    always @(posedge osc) begin
        lds <= {lds[1:0], ldiv[3]}; dds <= {dds[1:0], ddiv[3]}; lgate <= lgate + 18'd1;
`ifdef RX_MON
        // one-shot: both counts run only while the lane follows the partner (Polling.Active / Configuration with
        // valid data) and stop when the receive clock count reaches 65535: df / lf = pclk / (partner's bit rate / 40)
        lf <= ln; df <= dn;
        if (!(&ln) && rxm_s[2]) begin if (lds[1] && !lds[2]) ln <= ln + 16'd1; if (dds[1] && !dds[2]) dn <= dn + 16'd1; end
`else
        if (&lgate) begin lf <= ln; ln <= 16'd0; df <= dn; dn <= 16'd0; end
        else begin if (lds[1] && !lds[2]) ln <= ln + 16'd1; if (dds[1] && !dds[2]) dn <= dn + 16'd1; end
`endif
    end
    reg [7:0] c_wren = 8'd0, c_rden = 8'd0, c_ready = 8'd0, c_rdvld = 8'd0;
    always @(posedge dbg_drp_clk) begin
        if (dbg_upar[0]) c_wren <= c_wren + 8'd1; if (dbg_upar[1]) c_rden <= c_rden + 8'd1;
        if (dbg_upar[2]) c_ready <= c_ready + 8'd1; if (dbg_upar[3]) c_rdvld <= c_rdvld + 8'd1;
    end
    reg [7:0] c_swren = 8'd0;
    always @(posedge dbg_life_clk) if (dbg_upar[6]) c_swren <= c_swren + 8'd1;
`ifdef TWO_LANES
    // cable self-test (LANE=2ln + FORCE_TX=1): lane 3 (port 2P) transmits the same stream; the two ports are
    // joined by the cable under test, so each lane must receive the other's COM symbols if the SS pairs are wired
    wire pclk3; wire [31:0] rx3_data; wire [3:0] rx3_k; wire rx3_valid, rx3_eidle, phy3_status; wire [2:0] rx3_status; wire dbg3_rx_lock; wire [12:0] dbg3_lane_stat;
    reg [15:0] cnt3_com = 16'd0, cnt3_dec = 16'd0, cnt3_physt = 16'd0; reg [3:0] p3div = 4'd0 /* synthesis syn_preserve=1 */;
    wire [3:0] com3_k = {rx3_k[3] && rx3_data[31:24] == 8'hBC, rx3_k[2] && rx3_data[23:16] == 8'hBC, rx3_k[1] && rx3_data[15:8] == 8'hBC, rx3_k[0] && rx3_data[7:0] == 8'hBC};
    always @(posedge pclk3) begin
        p3div <= p3div + 4'd1;
        if (rx3_valid && |com3_k) cnt3_com <= cnt3_com + 16'd1;
        if (rx3_status == 3'd4) cnt3_dec <= cnt3_dec + 16'd1;
        if (phy3_status) cnt3_physt <= cnt3_physt + 16'd1;
    end
`endif
`ifdef TWO_LANES
`ifdef HOST_MODE
`define HOST_LN3
    // HOST=1 LANE=2ln: lane 3 (port 1P) is the host port with its own core (see the host section); lane 2 (port 2P) keeps the device
    wire [1:0] ln3_power_down; wire ln3_tx_elecidle, tx3_detectrx, rx3_term, rx3_pol; wire [31:0] tx3_data; wire [3:0] tx3_k;
`else
`ifndef FORCE_LFPS
    wire [1:0] ln3_power_down = power_down; wire ln3_tx_elecidle = tx_elecidle;
`endif
    wire [31:0] tx3_data = tx_data; wire [3:0] tx3_k = tx_k; wire tx3_detectrx = tx_detectrx, rx3_term = rx_termination, rx3_pol = 1'b0;
`endif
`endif
`ifdef GEN2_PHY
    // GEN2=1: the Gowin USB 3.1 PHY IP (ip_g2: Q0 Lane 3, QPLL0, REFCLK1 125 MHz, 64-bit PIPE) at Rate = 1 (10 Gb/s)
    // with the Gen2 link bring-up core Usb3G2Top (rtl/usb3): LFPS negotiation (SCD1/SCD2/LBPM), 128b/132b training
    // and Idle after the SDS; no link layer yet. The Gen1 core is not built. (Rate = 0 with the Gen1 core was tried
    // first: pclk 125 MHz but the receiver never locked, garbage data, RxDataValid toggling.)
    wire [63:0] g2_rx_data, g2_tx_data; wire [3:0] g2_rx_synchead, g2_tx_synchead; wire g2_rx_startblock, g2_tx_startblock, g2_tx_datavalid;
    wire [4:0] g2_txfifo_wrnum; wire [4:0] g2_ltssm_state; wire g2_in_u0, g2_rate; wire [7:0] g2_lfps_dbg;
    wire [1:0] g2_power_down; wire g2_tx_elecidle, g2_tx_detectrx, g2_rx_termination, g2_rx_polarity;
    wire g2_rx_valid, g2_rx_ts_valid, g2_rx_sync, g2_rx_skp, g2_rx_sds, g2_rx_bad, g2_ts_word; wire [3:0] g2_ts_err; wire [1:0] g2_rx_ts_type; wire [7:0] g2_rx_ts_cfg;
    wire [24:0] g2_lfps_mon;   // {rx_end, rx_burst, rx_bit_valid, rx_bit, rx_scd1, rx_scd2, rx_lbpm_valid, period_t[8:0], low_t[8:0]}
    // LFPS receive diagnostics in the status word (GEN2: the Gen1 packet counters are unused):
    // cnt_hp = Polling-class bursts, cnt_dpp_err = {bits '1', bits '0'} decoded, cnt_reset = {SCD1, SCD2} detections,
    // cnt_com / cnt_dec = last burst period / length in 100 ns ticks
    reg [7:0] g2_bit0 = 8'd0, g2_bit1 = 8'd0, g2_scd1 = 8'd0, g2_scd2 = 8'd0; reg [15:0] g2_bursts = 16'd0;
    always @(posedge pclk) begin
        if (g2_lfps_mon[23]) g2_bursts <= g2_bursts + 16'd1;
        if (g2_lfps_mon[22] && !g2_lfps_mon[21]) g2_bit0 <= g2_bit0 + 8'd1;
        if (g2_lfps_mon[22] && g2_lfps_mon[21]) g2_bit1 <= g2_bit1 + 8'd1;
        if (g2_lfps_mon[20]) g2_scd1 <= g2_scd1 + 8'd1;
        if (g2_lfps_mon[19]) g2_scd2 <= g2_scd2 + 8'd1;
    end
    assign rx_data = g2_rx_data[31:0];
    wire [3:0] g2_diag = g2_lfps_dbg[7:4];   // status word [109:106]: SCD received, SCD2 received, LBPM matched, PHY Ready LBPM seen (current state)
    // the PHY's training hint: asserted while the LTSSM trains the link (Polling / Recovery / Hot Reset, not in U0 and not
    // while signalling with LFPS); the meaning of the port is not documented, this is the natural reading
    wire g2_training_c = g2_ltssm_state >= 5'd7 && g2_ltssm_state != 5'd11 && g2_ltssm_state <= 5'd18;
`ifdef G2_TRAIN_LTSSM
    wire g2_training = g2_training_c;   // (the PHY stops descrambling data blocks when this drops: the host's Idle came out as scrambled garbage in U0)
`elsif G2_FABRIC_SCR
    // never "training": the PHY still scrambles / descrambles everything (r49), the port only arms its training-mode logic. With the
    // port held high the PHY's training-mode logic inverted the received lane about 16 us into every U0 (r42/r44:
    // the same in near-end loopback, so it is the PHY, not the host), which looks like an auto polarity flip
    // after a run of data blocks where it expects TS1/TS2
    wire g2_training = 1'b0;
`else
    wire g2_training = 1'b1;            // held high: the PHY then scrambles / descrambles everything (TS1/TS2 and U0 data alike), confirmed 2026-12-17
`endif
    // r49 (port low): the PHY descrambles the TS blocks *and* the data blocks (the host's Idle arrives as plain 5A at
    // the PIPE), so LTSSM_is_Training does not gate the scrambler at all and the fabric must not touch any symbol
    localparam G2_PHY_SCRAMBLE = 1;
    // SerDes register channel (JTAG ER2 commands, see the trace section): arbiter port 0 of the GEN2 wrapper
    wire        xdrp_clk, xdrp_ready, xdrp_rdvld; wire [31:0] xdrp_rdata;
    reg         xdrp_wren = 1'b0, xdrp_rden = 1'b0;
    reg  [23:0] xdrp_addr = 24'd0; reg [31:0] xdrp_wdata = 32'd0;
    SerDes_Top u_serdes (
        .xdrp_clk(xdrp_clk), .xdrp_wren(xdrp_wren), .xdrp_rden(xdrp_rden), .xdrp_addr(xdrp_addr), .xdrp_wdata(xdrp_wdata),
        .xdrp_ready(xdrp_ready), .xdrp_rdvld(xdrp_rdvld), .xdrp_rdata(xdrp_rdata),
        .dbg_ei(dbg_ei), .dbg_rxdet(dbg_rxdet), .dbg_life_clk(dbg_life_clk), .dbg_drp_clk(dbg_drp_clk), .dbg_upar(dbg_upar), .dbg_cmu_ok(dbg_cmu_ok), .dbg_rx_lock(dbg_rx_lock), .dbg_rstn(dbg_rstn), .dbg_astat(dbg_astat), .dbg_lane_stat(dbg_lane_stat),
        .USB3_1_PHY_Top_pclk(pclk),
        .USB3_1_PHY_Top_PipeRxData(g2_rx_data),
        .USB3_1_PHY_Top_PipeRxSyncHead(g2_rx_synchead),
        .USB3_1_PHY_Top_PipeRxStartBlock(g2_rx_startblock),
        .USB3_1_PHY_Top_PipeRxDataValid(rx_valid),
        .USB3_1_PHY_Top_RxElecIdle(rx_elecidle),
        .USB3_1_PHY_Top_RxStatus(rx_status),
        .USB3_1_PHY_Top_PhyStatus(phy_status),
        .USB3_1_PHY_Top_PowerPresent(power_present),
        .USB3_1_PHY_Top_PipeRxDataK(rx_k),
        .USB3_1_PHY_Top_TxFifoWrNum(g2_txfifo_wrnum),
        .USB3_1_PHY_Top_ref_clk(ref_clk),
        .USB3_1_PHY_Top_phy_resetn(phy_resetn),
        .USB3_1_PHY_Top_PipeTxDataValid(g2_tx_datavalid),
        .USB3_1_PHY_Top_PipeTxData(g2_tx_data),
        .USB3_1_PHY_Top_PipeTxSyncHead(g2_tx_synchead),
        .USB3_1_PHY_Top_PipeTxStartBlock(g2_tx_startblock),
        .USB3_1_PHY_Top_TxDetectRx_loopback(tx_detectrx),
        .USB3_1_PHY_Top_TxElecIdle(tx_elecidle),
        .USB3_1_PHY_Top_RxPolarity(rx_polarity),
        .USB3_1_PHY_Top_RxTermination(rx_termination),
        .USB3_1_PHY_Top_PowerDown(power_down),
        .USB3_1_PHY_Top_ElasticityBufferMode(1'b0),
        .USB3_1_PHY_Top_PipeTxDataK(4'd0),
        .USB3_1_PHY_Top_Rate(g2_rate),
        .USB3_1_PHY_Top_LTSSM_is_Training(g2_training));
`else
`ifdef DUAL_PHY
    // DUAL=1: our dual-rate PHY (usb3_dualphy.v) with Usb3DualTop: the Gen2 core negotiates (SCD1/SCD2/LBPM at 5 Gb/s,
    // then 10 Gb/s), a Gen1 partner gets the Gen1 core; G2_i / G2_o carry the Gen2 data and the rate (see usb3_dualphy.v)
    wire [63:0] g2_rx_data, g2_tx_data; wire [3:0] g2_rx_synchead, g2_tx_synchead; wire g2_rx_startblock, g2_tx_startblock, g2_tx_datavalid;
    wire g2_rate, g2_rate_now, g2_locked, g2_underrun, g2_gen1; wire [7:0] g2_slips; wire [3:0] g2_overruns; wire [4:0] g2_state;
    wire [7:0] g2_lfps_dbg; wire [24:0] g2_lfps_mon;
    wire [9:0] g2_diag_ctl;   // run-time diagnostics (ER2 command, see the trace section): [0] LFPS bypass, [1] receiver assumed,
                              // [2] block header bit order reversed (XOR G2_HDR_REV), [3] the other 80-bit word layout (XOR G2_MAP),
                              // [4] raw 10 Gb/s receive words in the trace (usb3_dualphy.v u_eb2; the trace triggers on the rate change),
                              // [5] the PHY held at 10 Gb/s whatever the LTSSM asks, [6] the quad's lane resets held (fabric, PCS TX / RX),
                              // [7] Gen2 link: a CREDIT_HP_TIMER timeout does not start Recovery, [8] Type 1 headers sent without credits,
                              // [9] Gen1 only: plain Polling.LFPS without SCD1 (a 10 Gb/s host falls back to 5 Gb/s; set it, then replug)
`ifdef G2_HDR_REV
    wire g2_hdr_rev = !g2_diag_ctl[2];
`else
    wire g2_hdr_rev = g2_diag_ctl[2];
`endif
    wire [75:0] g2_i = {g2_diag_ctl[6], g2_diag_ctl[5], g2_diag_ctl[4], g2_diag_ctl[3], g2_hdr_rev, g2_rate, g2_tx_datavalid, g2_tx_startblock, g2_tx_synchead, g2_tx_data};
    wire [101:0] g2_o; wire [15:0] g2_rx_hi;   // (raw words: bits [79:64])
    assign g2_rx_hi = g2_o[100:85];
    wire g2_pma_lock = g2_o[101];   // the quad's pma_rx_lock (asynchronous)
    assign {g2_underrun, g2_overruns, g2_slips, g2_locked, g2_rate_now} = g2_o[84:70];
    assign {g2_rx_startblock, g2_rx_synchead, g2_rx_data} = g2_o[68:0];
    wire [3:0] g2_diag = {g2_rate_now, g2_gen1, g2_locked, g2_lfps_dbg[7]};   // status word [109:106] (usb3_status.py --dual; [7]: SCD received in the current state)
    // G1_UCLK: the Gen1 core on uclk (Usb3DualG1), its PIPE through the PHY's G1_i / G1_o (usb3_dualphy.v)
    wire g1_clk; wire [40:0] g1_i; wire [41:0] g1_o;
`else
    wire [3:0] g2_diag = 4'd0;
`endif
`ifdef QUAD_XDRP
    // OWNPHY (NOARB): the JTAG register channel goes to the quad through quad_drp_mux (XDRP_i {req, wr, addr, wdata}
    // / XDRP_o {init_done, done, rdata}, toggle request / toggle done in the quad's life clock = dbg_drp_clk here)
    reg         xdrp_wren = 1'b0, xdrp_rden = 1'b0;
    reg  [23:0] xdrp_addr = 24'd0; reg [31:0] xdrp_wdata = 32'd0;
    wire        xdrp_clk = dbg_drp_clk; wire [33:0] xdrp_o;
    reg         xq_req = 1'b0, xq_busy = 1'b0, xdrp_ready = 1'b0, xdrp_rdvld = 1'b0; reg [31:0] xdrp_rdata = 32'd0;
    always @(posedge xdrp_clk) begin
        xdrp_ready <= 1'b0; xdrp_rdvld <= 1'b0;
        if (!xq_busy && (xdrp_wren || xdrp_rden)) begin xq_req <= ~xq_req; xq_busy <= 1'b1; end
        else if (xq_busy && xdrp_o[32] == xq_req) begin
            xq_busy <= 1'b0; xdrp_rdata <= xdrp_o[31:0]; xdrp_ready <= xdrp_wren; xdrp_rdvld <= xdrp_rden;
        end
    end
    wire [57:0] xdrp_i = {xq_req, xdrp_wren, xdrp_addr, xdrp_wdata};
`else
    // Gen1 wrapper (ip_ln3): no register channel; the JTAG commands complete at once with zero data
    wire        xdrp_clk = osc, xdrp_ready = 1'b1, xdrp_rdvld = 1'b1; wire [31:0] xdrp_rdata = 32'd0;
    reg         xdrp_wren = 1'b0, xdrp_rden = 1'b0;
    reg  [23:0] xdrp_addr = 24'd0; reg [31:0] xdrp_wdata = 32'd0;
`endif
    SerDes_Top u_serdes (
`ifdef GPIO_REF
        .gpio_ref(clk_p9),
`endif
`ifdef QUAD_XDRP
        .XDRP_i(xdrp_i), .XDRP_o(xdrp_o),
`endif
`ifdef DUAL_PHY
        .G2_i(g2_i), .G2_o(g2_o), .G1_clk(g1_clk), .G1_sel(g2_gen1), .G1_i(g1_i), .G1_o(g1_o),
`endif
`ifdef FREF_SEL
        // FREF_SEL: fabric reference clock (PLLA 125 MHz from sys_clk) into the quad's REFCLK1 fabric inputs
        .fref_p(ref_clk), .fref_n(~ref_clk), .fref_sel(`FREF_SEL),
`endif
`ifdef TWO_LANES
        .USB3_0_PHY_Top_LN3_pclk(pclk3), .USB3_0_PHY_Top_LN3_PipeRxData(rx3_data), .USB3_0_PHY_Top_LN3_PipeRxDataK(rx3_k),
        .USB3_0_PHY_Top_LN3_PipeRxDataValid(rx3_valid), .USB3_0_PHY_Top_LN3_RxElecIdle(rx3_eidle), .USB3_0_PHY_Top_LN3_RxStatus(rx3_status),
        .USB3_0_PHY_Top_LN3_PhyStatus(phy3_status), .USB3_0_PHY_Top_LN3_PowerPresent(), .USB3_0_PHY_Top_LN3_ref_clk(ref_clk),
        .USB3_0_PHY_Top_LN3_phy_resetn(phy_resetn), .USB3_0_PHY_Top_LN3_PipeTxData(tx3_data), .USB3_0_PHY_Top_LN3_PipeTxDataK(tx3_k),
        .USB3_0_PHY_Top_LN3_TxDetectRx_loopback(tx3_detectrx), .USB3_0_PHY_Top_LN3_TxElecIdle(ln3_tx_elecidle), .USB3_0_PHY_Top_LN3_RxPolarity(rx3_pol),
        .USB3_0_PHY_Top_LN3_RxEqTraining(1'b0), .USB3_0_PHY_Top_LN3_RxTermination(rx3_term), .USB3_0_PHY_Top_LN3_TxOnesZeros(1'b0),
        .USB3_0_PHY_Top_LN3_PowerDown(ln3_power_down), .USB3_0_PHY_Top_LN3_ElasticityBufferMode(1'b0),
        .dbg3_rx_lock(dbg3_rx_lock), .dbg3_lane_stat(dbg3_lane_stat),
`endif
        .dbg_ei(dbg_ei), .dbg_rxdet(dbg_rxdet), .dbg_life_clk(dbg_life_clk), .dbg_drp_clk(dbg_drp_clk), .dbg_upar(dbg_upar), .dbg_cmu_ok(dbg_cmu_ok), .dbg_rx_lock(dbg_rx_lock), .dbg_rstn(dbg_rstn), .dbg_astat(dbg_astat), .dbg_lane_stat(dbg_lane_stat),
        .USB3_0_PHY_Top_pclk(pclk),
        .USB3_0_PHY_Top_PipeRxData(rx_data),
        .USB3_0_PHY_Top_PipeRxDataK(rx_k),
        .USB3_0_PHY_Top_PipeRxDataValid(rx_valid),
        .USB3_0_PHY_Top_RxElecIdle(rx_elecidle),
        .USB3_0_PHY_Top_RxStatus(rx_status),
        .USB3_0_PHY_Top_PhyStatus(phy_status),
        .USB3_0_PHY_Top_PowerPresent(power_present),
        .USB3_0_PHY_Top_ref_clk(ref_clk),
        .USB3_0_PHY_Top_phy_resetn(phy_resetn),
        .USB3_0_PHY_Top_PipeTxData(tx_data),
        .USB3_0_PHY_Top_PipeTxDataK(tx_k),
        .USB3_0_PHY_Top_TxDetectRx_loopback(tx_detectrx),
        .USB3_0_PHY_Top_TxElecIdle(tx_elecidle),
        .USB3_0_PHY_Top_RxPolarity(rx_polarity),
        .USB3_0_PHY_Top_RxEqTraining(1'b0),
        .USB3_0_PHY_Top_RxTermination(rx_termination),
        .USB3_0_PHY_Top_TxOnesZeros(1'b0),
        .USB3_0_PHY_Top_PowerDown(power_down),
        .USB3_0_PHY_Top_ElasticityBufferMode(1'b0));
`endif

    // pclk-domain reset: held for 4096 pclk after phy_resetn (synchronised)
    reg [2:0] prn_s = 3'd0;
    reg [12:0] prst_cnt = 13'd0;
    always @(posedge pclk) begin
        prn_s <= {prn_s[1:0], phy_resetn};
        if (!prn_s[2]) prst_cnt <= 13'd0;
        else if (!prst_cnt[12]) prst_cnt <= prst_cnt + 13'd1;
    end
    wire prst = !prst_cnt[12];
`ifdef DUAL_PHY
    // protocol layer (Usb3Device, EP1 loopback, the logic analyzer) on uclk, the link on pclk (125 / 156.25 MHz,
    // following the rate), crossed by Usb3ProtoCdc. uclk = 125 MHz from the quad's reference clock output (CMU0
    // ck_ref, 200 MHz from REFCLK1; project.tcl routes it to dbg_life_clk): exact (the LA's sample clock comes
    // from it) and independent of the rate. Reset: prst synchronised into uclk
    wire uclk, uclk_lock;
    PLLA u_pll_u (
        .LOCK(uclk_lock), .CLKOUT0(uclk), .CLKOUT1(), .CLKOUT2(), .CLKOUT3(), .CLKOUT4(), .CLKOUT5(), .CLKOUT6(),
        .CLKFBOUT(), .MDRDO(), .CLKIN(dbg_life_clk), .CLKFB(gw_gnd), .RESET(gw_gnd), .PLLPWD(gw_gnd), .RESET_I(gw_gnd), .RESET_O(gw_gnd),
        .PSSEL(3'b0), .PSDIR(gw_gnd), .PSPULSE(gw_gnd), .SSCPOL(gw_gnd), .SSCON(gw_gnd), .SSCMDSEL(7'b0), .SSCMDSEL_FRAC(3'b0),
        .MDCLK(gw_gnd), .MDOPC(2'b0), .MDAINC(gw_gnd), .MDWDI(8'b0));
    // (PFD 50 MHz (19..87.5), VCO 1000 MHz, / 8 = 125 MHz)
    defparam u_pll_u.FCLKIN = "200";
    defparam u_pll_u.IDIV_SEL = 4;
    defparam u_pll_u.FBDIV_SEL = 1;
    defparam u_pll_u.CLKFB_SEL = "INTERNAL";
    defparam u_pll_u.ODIV0_SEL = 8;
    defparam u_pll_u.ODIV0_FRAC_SEL = 0;
    defparam u_pll_u.ODIV1_SEL = 8;
    defparam u_pll_u.ODIV2_SEL = 8;
    defparam u_pll_u.ODIV3_SEL = 8;
    defparam u_pll_u.ODIV4_SEL = 8;
    defparam u_pll_u.ODIV5_SEL = 8;
    defparam u_pll_u.ODIV6_SEL = 8;
    defparam u_pll_u.MDIV_SEL = 20;
    defparam u_pll_u.MDIV_FRAC_SEL = 0;
    defparam u_pll_u.CLKOUT0_EN = "TRUE";
    defparam u_pll_u.CLKOUT1_EN = "FALSE";
    defparam u_pll_u.CLKOUT2_EN = "FALSE";
    defparam u_pll_u.CLKOUT3_EN = "FALSE";
    defparam u_pll_u.CLKOUT4_EN = "FALSE";
    defparam u_pll_u.CLKOUT5_EN = "FALSE";
    defparam u_pll_u.CLKOUT6_EN = "FALSE";
    defparam u_pll_u.CLKOUT0_DT_DIR = 1'b1;
    defparam u_pll_u.CLKOUT1_DT_DIR = 1'b1;
    defparam u_pll_u.CLKOUT2_DT_DIR = 1'b1;
    defparam u_pll_u.CLKOUT3_DT_DIR = 1'b1;
    defparam u_pll_u.CLKOUT0_DT_STEP = 0;
    defparam u_pll_u.CLKOUT1_DT_STEP = 0;
    defparam u_pll_u.CLKOUT2_DT_STEP = 0;
    defparam u_pll_u.CLKOUT3_DT_STEP = 0;
    defparam u_pll_u.CLK0_IN_SEL = 1'b0;
    defparam u_pll_u.CLK0_OUT_SEL = 1'b0;
    defparam u_pll_u.CLK1_IN_SEL = 1'b0;
    defparam u_pll_u.CLK1_OUT_SEL = 1'b0;
    defparam u_pll_u.CLK2_IN_SEL = 1'b0;
    defparam u_pll_u.CLK2_OUT_SEL = 1'b0;
    defparam u_pll_u.CLK3_IN_SEL = 1'b0;
    defparam u_pll_u.CLK3_OUT_SEL = 1'b0;
    defparam u_pll_u.CLK4_IN_SEL = 2'b00;
    defparam u_pll_u.CLK4_OUT_SEL = 1'b0;
    defparam u_pll_u.CLK5_IN_SEL = 1'b0;
    defparam u_pll_u.CLK5_OUT_SEL = 1'b0;
    defparam u_pll_u.CLK6_IN_SEL = 1'b0;
    defparam u_pll_u.CLK6_OUT_SEL = 1'b0;
    defparam u_pll_u.DYN_DPA_EN = "FALSE";
    defparam u_pll_u.CLKOUT0_PE_COARSE = 0;
    defparam u_pll_u.CLKOUT0_PE_FINE = 0;
    defparam u_pll_u.CLKOUT1_PE_COARSE = 0;
    defparam u_pll_u.CLKOUT1_PE_FINE = 0;
    defparam u_pll_u.CLKOUT2_PE_COARSE = 0;
    defparam u_pll_u.CLKOUT2_PE_FINE = 0;
    defparam u_pll_u.CLKOUT3_PE_COARSE = 0;
    defparam u_pll_u.CLKOUT3_PE_FINE = 0;
    defparam u_pll_u.CLKOUT4_PE_COARSE = 0;
    defparam u_pll_u.CLKOUT4_PE_FINE = 0;
    defparam u_pll_u.CLKOUT5_PE_COARSE = 0;
    defparam u_pll_u.CLKOUT5_PE_FINE = 0;
    defparam u_pll_u.CLKOUT6_PE_COARSE = 0;
    defparam u_pll_u.CLKOUT6_PE_FINE = 0;
    defparam u_pll_u.DYN_PE0_SEL = "FALSE";
    defparam u_pll_u.DYN_PE1_SEL = "FALSE";
    defparam u_pll_u.DYN_PE2_SEL = "FALSE";
    defparam u_pll_u.DYN_PE3_SEL = "FALSE";
    defparam u_pll_u.DYN_PE4_SEL = "FALSE";
    defparam u_pll_u.DYN_PE5_SEL = "FALSE";
    defparam u_pll_u.DYN_PE6_SEL = "FALSE";
    defparam u_pll_u.DE0_EN = "FALSE";
    defparam u_pll_u.DE1_EN = "FALSE";
    defparam u_pll_u.DE2_EN = "FALSE";
    defparam u_pll_u.DE3_EN = "FALSE";
    defparam u_pll_u.DE4_EN = "FALSE";
    defparam u_pll_u.DE5_EN = "FALSE";
    defparam u_pll_u.DE6_EN = "FALSE";
    defparam u_pll_u.RESET_I_EN = "FALSE";
    defparam u_pll_u.RESET_O_EN = "FALSE";
    defparam u_pll_u.ICP_SEL = 6'bXXXXXX;
    defparam u_pll_u.LPF_RES = 3'bXXX;
    defparam u_pll_u.LPF_CAP = 2'b00;
    defparam u_pll_u.SSC_EN = "FALSE";
    reg [2:0] urst_s = 3'b111;
    always @(posedge uclk) urst_s <= {urst_s[1:0], prst || !uclk_lock};
    wire urst = urst_s[2];
    assign g1_clk = uclk;
`else
    wire uclk = pclk;
    wire urst = prst;
`endif

    // ---------------------------------------------------------------- link + protocol
    wire rx_hp_valid; wire [95:0] rx_hp_hdr;
    wire dpp_start, dpp_valid, dpp_end, dpp_err; wire [31:0] dpp_data; wire [3:0] dpp_be;
    wire [7:0] link_dbg;
    wire tx_hp_valid, tx_dpp, tx_hp_ready, tx_hp_idle; wire [95:0] tx_hp_hdr; wire [10:0] tx_dpp_len; wire [12:0] tx_dpp_base;
    wire dpp_rd; wire [12:0] dpp_addr; wire [31:0] dpp_rdata; wire [63:0] dpp_rdata64; wire [7:0] g2_dbg_parser; wire [7:0] g2_dbg_link; wire [10:0] g2_dbg_lc;
    wire [4:0] ltssm_state; wire in_u0, u0_entry, hot_reset, warm_reset, link_configured;
`ifdef RX_MON
    always @(posedge pclk) rxm_p <= (ltssm_state == 5'd8 || ltssm_state == 5'd9) && rx_valid;
`endif
    wire dev_configured, dev_reset, dbg_event, dbg_strobe; wire [63:0] dbg_state; wire [6:0] dev_address; wire [15:0] vendor_reg;
    wire ep_rx_valid, ep_rx_ready, ep_tx_valid, ep_tx_ready; wire [7:0] ep_rx_data, ep_tx_data;
    wire epw_valid, epw_ready; wire [31:0] epw_data;
    wire epw_two, epw_two_ok; wire [31:0] epw_hi;   // a second word (Usb3Device i_txw_two; the main instance only)
    wire reg_wr; wire [7:0] reg_addr; wire [15:0] reg_wdata; wire [31:0] reg_rdata;   // vendor requests 0x03 / 0x04 (SLOGIC_LA)

`ifdef GEN2_PHY
    // pclk is 156.25 MHz at Rate 1 (the LTSSM's microsecond base)
`ifdef G2_PHY_ONLY
    Usb3G2Top #(.CLK_HZ(156_250_000), .PHY_ONLY(1), .LFPS_BYPASS(`G2_LFPS_BYPASS)) u_g2 (.i_clk(pclk), .i_rst(prst),
`else
    Usb3G2Top #(.CLK_HZ(156_250_000), .LFPS_BYPASS(`G2_LFPS_BYPASS), .PHY_SCRAMBLE(G2_PHY_SCRAMBLE)) u_g2 (.i_clk(pclk), .i_rst(prst),
`endif
        .o_tx_data(g2_tx_data), .o_tx_synchead(g2_tx_synchead), .o_tx_startblock(g2_tx_startblock), .o_tx_datavalid(g2_tx_datavalid),
        .i_rx_data(g2_rx_data), .i_rx_synchead(g2_rx_synchead), .i_rx_startblock(g2_rx_startblock), .i_rx_datavalid(rx_valid),
        .o_power_down(g2_power_down), .o_tx_elecidle(g2_tx_elecidle), .o_tx_detectrx(g2_tx_detectrx), .o_rx_termination(g2_rx_termination), .o_rx_polarity(g2_rx_polarity), .o_rate(g2_rate),
        .i_phy_status(phy_status), .i_rx_status(rx_status), .i_rx_elecidle(rx_elecidle_eff), .i_power_present(1'b1), .i_diag(3'b000),
        .i_rate_now(1'b1), .i_slow(1'b0), .o_gen1(),
        .o_ltssm_state(g2_ltssm_state), .o_in_u0(g2_in_u0), .o_lfps_dbg(g2_lfps_dbg), .o_lfps_mon(g2_lfps_mon),
        .o_rx_valid(g2_rx_valid), .o_rx_word(), .o_rx_cls(), .o_rx_ts_valid(g2_rx_ts_valid), .o_rx_ts_type(g2_rx_ts_type), .o_rx_ts_cfg(g2_rx_ts_cfg),
        .o_rx_sync(g2_rx_sync), .o_rx_skp(g2_rx_skp), .o_rx_sds(g2_rx_sds), .o_rx_bad(g2_rx_bad), .o_rx_ts_word(g2_ts_word), .o_rx_ts_err(g2_ts_err),
        .o_rx_hp_valid(rx_hp_valid), .o_rx_hp_hdr(rx_hp_hdr),
        .o_dpp_start(dpp_start), .o_dpp_valid(dpp_valid), .o_dpp_data(dpp_data), .o_dpp_be(dpp_be), .o_dpp_end(dpp_end), .o_dpp_err(dpp_err),
        .i_tx_hp_valid(tx_hp_valid), .i_tx_hp_hdr(tx_hp_hdr), .i_tx_dpp(tx_dpp), .i_tx_dpp_len(tx_dpp_len), .i_tx_dpp_base(tx_dpp_base),
        .o_tx_hp_ready(tx_hp_ready), .o_tx_hp_idle(tx_hp_idle),
        .o_dpp_rd(dpp_rd), .o_dpp_addr(dpp_addr), .i_dpp_data(dpp_rdata64),
        .o_u0_entry(u0_entry), .o_hot_reset(hot_reset), .o_warm_reset(warm_reset), .o_configured(link_configured), .o_dbg_link(g2_dbg_link), .o_dbg_lc(g2_dbg_lc), .o_dbg_parser(g2_dbg_parser));
    assign u3_tx_data = 32'd0; assign u3_tx_k = 4'd0; assign u3_tx_elecidle = g2_tx_elecidle; assign u3_tx_detectrx = g2_tx_detectrx;
    assign u3_power_down = g2_power_down; assign u3_rx_polarity = g2_rx_polarity; assign u3_rx_termination = g2_rx_termination;
    assign ltssm_state = g2_ltssm_state; assign in_u0 = g2_in_u0;
    assign dpp_rdata = 32'd0;

`ifdef G2_PHY_ONLY
    // PHY-only experiment (G2_PHY_ONLY=1): LTSSM + block layers, no link / device logic; receive-quality check of the trace
    assign dev_configured = 1'b0; assign dev_address = 7'd0; assign dev_reset = 1'b0; assign dbg_event = 1'b0; assign dbg_strobe = 1'b0; assign dbg_state = 64'd0;
    assign vendor_reg = 16'd0; assign ep_rx_valid = 1'b0; assign ep_rx_data = 8'd0; assign ep_tx_ready = 1'b0; assign epw_ready = 1'b0; assign dpp_rdata64 = 64'd0;
    assign tx_hp_valid = 1'b0; assign tx_hp_hdr = 96'd0; assign tx_dpp = 1'b0; assign tx_dpp_len = 11'd0; assign tx_dpp_base = 13'd0;
`else
    Usb3Device #(.CLK_PER_US(156), .STREAM_FLUSH_US(1000)) u_dev (.i_clk(pclk), .i_rst(prst), .i_rclk(pclk),
        .i_ssp(1'b1), .i_in_u0(in_u0), .i_hot_reset(hot_reset), .i_warm_reset(warm_reset),
        .i_rx_hp_valid(rx_hp_valid), .i_rx_hp_hdr(rx_hp_hdr),
        .i_dpp_start(dpp_start), .i_dpp_valid(dpp_valid), .i_dpp_data(dpp_data), .i_dpp_be(dpp_be), .i_dpp_end(dpp_end), .i_dpp_err(dpp_err),
        .o_tx_hp_valid(tx_hp_valid), .o_tx_hp_hdr(tx_hp_hdr), .o_tx_dpp(tx_dpp), .o_tx_dpp_len(tx_dpp_len), .o_tx_dpp_base(tx_dpp_base),
        .i_tx_hp_ready(tx_hp_ready), .i_dpp_rd(dpp_rd), .i_dpp_addr(dpp_addr), .o_dpp_data(), .o_dpp_data64(dpp_rdata64),
        .o_configured(dev_configured), .o_address(dev_address), .o_reset(dev_reset), .o_dbg_event(dbg_event), .o_dbg_strobe(dbg_strobe), .o_dbg_state(dbg_state),
        .o_vendor_reg(vendor_reg), .i_vendor_status({8'h55, 3'b0, ltssm_state, 7'b0, link_configured, 8'h03}),
        .o_reg_wr(), .o_reg_addr(), .o_reg_wdata(), .i_reg_rdata(32'd0),
        .o_rx_valid(ep_rx_valid), .o_rx_data(ep_rx_data), .i_rx_ready(ep_rx_ready),
        .i_tx_valid(ep_tx_valid), .i_tx_data(ep_tx_data), .o_tx_ready(ep_tx_ready),
        .i_txw_valid(epw_valid), .i_txw_data(epw_data), .o_txw_ready(epw_ready), .i_txw_two(epw_two), .i_txw_hi(epw_hi), .o_txw_two(epw_two_ok));
`endif
`else
`ifdef DUAL_PHY
    // pclk is 125 MHz at 5 Gb/s and 156.25 MHz at 10 Gb/s (the PHY switches it; each core has its own rate)
    wire [3:0] g2_rec_why;   // the Gen2 link's go_recovery cause (one clock)
    wire [4:0] g1x_state; wire g1x_in_u0, g1x_configured;   // G1_UCLK: the Gen1 core's (uclk)
    wire [15:0] g1x_dbg2;  // its credit wait diagnostics (Usb3DualG1 o_dbg2)
    wire [31:0] g1x_dbg;   // its Recovery diagnostics (Usb3DualG1 o_dbg; read quasi-statically in the status word)
    wire g1x_rd; wire [12:0] g1x_addr; wire [31:0] g1x_data;  // its EP1 IN / descriptor reads (Usb3Device's second port)
    wire [11:0] g2_dbg_txlc; // the Gen2 link's transmitted link commands {valid, word}
    wire [96:0] g2_dbg_txhp; wire [97:0] g2_dbg_rxhp;   // framer / parser header packets (header log)
    Usb3DualTop #(.CLK_HZ(156_250_000),
`ifdef OWNPHY_W16
        .CLK_G1_HZ(156_250_000), // W16: 16-bit width at both rates, pclk 156.25 MHz at 5 Gb/s too (and always with W16=2)
`else
        .CLK_G1_HZ(125_000_000),
`endif
         .LFPS_BYPASS(`G2_LFPS_BYPASS), .RXDET_ASSUME_US(`G2_RXDET_ASSUME_US)
`ifdef G2_ONLY
        , .G1(1'b0)   // G2ONLY=1: no Gen1 core (10 Gb/s-only test build)
`endif
`ifdef G1_UCLK
        , .G1_EXT(1'b1)   // the Gen1 core on uclk (Usb3DualG1 below)
`endif
    ) u_usb3 (
        .i_clk(pclk), .i_rst(prst),
        .i_g1_state(g1x_state), .i_g1_in_u0(g1x_in_u0), .i_g1_configured(g1x_configured),
        .o_rx_hp_valid(l_rx_hp_valid), .o_rx_hp_hdr(l_rx_hp_hdr),
        .o_dpp_start(l_dpp_start), .o_dpp_valid(l_dpp_valid), .o_dpp_data(l_dpp_data), .o_dpp_be(l_dpp_be), .o_dpp_end(l_dpp_end), .o_dpp_err(l_dpp_err),
        .i_tx_hp_valid(l_tx_hp_valid), .i_tx_hp_hdr(l_tx_hp_hdr), .i_tx_dpp(l_tx_dpp), .i_tx_dpp_len(l_tx_dpp_len), .i_tx_dpp_base(l_tx_dpp_base),
        .o_tx_hp_ready(l_tx_hp_ready), .o_tx_hp_idle(tx_hp_idle),
        .o_dpp_rd(dpp_rd), .o_dpp_addr(dpp_addr), .i_dpp_data64(dpp_rdata64),
        .o_u0_entry(u0_entry), .o_hot_reset(l_hot_reset), .o_warm_reset(l_warm_reset), .o_configured(link_configured), .o_in_u0(l_in_u0),
        .o_g1_tx_data(u3_tx_data), .o_g1_tx_k(u3_tx_k), .i_g1_rx_data(rx_data), .i_g1_rx_k(rx_k), .i_g1_rx_valid(rx_valid),
        .o_g2_tx_data(g2_tx_data), .o_g2_tx_synchead(g2_tx_synchead), .o_g2_tx_startblock(g2_tx_startblock), .o_g2_tx_datavalid(g2_tx_datavalid),
        .i_g2_rx_data(g2_rx_data), .i_g2_rx_synchead(g2_rx_synchead), .i_g2_rx_startblock(g2_rx_startblock), .i_g2_rx_datavalid(rx_valid),
        .o_power_down(u3_power_down), .o_tx_elecidle(u3_tx_elecidle), .o_tx_detectrx(u3_tx_detectrx), .o_rx_termination(u3_rx_termination),
        .o_rx_polarity(u3_rx_polarity), .o_rate(g2_rate), .i_rate_now(g2_diag_ctl[5] ? g2_rate : g2_rate_now),   // (held at 10 Gb/s: the LTSSM sees its own request)
        .i_phy_status(phy_status), .i_rx_status(rx_status), .i_rx_elecidle(rx_elecidle_eff), .i_power_present(1'b1), .i_diag({g2_diag_ctl[9], g2_diag_ctl[1:0]}), .i_no_credit_tmo({g2_diag_ctl[8], g2_diag_ctl[7]}),
        .o_gen1(g2_gen1), .o_ltssm_state(ltssm_state), .o_g2_state(g2_state), .o_lfps_dbg(g2_lfps_dbg), .o_lfps_mon(g2_lfps_mon),
        .o_dbg_link(link_dbg), .o_dbg_lc(g2_dbg_lc), .o_dbg_parser(g2_dbg_parser), .o_dbg_rec(g2_rec_why), .o_dbg_txlc(g2_dbg_txlc), .o_dbg_txhp(g2_dbg_txhp), .o_dbg_rxhp(g2_dbg_rxhp));
    wire l_rx_hp_valid, l_dpp_start, l_dpp_valid, l_dpp_end, l_dpp_err, l_tx_hp_valid, l_tx_dpp, l_tx_hp_ready, l_hot_reset, l_warm_reset, l_in_u0, cdc_ovf;
    wire [95:0] l_rx_hp_hdr, l_tx_hp_hdr; wire [31:0] l_dpp_data; wire [3:0] l_dpp_be; wire [10:0] l_tx_dpp_len; wire [12:0] l_tx_dpp_base;
`ifdef G1_UCLK
    // the Gen2 side through Usb3ProtoCdc (held in reset while the Gen1 core has the port) and the Gen1 core on uclk,
    // multiplexed in front of Usb3Device by Usb3DualG1
    wire c_rx_hp_valid, c_dpp_start, c_dpp_valid, c_dpp_end, c_dpp_err, c_hot_reset, c_warm_reset, c_in_u0, c_tx_hp_valid, c_tx_hp_ready, g1x_sel;
    wire [95:0] c_rx_hp_hdr; wire [31:0] c_dpp_data; wire [3:0] c_dpp_be;
    Usb3ProtoCdc u_cdc (.i_lclk(pclk), .i_lrst(prst || g2_gen1), .i_dclk(uclk), .i_drst(urst || g1x_sel),
        .i_rx_hp_valid(l_rx_hp_valid), .i_rx_hp_hdr(l_rx_hp_hdr), .i_dpp_start(l_dpp_start), .i_dpp_valid(l_dpp_valid), .i_dpp_data(l_dpp_data),
        .i_dpp_be(l_dpp_be), .i_dpp_end(l_dpp_end), .i_dpp_err(l_dpp_err), .i_hot_reset(l_hot_reset), .i_warm_reset(l_warm_reset), .i_in_u0(l_in_u0),
        .o_tx_hp_valid(l_tx_hp_valid), .o_tx_hp_hdr(l_tx_hp_hdr), .o_tx_dpp(l_tx_dpp), .o_tx_dpp_len(l_tx_dpp_len), .o_tx_dpp_base(l_tx_dpp_base),
        .i_tx_hp_ready(l_tx_hp_ready), .o_overflow(cdc_ovf),
        .o_rx_hp_valid(c_rx_hp_valid), .o_rx_hp_hdr(c_rx_hp_hdr), .o_dpp_start(c_dpp_start), .o_dpp_valid(c_dpp_valid), .o_dpp_data(c_dpp_data),
        .o_dpp_be(c_dpp_be), .o_dpp_end(c_dpp_end), .o_dpp_err(c_dpp_err), .o_hot_reset(c_hot_reset), .o_warm_reset(c_warm_reset), .o_in_u0(c_in_u0),
        .i_tx_hp_valid(c_tx_hp_valid), .i_tx_hp_hdr(tx_hp_hdr), .i_tx_dpp(tx_dpp), .i_tx_dpp_len(tx_dpp_len), .i_tx_dpp_base(tx_dpp_base),
        .o_tx_hp_ready(c_tx_hp_ready));
    Usb3DualG1 #(.CLK_HZ(125_000_000)) u_g1u (.i_clk(uclk), .i_rst(urst), .i_sel(g2_gen1), .o_sel(g1x_sel),
        .o_tx_data(g1_i[31:0]), .o_tx_k(g1_i[35:32]), .o_tx_elecidle(g1_i[36]), .o_tx_detectrx(g1_i[37]), .o_power_down(g1_i[39:38]),
        .o_rx_polarity(g1_i[40]), .o_rx_termination(),
        .i_rx_data(g1_o[31:0]), .i_rx_k(g1_o[35:32]), .i_rx_valid(g1_o[36]), .i_rx_status(g1_o[39:37]), .i_rx_elecidle(g1_o[40]), .i_phy_status(g1_o[41]),
        .o_state(g1x_state), .o_in_u0(g1x_in_u0), .o_configured(g1x_configured), .o_dbg(g1x_dbg), .o_dbg2(g1x_dbg2),
        .i_c_rx_hp_valid(c_rx_hp_valid), .i_c_rx_hp_hdr(c_rx_hp_hdr), .i_c_dpp_start(c_dpp_start), .i_c_dpp_valid(c_dpp_valid), .i_c_dpp_data(c_dpp_data),
        .i_c_dpp_be(c_dpp_be), .i_c_dpp_end(c_dpp_end), .i_c_dpp_err(c_dpp_err), .i_c_hot_reset(c_hot_reset), .i_c_warm_reset(c_warm_reset), .i_c_in_u0(c_in_u0),
        .i_c_tx_hp_ready(c_tx_hp_ready), .o_c_tx_hp_valid(c_tx_hp_valid),
        .o_rx_hp_valid(rx_hp_valid), .o_rx_hp_hdr(rx_hp_hdr), .o_dpp_start(dpp_start), .o_dpp_valid(dpp_valid), .o_dpp_data(dpp_data),
        .o_dpp_be(dpp_be), .o_dpp_end(dpp_end), .o_dpp_err(dpp_err), .o_hot_reset(hot_reset), .o_warm_reset(warm_reset), .o_in_u0_dev(in_u0),
        .i_tx_hp_valid(tx_hp_valid), .i_tx_hp_hdr(tx_hp_hdr), .i_tx_dpp(tx_dpp), .i_tx_dpp_len(tx_dpp_len), .i_tx_dpp_base(tx_dpp_base),
        .o_tx_hp_ready(tx_hp_ready), .o_dpp_rd(g1x_rd), .o_dpp_addr(g1x_addr), .i_dpp_data(g1x_data));
`else
    Usb3ProtoCdc u_cdc (.i_lclk(pclk), .i_lrst(prst), .i_dclk(uclk), .i_drst(urst),
        .i_rx_hp_valid(l_rx_hp_valid), .i_rx_hp_hdr(l_rx_hp_hdr), .i_dpp_start(l_dpp_start), .i_dpp_valid(l_dpp_valid), .i_dpp_data(l_dpp_data),
        .i_dpp_be(l_dpp_be), .i_dpp_end(l_dpp_end), .i_dpp_err(l_dpp_err), .i_hot_reset(l_hot_reset), .i_warm_reset(l_warm_reset), .i_in_u0(l_in_u0),
        .o_tx_hp_valid(l_tx_hp_valid), .o_tx_hp_hdr(l_tx_hp_hdr), .o_tx_dpp(l_tx_dpp), .o_tx_dpp_len(l_tx_dpp_len), .o_tx_dpp_base(l_tx_dpp_base),
        .i_tx_hp_ready(l_tx_hp_ready), .o_overflow(cdc_ovf),
        .o_rx_hp_valid(rx_hp_valid), .o_rx_hp_hdr(rx_hp_hdr), .o_dpp_start(dpp_start), .o_dpp_valid(dpp_valid), .o_dpp_data(dpp_data),
        .o_dpp_be(dpp_be), .o_dpp_end(dpp_end), .o_dpp_err(dpp_err), .o_hot_reset(hot_reset), .o_warm_reset(warm_reset), .o_in_u0(in_u0),
        .i_tx_hp_valid(tx_hp_valid), .i_tx_hp_hdr(tx_hp_hdr), .i_tx_dpp(tx_dpp), .i_tx_dpp_len(tx_dpp_len), .i_tx_dpp_base(tx_dpp_base),
        .o_tx_hp_ready(tx_hp_ready));
    assign g1_i = 41'd0; assign g1x_state = 5'd0; assign g1x_in_u0 = 1'b0; assign g1x_configured = 1'b0; assign g1x_dbg = 32'd0; assign g1x_dbg2 = 16'd0;
    assign g1x_rd = 1'b0; assign g1x_addr = 13'd0;
`endif
`else
    Usb3Top #(
`ifdef LTSSM_LOW_PD
        .LOW_PD(`LTSSM_LOW_PD), .RXDET_PD(`LTSSM_RXDET_PD), .RXDET_ASSUME_US(`RXDET_ASSUME_US), .POLL_LFPS_P2(`POLL_LFPS_P2), .POLL_LFPS_BLIND_US(`POLL_LFPS_BLIND_US),
`endif
`ifdef HOST_MODE
`ifndef HOST_LN3
        .DOWNSTREAM(1),
`endif
`endif
        .CLK_HZ(125_000_000)) u_usb3 (.i_clk(pclk), .i_rst(prst),
        .i_rx_data(rx_data), .i_rx_k(rx_k), .i_rx_valid(rx_valid), .i_rx_status(rx_status), .i_rx_elecidle(rx_elecidle_eff),
        .i_phy_status(phy_status), .i_power_present(1'b1),
        .o_tx_data(u3_tx_data), .o_tx_k(u3_tx_k), .o_tx_elecidle(u3_tx_elecidle), .o_tx_detectrx(u3_tx_detectrx),
        .o_power_down(u3_power_down), .o_rx_polarity(u3_rx_polarity), .o_rx_termination(u3_rx_termination),
        .o_rx_hp_valid(rx_hp_valid), .o_rx_hp_hdr(rx_hp_hdr),
        .o_dpp_start(dpp_start), .o_dpp_valid(dpp_valid), .o_dpp_data(dpp_data), .o_dpp_be(dpp_be), .o_dpp_end(dpp_end), .o_dpp_err(dpp_err),
        .i_tx_hp_valid(tx_hp_valid), .i_tx_hp_hdr(tx_hp_hdr), .i_tx_dpp(tx_dpp), .i_tx_dpp_len(tx_dpp_len), .i_tx_dpp_base(tx_dpp_base),
        .o_tx_hp_ready(tx_hp_ready), .o_tx_hp_idle(tx_hp_idle),
        .o_dpp_rd(dpp_rd), .o_dpp_addr(dpp_addr), .i_dpp_data(dpp_rdata),
        .o_ltssm_state(ltssm_state), .o_in_u0(in_u0), .o_u0_entry(u0_entry), .o_hot_reset(hot_reset), .o_warm_reset(warm_reset),
        .o_configured(link_configured), .o_dbg_link(link_dbg));
`endif

`ifdef HOST_LN3
    // HOST=1 LANE=2ln: the device stays on lane 2 (port 2P), a second core on lane 3 (port 1P, pclk3) is the host
    Usb3Device #(.STREAM_FLUSH_US(1000)) u_dev (.i_clk(pclk), .i_rst(prst), .i_rclk(pclk),
        .i_ssp(1'b0), .i_in_u0(in_u0), .i_hot_reset(hot_reset), .i_warm_reset(warm_reset),
        .i_rx_hp_valid(rx_hp_valid), .i_rx_hp_hdr(rx_hp_hdr),
        .i_dpp_start(dpp_start), .i_dpp_valid(dpp_valid), .i_dpp_data(dpp_data), .i_dpp_be(dpp_be), .i_dpp_end(dpp_end), .i_dpp_err(dpp_err),
        .o_tx_hp_valid(tx_hp_valid), .o_tx_hp_hdr(tx_hp_hdr), .o_tx_dpp(tx_dpp), .o_tx_dpp_len(tx_dpp_len), .o_tx_dpp_base(tx_dpp_base),
        .i_tx_hp_ready(tx_hp_ready), .i_dpp_rd(dpp_rd), .i_dpp_addr(dpp_addr), .o_dpp_data(dpp_rdata), .o_dpp_data64(),
        .o_configured(dev_configured), .o_address(dev_address), .o_reset(dev_reset), .o_dbg_event(dbg_event), .o_dbg_strobe(dbg_strobe), .o_dbg_state(dbg_state),
        .o_vendor_reg(vendor_reg), .i_vendor_status({8'h55, 3'b0, ltssm_state, 7'b0, link_configured, 8'h03}),
        .o_reg_wr(), .o_reg_addr(), .o_reg_wdata(), .i_reg_rdata(32'd0),
        .o_rx_valid(ep_rx_valid), .o_rx_data(ep_rx_data), .i_rx_ready(ep_rx_ready),
        .i_tx_valid(ep_tx_valid), .i_tx_data(ep_tx_data), .o_tx_ready(ep_tx_ready),
        .i_txw_valid(epw_valid), .i_txw_data(epw_data), .o_txw_ready(epw_ready), .i_txw_two(epw_two), .i_txw_hi(epw_hi), .o_txw_two(epw_two_ok));
    wire h_rx_hp_valid; wire [95:0] h_rx_hp_hdr; wire h_dpp_start, h_dpp_valid, h_dpp_end, h_dpp_err; wire [31:0] h_dpp_data; wire [3:0] h_dpp_be;
    wire h_tx_hp_valid, h_tx_dpp, h_tx_hp_ready; wire [95:0] h_tx_hp_hdr; wire [10:0] h_tx_dpp_len; wire [12:0] h_tx_dpp_base;
    wire h_dpp_rd; wire [12:0] h_dpp_addr; wire [31:0] h_dpp_rdata; wire h_in_u0, h_link_configured; wire [4:0] h_ltssm_state;
    reg [2:0] prn3_s = 3'd0; reg [12:0] prst3_cnt = 13'd0;
    always @(posedge pclk3) begin prn3_s <= {prn3_s[1:0], phy_resetn}; if (!prn3_s[2]) prst3_cnt <= 13'd0; else if (!prst3_cnt[12]) prst3_cnt <= prst3_cnt + 13'd1; end
    wire hclk = pclk3; wire hrst = !prst3_cnt[12];
    Usb3Top #(.DOWNSTREAM(1), .CLK_HZ(125_000_000)) u_usb3h (.i_clk(hclk), .i_rst(hrst),
        .i_rx_data(rx3_data), .i_rx_k(rx3_k), .i_rx_valid(rx3_valid), .i_rx_status(rx3_status), .i_rx_elecidle(rx3_eidle),
        .i_phy_status(phy3_status), .i_power_present(1'b1),
        .o_tx_data(tx3_data), .o_tx_k(tx3_k), .o_tx_elecidle(ln3_tx_elecidle), .o_tx_detectrx(tx3_detectrx),
        .o_power_down(ln3_power_down), .o_rx_polarity(rx3_pol), .o_rx_termination(rx3_term),
        .o_rx_hp_valid(h_rx_hp_valid), .o_rx_hp_hdr(h_rx_hp_hdr),
        .o_dpp_start(h_dpp_start), .o_dpp_valid(h_dpp_valid), .o_dpp_data(h_dpp_data), .o_dpp_be(h_dpp_be), .o_dpp_end(h_dpp_end), .o_dpp_err(h_dpp_err),
        .i_tx_hp_valid(h_tx_hp_valid), .i_tx_hp_hdr(h_tx_hp_hdr), .i_tx_dpp(h_tx_dpp), .i_tx_dpp_len(h_tx_dpp_len), .i_tx_dpp_base(h_tx_dpp_base),
        .o_tx_hp_ready(h_tx_hp_ready), .o_tx_hp_idle(),
        .o_dpp_rd(h_dpp_rd), .o_dpp_addr(h_dpp_addr), .i_dpp_data(h_dpp_rdata),
        .o_ltssm_state(h_ltssm_state), .o_in_u0(h_in_u0), .o_u0_entry(), .o_hot_reset(), .o_warm_reset(),
        .o_configured(h_link_configured));
`define HOST_ANY
`elsif HOST_MODE
    // HOST=1: the host replaces the device on the main core
    wire h_rx_hp_valid; wire [95:0] h_rx_hp_hdr; wire h_dpp_start, h_dpp_valid, h_dpp_end, h_dpp_err; wire [31:0] h_dpp_data; wire [3:0] h_dpp_be;
    wire h_tx_hp_valid, h_tx_dpp, h_tx_hp_ready; wire [95:0] h_tx_hp_hdr; wire [10:0] h_tx_dpp_len; wire [12:0] h_tx_dpp_base;
    wire h_dpp_rd; wire [12:0] h_dpp_addr; wire [31:0] h_dpp_rdata; wire h_in_u0, h_link_configured; wire [4:0] h_ltssm_state;
    wire hclk = pclk; wire hrst = prst;
    assign h_rx_hp_valid = rx_hp_valid; assign h_rx_hp_hdr = rx_hp_hdr; assign h_dpp_start = dpp_start; assign h_dpp_valid = dpp_valid; assign h_dpp_data = dpp_data;
    assign h_dpp_be = dpp_be; assign h_dpp_end = dpp_end; assign h_dpp_err = dpp_err; assign h_tx_hp_ready = tx_hp_ready; assign h_dpp_rd = dpp_rd; assign h_dpp_addr = dpp_addr;
    assign tx_hp_valid = h_tx_hp_valid; assign tx_hp_hdr = h_tx_hp_hdr; assign tx_dpp = h_tx_dpp; assign tx_dpp_len = h_tx_dpp_len; assign tx_dpp_base = h_tx_dpp_base; assign dpp_rdata = h_dpp_rdata;
    assign h_in_u0 = in_u0; assign h_link_configured = link_configured; assign h_ltssm_state = ltssm_state;
    assign dev_configured = h_busy; assign dev_address = hc_arg[17:11]; assign dev_reset = 1'b0; assign dbg_event = h_done; assign dbg_strobe = 1'b0; assign dbg_state = {48'd0, h_dbg};
    assign vendor_reg = 16'd0; assign ep_rx_valid = 1'b0; assign ep_rx_data = 8'd0; assign ep_tx_ready = 1'b0; assign epw_ready = 1'b0;
`define HOST_ANY
`else
`ifdef DUAL_PHY
    // SuperSpeedPlus indication for the protocol layer (uclk; quasi-static while in U0): the PHY's rate
    reg  [1:0] ssp_u = 2'd0;
    always @(posedge uclk) ssp_u <= {ssp_u[0], g2_rate_now};
    wire dev_ssp = ssp_u[1];
`else
    wire dev_ssp = 1'b0;
`endif
    Usb3Device #(.STREAM_FLUSH_US(1000)
`ifdef G2_ONLY
        , .RD_ALWAYS(1)   // the read word every clock (Usb3G2Top's framer takes it the clock after a read; the Gen1 core is absent)
`endif
`ifdef G1_UCLK
        , .G1_RD(1'b1)    // a second read port on uclk for the Gen1 core (the EP1 IN buffers twice)
`endif
    ) u_dev (.i_clk(uclk), .i_rst(urst), .i_rclk(pclk),
        .i_ssp(dev_ssp), .i_in_u0(in_u0), .i_hot_reset(hot_reset), .i_warm_reset(warm_reset),
        .i_rx_hp_valid(rx_hp_valid), .i_rx_hp_hdr(rx_hp_hdr),
        .i_dpp_start(dpp_start), .i_dpp_valid(dpp_valid), .i_dpp_data(dpp_data), .i_dpp_be(dpp_be), .i_dpp_end(dpp_end), .i_dpp_err(dpp_err),
        .o_tx_hp_valid(tx_hp_valid), .o_tx_hp_hdr(tx_hp_hdr), .o_tx_dpp(tx_dpp), .o_tx_dpp_len(tx_dpp_len), .o_tx_dpp_base(tx_dpp_base),
`ifdef DUAL_PHY
        // the 64-bit read port (pclk) for the Gen2 core (and the Gen1 core inside Usb3DualTop without G1_UCLK: a second port
        // on the same buffers stops their BSRAM inference); G1_UCLK: the Gen1 core's own port (uclk, copies of the buffers)
        .i_tx_hp_ready(tx_hp_ready), .i_dpp_rd(dpp_rd), .i_dpp_addr(dpp_addr), .o_dpp_data(), .o_dpp_data64(dpp_rdata64),
        .i_g1_rd(g1x_rd), .i_g1_addr(g1x_addr), .o_g1_data(g1x_data),
`else
        .i_tx_hp_ready(tx_hp_ready), .i_dpp_rd(dpp_rd), .i_dpp_addr(dpp_addr), .o_dpp_data(dpp_rdata), .o_dpp_data64(),
`endif
        .o_configured(dev_configured), .o_address(dev_address), .o_reset(dev_reset), .o_dbg_event(dbg_event), .o_dbg_strobe(dbg_strobe), .o_dbg_state(dbg_state),
`ifdef SLOGIC_LA
        .o_vendor_reg(vendor_reg), .i_vendor_status({8'h55, 3'b0, ltssm_state, 7'b0, link_configured, 8'h04}),
        .o_reg_wr(reg_wr), .o_reg_addr(reg_addr), .o_reg_wdata(reg_wdata), .i_reg_rdata(reg_rdata),
`else
        .o_vendor_reg(vendor_reg), .i_vendor_status({8'h55, 3'b0, ltssm_state, 7'b0, link_configured, 8'h03}),
        .o_reg_wr(), .o_reg_addr(), .o_reg_wdata(), .i_reg_rdata(32'd0),
`endif
        .o_rx_valid(ep_rx_valid), .o_rx_data(ep_rx_data), .i_rx_ready(ep_rx_ready),
        .i_tx_valid(ep_tx_valid), .i_tx_data(ep_tx_data), .o_tx_ready(ep_tx_ready),
        .i_txw_valid(epw_valid), .i_txw_data(epw_data), .o_txw_ready(epw_ready), .i_txw_two(epw_two), .i_txw_hi(epw_hi), .o_txw_two(epw_two_ok));
`endif
`ifdef HOST_ANY
    // ---------------------------------------------------------------- host (HOST=1): Usb3Host driven over JTAG
    // ER2 writes with bit 30 = 0, bit 27 = 0, bit 26 = 1 are host commands, [25:24]:
    //   0: set the write address: [9:0] buffer word, [12] = 1: the SETUP register instead ([0] selects the half)
    //   1: write data [15:0]   2: write data [31:16] and perform the write (buffer: address auto-increments)
    //   3: issue a command {kind[23:22], ep[21:18], device address[17:11], length[10:0]}
    // Readout (entry index): 0x7F0 = {done count[7:0], busy, result[3:0], rx_len[11:0], dbg_state[15:0], link configured, h_in_u0},
    // 0x600 + i = buffer words {2i+1, 2i} (i < 0x180; 0x780.. is the SerDes register channel).
    wire        hcmd = w2 && !w2_data[30] && !w2_data[27] && w2_data[26];
    reg  [9:0]  hb_addr = 10'd0, hb_wa = 10'd0; reg hb_setup = 1'b0; reg [31:0] hb_wdata = 32'd0; reg [63:0] h_setup = 64'd0;
    reg         hb_wr_t = 1'b0, hc_go_t = 1'b0; reg [23:0] hc_arg = 24'd0;
    always @(posedge osc) if (hcmd) case (w2_data[25:24])
        2'd0: begin hb_addr <= w2_data[9:0]; hb_setup <= w2_data[12]; end
        2'd1: hb_wdata[15:0] <= w2_data[15:0];
        2'd2: begin
            hb_wdata[31:16] <= w2_data[15:0];
            if (hb_setup) begin if (hb_addr[0]) h_setup[63:32] <= {w2_data[15:0], hb_wdata[15:0]}; else h_setup[31:0] <= {w2_data[15:0], hb_wdata[15:0]}; end
            else begin hb_wa <= hb_addr; hb_wr_t <= ~hb_wr_t; hb_addr <= hb_addr + 10'd1; end   // the buffer write address auto-increments
        end
        2'd3: begin hc_arg <= w2_data[23:0]; hc_go_t <= ~hc_go_t; end
    endcase
    reg  [2:0]  hb_wr_s = 3'd0, hc_go_s = 3'd0;
    reg         hb_we = 1'b0, hc_valid = 1'b0; reg [9:0] hb_waddr = 10'd0;
    always @(posedge hclk) begin
        hb_wr_s <= {hb_wr_s[1:0], hb_wr_t}; hc_go_s <= {hc_go_s[1:0], hc_go_t};
        hb_we <= hb_wr_s[2] != hb_wr_s[1];
        if (hb_wr_s[2] != hb_wr_s[1]) hb_waddr <= hb_wa;
        hc_valid <= hc_go_s[2] != hc_go_s[1];
    end
    wire        h_busy, h_done; wire [3:0] h_result; wire [11:0] h_rx_len; wire [15:0] h_dbg; wire [4:0] h_dbg_tmo; wire [31:0] hb_rdata;
    reg  [8:0]  hb_ridx = 9'd0; reg hb_ph = 1'b0; reg [31:0] hb_even = 32'd0, hb_odd = 32'd0;
    always @(posedge hclk) begin
        hb_ph <= ~hb_ph; hb_ridx <= tidx[8:0];
        if (hb_ph) hb_even <= hb_rdata; else hb_odd <= hb_rdata;   // (read address {ridx, ph} the clock before)
    end
    reg  [7:0]  h_done_cnt = 8'd0;
    always @(posedge hclk) if (h_done) h_done_cnt <= h_done_cnt + 8'd1;
    Usb3Host #(.CLK_PER_US(125)) u_host (.i_clk(hclk), .i_rst(hrst), .i_in_u0(h_in_u0),
        .i_rx_hp_valid(h_rx_hp_valid), .i_rx_hp_hdr(h_rx_hp_hdr),
        .i_dpp_start(h_dpp_start), .i_dpp_valid(h_dpp_valid), .i_dpp_data(h_dpp_data), .i_dpp_be(h_dpp_be), .i_dpp_end(h_dpp_end), .i_dpp_err(h_dpp_err),
        .o_tx_hp_valid(h_tx_hp_valid), .o_tx_hp_hdr(h_tx_hp_hdr), .o_tx_dpp(h_tx_dpp), .o_tx_dpp_len(h_tx_dpp_len), .o_tx_dpp_base(h_tx_dpp_base),
        .i_tx_hp_ready(h_tx_hp_ready), .i_dpp_rd(h_dpp_rd), .i_dpp_addr(h_dpp_addr), .o_dpp_data(h_dpp_rdata),
        .i_cmd_valid(hc_valid), .i_cmd_kind(hc_arg[23:22]), .i_cmd_addr(hc_arg[17:11]), .i_cmd_ep(hc_arg[21:18]), .i_cmd_len({1'b0, hc_arg[10:0]}), .i_cmd_setup(h_setup),
        .o_busy(h_busy), .o_done(h_done), .o_result(h_result), .o_rx_len(h_rx_len), .o_dbg_state(h_dbg), .o_dbg_tmo(h_dbg_tmo),
        .i_buf_we(hb_we), .i_buf_waddr(hb_waddr), .i_buf_wdata(hb_wdata), .i_buf_raddr({hb_ridx, hb_ph}), .o_buf_rdata(hb_rdata));
    // [55:48] Usb3Link o_dbg {cred2_rx, cred_rx, adv_rx, pending_on, retry, txb_cnt[2:0]}, [60:56] host state at the latest timeout
    wire [120:0] h_status = {60'd0, h_dbg_tmo, link_dbg, h_ltssm_state, h_in_u0, h_link_configured, h_dbg, h_rx_len, h_result, h_busy, h_done_cnt};
`endif
`endif
    // EP1: byte loopback, or (vendor register = 0x0001, vendor request 0x02 wValue) a PRBS15 source on
    // EP1 IN for throughput / integrity tests: x^15 + x^14 + 1, 32 bits per pclk into the 32-bit entry
    // of Usb3Device (byte 0 first, first bit in bit 0 of each byte; restarts from the all-ones state
    // when the mode is switched on; EP1 OUT is then drained and discarded). host/usb3_prbs.py checks it.
    function [14:0] prbs15_adv32(input [14:0] s);
        integer k; reg [14:0] t;
        begin
            t = s;
            for (k = 0; k < 32; k = k + 1) t = {t[13:0], t[14] ^ t[13]};
            prbs15_adv32 = t;
        end
    endfunction
    function [31:0] prbs15_word(input [14:0] s);   // the 32 bits those steps produce, first in bit 0
        integer k; reg [14:0] t; reg [31:0] b;
        begin
            t = s;
            for (k = 0; k < 32; k = k + 1) begin b[k] = t[14] ^ t[13]; t = {t[13:0], t[14] ^ t[13]}; end
            prbs15_word = b;
        end
    endfunction
`ifdef DUAL_PHY
    reg        prbs_mode = 1'b0;                     // (registered: the compare stays off the EP1 handshakes)
    always @(posedge uclk) prbs_mode <= vendor_reg == 16'h0001;
`else
    wire       prbs_mode = vendor_reg == 16'h0001;   // (exactly 1: usb_echo.py writes 0x5AA5 as a register test)
`endif
    reg        prbs_mode_d = 1'b0;
    reg [14:0] prbs_s = 15'h7FFF;
    reg [31:0] prbs_w = 32'd0;            // registered word (keeps the 32-step XOR network off the RAM write)
    reg [31:0] prbs_w2 = 32'd0;           // the word after it (two words a clock: epw_two)
    wire [14:0] prbs_s1 = prbs15_adv32(prbs_s), prbs_s2 = prbs15_adv32(prbs_s1), prbs_s3 = prbs15_adv32(prbs_s2);
    always @(posedge uclk) begin
        prbs_mode_d <= prbs_mode;
        if (prbs_mode && !prbs_mode_d) begin prbs_s <= 15'h7FFF; prbs_w <= prbs15_word(15'h7FFF); prbs_w2 <= prbs15_word(prbs15_adv32(15'h7FFF)); end
        else if (prbs_mode && epw_ready && epw_two_ok) begin prbs_s <= prbs_s2; prbs_w <= prbs15_word(prbs_s2); prbs_w2 <= prbs15_word(prbs_s3); end
        else if (prbs_mode && epw_ready) begin prbs_s <= prbs_s1; prbs_w <= prbs15_word(prbs_s1); prbs_w2 <= prbs15_word(prbs_s2); end
    end
`ifdef SLOGIC_LA
    // EP1 IN word input: the logic analyzer stream (two words a clock), or the PRBS source while the vendor register is 1
    wire la_dw_valid, la_dw_two; wire [31:0] la_dw_data, la_dw_hi; wire la_dw_ready = epw_ready && !prbs_mode;
    assign epw_valid   = prbs_mode ? prbs_mode_d : la_dw_valid;
    assign epw_data    = prbs_mode ? prbs_w : la_dw_data;
    assign epw_hi      = prbs_mode ? prbs_w2 : la_dw_hi;
    assign epw_two     = prbs_mode ? prbs_mode_d : la_dw_two;
`else
    assign epw_valid   = prbs_mode && prbs_mode_d;   // (not in the clock that restarts it)
    assign epw_data    = prbs_w;
    assign epw_hi      = prbs_w2;
    assign epw_two     = prbs_mode && prbs_mode_d;
`endif
`ifdef DUAL_PHY
    // EP1 OUT -> IN loopback through a 2-entry register queue (the direct connection closes a long path from the
    // OUT buffer's read pointer to the IN buffer's write enable through both of Usb3Device's endpoint handshakes)
    reg [7:0] lb_d0 = 8'd0, lb_d1 = 8'd0; reg [1:0] lb_n = 2'd0;
    wire lb_in = ep_rx_valid && ep_rx_ready && !prbs_mode, lb_out = ep_tx_valid && ep_tx_ready;
    always @(posedge uclk) begin
        if (urst) lb_n <= 2'd0;
        else begin
            case ({lb_in, lb_out})
                2'b10: begin if (lb_n == 2'd0) lb_d0 <= ep_rx_data; else lb_d1 <= ep_rx_data; lb_n <= lb_n + 2'd1; end
                2'b01: begin lb_d0 <= lb_d1; lb_n <= lb_n - 2'd1; end
                2'b11: begin if (lb_n == 2'd1) lb_d0 <= ep_rx_data; else begin lb_d0 <= lb_d1; lb_d1 <= ep_rx_data; end end
                default: ;
            endcase
        end
    end
    assign ep_tx_valid = lb_n != 2'd0;
    assign ep_tx_data  = lb_d0;
    assign ep_rx_ready = prbs_mode ? 1'b1 : lb_n != 2'd2;
`else
    assign ep_tx_valid = prbs_mode ? 1'b0 : ep_rx_valid;
    assign ep_tx_data  = ep_rx_data;
    assign ep_rx_ready = prbs_mode ? 1'b1 : ep_tx_ready;
`endif

`ifdef SLOGIC_LA
    // ---------------------------------------------------------------- logic analyzer (src/slogic32u3/la_s32.v)
    la_s32 u_la (.pclk(uclk), .prst(urst), .la_ch(la_ch), .vref_pwm(vref_pwm),
        .reg_wr(reg_wr), .reg_addr(reg_addr), .reg_wdata(reg_wdata), .reg_rdata(reg_rdata),
        .dw_valid(la_dw_valid), .dw_data(la_dw_data), .dw_ready(la_dw_ready),
        .dw_two(la_dw_two), .dw_hi(la_dw_hi), .dw_two_ok(epw_two_ok), .active(), .s_lock(), .srst()
`ifdef LA_DDR
        , .osc(osc), .ddr_addr(ddr_addr), .ddr_ba(ddr_ba), .ddr_cs_n(ddr_cs_n), .ddr_ras_n(ddr_ras_n), .ddr_cas_n(ddr_cas_n),
        .ddr_we_n(ddr_we_n), .ddr_ck(ddr_ck), .ddr_cke(ddr_cke), .ddr_odt(ddr_odt), .ddr_reset_n(ddr_reset_n),
        .ddr_dm(ddr_dm), .ddr_dq(ddr_dq), .ddr_dqs(ddr_dqs), .ddr_tie(ddr_tie)
`endif
        );
`endif
    // ---------------------------------------------------------------- statistics (pclk)
    reg [15:0] cnt_u0 = 16'd0, cnt_hp = 16'd0, cnt_reset = 16'd0, cnt_dpp_err = 16'd0, cnt_physt = 16'd0;
    reg [31:0] cnt_bytes = 32'd0;
    reg [1:0]  pma_s = 2'd0;
    reg [15:0] ts_err_acc = 16'd0;
    reg [4:0]  st_max = 5'd0, st_d = 5'd0;
    reg [31:0] st_seen = 32'd0;
    reg [79:0] st_trace = 80'd0;    // last 16 LTSSM states entered, newest in [4:0]
    reg [7:0]  cnt_trans = 8'd0;
    reg        elec_d = 1'b1;
    reg [15:0] cnt_lfps = 16'd0;    // RxElecIdle falling edges (LFPS bursts / data start)
    always @(posedge pclk) begin
        if (u0_entry) cnt_u0 <= cnt_u0 + 16'd1;
`ifdef GEN2_PHY
        // GEN2 status: hp = parser header packets seen, rst = of them with good CRC-16/CRC-5, dppErr = {link go_recovery[7:0], link commands[7:0]}
        if (g2_dbg_parser[2]) cnt_hp <= cnt_hp + 16'd1;
        if (g2_dbg_parser[1]) cnt_reset <= cnt_reset + 16'd1;
        if (g2_dbg_parser[0]) cnt_dpp_err[15:8] <= cnt_dpp_err[15:8] + 8'd1;
        if (g2_dbg_parser[3] && g2_dbg_lc == 11'h180) cnt_dpp_err[7:0] <= cnt_dpp_err[7:0] + 8'd1;   // LBAD received (our headers corrupted at the host)
`elsif DUAL_PHY
        // DUAL (pclk side): hp = headers the link accepted, rst = hot / warm resets, dppErr = {link go_recovery[7:0], LBAD received[7:0]}
        if (l_rx_hp_valid) cnt_hp <= cnt_hp + 16'd1;
        if (l_hot_reset || l_warm_reset) cnt_reset <= cnt_reset + 16'd1;
        if (g2_dbg_parser[0] && cnt_dpp_err[15:8] != 8'hFF) cnt_dpp_err[15:8] <= cnt_dpp_err[15:8] + 8'd1;
        if (g2_dbg_parser[3] && g2_dbg_lc == 11'h180 && cnt_dpp_err[7:0] != 8'hFF) cnt_dpp_err[7:0] <= cnt_dpp_err[7:0] + 8'd1;
`else
        if (rx_hp_valid) cnt_hp <= cnt_hp + 16'd1;
        if (hot_reset || warm_reset) cnt_reset <= cnt_reset + 16'd1;
        if (dpp_end && dpp_err) cnt_dpp_err <= cnt_dpp_err + 16'd1;
`endif
        if (phy_status) cnt_physt <= cnt_physt + 16'd1;
`ifdef GEN2_PHY
        // lane quality meter: {symbol errors in the last window of 65536 TS1/TS2 words, running word count};
        // a TS block is two words with 11 checked symbols, so the window holds 720896 symbols
        if (g2_ts_word) begin
            cnt_bytes[15:0] <= cnt_bytes[15:0] + 16'd1;
            if (cnt_bytes[15:0] == 16'hFFFF) begin cnt_bytes[31:16] <= ts_err_acc + {12'd0, g2_ts_err}; ts_err_acc <= 16'd0; end
            else if (ts_err_acc < 16'hFFF0) ts_err_acc <= ts_err_acc + {12'd0, g2_ts_err};
        end
`elsif DUAL_PHY
        // DUAL: Gen2 receive diagnostics instead of a byte count: {PHY RX bit-phase slips, overruns, pma_rx_lock now,
        // pma_rx_lock seen at 10 Gb/s, locked at 10 Gb/s seen, 10 Gb/s seen, clocks locked at 10 Gb/s (saturating)}
        cnt_bytes[31:20] <= {g2_slips, g2_overruns};
        pma_s <= {pma_s[0], g2_pma_lock};
        cnt_bytes[19] <= pma_s[1];
        if (g2_rate_now && pma_s[1]) cnt_bytes[18] <= 1'b1;
        if (g2_rate_now) cnt_bytes[16] <= 1'b1;
        if (g2_rate_now && g2_locked) begin
            cnt_bytes[17] <= 1'b1;
            if (cnt_bytes[15:0] != 16'hFFFF) cnt_bytes[15:0] <= cnt_bytes[15:0] + 16'd1;
        end
`else
        if (ep_rx_valid && ep_rx_ready) cnt_bytes <= cnt_bytes + 32'd1;
`endif
        if (ltssm_state > st_max) st_max <= ltssm_state;
        st_seen[ltssm_state] <= 1'b1;
        st_d <= ltssm_state;
        if (ltssm_state != st_d) begin st_trace <= {st_trace[74:0], ltssm_state}; cnt_trans <= cnt_trans + 8'd1; end
        elec_d <= rx_elecidle;
`ifdef DUAL_PHY
        // DUAL: error counters in place of the LFPS count (saturating): {link commands ignored (LCW pair not
        // identical / invalid) [15:13], header packets with a bad CRC-16 / CRC-5 [12:10], a receive block with a bad
        // header / control symbol in U0 seen [9], parser / DPP adapter queue overflow seen [8], ACK TPs with Retry
        // set received (the host found one of our DPs corrupt) [7:0]}
        if (g2_dbg_parser[6] && cnt_lfps[15:13] != 3'd7) cnt_lfps[15:13] <= cnt_lfps[15:13] + 3'd1;
        if (g2_dbg_parser[2] && !g2_dbg_parser[1] && cnt_lfps[12:10] != 3'd7) cnt_lfps[12:10] <= cnt_lfps[12:10] + 3'd1;
        if (g2_dbg_parser[7] && l_in_u0) cnt_lfps[9] <= 1'b1;
        if (g2_dbg_parser[4] || g2_dbg_parser[5]) cnt_lfps[8] <= 1'b1;
        // ACK TP (type 4, subtype 1) with RTY (DW1 bit 6), good CRC
        if (g2_dbg_rxhp[97] && g2_dbg_rxhp[96] && g2_dbg_rxhp[4:0] == 5'h04 && g2_dbg_rxhp[35:32] == 4'd1 && g2_dbg_rxhp[38]
            && cnt_lfps[7:0] != 8'hFF) cnt_lfps[7:0] <= cnt_lfps[7:0] + 8'd1;
`else
        if (elec_d && !rx_elecidle) cnt_lfps <= cnt_lfps + 16'd1;
`endif
    end

    reg [1:0] usb_dp_s = 2'd0, usb_dm_s = 2'd0;   // D+ / D- levels for the status word
    always @(posedge pclk) begin usb_dp_s <= {usb_dp_s[0], usb_dp}; usb_dm_s <= {usb_dm_s[0], usb_dm}; end
    // snapshot for the status register: refreshed every 1024 pclk, so the JTAG side (osc) sees a
    // value that stays put for ~8 us around its capture
    reg [9:0]  snap_div = 10'd0;
    // (bit positions below are those of the status register: live[0] lands on bit 44)
`ifdef GEN2_PHY
    // the first 8 link commands received after the latest U0 entry (bits [9:0] of each; LGOOD_n 0x00n, LCRD1_x 0x08x, LCRD2_x 0x084+x)
    reg [79:0] lc_log = 80'd0; reg [3:0] lc_n = 4'd0;
    always @(posedge pclk)
        if (u0_entry) begin lc_log <= 80'd0; lc_n <= 4'd0; end
        else if (g2_dbg_parser[3] && lc_n != 4'd8) begin lc_log[lc_n * 10 +: 10] <= g2_dbg_lc[9:0]; lc_n <= lc_n + 4'd1; end
`endif
`ifdef FMEAS
    // FMEAS: rising edges of CH0 / CH24 in 2^24 pclk cycles; pclk = 125 kHz * 2^24 / count (Pico PWM, crystal-timed)
    reg [2:0] fm0_s = 3'd0, fm8_s = 3'd0; reg [23:0] fm_gate = 24'd0;
    reg [15:0] fm0_n = 16'd0, fm8_n = 16'd0, fm0_f = 16'd0, fm8_f = 16'd0;
    always @(posedge pclk) begin
        fm0_s <= {fm0_s[1:0], fm_in[0]}; fm8_s <= {fm8_s[1:0], fm_in[1]}; fm_gate <= fm_gate + 24'd1;
        if (&fm_gate) begin fm0_f <= fm0_n; fm8_f <= fm8_n; fm0_n <= 16'd0; fm8_n <= 16'd0; end
        else begin if (fm0_s[1] && !fm0_s[2]) fm0_n <= fm0_n + 16'd1; if (fm8_s[1] && !fm8_s[2]) fm8_n <= fm8_n + 16'd1; end
    end
`endif
`ifdef SSC_MON
    // SSC_MON: pclk cycles per 256 oscillator cycles (~4.85 us), min / max over 65536 windows (~0.32 s), to see a
    // frequency modulation (spread spectrum) of the reference
    reg [7:0] sm_div = 8'd0; always @(posedge osc) sm_div <= sm_div + 8'd1;
    reg [2:0] sm_s = 3'd0; reg [11:0] sm_n = 12'd0; reg [15:0] sm_w = 16'd0;
    reg [2:0] st_s = 3'd0; reg [11:0] st_n = 12'd0, st_cnt = 12'd0; reg [15:0] st_seq = 16'd0; reg st_ev = 1'b0;
    reg [11:0] sm_min = 12'hFFF, sm_max = 12'd0, sm_minf = 12'd0, sm_maxf = 12'd0; reg sm_first = 1'b1;
`ifdef SSC_P9
    always @(posedge clk_p9) begin   // control: P9 (crystal-derived 60 MHz) counted the same way
`else
    always @(posedge pclk) begin
`endif
        sm_s <= {sm_s[1:0], sm_div[7]};
        st_s <= {st_s[1:0], sm_div[5]};    // trace windows: 32 oscillator cycles
        st_ev <= st_s[1] != st_s[2];
        if (st_s[1] != st_s[2]) begin st_cnt <= st_n; st_n <= 12'd1; st_seq <= st_seq + 16'd1; end else st_n <= st_n + 12'd1;
        if (sm_s[1] != sm_s[2]) begin
            sm_n <= 12'd1; sm_w <= sm_w + 16'd1;
            if (!sm_first) begin
                if (&sm_w) begin sm_minf <= sm_min; sm_maxf <= sm_max; sm_min <= 12'hFFF; sm_max <= 12'd0; end
                else begin if (sm_n < sm_min) sm_min <= sm_n; if (sm_n > sm_max) sm_max <= sm_n; end
            end
            sm_first <= 1'b0;
        end else sm_n <= sm_n + 12'd1;
    end
`endif
`ifdef CLK_HUNT
    // frequencies against the Pico PWM on CH24 (125 kHz, crystal): each clock / 64 counted in the oscillator domain
    // for 2048 PWM periods (16.384 ms): f = count * 64 / 16.384 ms = count * 3906.25 Hz
    wire [6:0] hc_clk; reg [5:0] hc_div [0:6];
    genvar gi;
    generate for (gi = 0; gi < 5; gi = gi + 1) begin : g_hunt
`ifdef CLK_HUNT_REF
        if (gi == 0) begin : g_ref assign hc_clk[0] = dbg_life_clk; end   // REFMON: the quad's reference clock output in slot 0
        else
`endif
        TLVDS_IBUF u_ib (.I(ch_p[gi]), .IB(ch_n[gi]), .O(hc_clk[gi]));
    end endgenerate
    assign hc_clk[5] = clk_p9h; assign hc_clk[6] = pclk;
    generate for (gi = 0; gi < 7; gi = gi + 1) begin : g_hdiv
        initial hc_div[gi] = 6'd0;
        always @(posedge hc_clk[gi]) hc_div[gi] <= hc_div[gi] + 6'd1;
    end endgenerate
    reg [2:0] hc_s [0:6]; reg [15:0] hc_n [0:6]; reg [15:0] hc_f [0:6];
    reg [2:0] hg_s = 3'd0; reg [10:0] hg_n = 11'd0;
    integer hi;
    always @(posedge osc) begin
        hg_s <= {hg_s[1:0], fm_in[1]};
        if (hg_s[1] && !hg_s[2]) hg_n <= hg_n + 11'd1;
        for (hi = 0; hi < 7; hi = hi + 1) begin
            hc_s[hi] <= {hc_s[hi][1:0], hc_div[hi][5]};
            if (hg_s[1] && !hg_s[2] && &hg_n) begin hc_f[hi] <= hc_n[hi]; hc_n[hi] <= 16'd0; end
            else if (hc_s[hi][1] && !hc_s[hi][2]) hc_n[hi] <= hc_n[hi] + 16'd1;
        end
    end
`endif
`ifdef NO_DEBUG
    // NO_DEBUG=1 (product build): only the basic fields, unregistered (quasi-static; the counters, the snapshot and the
    // state trace go; usb3_status.py shows zeros for the rest). [351:320]: the Gen1 Recovery counters (G1_UCLK, Gen1 on)
`ifdef G1_UCLK
    wire [31:0] nd_g1 = g2_gen1 ? g1x_dbg : 32'd0;
    wire [15:0] nd_g1b = g2_gen1 ? g1x_dbg2 : 16'd0;
`else
    wire [31:0] nd_g1 = 32'd0;
    wire [15:0] nd_g1b = 16'd0;
`endif
    wire [307:0] snap = {nd_g1, 80'd0, 32'd0, 32'd0, 16'd0, nd_g1b, 32'd0,   // [351:112] ([175:160]: the Gen1 credit wait diagnostics)
        2'd0, g2_diag, 10'd0,                                   // [111:96]
        8'd0, 1'b0, dev_address, 8'd0, 8'd0,                    // [95:64]
        3'd0, ltssm_state, 8'd0,                                // [63:48]
        dev_configured, link_configured, in_u0, prst};          // [47:44]
`else
    reg [307:0] snap = 308'd0;
    wire [307:0] live = {
`ifdef SSC_MON
        4'd0, sm_maxf, 4'd0, sm_minf,                           // [351:320] (SSC_MON: max / min pclk per 256 osc, half-window: per 128)
`elsif CLK_HUNT
        hc_f[6], hc_f[5],                                       // [351:320] (CLK_HUNT: pclk / P9)
`elsif FMEAS
        fm8_f, fm0_f,                                           // [351:320] (FMEAS: CH24 / CH0 edges per 2^24 pclk)
`elsif LFPS_DIAG
        ed_eih, ed_ei,                                          // [351:320] (LFPS diag: quad rxelecidle_o high / PHY RxElecIdle low cycles)
`elsif UPAR_DIAG
        df, lf,                                                 // [351:320] (upar diag: drp / life clock freq)
`elsif G1_UCLK
        g2_gen1 ? g1x_dbg : cnt_bytes,                          // [351:320] (G1_UCLK: the Gen1 core's Recovery diagnostics while it has the port)
`else
        cnt_bytes,                                              // [351:320]
`endif
`ifdef CLK_HUNT
        hc_f[4], hc_f[3], hc_f[2], hc_f[1], hc_f[0],            // [319:240] (CLK_HUNT: the five GCLK pairs)
`elsif GEN2_PHY
        lc_log,                                                 // [319:240] (GEN2: the first 8 link commands after the latest U0 entry)
`else
        st_trace,                                               // [319:240]
`endif
        st_seen,                                                // [239:208]
`ifdef TWO_LANES
        c_rdvld, c_ready, cnt_physt, c_rden, c_wren, cnt3_physt, cnt3_com, cnt3_dec, // [207:112] (lane 3: physt / com / dec in reset / hp / u0)
`elsif FORCE_DET
        c_rdvld, c_ready, cnt_physt, c_rden, c_wren, fd_det, fd_resp, fd_att,       // [207:112] (detect test: detected / answers / attempts in reset / hp / u0)
`elsif UPAR_DIAG
        c_rdvld, c_ready, cnt_physt, c_rden, c_wren, cnt_reset, cnt_hp, cnt_u0, // [207:112] (upar diag in lfps / dpp_err)
`elsif G1_UCLK
        cnt_lfps, cnt_physt, g2_gen1 ? g1x_dbg2 : cnt_dpp_err, cnt_reset, cnt_hp, cnt_u0, // [207:112] (G1_UCLK, Gen1 on: [175:160] its credit wait diagnostics)
`else
        cnt_lfps, cnt_physt, cnt_dpp_err, cnt_reset, cnt_hp, cnt_u0, // [207:112]
`endif
`ifdef TWO_LANES
        dbg_upar[5], dbg_upar[2], dbg3_lane_stat[3:0], dbg3_rx_lock, rx3_eidle, c_swren, // [111:96]
`elsif FORCE_DET
        dbg_upar[5], dbg_upar[2], 2'b0, fd_st, dbg_rxdet, fd_detrx, c_swren, // [111:96]
`elsif GEN2_PHY
        dbg_upar[5], dbg_upar[2], g2_diag, usb_dm_s[1], usb_dp_s[1], g2_dbg_link, // [111:96] (GEN2: [103:96] live Usb3Link state {cred2_rx, cred_rx, adv_rx, pending_on, retry, txb_cnt})
`elsif DUAL_PHY
        dbg_upar[5], dbg_upar[2], g2_diag, usb_dm_s[1], usb_dp_s[1], link_dbg, // [111:96] (DUAL: [103:96] live Usb3Link state {cred2_rx, cred_rx, adv_rx, pending_on, retry, txb_cnt})
`else
        dbg_upar[5], dbg_upar[2], g2_diag, usb_dm_s[1], usb_dp_s[1], c_swren, // [111:96] (upar diag: ready levels, GEN2 PHY sticky flags [109:106], D-/D+ levels [105:104], master writes)
`endif
        cnt_trans,                                              // [95:88]
        1'b0, dev_address,                                      // [87:80]
        dbg_cmu_ok, dbg_rx_lock, power_present, rx_elecidle, phy_status, rx_status, // [79:72]
        dbg_rstn, dbg_lane_stat[1:0], st_max,                   // [71:64]
        dbg_lane_stat[4:2], ltssm_state,                        // [63:56]
        dbg_lane_stat[5], power_down, tx_elecidle, tx_detectrx, rx_termination, rx_polarity, rx_valid, // [55:48]
        dev_configured, link_configured, in_u0, prst};          // [47:44]
    always @(posedge pclk) begin snap_div <= snap_div + 10'd1; if (&snap_div) snap <= live; end
`endif

    // pclk frequency: pclk / 16 edges per 2^22 osc cycles
    reg [3:0] pdiv = 4'd0 /* synthesis syn_preserve=1 */;
    always @(posedge pclk) pdiv <= pdiv + 4'd1;
    reg [2:0] pds = 3'd0; reg [21:0] gate = 22'd0; reg [19:0] pn = 20'd0, pf = 20'd0;
    always @(posedge osc) begin
        pds <= {pds[1:0], pdiv[3]}; gate <= gate + 22'd1;
        if (&gate) begin pf <= pn; pn <= 20'd0; end
        else if (pds[1] && !pds[2]) pn <= pn + 20'd1;
    end
    reg [31:0] up = 32'd0; reg [15:0] upl = 16'd0;
    always @(posedge osc) begin upl <= upl + 16'd1; if (&upl) up <= up + 32'd1; end
    reg [5:0] pads_s = 6'd0;
    always @(posedge osc) pads_s <= dbg_astat;   // lane analog status (Console: SerDes lane 2 debug)

`ifdef LFPS_DIAG
    // LFPS_DIAG=1: saturating counters of pclk cycles in which the receive indications were active
    // (PHY RxElecIdle low, quad rxelecidle_o high, rx_vld_out high, astat[0] / astat[5] high): 0 = never seen
    reg [10:0] ed_duty = 11'd0; reg [4:0] ed_s = 5'd0;   // (syn_preserve: GowinSynthesis merges same-shaped counters of other clocks into these)
    reg [15:0] ed_ei = 16'd0 /* synthesis syn_preserve=1 */, ed_eih = 16'd0 /* synthesis syn_preserve=1 */, ed_vld = 16'd0 /* synthesis syn_preserve=1 */, ed_a0 = 16'd0 /* synthesis syn_preserve=1 */, ed_a5 = 16'd0 /* synthesis syn_preserve=1 */;
    always @(posedge pclk) begin
        ed_s <= {dbg_astat[5], dbg_astat[0], dbg_ei[2], dbg_ei[0], !rx_elecidle};
        if (ed_s[0] && !(&ed_ei)) ed_ei <= ed_ei + 16'd1;
        if (ed_s[1] && !(&ed_eih)) ed_eih <= ed_eih + 16'd1;
        // ed_vld: duty of the quad signal detect (rxelecidle_o) in the last snapshot window, cycles high per 1024
        if (&snap_div) begin ed_vld <= {5'd0, ed_duty}; ed_duty <= 11'd0; end else if (ed_s[1]) ed_duty <= ed_duty + 11'd1;
        if (ed_s[3] && !(&ed_a0)) ed_a0 <= ed_a0 + 16'd1;
        if (ed_s[4] && !(&ed_a5)) ed_a5 <= ed_a5 + 16'd1;
    end
`endif
    // ---------------------------------------------------------------- receive-side counters (pclk)
    // K28.5 symbols (COM), decode errors (RxStatus 4) and disparity errors (RxStatus 7). (The
    // Polling-time statistics and the Polling.Config capture that found the bring-up problems were
    // removed again: the device sits at 83 % of the CLSs and the debug logic cost pclk timing.)
    reg [15:0] cnt_com = 16'd0, cnt_dec = 16'd0, cnt_disp = 16'd0;
    wire [3:0] com_k = {rx_k[3] && rx_data[31:24] == 8'hBC, rx_k[2] && rx_data[23:16] == 8'hBC,
                        rx_k[1] && rx_data[15:8] == 8'hBC, rx_k[0] && rx_data[7:0] == 8'hBC};
    always @(posedge pclk) begin
`ifdef GEN2_PHY
        cnt_com <= {7'd0, g2_lfps_mon[17:9]}; cnt_dec <= {7'd0, g2_lfps_mon[8:0]};
`else
        if (rx_valid && |com_k) cnt_com <= cnt_com + 16'd1;
        if (rx_status == 3'd4) cnt_dec <= cnt_dec + 16'd1;
`endif
        if (rx_status == 3'd7) cnt_disp <= cnt_disp + 16'd1;
    end

    // [15:0] magic, [16] ref_lock, [17] phy_resetn, [23:18] USB 2.0 pads {cdn, cdp, tdn, tdp, dxn, dxp},
    // [43:24] pclk / 16 edges per 2^22 osc, [351:44] pclk snapshot, [383:352] uptime (2^16 osc),
    // [399:384] COM count, [415:400] decode errors, [431:416] disparity errors (pclk, sampled as is)
`ifdef LFPS_DIAG
    wire [431:0] cap = {ed_a5, ed_a0, ed_vld, up, snap, pf, pads_s, phy_resetn, ref_lock, 16'h5B31};
`elsif NO_DEBUG
    wire [431:0] cap = {48'd0, up, snap, pf, pads_s, phy_resetn, ref_lock, 16'h5B31};
`else
    wire [431:0] cap = {cnt_disp, cnt_dec, cnt_com, up, snap, pf, pads_s, phy_resetn, ref_lock, 16'h5B31};
`endif
    // ---------------------------------------------------------------- packet trace (ER2)
    // header handshakes as the trace / header log see them: in DUAL builds the device side (rx_hp_*, tx_hp_*) runs
    // on uclk, so the pclk-side logs take the link side of Usb3ProtoCdc instead (sampling uclk pulses at pclk tore
    // the entries and doubled / dropped headers)
`ifdef DUAL_PHY
    wire        t_rx_hp_valid = l_rx_hp_valid;      wire [95:0] t_rx_hp_hdr = l_rx_hp_hdr;
    wire        t_tx_hp_valid = l_tx_hp_valid && l_tx_hp_ready; wire [95:0] t_tx_hp_hdr = l_tx_hp_hdr;
`else
    wire        t_rx_hp_valid = rx_hp_valid;        wire [95:0] t_rx_hp_hdr = rx_hp_hdr;
    wire        t_tx_hp_valid = tx_hp_valid && tx_hp_ready; wire [95:0] t_tx_hp_hdr = tx_hp_hdr;
`endif
    // 1024 pclk words of {RxStatus, RxValid, RxDataK, RxData, TxDataK, TxData} in a ring that runs
    // until a trigger, then 'post' more words and frozen; the write pointer is then the oldest entry.
    // Trigger modes (ER2 write with bit 30 = re-arm, bits 29:28 = mode; default mode 1 after reset):
    //   0: the header after the first data packet header in U0 (a SETUP's next stage), 768 after it
    //   1: U0 -> Recovery.Active, 256 after it (768 words of U0 traffic before the link dropped)
    //   2: a data packet payload with a bad CRC-32 / framing (Usb3Top o_dpp_err), 256 after it
    //   3: Usb3Device o_dbg_event (an EP1 IN ACK ignored / with Retry, a response lost), 256 after
    //      it; the header log then runs as a ring of EP1 IN headers only and stops 64 entries after it
    wire        w2; wire [30:0] w2_data;
    reg  [1:0]  tmode = 2'd1;              // default after configuration: mode 2 (GEN2: the first U0 entry from Polling is captured without arming)
    reg         rearm_t = 1'b0;            // osc toggle -> pclk
    reg         tsel = 1'b0;               // bit 26 (GEN2): read the transmit-stream buffer instead of the receive one (both are always logged)
    //                                       bit 25: select only (no re-arm)
    reg  [3:0]  tnth = 4'd0;               // bits 23:20 on arming: mode 0 triggers on the (tnth+1)-th addressed SETUP
`ifdef DUAL_PHY
`ifndef HOST_ANY
    // DUAL: ER2 write with bit 30 = 0, bit 27 = 0, bit 26 = 1, [25:24] = 0: run-time diagnostics [4:0] (usb3_drp.py --diag;
    // [0] LFPS bypass for a SerDes loopback at 10 Gb/s, [1] a far-end receiver assumed after 200 us, [2] / [3] the Gen2
    // block header bit order / 80-bit word layout of usb3_dualphy.v inverted, [4] raw 10 Gb/s receive words in the trace,
    // [5] PHY held at 10 Gb/s, [6] lane resets held, [7] Gen2 CREDIT_HP_TIMER timeouts ignored, [8] Type 1 sent without credits, [9] Gen1 only)
    reg  [9:0]  diag_o = 10'd0;
    always @(posedge osc) if (w2 && !w2_data[30] && !w2_data[27] && w2_data[26] && w2_data[25:24] == 2'd0) diag_o <= w2_data[9:0];
    reg  [9:0]  diag_p0 = 10'd0, diag_p1 = 10'd0;   // (quasi-static: set while the link is down)
    always @(posedge pclk) begin diag_p0 <= diag_o; diag_p1 <= diag_p0; end
    assign g2_diag_ctl = diag_p1;
`else
    assign g2_diag_ctl = 10'd0;
`endif
`endif
    always @(posedge osc) if (w2 && w2_data[30]) begin tsel <= w2_data[26]; if (!w2_data[25]) begin tmode <= w2_data[29:28]; tnth <= w2_data[23:20]; rearm_t <= ~rearm_t; end end
    reg  [2:0]  rearm_s = 3'd0;
    always @(posedge pclk) rearm_s <= {rearm_s[1:0], rearm_t};
    wire        rearm = rearm_s[2] != rearm_s[1];
    reg  [1:0]  tmode_p = 2'd1;
    reg         dph_seen = 1'b0;
    reg  [4:0]  st_q = 5'd0;
    always @(posedge pclk) begin
        st_q <= ltssm_state;
        if (rearm) begin dph_seen <= 1'b0; tmode_p <= tmode; end
        else if (t_rx_hp_valid && t_rx_hp_hdr[4:0] == 5'h08) dph_seen <= 1'b1;
    end
`ifdef GEN2_PHY
    // GEN2 builds: mode 3 triggers on the first control block received in Polling.Active (after the receive polarity
    // has settled: the partner's TS1 as this PHY presents them, for a symbol error check of the lane)
    // GEN2 mode 3: the first data block received in Polling.Config / Polling.Idle (the partner's idle: 511 words before, 511 after)
    reg [4:0] st_prev_t = 5'd0;
    always @(posedge pclk) st_prev_t <= ltssm_state;
    wire t_ev3 = ltssm_state == 5'd10 && st_prev_t != 5'd10;   // Polling.Idle entry (511 before / 511 after)
`elsif SLOGIC32U3
    reg [4:0] st_prev_t = 5'd0;
    always @(posedge pclk) st_prev_t <= ltssm_state;
`ifdef DUAL_PHY
    // DUAL: mode 3 = the first U0 -> Recovery.Active after a U0 entry from Polling (the header log as a ring of all
    // headers and link events, frozen 64 entries later)
    reg  t3_fresh = 1'b0;
    always @(posedge pclk)
        if (st_prev_t == 5'd10 && ltssm_state == 5'd11) t3_fresh <= 1'b1;
        else if (st_prev_t == 5'd11 && ltssm_state == 5'd14) t3_fresh <= 1'b0;
    wire t_ev3 = t3_fresh && st_prev_t == 5'd11 && ltssm_state == 5'd14;
`else
    // SLogic32U3 bring-up: mode 3 = Polling.Active -> Polling.Configuration (256 words before, 767 after)
    wire t_ev3 = st_prev_t != 5'd9 && ltssm_state == 5'd9;
`endif
`else
    wire t_ev3 = dbg_event;
`endif
`ifdef GEN2_PHY
    // GEN2 mode 2: U0 entry from Polling (not from Recovery): the first 1022 words of U0 (the LFPS log of earlier builds is gone)
    reg from_rec_p = 1'b0;   // Recovery seen since the last Rx.Detect / Polling state
    always @(posedge pclk)
        if (ltssm_state <= 5'd10 || (ltssm_state >= 5'd19 && ltssm_state <= 5'd21)) from_rec_p <= 1'b0;
        else if (ltssm_state >= 5'd14 && ltssm_state <= 5'd16) from_rec_p <= 1'b1;
    wire t_ev2 = ltssm_state == 5'd11 && st_prev_t == 5'd16;    // U0 entry from Recovery.Idle (256 before / 767 after: both advertisements; was: Polling.Config entry)
`elsif DUAL_PHY
    // DUAL: mode 2 = the first DP header received since arming (any address: SETUP to address 0 and our ACK),
    // or with --nth 16 the U0 entry from Polling (our Port Capability / Configuration Response LMPs); 256 before,
    // 767 after. At 10 Gb/s the trace then logs the Gen2 transmit stream (scrambled 128b/132b words).
    reg  t2_dp_seen = 1'b0;
    always @(posedge pclk) if (rearm) t2_dp_seen <= 1'b0; else if (t_rx_hp_valid && t_rx_hp_hdr[4:0] == 5'h08) t2_dp_seen <= 1'b1;
    wire t_ev2 = tnth == 4'd15 ? (st_prev_t == 5'd10 && ltssm_state == 5'd11)
                               : (t_rx_hp_valid && t_rx_hp_hdr[4:0] == 5'h08 && !t2_dp_seen);
`else
    wire t_ev2 = dpp_err;
`endif
`ifdef GEN2_PHY
    // GEN2 mode 1: the first block with an invalid sync header in U0 (the receive stream turned to garbage
    // about 15 us into U0 in r41; 511 words before, 511 after)
    wire t_ev1 = tx_hp_valid && tx_hp_ready && tx_dpp && tx_dpp_len > 11'd8;   // mode 1: a DP of ours with a multi-word payload (was: the first bad sync header in U0)
`else
    wire t_ev1 = t_ev3;
`endif
    // mode 0: the (tnth+1)-th DP header (SETUP) to a non-zero address since arming (usb3_trace.py --nth; the
    // control transfer the host abandoned in r55 was the 4th; 256 before / 767 after)
    wire   setup_addr = t_rx_hp_valid && t_rx_hp_hdr[4:0] == 5'h08 && t_rx_hp_hdr[31:25] != 7'd0;
    reg  [3:0] setup_cnt = 4'd0;
    always @(posedge pclk) if (rearm) setup_cnt <= 4'd0; else if (setup_addr && setup_cnt != 4'd15) setup_cnt <= setup_cnt + 4'd1;
    wire t_ev = tmode_p == 2'd0 ? (setup_addr && setup_cnt == tnth) :
                tmode_p == 2'd2 ? t_ev2 :
                tmode_p == 2'd1 ? t_ev1 :
                                  t_ev3;
`ifdef GEN2_PHY
    wire [9:0] t_post = tmode_p == 2'd0 ? 10'd767 : tmode_p == 2'd3 ? 10'd511 : tmode_p == 2'd2 ? 10'd767 : 10'd511;   // mode 3: mostly the partner's TS1 after Polling.Active entry; mode 2: U0 from its entry
`else
`ifdef SLOGIC32U3
    wire [9:0] t_post = tmode_p == 2'd0 || tmode_p == 2'd3 || tmode_p == 2'd2 ? 10'd767 : 10'd255;
`else
    wire [9:0] t_post = tmode_p == 2'd0 ? 10'd767 : 10'd255;
`endif
`endif
`ifdef DUAL_PHY
    reg  [80:0] tbuf [0:1023];      // DUAL: raw 10 Gb/s receive words {valid, bits [79:0]} with g2_diag_ctl[4]
    reg         raw_rq = 1'b0;
    always @(posedge pclk) raw_rq <= g2_rate_now;
    wire        t_raw = g2_rate_now && !raw_rq;   // raw mode: the trigger is the change to 10 Gb/s (256 words before, 767 after)
`else
    reg  [75:0] tbuf [0:1023];
`endif
    reg  [69:0] tbuf_tx [0:1023];   // GEN2: {TxDataValid, TxStartBlock, TxSyncHead, TxData[63:0]} logged alongside
    reg  [9:0]  twp = 10'd0, tpost = 10'd0;
    reg         ttrig = 1'b0, tfull = 1'b0;
    always @(posedge pclk) begin
        if (rearm) begin ttrig <= 1'b0; tfull <= 1'b0; tpost <= 10'd0; end
        else if (!tfull) begin
`ifdef GEN2_PHY
            // GEN2: {RxStatus, RxDataValid, RxStartBlock, RxSyncHead, RxElecIdle, TxDataValid, TxStartBlock, RxData[63:0]};
            // trigger mode 2 instead logs LFPS bursts as they end: {ltssm_state, low_t, period_t (100 ns ticks), pclk timestamp}
            tbuf[twp]    <= {rx_status, rx_valid, g2_rx_startblock, g2_rx_synchead, rx_elecidle, g2_tx_datavalid, g2_tx_startblock, g2_rx_data};
            tbuf_tx[twp] <= {g2_tx_datavalid, g2_tx_startblock, g2_tx_synchead, g2_tx_data};
            twp <= twp + 10'd1;
            if (ttrig) begin tpost <= tpost + 10'd1; if (tpost == t_post) tfull <= 1'b1; end
            if (!ttrig && t_ev) ttrig <= 1'b1;   // (the trigger is a one-clock event, not tied to a logged entry)
`else
`ifdef SSC_MON
            // SSC_MON: one entry per 32-oscillator-cycle window, tx_data = {window number, 4'd0, pclk cycles in it}
            if (st_ev) begin
                tbuf[twp] <= {3'd0, 1'b1, 4'd0, 32'd0, 4'd0, st_seq, 4'd0, st_cnt};
                twp <= twp + 10'd1;
                if (ttrig) begin tpost <= tpost + 10'd1; if (tpost == t_post) tfull <= 1'b1; end
                else ttrig <= 1'b1;
            end
`else
`ifdef DUAL_PHY
            // mode 2 at 10 Gb/s: the Gen2 transmit words in the layout usb3_trace.py --gen2 reads as a receive stream
            // ({valid, startblock, synchead} at [72:67], again at [65:64])
`ifndef NO_TRACE   // NO_TRACE=1: no trace at all (area and the trigger's pclk paths; ER2 reads give 0)
            tbuf[twp] <= g2_diag_ctl[4] ? {rx_valid, g2_rx_hi, g2_rx_data} :
                         (tmode_p == 2'd2 && g2_rate_now) ? {8'd0, g2_tx_datavalid, g2_tx_startblock, g2_tx_synchead, 1'b0, g2_tx_datavalid, g2_tx_startblock, g2_tx_data} :
                         {5'd0, rx_status, rx_valid, rx_k, rx_data, tx_k, tx_data};
            twp <= twp + 10'd1;
            if (ttrig) begin tpost <= tpost + 10'd1; if (tpost == (g2_diag_ctl[4] ? 10'd767 : t_post)) tfull <= 1'b1; end
            else if (g2_diag_ctl[4] ? (g2_diag_ctl[5] ? rx_valid : t_raw) : t_ev) ttrig <= 1'b1;   // (held at 10 Gb/s: the first word received)
`endif
`else
            tbuf[twp] <= {rx_status, rx_valid, rx_k, rx_data, tx_k, tx_data};
            twp <= twp + 10'd1;
            if (ttrig) begin tpost <= tpost + 10'd1; if (tpost == t_post) tfull <= 1'b1; end
            else if (t_ev) ttrig <= 1'b1;
`endif
`endif
`endif
        end
    end
    // header log: every header packet received (rx_hp_valid) or handed to the link for
    // transmission, from the first U0 entry: 128 entries of {dir (1 = tx), 24-bit pclk timestamp
    // (wraps every 134 ms), header DW2..DW0}, then frozen
    reg  [120:0] hlog [0:127];
    reg  [7:0]   hwp = 8'd0;
    reg  [23:0]  hts = 24'd0;
    reg          hrun = 1'b0, hwrap = 1'b0, htrig = 1'b0, hfrz = 1'b0;
    reg  [6:0]   hpost = 7'd0;
    wire         hring = tmode_p == 2'd3;     // ring mode: frozen 64 entries after the trigger
`ifdef DUAL_PHY
    wire         dbg_strobe_t = 1'b0;         // (uclk)
`else
    wire         dbg_strobe_t = dbg_strobe;
`endif
    // ITPs (every 125 us) are not logged; in ring mode only EP1 IN traffic (DW1 direction 1, endpoint 1)
`ifdef DUAL_PHY
    wire         hin_rx = 1'b1;   // DUAL: the ring logs every header (mode 3 = U0 -> Recovery, see t_ev3)
    wire         hin_tx = 1'b1;
`else
    wire         hin_rx = t_rx_hp_hdr[39] && t_rx_hp_hdr[43:40] == 4'd1;
    wire         hin_tx = t_tx_hp_hdr[39] && t_tx_hp_hdr[43:40] == 4'd1;
`endif
`ifdef DUAL_PHY
    // DUAL ring mode (mode 3): the parser's / framer's header packets (LMPs, retransmissions and headers the link
    // drops included; ITPs left out) and link events, all through one register stage (timing): entries of type
    // 1Bh (go_recovery, DW1 = cause, Usb3Link o_dbg_rec), 1Ch (a header with a bad CRC, DW1 = its DW0),
    // 1Dh (a link command other than LUP / LDN, DW1 = word, bit 16 = transmitted), 1Eh (LTSSM state, DW1).
    // Transmitted LGOOD_n / LCRD1_x are left out (the answers to the ITPs every 125 us would fill the ring).
    reg          hr_rxv = 1'b0, hr_rxok = 1'b0, hr_txv = 1'b0, hr_lcv = 1'b0;
    reg  [95:0]  hr_rxh = 96'd0, hr_txh = 96'd0;
    reg  [3:0]   hr_rec = 4'd0;
    reg  [11:0]  hr_tlc = 12'd0;
    reg  [10:0]  hr_lc = 11'd0;
    reg  [4:0]   hr_st = 5'd0, hx_st = 5'd0;
    always @(posedge pclk) begin
        hr_rxv <= g2_dbg_rxhp[97]; hr_rxok <= g2_dbg_rxhp[96]; hr_rxh <= g2_dbg_rxhp[95:0];
        hr_txv <= g2_dbg_txhp[96]; hr_txh <= g2_dbg_txhp[95:0];
        hr_rec <= g2_rec_why; hr_tlc <= g2_dbg_txlc; hr_lcv <= g2_dbg_parser[3]; hr_lc <= g2_dbg_lc;
        hr_st <= ltssm_state; hx_st <= hr_st;
    end
    wire         hev_rx = hring ? hr_rxv && hr_rxok && hr_rxh[4:0] != 5'h0C : t_rx_hp_valid && t_rx_hp_hdr[4:0] != 5'h0C;
    wire         hev_tx = hring ? hr_txv : t_tx_hp_valid;
    wire [95:0]  hev_rxh = hring ? hr_rxh : t_rx_hp_hdr;
    wire [95:0]  hev_txh = hring ? hr_txh : t_tx_hp_hdr;
    wire         hx_rec = hr_rec != 4'd0;
    wire         hx_stc = hr_st != hx_st;
    wire         hx_crc = hr_rxv && !hr_rxok;
    wire         hx_lc  = hr_lcv && hr_lc != 11'h400 && hr_lc != 11'h580;
    wire         hx_tlc = hr_tlc[11] && hr_tlc[10:0] != 11'h400 && hr_tlc[10:0] != 11'h580 &&
                          hr_tlc[10:4] != 7'h00 && hr_tlc[10:2] != 9'h020;
    wire         hx_v   = hring && (hx_rec || hx_stc || hx_crc || hx_lc || hx_tlc);
    wire [95:0]  hx_e   = hx_rec ? {32'd0, 28'd0, hr_rec, 32'h1B} : hx_stc ? {32'd0, 27'd0, hr_st, 32'h1E} :
                          hx_crc ? {32'd0, hr_rxh[31:0], 32'h1C} : hx_lc ? {32'd0, 21'd0, hr_lc, 32'h1D} : {32'd0, 15'd0, 1'b1, 5'd0, hr_tlc[10:0], 32'h1D};
`else
    wire         hev_rx = t_rx_hp_valid && t_rx_hp_hdr[4:0] != 5'h0C && (!hring || hin_rx);
    wire         hev_tx = t_tx_hp_valid && (!hring || hin_tx);
    wire [95:0]  hev_rxh = t_rx_hp_hdr;
    wire [95:0]  hev_txh = t_tx_hp_hdr;
    wire         hx_v   = 1'b0;
    wire [95:0]  hx_e   = 96'd0;
`endif
`ifndef NO_TRACE   // (NO_TRACE=1: the header log too, its counters included)
    always @(posedge pclk) begin
        hts <= hts + 24'd1;
        if (in_u0) hrun <= 1'b1;
        if (rearm) begin hwp <= 8'd0; hrun <= in_u0; hwrap <= 1'b0; htrig <= 1'b0; hfrz <= 1'b0; hpost <= 7'd0; end
        else begin
            if (hring && t_ev) htrig <= 1'b1;
            // ring mode also logs Usb3Device's EP1 IN state at every ACK it handles / packet it issues:
            // an entry of type 5'h1F with the state in DW1
            if (hrun && !hfrz && (hring || !hwp[7]) && (hev_rx || hev_tx || (hring && dbg_strobe_t) || hx_v)) begin
                hlog[hwp[6:0]] <= hev_rx ? {1'b0, hts, hev_rxh} : hev_tx ? {1'b1, hts, hev_txh} :
                                  (hring && dbg_strobe_t) ? {1'b1, hts, dbg_state, 32'h1F} : {1'b0, hts, hx_e};
                hwp <= {1'b0, hwp[6:0] + 7'd1} | {hring ? 1'b0 : hwp[6:0] == 7'd127, 7'd0};
                if (hring && hwp[6:0] == 7'd127) hwrap <= 1'b1;
                if (hring && htrig) begin hpost <= hpost + 7'd1; if (hpost == 7'd63) hfrz <= 1'b1; end
            end
        end
    end
`endif
    reg  [10:0] tidx = 11'd0;          // [10] = 1: header log entry tidx[6:0], else trace entry
    reg  [120:0] tq = 121'd0;
    reg  [10:0] tq_idx = 11'd0;
    // ---------------------------------------------------------------- SerDes register channel (GEN2 builds)
    // ER2 writes with bit 30 = 0 and bit 27 = 1 are register commands: [26:25] 0 = address [23:0],
    // 1 = write data [15:0], 2 = write data [31:16] and issue the write, 3 = issue a read.
    // Index 0x7F8..0x7FF of the entry field shows {done count [7:0], timeout, read data [31:0]} instead of a header.
    reg         xreq_t = 1'b0, xreq_wr = 1'b0;         // osc toggle -> xdrp_clk
    reg  [2:0]  xreq_s = 3'd0; reg xack = 1'b0;
    reg  [15:0] xtmo = 16'd0; reg xbusy = 1'b0;
    reg         xdone_t = 1'b0; reg [31:0] xrdata = 32'd0; reg xtimeout = 1'b0;
    reg  [2:0]  xdone_s = 3'd0; reg [7:0] xdone_cnt = 8'd0; reg [31:0] xrdata_o = 32'd0; reg xtimeout_o = 1'b0;
    wire        xcmd = w2 && !w2_data[30] && w2_data[27];
    always @(posedge osc) begin
        if (xcmd) case (w2_data[26:25])
            2'd0: xdrp_addr <= w2_data[23:0];
            2'd1: xdrp_wdata[15:0] <= w2_data[15:0];
            2'd2: begin xdrp_wdata[31:16] <= w2_data[15:0]; xreq_wr <= 1'b1; xreq_t <= ~xreq_t; end
            2'd3: begin xreq_wr <= 1'b0; xreq_t <= ~xreq_t; end
        endcase
        xdone_s <= {xdone_s[1:0], xdone_t};
        if (xdone_s[2] != xdone_s[1]) begin xdone_cnt <= xdone_cnt + 8'd1; xrdata_o <= xrdata; xtimeout_o <= xtimeout; end
    end
    always @(posedge xdrp_clk) begin
        xreq_s <= {xreq_s[1:0], xreq_t};
        if (xbusy) begin
            xtmo <= xtmo + 16'd1;
            if ((xdrp_wren && xdrp_ready) || (xdrp_rden && xdrp_rdvld) || (&xtmo)) begin
                xdrp_wren <= 1'b0; xdrp_rden <= 1'b0; xbusy <= 1'b0; xdone_t <= ~xdone_t;
                xrdata <= xdrp_rdata; xtimeout <= &xtmo;
            end
        end else if (xreq_s[2] != xack) begin
            xack <= xreq_s[2]; xbusy <= 1'b1; xtmo <= 16'd0;
            xdrp_wren <= xreq_wr; xdrp_rden <= !xreq_wr;
        end
    end
    wire [69:0] txe = tbuf_tx[tidx[9:0]];
    always @(posedge osc) begin
        if (w2 && !w2_data[30] && !w2_data[27] && !w2_data[26]) tidx <= w2_data[10:0];
        // transmit-stream view in the receive field positions: {3'b0, TxDataValid, TxStartBlock, TxSyncHead, 1'b0, TxDataValid, TxStartBlock, TxData}
        tq <= tidx[10] ? (
`ifdef HOST_MODE
                          tidx[9:3] == 7'h7E ? h_status : tidx[9] && !(&tidx[9:7]) ? {57'd0, hb_odd, hb_even} :   // 0x7F0 host status, 0x600..0x77F buffer word pairs
`endif
`ifdef NO_DEBUG
                          &tidx[9:7] ? {80'd0, xdone_cnt, xtimeout_o, xrdata_o} : 121'd0) : 121'd0;   // (NO_DEBUG: the register channel only)
`else
                          &tidx[9:7] ? {80'd0, xdone_cnt, xtimeout_o, xrdata_o} : hlog[tidx[6:0]]) :
              tsel     ? {45'd0, 3'd0, txe[69], txe[68], txe[67:64], 1'b0, txe[69], txe[68], txe[63:0]} : {45'd0, tbuf[tidx[9:0]]};   // static once full
`endif
        tq_idx <= tidx;
    end
    // ER2 (192 bits): [15:0] magic 0x5B33, [16] triggered, [17] full, [27:18] trace write pointer,
    // [38:28] index shown, [159:39] entry, [167:160] header log write pointer / count (128 = full),
    // [169:168] trigger mode, [170] header log wrapped (ring mode: oldest = pointer), [171] header log frozen
    wire [191:0] cap2 = {20'd0, hfrz, hwrap, tmode_p, hwp, tq, tq_idx, twp, tfull, ttrig, 16'h5B33};

    jtag_status #(.L(432), .L2(192)) u_jtag (.tck_pad_i(tck_pad_i), .tms_pad_i(tms_pad_i), .tdi_pad_i(tdi_pad_i),
        .tdo_pad_o(tdo_pad_o), .osc(osc), .cap(cap), .cap2(cap2), .o_w2(w2), .o_w2_data(w2_data)
`ifdef DBG_PINS
        , .o_seen(jtag_seen)
`endif
    );


    // ---------------------------------------------------------------- UART status line once per second
    // "U3 st=<ltssm> max=<st_max> u0=<cnt_u0> hp=<cnt_hp> rst=<cnt_reset> cfg=<link,dev>\r\n"
`ifdef NO_DEBUG
    assign uart_tx = 1'b1;   // (NO_DEBUG: no UART status line)
`else
    wire tx_ready;
    reg  utx_valid = 0;
    reg  [7:0] utx_data = 0;
    uart_tx #(.NUMBER_OF_BITS(8), .BAUD_DIVIDER(434)) u_uart (
        .clock(sys_clk), .reset(rst), .data_valid(utx_valid), .data_ready(tx_ready), .data_bits(utx_data), .tx(uart_tx));
    reg [25:0] sec_cnt = 0; reg gate_t = 0;
    always @(posedge sys_clk) begin
        if (sec_cnt == 26'd49_999_999) begin sec_cnt <= 0; gate_t <= ~gate_t; end
        else sec_cnt <= sec_cnt + 1;
    end
    function [7:0] hexc(input [3:0] v); hexc = v < 10 ? "0" + v : "A" + v - 10; endfunction
    reg [5:0] mpos = 6'd63;
    reg [63:0] usnap = 0;
    reg [7:0] mchar;
    always @(*) begin
        case (mpos)
            0: mchar = "U"; 1: mchar = "3"; 2: mchar = " "; 3: mchar = "s"; 4: mchar = "t"; 5: mchar = "=";
            6: mchar = hexc(usnap[7:4]); 7: mchar = hexc(usnap[3:0]); 8: mchar = " "; 9: mchar = "m"; 10: mchar = "x"; 11: mchar = "=";
            12: mchar = hexc(usnap[15:12]); 13: mchar = hexc(usnap[11:8]); 14: mchar = " "; 15: mchar = "u"; 16: mchar = "0"; 17: mchar = "=";
            18: mchar = hexc(usnap[31:28]); 19: mchar = hexc(usnap[27:24]); 20: mchar = hexc(usnap[23:20]); 21: mchar = hexc(usnap[19:16]);
            22: mchar = " "; 23: mchar = "h"; 24: mchar = "p"; 25: mchar = "=";
            26: mchar = hexc(usnap[47:44]); 27: mchar = hexc(usnap[43:40]); 28: mchar = hexc(usnap[39:36]); 29: mchar = hexc(usnap[35:32]);
            30: mchar = " "; 31: mchar = "r"; 32: mchar = "s"; 33: mchar = "t"; 34: mchar = "=";
            35: mchar = hexc(usnap[55:52]); 36: mchar = hexc(usnap[51:48]);
            37: mchar = " "; 38: mchar = "c"; 39: mchar = "f"; 40: mchar = "g"; 41: mchar = "=";
            42: mchar = "0" + usnap[57]; 43: mchar = "0" + usnap[56];
            44: mchar = "\r"; 45: mchar = "\n";
            default: mchar = " ";
        endcase
    end
    reg gate_q = 0;
    always @(posedge sys_clk) begin
        gate_q <= gate_t;
        if (utx_valid && tx_ready) begin utx_valid <= 0; mpos <= mpos + 1; end
        else if (mpos < 46 && !utx_valid) begin utx_data <= mchar; utx_valid <= 1; end
        if (gate_q != gate_t && mpos >= 46) begin
            usnap <= {6'b0, link_configured, dev_configured, 4'h0, cnt_reset[11:0], cnt_hp, cnt_u0, 3'b0, st_max, 3'b0, ltssm_state};
            mpos <= 0;
        end
    end
`endif
endmodule
`default_nettype wire
