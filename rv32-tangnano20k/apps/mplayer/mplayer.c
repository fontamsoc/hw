// SPDX-License-Identifier: GPL-2.0-only
// 20261202 (c) William Fonkou Tambe

// A music player: the files of the folder MPLAYER_DIR of the microSD card,
// which fatfs/fatfs.c mounts before main() runs, decoded by FFmpeg (WAV,
// FLAC, and MP3 unless MPLAYER_MP3 is null), played through the sound of the
// HDMI output, dev/fbuf at 0xd08, while the screen shows one of the views of
// view/view.h with the spectrum of what plays. The buttons:
// - S1, pin 88: play or pause; held 4 s, it resets the system;
// - S2, pin 87: the next track when released within MPLAYER_HOLDMS; held, the
//   previous track at MPLAYER_HOLDMS, then again every MPLAYER_HOLDMS, the
//   screen following, the track selected playing from its start once S2 is
//   released.
// The tracks are the regular files of MPLAYER_DIR, but those whose name
// starts with ".", whose extension an enabled demuxer claims (its name when it
// claims none), sorted by strcmp(); playing wraps around the end. A track at a
// rate other than 32000, 44100 and 48000 samples per second, or which fails,
// is skipped, a line telling why. Each track's line on the UART gives its
// number, its name, its codec and rate; once it is decoded, the samples which
// the sound played silent meanwhile, its buffer having run empty, but while
// paused: none when the decoding keeps up.
//
// Contexts: main(), the decoding thread, makes every FFmpeg call, FFmpeg being
// built without threads; it fills the ring of snd.c, which the callback of the
// sound's interrupt plays; the UI thread draws the view MPLAYER_FPS times a
// second, from the samples which played last; a timer callback samples the
// buttons every 10 ms.
//
// The defines MPLAYER_* which follow, and those of view/view.h, snd.h,
// spectrum.h and fatfs/fatfs.c, are set through the environment, ie:
// make clean && CFLAGS='-DMPLAYER_DIR=\"/music/\"' make
// as "make CFLAGS=..." replaces the flags of the makefile, and "make clean"
// is needed since the makefile does not rebuild when only the defines change.

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <errno.h>
#include <fcntl.h>
#include <unistd.h>
#include <dirent.h>
#include <sys/stat.h>

#include <_os.h>

#include "hwdrvfbuf.h"
#include "hwdrvgpio.h"

#include "libavformat/avformat.h"
#include "libavcodec/avcodec.h"
#include "libavutil/dict.h"
#include "libavutil/log.h"

#include "snd.h"
#include "spectrum.h"
#include "view/draw.h"
#include "view/view.h"

#ifndef MPLAYER_DIR
#define MPLAYER_DIR "/" // The folder of the tracks; the trailing "/" is optional.
#endif
#ifndef MPLAYER_HOLDMS
#define MPLAYER_HOLDMS 600 // A hold of S2 which means previous, and its repeat.
#endif
#ifndef MPLAYER_MP3
#define MPLAYER_MP3 1 // When null, MP3 is left out of the lists of ffmpeg-gen, as of the tracks.
#endif
#ifndef MPLAYER_UISTACKSZ
#define MPLAYER_UISTACKSZ (32*1024) // Bytes of the stack of the UI thread.
#endif

static_assert((MPLAYER_HOLDMS >= 100), "MPLAYER_HOLDMS: at least 100 ms");

static hwdrvfbuf_t fb = {.addr = (void *)0xd00};
static hwdrvgpio_t btns = {.addr = (void *)0xd90};

// ---------------------------------------------------------------------------
// The buttons: a timer callback samples them every 10 ms; a button changes
// state after 3 samples alike; both start as pressed, so that the press which
// released the reset is ignored until released.

#define BTNMS 10
#define EV_PLAYPAUSE 1 // S1 pressed.
#define EV_NEXT 2 // S2 released within MPLAYER_HOLDMS.
#define EV_RELEASE 4 // S2 released after a hold: play the track selected.

static volatile uintptr_t events; // EV_*, which main() takes with _xchg().
static volatile uintptr_t prevsteps; // Steps back while S2 is held.
static volatile uintptr_t s2held; // S2 held past MPLAYER_HOLDMS.

static void btncb (_timer_t *t) {
	static uint8_t stable = 3, cand = 3, cnt, armed;
	static uint32_t held;
	uintptr_t v = (hwdrvgpio_get(&btns) & 3);
	if (v == cand) {
		if (cnt < 3)
			++cnt;
	} else {
		cand = v;
		cnt = 1;
	}
	if (cnt == 3 && cand != stable) {
		uintptr_t ch = (cand ^ stable);
		stable = cand;
		if (ch & 1) {
			if ((stable & 1) && (armed & 1))
				_atomic_or(&events, EV_PLAYPAUSE);
			if (!(stable & 1))
				armed |= 1;
		}
		if (ch & 2) {
			if (stable & 2)
				held = 0;
			else {
				if (armed & 2)
					_atomic_or(&events, (s2held ? EV_RELEASE : EV_NEXT));
				armed |= 2;
				s2held = 0;
			}
		}
	}
	if ((stable & 2) && (armed & 2)) {
		held += BTNMS;
		if (held >= MPLAYER_HOLDMS) {
			held = 0;
			s2held = 1;
			_atomic_add(&prevsteps, 1);
		}
	}
	_timer_arm(t, (_clkcycles() + _MSECS(BTNMS)));
}
static _TIMER_DEF(btntimer, btncb);

// ---------------------------------------------------------------------------
// What the screen shows: records which main() publishes, each from the write
// index of the ring at which its samples start, the UI thread showing the
// latest which the read index reached.

#define NREC 8
typedef struct {
	viewtrack_t t;
	uint32_t start; // Write index of the ring of its first sample.
	char msg[2][64]; // A message instead of a track, when msg[0][0].
} rec_t;
static rec_t recs[NREC];
static volatile uint32_t recseq; // Count of records published; the latest is recs[(recseq-1)%NREC].
static volatile uintptr_t paused; // S1's state.
static volatile uintptr_t decoding; // A track's samples are being written, and must keep up.

static void publish (const viewtrack_t *t, const char *m1, const char *m2) {
	rec_t *r = &recs[recseq % NREC];
	if (t)
		r->t = *t;
	snprintf(r->msg[0], sizeof(r->msg[0]), "%s", (m1 ? m1 : ""));
	snprintf(r->msg[1], sizeof(r->msg[1]), "%s", (m2 ? m2 : ""));
	r->start = snd_writeidx();
	++recseq;
}

// ---------------------------------------------------------------------------
// The UI thread: at each frame, the record to show, a layout drawn and encoded
// when it changes, the spectrum and the view's update in the buffer not being
// displayed, which is then displayed from the next frame start; a buffer is
// written only once the frame start which retired it went by.

static drawlayout_t lay;
static spectrum_t sp;
static uint32_t uistack[MPLAYER_UISTACKSZ / 4];

// The samples which the ring holds below which the decoding comes first: a
// frame is then skipped, and a layout being drawn gives way.
#define RINGLOW (snd_rate() / 4)

// Called by view/draw.c while a layout is drawn and encoded, which takes
// tenths of a second: while a track decodes with fewer than RINGLOW samples
// ahead of the sound, the decoding gets the processor, up to 50 ms at a
// time, the layout then progressing at least 5 ms, so that it ends even when
// the decoding cannot keep up.
static _date_t uiyieldt;
static void uiyield (void) {
	_date_t t = _clkcycles();
	if ((t - uiyieldt) < _MSECS(5))
		return;
	_date_t e = (t + _MSECS(50));
	while (decoding && !paused && (snd_writeidx() - snd_readidx()) < RINGLOW && _clkcycles() < e)
		_thread_sleep(_MSECS(5));
	uiyieldt = _clkcycles();
}

static void uithread (void *arg) {
	(void)arg;
	uint32_t *bufs[2] = {fb.buf, (fb.buf + (fb.width * fb.height))};
	static uint32_t canvasbuf[DRAW_W * DRAW_H];
	drawsurf_t canvas = {canvasbuf, DRAW_W, DRAW_H, DRAW_W};
	int shown = 0, ok = 0, copy = 0;
	uint32_t seq = 0, rate = 0;
	const rec_t *r = NULL;
	uintptr_t fset = hwdrvfbuf_getinfo(&fb, HWDRVFBUF_GETINFO_FRAMES);
	_date_t next = _clkcycles(), shownt = next;
	draw_yield = uiyield;
	for (;;) {
		next += (_clkfreq() / MPLAYER_FPS);
		_date_t now = _clkcycles();
		if (next < now)
			next = now;
		_thread_sleepuntil(next);
		// The record to show: the latest whose start the read index reached.
		uint32_t n = recseq, ridx = snd_readidx();
		const rec_t *cur = NULL;
		uint32_t cseq = 0;
		for (uint32_t k = 0; k < NREC && k < n; ++k) {
			const rec_t *q = &recs[(n - 1 - k) % NREC];
			if ((int32_t)(ridx - q->start) >= 0) {
				cur = q;
				cseq = (n - k);
				break;
			}
		}
		if (!cur)
			continue;
		// While a track decodes, a frame is skipped when the ring holds less
		// than RINGLOW samples, the decoding coming first, but for a frame a
		// second, which the elapsed time needs. Layouts are never skipped.
		int relayout = (cseq != seq);
		if (!relayout && ok && decoding && !paused && (snd_writeidx() - ridx) < RINGLOW &&
			(_clkcycles() - shownt) < _clkfreq())
			continue;
		while (hwdrvfbuf_getinfo(&fb, HWDRVFBUF_GETINFO_FRAMES) == fset)
			_thread_sleep(_MSECS(1));
		int back = (shown ^ 1);
		int full = 0;
		if (relayout) {
			r = cur;
			seq = cseq;
			if (r->msg[0][0])
				view_message(&canvas, r->msg[0], r->msg[1]);
			else
				view_draw(&canvas, &r->t);
			ok = (draw_encode(&lay, &canvas, bufs[back]) != 0);
			if (!ok)
				printf("❌ ERROR: the layout does not fit its tables\n");
			copy = 1;
			full = 1;
		} else if (copy) {
			memcpy(bufs[back], bufs[shown], (lay.words * sizeof(uint32_t)));
			copy = 0;
			full = 1;
		}
		if (ok && !r->msg[0][0]) {
			if (r->t.rate != rate) {
				rate = r->t.rate;
				spectrum_init(&sp, view_edges, view_bands, rate);
			}
			const uint32_t *a, *b;
			uint32_t na;
			snd_window(&a, &na, &b);
			spectrum_frame(&sp, a, na, b, paused);
			viewstate_t st = {
				.elapsed = (uint32_t)(((uint64_t)(ridx - r->start) * 1000) / (rate ? rate : 1)),
				.paused = (int)paused,
				.sp = &sp,
			};
			view_update(&lay, bufs[back], back, &r->t, &st, full);
		}
		hwdrvfbuf_setbuf(&fb, back);
		fset = hwdrvfbuf_getinfo(&fb, HWDRVFBUF_GETINFO_FRAMES);
		shown = back;
		shownt = _clkcycles();
	}
}

// ---------------------------------------------------------------------------
// The tracks.

static char dirpath[256];
static char **names;
static uint32_t ntracks;

static int cmpname (const void *a, const void *b) {
	return strcmp(*(char *const *)a, *(char *const *)b);
}

// Whether an enabled demuxer claims the extension of name: one of its
// extensions, or its name when it has none.
static int claimed (const char *name) {
	const char *dot = strrchr(name, '.');
	if (!dot || !dot[1])
		return 0;
	const AVInputFormat *f;
	void *it = NULL;
	while ((f = av_demuxer_iterate(&it))) {
		const char *e = (f->extensions ? f->extensions : f->name);
		size_t n = strlen(dot + 1);
		while (*e) {
			const char *c = strchr(e, ',');
			size_t m = (c ? (size_t)(c - e) : strlen(e));
			if (m == n && !strncasecmp(e, (dot + 1), n))
				return 1;
			e += (m + (c != NULL));
		}
	}
	return 0;
}

// Fill names[] with the tracks of MPLAYER_DIR; return -1 when the folder
// cannot be read.
static int scan (void) {
	for (uint32_t i = 0; i < ntracks; ++i)
		free(names[i]);
	free(names);
	names = NULL;
	ntracks = 0;
	DIR *d = opendir(dirpath);
	if (!d)
		return -1;
	uint32_t cap = 0;
	struct dirent *e;
	while ((e = readdir(d))) {
		if (e->d_name[0] == '.' || !claimed(e->d_name))
			continue;
		char p[sizeof(dirpath) + 256];
		struct stat st;
		snprintf(p, sizeof(p), "%s%s", dirpath, e->d_name);
		if (stat(p, &st) || !S_ISREG(st.st_mode))
			continue;
		if (ntracks == cap) {
			cap = (cap ? (cap * 2) : 64);
			char **nn = realloc(names, (cap * sizeof(char *)));
			if (!nn)
				break;
			names = nn;
		}
		if (!(names[ntracks] = strdup(e->d_name)))
			break;
		++ntracks;
	}
	closedir(d);
	qsort(names, ntracks, sizeof(char *), cmpname);
	return 0;
}

// FFmpeg's error messages, as their format strings: newlib lacks "%ll", and
// a "%s" after a 64-bit argument would read a wild pointer, hence FFmpeg
// never formats at run time.
static void logcb (void *avcl, int level, const char *fmt, va_list vl) {
	(void)avcl;
	(void)vl;
	if (level <= AV_LOG_ERROR)
		printf("ffmpeg: %s", fmt);
}

// An open track.
typedef struct {
	int fd;
	uint8_t *iobuf;
	AVIOContext *pb;
	AVFormatContext *fc;
	AVCodecContext *cc;
	AVPacket *pkt;
	AVFrame *fr; // The first frame decoded, held until played.
	int si, held, eof;
	int started; // Samples of it went into the ring.
	uint32_t silent; // snd_silent() at its first samples.
	viewtrack_t t;
} track_t;

static int rd (void *opaque, uint8_t *buf, int n) {
	int r = read(((track_t *)opaque)->fd, buf, n);
	return ((r > 0) ? r : ((r == 0) ? AVERROR_EOF : AVERROR(EIO)));
}

static int64_t sk (void *opaque, int64_t off, int whence) {
	int fd = ((track_t *)opaque)->fd;
	if (whence == AVSEEK_SIZE) {
		struct stat st;
		return ((fstat(fd, &st) == 0) ? (int64_t)st.st_size : AVERROR(EIO));
	}
	off_t r = lseek(fd, (off_t)off, (whence & ~AVSEEK_FORCE));
	return ((r < 0) ? AVERROR(EIO) : (int64_t)r);
}

static void tclose (track_t *k) {
	av_frame_free(&k->fr);
	av_packet_free(&k->pkt);
	avcodec_free_context(&k->cc);
	if (k->fc)
		avformat_close_input(&k->fc);
	if (k->pb) {
		av_freep(&k->pb->buffer);
		avio_context_free(&k->pb);
	} else
		av_free(k->iobuf);
	if (k->fd >= 0)
		close(k->fd);
	memset(k, 0, sizeof(*k));
	k->fd = -1;
}

// Copy UTF-8, cut on a character boundary.
static void ucopy (char *d, size_t n, const char *s) {
	size_t l = strlen(s);
	if (l >= n) {
		l = (n - 1);
		while (l && (((uint8_t)s[l]) & 0xc0) == 0x80)
			--l;
	}
	memcpy(d, s, l);
	d[l] = 0;
}

static const char *meta (AVFormatContext *fc, AVStream *st, const char *key) {
	AVDictionaryEntry *e = av_dict_get(fc->metadata, key, NULL, 0);
	if (!e)
		e = av_dict_get(st->metadata, key, NULL, 0);
	return ((e && e->value[0]) ? e->value : NULL);
}

// Decode until a frame comes, which k->fr then holds; return 0, or
// AVERROR_EOF at the end of the file. A frame which fails to decode is
// skipped, as the program ffmpeg does, logcb() having printed why: each
// failure takes a packet more, up to the end of the file.
static int decodeone (track_t *k) {
	for (;;) {
		int r = avcodec_receive_frame(k->cc, k->fr);
		if (r == 0) {
			k->held = 1;
			return 0;
		}
		if (k->eof || r == AVERROR_EOF)
			return AVERROR_EOF;
		r = av_read_frame(k->fc, k->pkt);
		if (r < 0) {
			k->eof = 1;
			avcodec_send_packet(k->cc, NULL);
			continue;
		}
		if (k->pkt->stream_index == k->si)
			avcodec_send_packet(k->cc, k->pkt);
		av_packet_unref(k->pkt);
	}
}

// Open track i up to its first frame, which gives its rate, channels and
// depth: the record of the screen filled; return NULL on success, else why it
// fails.
static const char *topen (track_t *k, uint32_t i) {
	char p[sizeof(dirpath) + 256];
	const AVCodec *dec;
	memset(k, 0, sizeof(*k));
	snprintf(p, sizeof(p), "%s%s", dirpath, names[i]);
	if ((k->fd = open(p, O_RDONLY)) < 0)
		return "cannot be opened";
	if (!(k->iobuf = av_malloc(32768)) ||
		!(k->pb = avio_alloc_context(k->iobuf, 32768, 0, k, rd, NULL, sk)) ||
		!(k->fc = avformat_alloc_context()) || !(k->pkt = av_packet_alloc()) || !(k->fr = av_frame_alloc()))
		return "no memory";
	k->fc->pb = k->pb;
	k->fc->flags |= AVFMT_FLAG_CUSTOM_IO;
	k->fc->probesize = 32768;
	if (avformat_open_input(&k->fc, p, NULL, NULL) < 0)
		return "not a format known";
	// The first audio stream which is not a cover picture; its decoder
	// learns the rate and channels from its first frame, which spares
	// avformat_find_stream_info().
	k->si = -1;
	for (unsigned s = 0; s < k->fc->nb_streams; ++s) {
		AVStream *st = k->fc->streams[s];
		if (st->codecpar->codec_type == AVMEDIA_TYPE_AUDIO && !(st->disposition & AV_DISPOSITION_ATTACHED_PIC)) {
			k->si = (int)s;
			break;
		}
	}
	if (k->si < 0)
		return "no audio";
	AVStream *st = k->fc->streams[k->si];
	if (!(dec = avcodec_find_decoder(st->codecpar->codec_id)))
		return "no decoder for its codec";
	if (!(k->cc = avcodec_alloc_context3(dec)) || avcodec_parameters_to_context(k->cc, st->codecpar) < 0)
		return "no memory";
	k->cc->request_sample_fmt = AV_SAMPLE_FMT_S16;
	if (avcodec_open2(k->cc, dec, NULL) < 0)
		return "its decoder fails to open";
	if (decodeone(k))
		return "no frame decoded";
	viewtrack_t *t = &k->t;
	const char *s;
	ucopy(t->title, sizeof(t->title), ((s = meta(k->fc, st, "title")) ? s : names[i]));
	ucopy(t->artist, sizeof(t->artist), ((s = meta(k->fc, st, "artist")) ? s :
		((s = meta(k->fc, st, "album_artist")) ? s : "")));
	ucopy(t->album, sizeof(t->album), ((s = meta(k->fc, st, "album")) ? s : ""));
	t->rate = k->fr->sample_rate;
	if (dec->id == AV_CODEC_ID_FLAC) {
		snprintf(t->codec, sizeof(t->codec), "FLAC");
		t->bits = (k->cc->bits_per_raw_sample ? k->cc->bits_per_raw_sample : 16);
	} else if (dec->id == AV_CODEC_ID_MP3) {
		snprintf(t->codec, sizeof(t->codec), "MP3");
		t->kbps = (uint32_t)((k->cc->bit_rate ? k->cc->bit_rate : k->fc->bit_rate) / 1000);
	} else {
		snprintf(t->codec, sizeof(t->codec), "WAV");
		t->bits = av_get_bits_per_sample(dec->id);
	}
	if (st->duration > 0 && st->time_base.den)
		t->duration = (uint32_t)((st->duration * 1000 * st->time_base.num) / st->time_base.den);
	else if (k->fc->duration > 0)
		t->duration = (uint32_t)(k->fc->duration / 1000);
	else if (t->kbps) {
		struct stat sst;
		if (!fstat(k->fd, &sst))
			t->duration = (uint32_t)(((uint64_t)sst.st_size * 8) / t->kbps);
	}
	t->index = (i + 1);
	t->count = ntracks;
	if (t->rate != 32000 && t->rate != 44100 && t->rate != 48000)
		return "rate not supported: 32000, 44100 and 48000 only";
	return NULL;
}

// A sample to 16 bits, rounded, saturated.
static inline int16_t s16 (int32_t v) {
	int32_t r = ((v >> 16) + ((v >> 15) & 1));
	return (int16_t)((r > 32767) ? 32767 : r);
}

// Convert n samples of frame f from sample o into device words at d: stereo,
// [31:16] right, [15:0] left; mono duplicated, beyond two channels the first
// two.
static void convert (const AVFrame *f, uint32_t o, uint32_t n, uint32_t *d) {
	int ch = f->ch_layout.nb_channels;
	int r = ((ch > 1) ? 1 : 0);
	switch (f->format) {
	case AV_SAMPLE_FMT_S16:
		if (ch == 2) {
			memcpy(d, (f->data[0] + (o * 4)), (n * 4));
			break;
		} else {
			const int16_t *s = (((const int16_t *)f->data[0]) + (o * ch));
			for (uint32_t i = 0; i < n; ++i, s += ch)
				d[i] = (((uint32_t)(uint16_t)s[r] << 16) | (uint16_t)s[0]);
		}
		break;
	case AV_SAMPLE_FMT_S16P: {
		const int16_t *a = (((const int16_t *)f->data[0]) + o), *b = (((const int16_t *)f->data[r]) + o);
		for (uint32_t i = 0; i < n; ++i)
			d[i] = (((uint32_t)(uint16_t)b[i] << 16) | (uint16_t)a[i]);
		break; }
	case AV_SAMPLE_FMT_S32: {
		const int32_t *s = (((const int32_t *)f->data[0]) + (o * ch));
		for (uint32_t i = 0; i < n; ++i, s += ch)
			d[i] = (((uint32_t)(uint16_t)s16(s[r]) << 16) | (uint16_t)s16(s[0]));
		break; }
	case AV_SAMPLE_FMT_S32P: {
		const int32_t *a = (((const int32_t *)f->data[0]) + o), *b = (((const int32_t *)f->data[r]) + o);
		for (uint32_t i = 0; i < n; ++i)
			d[i] = (((uint32_t)(uint16_t)s16(b[i]) << 16) | (uint16_t)s16(a[i]));
		break; }
	default:
		memset(d, 0, (n * 4));
	}
}

// What ends a track: its end, S2, or its rate changing, which the sound
// cannot follow.
enum { END_NATURAL, END_NEXT, END_PREV, END_RATE };

// Take the events which apply while a track plays: S1 toggles the pause;
// return END_NEXT or END_PREV when S2 says so, else -1.
static int pollev (void) {
	uintptr_t e = _xchg(&events, 0);
	if (e & EV_PLAYPAUSE) {
		paused ^= 1;
		snd_pause((int)paused);
	}
	if (prevsteps)
		return END_PREV;
	if (e & EV_NEXT)
		return END_NEXT;
	return -1;
}

// Play the track open in k: its frames converted into the ring, waiting for
// room; return what ended it.
static int play (track_t *k) {
	decoding = 1;
	for (;;) {
		if (!k->held && decodeone(k))
			break;
		if (k->fr->sample_rate != (int)k->t.rate) {
			decoding = 0;
			return END_RATE;
		}
		uint32_t o = 0, n = (uint32_t)k->fr->nb_samples;
		while (o < n) {
			int e = pollev();
			if (e >= 0) {
				decoding = 0;
				return e;
			}
			uint32_t *p;
			uint32_t room = snd_space(&p);
			if (!room) {
				_thread_sleep(_MSECS(10));
				continue;
			}
			uint32_t m = (((n - o) < room) ? (n - o) : room);
			convert(k->fr, o, m, p);
			snd_commit(m);
			o += m;
			if (!k->started) {
				// The silence which preceded the first samples is no underrun.
				k->silent = snd_silent();
				k->started = 1;
			}
		}
		av_frame_unref(k->fr);
		k->held = 0;
	}
	decoding = 0;
	return END_NATURAL;
}

// Wait for an event while a message shows: S2 (rescan).
static void waitnext (void) {
	for (;;) {
		uintptr_t e = _xchg(&events, 0);
		if ((e & (EV_NEXT | EV_RELEASE)) || _xchg(&prevsteps, 0))
			return;
		_thread_sleep(_MSECS(50));
	}
}

// The rate of the next track differs: the ring, which plays the end of the
// track before, is played out first, S1 pausing it meanwhile as ever. S2
// cuts it short: released, the next track is the one to come; held, its
// steps are left to the caller, which counts them from the track before.
static void setrate (uint32_t rate) {
	if (rate == snd_rate())
		return;
	while (snd_readidx() != snd_writeidx()) {
		uintptr_t e = _xchg(&events, 0);
		if (e & EV_PLAYPAUSE) {
			paused ^= 1;
			snd_pause((int)paused);
		}
		if (e & EV_RELEASE)
			_atomic_or(&events, EV_RELEASE);
		if ((e & EV_NEXT) || prevsteps) {
			snd_drop();
			break;
		}
		_thread_sleep(_MSECS(10));
	}
	snd_setrate(rate);
}

int main (void) {
	printf("🎵 Starting mplayer ...\n");
	av_log_set_callback(logcb);
	snprintf(dirpath, sizeof(dirpath), "%s%s", MPLAYER_DIR,
		((MPLAYER_DIR[0] && MPLAYER_DIR[strlen(MPLAYER_DIR) - 1] == '/') ? "" : "/"));
	hwdrvfbuf_init(&fb);
	snd_init();
	_timer_arm(&btntimer, (_clkcycles() + _MSECS(BTNMS)));
	publish(NULL, "Starting", "");
	_thread_t *ui = _thread_create(uistack, sizeof(uistack), uithread, NULL);
	if (!ui) {
		printf("❌ ERROR: no UI thread\n");
		return 1;
	}
	_thread_sched(ui);
	for (;;) {
		if (scan() < 0) {
			printf("❌ ERROR: %s cannot be read; is a card inserted? Press S2 to retry\n", dirpath);
			publish(NULL, "No music folder", "Insert a card with " MPLAYER_DIR ", then press S2");
			waitnext();
			continue;
		}
		if (!ntracks) {
			printf("❌ ERROR: no track in %s; press S2 to retry\n", dirpath);
			publish(NULL, "No music in " MPLAYER_DIR, (MPLAYER_MP3 ? "WAV, FLAC or MP3 files; then press S2" :
				"WAV or FLAC files; then press S2"));
			waitnext();
			continue;
		}
		printf("📂 %u track%s in %s\n", (unsigned)ntracks, ((ntracks == 1) ? "" : "s"), dirpath);
		// i, the track; dir, the direction of the last move, which a track
		// failing to open keeps; cur, the track whose samples play, to which
		// S2 applies: the track before i until the samples of i are reached.
		uint32_t i = 0, fails = 0, dir = 1, cur = 0;
		while (ntracks) {
			track_t k;
			const char *why = topen(&k, i);
			if (why) {
				printf("❌ ERROR: %s: %s\n", names[i], why);
				tclose(&k);
				if (++fails >= ntracks) {
					publish(NULL, "No track plays", "press S2 to retry");
					waitnext();
					break;
				}
				i = ((i + dir) % ntracks);
				continue;
			}
			fails = 0;
			// While S2 is held, a step only shows its track; released, the
			// track shown plays from its start.
			if (s2held || prevsteps) {
				publish(&k.t, NULL, NULL);
				tclose(&k);
				uintptr_t n = 0;
				for (;;) {
					uintptr_t e = _xchg(&events, 0);
					if (e & EV_PLAYPAUSE) {
						paused ^= 1;
						snd_pause((int)paused);
					}
					if ((n = _xchg(&prevsteps, 0)))
						break;
					if (e & (EV_RELEASE | EV_NEXT)) {
						s2held = 0;
						break;
					}
					_thread_sleep(_MSECS(10));
				}
				if (n) {
					i = ((i + ntracks - (n % ntracks)) % ntracks);
					dir = (ntracks - 1);
					continue;
				}
				if ((why = topen(&k, i))) {
					printf("❌ ERROR: %s: %s\n", names[i], why);
					tclose(&k);
					i = ((i + dir) % ntracks);
					continue;
				}
			}
			setrate(k.t.rate);
			uintptr_t steps = _xchg(&prevsteps, 0);
			if (steps) {
				// S2 was held while the ring played out the track before.
				tclose(&k);
				i = ((cur + ntracks - (steps % ntracks)) % ntracks);
				dir = (ntracks - 1);
				continue;
			}
			uint32_t start = snd_writeidx(), was = cur;
			cur = i;
			publish(&k.t, NULL, NULL);
			printf("▶️ %u/%u %s | %s %u Hz\n", (unsigned)k.t.index, (unsigned)k.t.count, names[i], k.t.codec,
				(unsigned)k.t.rate);
			int end = play(&k);
			uint32_t silent = (k.started ? (snd_silent() - k.silent) : 0);
			tclose(&k);
			if (end == END_RATE)
				printf("❌ ERROR: %s: its rate changes\n", names[i]);
			if (end == END_NEXT || end == END_PREV) {
				// S2 while the ring still played the track before, the
				// samples of i following: S2 applies to the track before.
				if ((int32_t)(snd_readidx() - start) < 0)
					cur = was;
				snd_drop();
			}
			printf("⏹️ %u silent samples\n", (unsigned)silent);
			if (end == END_PREV) {
				uintptr_t n = _xchg(&prevsteps, 0);
				i = ((cur + ntracks - (n % ntracks)) % ntracks);
				dir = (ntracks - 1);
			} else {
				i = ((((end == END_NEXT) ? cur : i) + 1) % ntracks);
				dir = 1;
			}
		}
	}
	return 0;
}
