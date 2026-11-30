// SPDX-License-Identifier: GPL-2.0-only
// (c) William Fonkou Tambe

// Framebuffer peripheral.
//
// The device displays frames of WIDTH*HEIGHT pixels, which it reads from
// memory through its master memory interface, from one of BUFCNT buffers
// that follow each other from the address FBADDR, each of WIDTH*HEIGHT
// 32bits words. Its pixel outputs, in the clock domain of "clk_px_i", feed
// a transmitter, ie: dev/fbuf/fbuf_hdmi.sv for a DVI/HDMI display.
//
// A pixel word has the following format
// | X: 8 bits | blue: 8 bits | green: 8 bits | red: 8 bits |, where the
// field "X" is a repeat count: the color of the pixel word fills the next
// ((X+2)&0xff) pixels of the frame, ie: one pixel when "X" is 0xff, the
// value an uncompressed frame uses; a run of pixels of a same color then
// takes a single pixel word, and can span across lines. A frame is read
// from the start of its buffer until its pixels are complete; the "X"
// value 0xfe is reserved.
//
// The device memory mapping is a single word, used to send commands to the
// device.
//
// Commands sent to the device expect following format
// | arg: (WORDBITSZ-2) bits | cmd: 2 bit | where the field "cmd" values
// are CMDDEVRDY(2'b00), CMDGETINFO(2'b01), CMDSETBUF(2'b10) and
// CMDSETINTERRUPT(2'b11). The result of a previously sent command is
// retrieved from the device reading from it and has the following format
// | resp: (WORDBITSZ-2) bits | cmd: 2 bit | where the fields "cmd" and
// "resp" are the command and its result.
// Two memory operations, a write followed by a read are needed to send
// a command to the device and retrieve its result.
// The device has accepted a command only if "cmd" in its result
// is CMDDEVRDY, otherwise sending the command CMDDEVRDY is needed.
//
// The description of commands is as follow:
// 	CMDDEVRDY: Make the device accept a new command.
// 	"resp" in the result gets set to 0.
// 	CMDGETINFO: Get information about the device.
// 	"arg" value encodes which information "resp" in the result gets
// 	set to, as follow:
// 	0: the width of a frame, in pixels.
// 	1: the height of a frame, in pixels.
// 	2: the refresh rate, in frames per second.
// 	3: the count of buffers, BUFCNT.
// 	4: the acceleration version, 1 for the repeat count of pixel words.
// 	5: the address of the first buffer, FBADDR.
// 	6: the count of frames since reset.
// 	7: the count of underruns since reset, ie: of frames which the
// 	device read from a buffer, but whose pixel words came too late.
// 	8: the 16 lsb of the frame sum; the 16 msb get snapshotted.
// 	9: the 16 msb of the frame sum snapshotted by the last "arg" 8.
// 	Any other value: 0.
// 	CMDSETBUF: Select the buffer to display, starting from the next frame.
// 	"arg" value is the index of the buffer, and -1 turns video off,
// 	as any other value does.
// 	"resp" in the result gets set to the index of the buffer, or -1
// 	when "arg" turns video off.
// 	CMDSETINTERRUPT: enable/disable interrupt.
// 	"arg" value when 0 disables interrupt, and when non-null, enables
// 	interrupt.
// 	"resp" in the result gets set to the count of frames since reset.
//
// The device silently drops any command, other than CMDDEVRDY,
// written while the previous command isn't CMDDEVRDY (in other words
// while processing a transaction); CMDDEVRDY is always accepted and
// discards any result not yet retrieved.
// Hence a non-CMDDEVRDY command is the start of a transaction,
// and to insure threadsafety, an atomic read-write must be used to send
// a command to the device until CMDDEVRDY is returned, then another
// atomic read-write sending CMDDEVRDY must be used to retrieve the
// result while making the device ready for the next command.
//
// A frame starts at the end of the last visible line of the previous one,
// ie: at the start of the vertical blanking, during which the device
// starts reading the frame from the buffer selected by the last CMDSETBUF;
// a CMDSETBUF received after a frame start hence takes effect at the
// next one. The count of frames increments at each frame start, the video
// being on or off. The pixel words of a frame which come too late leave
// the rest of that frame black, and count as an underrun.
// The frame sum is the sum modulo 2**32 of the pixel words read for the
// last frame read completely, ie: from the start of its buffer to the
// memory word which completes its pixels, all the pixel words of that
// memory word included; it gets updated at the frame start which follows.
// Since a result carries only (WORDBITSZ-2) bits, the frame sum is
// retrieved in two halves, the snapshot insuring that both come from the
// same frame; another context retrieving it in between would retake the
// snapshot.
//
// On reset, video is off, and the device displays black frames.
//
// On reset, interrupt is disabled, and must be explicitly enabled.
// It prevents an unwanted interrupt after reset.
// When enabled, an interrupt request is raised at the next frame start;
// interrupt gets disabled when the raised interrupt gets acknowledged,
// hence it must be enabled again before each frame start to wait for.

// Parameters:
//
// WORDBITSZ
// 	Width of the slave memory interface.
// 	Must be a power-of-2 and <= 64.
//
// XWORDBITSZ
// 	Width of the master memory interface.
// 	Must be 32 or 64, and is the size of a memory word holding
// 	(XWORDBITSZ/32) pixel words, the first in its lsb.
//
// ADDRLIMIT
// 	Sizes the address of the master memory interface as lib/wb_arbiter.sv
// 	sizes its own, ie: to address ADDRLIMIT bytes and beyond.
//
// WIDTH
// HEIGHT
// REFRESH
// 	Select one of the following frame timings, for which the frequency of
// 	"clk_px_i" must be the one given:
// 	640x480@60: 25.175MHz, which 25.2MHz approaches; with VESA's
// 	negative hsync and vsync.
// 	800x600@72: 50MHz.
// 	1280x720@60: 74.25MHz.
// 	1920x1080@60: 148.5MHz.
//
// BUFSZ
// 	Count of memory words buffered in the clock domain of "clk_i".
// 	It must be a power of 2, and at least 64.
//
// BUFCNT
// 	Count of buffers, at least 1.
//
// FBADDR
// 	Address of the first buffer, as the cpu addresses it;
// 	a multiple of (XWORDBITSZ/8).
//
// M_ADDR_OFFSET
// 	Address offset subtracted from FBADDR for the master memory interface,
// 	ie: the base address of the slave through which the device reads the
// 	buffers, which then sees addresses relative to its own base.

// Ports:
//
// rst_i
// 	This input resets this module when held high
// 	and must be held low for normal operation.
//
// clk_i
// 	Clock input used by the memory interfaces.
//
// clk_px_i
// 	Pixel clock input, used by the pixel outputs.
//
// clk_px_lock_i
// 	High when "clk_px_i" is stable, ie: the lock output of the PLL which
// 	generates it; the clock domain of "clk_px_i" and the reading of frames
// 	are held in reset while it is low, and for 64 clockcycles of "clk_i"
// 	after it rises, which must span eight clockcycles of "clk_px_i".
//
// s_wb_stb_i
// s_wb_we_i
// s_wb_sel_i
// s_wb_dat_i
// s_wb_bsy_o
// s_wb_ack_o
// s_wb_dat_o
// 	Slave memory interface.
//
// m_wb_stb_o
// m_wb_we_o
// m_wb_addr_o
// m_wb_sel_o
// m_wb_dat_o
// m_wb_bsy_i
// m_wb_ack_i
// m_wb_dat_i
// 	Master memory interface, which only reads.
//
// irq_stb_o
// 	This signal is set high to request an interrupt;
// 	an interrupt is raised if enabled, at a frame start.
//
// irq_rdy_i
// 	This signal becomes low when the interrupt request
// 	has been acknowledged, and is used by this module
// 	to lower irq_stb_o and disable interrupt.
//
// urgent_o
// 	High while the memory words buffered for the frame being read run
// 	low, requesting that the other masters of the memory which the device
// 	reads be held off; it is set when fewer than (BUFSZ/8) memory words
// 	are buffered, and cleared from (3*BUFSZ/8) of them.
//
// yield_i
// 	High while another master requests the memory which the device reads;
// 	the device then holds its own requests off from the next clockcycle,
// 	as long as at least (BUFSZ/2) memory words are buffered for the frame
// 	being read, and requests as it otherwise does below that, or once the
// 	signal is low again. It must be held low when unused.
//
// vid_rst_o
// 	Reset of the video, in the clock domain of "clk_i": high while the
// 	reading of frames and the clock domain of "clk_px_i" are held in
// 	reset, as "clk_px_lock_i" describes.
//
// px_rst_o
// 	Reset of the clock domain of "clk_px_i", for the transmitter.
//
// px_hpos_o
// px_vpos_o
// 	Counters of the frame timing, in the clock domain of "clk_px_i",
// 	from (0,0), the first visible pixel of a frame, to the last pixel
// 	of its vertical blanking; the pixel outputs show at the next
// 	clockcycle the pixel which they give.
//
// px_red_o
// px_green_o
// px_blue_o
// px_blank_o
// px_hsync_o
// px_vsync_o
// 	Pixel outputs, in the clock domain of "clk_px_i"; the colors
// 	are null while "px_blank_o" is high.

`include "lib/fifo.sv"
`include "lib/fifo_fwft_async.sv"

module fbuf (

	 rst_i

	,clk_i
	,clk_px_i
	,clk_px_lock_i

	,s_wb_stb_i
	,s_wb_we_i
	,s_wb_sel_i
	,s_wb_dat_i
	,s_wb_bsy_o
	,s_wb_ack_o
	,s_wb_dat_o

	,m_wb_stb_o
	,m_wb_we_o
	,m_wb_addr_o
	,m_wb_sel_o
	,m_wb_dat_o
	,m_wb_bsy_i
	,m_wb_ack_i
	,m_wb_dat_i

	,irq_stb_o
	,irq_rdy_i

	,urgent_o
	,yield_i

	,vid_rst_o

	,px_rst_o
	,px_hpos_o
	,px_vpos_o
	,px_red_o
	,px_green_o
	,px_blue_o
	,px_blank_o
	,px_hsync_o
	,px_vsync_o
);

`include "lib/clog2.sv"

parameter WORDBITSZ     = 32;
parameter XWORDBITSZ    = 32;
parameter ADDRLIMIT     = 'h2000;
parameter WIDTH         = 640;
parameter HEIGHT        = 480;
parameter REFRESH       = 60;
parameter BUFSZ         = 2048;
parameter BUFCNT        = 2;
parameter FBADDR        = 'h1000;
parameter M_ADDR_OFFSET = 0;

localparam CLOG2XWORDBITSZBY8 = clog2(XWORDBITSZ/8);
localparam XADDRBITSZ = (XWORDBITSZ-CLOG2XWORDBITSZBY8);

// -1 account for the msb oring ignored bits, as in lib/wb_arbiter.sv.
localparam XMSBSZIGN = (XWORDBITSZ-clog2(ADDRLIMIT)-1);

localparam XAW = (XADDRBITSZ-XMSBSZIGN);

input wire rst_i;

input wire clk_i;
input wire clk_px_i;
input wire clk_px_lock_i;

input  wire                        s_wb_stb_i;
input  wire                        s_wb_we_i;
input  wire [(WORDBITSZ/8) -1 : 0] s_wb_sel_i;
input  wire [WORDBITSZ -1 : 0]     s_wb_dat_i;
output wire                        s_wb_bsy_o;
output reg                         s_wb_ack_o;
output reg  [WORDBITSZ -1 : 0]     s_wb_dat_o;

output wire                         m_wb_stb_o;
output wire                         m_wb_we_o;
output wire [XAW -1 : 0]            m_wb_addr_o;
output wire [(XWORDBITSZ/8) -1 : 0] m_wb_sel_o;
output wire [XWORDBITSZ -1 : 0]     m_wb_dat_o;
input  wire                         m_wb_bsy_i;
input  wire                         m_wb_ack_i;
input  wire [XWORDBITSZ -1 : 0]     m_wb_dat_i;

output wire irq_stb_o;
input  wire irq_rdy_i;

output reg urgent_o;
input wire yield_i;

output wire vid_rst_o;

output wire        px_rst_o;
output wire [11:0] px_hpos_o;
output wire [11:0] px_vpos_o;
output reg  [7:0]  px_red_o;
output reg  [7:0]  px_green_o;
output reg  [7:0]  px_blue_o;
output reg         px_blank_o;
output reg         px_hsync_o;
output reg         px_vsync_o;

`include "dev/fbuf/fbuf_timing.sv"

localparam SUBCNT   = (XWORDBITSZ/32); // Pixel words per memory word.
localparam PXCNT    = (WIDTH*HEIGHT);
localparam FRMWORDS = (PXCNT/SUBCNT); // Memory words per buffer.

localparam CLOG2PXCNT    = clog2(PXCNT);
localparam CLOG2FRMWORDS = clog2(FRMWORDS);
localparam CLOG2BUFSZ    = clog2(BUFSZ);
localparam CLOG2SUBCNT   = clog2(SUBCNT);

// Memory words in flight at most: the latency of the sdram read pipeline
// when it takes a read every clockcycle.
localparam INFLIGHTMAX = 8;

// Requests stop once the buffered memory words and those in flight
// would fill the buffer, and resume once (BUFSZ/32) of them are missing,
// ie: (1 << CLOG2BUFBURST), which groups requests in bursts.
localparam CLOG2BUFBURST = (CLOG2BUFSZ - 5);

`ifdef SIMULATION_MONITOR
initial begin
	if (H_MAX == 0 || V_MAX == 0) begin
		$display("%m: error: WIDTH, HEIGHT and REFRESH select no frame timing");
		$finish;
	end
	if (XWORDBITSZ != 32 && XWORDBITSZ != 64) begin
		$display("%m: error: XWORDBITSZ neither 32 nor 64");
		$finish;
	end
	if (BUFSZ < 64 || (BUFSZ & (BUFSZ-1)) != 0) begin
		$display("%m: error: BUFSZ not a power of 2 of at least 64");
		$finish;
	end
	if (BUFCNT < 1) begin
		$display("%m: error: BUFCNT null");
		$finish;
	end
	if ((FBADDR % (XWORDBITSZ/8)) != 0 || ((FBADDR - M_ADDR_OFFSET) % (XWORDBITSZ/8)) != 0) begin
		$display("%m: error: FBADDR not a multiple of (XWORDBITSZ/8)");
		$finish;
	end
end
`endif

assign s_wb_bsy_o = 1'b0;

reg                    wb_stb_r;
reg                    wb_we_r;
reg [WORDBITSZ -1 : 0] wb_dat_r;

always_ff @(posedge clk_i) begin
	wb_stb_r <= s_wb_stb_i;
	if (s_wb_stb_i) begin
		wb_we_r <= s_wb_we_i;
		wb_dat_r <= s_wb_dat_i;
	end
	s_wb_ack_o <= wb_stb_r;
end

localparam CMDDEVRDY       = 2'b00;
localparam CMDGETINFO      = 2'b01;
localparam CMDSETBUF       = 2'b10;
localparam CMDSETINTERRUPT = 2'b11;

wire prevcmdisdevrdy = (s_wb_dat_o[1:0] == CMDDEVRDY);

wire prevcmddone = (wb_stb_r && wb_we_r && prevcmdisdevrdy);

wire cmddevrdy  = (wb_stb_r && wb_we_r && wb_dat_r[1:0] == CMDDEVRDY);
wire cmdgetinfo = (prevcmddone && wb_dat_r[1:0] == CMDGETINFO);
wire cmdsetbuf  = (prevcmddone && wb_dat_r[1:0] == CMDSETBUF);
wire cmdsetint  = (prevcmddone && wb_dat_r[1:0] == CMDSETINTERRUPT);

wire [(WORDBITSZ-2) -1 : 0] cmdarg = wb_dat_r[WORDBITSZ -1 : 2];

// ---------------------------------------------------------------------
// Reset of the video: the reading of frames and the clock domain of
// "clk_px_i", held while the pixel clock is not stable, then for
// 64 clockcycles, which also meets the reset of fifo_fwft_async.
// ---------------------------------------------------------------------

(* ASYNC_REG = "TRUE" *) reg [2 -1 : 0] lock_q;
always_ff @(posedge clk_i)
	lock_q <= {lock_q[0], clk_px_lock_i};

reg [7 -1 : 0] vid_rst_cnt;
always_ff @(posedge clk_i) begin
	if (rst_i || !lock_q[1])
		vid_rst_cnt <= 0;
	else if (!vid_rst_cnt[6])
		vid_rst_cnt <= vid_rst_cnt + 1'b1;
end
wire vid_rst = !vid_rst_cnt[6];
assign vid_rst_o = vid_rst;

// ---------------------------------------------------------------------
// Clock domain of "clk_px_i": the frame timing and the display of the
// pixel words, which come with the tag of the frame they belong to.
// ---------------------------------------------------------------------

(* ASYNC_REG = "TRUE" *) reg [2 -1 : 0] px_rst_q;
always_ff @(posedge clk_px_i)
	px_rst_q <= {px_rst_q[0], vid_rst};
wire px_rst = px_rst_q[1];
assign px_rst_o = px_rst;

// The counters start at the first line of the vertical blanking, leaving
// it to the reading of the first frame.
reg [12 -1 : 0] h_pos;
reg [12 -1 : 0] v_pos;
always_ff @(posedge clk_px_i) begin
	if (px_rst) begin
		h_pos <= 0;
		v_pos <= V_REZ;
	end else if (h_pos == (H_MAX-1)) begin
		h_pos <= 0;
		if (v_pos == (V_MAX-1))
			v_pos <= 0;
		else
			v_pos <= v_pos + 1'b1;
	end else
		h_pos <= h_pos + 1'b1;
end
assign px_hpos_o = h_pos;
assign px_vpos_o = v_pos;

wire v_act = (v_pos < V_REZ);
wire px_act = (h_pos < H_REZ && v_act);
// The last visible pixel of a frame, whose display ends the frame.
wire px_last = (h_pos == (H_REZ-1) && v_pos == (V_REZ-1));

// Head of the fifo crossing the pixel words from the clock domain of "clk_i".
wire                  xq_empty;
wire [XWORDBITSZ : 0] xq_data;

reg px_tag; // Tag of the frame being displayed.

wire hd_cur   = (!xq_empty && xq_data[XWORDBITSZ] == px_tag);
wire hd_stale = (!xq_empty && xq_data[XWORDBITSZ] != px_tag);

reg [CLOG2SUBCNT -1 : 0] px_subidx; // Pixel word within the memory word.
reg [8 -1 : 0]           px_repidx; // Pixel within the pixel word's run.

wire [32 -1 : 0] px_w;
generate if (SUBCNT == 1) begin :gen_px_w_1
assign px_w = xq_data[31:0];
end else begin :gen_px_w_n
assign px_w = xq_data[(px_subidx*32) +: 32];
end endgenerate

// The run of a pixel word ends at its ((X+2)&0xff)th pixel, 256th if null.
wire px_repdone = (px_repidx == (px_w[31:24] + 8'd1));
wire px_subdone = (SUBCNT == 1 || px_subidx == (SUBCNT-1));

reg px_under; // The frame being displayed ran out of pixel words.

wire px_show  = (px_act && !px_under && hd_cur);
wire px_starv = (px_act && !px_under && !hd_cur);

// Pixel words of a previous frame are discarded as they come.
wire xq_pop = (hd_stale || (px_show && px_repdone && px_subdone));

reg px_under_last; // Whether the previous frame ran out of pixel words.

always_ff @(posedge clk_px_i) begin
	if (px_rst) begin
		px_tag <= 1'b0;
		px_under <= 1'b0;
		px_under_last <= 1'b0;
	end else if (px_last) begin
		px_tag <= ~px_tag;
		px_under <= 1'b0;
		px_under_last <= (px_under || px_starv);
	end else if (px_starv)
		px_under <= 1'b1;
end

// A run carries over the horizontal blanking, not over the vertical one.
always_ff @(posedge clk_px_i) begin
	if (px_rst || !v_act) begin
		px_subidx <= 0;
		px_repidx <= 0;
	end else if (px_show) begin
		if (px_repdone) begin
			px_repidx <= 0;
			px_subidx <= (px_subdone ? {CLOG2SUBCNT{1'b0}} : (px_subidx + 1'b1));
		end else
			px_repidx <= px_repidx + 1'b1;
	end
end

always_ff @(posedge clk_px_i) begin
	px_red_o   <= (px_show ? px_w[7:0]   : 8'h00);
	px_green_o <= (px_show ? px_w[15:8]  : 8'h00);
	px_blue_o  <= (px_show ? px_w[23:16] : 8'h00);
	px_blank_o <= !px_act;
	px_hsync_o <= ((h_pos >= H_SYNC_START && h_pos < H_SYNC_END) ? SYNC_PULSE : !SYNC_PULSE);
	px_vsync_o <= ((v_pos >= V_SYNC_START && v_pos < V_SYNC_END) ? SYNC_PULSE : !SYNC_PULSE);
end

// ---------------------------------------------------------------------
// Clock domain of "clk_i": the reading of frames.
// ---------------------------------------------------------------------

// A frame start is a change of the tag of the frame being displayed.
(* ASYNC_REG = "TRUE" *) reg [2 -1 : 0] tag_q;
(* ASYNC_REG = "TRUE" *) reg [2 -1 : 0] under_q;
always_ff @(posedge clk_i) begin
	tag_q <= {tag_q[0], px_tag};
	under_q <= {under_q[0], px_under_last};
end

reg dma_tag; // Tag of the frame being read.

wire fs = (!vid_rst && tag_q[1] != dma_tag);

always_ff @(posedge clk_i) begin
	if (vid_rst)
		dma_tag <= 1'b0;
	else if (fs)
		dma_tag <= tag_q[1];
end

// Memory word address of the first buffer, and size of a buffer.
localparam [XAW -1 : 0] DMABASE  = ((FBADDR - M_ADDR_OFFSET) >> CLOG2XWORDBITSZBY8);
localparam [XAW -1 : 0] DMABUFSZ = FRMWORDS;
// Size of a buffer, as the count of the memory words left to request.
localparam [(CLOG2FRMWORDS +1) -1 : 0] DMAWORDS = FRMWORDS;

// Buffer selected by CMDSETBUF, which the frame start takes on.
reg              setbuf_on;
reg [XAW -1 : 0] setbuf_addr;

wire cmdsetbuf_on = (cmdarg < BUFCNT);

integer i;
reg [XAW -1 : 0] cmdsetbuf_addr;
reg [XAW -1 : 0] cmdsetbuf_addr_i;
always_comb begin
	cmdsetbuf_addr = DMABASE;
	cmdsetbuf_addr_i = DMABASE;
	for (i = 1; i < BUFCNT; i = i + 1) begin
		cmdsetbuf_addr_i = (cmdsetbuf_addr_i + DMABUFSZ);
		if (cmdarg == i)
			cmdsetbuf_addr = cmdsetbuf_addr_i;
	end
end

always_ff @(posedge clk_i) begin
	if (rst_i) begin
		// On reset, video is off.
		setbuf_on <= 1'b0;
		setbuf_addr <= DMABASE;
	end else if (cmdsetbuf) begin
		setbuf_on <= cmdsetbuf_on;
		setbuf_addr <= cmdsetbuf_addr;
	end
end

wire pxq_empty;
wire pxq_full;
wire [(CLOG2BUFSZ +1) -1 : 0] pxq_usage;

reg                        dma_on;     // The frame being read is shown.
reg                        dma_done;   // Its pixels are complete.
reg [XAW -1 : 0]           dma_addr;   // Next memory word to request.
reg [(CLOG2FRMWORDS +1) -1 : 0] dma_left;  // Memory words left to request.
reg [(CLOG2PXCNT +1) -1 : 0] dma_pxcnt;    // Pixels of the memory words kept.
reg [4 -1 : 0]             dma_inflight;   // Requests not yet acknowledged.
reg [4 -1 : 0]             dma_drop;       // Acknowledgements to discard.
reg                        dma_fill;       // Requests not held off.
reg                        dma_stb;
reg                        dma_yield_r;    // Requests held off, the device yielding.
reg [32 -1 : 0]            dma_sum;        // Sum of the pixel words kept.

assign m_wb_stb_o  = (dma_stb && !dma_yield_r);
assign m_wb_we_o   = 1'b0;
assign m_wb_addr_o = dma_addr;
assign m_wb_sel_o  = {(XWORDBITSZ/8){1'b1}};
assign m_wb_dat_o  = {XWORDBITSZ{1'b0}};

wire dma_acc = (m_wb_stb_o && !m_wb_bsy_i);

// The acknowledgements come in the order of the requests; those of the
// requests made for a previous frame, or past the pixels of the frame,
// get discarded.
wire dma_keep = (m_wb_ack_i && dma_drop == 0 && !fs);

// Pixels and sum of the pixel words of the memory word acknowledged.
reg [(clog2(256*SUBCNT) +1) -1 : 0] ack_pxcnt;
reg [32 -1 : 0]                     ack_sum;
reg [8 -1 : 0]                      ack_runlen;
integer j;
always_comb begin
	ack_pxcnt = 0;
	ack_sum = 0;
	ack_runlen = 0;
	for (j = 0; j < SUBCNT; j = j + 1) begin
		ack_runlen = (m_wb_dat_i[((j*32)+24) +: 8] + 8'd2);
		ack_pxcnt = (ack_pxcnt + ((ack_runlen == 8'd0) ? 9'd256 : {1'b0, ack_runlen}));
		ack_sum = (ack_sum + m_wb_dat_i[(j*32) +: 32]);
	end
end

wire [(CLOG2PXCNT +1) -1 : 0] dma_pxcnt_nxt = (dma_pxcnt + ack_pxcnt);
wire dma_complete = (dma_keep && dma_pxcnt_nxt >= PXCNT);

wire dma_on_nxt   = (fs ? setbuf_on : dma_on);
wire dma_done_nxt = (fs ? 1'b0 : (dma_done || dma_complete));

// "m_wb_bsy_i" can settle late in the clockcycle, and dma_acc with it: the
// state of the requests which follows is computed for both of its values,
// _nxt0 with no request accepted and _nxt1 with one accepted, between which
// dma_acc only selects.

wire [4 -1 : 0] dma_inflight_nxt0 = (dma_inflight - m_wb_ack_i);
wire [4 -1 : 0] dma_inflight_nxt1 = (dma_inflight + 1'b1 - m_wb_ack_i);
wire [4 -1 : 0] dma_inflight_nxt  = (dma_acc ? dma_inflight_nxt1 : dma_inflight_nxt0);

// Memory words buffered or in flight, the one being accepted excluded,
// and its comparisons with (BUFSZ - (BUFSZ/32)), (BUFSZ-1) and (BUFSZ-2):
// each of these being a run of ones from the msb of a count below BUFSZ,
// the comparisons are reductions, without a carry chain.
wire [(CLOG2BUFSZ +2) -1 : 0] dma_occ = (pxq_usage + dma_inflight);
wire dma_occ_gebufsz   = (|dma_occ[(CLOG2BUFSZ +1) : CLOG2BUFSZ]);
wire dma_occ_msbones   = (&dma_occ[(CLOG2BUFSZ -1) : CLOG2BUFBURST]);
wire dma_occ_geresume  = (dma_occ_gebufsz || dma_occ_msbones);
wire dma_occ_eqresume  = (!dma_occ_gebufsz && dma_occ_msbones && !(|dma_occ[CLOG2BUFBURST -1 : 0]));
wire dma_occ_gebufszm1 = (dma_occ_gebufsz || (&dma_occ[(CLOG2BUFSZ -1) : 0]));
wire dma_occ_gebufszm2 = (dma_occ_gebufsz || (&dma_occ[(CLOG2BUFSZ -1) : 1]));

// Requests resume while at most (BUFSZ - (BUFSZ/32)) memory words are
// buffered or in flight, and stop from (BUFSZ-1) of them, the one being
// accepted included.
wire dma_fill_nxt0 = (fs || !dma_occ_geresume || dma_occ_eqresume) ? 1'b1 :
                     dma_occ_gebufszm1                             ? 1'b0 : dma_fill;
wire dma_fill_nxt1 = (fs || !dma_occ_geresume)                     ? 1'b1 :
                     dma_occ_gebufszm2                             ? 1'b0 : dma_fill;

// Whether memory words of the buffer remain to request.
wire dma_left_gt1  = (|dma_left[CLOG2FRMWORDS : 1]);
wire dma_more_nxt0 = (fs || dma_left_gt1 || dma_left[0]);
wire dma_more_nxt1 = (fs || dma_left_gt1);

// The device yields the memory to its other master while at least half of
// the buffer is full; not at a frame start, the memory words buffered then
// being those of the frame which ended. "yield_i" can settle late in the
// clockcycle too: it only goes into dma_yield_r, which holds the requests
// of the device off from the next clockcycle.
wire dma_yield = (yield_i && !fs && (|pxq_usage[CLOG2BUFSZ : (CLOG2BUFSZ -1)]));

wire dma_run_nxt  = (dma_on_nxt && !dma_done_nxt);
wire dma_stb_nxt0 = (dma_run_nxt && dma_more_nxt0 && dma_inflight_nxt0 < INFLIGHTMAX && dma_fill_nxt0);
wire dma_stb_nxt1 = (dma_run_nxt && dma_more_nxt1 && dma_inflight_nxt1 < INFLIGHTMAX && dma_fill_nxt1);

always_ff @(posedge clk_i) begin
	if (vid_rst) begin
		dma_on <= 1'b0;
		dma_done <= 1'b0;
		dma_addr <= DMABASE;
		dma_left <= DMAWORDS;
		dma_pxcnt <= 0;
		dma_inflight <= 0;
		dma_drop <= 0;
		dma_fill <= 1'b1;
		dma_stb <= 1'b0;
		dma_yield_r <= 1'b0;
		dma_sum <= 0;
	end else begin
		dma_on <= dma_on_nxt;
		dma_done <= dma_done_nxt;
		dma_inflight <= dma_inflight_nxt;
		dma_fill <= (dma_acc ? dma_fill_nxt1 : dma_fill_nxt0);
		dma_stb <= (dma_acc ? dma_stb_nxt1 : dma_stb_nxt0);
		dma_yield_r <= dma_yield;
		if (fs) begin
			dma_addr <= setbuf_addr;
			dma_left <= DMAWORDS;
			dma_pxcnt <= 0;
			dma_sum <= 0;
			// Every request in flight belongs to the previous frame.
			dma_drop <= dma_inflight_nxt;
		end else begin
			if (dma_acc) begin
				dma_addr <= dma_addr + 1'b1;
				dma_left <= dma_left - 1'b1;
			end
			if (dma_keep) begin
				dma_pxcnt <= dma_pxcnt_nxt;
				dma_sum <= dma_sum + ack_sum;
			end
			if (dma_complete)
				// Every request in flight is past the pixels of the frame.
				dma_drop <= dma_inflight_nxt;
			else if (m_wb_ack_i && dma_drop != 0)
				dma_drop <= dma_drop - 1'b1;
		end
	end
end

// Frame start bookkeeping: the count of frames, the frame sum of the
// frame which ended if read completely, and one clockcycle later, to let
// the synchronization of its flag catch up with that of the tag, whether
// it ran out of pixel words.
reg [(WORDBITSZ-2) -1 : 0] frmcnt;
reg [(WORDBITSZ-2) -1 : 0] undercnt;
reg [32 -1 : 0]            frmsum;
reg [16 -1 : 0]            frmsum_snap;
reg                        fs_r;
reg                        fs_on_r;

always_ff @(posedge clk_i) begin
	if (rst_i) begin
		frmcnt <= 0;
		undercnt <= 0;
		frmsum <= 0;
		fs_r <= 1'b0;
		fs_on_r <= 1'b0;
	end else begin
		fs_r <= fs;
		if (fs) begin
			frmcnt <= frmcnt + 1'b1;
			fs_on_r <= dma_on;
			if (dma_done)
				frmsum <= dma_sum;
		end
		if (fs_r && fs_on_r && under_q[1])
			undercnt <= undercnt + 1'b1;
	end
end

always_ff @(posedge clk_i) begin
	if (rst_i)
		frmsum_snap <= 0;
	else if (cmdgetinfo && cmdarg == 8)
		frmsum_snap <= frmsum[31:16];
end

// Fill of the fifo pxq, buffering memory words, then of the fifo xq,
// crossing them, with the tag of the frame being read, into the clock
// domain of "clk_px_i"; pxq is emptied at a frame start, the memory words
// it holds then belonging to the previous frame.

wire [XWORDBITSZ -1 : 0] pxq_data;
wire xq_near_full;
wire xq_full;

wire mv_rd = (!vid_rst && !pxq_empty && !xq_near_full);
reg  mv_v;
reg  mv_tag;
always_ff @(posedge clk_i) begin
	if (vid_rst)
		mv_v <= 1'b0;
	else
		mv_v <= mv_rd;
	mv_tag <= dma_tag;
end

fifo #(
	 .WIDTH (XWORDBITSZ)
	,.DEPTH (BUFSZ)
) pxq (
	 .rst_i (vid_rst || fs)

	,.usage_o (pxq_usage)

	,.clk_read_i   (clk_i)
	,.read_i       (mv_rd)
	,.data_o       (pxq_data)
	,.near_empty_o ()
	,.empty_o      (pxq_empty)

	,.clk_write_i (clk_i)
	,.write_i     (dma_keep)
	,.data_i      (m_wb_dat_i)
	,.near_full_o ()
	,.full_o      (pxq_full)
);

fifo_fwft_async #(
	 .WIDTH (XWORDBITSZ +1)
	,.DEPTH (16)
) xq (
	 .rst_i (vid_rst)

	,.usage_o ()

	,.clk_pop_i    (clk_px_i)
	,.pop_i        (xq_pop)
	,.data_o       (xq_data)
	,.near_empty_o ()
	,.empty_o      (xq_empty)

	,.clk_push_i  (clk_i)
	,.push_i      (mv_v)
	,.data_i      ({mv_tag, pxq_data})
	,.near_full_o (xq_near_full)
	,.full_o      (xq_full)
);

// The memory words buffered run low only once the frame being read
// started being displayed, ie: once they first went past the threshold
// which clears urgent_o, having started from none at the frame start.
reg dma_primed;
always_ff @(posedge clk_i) begin
	if (vid_rst || fs || !dma_on || dma_done) begin
		dma_primed <= 1'b0;
		urgent_o <= 1'b0;
	end else begin
		if (pxq_usage >= ((3*BUFSZ)/8))
			dma_primed <= 1'b1;
		if (dma_primed && pxq_usage < (BUFSZ/8))
			urgent_o <= 1'b1;
		else if (pxq_usage >= ((3*BUFSZ)/8))
			urgent_o <= 1'b0;
	end
end

// ---------------------------------------------------------------------
// Interrupt.
// ---------------------------------------------------------------------

reg irq_en;
reg irq_pend;

assign irq_stb_o = (irq_pend &&
	// Raise intrqst only when the device is ready for the next command,
	// otherwise an interrupt would cause software to send the device a new
	// command while it is not ready, waiting indefinitely for it to be ready.
	prevcmdisdevrdy);

// Register used to detect a falling edge on "irq_rdy_i".
reg  irq_rdy_i_r;
wire irq_rdy_i_negedge = (!irq_rdy_i && irq_rdy_i_r);

always_ff @(posedge clk_i) begin
	irq_rdy_i_r <= irq_rdy_i; // Sampling used for edge detection.
	// Logic enabling/disabling interrupt.
	if (rst_i) begin
		// On reset, interrupt is disabled, and must be explicitly enabled.
		// It prevents unwanted interrupt after reset.
		irq_en <= 1'b0;
		irq_pend <= 1'b0;
	end else if (cmdsetint) begin
		irq_en <= (|cmdarg);
		if (!(|cmdarg))
			irq_pend <= 1'b0;
	end else if (irq_rdy_i_negedge) begin
		irq_en <= 1'b0;
		irq_pend <= 1'b0;
	end else if (irq_en && fs)
		irq_pend <= 1'b1;
end

// ---------------------------------------------------------------------
// Results of commands.
// ---------------------------------------------------------------------

// The constants which the results of commands hold, sized to "resp": a
// part-select of an integer of 32 bits would yield undefined bits beyond
// its 32 bits for a WORDBITSZ of 64.
localparam [(WORDBITSZ-2) -1 : 0] RESPWIDTH   = WIDTH;
localparam [(WORDBITSZ-2) -1 : 0] RESPHEIGHT  = HEIGHT;
localparam [(WORDBITSZ-2) -1 : 0] RESPREFRESH = REFRESH;
localparam [(WORDBITSZ-2) -1 : 0] RESPBUFCNT  = BUFCNT;
localparam [(WORDBITSZ-2) -1 : 0] RESPACCELV  = 1;
localparam [(WORDBITSZ-2) -1 : 0] RESPFBADDR  = FBADDR;

reg [(WORDBITSZ-2) -1 : 0] getinfo;
always_comb begin
	case (cmdarg)
	0:       getinfo = RESPWIDTH;
	1:       getinfo = RESPHEIGHT;
	2:       getinfo = RESPREFRESH;
	3:       getinfo = RESPBUFCNT;
	4:       getinfo = RESPACCELV;
	5:       getinfo = RESPFBADDR;
	6:       getinfo = frmcnt;
	7:       getinfo = undercnt;
	8:       getinfo = {{((WORDBITSZ-2)-16){1'b0}}, frmsum[15:0]};
	9:       getinfo = {{((WORDBITSZ-2)-16){1'b0}}, frmsum_snap};
	default: getinfo = 0;
	endcase
end

always_ff @(posedge clk_i) begin
	if (rst_i || cmddevrdy) begin
		s_wb_dat_o <= {WORDBITSZ{1'b0}};
	end else if (cmdgetinfo) begin
		s_wb_dat_o <= {getinfo, wb_dat_r[1:0]};
	end else if (cmdsetbuf) begin
		s_wb_dat_o <= {(cmdsetbuf_on ? cmdarg : {(WORDBITSZ-2){1'b1}}), wb_dat_r[1:0]};
	end else if (cmdsetint) begin
		s_wb_dat_o <= {frmcnt, wb_dat_r[1:0]};
	end
end

`ifdef SIMULATION_MONITOR
// The requests are held off before the buffer could overflow, and the fill
// of the crossing fifo before it could; report a broken bound.
always_ff @(posedge clk_i) begin
	if (!vid_rst) begin
		if (dma_keep && pxq_full) begin
			$display("%m: error: memory word acknowledged with the buffer full");
			$fflush();
		end
		if (mv_v && xq_full) begin
			$display("%m: error: memory word pushed into the full crossing fifo");
			$fflush();
		end
		if (dma_inflight > INFLIGHTMAX || dma_drop > dma_inflight) begin
			$display("%m: error: %0d requests in flight, %0d to discard", dma_inflight, dma_drop);
			$fflush();
		end
		if (dma_acc && dma_left == 0) begin
			$display("%m: error: memory word requested past the buffer");
			$fflush();
		end
	end
end
`endif

endmodule
