// AUX Pmod pin 3 on eda/pmod_dp (Pmod_DP_AUX -> FFC 11 -> Pmod_DP_TypeC):
// VBUS_EN of the TPS25221 load switch, 100k pull-down on the board, so it
// is driven push-pull (H = VBUS on). AMSEL is strapped H on that board.
module aux_pin3 (
    inout wire pad,
    input wire vbus_en,
    input wire amsel_release
);
    wire _unused = amsel_release;
    // Explicit IOBUF, always driving (an inout driven by a plain assign in a
    // sub-module was swept by Gowin synthesis).
    IOBUF u_iob (.O(), .IO(pad), .I(vbus_en), .OEN(1'b0));
endmodule
