// SPDX-License-Identifier: GPL-2.0-only
// (c) William Fonkou Tambe

#ifndef HWDRVFBUF_H
#define HWDRVFBUF_H

// Driver of the framebuffer of dev/fbuf/fbuf.sv.
//
// The device displays frames of width*height pixels, which it reads from
// memory, from one of bufcnt buffers that follow each other from the
// address buf, each of width*height 32bits words.
//
// A pixel word has the following format
// | X: 8 bits | blue: 8 bits | green: 8 bits | red: 8 bits |, where the
// field "X" is a repeat count: the color of the pixel word fills the next
// ((X+2)&0xff) pixels of the frame, ie: one pixel when "X" is 0xff, the
// value an uncompressed frame uses, which HWDRVFBUF_PX() sets; a run of
// pixels of a same color then takes a single pixel word, and can span across
// lines; hwdrvfbuf_encblit() and hwdrvfbuf_encfill() encode such runs. The
// "X" value 0xfe is reserved, which the encoders never set.
//
// Commands are sent to the device writing to it with the following expected
// format | arg: (WORDBITSZ-2) bits | cmd: 2 bit | where the field "cmd"
// values are CMDDEVRDY(2'b00), CMDGETINFO(2'b01), CMDSETBUF(2'b10) and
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
// 	3: the count of buffers.
// 	4: the acceleration version, 1 for the repeat count of pixel words.
// 	5: the address of the first buffer.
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
// To be multi core proof, an atomic read-write must be used to send
// a command to the device until CMDDEVRDY is returned, then another
// atomic read-write sending CMDDEVRDY must be used to retrieve the
// result while making the device ready for the next command.
//
// A frame starts at the end of the last visible line of the previous one,
// ie: at the start of the vertical blanking, during which the device
// starts reading the frame from the buffer selected by the last CMDSETBUF;
// a CMDSETBUF received after a frame start hence takes effect at the
// next one, and a buffer stops being read once a frame start following
// the CMDSETBUF which selected another one went by. The pixel words of a
// frame which come too late leave the rest of that frame black, and count
// as an underrun.
// The frame sum is the sum modulo 2**32 of the pixel words read for the
// last frame read completely, ie: from the start of its buffer to the
// memory word which completes its pixels, all the pixel words of that
// memory word included; it gets updated at the frame start which follows,
// ie: it is that of a buffer once two frame starts went by since the
// CMDSETBUF which selected it.
//
// On reset, video is off, and the device displays black frames.
//
// On reset, interrupt is disabled, and must be explicitly enabled.
// When enabled, an interrupt request is raised at the next frame start;
// interrupt gets disabled when the raised interrupt gets acknowledged,
// hence it must be enabled again before each frame start to wait for, by
// the thread waiting on it, as follow, the interrupt callback only doing
// _thread_schedone(&fbufwq):
// 	uintptr_t f = hwdrvfbuf_setinterrupt(dsc, 1);
// 	_preempt_disable();
// 	if (hwdrvfbuf_getinfo(dsc, HWDRVFBUF_GETINFO_FRAMES) == f)
// 		_thread_sleeponwquntil(&fbufwq, (_clkcycles() + _MSECS(100)));
// 	_preempt_enable();
// where an interrupt occurring before preemption gets disabled wakes up no
// thread, but the frame count it follows is then seen to have changed, and
// one occurring once preemption is disabled pends until the sleep, which it
// ends, or until _preempt_enable().

// Structure representing a framebuffer device.
// Initial state before use:
// - The field addr must be valid.
// The other fields get set by hwdrvfbuf_init().
typedef struct {
	void* addr; // Device address.
	uint32_t* buf; // Address of the first buffer.
	uintptr_t width; // Width of a frame, in pixels.
	uintptr_t height; // Height of a frame, in pixels.
	uintptr_t hz; // Refresh rate, in frames per second.
	uintptr_t bufcnt; // Count of buffers.
	uintptr_t accelv; // Acceleration version.
} hwdrvfbuf_t;

#define HWDRVFBUF_GETINFO_WIDTH     ((uintptr_t)0)
#define HWDRVFBUF_GETINFO_HEIGHT    ((uintptr_t)1)
#define HWDRVFBUF_GETINFO_HZ        ((uintptr_t)2)
#define HWDRVFBUF_GETINFO_BUFCNT    ((uintptr_t)3)
#define HWDRVFBUF_GETINFO_ACCELV    ((uintptr_t)4)
#define HWDRVFBUF_GETINFO_BUF       ((uintptr_t)5)
#define HWDRVFBUF_GETINFO_FRAMES    ((uintptr_t)6)
#define HWDRVFBUF_GETINFO_UNDERRUNS ((uintptr_t)7)
#define HWDRVFBUF_GETINFO_SUMLO     ((uintptr_t)8)
#define HWDRVFBUF_GETINFO_SUMHI     ((uintptr_t)9)

// Pixel word of the color (r,g,b), filling one pixel.
#define HWDRVFBUF_PX(R,G,B) ((uint32_t)((0xffu << 24) | \
	(((uint32_t)(B) & 0xffu) << 16) | (((uint32_t)(G) & 0xffu) << 8) | ((uint32_t)(R) & 0xffu)))

// Send the command "cmd" with the argument "arg", returning the "resp"
// of its result.
static inline uintptr_t __hwdrvfbuf_cmd (hwdrvfbuf_t *dsc, uintptr_t cmd, uintptr_t arg) {
	uintptr_t v;
	do {
		v = ((arg << 2) | cmd);
		v = _xchg((uintptr_t *)dsc->addr, v);
	} while (v & 0b11);
	v = 0;
	v = _xchg((uintptr_t *)dsc->addr, v);
	return (v >> 2);
}

// Get the information "param", one of HWDRVFBUF_GETINFO_*.
static inline uintptr_t hwdrvfbuf_getinfo (hwdrvfbuf_t *dsc, uintptr_t param) {
	return __hwdrvfbuf_cmd(dsc, 0b01, param);
}

// Set the fields of dsc but addr.
static inline void hwdrvfbuf_init (hwdrvfbuf_t *dsc) {
	dsc->width = hwdrvfbuf_getinfo(dsc, HWDRVFBUF_GETINFO_WIDTH);
	dsc->height = hwdrvfbuf_getinfo(dsc, HWDRVFBUF_GETINFO_HEIGHT);
	dsc->hz = hwdrvfbuf_getinfo(dsc, HWDRVFBUF_GETINFO_HZ);
	dsc->bufcnt = hwdrvfbuf_getinfo(dsc, HWDRVFBUF_GETINFO_BUFCNT);
	dsc->accelv = hwdrvfbuf_getinfo(dsc, HWDRVFBUF_GETINFO_ACCELV);
	dsc->buf = (uint32_t *)hwdrvfbuf_getinfo(dsc, HWDRVFBUF_GETINFO_BUF);
}

// Select the buffer "idx" to display from the next frame, or turn video off
// when "idx" is -1; return "idx", or -1 when video is turned off.
static inline intptr_t hwdrvfbuf_setbuf (hwdrvfbuf_t *dsc, intptr_t idx) {
	uintptr_t v = __hwdrvfbuf_cmd(dsc, 0b10, idx);
	// Sign extend the (WORDBITSZ-2) bits of "resp".
	return (((intptr_t)(v << 2)) >> 2);
}

// Enable interrupt for the next frame start, or disable it when "en" is
// null; return the count of frames since reset.
static inline uintptr_t hwdrvfbuf_setinterrupt (hwdrvfbuf_t *dsc, uintptr_t en) {
	return __hwdrvfbuf_cmd(dsc, 0b11, (en != 0));
}

// Wait, polling, for the count of frames to differ from "frmcnt";
// return it.
static inline uintptr_t hwdrvfbuf_waitframe (hwdrvfbuf_t *dsc, uintptr_t frmcnt) {
	uintptr_t v;
	while ((v = hwdrvfbuf_getinfo(dsc, HWDRVFBUF_GETINFO_FRAMES)) == frmcnt);
	return v;
}

// Return the frame sum. Another context retrieving it in between would retake
// the snapshot of its 16 msb, hence callers in several threads are to call
// it between _preempt_disable() and _preempt_enable().
static inline uint32_t hwdrvfbuf_framesum (hwdrvfbuf_t *dsc) {
	uint32_t lo = hwdrvfbuf_getinfo(dsc, HWDRVFBUF_GETINFO_SUMLO);
	uint32_t hi = hwdrvfbuf_getinfo(dsc, HWDRVFBUF_GETINFO_SUMHI);
	return ((hi << 16) | (lo & 0xffff));
}

// Encode in "dst" the "cnt" pixels of "src", which are uncompressed pixel
// words, as runs of up to 255 pixels; return the end of "dst".
static inline uint32_t* hwdrvfbuf_encblit (uint32_t *dst, uint32_t *src, uintptr_t cnt) {
	uint32_t px_hold = 0;
	uintptr_t px_hold_cnt = 0;
	while (cnt) {
		uint32_t px_saved = (*src & 0xffffff);
		if (!px_hold_cnt)
			px_hold = px_saved;
		uintptr_t px_saved_diff_hold = (px_saved != px_hold);
		if (!px_saved_diff_hold)
			++px_hold_cnt;
		if (px_saved_diff_hold || cnt == 1 || px_hold_cnt == 0xff) {
			*dst = ((((uint32_t)px_hold_cnt - 2) << 24) | px_hold);
			px_hold_cnt = 0;
			++dst;
		}
		if (!px_saved_diff_hold) {
			++src;
			--cnt;
		}
	}
	return dst;
}

// Encode in "dst" "cnt" pixels of the color of the pixel word "pxval", as
// runs of up to 255 pixels; return the end of "dst".
static inline uint32_t* hwdrvfbuf_encfill (uint32_t *dst, uint32_t pxval, uintptr_t cnt) {
	while (cnt) {
		uint32_t _cnt;
		if (cnt > 0xff) {
			_cnt = (0xff - 2);
			cnt -= 0xff;
		} else {
			_cnt = ((uint32_t)cnt - 2);
			cnt = 0;
		}
		*dst = ((_cnt << 24) | (pxval & 0xffffff));
		++dst;
	}
	return dst;
}

// Decode in "dst" "cnt" uncompressed pixel words from the pixel words of
// "src", as the device does; return the end of "dst".
static inline uint32_t* hwdrvfbuf_dec (uint32_t *dst, uint32_t *src, uintptr_t cnt) {
	while (cnt) {
		uintptr_t px_repeat = (((*src >> 24) + 2) & 0xff);
		if (!px_repeat) // The reserved 0xfe, which the device shows as 256 pixels.
			px_repeat = 256;
		uint32_t px_val = ((0xffu << 24) | (*src & 0xffffff));
		++src;
		if (px_repeat > cnt)
			px_repeat = cnt;
		cnt -= px_repeat;
		while (px_repeat--) {
			*dst = px_val;
			++dst;
		}
	}
	return dst;
}

#endif /* HWDRVFBUF_H */
