// SPDX-License-Identifier: GPL-2.0-only
// (c) William Fonkou Tambe

// Framebuffer peripheral with a DVI output, HDMI while sound is on.
//
// It is dev/fbuf/fbuf.sv, and, when SNDBUFSZ is non-null, the sound
// peripheral dev/fbuf/fbuf_snd.sv, each documented in its file, followed by
// a DVI transmitter: the TMDS encoding of the pixel outputs of fbuf.sv into
// 10bits characters, sent least significant bit first on three
// differential pairs, blue, green and red, next to a fourth one carrying
// the pixel clock; the blue pair carries hsync and vsync during the
// blanking.
//
// While sound is on, the transmitter sends HDMI, which carries the samples
// in data islands within the blanking: on every line, after a control
// period of 12 characters from the end of the visible pixels, a data
// island of two packets, the first carrying the samples due, from none to
// four, the second, in this order of priority, an Audio Clock Regeneration
// packet, from which the display regenerates the sampling clock from the
// pixel clock, an AVI InfoFrame, an Audio InfoFrame, or none; an AVI and an
// Audio InfoFrame are sent at each frame start and at each switch to HDMI.
// The switch between DVI and HDMI happens at the end of the visible pixels
// of a line: to HDMI at the first line which sees sound on, back to DVI at
// the second of two consecutive lines which see sound off.

// Parameters:
//
// TARGET
// 	"GOWIN" uses OSER10 serializers, clocked by "clk_px_i" and
// 	"clk_px5x_i", and TLVDS_OBUF differential buffers;
// 	"XILINX" uses ODDR serializers clocked by "clk_px5x_i" on both
// 	edges, from dev/fbuf/dvi_serialiser_hdmi.sv, and OBUFDS
// 	differential buffers.
//
// PXCLKFREQ
// 	Frequency of the clock input "clk_px_i" in Hz, from which the
// 	sampling rates derive; ie: 25200000 for 640x480@60.
//
// SNDBUFSZ
// 	Count of samples buffered by the sound peripheral; 0 leaves the sound
// 	peripheral and HDMI out, the transmitter then sending DVI only, and
// 	its slave memory interface, which must then not be mapped, never
// 	acknowledging; otherwise it must be at least 2 and a power of 2.
//
// The other parameters are those of dev/fbuf/fbuf.sv.

// Ports:
//
// clk_px5x_i
// 	Serial clock input, five times the frequency of "clk_px_i"
// 	and in phase with it, ie: "clk_px_i" derives from it;
// 	with "GOWIN", "clk_px_i" must come from it through a CLKDIV.
//
// s_wb_snd_stb_i
// s_wb_snd_we_i
// s_wb_snd_addr_i
// s_wb_snd_sel_i
// s_wb_snd_dat_i
// s_wb_snd_bsy_o
// s_wb_snd_ack_o
// s_wb_snd_dat_o
// 	Slave memory interface of the sound peripheral, whose two words
// 	"s_wb_snd_addr_i" selects.
//
// irq_snd_stb_o
// irq_snd_rdy_i
// 	Interrupt of the sound peripheral.
//
// tmds_p_o
// tmds_n_o
// 	Differential pairs, [0] blue, [1] green, [2] red, [3] the clock.
//
// The other ports are those of dev/fbuf/fbuf.sv, but its pixel outputs
// and the outputs which the transmitter takes.

`include "dev/fbuf/fbuf.sv"
`include "dev/fbuf/fbuf_snd.sv"
`include "dev/fbuf/dvi_tmds_encoder_hdmi.sv"
`include "dev/fbuf/dvi_resync_hdmi.sv"
`include "dev/fbuf/dvi_serialiser_hdmi.sv"

module fbuf_hdmi (

	 rst_i

	,clk_i
	,clk_px_i
	,clk_px5x_i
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

	,s_wb_snd_stb_i
	,s_wb_snd_we_i
	,s_wb_snd_addr_i
	,s_wb_snd_sel_i
	,s_wb_snd_dat_i
	,s_wb_snd_bsy_o
	,s_wb_snd_ack_o
	,s_wb_snd_dat_o

	,irq_snd_stb_o
	,irq_snd_rdy_i

	,tmds_p_o
	,tmds_n_o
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
parameter TARGET        = "GOWIN";
parameter PXCLKFREQ     = 25200000;
parameter SNDBUFSZ      = 0;

localparam CLOG2XWORDBITSZBY8 = clog2(XWORDBITSZ/8);
localparam XADDRBITSZ = (XWORDBITSZ-CLOG2XWORDBITSZBY8);

localparam XMSBSZIGN = (XWORDBITSZ-clog2(ADDRLIMIT)-1);

localparam XAW = (XADDRBITSZ-XMSBSZIGN);

input wire rst_i;

input wire clk_i;
input wire clk_px_i;
input wire clk_px5x_i;
input wire clk_px_lock_i;

input  wire                        s_wb_stb_i;
input  wire                        s_wb_we_i;
input  wire [(WORDBITSZ/8) -1 : 0] s_wb_sel_i;
input  wire [WORDBITSZ -1 : 0]     s_wb_dat_i;
output wire                        s_wb_bsy_o;
output wire                        s_wb_ack_o;
output wire [WORDBITSZ -1 : 0]     s_wb_dat_o;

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

output wire urgent_o;
input  wire yield_i;

input  wire                        s_wb_snd_stb_i;
input  wire                        s_wb_snd_we_i;
input  wire                        s_wb_snd_addr_i;
input  wire [(WORDBITSZ/8) -1 : 0] s_wb_snd_sel_i;
input  wire [WORDBITSZ -1 : 0]     s_wb_snd_dat_i;
output wire                        s_wb_snd_bsy_o;
output wire                        s_wb_snd_ack_o;
output wire [WORDBITSZ -1 : 0]     s_wb_snd_dat_o;

output wire irq_snd_stb_o;
input  wire irq_snd_rdy_i;

output wire [4 -1 : 0] tmds_p_o;
output wire [4 -1 : 0] tmds_n_o;

`include "dev/fbuf/fbuf_timing.sv"

`ifdef SIMULATION_MONITOR
initial begin
	if (TARGET != "GOWIN" && TARGET != "XILINX") begin
		$display("%m: error: TARGET neither \"GOWIN\" nor \"XILINX\"");
		$finish;
	end
	if (SNDBUFSZ != 0 && (H_MAX-H_REZ) < 94) begin
		$display("%m: error: horizontal blanking shorter than 94 pixels");
		$finish;
	end
end
`endif

wire        vid_rst_w;
wire        px_rst_w;
wire [11:0] px_hpos_w;
wire [11:0] px_vpos_w;
wire [7:0]  px_red_w;
wire [7:0]  px_green_w;
wire [7:0]  px_blue_w;
wire        px_blank_w;
wire        px_hsync_w;
wire        px_vsync_w;

fbuf #(
	 .WORDBITSZ     (WORDBITSZ)
	,.XWORDBITSZ    (XWORDBITSZ)
	,.ADDRLIMIT     (ADDRLIMIT)
	,.WIDTH         (WIDTH)
	,.HEIGHT        (HEIGHT)
	,.REFRESH       (REFRESH)
	,.BUFSZ         (BUFSZ)
	,.BUFCNT        (BUFCNT)
	,.FBADDR        (FBADDR)
	,.M_ADDR_OFFSET (M_ADDR_OFFSET)
) fbuf (

	 .rst_i (rst_i)

	,.clk_i         (clk_i)
	,.clk_px_i      (clk_px_i)
	,.clk_px_lock_i (clk_px_lock_i)

	,.s_wb_stb_i (s_wb_stb_i)
	,.s_wb_we_i  (s_wb_we_i)
	,.s_wb_sel_i (s_wb_sel_i)
	,.s_wb_dat_i (s_wb_dat_i)
	,.s_wb_bsy_o (s_wb_bsy_o)
	,.s_wb_ack_o (s_wb_ack_o)
	,.s_wb_dat_o (s_wb_dat_o)

	,.m_wb_stb_o  (m_wb_stb_o)
	,.m_wb_we_o   (m_wb_we_o)
	,.m_wb_addr_o (m_wb_addr_o)
	,.m_wb_sel_o  (m_wb_sel_o)
	,.m_wb_dat_o  (m_wb_dat_o)
	,.m_wb_bsy_i  (m_wb_bsy_i)
	,.m_wb_ack_i  (m_wb_ack_i)
	,.m_wb_dat_i  (m_wb_dat_i)

	,.irq_stb_o (irq_stb_o)
	,.irq_rdy_i (irq_rdy_i)

	,.urgent_o (urgent_o)
	,.yield_i  (yield_i)

	,.vid_rst_o (vid_rst_w)

	,.px_rst_o   (px_rst_w)
	,.px_hpos_o  (px_hpos_w)
	,.px_vpos_o  (px_vpos_w)
	,.px_red_o   (px_red_w)
	,.px_green_o (px_green_w)
	,.px_blue_o  (px_blue_w)
	,.px_blank_o (px_blank_w)
	,.px_hsync_o (px_hsync_w)
	,.px_vsync_o (px_vsync_w)
);

// The control signals of the green and red pairs, aligned with the pixel
// outputs, {CTL1, CTL0} and {CTL3, CTL2}, which the preambles of HDMI set;
// and the characters replacing those of the encoders, aligned with them:
// the guard bands and the data of the data islands.
wire [2 -1 : 0]  ctl_g_w;
wire [2 -1 : 0]  ctl_r_w;
wire             ovr_w;
wire [10 -1 : 0] ovr_chr_w [3];

// The sampling rates, as dev/fbuf/fbuf_snd.sv gives them.
localparam RATE32 = 2'd0;
localparam RATE44 = 2'd1;
localparam RATE48 = 2'd2;

// The functions of the transmitter of HDMI.

// IEC 60958 channel status bit of the frame "f" of a block of 192, of the
// left channel, or the right one when "r" is high, the sampling rate being
// "rate"; the channel status is in the consumer format, as follow: byte 0
// 0x04, no copyright; byte 1 0x00, general category; byte 2 0x10 for the
// left channel, 0x20 for the right one; byte 3 the sampling rate, 0x03 for
// 32000, 0x00 for 44100, 0x02 for 48000; byte 4 0x02, 16bits samples; the
// other bytes null.
function automatic iec_cs (input [8 -1 : 0] f, input r, input [2 -1 : 0] rate);
	case (f)
	8'd2:    iec_cs = 1'b1;
	8'd20:   iec_cs = !r;
	8'd21:   iec_cs = r;
	8'd24:   iec_cs = (rate == RATE32);
	8'd25:   iec_cs = (rate != RATE44);
	8'd33:   iec_cs = 1'b1;
	default: iec_cs = 1'b0;
	endcase
endfunction

// Subpacket of an Audio Clock Regeneration packet.
function automatic [56 -1 : 0] acr_sub (input [20 -1 : 0] cts, input [20 -1 : 0] n);
	acr_sub = {n[7:0], n[15:8], {4'h0, n[19:16]}, cts[7:0], cts[15:8], {4'h0, cts[19:16]}, 8'h00};
endfunction

// Step of the BCH codes of the packets, of generator x^8+x^7+x^6+1, bit
// "b" next.
function automatic [8 -1 : 0] bch (input [8 -1 : 0] e, input b);
	bch = ((e >> 1) ^ ((e[0] ^ b) ? 8'h83 : 8'h00));
endfunction

// TMDS Error Reduction Coding of 4 bits.
function automatic [10 -1 : 0] terc4 (input [4 -1 : 0] d);
	case (d)
	4'h0:    terc4 = 10'b1010011100;
	4'h1:    terc4 = 10'b1001100011;
	4'h2:    terc4 = 10'b1011100100;
	4'h3:    terc4 = 10'b1011100010;
	4'h4:    terc4 = 10'b0101110001;
	4'h5:    terc4 = 10'b0100011110;
	4'h6:    terc4 = 10'b0110001110;
	4'h7:    terc4 = 10'b0100111100;
	4'h8:    terc4 = 10'b1011001100;
	4'h9:    terc4 = 10'b0100111001;
	4'ha:    terc4 = 10'b0110011100;
	4'hb:    terc4 = 10'b1011000110;
	4'hc:    terc4 = 10'b1010001110;
	4'hd:    terc4 = 10'b1001110001;
	4'he:    terc4 = 10'b0101100011;
	default: terc4 = 10'b1011000011;
	endcase
endfunction

generate if (SNDBUFSZ != 0) begin :gen_snd

	wire          on_w;
	wire          run_w;
	wire [2 -1:0] rate_w;
	wire          take_w;
	wire          busy_w;
	wire [32-1:0] smp_w;

	fbuf_snd #(
		 .WORDBITSZ (WORDBITSZ)
		,.PXCLKFREQ (PXCLKFREQ)
		,.SNDBUFSZ  (SNDBUFSZ)
	) snd (

		 .rst_i (rst_i)

		,.clk_i    (clk_i)
		,.clk_px_i (clk_px_i)

		,.vid_rst_i (vid_rst_w)
		,.px_rst_i  (px_rst_w)

		,.wb_stb_i  (s_wb_snd_stb_i)
		,.wb_we_i   (s_wb_snd_we_i)
		,.wb_addr_i (s_wb_snd_addr_i)
		,.wb_sel_i  (s_wb_snd_sel_i)
		,.wb_dat_i  (s_wb_snd_dat_i)
		,.wb_bsy_o  (s_wb_snd_bsy_o)
		,.wb_ack_o  (s_wb_snd_ack_o)
		,.wb_dat_o  (s_wb_snd_dat_o)

		,.irq_stb_o (irq_snd_stb_o)
		,.irq_rdy_i (irq_snd_rdy_i)

		,.px_on_o   (on_w)
		,.px_run_o  (run_w)
		,.px_rate_o (rate_w)
		,.px_take_i (take_w)
		,.px_busy_i (busy_w)
		,.px_smp_o  (smp_w)
	);

	// -------------------------------------------------------------
	// Clock domain of "clk_px_i": the position "x", "y" of the frame
	// timing leads the pixel outputs by a clockcycle; what is
	// computed from it gets registered aligned with them.
	// -------------------------------------------------------------

	wire [12 -1 : 0] x = px_hpos_w;
	wire [12 -1 : 0] y = px_vpos_w;

	// The data island of a line: 4 control characters, its preamble,
	// the guard band leading its two packets of 32 characters, and
	// the guard band trailing them.
	localparam [12 -1 : 0] X_IPRE = (H_REZ + 4);
	localparam [12 -1 : 0] X_ILG  = (H_REZ + 12);
	localparam [12 -1 : 0] X_PKT  = (H_REZ + 14);
	localparam [12 -1 : 0] X_ITG  = (H_REZ + 78);
	localparam [12 -1 : 0] X_IEND = (H_REZ + 80);
	// The preamble and the guard band of the video, at the end of a
	// line which a visible line follows.
	localparam [12 -1 : 0] X_VPRE = (H_MAX - 10);
	localparam [12 -1 : 0] X_VG   = (H_MAX - 2);

	// The mode, latched at the last visible pixel of each line, which
	// none of the elements of HDMI straddles: HDMI from the first line
	// seeing sound on, DVI from the second of two consecutive lines
	// seeing sound off.
	reg hdmi;
	reg hdmi_off;
	wire hdmi_latch = (x == (H_REZ-1));
	always_ff @(posedge clk_px_i) begin
		if (px_rst_w) begin
			hdmi <= 1'b0;
			hdmi_off <= 1'b1;
		end else if (hdmi_latch) begin
			hdmi_off <= !on_w;
			if (on_w)
				hdmi <= 1'b1;
			else if (hdmi_off)
				hdmi <= 1'b0;
		end
	end

	// The sampling clock: K ticks every CTS clockcycles, ie: a rate of
	// (K*PXCLKFREQ/CTS), which is the clock that the display
	// regenerates from the N and CTS of the Audio Clock Regeneration
	// packets, N being 128*K; the rate is exact when PXCLKFREQ is a
	// multiple of 9000.
	localparam CTS32 = ((PXCLKFREQ + 500) / 1000);
	localparam CTS44 = ((PXCLKFREQ + 450) / 900);
	localparam CTS48 = CTS32;
	localparam CTSBITS = clog2(CTS44 + 1);
	localparam [6 -1 : 0] K32 = 32;
	localparam [6 -1 : 0] K44 = 49;
	localparam [6 -1 : 0] K48 = 48;
	localparam [CTSBITS -1 : 0] CTSK32 = (CTS32 - K32);
	localparam [CTSBITS -1 : 0] CTSK44 = (CTS44 - K44);
	localparam [CTSBITS -1 : 0] CTSK48 = (CTS48 - K48);

	wire [6 -1 : 0]       k_w    = ((rate_w == RATE32) ? K32 : (rate_w == RATE44) ? K44 : K48);
	wire [CTSBITS -1 : 0] ctsk_w = ((rate_w == RATE32) ? CTSK32 : (rate_w == RATE44) ? CTSK44 : CTSK48);

	reg [CTSBITS -1 : 0] acc;
	wire tick = (run_w && acc >= ctsk_w);
	always_ff @(posedge clk_px_i) begin
		if (px_rst_w || !run_w)
			acc <= 0;
		else if (tick)
			acc <= (acc - ctsk_w);
		else
			acc <= (acc + k_w);
	end

	// An Audio Clock Regeneration packet is due at the start of the
	// stream, then every K ticks.
	reg            run_r;
	reg [6 -1 : 0] acr_tk;
	reg            acr_due;
	wire acr_tick = (tick && acr_tk == (k_w - 1'b1));
	always_ff @(posedge clk_px_i) begin
		if (px_rst_w || !run_w) begin
			run_r <= 1'b0;
			acr_tk <= 0;
		end else begin
			run_r <= 1'b1;
			if (tick)
				acr_tk <= (acr_tick ? 6'd0 : (acr_tk + 1'b1));
		end
	end

	// At the commit of an HDMI line, the samples due, at most four,
	// are taken for its audio sample packet, a clockcycle each.
	wire commit = (hdmi && x == H_REZ);

	reg  [3 -1 : 0] due;
	wire [3 -1 : 0] due_take = ((!run_w || !commit) ? 3'd0 : (due > 3'd4) ? 3'd4 : due);
	always_ff @(posedge clk_px_i) begin
		if (px_rst_w || !run_w)
			due <= 0;
		else if (!(tick && due == 3'd7 && due_take == 0))
			due <= ((due - due_take) + tick);
	end

	reg [3 -1 : 0] smpcnt; // Samples of the audio sample packet.
	reg [3 -1 : 0] takecnt; // Samples left to take.
	always_ff @(posedge clk_px_i) begin
		if (px_rst_w) begin
			smpcnt <= 0;
			takecnt <= 0;
		end else if (commit) begin
			smpcnt <= due_take;
			takecnt <= due_take;
		end else if (takecnt != 0)
			takecnt <= takecnt - 1'b1;
	end

	assign take_w = (takecnt != 0);
	assign busy_w = (takecnt != 0);

	// The samples taken, at the next clockcycle, into the slots of the
	// audio sample packet, with their IEC 60958 framing: the frame
	// within the block of 192, the channel status bit of the frame,
	// and the parity.
	reg            smpv;
	reg [2 -1 : 0] smpidx;
	always_ff @(posedge clk_px_i) begin
		smpv <= (!px_rst_w && take_w);
		smpidx <= (smpcnt - takecnt);
	end

	// The block restarts with the stream, the samples of a commit which
	// the stop of the stream interrupts keeping the framing.
	reg [8 -1 : 0] iecfrm;
	always_ff @(posedge clk_px_i) begin
		if (px_rst_w || (run_w && !run_r))
			iecfrm <= 0;
		else if (smpv)
			iecfrm <= ((iecfrm == 8'd191) ? 8'd0 : (iecfrm + 1'b1));
	end

	wire smp_cl = iec_cs(iecfrm, 1'b0, rate_w);
	wire smp_cr = iec_cs(iecfrm, 1'b1, rate_w);

	// The B flags of the slots, ie: their sample starts a block, from the
	// slots further below.
	wire [4 -1 : 0] slot_b;

	// The packet of the second slot of the data island, decided at the
	// commit; the InfoFrames are due at each frame start and at each
	// switch to HDMI.
	localparam PKTNULL = 2'd0;
	localparam PKTACR  = 2'd1;
	localparam PKTAVI  = 2'd2;
	localparam PKTAIF  = 2'd3;

	reg [2 -1 : 0] pkt1;
	reg [2 -1 : 0] pkt1_rate;
	reg            avi_due;
	reg            aif_due;
	always_ff @(posedge clk_px_i) begin
		if (commit) begin
			pkt1 <= (acr_due ? PKTACR : avi_due ? PKTAVI : aif_due ? PKTAIF : PKTNULL);
			pkt1_rate <= rate_w;
		end
		if (px_rst_w) begin
			avi_due <= 1'b0;
			aif_due <= 1'b0;
		end else if (hdmi_latch && ((on_w && !hdmi) || y == V_REZ)) begin
			avi_due <= 1'b1;
			aif_due <= 1'b1;
		end else if (commit && !acr_due) begin
			if (avi_due)
				avi_due <= 1'b0;
			else
				aif_due <= 1'b0;
		end
		if (px_rst_w || !run_w)
			acr_due <= 1'b0;
		else if (!run_r || acr_tick)
			acr_due <= 1'b1;
		else if (commit)
			acr_due <= 1'b0;
	end

	// The contents of the packets: a header of three bytes, {HB2, HB1,
	// HB0}, and four subpackets of seven bytes, {SB6, ..., SB0}, each
	// sent from the lsb, followed by its BCH parity byte.
	localparam [24 -1 : 0] HDRACR = 24'h000001;
	localparam [24 -1 : 0] HDRAVI = 24'h0d0282;
	localparam [24 -1 : 0] HDRAIF = 24'h0a0184;

	localparam [56 -1 : 0] SUBACR32 = acr_sub(CTS32, 4096);
	localparam [56 -1 : 0] SUBACR44 = acr_sub(CTS44, 6272);
	localparam [56 -1 : 0] SUBACR48 = acr_sub(CTS48, 6144);

	// AVI InfoFrame, version 2: RGB, no bar nor active format data,
	// the picture aspect ratio of the frame timing, IT content of full
	// quantization range, its VIC if any.
	localparam [8 -1 : 0] AVIPB1 = 8'h00;
	localparam [8 -1 : 0] AVIPB2 = ((WIDTH == 1280 || WIDTH == 1920) ? 8'h28 : 8'h18);
	localparam [8 -1 : 0] AVIPB3 = 8'h88;
	localparam [8 -1 : 0] AVIPB4 = ((WIDTH == 640) ? 8'd1 : (WIDTH == 1280) ? 8'd4 : (WIDTH == 1920) ? 8'd16 : 8'd0);
	localparam [8 -1 : 0] AVIPB5 = 8'h00;
	localparam [8 -1 : 0] AVIPB0 = (8'h00 - (HDRAVI[7:0] + HDRAVI[15:8] + HDRAVI[23:16] +
		AVIPB1 + AVIPB2 + AVIPB3 + AVIPB4 + AVIPB5));
	localparam [56 -1 : 0] SUBAVI0 = {8'h00, AVIPB5, AVIPB4, AVIPB3, AVIPB2, AVIPB1, AVIPB0};

	// Audio InfoFrame: two channels, the coding, the sampling rate and
	// the sample size those of the stream.
	localparam [8 -1 : 0] AIFPB1 = 8'h01;
	localparam [8 -1 : 0] AIFPB0 = (8'h00 - (HDRAIF[7:0] + HDRAIF[15:8] + HDRAIF[23:16] + AIFPB1));
	localparam [56 -1 : 0] SUBAIF0 = {40'h0, AIFPB1, AIFPB0};

	// The packet being sent: the character "pktchr" of the first or the
	// second, from the start of the packets.
	wire [12 -1 : 0] pktx   = (x - X_PKT);
	wire [5 -1 : 0]  pktchr = pktx[4:0];
	wire             pktsnd = pktx[5];

	// The header bit and the bits 2*pktchr and 2*pktchr+1 of each
	// subpacket, ahead of their parity.
	wire [4 -1 : 0] smppresent = {(smpcnt > 3), (smpcnt > 2), (smpcnt > 1), (smpcnt > 0)};

	wire [24 -1 : 0] hdr0 = ((smpcnt == 0) ? 24'h0 :
		{(slot_b & smppresent), 4'b0000, 4'b0000, smppresent, 8'h02});
	wire [24 -1 : 0] hdr1 = ((pkt1 == PKTACR) ? HDRACR : (pkt1 == PKTAVI) ? HDRAVI :
		(pkt1 == PKTAIF) ? HDRAIF : 24'h0);
	wire [32 -1 : 0] hdr = {8'h00, (pktsnd ? hdr1 : hdr0)};
	wire hdrbit = hdr[pktchr];

	wire [56 -1 : 0] subacr = ((pkt1_rate == RATE32) ? SUBACR32 : (pkt1_rate == RATE44) ? SUBACR44 : SUBACR48);

	// BCH(64,56) of each subpacket, BCH(32,24) of the header, computed
	// as their bits get sent, then sent in place of the bits.
	wire in_pkt = (hdmi && x >= X_PKT && x < X_ITG);
	wire subdat = (pktchr < 28);
	wire hdrdat = (pktchr < 24);

	reg  [8 -1 : 0] bch_hdr;
	wire [2 -1 : 0] pktbits [4];

	genvar gen_slot_idx;
	for (gen_slot_idx = 0; gen_slot_idx < 4; gen_slot_idx = gen_slot_idx + 1) begin :gen_slot

		// The sample of the slot.
		reg [16 -1 : 0] l;
		reg [16 -1 : 0] r;
		reg             cl;
		reg             cr;
		reg             pl;
		reg             pr;
		reg             b;
		always_ff @(posedge clk_px_i) begin
			if (smpv && smpidx == gen_slot_idx) begin
				l <= smp_w[15:0];
				r <= smp_w[31:16];
				cl <= smp_cl;
				cr <= smp_cr;
				// Even parity of the sample, V, U and C.
				pl <= ((^smp_w[15:0]) ^ smp_cl);
				pr <= ((^smp_w[31:16]) ^ smp_cr);
				b <= (iecfrm == 0);
			end
		end
		assign slot_b[gen_slot_idx] = b;

		// The subpacket of the audio sample packet, and that of the
		// packet of the second slot; the samples take the 16 msb of
		// their 24 bits.
		wire [64 -1 : 0] sub0 = {8'h00, (smppresent[gen_slot_idx] ?
			{pr, cr, 2'b00, pl, cl, 2'b00, r, 8'h00, l, 8'h00} : 56'h0)};
		wire [64 -1 : 0] sub1 = {8'h00,
			((pkt1 == PKTACR) ? subacr :
			 (pkt1 == PKTAVI && gen_slot_idx == 0) ? SUBAVI0 :
			 (pkt1 == PKTAIF && gen_slot_idx == 0) ? SUBAIF0 : 56'h0)};
		wire [2 -1 : 0] subbits = (pktsnd ?
			sub1[{pktchr, 1'b0} +: 2] : sub0[{pktchr, 1'b0} +: 2]);

		reg [8 -1 : 0] bch_sub;
		always_ff @(posedge clk_px_i) begin
			if (!in_pkt || pktchr == 5'd31)
				bch_sub <= 0;
			else if (subdat)
				bch_sub <= bch(bch(bch_sub, subbits[0]), subbits[1]);
			else
				bch_sub <= (bch_sub >> 2);
		end
		assign pktbits[gen_slot_idx] = (subdat ? subbits : bch_sub[1:0]);
	end

	always_ff @(posedge clk_px_i) begin
		if (!in_pkt || pktchr == 5'd31)
			bch_hdr <= 0;
		else if (hdrdat)
			bch_hdr <= bch(bch_hdr, hdrbit);
		else
			bch_hdr <= (bch_hdr >> 1);
	end

	wire pkthdr = (hdrdat ? hdrbit : bch_hdr[0]);

	// The elements of HDMI, aligned with the pixel outputs: the control
	// signals of the preambles, the guard bands, and the data of the
	// packets, the TERC4 nibbles of the green and red pairs from the
	// even and odd bits of the subpackets, and the bits 3 and 2 of that
	// of the blue pair, its bits 1 and 0 being vsync and hsync; its bit
	// 3 is 0 at the first character of the packets only.
	wire nxt_vis = (y == (V_MAX-1) || y < (V_REZ-1));

	reg [2 -1 : 0] ctl_g;
	reg [2 -1 : 0] ctl_r;
	reg            igb;
	reg            vgb;
	reg            pkt;
	reg [4 -1 : 0] pkt_g;
	reg [4 -1 : 0] pkt_r;
	reg            pkt_b3;
	reg            pkt_b2;
	always_ff @(posedge clk_px_i) begin
		if (px_rst_w) begin
			ctl_g <= 2'b00;
			ctl_r <= 2'b00;
			igb <= 1'b0;
			vgb <= 1'b0;
			pkt <= 1'b0;
		end else begin
			// Preambles: CTL0 for the video, CTL0 and CTL2 for a data
			// island.
			ctl_g <= {1'b0, (hdmi && ((x >= X_IPRE && x < X_ILG) || (nxt_vis && x >= X_VPRE && x < X_VG)))};
			ctl_r <= {1'b0, (hdmi && x >= X_IPRE && x < X_ILG)};
			igb <= (hdmi && ((x >= X_ILG && x < X_PKT) || (x >= X_ITG && x < X_IEND)));
			vgb <= (hdmi && nxt_vis && x >= X_VG);
			pkt <= in_pkt;
		end
		pkt_g <= {pktbits[3][0], pktbits[2][0], pktbits[1][0], pktbits[0][0]};
		pkt_r <= {pktbits[3][1], pktbits[2][1], pktbits[1][1], pktbits[0][1]};
		pkt_b3 <= (pktx[5:0] != 0);
		pkt_b2 <= pkthdr;
	end

	assign ctl_g_w = ctl_g;
	assign ctl_r_w = ctl_r;

	// The guard bands: that of the video, 10'b1011001100 on the blue
	// and red pairs, 10'b0100110011 on the green one; that of a data
	// island, 10'b0100110011 on the green and red pairs, the TERC4 of
	// {1, 1, vsync, hsync} on the blue one.
	localparam [10 -1 : 0] GB0 = 10'b1011001100;
	localparam [10 -1 : 0] GB1 = 10'b0100110011;

	reg             ovr;
	reg [10 -1 : 0] ovr_chr0;
	reg [10 -1 : 0] ovr_chr1;
	reg [10 -1 : 0] ovr_chr2;
	always_ff @(posedge clk_px_i) begin
		if (px_rst_w)
			ovr <= 1'b0;
		else
			ovr <= (igb || vgb || pkt);
		ovr_chr0 <= (vgb ? GB0 : terc4({(igb || pkt_b3), (igb || pkt_b2), px_vsync_w, px_hsync_w}));
		ovr_chr1 <= ((vgb || igb) ? GB1 : terc4(pkt_g));
		ovr_chr2 <= (vgb ? GB0 : igb ? GB1 : terc4(pkt_r));
	end

	assign ovr_w = ovr;
	assign ovr_chr_w[0] = ovr_chr0;
	assign ovr_chr_w[1] = ovr_chr1;
	assign ovr_chr_w[2] = ovr_chr2;

end else begin :gen_nosnd

	assign s_wb_snd_bsy_o = 1'b0;
	assign s_wb_snd_ack_o = 1'b0;
	assign s_wb_snd_dat_o = {WORDBITSZ{1'b0}};

	assign irq_snd_stb_o = 1'b0;

	assign ctl_g_w = 2'b00;
	assign ctl_r_w = 2'b00;
	assign ovr_w = 1'b0;
	assign ovr_chr_w[0] = 10'b0;
	assign ovr_chr_w[1] = 10'b0;
	assign ovr_chr_w[2] = 10'b0;

end endgenerate

// The 10bits characters of the pairs, [3] the clock: five bits high,
// then five bits low, making a rising edge at the start of each.
wire [10 -1 : 0] tmds_w [4];

wire [10 -1 : 0] enc_w [3];

dvi_tmds_encoder tmds_blue (
	 .clk     (clk_px_i)
	,.reset   (px_rst_w)
	,.data    (px_blue_w)
	,.c       ({px_vsync_w, px_hsync_w})
	,.blank   (px_blank_w)
	,.encoded (enc_w[0])
);

dvi_tmds_encoder tmds_green (
	 .clk     (clk_px_i)
	,.reset   (px_rst_w)
	,.data    (px_green_w)
	,.c       (ctl_g_w)
	,.blank   (px_blank_w)
	,.encoded (enc_w[1])
);

dvi_tmds_encoder tmds_red (
	 .clk     (clk_px_i)
	,.reset   (px_rst_w)
	,.data    (px_red_w)
	,.c       (ctl_r_w)
	,.blank   (px_blank_w)
	,.encoded (enc_w[2])
);

assign tmds_w[0] = (ovr_w ? ovr_chr_w[0] : enc_w[0]);
assign tmds_w[1] = (ovr_w ? ovr_chr_w[1] : enc_w[1]);
assign tmds_w[2] = (ovr_w ? ovr_chr_w[2] : enc_w[2]);
assign tmds_w[3] = 10'b0000011111;

generate if (TARGET == "GOWIN") begin :gen_gowin

	genvar gen_tmds_idx;
	for (gen_tmds_idx = 0; gen_tmds_idx < 4; gen_tmds_idx = gen_tmds_idx + 1) begin :gen_tmds

		wire serial_w;

		// D0 is sent first.
		OSER10 #(
			 .GSREN ("false")
			,.LSREN ("true")
		) oser10 (
			 .D0    (tmds_w[gen_tmds_idx][0])
			,.D1    (tmds_w[gen_tmds_idx][1])
			,.D2    (tmds_w[gen_tmds_idx][2])
			,.D3    (tmds_w[gen_tmds_idx][3])
			,.D4    (tmds_w[gen_tmds_idx][4])
			,.D5    (tmds_w[gen_tmds_idx][5])
			,.D6    (tmds_w[gen_tmds_idx][6])
			,.D7    (tmds_w[gen_tmds_idx][7])
			,.D8    (tmds_w[gen_tmds_idx][8])
			,.D9    (tmds_w[gen_tmds_idx][9])
			,.PCLK  (clk_px_i)
			,.FCLK  (clk_px5x_i)
			,.RESET (px_rst_w)
			,.Q     (serial_w)
		);

		TLVDS_OBUF tlvds_obuf (
			 .I  (serial_w)
			,.O  (tmds_p_o[gen_tmds_idx])
			,.OB (tmds_n_o[gen_tmds_idx])
		);
	end

end else if (TARGET == "XILINX") begin :gen_xilinx

	// The characters cross into the clock domain of "clk_px5x_i", reset
	// asynchronously, where a toggle of "clk_px_i" captures them 2 to 3
	// clockcycles after their update; each is then shifted out 2 bits per
	// clockcycle, least significant first, from the clockcycle after the
	// pattern of the clock pair, rotating 2 bits per clockcycle, matches
	// 10'b0001111100.

	reg toggle_q;
	always_ff @(posedge clk_px_i or posedge px_rst_w) begin
		if (px_rst_w)
			toggle_q <= 1'b0;
		else
			toggle_q <= ~toggle_q;
	end

	wire toggle_x5_w;
	dvi_resync resync (
		 .clk_i   (clk_px5x_i)
		,.rst_i   (px_rst_w)
		,.async_i (toggle_q)
		,.sync_o  (toggle_x5_w)
	);

	reg toggle_x5_q;
	always_ff @(posedge clk_px5x_i or posedge px_rst_w) begin
		if (px_rst_w)
			toggle_x5_q <= 1'b0;
		else
			toggle_x5_q <= toggle_x5_w;
	end

	wire capture_w = (toggle_x5_w ^ toggle_x5_q);

	reg [10 -1 : 0] clock_q;
	reg             strobe_q;
	always_ff @(posedge clk_px5x_i or posedge px_rst_w) begin
		if (px_rst_w) begin
			clock_q <= 10'b0000011111;
			strobe_q <= 1'b0;
		end else begin
			clock_q <= {clock_q[1:0], clock_q[9:2]};
			strobe_q <= (clock_q == 10'b0001111100);
		end
	end

	// The bits being shifted out of each pair.
	wire [10 -1 : 0] shift_w [4];
	assign shift_w[3] = clock_q;

	genvar gen_chr_idx;
	for (gen_chr_idx = 0; gen_chr_idx < 3; gen_chr_idx = gen_chr_idx + 1) begin :gen_chr

		reg [10 -1 : 0] chr_q;
		reg [10 -1 : 0] shift_q;
		always_ff @(posedge clk_px5x_i or posedge px_rst_w) begin
			if (px_rst_w) begin
				chr_q <= 10'b0;
				shift_q <= 10'b0;
			end else begin
				if (capture_w)
					chr_q <= tmds_w[gen_chr_idx];
				shift_q <= (strobe_q ? chr_q : {2'b00, shift_q[9:2]});
			end
		end
		assign shift_w[gen_chr_idx] = shift_q;
	end

	genvar gen_tmds_idx;
	for (gen_tmds_idx = 0; gen_tmds_idx < 4; gen_tmds_idx = gen_tmds_idx + 1) begin :gen_tmds

		wire serial_w;

		dvi_serialiser serialiser (
			 .clk_i    (clk_px5x_i)
			,.rst_i    (px_rst_w)
			,.strobe_i (strobe_q)
			,.data_i   (shift_w[gen_tmds_idx])
			,.serial_o (serial_w)
		);

		OBUFDS obufds (
			 .O  (tmds_p_o[gen_tmds_idx])
			,.OB (tmds_n_o[gen_tmds_idx])
			,.I  (serial_w)
		);
	end

end endgenerate

endmodule
