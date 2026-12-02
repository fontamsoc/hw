// SPDX-License-Identifier: GPL-2.0-only
// 20261202 (c) William Fonkou Tambe

// The ring of samples and the sound device; snd.h describes them.
//
// The interrupt of the device is level sensitive: raised while the free
// bytes of its buffer are at least the threshold, and disabled when
// acknowledged; the callback copies what the ring holds, up to the room of
// the buffer, then enables it again only when it copied samples: enabled on
// an empty ring, it would be raised again at once, forever. It sets "starved"
// instead, and snd_commit() enables it when the ring gets samples again. The
// command register of the device being shared with the callback, the thread
// side sends its commands with preemption disabled.
//
// The count of silent samples which snd_silent() returns leaves out those
// played while paused: the count at the pause is kept, and at the resume, once
// the callback filled the device's buffer again, the silent samples since then
// are added to those to leave out.

#include <stdint.h>

#include <_os.h>

#define HWDRVCHAR_DATATYPE uint32_t
#include "hwdrvchar.h"
#include "hwdrvirqctrl.h"

#include "snd.h"

#define IRQ_SND 4
#define MASK (MPLAYER_RINGSZ - 1)

// Free bytes of the device's buffer which raise the interrupt: half of it.
#define THRESHOLD 2048

uint32_t snd_ring[MPLAYER_RINGSZ];

static hwdrvchar_t dev = {.addr = (void *)0xd08};
static volatile uint32_t widx, ridx;
static volatile uint32_t starved = 1, paused;
static uint32_t rate;
static uint32_t pausesil, pausez; // Silent samples while paused, summed; the count at the pause.

// The callback, in the trap context: a bounded copy, no errno, no printing.
static void sndirq (_irq_t *i) {
	(void)i;
	uint32_t r = ridx, n = 0;
	if (!paused) {
		uint32_t lvl = (widx - r);
		n = (hwdrvchar_writable(&dev) / sizeof(uint32_t));
		if (n > lvl)
			n = lvl;
		volatile uint32_t *dat = (volatile uint32_t *)dev.addr;
		for (uint32_t k = 0; k < n; ++k)
			*dat = snd_ring[(r + k) & MASK];
		ridx = (r + n);
	}
	if (n)
		hwdrvchar_interrupt(&dev, THRESHOLD);
	else
		starved = 1;
}
static _IRQ_DEF(sndirqdef, IRQ_SND, sndirq);

// Enable the interrupt when the callback left it disabled and there are
// samples to play; preemption disabled. Return whether it did.
static int arm (void) {
	if (starved && !paused && widx != ridx) {
		starved = 0;
		hwdrvchar_interrupt(&dev, THRESHOLD);
		return 1;
	}
	return 0;
}

// The interrupt just enabled by arm(), wait for the callback to take samples
// from the read index r, which it does at once: the callback left it disabled
// when the free bytes of the buffer were at least the threshold, or the buffer
// was emptied. The wait is bounded all the same.
static void settle (uint32_t r) {
	_date_t e = (_clkcycles() + _MSECS(10));
	while (ridx == r && _clkcycles() < e)
		;
}

// The count of samples which the device sent silent, its buffer being empty,
// since it was turned on; preemption disabled.
static uint32_t devsilent (void) {
	void *cmd = (dev.addr + sizeof(uintptr_t));
	uintptr_t d;
	do {
		d = ((3 << 2) | HWDRVCHAR_CMDGETBUFFERUSAGE);
		d = _xchg((uintptr_t *)cmd, d);
	} while ((d & 0b11) != HWDRVCHAR_CMDDEVRDY);
	d = HWDRVCHAR_CMDDEVRDY;
	d = _xchg((uintptr_t *)cmd, d);
	return (uint32_t)(d >> 2);
}

void snd_init (void) {
	rate = 44100;
	_preempt_disable();
	hwdrvchar_init(&dev, rate);
	_preempt_enable();
	_irq_register(&sndirqdef);
	_preempt_disable(); // Insure the irqctrl transaction is not interrupted.
	hwdrvirqctrl_ena(IRQ_SND, 1);
	_preempt_enable();
}

uint32_t snd_space (uint32_t **p) {
	uint32_t w = widx;
	uint32_t room = (MPLAYER_RINGSZ - MPLAYER_FFTSZ - (w - ridx));
	uint32_t end = (MPLAYER_RINGSZ - (w & MASK));
	*p = &snd_ring[w & MASK];
	return ((room < end) ? room : end);
}

void snd_commit (uint32_t n) {
	widx += n;
	if (starved) {
		uint32_t r = ridx;
		_preempt_disable();
		int a = arm();
		_preempt_enable();
		if (a)
			settle(r);
	}
}

uint32_t snd_readidx (void) {
	return ridx;
}

uint32_t snd_writeidx (void) {
	return widx;
}

void snd_drop (void) {
	_preempt_disable();
	ridx = widx;
	_preempt_enable();
}

void snd_pause (int on) {
	on = (on != 0);
	if ((uint32_t)on == paused)
		return;
	uint32_t r = ridx;
	_preempt_disable();
	if (on)
		pausez = devsilent();
	paused = on;
	int a = (!on && arm());
	_preempt_enable();
	if (on)
		return;
	if (a)
		settle(r);
	_preempt_disable();
	pausesil += (devsilent() - pausez);
	_preempt_enable();
}

void snd_setrate (uint32_t r) {
	if (r == rate)
		return;
	rate = r;
	_preempt_disable();
	// hwdrvchar_init() waits for the device's buffer to empty, then leaves
	// the interrupt disabled.
	hwdrvchar_init(&dev, r);
	starved = 1;
	uint32_t i = ridx;
	int a = arm();
	_preempt_enable();
	if (a)
		settle(i);
}

uint32_t snd_rate (void) {
	return rate;
}

void snd_window (const uint32_t **a, uint32_t *na, const uint32_t **b) {
	uint32_t s = ((ridx - MPLAYER_FFTSZ) & MASK);
	uint32_t n = (MPLAYER_RINGSZ - s);
	*a = &snd_ring[s];
	*na = ((n < MPLAYER_FFTSZ) ? n : MPLAYER_FFTSZ);
	*b = &snd_ring[0];
}

uint32_t snd_silent (void) {
	_preempt_disable();
	uint32_t s = ((paused ? pausez : devsilent()) - pausesil);
	_preempt_enable();
	return s;
}
