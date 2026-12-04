// SPDX-License-Identifier: GPL-2.0-only
// (c) William Fonkou Tambe

`ifndef CPU_COUNT
`define CPU_COUNT 1
`endif
`ifndef XWORDBITSZ
`define XWORDBITSZ 32
`endif
`ifndef SRAM_KBSIZE
`define SRAM_KBSIZE 32
`endif
`ifndef SRAM_INITFILE
`define SRAM_INITFILE "apps/ledbtn/ledbtn.32.hex"
`endif

`default_nettype none

`include "lib/gw2apll_27_to_27_54_108.sv"
`include "lib/gw2apll_27_to_25_126.sv"

`include "lib/rstctrl.sv"

`define PURV32M
`define  PUIMULDSP
//`define  PUIDIVDSP
//`define   PUIDIVDSPREG
//`define PURV32ZBA
//`define PURV32ZBB
//`define PURV32ZBC
//`define PURV32ZBS
//`define PURV32ZFINX
//`define  PUFDIVDSP
`define  PUFDIVDSP2
//`define  PUFSQRTDSP
`define  PUFSQRTDSP2
`define PUPREDICTJAL
`define PUPREDICTBRANCH
`define PUPREDICTRET
//`define PUEARLYREDIRECTFETCH
//`define PUICACHEFILLBYPASS
//`define PUDCACHEREGRQST
`define PUDCACHEREGRESP
//`define PUAMOREGWB
`include "cpu/ccx.sv"

`include "lib/wb_arbiter.sv"
`include "lib/wb_mux.sv"
`include "lib/wb_dnsizr.sv"

`include "dev/gpio.sv"

`include "dev/irqctrl.sv"

`include "dev/fbuf/fbuf_hdmi.sv"

`include "dev/serial_uart.sv"

`include "dev/sram.sv"

`include "dev/sdram_sdr.sv"

`include "dev/spi.sv"

`include "dev/dfltdev.sv"

module tangnano20k (

	 rst_i

	,clk27mhz_i

	// UART signals.
	,uart_rx
	,uart_tx

	// SD SPI signals.
	,sdspi_sclk_o
	,sdspi_mosi_o
	,sdspi_miso_i
	,sdspi_cs_o

	// LED signals.
	,led_n

	// WS2812 RGB LED signal.
	,ws2812

	// Button signals, besides rst_i.
	,btn1

	// HDMI signals.
	,hdmi_clk_p
	,hdmi_clk_n
	,hdmi_d0_p
	,hdmi_d0_n
	,hdmi_d1_p
	,hdmi_d1_n
	,hdmi_d2_p
	,hdmi_d2_n

	// SDRAM signals; Gowin EDA and nextpnr connect the top-level
	// ports of exactly these names to the in-package sdram, hence
	// the departure from the "_o" naming.
	,O_sdram_clk
	,O_sdram_cke
	,O_sdram_cs_n
	,O_sdram_ras_n
	,O_sdram_cas_n
	,O_sdram_wen_n
	,O_sdram_dqm
	,O_sdram_addr
	,O_sdram_ba
	,IO_sdram_dq
);

`include "lib/clog2.sv"

localparam WORDBITSZ = 32;

localparam CLOG2WORDBITSZBY8 = clog2(WORDBITSZ/8);
localparam ADDRBITSZ = (WORDBITSZ-CLOG2WORDBITSZBY8);

input wire rst_i;

input wire clk27mhz_i;

// UART signals.
input  wire uart_rx;
output wire uart_tx;

// SD SPI signals.
output wire sdspi_sclk_o;
output wire sdspi_mosi_o;
input  wire sdspi_miso_i;
output wire sdspi_cs_o;

// LED signals.
output wire [6 -1 : 0] led_n;

// WS2812 RGB LED signal: its serial data input, through which the frames of
// zero bits further below keep the LED dark.
output reg ws2812 = 1'b0;

// Button signals, besides rst_i.
input wire btn1;

// HDMI signals: the TMDS pairs of the clock and of the blue, green and red
// channels, each a scalar rather than a bus bit, as nextpnr-himbaechel names
// the negative pin of a pair after its positive pin, which the cst places,
// replacing its trailing "_p" with "_n".
output wire hdmi_clk_p;
output wire hdmi_clk_n;
output wire hdmi_d0_p;
output wire hdmi_d0_n;
output wire hdmi_d1_p;
output wire hdmi_d1_n;
output wire hdmi_d2_p;
output wire hdmi_d2_n;

// SDRAM signals.
output wire             O_sdram_clk;
output wire             O_sdram_cke;
output wire             O_sdram_cs_n;
output wire             O_sdram_ras_n;
output wire             O_sdram_cas_n;
output wire             O_sdram_wen_n;
output wire [4 -1 : 0]  O_sdram_dqm;
output wire [11 -1 : 0] O_sdram_addr;
output wire [2 -1 : 0]  O_sdram_ba;
inout  wire [32 -1 : 0] IO_sdram_dq;

localparam CLKFREQ27MHZ  = 27000000;
localparam CLKFREQ54MHZ  = 54000000;
localparam CLKFREQ108MHZ = 108000000;
wire pll_locked, clk27mhz_w, clk54mhz_w, clk108mhz_w;
gw2apll_27_to_27_54_108 pll (
	 .locked      (pll_locked)
	,.clk27mhz_i  (clk27mhz_i)
	,.clk27mhz_o  (clk27mhz_w)
	,.clk54mhz_o  (clk54mhz_w)
	,.clk108mhz_o (clk108mhz_w)
);

// The pixel clock of the framebuffer's 640x480@60, 25.2MHz, and its serial
// clock, 126MHz.
wire pll_px_locked, clk25mhz_w, clk126mhz_w;
gw2apll_27_to_25_126 pll_px (
	 .locked      (pll_px_locked)
	,.clk27mhz_i  (clk27mhz_i)
	,.clk25mhz_o  (clk25mhz_w)
	,.clk126mhz_o (clk126mhz_w)
);

wire rst_w, btn_w;
wire irqctrl_rst_rqst_w;
rstctrl #(
	 .RSTDURATION (CLKFREQ54MHZ/1000000) // 1us
	,.RSTTHRESH   (4*CLKFREQ54MHZ) // 4s
) rstctrl (
	 .clk_i (clk54mhz_w)
	,.i     (rst_i)
	,.o     (rst_w)
	,.pt_o  (btn_w)
	,.rqst_i (irqctrl_rst_rqst_w)
);

// The WS2812 RGB LED keeps the last colour that it latched for as long as it
// is powered, whichever bitstream sent it; to keep it dark, its data input
// gets a frame of 32 zero bits in the last 2048 cycles of every 2**20 of the
// 54MHz clock, ie: every 19.4ms, and is low otherwise, which the LED, beyond
// 280us, takes as the end of a frame, latching the first 24 bits as its
// colour. Each bit lasts 64 cycles, 1.19us, high for the first 16, 0.30us,
// which reads as a zero. The counter runs from the configuration of the FPGA,
// regardless of the reset of the soc, such that the LED gets dark within 20ms
// whatever colour an earlier bitstream left it with.
reg [20 -1 : 0] ws2812_cntr = 0;
always_ff @(posedge clk54mhz_w) begin
	ws2812_cntr <= (ws2812_cntr + 1'b1);
	ws2812 <= ((&ws2812_cntr[20 -1 : 11]) && !ws2812_cntr[5:4]);
end

localparam CPU_COUNT = `CPU_COUNT;

localparam M_WBPI_CPU     = 0;
localparam M_WBPI_LAST    = M_WBPI_CPU;

// The slaves are listed in the order that lib/wb_mux.sv walks them, from the
// first entry whenever the master switches slave: the memories come first,
// as with no dcache every load and store goes to the bus, switching between
// the sram and the sdram all the time; the framebuffer follows the interrupt
// controller, then its sound, whose data word takes a write per sample, then
// the SPI master of the microSD card, whose data word a transfer accesses
// once per word; the default slave must remain the last entry, where the
// walk ends.
localparam S_WBPI_SRAM    = 0;
localparam S_WBPI_SDRAM   = (S_WBPI_SRAM + 1);
localparam S_WBPI_IRQCTRL = (S_WBPI_SDRAM + 1);
localparam S_WBPI_FBUF    = (S_WBPI_IRQCTRL + 1);
localparam S_WBPI_SND     = (S_WBPI_FBUF + 1);
localparam S_WBPI_SDSPI   = (S_WBPI_SND + 1);
localparam S_WBPI_SERIAL  = (S_WBPI_SDSPI + 1);
localparam S_WBPI_GP0IO   = (S_WBPI_SERIAL + 1);
localparam S_WBPI_GP1IO   = (S_WBPI_GP0IO + 1);
localparam S_WBPI_DEFAULT = (S_WBPI_GP1IO + 1);

localparam WBPI_MDEVCOUNT = (M_WBPI_LAST + 1);
localparam WBPI_SDEVCOUNT = (S_WBPI_DEFAULT + 1);

localparam SDRAM_MAPSZ = (8*1024*1024);

// The framebuffer displays 640x480@60 from two buffers at the end of the
// sdram, which the stack pointer at reset leaves above it, and which the cpu
// does not cache; its sound buffers 1024 samples, 21.3ms at 48000 samples
// per second, sent within HDMI.
localparam FBUF_WIDTH   = 640;
localparam FBUF_HEIGHT  = 480;
localparam FBUF_REFRESH = 60;
localparam FBUF_BUFCNT  = 2;
localparam FBUF_MAPSZ   = (FBUF_BUFCNT*FBUF_WIDTH*FBUF_HEIGHT*4);
localparam FBUF_ADDR    = ('h1000+(`SRAM_KBSIZE*1024)+SDRAM_MAPSZ-FBUF_MAPSZ);

localparam [0:(WBPI_SDEVCOUNT*2*32)-1] WBPI_SDEVS = {
	/* S_WBPI_SRAM    */ 32'h1000, 32'(`SRAM_KBSIZE*1024),
	/* S_WBPI_SDRAM   */ 32'('h1000+(`SRAM_KBSIZE*1024)), 32'(SDRAM_MAPSZ),
	/* S_WBPI_IRQCTRL */ 32'hf00,  32'(WORDBITSZ/8),
	/* S_WBPI_FBUF    */ 32'hd00,  32'(WORDBITSZ/8),
	/* S_WBPI_SND     */ 32'hd08,  32'(2*(WORDBITSZ/8)),
	/* S_WBPI_SDSPI   */ 32'he00,  32'(2*(WORDBITSZ/8)),
	/* S_WBPI_SERIAL  */ 32'hf80,  32'(2*(WORDBITSZ/8)),
	/* S_WBPI_GP0IO   */ 32'hd80,  32'(2*(WORDBITSZ/8)),
	/* S_WBPI_GP1IO   */ 32'hd90,  32'(2*(WORDBITSZ/8)),
	/* S_WBPI_DEFAULT */ 32'h0,    32'h0};

localparam WBPI_MAXPENDINGACK     = 32;
localparam WBPI_DNSIZR            = 10'b0111111110;
localparam WBPI_WORDBITSZ         = `XWORDBITSZ;
localparam WBPI_CLOG2WORDBITSZBY8 = clog2(WBPI_WORDBITSZ/8);
localparam WBPI_ADDRBITSZ         = (WBPI_WORDBITSZ - WBPI_CLOG2WORDBITSZBY8);
localparam WBPI_ADDRLIMIT         = ('h1000+(`SRAM_KBSIZE*1024)+SDRAM_MAPSZ);
localparam WBPI_CLKFREQ           = CLKFREQ54MHZ;
wire wbpi_rst_w = rst_w;
wire wbpi_clk_w = clk54mhz_w;
// The peripheral interconnect is instantiated in a separate file to keep this file clean.
// Master devices must use the following signals to plug onto the peripheral interconnect:
// 	input                                          m_wbpi_stb_w  [WBPI_MDEVCOUNT];
// 	input                                          m_wbpi_lock_w [WBPI_MDEVCOUNT];
// 	input                                          m_wbpi_we_w   [WBPI_MDEVCOUNT];
// 	input  [(WBPI_ADDRBITSZ-WBPI_MSBSZIGN) -1 : 0] m_wbpi_addr_w [WBPI_MDEVCOUNT];
// 	input  [(WBPI_WORDBITSZ/8) -1 : 0]             m_wbpi_sel_w  [WBPI_MDEVCOUNT];
// 	input  [WBPI_WORDBITSZ -1 : 0]                 m_wbpi_dati_w [WBPI_MDEVCOUNT];
// 	output                                         m_wbpi_bsy_w  [WBPI_MDEVCOUNT];
// 	output                                         m_wbpi_ack_w  [WBPI_MDEVCOUNT];
// 	output [WBPI_WORDBITSZ -1 : 0]                 m_wbpi_dato_w [WBPI_MDEVCOUNT];
// Slave devices must use the following signals to plug onto the peripheral interconnect:
// 	output                                         s_wbpi_stb_w  [WBPI_SDEVCOUNT];
// 	output                                         s_wbpi_lock_w [WBPI_SDEVCOUNT];
// 	output                                         s_wbpi_we_w   [WBPI_SDEVCOUNT];
// 	output [(WBPI_ADDRBITSZ-WBPI_MSBSZIGN) -1 : 0] s_wbpi_addr_w [WBPI_SDEVCOUNT];
// 	output [(WBPI_WORDBITSZ/8) -1 : 0]             s_wbpi_sel_w  [WBPI_SDEVCOUNT];
// 	output [WBPI_WORDBITSZ -1 : 0]                 s_wbpi_dato_w [WBPI_SDEVCOUNT];
// 	input                                          s_wbpi_bsy_w  [WBPI_SDEVCOUNT];
// 	input                                          s_wbpi_ack_w  [WBPI_SDEVCOUNT];
// 	input  [WBPI_WORDBITSZ -1 : 0]                 s_wbpi_dati_w [WBPI_SDEVCOUNT];
`include "lib/wbpi_inst.sv"

localparam IRQ_DFLTDEV = 0;
localparam IRQ_SERIAL = (IRQ_DFLTDEV + 1);
localparam IRQ_GP1IO = (IRQ_SERIAL + 1);
localparam IRQ_FBUF = (IRQ_GP1IO + 1);
localparam IRQ_SND = (IRQ_FBUF + 1);
localparam IRQ_SDSPI = (IRQ_SND + 1);

localparam IRQSRCCOUNT = (IRQ_SDSPI +1); // Number of interrupt sources.
localparam IRQDSTCOUNT = CPU_COUNT; // Number of interrupt destinations.
wire [IRQSRCCOUNT -1 : 0] irq_src_stb_w;
wire [IRQSRCCOUNT -1 : 0] irq_src_rdy_w;
wire [IRQDSTCOUNT -1 : 0] irq_dst_stb_w0;
wire [IRQDSTCOUNT -1 : 0] irq_dst_stb_w1;
wire [IRQDSTCOUNT -1 : 0] irq_dst_rdy_w;
wire [IRQDSTCOUNT -1 : 0] irq_dst_pri_w;

localparam ICACHESZ = 8;
localparam DCACHESZ = 8;

localparam ICACHEWAYCNT = 1;
localparam DCACHEWAYCNT = 1;

// cpu_dcache_miss_w must be combinationally set high if
// cpu_dcache_addr_w is an address that must not be cached.
wire [((WBPI_WORDBITSZ-WBPI_MSBSZIGN)*CPU_COUNT) -1 : 0] cpu_dcache_addr_w;
wire [CPU_COUNT -1 : 0]                                  cpu_dcache_miss_w;

ccx #(
	 .WORDBITSZ     (WORDBITSZ)
	,.XWORDBITSZ    (WBPI_WORDBITSZ)
	,.ADDRLIMIT     (WBPI_ADDRLIMIT)
	,.CLKFREQ       (WBPI_CLKFREQ)
	,.USEMEMCLKDOM  (!DCACHESZ || CPU_COUNT > 1)
	,.ICACHESETCNT  ((1024/(WBPI_WORDBITSZ/8))*(ICACHESZ/ICACHEWAYCNT))
	,.DCACHESETCNT  ((1024/(WBPI_WORDBITSZ/8))*(DCACHESZ/DCACHEWAYCNT))
	,.ICACHEWAYCNT  (ICACHEWAYCNT)
	,.DCACHEWAYCNT  (DCACHEWAYCNT)
	,.MAXPENDINGACK (WBPI_MAXPENDINGACK)
	,.PUCNT         (CPU_COUNT)
) cpu (

	 .rst_i (wbpi_rst_w)

	,.clk_i     (wbpi_clk_w)
	,.clk_mem_i (wbpi_clk_w)

	,.wb_stb_o  (m_wbpi_stb_w[M_WBPI_CPU])
	,.wb_lock_o (m_wbpi_lock_w[M_WBPI_CPU])
	,.wb_we_o   (m_wbpi_we_w[M_WBPI_CPU])
	,.wb_addr_o (m_wbpi_addr_w[M_WBPI_CPU])
	,.wb_sel_o  (m_wbpi_sel_w[M_WBPI_CPU])
	,.wb_dat_o  (m_wbpi_dati_w[M_WBPI_CPU])
	,.wb_bsy_i  (m_wbpi_bsy_w[M_WBPI_CPU])
	,.wb_ack_i  (m_wbpi_ack_w[M_WBPI_CPU])
	,.wb_dat_i  (m_wbpi_dato_w[M_WBPI_CPU])

	,.dcache_addr_o (cpu_dcache_addr_w)
	,.dcache_miss_i (cpu_dcache_miss_w)

	,.irq_stb_i (irq_dst_stb_w0)
	,.irq_stb_o (irq_dst_stb_w1)
	,.irq_rdy_o (irq_dst_rdy_w)
	,.halted_o  (irq_dst_pri_w)

	,.rstaddr_i  ('h1000)
	,.rstaddr2_i ('h1000)

	,.spval_i (FBUF_ADDR)
);

// The pins keep their direction whatever CMDCONFIGUREIO sets: the outputs
// of gpio_leds drive the LEDs and the inputs of gpio_btns read the buttons.
localparam GP0IOCOUNT = 6; // The LEDs.
localparam GP1IOCOUNT = 2; // The buttons on pins 88 and 87.

// The board lights an LED by driving its pin low.
wire [GP0IOCOUNT -1 : 0] led_w;
assign led_n = ~led_w;

gpio #(
	 .WORDBITSZ (WORDBITSZ)
	,.CLKFREQ   (WBPI_CLKFREQ)
	,.IOCOUNT   (GP0IOCOUNT)
) gpio_leds (

	 .rst_i (wbpi_rst_w)

	,.clk_i (wbpi_clk_w)

	,.wb_stb_i   (s_wbpi_stb_w[S_WBPI_GP0IO])
	,.wb_we_i    (s_wbpi_we_w[S_WBPI_GP0IO])
	,.wb_addr_i  (s_wbpi_addr_w[S_WBPI_GP0IO])
	,.wb_sel_i   (s_wbpi_sel_w[S_WBPI_GP0IO])
	,.wb_dat_i   (s_wbpi_dato_w[S_WBPI_GP0IO])
	,.wb_bsy_o   (s_wbpi_bsy_w[S_WBPI_GP0IO])
	,.wb_ack_o   (s_wbpi_ack_w[S_WBPI_GP0IO])
	,.wb_dat_o   (s_wbpi_dati_w[S_WBPI_GP0IO])

	// No interrupt, its inputs never changing.
	,.irq_stb_o ()
	,.irq_rdy_i (1'b1)

	,.i ({GP0IOCOUNT{1'b0}})
	,.o (led_w)
	,.t ()
);

gpio #(
	 .WORDBITSZ (WORDBITSZ)
	,.CLKFREQ   (WBPI_CLKFREQ)
	,.IOCOUNT   (GP1IOCOUNT)
) gpio_btns (

	 .rst_i (wbpi_rst_w)

	,.clk_i (wbpi_clk_w)

	,.wb_stb_i   (s_wbpi_stb_w[S_WBPI_GP1IO])
	,.wb_we_i    (s_wbpi_we_w[S_WBPI_GP1IO])
	,.wb_addr_i  (s_wbpi_addr_w[S_WBPI_GP1IO])
	,.wb_sel_i   (s_wbpi_sel_w[S_WBPI_GP1IO])
	,.wb_dat_i   (s_wbpi_dato_w[S_WBPI_GP1IO])
	,.wb_bsy_o   (s_wbpi_bsy_w[S_WBPI_GP1IO])
	,.wb_ack_o   (s_wbpi_ack_w[S_WBPI_GP1IO])
	,.wb_dat_o   (s_wbpi_dati_w[S_WBPI_GP1IO])

	,.irq_stb_o (irq_src_stb_w[IRQ_GP1IO])
	,.irq_rdy_i (irq_src_rdy_w[IRQ_GP1IO])

	// The button on pin 88, rst_i, is read through lib/rstctrl.sv.
	,.i ({btn1, btn_w})
	,.o ()
	,.t ()
);

irqctrl #(
	 .WORDBITSZ   (WORDBITSZ)
	,.IRQSRCCOUNT (IRQSRCCOUNT)
	,.IRQDSTCOUNT (IRQDSTCOUNT)
) irqctrl (

	 .rst_i (wbpi_rst_w)

	,.clk_i (wbpi_clk_w)

	,.wb_stb_i   (s_wbpi_stb_w[S_WBPI_IRQCTRL])
	,.wb_we_i    (s_wbpi_we_w[S_WBPI_IRQCTRL])
	//,.wb_addr_i  (s_wbpi_addr_w[S_WBPI_IRQCTRL])
	,.wb_sel_i   (s_wbpi_sel_w[S_WBPI_IRQCTRL])
	,.wb_dat_i   (s_wbpi_dato_w[S_WBPI_IRQCTRL])
	,.wb_bsy_o   (s_wbpi_bsy_w[S_WBPI_IRQCTRL])
	,.wb_ack_o   (s_wbpi_ack_w[S_WBPI_IRQCTRL])
	,.wb_dat_o   (s_wbpi_dati_w[S_WBPI_IRQCTRL])

	,.irq_dst_stb_o (irq_dst_stb_w0)
	,.irq_dst_stb_i (irq_dst_stb_w1)
	,.irq_dst_rdy_i (irq_dst_rdy_w)
	,.irq_dst_pri_i (irq_dst_pri_w)

	,.irq_src_stb_i (irq_src_stb_w)
	,.irq_src_rdy_o (irq_src_rdy_w)

	,.rst_rqst_o (irqctrl_rst_rqst_w)
);

wire                                         fbuf_m_wb_stb_w;
wire                                         fbuf_m_wb_we_w;
wire [(WBPI_ADDRBITSZ-WBPI_MSBSZIGN) -1 : 0] fbuf_m_wb_addr_w;
wire [(WBPI_WORDBITSZ/8) -1 : 0]             fbuf_m_wb_sel_w;
wire [WBPI_WORDBITSZ -1 : 0]                 fbuf_m_wb_dati_w;
wire                                         fbuf_m_wb_bsy_w;
wire                                         fbuf_m_wb_ack_w;
wire [WBPI_WORDBITSZ -1 : 0]                 fbuf_m_wb_dato_w;
wire                                         fbuf_urgent_w;

fbuf_hdmi #(
	 .WORDBITSZ     (WORDBITSZ)
	,.XWORDBITSZ    (WBPI_WORDBITSZ)
	,.ADDRLIMIT     (WBPI_ADDRLIMIT)
	,.WIDTH         (FBUF_WIDTH)
	,.HEIGHT        (FBUF_HEIGHT)
	,.REFRESH       (FBUF_REFRESH)
	,.BUFSZ         (2048)
	,.BUFCNT        (FBUF_BUFCNT)
	,.FBADDR        (FBUF_ADDR)
	,.M_ADDR_OFFSET ('h1000+(`SRAM_KBSIZE*1024))
	,.TARGET        ("GOWIN")
	,.PXCLKFREQ     (25200000)
	,.SNDBUFSZ      (1024)
) fbuf (

	 .rst_i (wbpi_rst_w)

	,.clk_i         (wbpi_clk_w)
	,.clk_px_i      (clk25mhz_w)
	,.clk_px5x_i    (clk126mhz_w)
	,.clk_px_lock_i (pll_px_locked)

	,.s_wb_stb_i (s_wbpi_stb_w[S_WBPI_FBUF])
	,.s_wb_we_i  (s_wbpi_we_w[S_WBPI_FBUF])
	,.s_wb_sel_i (s_wbpi_sel_w[S_WBPI_FBUF])
	,.s_wb_dat_i (s_wbpi_dato_w[S_WBPI_FBUF])
	,.s_wb_bsy_o (s_wbpi_bsy_w[S_WBPI_FBUF])
	,.s_wb_ack_o (s_wbpi_ack_w[S_WBPI_FBUF])
	,.s_wb_dat_o (s_wbpi_dati_w[S_WBPI_FBUF])

	,.m_wb_stb_o  (fbuf_m_wb_stb_w)
	,.m_wb_we_o   (fbuf_m_wb_we_w)
	,.m_wb_addr_o (fbuf_m_wb_addr_w)
	,.m_wb_sel_o  (fbuf_m_wb_sel_w)
	,.m_wb_dat_o  (fbuf_m_wb_dati_w)
	,.m_wb_bsy_i  (fbuf_m_wb_bsy_w)
	,.m_wb_ack_i  (fbuf_m_wb_ack_w)
	,.m_wb_dat_i  (fbuf_m_wb_dato_w)

	,.irq_stb_o (irq_src_stb_w[IRQ_FBUF])
	,.irq_rdy_i (irq_src_rdy_w[IRQ_FBUF])

	,.urgent_o (fbuf_urgent_w)
	,.yield_i  (s_wbpi_stb_w[S_WBPI_SDRAM])

	,.s_wb_snd_stb_i  (s_wbpi_stb_w[S_WBPI_SND])
	,.s_wb_snd_we_i   (s_wbpi_we_w[S_WBPI_SND])
	,.s_wb_snd_addr_i (s_wbpi_addr_w[S_WBPI_SND])
	,.s_wb_snd_sel_i  (s_wbpi_sel_w[S_WBPI_SND])
	,.s_wb_snd_dat_i  (s_wbpi_dato_w[S_WBPI_SND])
	,.s_wb_snd_bsy_o  (s_wbpi_bsy_w[S_WBPI_SND])
	,.s_wb_snd_ack_o  (s_wbpi_ack_w[S_WBPI_SND])
	,.s_wb_snd_dat_o  (s_wbpi_dati_w[S_WBPI_SND])

	,.irq_snd_stb_o (irq_src_stb_w[IRQ_SND])
	,.irq_snd_rdy_i (irq_src_rdy_w[IRQ_SND])

	,.tmds_p_o ({hdmi_clk_p, hdmi_d2_p, hdmi_d1_p, hdmi_d0_p})
	,.tmds_n_o ({hdmi_clk_n, hdmi_d2_n, hdmi_d1_n, hdmi_d0_n})
);

serial_uart #(
	 .WORDBITSZ   (WORDBITSZ)
	,.PHYCLKFREQ  (WBPI_CLKFREQ)
	,.DEFAULTBAUD (115200)
	,.BUFSZ       (256)
) serial (

	 .rst_i (wbpi_rst_w)

	,.clk_i     (wbpi_clk_w)
	,.clk_phy_i (wbpi_clk_w)

	,.wb_stb_i   (s_wbpi_stb_w[S_WBPI_SERIAL])
	,.wb_we_i    (s_wbpi_we_w[S_WBPI_SERIAL])
	,.wb_addr_i  (s_wbpi_addr_w[S_WBPI_SERIAL])
	,.wb_sel_i   (s_wbpi_sel_w[S_WBPI_SERIAL])
	,.wb_dat_i   (s_wbpi_dato_w[S_WBPI_SERIAL])
	,.wb_bsy_o   (s_wbpi_bsy_w[S_WBPI_SERIAL])
	,.wb_ack_o   (s_wbpi_ack_w[S_WBPI_SERIAL])
	,.wb_dat_o   (s_wbpi_dati_w[S_WBPI_SERIAL])

	,.irq_stb_o (irq_src_stb_w[IRQ_SERIAL])
	,.irq_rdy_i (irq_src_rdy_w[IRQ_SERIAL])

	,.rx_i (uart_rx)
	,.tx_o (uart_tx)
);

sram #(
	 .WORDBITSZ (WBPI_WORDBITSZ)
	,.SIZE      ((`SRAM_KBSIZE)*(1024/(WBPI_WORDBITSZ/8)))
	,.INITFILE  (`SRAM_INITFILE)
) sram (

	 .rst_i (wbpi_rst_w)

	,.clk_i (wbpi_clk_w)

	,.wb_stb_i   (s_wbpi_stb_w[S_WBPI_SRAM])
	,.wb_we_i    (s_wbpi_we_w[S_WBPI_SRAM])
	,.wb_addr_i  (s_wbpi_addr_w[S_WBPI_SRAM])
	,.wb_sel_i   (s_wbpi_sel_w[S_WBPI_SRAM])
	,.wb_dat_i   (s_wbpi_dato_w[S_WBPI_SRAM])
	,.wb_bsy_o   (s_wbpi_bsy_w[S_WBPI_SRAM])
	,.wb_ack_o   (s_wbpi_ack_w[S_WBPI_SRAM])
	,.wb_dat_o   (s_wbpi_dati_w[S_WBPI_SRAM])
);

// The sdram is shared by the cpu, through the peripheral interconnect, and
// by the framebuffer, which reads its buffers from it. While the framebuffer
// runs low on pixel data, its urgent_o holds the cpu off; while at least half
// of its buffer is full, it yields to the requests of the cpu instead, which
// its yield_i takes. The bus lock is not passed on: the framebuffer only
// reads, hence cannot break the atomicity of the accesses of the cpu, while
// a lock held would stop the arbiter from rotating, starving the framebuffer.
localparam M_SDRAM_CPU  = 0;
localparam M_SDRAM_FBUF = (M_SDRAM_CPU + 1);

wire [2 -1 : 0]                                    sdram_m_bsy_w;
wire [2 -1 : 0]                                    sdram_m_ack_w;
wire [(2 * WBPI_WORDBITSZ) -1 : 0]                 sdram_m_dato_w;
wire                                               sdram_stb_w;
wire                                               sdram_we_w;
wire [(WBPI_ADDRBITSZ-WBPI_MSBSZIGN) -1 : 0]       sdram_addr_w;
wire [(WBPI_WORDBITSZ/8) -1 : 0]                   sdram_sel_w;
wire [WBPI_WORDBITSZ -1 : 0]                       sdram_dati_w;
wire                                               sdram_bsy_w;
wire                                               sdram_ack_w;
wire [WBPI_WORDBITSZ -1 : 0]                       sdram_dato_w;

wb_arbiter #(
	 .WORDBITSZ     (WBPI_WORDBITSZ)
	,.ADDRLIMIT     (WBPI_ADDRLIMIT)
	,.MDEVCOUNT     (2)
	,.MAXPENDINGACK (WBPI_MAXPENDINGACK)
) sdram_arbiter (

	 .rst_i (wbpi_rst_w)

	,.clk_i (wbpi_clk_w)

	,.m_wb_stb_i  ({fbuf_m_wb_stb_w, (s_wbpi_stb_w[S_WBPI_SDRAM] && !fbuf_urgent_w)})
	,.m_wb_lock_i (2'b00)
	,.m_wb_we_i   ({fbuf_m_wb_we_w, s_wbpi_we_w[S_WBPI_SDRAM]})
	,.m_wb_addr_i ({fbuf_m_wb_addr_w, s_wbpi_addr_w[S_WBPI_SDRAM]})
	,.m_wb_sel_i  ({fbuf_m_wb_sel_w, s_wbpi_sel_w[S_WBPI_SDRAM]})
	,.m_wb_dat_i  ({fbuf_m_wb_dati_w, s_wbpi_dato_w[S_WBPI_SDRAM]})
	,.m_wb_bsy_o  (sdram_m_bsy_w)
	,.m_wb_ack_o  (sdram_m_ack_w)
	,.m_wb_dat_o  (sdram_m_dato_w)

	,.s_wb_stb_o  (sdram_stb_w)
	,.s_wb_lock_o ()
	,.s_wb_we_o   (sdram_we_w)
	,.s_wb_addr_o (sdram_addr_w)
	,.s_wb_sel_o  (sdram_sel_w)
	,.s_wb_dat_o  (sdram_dati_w)
	,.s_wb_bsy_i  (sdram_bsy_w)
	,.s_wb_ack_i  (sdram_ack_w)
	,.s_wb_dat_i  (sdram_dato_w)
);

assign s_wbpi_bsy_w[S_WBPI_SDRAM]  = (sdram_m_bsy_w[M_SDRAM_CPU] || fbuf_urgent_w);
assign s_wbpi_ack_w[S_WBPI_SDRAM]  = sdram_m_ack_w[M_SDRAM_CPU];
assign s_wbpi_dati_w[S_WBPI_SDRAM] = sdram_m_dato_w[(M_SDRAM_CPU * WBPI_WORDBITSZ) +: WBPI_WORDBITSZ];

assign fbuf_m_wb_bsy_w  = sdram_m_bsy_w[M_SDRAM_FBUF];
assign fbuf_m_wb_ack_w  = sdram_m_ack_w[M_SDRAM_FBUF];
assign fbuf_m_wb_dato_w = sdram_m_dato_w[(M_SDRAM_FBUF * WBPI_WORDBITSZ) +: WBPI_WORDBITSZ];

sdram_sdr #(
	 .SDRAM_MHZ         (WBPI_CLKFREQ/1000000)
	,.SDRAM_ROW_W       (11)
	,.SDRAM_COL_W       (8)
	,.SDRAM_BANK_W      (2)
	,.SDRAM_DATA_W      (32)
	,.SDRAM_REFRESH_CNT (4096)
	,.SDRAM_CAS_LATENCY (2)
	,.SDRAM_TARGET      ("GOWIN")
) sdram (

	 .rst_i (wbpi_rst_w)

	,.clk_i (wbpi_clk_w)

	,.wb_stb_i  (sdram_stb_w)
	,.wb_we_i   (sdram_we_w)
	,.wb_addr_i (sdram_addr_w)
	,.wb_sel_i  (sdram_sel_w)
	,.wb_dat_i  (sdram_dati_w)
	,.wb_bsy_o  (sdram_bsy_w)
	,.wb_ack_o  (sdram_ack_w)
	,.wb_dat_o  (sdram_dato_w)

	,.sdram_clk_o   (O_sdram_clk)
	,.sdram_cke_o   (O_sdram_cke)
	,.sdram_cs_o    (O_sdram_cs_n)
	,.sdram_ras_o   (O_sdram_ras_n)
	,.sdram_cas_o   (O_sdram_cas_n)
	,.sdram_we_o    (O_sdram_wen_n)
	,.sdram_dqm_o   (O_sdram_dqm)
	,.sdram_addr_o  (O_sdram_addr)
	,.sdram_ba_o    (O_sdram_ba)
	,.sdram_data_io (IO_sdram_dq)
);

spi #(
	 .WORDBITSZ      (WORDBITSZ)
	,.PHYCLKFREQ     (WBPI_CLKFREQ)
	,.DEFAULTBITRATE (400000)
	,.BUFSZ          (512)
	,.CPOL           (0)
) sdspi (

	 .rst_i (wbpi_rst_w)

	,.clk_i     (wbpi_clk_w)
	,.clk_phy_i (wbpi_clk_w)

	,.wb_stb_i   (s_wbpi_stb_w[S_WBPI_SDSPI])
	,.wb_we_i    (s_wbpi_we_w[S_WBPI_SDSPI])
	,.wb_addr_i  (s_wbpi_addr_w[S_WBPI_SDSPI])
	,.wb_sel_i   (s_wbpi_sel_w[S_WBPI_SDSPI])
	,.wb_dat_i   (s_wbpi_dato_w[S_WBPI_SDSPI])
	,.wb_bsy_o   (s_wbpi_bsy_w[S_WBPI_SDSPI])
	,.wb_ack_o   (s_wbpi_ack_w[S_WBPI_SDSPI])
	,.wb_dat_o   (s_wbpi_dati_w[S_WBPI_SDSPI])

	,.irq_stb_o (irq_src_stb_w[IRQ_SDSPI])
	,.irq_rdy_i (irq_src_rdy_w[IRQ_SDSPI])

	,.sclk_o (sdspi_sclk_o)
	,.mosi_o (sdspi_mosi_o)
	,.miso_i (sdspi_miso_i)
	,.cs_o   (sdspi_cs_o)
);

// Catch invalid physical address space access.
dfltdev #(
	 .WORDBITSZ (WBPI_WORDBITSZ)
	,.ADDRLIMIT (WBPI_ADDRLIMIT)
) dfltdev (

	 .rst_i (wbpi_rst_w)

	,.clk_i (wbpi_clk_w)

	,.wb_stb_i   (s_wbpi_stb_w[S_WBPI_DEFAULT])
	,.wb_we_i    (s_wbpi_we_w[S_WBPI_DEFAULT])
	,.wb_addr_i  (s_wbpi_addr_w[S_WBPI_DEFAULT])
	,.wb_sel_i   (s_wbpi_sel_w[S_WBPI_DEFAULT])
	,.wb_dat_i   (s_wbpi_dato_w[S_WBPI_DEFAULT])
	,.wb_bsy_o   (s_wbpi_bsy_w[S_WBPI_DEFAULT])
	,.wb_ack_o   (s_wbpi_ack_w[S_WBPI_DEFAULT])
	,.wb_dat_o   (s_wbpi_dati_w[S_WBPI_DEFAULT])

	,.irq_stb_o (irq_src_stb_w[IRQ_DFLTDEV])
	,.irq_rdy_i (irq_src_rdy_w[IRQ_DFLTDEV])
);

genvar gen_cpu_dcache_miss_w_idx;
generate for (
	gen_cpu_dcache_miss_w_idx = 0;
	gen_cpu_dcache_miss_w_idx < CPU_COUNT;
	gen_cpu_dcache_miss_w_idx = gen_cpu_dcache_miss_w_idx + 1) begin :gen_cpu_dcache_miss_w
	wire [(WBPI_WORDBITSZ-WBPI_MSBSZIGN) -1 : 0] addr_w = cpu_dcache_addr_w[(gen_cpu_dcache_miss_w_idx*(WBPI_WORDBITSZ-WBPI_MSBSZIGN))+:(WBPI_WORDBITSZ-WBPI_MSBSZIGN)];
assign cpu_dcache_miss_w[gen_cpu_dcache_miss_w_idx] = (
	(addr_w < 'h1000) || (addr_w >= FBUF_ADDR));
end endgenerate

endmodule
