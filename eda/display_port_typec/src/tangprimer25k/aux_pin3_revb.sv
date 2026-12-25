// AUX Pmod pin 3 on the Type-C Rev.B board: HD3SS460 AMSEL, a 3-level pin.
// Open-drain: released = H by the board's 10k pull-up to 3.3V.
module aux_pin3 (
    inout wire pad,
    input wire vbus_en,
    input wire amsel_release
);
    wire _unused = vbus_en;
    IOBUF u_iob (.O(), .IO(pad), .I(1'b0), .OEN(amsel_release));
endmodule
