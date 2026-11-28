// SPDX-License-Identifier: GPL-2.0-only
// (c) William Fonkou Tambe

// Framebuffer peripheral with a DVI output, which HDMI displays accept.
//
// It is dev/fbuf/fbuf.sv, documented there, followed by a DVI transmitter:
// the TMDS encoding of its pixel outputs into 10bits characters, sent least
// significant bit first on three differential pairs, blue, green and red,
// next to a fourth one carrying the pixel clock; the blue pair carries
// hsync and vsync during the blanking.

// Parameters:
//
// TARGET
// 	"GOWIN" uses OSER10 serializers, clocked by "clk_px_i" and
// 	"clk_px5x_i", and TLVDS_OBUF differential buffers;
// 	"XILINX" uses ODDR serializers clocked by "clk_px5x_i" on both
// 	edges, from dev/fbuf/dvi_serialiser_hdmi.sv, and OBUFDS
// 	differential buffers.
//
// The other parameters are those of dev/fbuf/fbuf.sv.

// Ports:
//
// clk_px5x_i
// 	Serial clock input, five times the frequency of "clk_px_i"
// 	and in phase with it, ie: "clk_px_i" derives from it;
// 	with "GOWIN", "clk_px_i" must come from it through a CLKDIV.
//
// tmds_p_o
// tmds_n_o
// 	Differential pairs, [0] blue, [1] green, [2] red, [3] the clock.
//
// The other ports are those of dev/fbuf/fbuf.sv, but its pixel outputs.

`include "dev/fbuf/fbuf.sv"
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

output wire [4 -1 : 0] tmds_p_o;
output wire [4 -1 : 0] tmds_n_o;

`ifdef SIMULATION_MONITOR
initial begin
	if (TARGET != "GOWIN" && TARGET != "XILINX") begin
		$display("%m: error: TARGET neither \"GOWIN\" nor \"XILINX\"");
		$finish;
	end
end
`endif

wire       px_rst_w;
wire [7:0] px_red_w;
wire [7:0] px_green_w;
wire [7:0] px_blue_w;
wire       px_blank_w;
wire       px_hsync_w;
wire       px_vsync_w;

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

	,.px_rst_o   (px_rst_w)
	,.px_red_o   (px_red_w)
	,.px_green_o (px_green_w)
	,.px_blue_o  (px_blue_w)
	,.px_blank_o (px_blank_w)
	,.px_hsync_o (px_hsync_w)
	,.px_vsync_o (px_vsync_w)
);

// The 10bits characters of the pairs, [3] the clock: five bits high,
// then five bits low, making a rising edge at the start of each.
wire [10 -1 : 0] tmds_w [4];

dvi_tmds_encoder tmds_blue (
	 .clk     (clk_px_i)
	,.reset   (px_rst_w)
	,.data    (px_blue_w)
	,.c       ({px_vsync_w, px_hsync_w})
	,.blank   (px_blank_w)
	,.encoded (tmds_w[0])
);

dvi_tmds_encoder tmds_green (
	 .clk     (clk_px_i)
	,.reset   (px_rst_w)
	,.data    (px_green_w)
	,.c       (2'b00)
	,.blank   (px_blank_w)
	,.encoded (tmds_w[1])
);

dvi_tmds_encoder tmds_red (
	 .clk     (clk_px_i)
	,.reset   (px_rst_w)
	,.data    (px_red_w)
	,.c       (2'b00)
	,.blank   (px_blank_w)
	,.encoded (tmds_w[2])
);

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
