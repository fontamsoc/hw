// SPDX-License-Identifier: GPL-2.0-only
// (c) William Fonkou Tambe

// Test of the sound of rv32-tangnano20k, dev/fbuf/fbuf_snd.sv at 0xd08, on
// an HDMI display, the framebuffer showing uncompressed color bars: at each
// of the rates 48000, 44100 and 32000 samples per second, a tone of 440Hz on
// the left channel for SNDTEST_PERIOD_MS milliseconds, the buffer refilled
// from its interrupt at half of it free, then a tone of 660Hz on the right
// channel as long, the buffer refilled polling its usage while the cpu keeps
// writing the sdram, which the reading of frames competes with. A line per
// tone reports the samples sent, which must be those which the rate gives
// within SNDTEST_TOLERANCE, the samples sent silent, the buffer having run
// empty, which must be none, and the underruns of the framebuffer.
// The sound is then turned off, the samples written getting dropped.
// Written into the bitstream in yosys/ by:
// make updsram SRAM_INITFILE=../apps/sndtest/sndtest.32.hex

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include <_os.h>

#define HWDRVCHAR_DATATYPE uint32_t
#include "hwdrvchar.h"
#include "hwdrvirqctrl.h"
#include "hwdrvfbuf.h"

#ifndef SNDTEST_PERIOD_MS
#define SNDTEST_PERIOD_MS 2000
#endif

#ifndef SNDTEST_TOLERANCE
#define SNDTEST_TOLERANCE 16
#endif

#ifndef SNDTEST_STRESSSZ
#define SNDTEST_STRESSSZ (256*1024)
#endif

// Bytes of the sdram written between two polls of the usage of the buffer.
#ifndef SNDTEST_STRESSCHUNK
#define SNDTEST_STRESSCHUNK (16*1024)
#endif

static hwdrvfbuf_t fb = {.addr = (void *)0xd00};
static hwdrvchar_t snd = {.addr = (void *)0xd08};

// The interrupt source 4 of rv32-tangnano20k is the sound.
static _waitq_t sndwq = _WAITQ_NIL;
static volatile uintptr_t nirq = 0;
static void sndirqcb (_irq_t *i) {
	(void)i;
	nirq = (nirq + 1);
	_thread_schedone(&sndwq);
}
static _IRQ_DEF(sndirq, 4, sndirqcb);

// The counts of samples which CMDGETBUFFERUSAGE gives, which hwdrvchar.h
// has no function for: 2 the samples sent, 3 those sent silent.
static uintptr_t sndcount (uintptr_t arg) {
	void *addrCmd = (snd.addr + sizeof(uintptr_t));
	uintptr_t dat;
	do {
		dat = ((arg<<2) | HWDRVCHAR_CMDGETBUFFERUSAGE);
		dat = _xchg((uintptr_t *)addrCmd, dat);
	} while ((dat & 0b11) != HWDRVCHAR_CMDDEVRDY);
	dat = HWDRVCHAR_CMDDEVRDY;
	dat = _xchg((uintptr_t *)addrCmd, dat);
	return (dat >> 2);
}

// A sine wave of 256 steps, a quarter of the full scale, sampled half a
// step off its zeros, so that no sample is null, as a silent one is.
static const int16_t sine[256] = {
	   101,    302,    502,    703,    903,   1102,   1301,   1499,
	  1697,   1893,   2088,   2282,   2474,   2665,   2854,   3042,
	  3228,   3411,   3593,   3773,   3950,   4125,   4297,   4467,
	  4634,   4799,   4960,   5119,   5274,   5427,   5575,   5721,
	  5863,   6002,   6137,   6268,   6396,   6519,   6639,   6755,
	  6867,   6974,   7078,   7177,   7272,   7362,   7448,   7529,
	  7606,   7679,   7746,   7809,   7868,   7921,   7970,   8014,
	  8054,   8088,   8117,   8142,   8162,   8177,   8186,   8191,
	  8191,   8186,   8177,   8162,   8142,   8117,   8088,   8054,
	  8014,   7970,   7921,   7868,   7809,   7746,   7679,   7606,
	  7529,   7448,   7362,   7272,   7177,   7078,   6974,   6867,
	  6755,   6639,   6519,   6396,   6268,   6137,   6002,   5863,
	  5721,   5575,   5427,   5274,   5119,   4960,   4799,   4634,
	  4467,   4297,   4125,   3950,   3773,   3593,   3411,   3228,
	  3042,   2854,   2665,   2474,   2282,   2088,   1893,   1697,
	  1499,   1301,   1102,    903,    703,    502,    302,    101,
	  -101,   -302,   -502,   -703,   -903,  -1102,  -1301,  -1499,
	 -1697,  -1893,  -2088,  -2282,  -2474,  -2665,  -2854,  -3042,
	 -3228,  -3411,  -3593,  -3773,  -3950,  -4125,  -4297,  -4467,
	 -4634,  -4799,  -4960,  -5119,  -5274,  -5427,  -5575,  -5721,
	 -5863,  -6002,  -6137,  -6268,  -6396,  -6519,  -6639,  -6755,
	 -6867,  -6974,  -7078,  -7177,  -7272,  -7362,  -7448,  -7529,
	 -7606,  -7679,  -7746,  -7809,  -7868,  -7921,  -7970,  -8014,
	 -8054,  -8088,  -8117,  -8142,  -8162,  -8177,  -8186,  -8191,
	 -8191,  -8186,  -8177,  -8162,  -8142,  -8117,  -8088,  -8054,
	 -8014,  -7970,  -7921,  -7868,  -7809,  -7746,  -7679,  -7606,
	 -7529,  -7448,  -7362,  -7272,  -7177,  -7078,  -6974,  -6867,
	 -6755,  -6639,  -6519,  -6396,  -6268,  -6137,  -6002,  -5863,
	 -5721,  -5575,  -5427,  -5274,  -5119,  -4960,  -4799,  -4634,
	 -4467,  -4297,  -4125,  -3950,  -3773,  -3593,  -3411,  -3228,
	 -3042,  -2854,  -2665,  -2474,  -2282,  -2088,  -1893,  -1697,
	 -1499,  -1301,  -1102,   -903,   -703,   -502,   -302,   -101,
};

// The tone: the phase of the sine wave advancing "inc" per sample, the
// sample on the left channel, or the right one.
static uint32_t phase;
static inline uint32_t tone (uint32_t inc, uintptr_t right) {
	uint32_t v = (uint16_t)sine[phase >> 24];
	phase += inc;
	return (right ? (v << 16) : v);
}

// Write "n" samples of the tone.
static void play (uintptr_t n, uint32_t inc, uintptr_t right) {
	volatile uint32_t *dat = (volatile uint32_t *)snd.addr;
	while (n--)
		*dat = tone(inc, right);
}

static uint8_t *stress;

static void draw (void) {
	uintptr_t w = fb.width, h = fb.height;
	static const uint32_t bars[8] = {
		HWDRVFBUF_PX(0xff, 0xff, 0xff), HWDRVFBUF_PX(0xff, 0xff, 0x00),
		HWDRVFBUF_PX(0x00, 0xff, 0xff), HWDRVFBUF_PX(0x00, 0xff, 0x00),
		HWDRVFBUF_PX(0xff, 0x00, 0xff), HWDRVFBUF_PX(0xff, 0x00, 0x00),
		HWDRVFBUF_PX(0x00, 0x00, 0xff), HWDRVFBUF_PX(0x00, 0x00, 0x00)};
	uint32_t *p = fb.buf;
	for (uintptr_t y = 0; y < h; ++y)
		for (uintptr_t x = 0; x < w; ++x)
			*p++ = bars[(x*8)/w];
}

// Play a tone for SNDTEST_PERIOD_MS milliseconds, refilled from the
// interrupt, or polling with stress; return whether its counts are right.
static uintptr_t period (uintptr_t rate, uintptr_t freq, uintptr_t right, uintptr_t st) {
	uint32_t inc = (uint32_t)(((uint64_t)freq << 32) / rate);
	uintptr_t half = (snd.bufsz / 2);
	// The silence which preceded the first samples is no underrun: the
	// stream which hwdrvchar_init() restarted sends silent samples until
	// the buffer gets some, hence the counts are taken once it is filled.
	play((hwdrvchar_writable(&snd) / sizeof(uint32_t)), inc, right);
	uintptr_t s0 = sndcount(2), z0 = sndcount(3);
	uintptr_t u0 = hwdrvfbuf_getinfo(&fb, HWDRVFBUF_GETINFO_UNDERRUNS);
	uintptr_t i0 = nirq, waits = 0, nmemset = 0, off = 0;
	_date_t t = _clkcycles();
	_date_t e = (t + _MSECS(SNDTEST_PERIOD_MS));
	while (_clkcycles() < e) {
		play((hwdrvchar_writable(&snd) / sizeof(uint32_t)), inc, right);
		if (st) {
			memset(stress + off, nmemset, SNDTEST_STRESSCHUNK);
			off = ((off + SNDTEST_STRESSCHUNK) % SNDTEST_STRESSSZ);
			++nmemset;
		} else {
			// The interrupt is disabled once raised, hence enabled
			// again before each wait.
			hwdrvchar_interrupt(&snd, half);
			_preempt_disable();
			if (hwdrvchar_writable(&snd) < half)
				_thread_sleeponwquntil(&sndwq, (_clkcycles() + _MSECS(100)));
			_preempt_enable();
			++waits;
		}
	}
	hwdrvchar_interrupt(&snd, 0);
	uintptr_t s = (sndcount(2) - s0), z = (sndcount(3) - z0);
	_date_t c = (_clkcycles() - t);
	uintptr_t x = (uintptr_t)(((uint64_t)rate * c) / ((uint64_t)_MSECS(1) * 1000));
	uintptr_t u = (hwdrvfbuf_getinfo(&fb, HWDRVFBUF_GETINFO_UNDERRUNS) - u0);
	uintptr_t ok = ((s + SNDTEST_TOLERANCE) >= x && s <= (x + SNDTEST_TOLERANCE) && z == 0);
	printf("sndtest: %u %s %uHz: %u samples in %u ms, %u expected, %u silent, %s",
		(unsigned)rate, (right ? "right" : "left"), (unsigned)freq, (unsigned)s,
		(unsigned)(c / _MSECS(1)), (unsigned)x, (unsigned)z, (ok ? "ok" : "MISMATCH"));
	if (st)
		printf(", %u memset of %u bytes", (unsigned)nmemset, (unsigned)SNDTEST_STRESSCHUNK);
	else
		printf(", %u interrupts for %u waits", (unsigned)(nirq - i0), (unsigned)waits);
	printf(", %u underruns\n", (unsigned)u);
	return ok;
}

void main (void) {

	hwdrvfbuf_init(&fb);
	draw();
	hwdrvfbuf_setbuf(&fb, 0);

	_irq_register(&sndirq);
	_preempt_disable(); // Insure the irqctrl transaction is not interrupted.
	hwdrvirqctrl_ena(4, 1);
	_preempt_enable();

	stress = malloc(SNDTEST_STRESSSZ);
	if (!stress)
		printf("sndtest: no memory for the stress buffer\n");

	static const uintptr_t rates[3] = {48000, 44100, 32000};
	uintptr_t errcnt = 0;

	for (uintptr_t i = 0; i < 3; ++i) {
		hwdrvchar_init(&snd, rates[i]);
		printf("sndtest: %u samples per second, clkfreq %u, bufsz %u\n",
			(unsigned)rates[i], (unsigned)snd.clkfreq, (unsigned)snd.bufsz);
		errcnt += !period(rates[i], 440, 0, 0);
		if (stress)
			errcnt += !period(rates[i], 660, 1, 1);
	}

	// No rate has the speed clkfreq: the sound turns off.
	hwdrvchar_init(&snd, 1);
	uintptr_t s0 = sndcount(2);
	play(16, 0, 0);
	_thread_sleep(_MSECS(10));
	uintptr_t s = (sndcount(2) - s0);
	uintptr_t usage = (snd.bufsz - hwdrvchar_writable(&snd));
	uintptr_t ok = (s == 0 && usage == 0);
	errcnt += !ok;
	printf("sndtest: off: %u samples sent, usage %u, %s\n",
		(unsigned)s, (unsigned)usage, (ok ? "ok" : "MISMATCH"));

	printf("sndtest: done, %u mismatches\n", (unsigned)errcnt);
	while (1)
		_thread_sleep(_SECS(1));
}
