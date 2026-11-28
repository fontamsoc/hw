/* Generated using:
gowin_pll \
-d "GW2AR-18 C8/I7" \
-i 27 -o 126 \
-m gw2apll_27_to_25_126
then extended by hand with the 25.2MHz output, with ODIV_SEL raised from
4 to 8, with every parameter of the rPLL primitive stated explicitly, and
with the ports declared as wires, which Gowin EDA requires under
`default_nettype none. */

// The 126MHz CLKOUT is the serial clock of a 640x480@60 DVI output, ie: the
// FCLK of its OSER10 primitives, and the 25.2MHz output is its pixel clock,
// ie: their PCLK, which must derive from FCLK through the CLKDIV primitive,
// here dividing CLKOUT by 5, which neither CLKOUTD, dividing by an even
// DYN_SDIV_SEL, nor CLKOUTD3, dividing by 3, can do. The CLKDIV is held in
// reset until the rPLL locks. The 27MHz reference reaches 126MHz through a
// 9MHz pfd (27/3*14), inside the 3MHz to 500MHz pfd range of this device;
// the vco runs at 126*8=1008MHz, inside its 500MHz to 1250MHz range, which
// the ODIV_SEL of 4 chosen by gowin_pll would leave at 504MHz, by its bottom.

module gw2apll_27_to_25_126 (
    input  wire clk27mhz_i, // 27 MHz, 0 deg
    output wire clk126mhz_o, // 126 MHz, 0 deg
    output wire clk25mhz_o, // 25.2 MHz, 0 deg
    output wire locked
);
rPLL #(
        .FCLKIN("27"),
        .DYN_IDIV_SEL("false"),
        .IDIV_SEL(2), // -> PFD = 9 MHz
        .DYN_FBDIV_SEL("false"),
        .FBDIV_SEL(13), // -> CLKOUT = 126 MHz
        .DYN_ODIV_SEL("false"),
        .ODIV_SEL(8), // -> VCO = 1008 MHz
        .PSDA_SEL("0000"),
        .DYN_DA_EN("false"),
        .DUTYDA_SEL("1000"),
        .CLKOUT_FT_DIR(1'b1),
        .CLKOUTP_FT_DIR(1'b1),
        .CLKOUT_DLY_STEP(0),
        .CLKOUTP_DLY_STEP(0),
        .CLKFB_SEL("internal"),
        .CLKOUT_BYPASS("false"),
        .CLKOUTP_BYPASS("false"),
        .CLKOUTD_BYPASS("false"),
        .DYN_SDIV_SEL(2), // -> CLKOUTD = 63 MHz, unused
        .CLKOUTD_SRC("CLKOUT"),
        .CLKOUTD3_SRC("CLKOUT"), // -> CLKOUTD3 = 42 MHz, unused
        .DEVICE("GW2AR-18C")
    ) pll_i (
        .CLKIN(clk27mhz_i),
        .CLKFB(1'b0),
        .RESET(1'b0),
        .RESET_P(1'b0),
        .FBDSEL(6'b0),
        .IDSEL(6'b0),
        .ODSEL(6'b0),
        .PSDA(4'b0),
        .DUTYDA(4'b0),
        .FDLY(4'b0),
        .CLKOUT(clk126mhz_o),
        .CLKOUTP(),
        .CLKOUTD(),
        .CLKOUTD3(),
        .LOCK(locked)
	);
CLKDIV #(
        .DIV_MODE("5"), // -> 25.2 MHz
        .GSREN("false")
    ) clkdiv_i (
        .HCLKIN(clk126mhz_o),
        .RESETN(locked),
        .CALIB(1'b0),
        .CLKOUT(clk25mhz_o)
	);
endmodule
