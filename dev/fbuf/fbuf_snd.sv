// SPDX-License-Identifier: GPL-2.0-only
// (c) William Fonkou Tambe

// Sound peripheral of dev/fbuf/fbuf_hdmi.sv.
//
// The device buffers the samples of a stereo LPCM stream, 16bits per
// channel, which the transmitter of dev/fbuf/fbuf_hdmi.sv sends to an HDMI
// display at the sampling rate selected, in the clock domain of "clk_px_i".
// The first word of the device memory mapping is used to send samples
// while the second word is used to send commands to the device.
//
// A sample written to the first word has the following format
// | ignored: (WORDBITSZ-32) bits | right: 16 bits | left: 16 bits |
// where each channel is a two's complement value; the byte enables of a
// write are ignored, a write always taking the whole sample. Reading the
// first word returns 0.
//
// Commands sent to the device expect following format
// | arg: (WORDBITSZ-2) bits | cmd: 2 bit | where the field "cmd" values
// are CMDDEVRDY(2'b00), CMDGETBUFFERUSAGE(2'b01), CMDSETINTERRUPT(2'b10)
// and CMDSETSPEED(2'b11). The result of a previously sent command is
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
// 	CMDGETBUFFERUSAGE: Get the usage of the buffer, or a count of samples.
// 	"arg" value encodes which information "resp" in the result gets
// 	set to, as follow:
// 	1: the usage of the buffer in number of bytes, ie: the count of
// 	samples buffered times (WORDBITSZ/8), at most the size of the buffer.
// 	2: the count of samples sent since the last video reset.
// 	3: the count of those samples sent silent, the buffer being empty.
// 	Any other value: 0.
// 	CMDSETINTERRUPT: enable/disable interrupt.
// 	"arg" value when 0 disables interrupt, and when non-null, enables
// 	interrupt and sets the minimum count of bytes free in the buffer
// 	that would trigger an interrupt.
// 	"resp" in the result gets set to the size in bytes of the buffer,
// 	ie: (SNDBUFSZ*(WORDBITSZ/8)).
// 	CMDSETSPEED: Set the sampling rate, or turn sound off.
// 	"arg" value is the speed computed as follow: (PXCLKFREQ/rate), for a
// 	rate of 32000, 44100 or 48000 samples per second; ie: For a PXCLKFREQ
// 	of 25.2 MHz and a rate of 48000, the above formula yields 525.
// 	Any other value turns sound off.
// 	"resp" in the result gets set to PXCLKFREQ.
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
// While sound is on, a sample is taken from the buffer at each period of
// the sampling rate, the buffer sending a silent sample when empty.
// A sample written while sound is off, or while the previous command
// isn't CMDDEVRDY, is dropped; a sample written while the buffer is full
// is held until the buffer has room for it, which takes at most a period
// of the sampling rate and a line of the frame timing; a writer keeping
// within the count of bytes free in the buffer, ie: its size less its
// usage, is never held.
// A CMDSETSPEED empties the buffer: the samples buffered are discarded,
// and the stream of samples restarts at the sampling rate selected, if
// any, within about 76 clockcycles of "clk_i" and 12 clockcycles of
// "clk_px_i"; meanwhile the buffer reports itself full, and a sample
// written is dropped. A video reset, ie: "clk_px_i" not being stable,
// empties the buffer likewise, the buffer reporting itself empty until it
// ends, so that waiting for the buffer to empty never waits for the clock.
//
// On reset, sound is off, and interrupt is disabled, which
// must be explicitly enabled; it prevents an unwanted interrupt
// after reset. When enabled, an interrupt request is raised while
// the count of bytes free in the buffer is at least the interrupt
// threshold; interrupt gets disabled when the raised interrupt
// gets acknowledged.

// Parameters:
//
// WORDBITSZ
// 	Width of the slave memory interface.
// 	Must be a power-of-2, at least 32 and at most 64.
//
// PXCLKFREQ
// 	Frequency of the clock input "clk_px_i" in Hz.
//
// SNDBUFSZ
// 	Count of samples which the buffer holds.
// 	It must be at least 2 and a power of 2.

// Ports:
//
// rst_i
// 	This input resets this module when held high
// 	and must be held low for normal operation.
//
// clk_i
// 	Clock input used by the memory interface.
//
// clk_px_i
// 	Pixel clock input, used by the transmitter.
//
// vid_rst_i
// 	Reset of the video of dev/fbuf/fbuf.sv, in the clock domain of
// 	"clk_i". The buffer gets reset for 64 clockcycles of "clk_i" after
// 	it, or after a CMDSETSPEED, which lib/fifo_async.sv requires to span
// 	four clockcycles of "clk_px_i", as they do since dev/fbuf/fbuf.sv
// 	requires 64 of them to span eight.
//
// px_rst_i
// 	Reset of the clock domain of "clk_px_i" of dev/fbuf/fbuf.sv.
//
// wb_stb_i
// wb_we_i
// wb_addr_i
// wb_sel_i
// wb_dat_i
// wb_bsy_o
// wb_ack_o
// wb_dat_o
// 	Slave memory interface; "wb_addr_i" is the word of the device
// 	memory mapping.
//
// irq_stb_o
// 	This signal is set high to request an interrupt;
// 	an interrupt is raised if enabled and the count
// 	of bytes free in the buffer reaches the threshold.
//
// irq_rdy_i
// 	This signal becomes low when the interrupt request
// 	has been acknowledged, and is used by this module
// 	to lower irq_stb_o and disable interrupt.
//
// Ports in the clock domain of "clk_px_i", for the transmitter:
//
// px_on_o
// 	High while sound is on.
//
// px_run_o
// 	High while the stream of samples runs, at the sampling rate given
// 	by "px_rate_o".
//
// px_rate_o
// 	Sampling rate, stable while "px_run_o" is high: 0 for 32000, 1 for
// 	44100 and 2 for 48000 samples per second.
//
// px_take_i
// 	When high, a sample is taken from the buffer, or a silent sample
// 	when the buffer is empty, which "px_smp_o" gives at the next
// 	clockcycle; it may be high only while "px_run_o" is high, or while
// 	"px_busy_i" has been high since "px_run_o" was.
//
// px_busy_i
// 	High while the transmitter is to take samples which are due.
//
// px_smp_o
// 	Sample taken at the previous clockcycle, null when silent.

`include "lib/fifo_async.sv"

module fbuf_snd (

	 rst_i

	,clk_i
	,clk_px_i

	,vid_rst_i
	,px_rst_i

	,wb_stb_i
	,wb_we_i
	,wb_addr_i
	,wb_sel_i
	,wb_dat_i
	,wb_bsy_o
	,wb_ack_o
	,wb_dat_o

	,irq_stb_o
	,irq_rdy_i

	,px_on_o
	,px_run_o
	,px_rate_o
	,px_take_i
	,px_busy_i
	,px_smp_o
);

`include "lib/clog2.sv"

parameter WORDBITSZ = 32;
parameter PXCLKFREQ = 25200000;
parameter SNDBUFSZ  = 2;

localparam CLOG2SNDBUFSZ = clog2(SNDBUFSZ);

localparam CLOG2WORDBITSZBY8 = clog2(WORDBITSZ/8);

// Size in bytes of the buffer.
localparam SZB      = (SNDBUFSZ*(WORDBITSZ/8));
localparam CLOG2SZB = clog2(SZB);

input wire rst_i;

input wire clk_i;
input wire clk_px_i;

input wire vid_rst_i;
input wire px_rst_i;

input  wire                        wb_stb_i;
input  wire                        wb_we_i;
input  wire                        wb_addr_i;
input  wire [(WORDBITSZ/8) -1 : 0] wb_sel_i;
input  wire [WORDBITSZ -1 : 0]     wb_dat_i;
output wire                        wb_bsy_o;
output reg                         wb_ack_o;
output wire [WORDBITSZ -1 : 0]     wb_dat_o;

output wire irq_stb_o;
input  wire irq_rdy_i;

output wire          px_on_o;
output wire          px_run_o;
output wire [2 -1:0] px_rate_o;
input  wire          px_take_i;
input  wire          px_busy_i;
output wire [32-1:0] px_smp_o;

`ifdef SIMULATION_MONITOR
initial begin
	if (WORDBITSZ < 32 || WORDBITSZ > 64 || (WORDBITSZ & (WORDBITSZ-1)) != 0) begin
		$display("%m: error: WORDBITSZ not a power of 2 from 32 to 64");
		$finish;
	end
	if (SNDBUFSZ < 2 || (SNDBUFSZ & (SNDBUFSZ-1)) != 0) begin
		$display("%m: error: SNDBUFSZ not a power of 2 of at least 2");
		$finish;
	end
end
`endif

// The sampling rates, as "px_rate_o" gives them.
localparam RATE32 = 2'd0;
localparam RATE44 = 2'd1;
localparam RATE48 = 2'd2;

// The arguments of CMDSETSPEED selecting them.
localparam [(WORDBITSZ-2) -1 : 0] SPD32 = (PXCLKFREQ/32000);
localparam [(WORDBITSZ-2) -1 : 0] SPD44 = (PXCLKFREQ/44100);
localparam [(WORDBITSZ-2) -1 : 0] SPD48 = (PXCLKFREQ/48000);

reg                    wb_stb_r;
reg                    wb_we_r;
reg                    wb_addr_r;
reg [WORDBITSZ -1 : 0] wb_dat_r;

wire wb_stb_r_ = (wb_stb_i && !wb_bsy_o);

always_ff @(posedge clk_i) begin
	wb_stb_r <= wb_stb_r_;
	if (wb_stb_r_) begin
		wb_we_r <= wb_we_i;
		wb_addr_r <= wb_addr_i;
		wb_dat_r <= wb_dat_i;
	end
	wb_ack_o <= wb_stb_r;
end

localparam CMDDEVRDY         = 0;
localparam CMDGETBUFFERUSAGE = 1;
localparam CMDSETINTERRUPT   = 2;
localparam CMDSETSPEED       = 3;

reg [WORDBITSZ -1 : 0] wb_dat_o_;

// The first word is used to send samples,
// while the second word is used to issue commands.
wire iscmd = (wb_stb_r && wb_we_r && wb_addr_r);

wire prevcmdisdevrdy = (wb_dat_o_[1:0] == CMDDEVRDY);

wire prevcmddone = (iscmd && prevcmdisdevrdy);

wire cmddevrdy = (iscmd       && wb_dat_r[1:0] == CMDDEVRDY);
wire cmdgetbuf = (prevcmddone && wb_dat_r[1:0] == CMDGETBUFFERUSAGE);
wire cmdsetint = (prevcmddone && wb_dat_r[1:0] == CMDSETINTERRUPT);
wire cmdsetspd = (prevcmddone && wb_dat_r[1:0] == CMDSETSPEED);

wire [(WORDBITSZ-2) -1 : 0] cmdarg = wb_dat_r[WORDBITSZ -1 : 2];

// ---------------------------------------------------------------------
// The sampling rate, and the emptying of the buffer: a flush, from a
// CMDSETSPEED or a video reset, stops the stream of samples, then waits
// for the clock domain of "clk_px_i" to report that it saw the stream
// stopped and is taking no more samples, then resets the buffer for 64
// clockcycles, then restarts the stream if sound is on. The report comes
// with the counts of samples, through the mailbox below; only the report
// of a request made after the first exchange following the stop is taken,
// which the clock domain of "clk_px_i" answers after the stop reached it
// whatever the ratio of the clocks.
// ---------------------------------------------------------------------

reg            snd_on;   // Sound is on.
reg [2 -1 : 0] snd_rate; // Sampling rate selected.

wire cmdsetspd_on = (cmdarg == SPD32 || cmdarg == SPD44 || cmdarg == SPD48);

always_ff @(posedge clk_i) begin
	if (rst_i) begin
		// On reset, sound is off.
		snd_on <= 1'b0;
		snd_rate <= RATE32;
	end else if (cmdsetspd) begin
		snd_on <= cmdsetspd_on;
		snd_rate <= ((cmdarg == SPD48) ? RATE48 : (cmdarg == SPD44) ? RATE44 : RATE32);
	end
end

// Mailbox, through which the clock domain of "clk_px_i" reports the counts
// of samples sent and sent silent, and whether it takes samples: a request
// toggles mb_req, which the answer, the report loaded, returns on
// px_mb_ack; the requests follow each other as the answers come.
// The synchronizer of the answer has a stage more than those of the gray
// indexes of lib/fifo_async.sv, so that the usage of the buffer computed
// from the report never lags the fullness of the buffer which its writes
// see.

reg                         mb_req;
reg                         px_mb_ack;
reg [(WORDBITSZ-2) -1 : 0]  px_mb_sent;
reg [(WORDBITSZ-2) -1 : 0]  px_mb_silent;
reg                         px_mb_idle;

(* ASYNC_REG = "TRUE" *) reg [3 -1 : 0] mb_ack_q;
always_ff @(posedge clk_i)
	mb_ack_q <= {mb_ack_q[1:0], px_mb_ack};

wire mb_done = (mb_ack_q[2] == mb_req);

reg [(WORDBITSZ-2) -1 : 0] mb_sent;
reg [(WORDBITSZ-2) -1 : 0] mb_silent;

always_ff @(posedge clk_i) begin
	if (vid_rst_i) begin
		mb_req <= 1'b0;
		mb_sent <= 0;
		mb_silent <= 0;
	end else if (mb_done) begin
		mb_req <= ~mb_req;
		mb_sent <= px_mb_sent;
		mb_silent <= px_mb_silent;
	end
end

reg            flush1;   // The stream stopped, waiting for the report.
reg            flush2;   // The buffer being reset.
reg [2 -1 : 0] flush_mb; // Exchanges of the mailbox since the stop.
reg [7 -1 : 0] flush_cnt;
reg            run_x;    // The stream runs.
reg [2 -1 : 0] rate_x;   // Sampling rate of the stream.

wire flushing = (flush1 || flush2);

always_ff @(posedge clk_i) begin
	if (vid_rst_i || cmdsetspd) begin
		flush1 <= 1'b1;
		flush2 <= 1'b0;
		flush_mb <= 0;
		run_x <= 1'b0;
	end else if (flush1) begin
		if (mb_done) begin
			if (!flush_mb[1])
				flush_mb <= flush_mb + 1'b1;
			else if (px_mb_idle) begin
				flush1 <= 1'b0;
				flush2 <= 1'b1;
			end
		end
	end else if (flush2) begin
		if (flush_cnt[6]) begin
			flush2 <= 1'b0;
			run_x <= snd_on;
		end
	end
end

// The sampling rate of the stream changes only while the buffer is being
// reset, the clock domain of "clk_px_i" having stopped using it.
always_ff @(posedge clk_i) begin
	if (!flush2)
		flush_cnt <= 0;
	else begin
		flush_cnt <= flush_cnt + 1'b1;
		rate_x <= snd_rate;
	end
end

// ---------------------------------------------------------------------
// The buffer, its usage, and its writes.
// ---------------------------------------------------------------------

wire          smpq_empty;
wire          smpq_near_full;
wire          smpq_full;
wire [32-1:0] smpq_data;

// Usage of the buffer, from the count of samples written into it and the
// count of those taken from it, which the report gives; modulo
// (4*SNDBUFSZ), the usage never exceeding SNDBUFSZ by more than the samples
// taken since the report. The count of samples written gets realigned with
// the report during a flush, which discards the samples buffered.
localparam UBITS = (CLOG2SNDBUFSZ +2);

reg  [UBITS -1 : 0] pushed;
wire [UBITS -1 : 0] popped = (mb_sent[UBITS -1 : 0] - mb_silent[UBITS -1 : 0]);
wire [UBITS -1 : 0] usage_ = (pushed - popped);

wire [(CLOG2SNDBUFSZ +1) -1 : 0] usage = (
	vid_rst_i ? 0 : (flushing || usage_ > SNDBUFSZ) ? SNDBUFSZ :
	usage_[(CLOG2SNDBUFSZ +1) -1 : 0]);

wire [(CLOG2SZB +1) -1 : 0] usage_bytes = (usage << CLOG2WORDBITSZBY8);

wire devwr = (wb_stb_r && wb_we_r && !wb_addr_r);

wire push = (devwr && prevcmdisdevrdy && snd_on && !flushing && !smpq_full);

always_ff @(posedge clk_i) begin
	if (flushing)
		pushed <= popped;
	else if (push)
		pushed <= pushed + 1'b1;
end

// A sample is held, sound being on and no flush running, when it would fill
// the buffer past full, that in the pipeline register being pushed.
assign wb_bsy_o = (wb_stb_i && wb_we_i && !wb_addr_i && snd_on && !flushing &&
	(smpq_full || (smpq_near_full && push)));

fifo_async #(
	 .WIDTH (32)
	,.DEPTH (SNDBUFSZ)
) smpq (
	 .rst_i (vid_rst_i || flush2)

	,.usage_o ()

	,.clk_read_i   (clk_px_i)
	,.read_i       (px_take_i)
	,.data_o       (smpq_data)
	,.near_empty_o ()
	,.empty_o      (smpq_empty)

	,.clk_write_i (clk_i)
	,.write_i     (push)
	,.data_i      (wb_dat_r[32 -1 : 0])
	,.near_full_o (smpq_near_full)
	,.full_o      (smpq_full)
);

// ---------------------------------------------------------------------
// Interrupt.
// ---------------------------------------------------------------------

// The threshold, saturated past the size of the buffer, which is then never
// reached.
reg  [(CLOG2SZB +2) -1 : 0] intrqstthresh;
wire [(CLOG2SZB +2) -1 : 0] freebytes = (SZB - usage_bytes);

reg intrqstthreshmet;

assign irq_stb_o = (|intrqstthresh && intrqstthreshmet &&
	// Raise intrqst only when the device is ready for the next command,
	// otherwise an interrupt would cause software to send the device a new
	// command while it is not ready, waiting indefinitely for it to be ready.
	prevcmdisdevrdy);

// Register used to detect a falling edge on "irq_rdy_i".
reg  irq_rdy_i_r;
wire irq_rdy_i_negedge = (!irq_rdy_i && irq_rdy_i_r);

always_ff @(posedge clk_i) begin
	irq_rdy_i_r <= irq_rdy_i; // Sampling used for edge detection.
	intrqstthreshmet <= (freebytes >= intrqstthresh);
	// Logic enabling/disabling interrupt.
	if (rst_i) begin
		// On reset, interrupt is disabled, and must be explicitly enabled.
		// It prevents unwanted interrupt after reset.
		intrqstthresh <= 0;
	end else if (cmdsetint) begin
		intrqstthresh <= ((cmdarg > SZB) ? {(CLOG2SZB +2){1'b1}} : cmdarg[(CLOG2SZB +2) -1 : 0]);
	end else if (irq_rdy_i_negedge) begin
		intrqstthresh <= 0;
	end
end

// ---------------------------------------------------------------------
// Results of commands.
// ---------------------------------------------------------------------

// The constants which the results of commands hold, sized to "resp": a
// part-select of SZB or PXCLKFREQ, integers of 32 bits, would yield
// undefined bits beyond their 32 bits for a WORDBITSZ of 64.
localparam [(WORDBITSZ-2) -1 : 0] RESPSZB       = SZB;
localparam [(WORDBITSZ-2) -1 : 0] RESPPXCLKFREQ = PXCLKFREQ;

reg [(WORDBITSZ-2) -1 : 0] getbuf;
always_comb begin
	case (cmdarg)
	1:       getbuf = {{((WORDBITSZ-2)-(CLOG2SZB+1)){1'b0}}, usage_bytes};
	2:       getbuf = mb_sent;
	3:       getbuf = mb_silent;
	default: getbuf = 0;
	endcase
end

always_ff @(posedge clk_i) begin
	if (rst_i || cmddevrdy) begin
		wb_dat_o_ <= {WORDBITSZ{1'b0}};
	end else if (cmdgetbuf) begin
		wb_dat_o_ <= {getbuf, wb_dat_r[1:0]};
	end else if (cmdsetint) begin
		wb_dat_o_ <= {RESPSZB, wb_dat_r[1:0]};
	end else if (cmdsetspd) begin
		wb_dat_o_ <= {RESPPXCLKFREQ, wb_dat_r[1:0]};
	end
end

// Reading the first word returns 0.
reg devrd_sampled;
always_ff @(posedge clk_i)
	devrd_sampled <= (wb_stb_r && !wb_we_r && !wb_addr_r);

assign wb_dat_o = (devrd_sampled ? {WORDBITSZ{1'b0}} : wb_dat_o_);

// ---------------------------------------------------------------------
// Clock domain of "clk_px_i": the taking of samples, their counts, and the
// answers of the mailbox.
// ---------------------------------------------------------------------

(* ASYNC_REG = "TRUE" *) reg [2 -1 : 0] px_on_q;
(* ASYNC_REG = "TRUE" *) reg [2 -1 : 0] px_run_q;
(* ASYNC_REG = "TRUE" *) reg [2 -1 : 0] px_rate_q0;
(* ASYNC_REG = "TRUE" *) reg [2 -1 : 0] px_rate_q1;
(* ASYNC_REG = "TRUE" *) reg [2 -1 : 0] px_req_q;
always_ff @(posedge clk_px_i) begin
	px_on_q <= {px_on_q[0], snd_on};
	px_run_q <= {px_run_q[0], run_x};
	px_rate_q0 <= rate_x;
	px_rate_q1 <= px_rate_q0;
	px_req_q <= {px_req_q[0], mb_req};
end

assign px_on_o   = px_on_q[1];
assign px_run_o  = px_run_q[1];
assign px_rate_o = px_rate_q1;

reg px_silent_r;
always_ff @(posedge clk_px_i)
	px_silent_r <= (px_take_i && smpq_empty);

assign px_smp_o = (px_silent_r ? 32'h0 : smpq_data);

reg [(WORDBITSZ-2) -1 : 0] px_sent;
reg [(WORDBITSZ-2) -1 : 0] px_silent;
always_ff @(posedge clk_px_i) begin
	if (px_rst_i) begin
		px_sent <= 0;
		px_silent <= 0;
	end else if (px_take_i) begin
		px_sent <= px_sent + 1'b1;
		if (smpq_empty)
			px_silent <= px_silent + 1'b1;
	end
end

// No sample is taken once the stream is seen stopped with no sample due.
wire px_idle = (!px_run_o && !px_busy_i);

always_ff @(posedge clk_px_i) begin
	if (px_rst_i) begin
		px_mb_ack <= 1'b0;
		px_mb_sent <= 0;
		px_mb_silent <= 0;
		px_mb_idle <= 1'b0;
	end else if (px_req_q[1] != px_mb_ack) begin
		px_mb_ack <= px_req_q[1];
		px_mb_sent <= px_sent;
		px_mb_silent <= px_silent;
		px_mb_idle <= px_idle;
	end
end

`ifdef SIMULATION_MONITOR
always_ff @(posedge clk_i) begin
	if (devwr && prevcmdisdevrdy && snd_on && !flushing && smpq_full) begin
		$display("%m: error: sample written with the buffer full");
		$fflush();
	end
end
`endif

endmodule
