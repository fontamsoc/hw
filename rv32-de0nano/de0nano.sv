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

`include "lib/cyc4pll_50_to_25_50_100.sv"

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

`include "dev/ledbtn.sv"

`include "dev/irqctrl.sv"

`include "dev/serial_uart.sv"

`include "dev/sram.sv"

`include "dev/sdram_sdr.sv"

`include "dev/dfltdev.sv"

module de0nano (

	 rst_n

	,clk50mhz_i

	// UART signals.
	,uart_rx
	,uart_tx

	// LED signals.
	,led_o

	// SDRAM signals.
	,sdram_clk_o
	,sdram_cke_o
	,sdram_cs_o
	,sdram_ras_o
	,sdram_cas_o
	,sdram_we_o
	,sdram_dqm_o
	,sdram_addr_o
	,sdram_ba_o
	,sdram_data_io
);

`include "lib/clog2.sv"

localparam WORDBITSZ = 32;

localparam CLOG2WORDBITSZBY8 = clog2(WORDBITSZ/8);
localparam ADDRBITSZ = (WORDBITSZ-CLOG2WORDBITSZBY8);

input wire rst_n;

input wire clk50mhz_i;

// UART signals.
input  wire uart_rx;
output wire uart_tx;

// LED signals.
output wire [8 -1 : 0] led_o;

// SDRAM signals.
output wire             sdram_clk_o;
output wire             sdram_cke_o;
output wire             sdram_cs_o;
output wire             sdram_ras_o;
output wire             sdram_cas_o;
output wire             sdram_we_o;
output wire [2 -1 : 0]  sdram_dqm_o;
output wire [13 -1 : 0] sdram_addr_o;
output wire [2 -1 : 0]  sdram_ba_o;
inout  wire [16 -1 : 0] sdram_data_io;

localparam CLKFREQ25MHZ  = 25000000;
localparam CLKFREQ50MHZ  = 50000000;
localparam CLKFREQ100MHZ = 100000000;
wire pll_locked, clk25mhz_w, clk50mhz_w, clk100mhz_w;
cyc4pll_50_to_25_50_100 pll (
	 .locked      (pll_locked)
	,.clk50mhz_i  (clk50mhz_i)
	,.clk25mhz_o  (clk25mhz_w)
	,.clk50mhz_o  (clk50mhz_w)
	,.clk100mhz_o (clk100mhz_w)
);

wire rst_w, btn_w;
wire irqctrl_rst_rqst_w;
rstctrl #(
	 .RSTDURATION (CLKFREQ50MHZ/1000000) // 1us
	,.RSTTHRESH   (4*CLKFREQ50MHZ) // 4s
) rstctrl (
	 .clk_i (clk50mhz_w)
	,.i     (~rst_n)
	,.o     (rst_w)
	,.pt_o  (btn_w)
	,.rqst_i (irqctrl_rst_rqst_w)
);

localparam CPU_COUNT = `CPU_COUNT;

localparam M_WBPI_CPU     = 0;
localparam M_WBPI_LAST    = M_WBPI_CPU;

// The slaves are listed in the order that lib/wb_mux.sv walks them, from the
// first entry whenever the master switches slave: the memories come first,
// as the program switches between the sram and the sdram far more often than
// it touches a device register; then the interrupt controller, the serial
// device and the ledbtn devices; the default slave must remain the last
// entry, where the walk ends.
localparam S_WBPI_SRAM    = 0;
localparam S_WBPI_SDRAM   = (S_WBPI_SRAM + 1);
localparam S_WBPI_IRQCTRL = (S_WBPI_SDRAM + 1);
localparam S_WBPI_SERIAL  = (S_WBPI_IRQCTRL + 1);
localparam S_WBPI_LEDBTN  = (S_WBPI_SERIAL + 1);
localparam LEDBTN_COUNT   = 8; // Count of ledbtn.
localparam S_WBPI_DEFAULT = (S_WBPI_LEDBTN + LEDBTN_COUNT);

localparam WBPI_MDEVCOUNT = (M_WBPI_LAST + 1);
localparam WBPI_SDEVCOUNT = (S_WBPI_DEFAULT + 1);

localparam SDRAM_MAPSZ = (32*1024*1024);

localparam [0:(WBPI_SDEVCOUNT*2*32)-1] WBPI_SDEVS = {
	/* S_WBPI_SRAM     */ 32'h1000, 32'(`SRAM_KBSIZE*1024),
	/* S_WBPI_SDRAM    */ 32'('h1000+(`SRAM_KBSIZE*1024)), 32'(SDRAM_MAPSZ),
	/* S_WBPI_IRQCTRL  */ 32'hf00,  32'(WORDBITSZ/8),
	/* S_WBPI_SERIAL   */ 32'hf80,  32'(2*(WORDBITSZ/8)),
	/* S_WBPI_LEDBTN+0 */ 32'hd80,  32'(WORDBITSZ/8),
	/* S_WBPI_LEDBTN+1 */ 32'hd90,  32'(WORDBITSZ/8),
	/* S_WBPI_LEDBTN+2 */ 32'hda0,  32'(WORDBITSZ/8),
	/* S_WBPI_LEDBTN+3 */ 32'hdb0,  32'(WORDBITSZ/8),
	/* S_WBPI_LEDBTN+4 */ 32'hdc0,  32'(WORDBITSZ/8),
	/* S_WBPI_LEDBTN+5 */ 32'hdd0,  32'(WORDBITSZ/8),
	/* S_WBPI_LEDBTN+6 */ 32'hde0,  32'(WORDBITSZ/8),
	/* S_WBPI_LEDBTN+7 */ 32'hdf0,  32'(WORDBITSZ/8),
	/* S_WBPI_DEFAULT  */ 32'h0,    32'h0};

localparam WBPI_MAXPENDINGACK     = 32;
localparam WBPI_DNSIZR            = 13'b0111111111110;
localparam WBPI_WORDBITSZ         = `XWORDBITSZ;
localparam WBPI_CLOG2WORDBITSZBY8 = clog2(WBPI_WORDBITSZ/8);
localparam WBPI_ADDRBITSZ         = (WBPI_WORDBITSZ - WBPI_CLOG2WORDBITSZBY8);
localparam WBPI_ADDRLIMIT         = ('h1000+(`SRAM_KBSIZE*1024)+SDRAM_MAPSZ);
localparam WBPI_CLKFREQ           = CLKFREQ50MHZ;
wire wbpi_rst_w = rst_w;
wire wbpi_clk_w = clk50mhz_w;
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

localparam IRQSRCCOUNT = (IRQ_SERIAL +1); // Number of interrupt sources.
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

genvar gen_ledbtn_idx;
generate for (
	gen_ledbtn_idx = 0;
	gen_ledbtn_idx < LEDBTN_COUNT;
	gen_ledbtn_idx = gen_ledbtn_idx + 1) begin :gen_ledbtn

ledbtn ledbtn (

	 .rst_i (wbpi_rst_w)

	,.clk_i (wbpi_clk_w)

	,.btn_i (btn_w)
	,.led_o (led_o[gen_ledbtn_idx])

	,.wb_stb_i   (s_wbpi_stb_w[S_WBPI_LEDBTN + gen_ledbtn_idx])
	,.wb_we_i    (s_wbpi_we_w[S_WBPI_LEDBTN + gen_ledbtn_idx])
	,.wb_addr_i  (s_wbpi_addr_w[S_WBPI_LEDBTN + gen_ledbtn_idx])
	,.wb_sel_i   (s_wbpi_sel_w[S_WBPI_LEDBTN + gen_ledbtn_idx])
	,.wb_dat_i   (s_wbpi_dato_w[S_WBPI_LEDBTN + gen_ledbtn_idx])
	,.wb_bsy_o   (s_wbpi_bsy_w[S_WBPI_LEDBTN + gen_ledbtn_idx])
	,.wb_ack_o   (s_wbpi_ack_w[S_WBPI_LEDBTN + gen_ledbtn_idx])
	,.wb_dat_o   (s_wbpi_dati_w[S_WBPI_LEDBTN + gen_ledbtn_idx])
);
end endgenerate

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
	 .SDRAM_MHZ           (WBPI_CLKFREQ/1000000)
	,.SDRAM_ROW_W         (13)
	,.SDRAM_COL_W         (9)
	,.SDRAM_BANK_W        (2)
	,.SDRAM_CAS_LATENCY   (3)
	,.SDRAM_TARGET        ("ALTERA")
	,.SDRAM_ALTERA_FAMILY ("Cyclone IV E")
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

	,.sdram_clk_o   (sdram_clk_o)
	,.sdram_cke_o   (sdram_cke_o)
	,.sdram_cs_o    (sdram_cs_o)
	,.sdram_ras_o   (sdram_ras_o)
	,.sdram_cas_o   (sdram_cas_o)
	,.sdram_we_o    (sdram_we_o)
	,.sdram_dqm_o   (sdram_dqm_o)
	,.sdram_addr_o  (sdram_addr_o)
	,.sdram_ba_o    (sdram_ba_o)
	,.sdram_data_io (sdram_data_io)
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
