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
`define PUDCACHEREGRQST
`define PUDCACHEREGRESP
//`define PUAMOREGWB
`include "cpu/ccx.sv"

`include "lib/wb_arbiter.sv"
`include "lib/wb_mux.sv"
`include "lib/wb_dnsizr.sv"

`include "dev/gpio.sv"

`include "dev/irqctrl.sv"

`include "dev/serial_uart.sv"

`include "dev/sram.sv"

`include "dev/sdram_sdr.sv"

`include "dev/dfltdev.sv"

module tangnano20k (

	 rst_i

	,clk27mhz_i

	// UART signals.
	,uart_rx
	,uart_tx

	// LED signals.
	,led_n

	// Button signals, besides rst_i.
	,btn1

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

// LED signals.
output wire [6 -1 : 0] led_n;

// Button signals, besides rst_i.
input wire btn1;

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

localparam CPU_COUNT = `CPU_COUNT;

localparam M_WBPI_CPU     = 0;
localparam M_WBPI_LAST    = M_WBPI_CPU;

// The slaves are listed in the order that lib/wb_mux.sv walks them, from the
// first entry whenever the master switches slave: the memories come first,
// as with no dcache every load and store goes to the bus, switching between
// the sram and the sdram all the time; the default slave must remain the last
// entry, where the walk ends.
localparam S_WBPI_SRAM    = 0;
localparam S_WBPI_SDRAM   = (S_WBPI_SRAM + 1);
localparam S_WBPI_IRQCTRL = (S_WBPI_SDRAM + 1);
localparam S_WBPI_SERIAL  = (S_WBPI_IRQCTRL + 1);
localparam S_WBPI_GP0IO   = (S_WBPI_SERIAL + 1);
localparam S_WBPI_GP1IO   = (S_WBPI_GP0IO + 1);
localparam S_WBPI_DEFAULT = (S_WBPI_GP1IO + 1);

localparam WBPI_MDEVCOUNT = (M_WBPI_LAST + 1);
localparam WBPI_SDEVCOUNT = (S_WBPI_DEFAULT + 1);

localparam SDRAM_MAPSZ = (8*1024*1024);

localparam [0:(WBPI_SDEVCOUNT*2*32)-1] WBPI_SDEVS = {
	/* S_WBPI_SRAM    */ 32'h1000, 32'(`SRAM_KBSIZE*1024),
	/* S_WBPI_SDRAM   */ 32'('h1000+(`SRAM_KBSIZE*1024)), 32'(SDRAM_MAPSZ),
	/* S_WBPI_IRQCTRL */ 32'hf00,  32'(WORDBITSZ/8),
	/* S_WBPI_SERIAL  */ 32'hf80,  32'(2*(WORDBITSZ/8)),
	/* S_WBPI_GP0IO   */ 32'hd80,  32'(2*(WORDBITSZ/8)),
	/* S_WBPI_GP1IO   */ 32'hd90,  32'(2*(WORDBITSZ/8)),
	/* S_WBPI_DEFAULT */ 32'h0,    32'h0};

localparam WBPI_MAXPENDINGACK     = 32;
localparam WBPI_DNSIZR            = 7'b0111110;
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

localparam IRQSRCCOUNT = (IRQ_GP1IO +1); // Number of interrupt sources.
localparam IRQDSTCOUNT = CPU_COUNT; // Number of interrupt destinations.
wire [IRQSRCCOUNT -1 : 0] irq_src_stb_w;
wire [IRQSRCCOUNT -1 : 0] irq_src_rdy_w;
wire [IRQDSTCOUNT -1 : 0] irq_dst_stb_w0;
wire [IRQDSTCOUNT -1 : 0] irq_dst_stb_w1;
wire [IRQDSTCOUNT -1 : 0] irq_dst_rdy_w;
wire [IRQDSTCOUNT -1 : 0] irq_dst_pri_w;

localparam ICACHESZ = 8;
localparam DCACHESZ = 0;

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

	,.spval_i ('h1000+(`SRAM_KBSIZE*1024)+SDRAM_MAPSZ)
);

// The pins keep their direction whatever CMDCONFIGUREIO sets: the outputs
// of gpio_leds drive the LEDs and the inputs of gpio_buttons read the buttons.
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
) gpio_buttons (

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

	,.wb_stb_i  (s_wbpi_stb_w[S_WBPI_SDRAM])
	,.wb_we_i   (s_wbpi_we_w[S_WBPI_SDRAM])
	,.wb_addr_i (s_wbpi_addr_w[S_WBPI_SDRAM])
	,.wb_sel_i  (s_wbpi_sel_w[S_WBPI_SDRAM])
	,.wb_dat_i  (s_wbpi_dato_w[S_WBPI_SDRAM])
	,.wb_bsy_o  (s_wbpi_bsy_w[S_WBPI_SDRAM])
	,.wb_ack_o  (s_wbpi_ack_w[S_WBPI_SDRAM])
	,.wb_dat_o  (s_wbpi_dati_w[S_WBPI_SDRAM])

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
	(addr_w < 'h1000) || (addr_w >= ('h1000+(`SRAM_KBSIZE*1024)+SDRAM_MAPSZ)));
end endgenerate

endmodule
