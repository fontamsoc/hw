// SPDX-License-Identifier: GPL-2.0-only
// (c) William Fonkou Tambe

`ifndef CPU_COUNT
`define CPU_COUNT 1
`endif
`ifndef ATOMIC_COHERENCE
`define ATOMIC_COHERENCE 0
`endif
`ifndef XWORDBITSZ
`define XWORDBITSZ 32
`endif
`ifndef SRAM_KBSIZE
`define SRAM_KBSIZE 128
`endif
`ifndef SRAM_INITFILE
`define SRAM_INITFILE "../../../../rv32-sim/apps/coremark/rv32/coremark.32.hex"
`endif

`default_nettype none

`include "lib/xc7pll_12_to_96_96_192.sv"

`include "lib/rstctrl.sv"

`define PURV32M
`define  PUIMULDSP
//`define  PUIDIVDSP
//`define   PUIDIVDSPREG
//`define PURV32ZBA
//`define PURV32ZBB
//`define PURV32ZBC
`define  PUCLMUL1
//`define PURV32ZBS
//`define PURV32ZFINX
//`define  PUFDIVDSP
`define  PUFDIVDSP2
//`define  PUFSQRTDSP
`define  PUFSQRTDSP2
`define PUPREDICTJAL
`define PUPREDICTBRANCH
`define PUPREDICTRET
`define PUEARLYREDIRECTFETCH
`define PUICACHEFILLBYPASS
`define PUICACHERWCHECK
`define PUFWDREG
`include "cpu/ccx.sv"

`include "lib/wb_arbiter.sv"
`include "lib/wb_mux.sv"
`include "lib/wb_dnsizr.sv"

`include "dev/irqctrl.sv"

`include "dev/serial_uart.sv"

`include "dev/sram.sv"

`include "dev/sdram_sdr.sv"

`include "dev/spi.sv"

`include "dev/dfltdev.sv"

module zulua735 (

	 rst_i

	,clk12mhz_i

	// UART signals.
	,uart_rx
	,uart_tx

	// Used in order to keep the tri-color led off.
	,led_red_n
	,led_green_n
	,led_blue_n

	// SD SPI signals.
	,sdspi_sclk_o
	,sdspi_mosi_o
	,sdspi_miso_i
	,sdspi_cs_o

	// SPI flash signals.
	,spiflash_cs_o
	,spiflash_mosi_o
	,spiflash_miso_i
	,spiflash_wp_o
	,spiflash_hold_o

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

input wire rst_i;

(* clock_buffer_type = "BUFG" *)
input wire clk12mhz_i;

// UART signals.
input  wire uart_rx;
output wire uart_tx;

// Used in order to keep the tri-color led off.
output wire led_red_n;
output wire led_green_n;
output wire led_blue_n;
assign led_red_n = 1'b1;
assign led_green_n = 1'b1;
assign led_blue_n = 1'b1;

// SD SPI signals, of the microSD slot, whose card is used in SPI mode: the
// board wires its CLK, CMD, DAT0 and DAT3 only, which SPI mode uses as the
// clock, mosi, miso and the chip select.
output wire sdspi_sclk_o;
output wire sdspi_mosi_o;
input  wire sdspi_miso_i;
output wire sdspi_cs_o;

// SPI flash signals; the clock of the flash is the configuration clock
// CCLK, which STARTUPE2 drives.
output wire spiflash_cs_o;
output wire spiflash_mosi_o;
input  wire spiflash_miso_i;
// W# and HOLD#, active low, held high: the flash is used through single-bit
// commands, hence neither protects nor pauses it whatever its QE bit, and an
// unused-pin pull-down cannot fight its pull-up.
output wire spiflash_wp_o;
output wire spiflash_hold_o;
assign spiflash_wp_o = 1'b1;
assign spiflash_hold_o = 1'b1;

// SDRAM signals, of the AS4C32M16SB-7TCN of 64 MiB.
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

// clk96mhzph_w is clk96mhz_w lagging by 73.125 degrees, a multiple of the
// 5.625 degree step of the PLL: the sdram device forwards it inverted as the
// clock of the sdram chip, which therefore lags clk96mhz_w by 253.125
// degrees, ie: 7.32 ns. It is the step nearest the center of the phases of
// the PLL at which the read data meets the timing of zulua735.xdc, about 62
// to 80 degrees, the windows of the other pads of the sdram chip being wider;
// rv32-zulua735/README.md tells how they were found.
localparam CLKFREQ96MHZ  = 96000000;
localparam CLKFREQ192MHZ = 192000000;
wire pll_locked, clk96mhz_w, clk96mhzph_w, clk192mhz_w;
xc7pll_12_to_96_96_192 #(
	 .CLKOUT1_PHASE (73.125)
) pll (
	 .locked       (pll_locked)
	,.clk12mhz_i   (clk12mhz_i)
	,.clk96mhz_o   (clk96mhz_w)
	,.clk96mhzph_o (clk96mhzph_w)
	,.clk192mhz_o  (clk192mhz_w)
);

// rst_i comes from the button BTN which is active-high; after power-on,
// the soc is held in reset until BTN get pressed once; thereafter,
// resetting the soc requires holding BTN pressed for at least RSTTHRESH.
wire rst_w;
wire irqctrl_rst_rqst_w;
rstctrl #(
	 .RSTDURATION (CLKFREQ96MHZ/1000000) // 1us
	,.RSTTHRESH   (4*CLKFREQ96MHZ) // 4s
) rstctrl (
	 .clk_i (clk96mhz_w)
	,.i     (rst_i)
	,.o     (rst_w)
	,.rqst_i (irqctrl_rst_rqst_w)
);

localparam CPU_COUNT = `CPU_COUNT;
localparam ATOMIC_COHERENCE = `ATOMIC_COHERENCE;

localparam M_WBPI_CPU     = 0;
localparam M_WBPI_LAST    = M_WBPI_CPU;

// The slaves are listed in the order that lib/wb_mux.sv walks them, from the
// first entry whenever the master switches slave: the memories come first,
// as the program switches between the sram and the sdram far more often than
// it touches a device register; then the SPI master of the microSD card and
// that of the flash, whose data word a transfer accesses once per word; then
// the interrupt controller and the serial device; the default slave must
// remain the last entry, where the walk ends.
localparam S_WBPI_SRAM     = 0;
localparam S_WBPI_SDRAM    = (S_WBPI_SRAM + 1);
localparam S_WBPI_SDSPI    = (S_WBPI_SDRAM + 1);
localparam S_WBPI_SPIFLASH = (S_WBPI_SDSPI + 1);
localparam S_WBPI_IRQCTRL  = (S_WBPI_SPIFLASH + 1);
localparam S_WBPI_SERIAL   = (S_WBPI_IRQCTRL + 1);
localparam S_WBPI_DEFAULT  = (S_WBPI_SERIAL + 1);

localparam WBPI_MDEVCOUNT = (M_WBPI_LAST + 1);
localparam WBPI_SDEVCOUNT = (S_WBPI_DEFAULT + 1);

localparam SDRAM_MAPSZ = (64*1024*1024);

localparam [0:(WBPI_SDEVCOUNT*2*32)-1] WBPI_SDEVS = {
	/* S_WBPI_SRAM     */ 32'h1000, 32'(`SRAM_KBSIZE*1024),
	/* S_WBPI_SDRAM    */ 32'('h1000+(`SRAM_KBSIZE*1024)), 32'(SDRAM_MAPSZ),
	/* S_WBPI_SDSPI    */ 32'he00,  32'(2*(WORDBITSZ/8)),
	/* S_WBPI_SPIFLASH */ 32'he40,  32'(2*(WORDBITSZ/8)),
	/* S_WBPI_IRQCTRL  */ 32'hf00,  32'(WORDBITSZ/8),
	/* S_WBPI_SERIAL   */ 32'hf80,  32'(2*(WORDBITSZ/8)),
	/* S_WBPI_DEFAULT  */ 32'h0,    32'h0};

localparam WBPI_MAXPENDINGACK     = 32;
localparam WBPI_DNSIZR            = 7'b0111110;
localparam WBPI_WORDBITSZ         = `XWORDBITSZ;
localparam WBPI_CLOG2WORDBITSZBY8 = clog2(WBPI_WORDBITSZ/8);
localparam WBPI_ADDRBITSZ         = (WBPI_WORDBITSZ - WBPI_CLOG2WORDBITSZBY8);
localparam WBPI_ADDRLIMIT         = ('h1000+(`SRAM_KBSIZE*1024)+SDRAM_MAPSZ);
localparam WBPI_CLKFREQ           = CLKFREQ96MHZ;
wire wbpi_rst_w = rst_w;
wire wbpi_clk_w = clk96mhz_w;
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
localparam IRQ_SDSPI = (IRQ_SERIAL + 1);
localparam IRQ_SPIFLASH = (IRQ_SDSPI + 1);

localparam IRQSRCCOUNT = (IRQ_SPIFLASH +1); // Number of interrupt sources.
localparam IRQDSTCOUNT = CPU_COUNT; // Number of interrupt destinations.
wire [IRQSRCCOUNT -1 : 0] irq_src_stb_w;
wire [IRQSRCCOUNT -1 : 0] irq_src_rdy_w;
wire [IRQDSTCOUNT -1 : 0] irq_dst_stb_w0;
wire [IRQDSTCOUNT -1 : 0] irq_dst_stb_w1;
wire [IRQDSTCOUNT -1 : 0] irq_dst_rdy_w;
wire [IRQDSTCOUNT -1 : 0] irq_dst_pri_w;

localparam ICACHESZ = 16;
localparam DCACHESZ = 16;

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
	,.ATOMIC_COHERENCE (ATOMIC_COHERENCE)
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

	,.spval_i ('h1000+(`SRAM_KBSIZE*1024))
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
	,.BUFSZ       (2048)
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

// The sdram chip is the AS4C32M16SB-7TCN: 4 banks of 8192 rows of 1024
// columns of 16 bits, which 8192 refreshes every 64 ms keep; its datasheet
// asks a power-up wait of 200 us, with which only the first initialization
// after the configuration of the FPGA waits, as a later reset may find a
// row open, which the initialization keeps open for the wait while tRAS
// caps it at 120 us. Its tRCD and tRP of 21 ns and tRFC of 63 ns are met by
// the counts of the device, made for 20 ns and 60 ns, as each command waits
// a clockcycle more than its count: 3 clockcycles, 31.3 ns, from ACTIVE to
// READ or WRITE and from PRECHARGE to ACTIVE, and 8, 83.3 ns, after REFRESH.
// As the clock of the chip lags by the phase above, the read data comes a
// clockcycle later than CAS latency 2 alone gives.
sdram_sdr #(
	 .SDRAM_MHZ         (WBPI_CLKFREQ/1000000)
	,.SDRAM_ROW_W       (13)
	,.SDRAM_COL_W       (10)
	,.SDRAM_BANK_W      (2)
	,.SDRAM_DATA_W      (16)
	,.SDRAM_REFRESH_CNT (8192)
	,.SDRAM_START_US    (200)
	,.SDRAM_RESTART_US  (1)
	,.SDRAM_CAS_LATENCY (2)
	,.SDRAM_READ_DELAY  (1)
	,.SDRAM_TARGET      ("XILINX")
) sdram (

	 .rst_i (wbpi_rst_w)

	,.clk_i       (wbpi_clk_w)
	,.clk_sdram_i (clk96mhzph_w)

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

wire spiflash_sclk_w;

spi #(
	 .WORDBITSZ      (WORDBITSZ)
	,.PHYCLKFREQ     (WBPI_CLKFREQ)
	,.DEFAULTBITRATE (400000)
	,.BUFSZ          (512)
	,.CPOL           (0)
	,.CTRLCSHIGH     (1)
	,.LATESAMPLE     (1)
) spiflash (

	 .rst_i (wbpi_rst_w)

	,.clk_i     (wbpi_clk_w)
	,.clk_phy_i (wbpi_clk_w)

	,.wb_stb_i   (s_wbpi_stb_w[S_WBPI_SPIFLASH])
	,.wb_we_i    (s_wbpi_we_w[S_WBPI_SPIFLASH])
	,.wb_addr_i  (s_wbpi_addr_w[S_WBPI_SPIFLASH])
	,.wb_sel_i   (s_wbpi_sel_w[S_WBPI_SPIFLASH])
	,.wb_dat_i   (s_wbpi_dato_w[S_WBPI_SPIFLASH])
	,.wb_bsy_o   (s_wbpi_bsy_w[S_WBPI_SPIFLASH])
	,.wb_ack_o   (s_wbpi_ack_w[S_WBPI_SPIFLASH])
	,.wb_dat_o   (s_wbpi_dati_w[S_WBPI_SPIFLASH])

	,.irq_stb_o (irq_src_stb_w[IRQ_SPIFLASH])
	,.irq_rdy_i (irq_src_rdy_w[IRQ_SPIFLASH])

	,.sclk_o (spiflash_sclk_w)
	,.mosi_o (spiflash_mosi_o)
	,.miso_i (spiflash_miso_i)
	,.cs_o   (spiflash_cs_o)
);

// The clock of the flash is the configuration clock CCLK, a dedicated pin which
// user logic drives after configuration only through STARTUPE2; its first three
// cycles after configuration only switch CCLK over and are not output, which the
// 32 clock cycles with cs_o high of each control word absorb.
STARTUPE2 #(
	 .PROG_USR      ("FALSE")
	,.SIM_CCLK_FREQ (0.0)
) startupe2 (

	 .CFGCLK  ()
	,.CFGMCLK ()
	,.EOS     ()
	,.PREQ    ()

	,.CLK       (1'b0)
	,.GSR       (1'b0)
	,.GTS       (1'b0)
	,.KEYCLEARB (1'b1)
	,.PACK      (1'b0)

	,.USRCCLKO  (spiflash_sclk_w)
	,.USRCCLKTS (1'b0)

	,.USRDONEO  (1'b1)
	,.USRDONETS (1'b1)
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
