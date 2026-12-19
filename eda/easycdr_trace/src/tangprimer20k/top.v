// EasyCDR trace-link TX-only design for Tang Primer 20K (GW2A-18C, Dock).
//
// Same structure as the Tang Nano 9K transmitter (src/tangnano9k_pmod/top.v):
// a demo trace source -> easycdr_trace_tx -> OSER10 -> emulated LVDS, with the
// 2Mbps Manchester reverse control channel. Groundwork for the riscv-veryl CPU
// trace (riscv-veryl runs on the same board), which reuses this clocking and pinout.
//
//   line rate : 27MHz x 37/2 x 2 = 999Mbps (-1000ppm vs the host's 1Gbps
//               setting), or RATE=742M5: 27MHz x 55/4 x 2 = 742.5Mbps
//   TX clocks : rPLL 499.5MHz (371.25MHz) serializer + CLKDIV /5 parallel
//   TX pins   : Dock pmod1 pins 2/8 = ExtEasyCDR lane L1 (IOR17 true pair,
//               A pad = pin 2 = L1_P, so no polarity inversion). A Type-C
//               cable's TX2<->RX2 cross delivers it to the host's lane L0.
//   control   : pmod1 pins 1/7 = lane L0 (IOR24, A pad = L0_N -> inverted)
//
// No reset button: power-on reset (configuration init) + PLL lock; the host's
// soft reset over the control channel restarts the trace. Button T10 is the
// demo trace input next to an 8-bit counter on the 27MHz crystal.
module top(
    input  wire clk_in,      // 27MHz crystal (H11)
    input  wire trace_btn_n, // Dock button T10, active low - demo trace input
    output wire o_serial_p,  // pmod1 pin 2 (lane L1_P, R11)
    output wire o_serial_n,  // pmod1 pin 8 (lane L1_N, T12)
    input  wire i_ctrl_p,    // pmod1 pin 7 (A pad = lane L0_N, T11) - reverse control channel
    input  wire i_ctrl_n,    // pmod1 pin 1 (lane L0_P, P11)
    output wire led_lock_n,  // PLL locked (LED, active low)
    output wire led_beat_n   // heartbeat from the demo counter
    );

`ifndef TRACE_MAP_WIDTH
`define TRACE_MAP_WIDTH 16
`endif
`ifndef TRACE_MAP_HASH
`define TRACE_MAP_HASH 32'h0
`endif
    // width and signal-map hash come from maps/*.map via host/tracemap.py
    // (project.tcl writes the defines): make TRACE_MAP=maps/x.map, or
    // TRACE_WIDTH=32 for an anonymous map
    localparam TRACE_WIDTH = `TRACE_MAP_WIDTH;
    localparam [31:0] CFG_HASH = `TRACE_MAP_HASH;
`ifdef RATE_742M5
    localparam CTRL_BIT_CYCLES = 37;         // 74.25MHz / 37 = 2.007Mbps Manchester (+0.34%)
    localparam PULSE_HALF_MIN = 1114, PULSE_HALF_MAX = 2228;   // 15..30us at 74.25MHz
`else
    localparam CTRL_BIT_CYCLES = 50;         // 99.9MHz / 50 = 1.998Mbps
    localparam PULSE_HALF_MIN = 1500, PULSE_HALF_MAX = 3000;
`endif

    //------------------------------------------------------------------
    // TX clocking: 499.5MHz + /5 = 99.9MHz
    //------------------------------------------------------------------
    wire pll_lock;
    wire txclk_ser;   // 499.5MHz
    wire txclk_par;   // 99.9MHz

`ifdef RATE_742M5
    localparam PLL_IDIV = 3, PLL_FBDIV = 54, PLL_ODIV = 2;   // 27 x 55/4 = 371.25MHz, VCO 742.5MHz
`else
    localparam PLL_IDIV = 1, PLL_FBDIV = 36, PLL_ODIV = 2;   // 27 x 37/2 = 499.5MHz, VCO 999MHz
`endif
    rPLL #(
        .FCLKIN          ("27"),
        .DYN_IDIV_SEL    ("false"),
        .IDIV_SEL        (PLL_IDIV),
        .DYN_FBDIV_SEL   ("false"),
        .FBDIV_SEL       (PLL_FBDIV),
        .DYN_ODIV_SEL    ("false"),
        .ODIV_SEL        (PLL_ODIV),
        .PSDA_SEL        ("0000"),
        .DYN_DA_EN       ("false"),
        .DUTYDA_SEL      ("1000"),
        .CLKOUT_FT_DIR   (1'b1),
        .CLKOUTP_FT_DIR  (1'b1),
        .CLKOUT_DLY_STEP (0),
        .CLKOUTP_DLY_STEP(0),
        .CLKFB_SEL       ("internal"),
        .CLKOUT_BYPASS   ("false"),
        .CLKOUTP_BYPASS  ("false"),
        .CLKOUTD_BYPASS  ("false"),
        .DYN_SDIV_SEL    (2),
        .CLKOUTD_SRC     ("CLKOUT"),
        .CLKOUTD3_SRC    ("CLKOUT"),
        .DEVICE          ("GW2A-18C")
    ) u_pll (
        .CLKOUT  (txclk_ser),
        .LOCK    (pll_lock),
        .CLKOUTP (),
        .CLKOUTD (),
        .CLKOUTD3(),
        .RESET   (1'b0),
        .RESET_P (1'b0),
        .CLKIN   (clk_in),
        .CLKFB   (1'b0),
        .FBDSEL  (6'b0),
        .IDSEL   (6'b0),
        .ODSEL   (6'b0),
        .PSDA    (4'b0),
        .DUTYDA  (4'b0),
        .FDLY    (4'b0)
    );

    // power-on reset: held for 256 crystal cycles after configuration
    reg [7:0] por_cnt = 8'd0;
    reg       por_n   = 1'b0;
    always @(posedge clk_in) begin
        if (!por_n) por_cnt <= por_cnt + 1'b1;
        if (&por_cnt) por_n <= 1'b1;
    end
    wire rst_btn_n = por_n;   // (name kept from the Nano9K design)

    CLKDIV u_clkdiv(
        .HCLKIN (txclk_ser),
        .RESETN (pll_lock),
        .CALIB  (1'b0),
        .CLKOUT (txclk_par)
    );
    defparam u_clkdiv.DIV_MODE = "5";

    wire tx_rstn = rst_btn_n & pll_lock;

    //------------------------------------------------------------------
    // Reverse control channel: TLVDS input -> Manchester RX -> frame
    // parser -> control registers (all in the txclk_par domain).
    // TX side sends 2Mbps; BIT_CYCLES=50 @99.9MHz = 1.998Mbps (-0.1%),
    // well inside the receiver's tolerance.
    //------------------------------------------------------------------
    // i_ctrl_p is on the pair's A pad = T11 = pmod1 pin 7 = lane L0_N,
    // so the received line is inverted.
    localparam CTRL_INVERT = 1'b1;

    wire ctrl_rxd_raw;
    TLVDS_IBUF u_ctrl_ibuf(
        .O  (ctrl_rxd_raw),
        .I  (i_ctrl_p),
        .IB (i_ctrl_n)
    );
    wire ctrl_rxd = CTRL_INVERT ? ~ctrl_rxd_raw : ctrl_rxd_raw;

    wire ctrl_rst = ~tx_rstn;
    wire        soft_reset, trace_en, desc_req, arm, periodic_en, change_dis, tick_dis, map_req;
    wire [TRACE_WIDTH-1:0] ignore_mask, trig_mask, trig_value;
    wire [23:0] period;
    wire [15:0] post;
`ifdef CTRL_PULSE
    // Reset-only variant (CTRL_PULSE=1): the host sends a burst of 4 x 20us
    // levels (25K PulseResetTx, host command 'P'); two bounded 15..30us
    // levels in a row assert soft_reset for 64 clocks. No registers: the
    // trace runs enabled with change detection only.
    PulseResetRx #(.HALF_MIN(PULSE_HALF_MIN), .HALF_MAX(PULSE_HALF_MAX), .COUNT(2), .RESET_CYCLES(64)) u_ctrl_rx(
        .i_clk   (txclk_par),
        .i_rst   (ctrl_rst),
        .i_rxd   (ctrl_rxd),
        .o_reset (soft_reset)
    );
    assign trace_en    = 1'b1;
    assign desc_req    = 1'b0;
    assign map_req     = 1'b0;
    assign arm         = 1'b0;
    assign periodic_en = 1'b0;
    assign change_dis  = 1'b0;
    assign tick_dis    = 1'b0;
    assign ignore_mask = {TRACE_WIDTH{1'b0}};
    assign trig_mask   = {TRACE_WIDTH{1'b0}};
    assign trig_value  = {TRACE_WIDTH{1'b0}};
    assign period      = 24'd0;
    assign post        = 16'd0;
`else
    wire       cb_valid, cb_err;
    wire [7:0] cb_data;
    ManchesterRx #(.BIT_CYCLES(CTRL_BIT_CYCLES)) u_ctrl_rx(
        .i_clk   (txclk_par),
        .i_rst   (ctrl_rst),
        .i_rxd   (ctrl_rxd),
        .o_valid (cb_valid),
        .o_data  (cb_data),
        .o_err   (cb_err),
        .o_link  ()
    );

    wire       wr_valid;
    wire [7:0] wr_addr, wr_data;
    CtrlFrameRx #(.GAP_TIMEOUT(65536)) u_ctrl_frame(   // ~0.66ms byte gap
        .i_clk      (txclk_par),
        .i_rst      (ctrl_rst),
        .i_valid    (cb_valid),
        .i_data     (cb_data),
        .i_err      (cb_err),
        .o_wr_valid (wr_valid),
        .o_wr_addr  (wr_addr),
        .o_wr_data  (wr_data),
        .o_frame_err()
    );

    TraceCtrlRegs #(.WIDTH(TRACE_WIDTH), .RESET_CYCLES(64)) u_ctrl_regs(
        .i_clk        (txclk_par),
        .i_rst        (ctrl_rst),
        .i_wr_valid   (wr_valid),
        .i_wr_addr    (wr_addr),
        .i_wr_data    (wr_data),
        .o_soft_reset (soft_reset),
        .o_enable     (trace_en),
        .o_desc_req   (desc_req),
        .o_map_req    (map_req),
        .o_arm        (arm),
        .o_ignore_mask(ignore_mask),
        .o_periodic_en(periodic_en),
        .o_change_dis (change_dis),
        .o_tick_dis   (tick_dis),
        .o_period     (period),
        .o_trig_mask  (trig_mask),
        .o_trig_value (trig_value),
        .o_post       (post)
    );
`endif

    wire trace_rstn = tx_rstn & ~soft_reset;

    //------------------------------------------------------------------
    // Demo trace source: slow counter + button T10
    //------------------------------------------------------------------
    // The demo runs on the 27MHz crystal clock = the trace sample clock
    // (sclk), independent of the 99.9MHz link clock: SYNC_STAGES=0 because
    // trace_sig is synchronous to sclk. Timestamps count 27MHz cycles.
    reg [7:0] demo_div, demo_cnt;
    reg [1:0] btn_sync;
    always @(posedge clk_in or negedge rst_btn_n) begin
        if (!rst_btn_n) begin
            demo_div <= 8'd0;
            demo_cnt <= 8'd0;
            btn_sync <= 2'b11;
        end else begin
            demo_div <= demo_div + 1'b1;
            if (&demo_div) demo_cnt <= demo_cnt + 1'b1;
            btn_sync <= {btn_sync[0], trace_btn_n};
        end
    end
`ifdef TRACE_STRESS
    // Link stress test (make STRESS=1 TRACE_WIDTH=64): a new value every sclk
    // cycle (Weyl sequence, all bits toggling), so the link runs saturated
    // with records and overflow markers like a CPU retire trace.
    reg [63:0] stress;
    always @(posedge clk_in or negedge rst_btn_n)
        if (!rst_btn_n) stress <= 64'd0;
        else if (btn_sync[1]) stress <= stress + 64'h9E37_79B9_7F4A_7C15;   // hold T10: pause
    wire [TRACE_WIDTH-1:0] trace_sig = stress[TRACE_WIDTH-1:0];
`else
    wire [TRACE_WIDTH-1:0] trace_sig = {{(TRACE_WIDTH-9){1'b0}}, ~btn_sync[1], demo_cnt};
`endif

    //------------------------------------------------------------------
    // Frontend + link core + serializer
    //------------------------------------------------------------------
    // signal-map text ROM (trace_map_rom.v generated by project.tcl via host/tracemap.py --rom)
    wire [7:0] map_addr, map_data, map_len;
    trace_map_rom u_map_rom(.addr(map_addr), .data(map_data), .len(map_len));

    wire [9:0] tx_symbol;
    easycdr_trace_tx #(.WIDTH(TRACE_WIDTH), .TS_BITS(24), .SYNC_STAGES(0), .CFG_HASH(CFG_HASH)) u_trace_tx(
        .sclk          (clk_in),
        .srstn         (rst_btn_n),
        .sig           (trace_sig),
        .clk           (txclk_par),
        .rstn          (trace_rstn),
        .i_enable      (trace_en),
        .i_ignore_mask (ignore_mask),
        .i_desc_req    (desc_req),
        .i_map_req     (map_req),
        .i_map_len     (map_len),
        .o_map_addr    (map_addr),
        .i_map_data    (map_data),
        .i_periodic_en (periodic_en),
        .i_change_dis  (change_dis),
        .i_tick_dis    (tick_dis),
        .i_period      (period),
        .i_arm         (arm),
        .i_trig_mask   (trig_mask),
        .i_trig_value  (trig_value),
        .i_post        (post),
        .o_symbol      (tx_symbol),
        .o_overflow    (),
        .o_armed       (),
        .o_triggered   (),
        .o_done        ()
    );

    // R11 (IOR17 A pad, where the tools put o_serial_p) is PMOD pin 2 = L1_P:
    // the wire polarity is already right.
    localparam TX_INVERT = 1'b0;
    wire o_serial_data;
    OSER10 u_OSER10(
        .Q     (o_serial_data),
        .D0    (tx_symbol[0] ^ TX_INVERT),
        .D1    (tx_symbol[1] ^ TX_INVERT),
        .D2    (tx_symbol[2] ^ TX_INVERT),
        .D3    (tx_symbol[3] ^ TX_INVERT),
        .D4    (tx_symbol[4] ^ TX_INVERT),
        .D5    (tx_symbol[5] ^ TX_INVERT),
        .D6    (tx_symbol[6] ^ TX_INVERT),
        .D7    (tx_symbol[7] ^ TX_INVERT),
        .D8    (tx_symbol[8] ^ TX_INVERT),
        .D9    (tx_symbol[9] ^ TX_INVERT),
        .PCLK  (txclk_par),
        .FCLK  (txclk_ser),
        .RESET (~tx_rstn)
    );

    // Any line polarity inversion goes to the OSER10 D inputs (the OSER
    // output connects directly to the buffer).
    ELVDS_OBUF u_tx(
        .I  (o_serial_data),
        .O  (o_serial_p),
        .OB (o_serial_n)
    );

    assign led_lock_n = ~pll_lock;
    assign led_beat_n = ~demo_cnt[7];

endmodule
