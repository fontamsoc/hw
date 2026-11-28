// SPDX-License-Identifier: GPL-2.0-only
// (c) William Fonkou Tambe

// Test of the framebuffer of rv32-tangnano20k, dev/fbuf/fbuf.sv at 0xd00,
// on an HDMI display: buffer 0 holds eight uncompressed color bars within a
// 1 pixel gray border, buffer 1 a checkerboard encoded as runs of pixels.
// The buffers alternate every FBUFTEST_PERIOD_MS milliseconds, each switch
// waited for through the interrupt of the framebuffer, then checked by the
// frame sum, which must be that computed here; every FBUFTEST_STRESS-th pair
// of periods, one of each buffer, the cpu meanwhile keeps writing
// FBUFTEST_STRESSSZ bytes of the sdram, which the reading of frames competes
// with. A line per period reports the frames, the interrupts and the
// underruns counted, and whether the frame sum matched.
// The program runs FBUFTEST_ITERATIONS periods, forever when null.
// Written into the bitstream in yosys/ by:
// make updsram SRAM_INITFILE=../apps/fbuftest/fbuftest.32.hex

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include <_os.h>

#include "hwdrvirqctrl.h"
#include "hwdrvfbuf.h"

#ifndef FBUFTEST_PERIOD_MS
#define FBUFTEST_PERIOD_MS 2000
#endif

#ifndef FBUFTEST_STRESS
#define FBUFTEST_STRESS 4
#endif

#ifndef FBUFTEST_STRESSSZ
#define FBUFTEST_STRESSSZ (256*1024)
#endif

#ifndef FBUFTEST_ITERATIONS
#define FBUFTEST_ITERATIONS 0
#endif

static hwdrvfbuf_t fb = {.addr = (void *)0xd00};

// The interrupt source 3 of rv32-tangnano20k is the framebuffer.
static _waitq_t fbufwq = _WAITQ_NIL;
static volatile uintptr_t nirq = 0;
static void fbufirqcb (_irq_t *i) {
	(void)i;
	nirq = (nirq + 1);
	_thread_schedone(&fbufwq);
}
static _IRQ_DEF(fbufirq, 3, fbufirqcb);

// Wait through the interrupt for the next frame start;
// return the count of frames.
static uintptr_t waitfs (void) {
	uintptr_t f = hwdrvfbuf_setinterrupt(&fb, 1);
	_preempt_disable();
	if (hwdrvfbuf_getinfo(&fb, HWDRVFBUF_GETINFO_FRAMES) == f)
		_thread_sleeponwquntil(&fbufwq, (_clkcycles() + _MSECS(100)));
	_preempt_enable();
	return hwdrvfbuf_getinfo(&fb, HWDRVFBUF_GETINFO_FRAMES);
}

// Frame sum of each buffer.
static uint32_t sum[2];

static void draw (void) {
	uintptr_t w = fb.width, h = fb.height;
	static const uint32_t bars[8] = {
		HWDRVFBUF_PX(0xff, 0xff, 0xff), HWDRVFBUF_PX(0xff, 0xff, 0x00),
		HWDRVFBUF_PX(0x00, 0xff, 0xff), HWDRVFBUF_PX(0x00, 0xff, 0x00),
		HWDRVFBUF_PX(0xff, 0x00, 0xff), HWDRVFBUF_PX(0xff, 0x00, 0x00),
		HWDRVFBUF_PX(0x00, 0x00, 0xff), HWDRVFBUF_PX(0x00, 0x00, 0x00)};
	uint32_t *p = fb.buf;
	uint32_t s = 0;
	for (uintptr_t y = 0; y < h; ++y) {
		for (uintptr_t x = 0; x < w; ++x) {
			uint32_t px = ((x == 0 || y == 0 || x == (w-1) || y == (h-1)) ?
				HWDRVFBUF_PX(0x80, 0x80, 0x80) : bars[(x*8)/w]);
			*p++ = px;
			s += px;
		}
	}
	sum[0] = s;
	// The runs of buffer 1 end at the last pixel of the frame, which the
	// last pixel word read completes, hence its frame sum is that of every
	// pixel word encoded.
	uint32_t *b1 = (fb.buf + (w*h));
	p = b1;
	for (uintptr_t y = 0; y < h; ++y) {
		for (uintptr_t c = 0; c < 8; ++c) {
			p = hwdrvfbuf_encfill(p, (((((y*8)/h) ^ c) & 1) ?
				HWDRVFBUF_PX(0x20, 0x40, 0xc0) : HWDRVFBUF_PX(0xe0, 0xc0, 0x20)), (w/8));
		}
	}
	s = 0;
	for (uint32_t *q = b1; q < p; ++q)
		s += *q;
	sum[1] = s;
}

void main (void) {

	hwdrvfbuf_init(&fb);
	printf("fbuftest: %ux%u@%u, %u buffers at 0x%x, acceleration %u\n",
		(unsigned)fb.width, (unsigned)fb.height, (unsigned)fb.hz,
		(unsigned)fb.bufcnt, (unsigned)(uintptr_t)fb.buf, (unsigned)fb.accelv);

	_date_t t = _clkcycles();
	draw();
	printf("fbuftest: buffers drawn in %u ms, frame sums 0x%08x 0x%08x\n",
		(unsigned)((_clkcycles() - t) / _MSECS(1)), (unsigned)sum[0], (unsigned)sum[1]);

	_irq_register(&fbufirq);
	_preempt_disable(); // Insure the irqctrl transaction is not interrupted.
	hwdrvirqctrl_ena(3, 1);
	_preempt_enable();

	uint8_t *stress = malloc(FBUFTEST_STRESSSZ);
	if (!stress)
		printf("fbuftest: no memory for the stress buffer\n");

	uintptr_t f0 = hwdrvfbuf_getinfo(&fb, HWDRVFBUF_GETINFO_FRAMES);
	uintptr_t u0 = hwdrvfbuf_getinfo(&fb, HWDRVFBUF_GETINFO_UNDERRUNS);
	uintptr_t i0 = nirq;
	uintptr_t errcnt = 0;

	for (uintptr_t n = 0; (FBUFTEST_ITERATIONS == 0 || n < FBUFTEST_ITERATIONS); ++n) {
		uintptr_t b = (n & 1);
		uintptr_t st = (stress && ((n / 2) % FBUFTEST_STRESS) == (FBUFTEST_STRESS - 1));
		t = _clkcycles();
		hwdrvfbuf_setbuf(&fb, b);
		// The buffer is read from the next frame start, and the frame sum
		// of that frame is updated at the frame start which follows.
		waitfs();
		waitfs();
		uintptr_t waits = 2;
		uint32_t s = hwdrvfbuf_framesum(&fb);
		uintptr_t sumok = (s == sum[b]);
		errcnt += !sumok;
		_date_t e = (t + _MSECS(FBUFTEST_PERIOD_MS));
		uintptr_t nmemset = 0;
		if (st) {
			while (_clkcycles() < e) {
				memset(stress, n, FBUFTEST_STRESSSZ);
				++nmemset;
			}
		} else
			_thread_sleepuntil(e);
		uintptr_t ms = (uintptr_t)((_clkcycles() - t) / _MSECS(1));
		uintptr_t f = hwdrvfbuf_getinfo(&fb, HWDRVFBUF_GETINFO_FRAMES);
		uintptr_t u = hwdrvfbuf_getinfo(&fb, HWDRVFBUF_GETINFO_UNDERRUNS);
		uintptr_t i = nirq;
		printf("fbuftest: buffer %u%s: %u frames in %u ms, %u interrupts for %u waits, %u underruns, frame sum %s 0x%08x",
			(unsigned)b, (st ? " with stress" : ""), (unsigned)(f - f0), (unsigned)ms,
			(unsigned)(i - i0), (unsigned)waits, (unsigned)(u - u0), (sumok ? "ok" : "MISMATCH"), (unsigned)s);
		if (st)
			printf(", %u memset of %u bytes", (unsigned)nmemset, (unsigned)FBUFTEST_STRESSSZ);
		printf("\n");
		f0 = f; u0 = u; i0 = i;
	}

	printf("fbuftest: done, %u frame sum mismatches\n", (unsigned)errcnt);
	while (1)
		_thread_sleep(_SECS(1));
}
