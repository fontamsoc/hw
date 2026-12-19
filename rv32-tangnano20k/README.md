<div align="center">

# RV32 SoC — Tang Nano 20K

**A single-core RISC-V system-on-chip built around the FonTamPU (`ftpu`) core complex,
targeting the Sipeed Tang Nano 20K.**

![Board](https://img.shields.io/badge/board-Sipeed%20Tang%20Nano%2020K-8A2BE2)
![FPGA](https://img.shields.io/badge/FPGA-GW2AR--LV18QN88C8%2FI7-blue)
![ISA](https://img.shields.io/badge/ISA-RV32IMA-orange)
![Clock](https://img.shields.io/badge/f__core-54%20MHz-brightgreen)
![Bus](https://img.shields.io/badge/bus-Wishbone%2032--bit-lightgrey)
![License](https://img.shields.io/badge/license-GPL--2.0--only-informational)

</div>

---

## Contents

- [Overview](#overview)
- [Block diagram](#block-diagram)
- [At a glance](#at-a-glance)
- [Memory map](#memory-map)
- [Device registers](#device-registers)
- [Interrupts](#interrupts)
- [CPU configuration](#cpu-configuration)
- [Clocking](#clocking)
- [Reset behaviour](#reset-behaviour)
- [Pin assignment](#pin-assignment)
- [Building the bitstream](#building-the-bitstream)
- [Loading a program](#loading-a-program)
- [The shipped program](#the-shipped-program)
- [Files](#files)
- [Notes and gotchas](#notes-and-gotchas)

---

## Overview

`tangnano20k.sv` is the top level of a compact RV32 SoC: one `ftpu` hart with a private
instruction cache and a private data cache, a Wishbone peripheral interconnect, an interrupt
controller, a UART console, a GPIO driving the six LEDs and another reading the two
buttons, a framebuffer displaying 640x480 at 60 Hz on the HDMI connector and playing
stereo sound through it, a SPI master on the microSD slot, 32 KB of on-chip RAM, the
8 MB SDRAM that shares the FPGA's package, which the framebuffer reads its frames from,
and a *default device* that acknowledges and reports every access to an address no
other device maps.

The program is baked into the initial contents of the on-chip RAM, so the SoC boots
straight into application code at `0x1000`: at synthesis time via `$readmemh` in Gowin
EDA, after placement in the open-source flow, which swaps in another in seconds (see
[Loading a program](#loading-a-program)). The SDRAM is mapped right above the on-chip
RAM and holds the stack and the heap, and at its end the two buffers of the
framebuffer; it is empty at power-up, so a program baked in has to fit in the 32 KB,
and a larger one is loaded from the microSD card by the bootloader, `apps/bootldr`,
baked in instead.

Two flows build it from the same sources and constraints: the open-source one —
yosys, nextpnr-himbaechel, `tools/gowinbram.py` and gowin_pack — through
`yosys/makefile`, and Gowin EDA through `gowin/tangnano20k.gprj`.

---

## Block diagram

<p align="center">
  <img src=".README.md/block_diagram.svg" alt="Tang Nano 20K SoC block diagram: FonTamPU core complex with an 8 KB I-cache and an 8 KB D-cache mastering a 32-bit Wishbone bus with irqctrl, fbuf, its sound, sdspi, serial_uart, sram, the sdram's arbiter, dfltdev and two gpio slaves; the arbiter shares sdram_sdr between the bus and the reads of fbuf, which drives the HDMI pins from the clocks of a second PLL; sdspi drives the microSD slot; dfltdev, serial_uart, the buttons' gpio, fbuf, its sound and sdspi raise interrupt sources 0, 1, 2, 3, 4 and 5 at irqctrl; the button on pin 88 feeds both the reset controller and the buttons' gpio, which also reads the button on pin 87; the LEDs' gpio drives the six LEDs; the SDRAM sits in the FPGA package, outside its fabric" width="960">
</p>

<div align="center">
<sub>Solid lines are Wishbone, clock/reset and I/O paths · dashed lines are interrupt paths</sub>
</div>


---

## At a glance

| | |
| :--- | :--- |
| **Board** | Sipeed Tang Nano 20K |
| **FPGA** | Gowin GW2AR-18 `GW2AR-LV18QN88C8/I7` |
| **Harts** | 1 (`CPU_COUNT = 1`) |
| **ISA** | RV32IMA + Zicsr, Machine and Supervisor privilege |
| **Pipeline** | 4-stage in-order, single issue, branch / JAL / RET prediction |
| **Core & bus clock** | 54 MHz |
| **Bus** | Wishbone, 32-bit data (`XWORDBITSZ = 32`), single master; the SDRAM shared with the framebuffer through an arbiter |
| **Caches** | 8 KB I-cache, direct-mapped · 8 KB D-cache, direct-mapped, write-back |
| **RAM** | 32 KB on-chip (`SRAM_KBSIZE = 32`) + 8 MB SDRAM in the FPGA package (`SDRAM_MAPSZ`) |
| **Console** | UART, 115200 8N1 by default, 256 B RX + 256 B TX buffers, over USB through the on-board BL616 bridge |
| **LEDs** | 6, the outputs 0 to 5 of the GPIO at `0xD80` |
| **Buttons** | 2, S1 and S2, the inputs 0 and 1 of the GPIO at `0xD90`, on pins 88 and 87 — S1 is also the reset button |
| **Video** | 640x480 at 60 Hz on the HDMI connector, as DVI, HDMI while sound is on, from two buffers at the end of the SDRAM, the framebuffer at `0xD00` |
| **Sound** | Stereo LPCM, 16 bits per channel, at 32000, 44100 or 48000 samples per second, within HDMI, from a buffer of 1024 samples, at `0xD08` |
| **SD card** | SPI master on the microSD slot, mode 0, 397 kbps at reset, up to 27 Mbps, 2 KB RX + 2 KB TX buffers, at `0xE00` |
| **Unmapped access** | Acknowledged by `dfltdev`: reads as `nop`, writes dropped, IRQ source 0 raised, address latched at `0xFFFFFFFC` |
| **Interrupt sources** | 6 — `dfltdev` (0), `serial_uart` (1), the buttons' GPIO (2), the framebuffer (3), its sound (4), `sdspi` (5) |
| **Reset vector** | `0x00001000` |
| **Initial `sp`** | `0x005B1000` (below the framebuffer's buffers, at the end of the SDRAM) |
| **Toolchain** | yosys · nextpnr-himbaechel · gowin_pack · Python 3 · openFPGALoader, or Gowin EDA · `riscv32-unknown-elf` GCC |

---

## Memory map

All bases and sizes below are **byte** addresses. The interconnect table in
`tangnano20k.sv` (`WBPI_SDEVS`) stores them as byte values and `lib/wb_mux.sv`
converts them to word indices internally. The table below follows `WBPI_SDEVS`, whose
order is that of the decode walk, the memories first (see
[How the decode works](#how-the-decode-works)); the map after it is in address order.

| # | Device | Module | Base | Last | Size |
| :-: | :--- | :--- | :--- | :--- | ---: |
| 0 | On-chip RAM | `dev/sram.sv` | `0x00001000` | `0x00008FFF` | 32 KB |
| 1 | SDRAM | `dev/sdram_sdr.sv` | `0x00009000` | `0x00808FFF` | 8 MB |
| 2 | Interrupt controller | `dev/irqctrl.sv` | `0x00000F00` | `0x00000F03` | 4 B (1 word) |
| 3 | Framebuffer | `dev/fbuf/fbuf_hdmi.sv` | `0x00000D00` | `0x00000D03` | 4 B (1 word) |
| 4 | Sound | `dev/fbuf/fbuf_hdmi.sv` | `0x00000D08` | `0x00000D0F` | 8 B (2 words) |
| 5 | SD card (SPI mode) | `dev/spi.sv` | `0x00000E00` | `0x00000E07` | 8 B (2 words) |
| 6 | UART console | `dev/serial_uart.sv` | `0x00000F80` | `0x00000F87` | 8 B (2 words) |
| 7 | GPIO, LEDs | `dev/gpio.sv` | `0x00000D80` | `0x00000D87` | 8 B (2 words) |
| 8 | GPIO, buttons | `dev/gpio.sv` | `0x00000D90` | `0x00000D97` | 8 B (2 words) |
| 9 | Default device | `dev/dfltdev.sv` | *every other address* | — | — |
| ↳ | Fault address register | `dev/dfltdev.sv` | `0xFFFFFFFC` | `0xFFFFFFFF` | 4 B (1 word) |

```
 0x00000000        · · · unmapped → dfltdev · · ·    address 0 included
 0x00000CFF
 0x00000D00 ┌────────────────────────────────────┐
            │   fbuf · framebuffer · 4 B         │
 0x00000D03 └────────────────────────────────────┘
 0x00000D04        · · · unmapped → dfltdev · · ·
 0x00000D07
 0x00000D08 ┌────────────────────────────────────┐
            │   fbuf · sound · 8 B               │   0xD08 data · 0xD0C command
 0x00000D0F └────────────────────────────────────┘
 0x00000D10        · · · unmapped → dfltdev · · ·
 0x00000D7F
 0x00000D80 ┌────────────────────────────────────┐
            │   gpio · LEDs · 8 B                │   0xD80 data · 0xD84 command
 0x00000D87 └────────────────────────────────────┘
 0x00000D88        · · · unmapped → dfltdev · · ·
 0x00000D8F
 0x00000D90 ┌────────────────────────────────────┐
            │   gpio · buttons · 8 B             │   0xD90 data · 0xD94 command
 0x00000D97 └────────────────────────────────────┘
 0x00000D98        · · · unmapped → dfltdev · · ·
 0x00000DFF
 0x00000E00 ┌────────────────────────────────────┐
            │   sdspi · SD card · 8 B            │   0xE00 data · 0xE04 command
 0x00000E07 └────────────────────────────────────┘
 0x00000E08        · · · unmapped → dfltdev · · ·
 0x00000EFF
 0x00000F00 ┌────────────────────────────────────┐
            │   irqctrl · 4 B                    │
 0x00000F03 └────────────────────────────────────┘
 0x00000F04        · · · unmapped → dfltdev · · ·
 0x00000F7F
 0x00000F80 ┌────────────────────────────────────┐
            │   serial_uart · 8 B                │   0xF80 data · 0xF84 command
 0x00000F87 └────────────────────────────────────┘
 0x00000F88        · · · unmapped → dfltdev · · ·
 0x00000FFF
 0x00001000 ┌────────────────────────────────────┐   reset vector = 0x00001000
            │   sram · 32 KB · on-chip           │   .text .data .bss
 0x00008FFF └────────────────────────────────────┘
 0x00009000 ┌────────────────────────────────────┐
            │                                    │
            │   sdram · 8 MB · in package        │   heap, stack
            │                                    │   sp starts at 0x005B1000
            ├────────────────────────────────────┤
 0x005B1000 │   framebuffer · buffer 0 · 1.17 MB │   not cached
 0x006DD000 │   framebuffer · buffer 1 · 1.17 MB │
 0x00808FFF └────────────────────────────────────┘
 0x00809000        · · · unmapped → dfltdev · · ·
 0xFFFFFFFB
 0xFFFFFFFC ┌────────────────────────────────────┐
            │   dfltdev · fault address · 4 B    │   read OK · write faults
 0xFFFFFFFF └────────────────────────────────────┘
```

### How the decode works

`WBPI_ADDRLIMIT` is `0x1000 + 32 KB + 8 MB = 0x809000`, and the interconnect sizes its
address bus from that: only bits `[23:2]` of the byte address are carried, with
bits `[31:24]` OR-reduced into a single extra "out of range" bit so
**nothing aliases back into a real device** for any access at or above `0x1000000`.

Slave 9 (`dev/dfltdev.sv`), the last of the ten, is the catch-all for every
address the table does not claim. It never drives `bsy` and acknowledges every access
on the following cycle, so **an unmapped access always completes**. A read returns
the instruction `nop` (`0x00000013`) and a write is dropped. Both are faults: the
address is latched in the fault address register and interrupt source 0 is raised (see
[Device registers](#default-device--every-unmapped-address)). The only access to
unmapped space that is *not* a fault is a read of the fault address register itself,
at `0xFFFFFFFC`.

Decode is a sequential walk of `WBPI_SDEVS` (`lib/wb_mux.sv`): when an address falls
outside the currently selected device's range, the interconnect — once any outstanding
acknowledgements have drained — restarts at entry 0 and advances one entry per cycle,
holding the bus busy, until it finds the range containing the address or exhausts the
table (which selects the default device). Reaching entry *j* therefore costs at least
*j* + 1 stalled cycles: **1 for the on-chip RAM, 2 for the SDRAM**, 3 for the interrupt
controller, 4 for the framebuffer, 5 for its sound, 6 for the SD card, 7 for the UART, 8
and 9 for the GPIOs and 10 for the default device.
Back-to-back accesses within one device cost nothing extra; alternating between two
devices re-walks the table at every switch, hence the order of the table: through the
misses of its caches, the program switches between the two memories far more often than
it touches a device register; the sound and the SD card, whose data words a stream
accesses once per sample or per word, come before the UART and the GPIOs; and the default
device must be the last entry, where the walk ends. The
default-device selection is valid only for the address it was walked for: another
address presented in that cycle restarts the walk, so two consecutive accesses to
unmapped addresses each pay the full walk — the one exception being the word at address
0, which the default entry's own one-word range decodes without a walk.

> [!NOTE]
> The D-cache holds the cacheable window `[0x1000, 0x5B1000)` which `tangnano20k.sv`
> computes (`cpu_dcache_miss_w`): the on-chip RAM, and the SDRAM below the framebuffer's
> buffers. A load or store there which hits the D-cache is no bus transaction; one which
> misses it, and every access outside the window, is, and pays that walk whenever it
> switches device: misses alternating between the stack in the SDRAM and a global in the
> on-chip RAM cost 1 + 2 stalled cycles per round trip, before the devices' own latency.
> Instruction fetches, on the other hand, are cached from *any* address: the I-cache has
> no non-cacheable window, so a fetch from a device register, from the SDRAM or from
> unmapped space (which returns `nop`) is cached exactly like one from the on-chip RAM.

> [!NOTE]
> The Verilator simulator (`rv32-sim/`) has no default device, no GPIOs, no
> framebuffer and no SDRAM: its default slave never acknowledges, so an access to any of
> those addresses
> ends the simulation with a default-slave trap instead of raising an interrupt.
> Interrupt source 0 is reserved there so that source numbering matches the FPGA tops.

---

## Device registers

### Framebuffer — `0x00000D00`

`dev/fbuf/fbuf_hdmi.sv` displays **640x480 at 60 Hz** on the HDMI connector, as DVI,
which HDMI displays accept, or as HDMI while its sound is on (see
[Sound](#sound--0x00000d08)), from one of two buffers at the end of the SDRAM, which it
reads through the SDRAM's arbiter (see [SDRAM](#sdram--0x00009000)). A single 32-bit
register takes its commands, as the interrupt controller's does: a **write** submits a
command, a subsequent **read** retrieves its result.

| Word | Layout |
| :--- | :--- |
| write | `arg[31:2]` · `cmd[1:0]` |
| read | `resp[31:2]` · `cmd[1:0]` |

| `cmd` | Name | Purpose |
| :-: | :--- | :--- |
| `0b00` | `CMDDEVRDY` | Make the device accept a new command; clears `resp` |
| `0b01` | `CMDGETINFO` | Returns the information that `arg` selects, below |
| `0b10` | `CMDSETBUF` | Display the buffer `arg` from the next frame start, or turn video off for `arg = -1`, as for any other value. Returns `arg`, or `-1` when video is turned off |
| `0b11` | `CMDSETINTERRUPT` | Enable the interrupt at the next frame start for a non-null `arg`, disable it otherwise. Returns the count of frames |

| `arg` of `CMDGETINFO` | Returns |
| :-: | :--- |
| 0 | the width, 640 |
| 1 | the height, 480 |
| 2 | the refresh rate, 60 |
| 3 | the count of buffers, 2 |
| 4 | the acceleration version, 1: the repeat count of pixel words |
| 5 | the address of buffer 0, `0x5B1000` |
| 6 | the count of frames since reset |
| 7 | the count of underruns since reset |
| 8 | bits `[15:0]` of the frame sum, snapshotting bits `[31:16]` |
| 9 | bits `[31:16]` of the frame sum, as the last `arg` 8 snapshotted them |
| any other | 0 |

The device has accepted a command only when the `cmd` field read back is `CMDDEVRDY`;
otherwise resend `CMDDEVRDY`. Any non-`CMDDEVRDY` command written while a transaction is
in flight is silently dropped, so use an atomic read-modify-write to stay thread-safe,
which `hwdrvfbuf.h` (in `ftsoc/sw`) does.

**Buffers.** Buffer *n* starts at `0x5B1000` + *n* × 1228800, ie: buffer 0 at
`0x005B1000` and buffer 1 at `0x006DD000`: 640 × 480 32-bit pixel words each, line after
line. `FBUF_ADDR` in `tangnano20k.sv` places them at the end of the SDRAM, where nothing
else lives: the stack pointer starts right below them, and the CPU does not cache them.

| Bits of a pixel word | Field |
| :--- | :--- |
| `[31:24]` | X, the repeat count |
| `[23:16]` | blue |
| `[15:8]` | green |
| `[7:0]` | red |

A pixel word fills the next `(X+2) & 0xFF` pixels of the frame, 256 for `X = 0xFE`. An
uncompressed frame has `X = 0xFF` throughout, one pixel per word, which `HWDRVFBUF_PX()`
sets; a run of up to 255 pixels of one color takes a single word instead, and runs on
across lines. The device reads a frame from the start of its buffer and stops at the word
completing its pixels, hence a frame of runs reads only those. `X = 0xFE` is reserved:
the device shows it as 256 pixels, but `hwdrvfbuf_encblit()` and `hwdrvfbuf_encfill()`
never emit it.

**Frames.** A frame starts at the end of the last visible line of the previous one, the
start of the vertical blanking: the device then takes the buffer that the last
`CMDSETBUF` selected, and reads ahead through the 45 lines of the blanking, 1.43 ms. A
`CMDSETBUF` received after that point takes effect at the next frame start; once that
one has gone by, the buffer displayed before is no longer read. At reset, video is off:
the device sends black frames, which keep the display synchronized, until a `CMDSETBUF`.

| | Horizontal | Vertical |
| :--- | :--- | :--- |
| visible | 640 pixels | 480 lines |
| front porch | 16 | 10 |
| sync pulse | 96, negative | 2, negative |
| back porch | 48 | 33 |
| total | 800 | 525 |

The pixel clock is 25.2 MHz, which makes 60.0 frames per second, from the second PLL
(see [Clocking](#clocking)).

**Interrupt.** Source 3 is raised at a frame start once `CMDSETINTERRUPT` enabled it,
only while the last command is `CMDDEVRDY`, and is disabled again when acknowledged, as
the UART's: a thread waiting for frame starts enables it before each, from the thread
rather than the interrupt handler, as `hwdrvfbuf.h` describes, the handler only waking
the thread; the count of frames that `CMDSETINTERRUPT` returns tells whether the frame
start came before the thread went to sleep.

**Frame sum.** `CMDGETINFO` 8 and 9 return the sum modulo 2³² of the pixel words read for
the last frame read completely, ie: from the start of its buffer to the word completing
its pixels. It is updated at the frame start following that frame, hence it is the sum
of a buffer from the second frame start after the `CMDSETBUF` selecting it. A result
carries 30 bits, hence the two halves: `arg` 8 snapshots the upper half, which `arg` 9
returns, so that a frame start between them cannot tear the value, and
`hwdrvfbuf_framesum()` reads both, which another thread must not interleave. A wrong
colour bit is invisible on a monitor; the frame sum, which `apps/fbuftest` checks, is not.

**Reading.** The device keeps up to 8 reads of the SDRAM in flight into a buffer of 2048
words, 3.2 lines of pixels, which it refills in bursts of 64 words, and a 16-word
`lib/fifo_fwft_async.sv` crosses the words into the pixel clock domain. An uncompressed
frame takes 18.43 M reads per second, 20.16 M during the visible lines: 37% of the 54 M
reads per second which the SDRAM takes back to back. Words that come too late leave the
rest of their frame black, which counts as an underrun (`CMDGETINFO` 7), and the next
frame starts clean. While the buffer holds fewer than 256 words, the device's
`urgent_o` holds the CPU's SDRAM requests off, until it holds 768 again. While it holds
at least 1024, the device stops requesting for as long as the CPU requests the SDRAM,
which its `yield_i` takes: the CPU then gets the SDRAM within a few cycles, rather than
after the 32 for which the arbiter lets the device keep it.

In the full-SoC simulation, `apps/fbuftest` looped on 64 KB `memset()` calls 14 times in
a period with its uncompressed buffer displayed, against 16 with its buffer of runs,
without an underrun, `urgent_o` never rising. With the SDRAM taking a read every other
clock cycle only, `urgent_o` kept those frames whole by halving the loops, to 7, and
without it most of them underran. The first of `memtest`'s two tests took 123.8 M clock
cycles with an uncompressed buffer displayed, against 113.1 M with video off, and
145.4 M were the device not yielding.

**Other timings.** `dev/fbuf/fbuf.sv` also has the timings below, which this board does
not build. Their shares are of the SDRAM's reads during the visible lines, at one read
per clock cycle (back to back) and at one every other, for 54 MHz:

| Mode | Pixel clock | Serial clock (`IDIV_SEL`, `FBDIV_SEL`, `ODIV_SEL`) | Reads, visible lines | Back to back | Every other | Two buffers |
| :--- | :--- | :--- | ---: | ---: | ---: | ---: |
| 640x480@60 | 25.2 MHz | 126 MHz (2, 13, 8) | 20.16 M/s | 37% | 75% | 2.34 MiB |
| 800x600@72 | 49.95 MHz | 249.75 MHz (3, 36, 4) | 38.42 M/s | 71% | 142% | 3.66 MiB |
| 1280x720@60 | 74.25 MHz | 371.25 MHz (3, 54, 2) | 57.60 M/s | 107% | 213% | 7.03 MiB |
| 1920x1080@60 | 148.5 MHz | 742.5 MHz | 129.60 M/s | 240% | 480% | 15.82 MiB |

800x600@72 would leave the CPU 29% of the SDRAM's reads during the visible lines.
1280x720@60 needs more reads than the SDRAM takes, and its two buffers would leave less
than 1 MiB of the 8 MB. 1920x1080@60 needs a serial clock above the 625 MHz that an `rPLL`
generates, and buffers larger than the SDRAM.

### Sound — `0x00000D08`

`dev/fbuf/fbuf_hdmi.sv` also plays **stereo LPCM, 16 bits per channel**, at 32000, 44100
or 48000 samples per second, from a buffer of 1024 samples, `dev/fbuf/fbuf_snd.sv`, which
its transmitter sends within HDMI. Its two 32-bit words are laid out as the UART's:

| Offset | Address | Register | Description |
| :-: | :--- | :--- | :--- |
| `+0x0` | `0x00000D08` | Data | Write queues one sample; read returns 0 |
| `+0x4` | `0x00000D0C` | Command | Write submits a command, read retrieves the result |

| Bits of a sample | Field |
| :--- | :--- |
| `[31:16]` | the right channel, two's complement |
| `[15:0]` | the left channel, two's complement |

| `cmd` | Name | Purpose |
| :-: | :--- | :--- |
| `0b00` | `CMDDEVRDY` | Make the device accept a new command; clears `resp` |
| `0b01` | `CMDGETBUFFERUSAGE` | `arg = 1` → the bytes buffered, 4 per sample, at most 4096; `arg = 2` → the samples sent since the last video reset; `arg = 3` → those of them sent silent, the buffer being empty; any other → 0 |
| `0b10` | `CMDSETINTERRUPT` | `arg = 0` disables; non-zero enables and sets the threshold of bytes free. Returns the buffer size, 4096 |
| `0b11` | `CMDSETSPEED` | `arg = 25200000 / rate` selects a rate, below; any other value turns sound off. Returns 25200000 |

| Rate | `arg` | Buffer | N | CTS |
| :--- | :-: | :-: | :-: | :-: |
| 48000 | 525 | 21.3 ms | 6144 | 25200 |
| 44100 | 571 | 23.2 ms | 6272 | 28000 |
| 32000 | 787 | 32.0 ms | 4096 | 25200 |

The commands are the UART's, hence `hwdrvchar.h` (in `ftsoc/sw`) drives the device as it
is, `HWDRVCHAR_DATATYPE` being `uint32_t`: `hwdrvchar_init()` waits for the buffer to
empty, turns sound off, then on at the rate given, and reads the size of the buffer;
`hwdrvchar_writable()` returns the bytes free, which `hwdrvchar_write()` writes a sample
a word; `hwdrvchar_interrupt()` sets the threshold. Given the rate 1, `hwdrvchar_init()`
turns sound off, since no rate's `arg` is 25200000.

**The stream.** While sound is on, the device takes a sample from the buffer at every
period of the rate, or a silent one, null, when the buffer is empty, which
`CMDGETBUFFERUSAGE` 3 counts: K samples, N / 128 (48, 49 or 32), every CTS cycles of the
pixel clock, which is exactly the rate that the display regenerates from the N and CTS
that the device sends it, and the nominal one, 25.2 MHz being a multiple of 9000.
A `CMDSETSPEED` empties the buffer, discarding the samples it holds, and restarts the
stream within about 2 µs, during which the buffer reports itself full; the PLL of the
pixel clock losing its lock empties it likewise, the counts of samples restarting from
0, the buffer reporting itself empty until the lock comes back.

**Writes.** A sample written while sound is off, or while the last command is not
`CMDDEVRDY`, is dropped, as is one written during the 2 µs above; a sample written to a
full buffer is held until a line of the frame takes samples from it, less than 63.5 µs,
two lines. A writer that keeps within the bytes free which `hwdrvchar_writable()`
returns, as `hwdrvchar_write()` does, is never held. A write costs the walk to entry 4 of
the interconnect (see [How the decode works](#how-the-decode-works)): 5 stalled cycles
after an access to the SDRAM, 0.44% of the cycles at 48000 samples per second.

**Interrupt.** Source 4 is raised while the bytes free in the buffer reach the
threshold, once `CMDSETINTERRUPT` enabled it, only while the last command is
`CMDDEVRDY`, and is disabled again when acknowledged: a thread refilling the buffer from
it enables it before each wait, from the thread, the handler only waking the thread, as
`apps/sndtest` does it.

**HDMI.** At reset the transmitter sends DVI, as without sound. From the first line
which sees sound on, it sends HDMI: in the horizontal blanking of every line, after a
control period of 12 characters, whose last 8 are its preamble, a data island of two
packets of 32 characters between two guard bands of 2, which ends 80 characters into the
160 of the blanking; the 10 characters before the visible pixels are the preamble and the
guard band of the video. The first packet carries the samples due, 1 or 2, a line taking
31.7 µs; the second an Audio Clock Regeneration packet, every millisecond, an AVI and an
Audio InfoFrame, from each frame start, or nothing. The AVI InfoFrame declares RGB of
full range, 4:3, and the VIC of 640x480, 1. Two consecutive lines which see sound off
bring DVI back, hence a rate change through `hwdrvchar_init()` keeps HDMI. A display can
blank for a moment as the transmitter switches between DVI and HDMI.

### GPIOs — `0x00000D80`, `0x00000D90`

Two instances of `dev/gpio.sv`, two 32-bit words each: `gpio_leds` at `0xD80`, whose
outputs 0 to 5 drive the six LEDs, and `gpio_btns` at `0xD90`, whose inputs 0 and 1
read the buttons S1 and S2, on pins 88 and 87.

| Offset | `gpio_leds` | `gpio_btns` | Register | Description |
| :-: | :--- | :--- | :--- | :--- |
| `+0x0` | `0x00000D80` | `0x00000D90` | Data | Bit *n* is IO *n*: a write sets the outputs, a read returns the inputs |
| `+0x4` | `0x00000D84` | `0x00000D94` | Command | Write submits a command, read retrieves the result |

| Word | Layout |
| :--- | :--- |
| command write | `arg[31:1]` · `cmd[0]` |
| command read | `resp[31:1]` · `cmd[0]` |

| `cmd` | Name | Purpose |
| :-: | :--- | :--- |
| `0b0` | `CMDCONFIGUREIO` | `arg` is a bitmap whose bit *n* makes IO *n* an output when 1, an input when 0. Returns `IOCOUNT` |
| `0b1` | `CMDSETDEBOUNCE` | `arg` is the clock-cycle count for which a debounced input must hold still. Returns `CLKFREQ` |

The result read back carries the `cmd` of the command it answers, which is what
`hwdrvgpio.h` waits for. `CMDCONFIGUREIO` returns 6 at `0xD84` and 2 at `0xD94`, and
`CMDSETDEBOUNCE` returns 54000000 at either.

| IO | `gpio_leds` | `gpio_btns` |
| :-: | :--- | :--- |
| 0 | LED 0, pin 15 | S1, the button on pin 88, `rst_i`, through `lib/rstctrl.sv` |
| 1 | LED 1, pin 16 | S2, the button on pin 87, `btn1` |
| 2 … 5 | LEDs 2 to 5, pins 17 to 20 | — |

The pins keep their direction whatever `CMDCONFIGUREIO` sets: `tangnano20k.sv` wires
the outputs of `gpio_leds` to the LEDs and the buttons to the inputs of
`gpio_btns`, and leaves the direction outputs of both unconnected. No input is
debounced (`DBNCR_EN` is 0), so `CMDSETDEBOUNCE` changes nothing but its result. The
inputs of `gpio_leds` are tied to 0, so its data register reads 0; a button reads 1
while pressed. The devices ignore the byte-enable lanes: a store of any width sets
every output, from the word the core puts on the bus, whose untouched lanes it
zero-fills. They never stall the bus.

The board lights an LED by driving its pin low, which `tangnano20k.sv` does by
inverting the outputs of `gpio_leds`. The outputs are **reset**, so the LEDs are dark
from configuration, which holds the SoC in reset, and again after every reset.

`gpio_btns` raises interrupt source 2 whenever one of its inputs changes, and holds
it until `irqctrl` acknowledges it (`CMDACKIRQ`); a change landing in the very cycle
of the acknowledgement is lost. The request is not reset, so the press that releases
the SoC from reset leaves it raised: a program that enables source 2 takes an interrupt
at once. `gpio_leds` has no interrupt line.

### SD card (SPI mode) — `0x00000E00`

`dev/spi.sv`, instance `sdspi`, is a SPI master in mode 0 (`CPOL = 0`, `CPHA = 0`) on
the microSD slot of the board, which it drives in SPI mode: `sclk` on the CLK of the
card, `mosi` on its CMD, `miso` on its DAT0 and `cs` on its DAT3. It transfers a 32-bit
word at a time, most significant bit of least significant byte first: a buffer in memory
goes out, and comes in, in address order. Its registers and commands are those of the
UART console, so the character-device driver `hwdrvchar.h` drives it, every count in
bytes, with `HWDRVCHAR_DATATYPE` defined to `uintptr_t` before including it, so that
`hwdrvchar_read()` and `hwdrvchar_write()` access the data register a word at a time:

| Offset | Address | Register | Description |
| :-: | :--- | :--- | :--- |
| `+0x0` | `0x00000E00` | Data | Write transmits one word, byte 0 first; read receives one, the first byte received in byte 0. `wb_sel_i` is ignored: a byte or halfword access still moves a whole word |
| `+0x4` | `0x00000E04` | Command | Write submits a command, read retrieves the result |

| `cmd` | Name | Purpose |
| :-: | :--- | :--- |
| `0b00` | `CMDDEVRDY` | Make the device accept a new command |
| `0b01` | `CMDGETBUFFERUSAGE` | `arg = 0` → RX bytes used, `arg = 1` → TX bytes not yet transmitted, counting a paused transmission and a pending close, capped to the buffer size, `0` only when no transmission is in progress; both are multiples of 4 |
| `0b10` | `CMDSETINTERRUPT` | `arg = 0` disables, and **closes** the transmission in progress; non-zero enables and sets the RX-usage threshold in bytes, a threshold between two multiples of 4 being reached at the greater one. Returns the buffer size in bytes |
| `0b11` | `CMDSETSPEED` | `arg = PHYCLKFREQ / bitrate`; sets the highest bitrate `54 MHz / 2n` not above `54 MHz / arg`, from 27 Mbps down to about 100 kbps, `arg = 0` selecting the lowest. Returns `PHYCLKFREQ` |

Reset defaults: **397 kbps**, the highest `54 MHz / 2n` not above 400 kbps, the highest
bitrate at which an SD card may be initialized; 2048-byte (512-word) RX and TX buffers
(`BUFSZ = 512`); **interrupt disabled**. At 54 MHz, `CMDSETSPEED` for 13.5 Mbps takes
`54000000 / 13500000 = 4` and returns 54000000, and `CMDSETINTERRUPT` returns 2048.

Transfers are full duplex: while a word written is transmitted on `mosi`, a word is
received from `miso` into the RX buffer. The word written while the TX usage is `0`
begins a **transmission**, which lasts, `cs` low, until it is **closed** with
`CMDSETINTERRUPT` and a null `arg`: it then ends once every word written before that
command has been transmitted. When the TX buffer runs empty before, the transmission
**pauses** — `sclk` idle, `cs` kept, nothing clocked — until the next word written
resumes it, so the words can be written at any pace, preemption included. A close
while no transmission is in progress does nothing, hence the `CMDSETINTERRUPT` which
ends `hwdrvchar_init()` is harmless. The first word of a transmission is a **control
word**: 32 ones are transmitted in its place, the word received meanwhile is kept as
any other, and bits 0 – 3, the low half of its first byte in transmission order,
configure the transmission:

| Bit | When `0` |
| :-: | :--- |
| 0 | Before counting the bits transmitted, wait for a `0` bit on `miso`, `sclk` toggling meanwhile with `mosi` high — ie: the start bit of an SD card's response or data token |
| 1 | Discard that `0` bit, so that the word received in place of the control word is the 32 bits after it, otherwise that `0` bit is its bit 7; ignored unless bit 0 is `0` |
| 2 | Keep `cs` **high** for the whole transmission — ie: `0xFFFFFFFB` followed by two `0xFFFFFFFF`, then the close, sends 96 clock cycles with `cs` and `mosi` high, covering the 74 at least which an SD card needs before its first command |
| 3 | **Receive flow control**: while the RX buffer holds 2044 bytes (511 words) or more, pause instead of taking the next word, so that nothing received is dropped; the control word itself waits for room. The RX usage then stops at 2044, or at 2048 when the next word was already waiting, so use an interrupt threshold of at most 2044 |
| 4 – 31 | Reserved; write `1` |

Hence `0xFFFFFFFF` begins a plain transmission, `0xFFFFFFF7` one with flow control,
and `0xFFFFFFFB` one with `cs` high; a byte store to `0x00000E00` which begins a
transmission makes a control word whose byte 0 is that byte. A transaction goes as
follows:

```c
#define HWDRVCHAR_DATATYPE uintptr_t           // a word per access of the data register
#include "hwdrvchar.h"
uintptr_t junk[16], c;
// Prologue: end whatever is left open, drop stale responses, wait until idle.
hwdrvchar_interrupt(dev, 0);
do hwdrvchar_read(dev, junk, sizeof(junk)); while (hwdrvchar_writable(dev) != dev->bufsz);
while (hwdrvchar_read(dev, junk, sizeof(junk)));
c = 0xffffffff;                                // plain; 0xfffffff7 = receive flow control, 0xfffffffb = cs high
hwdrvchar_write(dev, &c, sizeof(c));
/* hwdrvchar_write()/hwdrvchar_read() at any pace, preemptible; read every expected response,
   e.g. SD: command, poll R1 with 0xff, poll the data token, read the block and its CRC */
hwdrvchar_interrupt(dev, 0);                   // close (re-arm the interrupt afterwards if used)
while (hwdrvchar_writable(dev) != dev->bufsz); // ended
```

Waiting for the `0` bit is given up after **100 ms**, and so is a pause, whether it
waits for a word to be written or for room in the RX buffer, as is a control word
waiting for room: the transmission is aborted with `cs` high, and no interrupt is
raised. The words still buffered, and every word written afterwards, are then
**discarded until the close**, so that a writer resuming after the abort never has a
data word taken for a control word; the words received before remain. Software sees
the TX usage return to `0` before its close, which never happens while a
transmission is in progress. A transmission left open thus ends by itself:
`hwdrvchar_init()` alone returns the device to idle, its final command ending the
discard.

> [!IMPORTANT]
> Close every transaction, and begin it with the prologue above: a transaction begun
> within 100 ms of another left open goes out as that one's data, control word
> included. The next transaction cannot be queued behind a close: wait for the TX
> usage to reach `0`. Without flow control, every word written yields a word received
> and the RX buffer drops what arrives while it is full, so keep the bytes written
> less the bytes read within 2048. `CMDSETINTERRUPT 0` within a transaction ends it;
> to silence the interrupt without closing, set a threshold of 2049, never reached.
> Under flow control, write no more than `hwdrvchar_writable()` allows, as
> `hwdrvchar_write()` does: a write stalled on a full TX buffer while the transmission
> waits for the reader holds the bus until the 100 ms timeout. Reads and writes of the
> data register block as the UART console's do. With a `HWDRVCHAR_DATATYPE` of a byte,
> each access would move a whole word, and the reads beyond the words received would
> wait for a word which, once nothing written remains to be received, never comes.

**Interrupt.** Source 5 is raised while the RX usage reaches the threshold, once
`CMDSETINTERRUPT` enabled it, only while the last command is `CMDDEVRDY`, and is
disabled again when acknowledged, as by a close: a thread waiting for the card enables
it before each wait, from the thread, the handler only waking the thread, as
`apps/sdcardtest` does it.

An access to the data register costs the walk to entry 5 of the interconnect (see
[How the decode works](#how-the-decode-works)) when it follows an access to another
device, ie: the memory a transfer reads its words from or stores them to: 6 stalled
cycles. The driver `hwdrvsdspi.h` (in `ftsoc/sw`) drives an SD card through the device,
a transaction per command; [the SD card test](#the-sd-card-test) uses it.

### Interrupt controller — `0x00000F00`

A single 32-bit register. A **write** submits a command, a subsequent **read**
retrieves its result; two memory operations are always needed.

| Word | Layout |
| :--- | :--- |
| write | `arg[31:2]` · `cmd[1:0]` |
| read | `resp[31:3]` · `rsvd[2]` · `cmd[1:0]` |

| `cmd` | Name | Purpose |
| :-: | :--- | :--- |
| `0b00` | `CMDDEVRDY` | Ready the controller for a new command; clears `resp` |
| `0b01` | `CMDACKIRQ` | Acknowledge an IRQ for destination `arg[31:3]`; `arg[2]` enables/disables further delivery. Returns `-1` if raised by `CMDINTDST` (served first), otherwise the source index, or `-2` if none pending |
| `0b10` | `CMDINTDST` | Raise an interrupt at destination `arg[31:3]` (used for IPIs), held pending for it until it acknowledges it; one raised while one is already pending merges with it, hence the command is never refused. The destination `-1` (all ones) requests a system reset instead |
| `0b11` | `CMDENAIRQ` | Enable (`arg[2] = 1`) or disable a given interrupt source `arg[31:3]` |

The controller has accepted a command only when the `cmd` field read back is
`CMDDEVRDY`; otherwise resend `CMDDEVRDY`. Any non-`CMDDEVRDY` command written while
a transaction is in flight is silently dropped, so use an atomic read-modify-write
to stay thread-safe.

Every source and every destination is **disabled at reset**; no source interrupt is
delivered until software enables the source with `CMDENAIRQ` and the destination with
`CMDACKIRQ` (`arg[2] = 1`). An interrupt raised with `CMDINTDST` bypasses both enables.

A `CMDINTDST` targeting the destination `-1` (`arg[31:3]` all ones) is a **system
reset request**: the controller pulses its `rst_rqst_o` output to the reset
controller, which restarts its reset pulse, so every CPU, device and cache resets
and the SoC boots again from `0x1000` with its memory contents intact (see
[Reset behaviour](#reset-behaviour)). The request is honored even while another
transaction is open: the command is then dropped and leaves the result as it was;
otherwise its result is `-1`, as for any invalid destination. underLineOS exposes it
as `_sysreset()`.

### UART console — `0x00000F80`

| Offset | Address | Register | Description |
| :-: | :--- | :--- | :--- |
| `+0x0` | `0x00000F80` | Data | Read receives one byte, write transmits one byte |
| `+0x4` | `0x00000F84` | Command | Write submits a command, read retrieves the result |

| `cmd` | Name | Purpose |
| :-: | :--- | :--- |
| `0b00` | `CMDDEVRDY` | Make the device accept a new command |
| `0b01` | `CMDGETBUFFERUSAGE` | `arg = 0` → RX bytes used, `arg = 1` → TX bytes used |
| `0b10` | `CMDSETINTERRUPT` | `arg = 0` disables; non-zero enables and sets the RX-usage threshold. Returns the buffer size |
| `0b11` | `CMDSETSPEED` | `arg = PHYCLKFREQ / bitrate`. Returns `PHYCLKFREQ` |

Reset defaults: **115200 baud**, 256-byte RX and TX buffers (`BUFSZ = 256`),
**interrupt disabled**. At 54 MHz, `CMDSETSPEED` for 115200 baud takes
`54000000 / 115200 = 468`, and `CMDSETINTERRUPT` returns 256.

The data register is live only while the device reads back `CMDDEVRDY`: a data write
issued while a command result is still waiting to be read is dropped, and a data read
returns that result instead of a byte.

> [!IMPORTANT]
> Reading the data register while the receive buffer is empty holds `wb_bsy_o` — the
> read **blocks** until a byte arrives — and so does writing it while the transmit
> buffer is nearly full (255 of its 256 bytes queued), until a byte has gone out. That
> is intentional (it makes `getchar()` work and never loses output), but on a
> multi-hart build a blocked access holds the bus grant, which is why
> `lib/wb_arbiter.sv` bounds grant duration with `GRANTHELDLIMIT` — moot here, where
> the single master needs no arbiter on the bus, the only one, in front of the SDRAM,
> not reaching the UART.

### SDRAM — `0x00009000`

`dev/sdram_sdr.sv` drives the 2M × 32 SDR SDRAM inside the GW2AR-18 package — 11 row,
8 column and 2 bank address bits over a 32-bit data bus, 8 MB in all — as plain memory
with no software-visible register. Each 32-bit Wishbone word is one column: word
address bits `[7:0]` select the column, `[9:8]` the bank and `[20:10]` the row, so 256
consecutive words (1 KB) fill a row in one bank. Byte enables drive the chip's data
masks, so byte and half-word stores work.

Timing at 54 MHz, as the controller's state machine runs it:

| Access | Cost |
| :--- | :--- |
| read, row already open | 6 cycles from strobe to acknowledgement |
| write, row already open | 3 cycles |
| a different row open in the bank | + 6 cycles (precharge, activate) |
| no row open in the bank | + 3 cycles (activate) |
| back-to-back reads of an open row | one every cycle (216 MB/s) |
| back-to-back writes of an open row | one every 2 cycles (108 MB/s) |
| turnaround read → write / write → read | 5 / 3 cycles |

Rows are left open until an auto refresh closes them all, every 843 cycles (15.6 µs —
the 4096 refreshes in 64 ms which this chip requires for its 2048 rows, hence
`SDRAM_REFRESH_CNT`); a refresh costs about 8 cycles and delays an access that
collides with it by 8 to 11 cycles.

After a reset the controller runs the chip's initialisation sequence for about 105 µs
(5660 cycles) and holds `wb_bsy_o` for the whole of it, so the first access to the
SDRAM — with the shipped program, `crt0`'s copy of `.data` to the stack — simply waits.
The chip's clock is the SoC clock forwarded 180° out of phase through an `ODDR`
register in the I/O logic; the data pads are the tristates the tools infer. The read
data is sampled on the falling edge of the SoC clock, by flops in the fabric. They
cannot sit in the I/O logic: the `gowin_pack` of oss-cad-suite 20261124 leaves
unconfigured the input registers which nextpnr's `--vopt ioreg_in_iob` packs there,
and every read returned 0. From the fabric, the data of the farthest pads arrives
too late at 54 MHz for the rising edge, half a period after the chip's clock edge;
the falling edge, half a period later, still catches it, at no cost in latency.
Sharing the FPGA's package, the chip takes no pin constraint: the tools connect to
it the top-level ports named `O_sdram_*` and `IO_sdram_dq`, by those names.

Nothing initialises the SDRAM: `$readmemh` fills only the on-chip RAM, so **a program
baked in has to fit in the 32 KB**, a larger one being loaded by the bootloader (see
[The bootloader](#the-bootloader)). Its `.bss` may spill into the SDRAM,
since `crt0` zeroes it at start-up; the stack lives there by construction (`spval_i`),
and the heap, which runs from the image's end up to the stack, always reaches into it.
The stack starts below the two buffers of the framebuffer, at `0x5B1000`, which leaves
the program 5.66 MB of the SDRAM; nothing but the framebuffer's buffers lies above.

The SDRAM has two masters: the CPU, through the peripheral interconnect, and the
framebuffer, which reads its frames from it. A `lib/wb_arbiter.sv` in front of
`dev/sdram_sdr.sv` shares it between them: the grant rotates whenever its holder stops
requesting, or after 32 cycles while the other one waits. While at least half of its
buffer is full, the framebuffer stops requesting when the CPU requests, so that the
grant rotates to the CPU within a few cycles rather than after those 32. The bus lock
that the CPU's atomics carry is not passed on: the framebuffer only reads, hence cannot
break their atomicity, while a lock held would stop the rotation, starving the
framebuffer. While the framebuffer runs low on pixel data, its `urgent_o` hides the
CPU's requests from the arbiter and holds the CPU busy, until the framebuffer's buffer
has refilled (see [Framebuffer](#framebuffer--0x00000d00)).
The initialisation sequence only loads the mode register, precharges and refreshes the
array, so SDRAM contents ordinarily survive a reset by the button — which the warm-boot
restore of `.data` in `crt0` counts on, and the bootloader, which starts the program it
loaded by a system reset, the array going without a refresh for little more than the
105 µs of the sequence.

### Default device — every unmapped address

`dev/dfltdev.sv` owns every address the table does not claim. It has one register,
the **fault address register**, read from the last word of the address space:

| Address | Access | Behaviour |
| :--- | :-: | :--- |
| `0xFFFFFFFC` | read | Returns the address of the **first** fault since the register was last read. Not a fault. |
| any other unmapped address | read | Returns `0x00000013` (`nop`); **fault** |
| any unmapped address, `0xFFFFFFFC` included | write | Dropped; **fault** |

A fault raises interrupt source 0 and, if no earlier fault is still waiting to be
read, latches its address. The request is held until it is acknowledged through
`irqctrl` (`CMDACKIRQ`); faults meanwhile keep it raised but are not reported
separately, save one landing in the very cycle of the acknowledgement, which raises
a fresh request. The register can also simply be polled — the address is latched
whether or not source 0 is enabled — although there is no status bit, so only a
change of value is detectable that way.

The value read is the address **as seen on the bus**, sign-extended: bits `[23:2]`
are exact, bit `24` is the OR of bits `[31:24]` of the faulting address and is
replicated into bits `[31:25]`, and bits `[1:0]` always read zero (the bus carries
word addresses, so the byte offset of the access is lost). Hence:

| Faulting address | Reads back as |
| :--- | :--- |
| below `0x01000000` (fits the address bus) | exactly |
| `0xFF000000` – `0xFFFFFFFF` (a small negative pointer) | exactly |
| anything else | a negative value whose bits `[23:2]` are the faulting address's — the exact address is not recoverable |

Two details worth knowing:

- The register is **not cleared** by the read: it keeps the last latched address
  (`0` after reset) until the next fault overwrites it.
- Because only bits `[23:2]` and the OR bit travel on the bus, `0xFFFFFFFC` is the
  canonical address of the register but not the only one that reaches it: any
  address whose bits `[23:2]` are all ones and whose bits `[31:24]` are not all zero
  does — 255 addresses in all. Use `(uintptr_t)-4`.

---

## Interrupts

The SoC instantiates `IRQSRCCOUNT = 6` sources and `IRQDSTCOUNT = CPU_COUNT = 1`
destination.

### Sources

| Index | Source | Constant | Raised when |
| :-: | :--- | :--- | :--- |
| 0 | `dfltdev` | `IRQ_DFLTDEV` | Any access to an unmapped address, other than a read of the fault address register |
| 1 | `serial_uart` | `IRQ_SERIAL` | RX buffer usage reaches the threshold set by `CMDSETINTERRUPT` |
| 2 | `gpio_btns` | `IRQ_GP1IO` | A change of either button, S1 or S2 |
| 3 | `fbuf` | `IRQ_FBUF` | A frame start, once enabled by `CMDSETINTERRUPT` |
| 4 | `fbuf`, its sound | `IRQ_SND` | The bytes free in the sound buffer reach the threshold set by `CMDSETINTERRUPT` |
| 5 | `sdspi` | `IRQ_SDSPI` | RX buffer usage reaches the threshold set by `CMDSETINTERRUPT` |

Source 0 is reserved for the default device by convention on every top in the
repository, including `rv32-sim/` where it never fires. Neither the LEDs' GPIO nor the
SDRAM controller has an interrupt line. The shipped program polls S1, the button on pin
88, and leaves source 2 disabled; one that enables it takes an interrupt at once, the
press that released the SoC from reset having left it raised (see
[GPIOs](#gpios--0x00000d80-0x00000d90)).

### Destinations

| Index | Destination |
| :-: | :--- |
| 0 | hart 0 |

### Delivery

`irqctrl` dispatches to destinations round-robin, preferring any whose
`irq_dst_pri_i` is high (driven by each hart's `halted_o`, so halted harts are
favoured); the lowest index wins ties. At the core, a dispatched interrupt arrives
as a **machine external interrupt (MEI)**, or as **SEI** when the corresponding
`MIDELEG` bit is set.

| Mechanism | Where it lives |
| :--- | :--- |
| External interrupt (MEI / SEI) | `dev/irqctrl.sv`, memory-mapped at `0x00000F00` |
| Timer interrupt (MTI / STI) | CSRs `mtimecmp` `0x34D` and `mtimecmph` `0x35D` for MTI, or, while `MIDELEG` delegates the timer interrupt, `stimecmp` `0x14D` and `stimecmph` `0x15D` for STI — **not** memory-mapped |
| Software interrupt (MSIP / SSIP) | **not implemented**; use `CMDINTDST` for IPIs |

> [!NOTE]
> There is no CLINT and no PLIC. The timer compare registers are ordinary CSRs, and
> `time`/`cycle` are read from the same counter. Vectored interrupts are not
> supported. Simultaneous interrupts are taken in the order MEI, SEI, MTI, STI.

Three behaviours worth coding around:

- **Acknowledge promptly.** `irqctrl` dispatches source interrupts one at a time for
  all destinations; until the current one is acknowledged with `CMDACKIRQ` it cannot
  dispatch another. Interrupts raised with `CMDINTDST` are held per destination instead.
- **The UART, framebuffer, sound and SD card interrupts disarm themselves.** They are
  disabled at reset (so no spurious interrupt can fire immediately after release) and
  disabled again each time a raised interrupt is acknowledged, so they must be
  re-enabled: the UART's from its handler, the framebuffer's before each frame start to
  wait for, the sound's before each refill to wait for, the SD card's before each wait
  for the card. On the SD card, `CMDSETINTERRUPT 0` also closes the transmission in
  progress: disable its interrupt within a transaction with a threshold of 2049 instead.
- **The fault interrupt is imprecise.** It arrives as an ordinary external
  interrupt, several instructions after the access that caused it, and that access
  has already completed — a load has consumed the word `0x00000013`, a store has
  been dropped, a fetch has executed a `nop`. The core has no
  instruction-access-fault, so a *speculative* instruction fetch of an unmapped
  address — a wrong-path fetch launched before the redirect that cancels it — also
  reaches `dfltdev` and reports a fault that never happened architecturally. Read
  the fault address register in the handler to find out what was touched.

---

## CPU configuration

Selected in the header of `tangnano20k.sv`:

| Feature | Setting | Effect |
| :--- | :-: | :--- |
| `PURV32M` | on | `M` extension — `mul` / `div` / `rem` |
| `PUIMULDSP` | on | Multiplies with one inferred multiply, mapped onto the FPGA's embedded 18×18 multipliers, instead of iterative radix-4 shift-add |
| `PUIDIVDSP` | off | Divide uses the default radix-4 digit-recurrence, 16 steps per divide |
| `PUPREDICTJAL` | on | JAL prediction |
| `PUPREDICTBRANCH` | on | Branch prediction, BHT 4096 entries |
| `PUPREDICTRET` | on | Return prediction, RAS 8 entries |
| `PUEARLYREDIRECTFETCH` | off | Carried commented out — would fetch a mispredicted branch target one cycle earlier (one lost slot instead of two) |
| `PUICACHEFILLBYPASS` | off | Carried commented out — would hand the fetch stage the refilled word directly, one slot fewer of the four an I-cache miss costs here (see [Clocking](#clocking)) |
| `PUDCACHEREGRQST` | off | Carried commented out — would register the D-cache's request path, cutting the timing cone that ends at its block RAM enables, at the cost of one added cycle of request latency |
| `PUDCACHEREGRESP` | on | Registers the D-cache's response, so that its tag compare no longer reaches the consumers of a load combinationally, at the cost of one added cycle of response latency |
| `PUAMOREGWB` | off | Not carried — AMO write-back computed from the live memory response |
| `PURV32ZBA/ZBB/ZBC/ZBS` | off | Bit-manipulation extensions disabled |
| `PUCLMUL1` | on | Pre-selects the single-cycle EX-stage `clmul` over the 2-cycle unit for a Zbc build; inert while `PURV32ZBC` is off |
| `PURV32ZFINX` | off | No FPU — software floating point |
| `PUFDIVDSP2` / `PUFSQRTDSP2` | on | Pre-selects correctly-rounded DSP Newton-Raphson `fdiv` / `fsqrt` for a Zfinx build; inert while `PURV32ZFINX` is off |

Atomics (`lr` / `sc` / `amo*`) are always present, so the effective ISA string is
**RV32IMA**. The instruction cache is `ICACHESZ = 8` KB with `ICACHEWAYCNT = 1`
(direct-mapped, 2048 one-word lines), and the data cache is `DCACHESZ = 8` KB with
`DCACHEWAYCNT = 1` (direct-mapped, 2048 one-word lines, write-back, write-allocate, with a
valid bit per byte). `IMULCNT` is left at the `ccx` default of 1 — the pipelined multiplier
accepts a new multiply while results queue for write-back, so a second instance would
buy no cycles — and `IDIVCNT` at its default of 2. The clock frequency is readable by
software as `CLKFREQ = 54000000` in the non-standard CSR `0xCC0`, which the
underLineOS time macros use.

The core is reset with `rstaddr_i = rstaddr2_i = 0x1000` and `spval_i = 0x5B1000`, so
execution starts at the bottom of the on-chip RAM with the stack pointer right below
the framebuffer's buffers, at the end of the SDRAM.

---

## Clocking

`lib/gw2apll_27_to_27_54_108.sv` — a Gowin `rPLL` and a `CLKDIV` — turns the 27 MHz
board oscillator into 27, 54 and 108 MHz. The whole SoC — CPU, interconnect, UART
PHY, SD card SPI master, SDRAM controller, the framebuffer's commands and reading — runs
in the **54 MHz** domain, and the SDRAM chip receives that clock inverted through an
`ODDR` register in the I/O logic.

`lib/gw2apll_27_to_25_126.sv`, with the second of the two `rPLL`s that
nextpnr-himbaechel offers on this device, turns the same oscillator into the
framebuffer's serial clock, 126 MHz (27 / 3 × 14, the VCO at 1008 MHz), and its `CLKDIV`
into the pixel clock, a fifth of it, 25.2 MHz, which the `OSER10` serializers require to
derive from their serial clock. The framebuffer holds its pixel clock domain, its
reading of frames and its sound in reset until that `rPLL` locks; the pixel clock paces
the samples of the sound, as the display regenerates their clock from it. Every path
between the two domains crosses a synchronizer, `lib/fifo_fwft_async.sv` or, for the
samples, `lib/fifo_async.sv`; `tangnano20k.sdc` carries, commented out, a
`set_clock_groups` template declaring them asynchronous for Gowin EDA.

`USEMEMCLKDOM` evaluates to 0 here (it is `!DCACHESZ || CPU_COUNT > 1`, and there is a
D-cache and a single hart), so `cpu/ccx.sv` connects the core to the bus without
`lib/wb_cdc.sv`: an I-cache miss served by the on-chip RAM costs four lost fetch slots,
and a load returns two cycles after issue when it hits the D-cache, and five at best when
it misses it and the on-chip RAM serves it.

> [!NOTE]
> The 27 MHz and 108 MHz outputs and the `locked` signal of the first PLL are generated
> but not currently consumed. The `rPLL` multiplies the 27 MHz reference by 4 at a 27 MHz
> phase-detector frequency, its VCO running at 864 MHz, into the 108 MHz of its
> `CLKOUT`, which its `CLKOUTD` halves into the 54 MHz of the SoC; its only other
> divided output, `CLKOUTD3`, divides by 3, hence the `CLKDIV` quartering `CLKOUT`
> into 27 MHz. nextpnr takes the SoC clock frequency from `FREQ` in
> `yosys/makefile`, while Gowin EDA derives the clocks of the PLL outputs from the
> `create_clock` on `clk27mhz_i` in `tangnano20k.sdc`.

---

## Reset behaviour

`lib/rstctrl.sv` is instantiated with `RSTDURATION = 54` cycles (1 µs) and
`RSTTHRESH = 216000000` cycles (**4 s**) off `rst_i`, the button S1 on pin 88.
Its behaviour is deliberate and surprising the first time:

| Event | Result |
| :--- | :--- |
| Power-on / after configuration | SoC is **held in reset** — it does not start on its own |
| First press of the button | Releases reset after a 1 µs pulse; the SoC begins executing |
| Short press afterwards | **Ignored** by the reset logic (but seen by software, below) |
| Press held ≥ 4 s | Asserts a fresh 1 µs reset pulse |
| Software request (`_sysreset()`, ie: `CMDINTDST` with the destination `-1`) | Asserts a fresh 1 µs reset pulse at once, no button hold needed |

> [!TIP]
> If the board appears dead after programming, press S1 once — that is the intended
> way to start it. To reset a running system, hold S1 for four seconds, or have the
> program request it with `_sysreset()`.

S1 is also a user button. `rstctrl` passes the raw button level out on `pt_o`
(no debouncer is generated, `DBNCRTHRESH` being 0), and that is what input 0 of the GPIO
at `0xD90` reads as `1` while the button is held. A short press is therefore seen by
software but ignored by the reset logic; a press held for four seconds is seen by both
and restarts the SoC. The GPIO outputs are reset, so the LEDs go dark, and so is the
framebuffer, which turns video and sound off, while the SDRAM keeps its contents, the
framebuffer's buffers included, through the controller's re-initialisation, so the
program restarts with its initialised data restored, thanks to `crt0`'s warm-boot
handling. The cycle
counter is cleared by the reset too, so the shipped program's uptime clock restarts from
zero.

---

## Pin assignment

From `tangnano20k.cst`, which both flows read (the clock constraint is in
`tangnano20k.sdc` for Gowin EDA, and `FREQ` in `yosys/makefile` for nextpnr):

| Signal | Pin | Board net |
| :--- | :--- | :--- |
| `clk27mhz_i` | `4` | 27 MHz crystal oscillator |
| `rst_i` | `88` | user button S1, read high while pressed (pull-down enabled) |
| `btn1` | `87` | user button S2, read high while pressed (pull-down enabled) |
| `led_n[0]` … `led_n[5]` | `15` `16` `17` `18` `19` `20` | user LEDs, lit by driving the pin low |
| `ws2812` | `79` | WS2812 RGB LED, kept dark through its data input (also on header J5-14) |
| `uart_rx` | `70` | serial output of the BL616 USB bridge (pull-up enabled) |
| `uart_tx` | `69` | serial input of the BL616 USB bridge |
| `sdspi_sclk_o` | `83` | microSD slot, the CLK of the card |
| `sdspi_mosi_o` | `82` | microSD slot, the CMD of the card (pull-up enabled) |
| `sdspi_miso_i` | `84` | microSD slot, the DAT0 of the card (pull-up enabled) |
| `sdspi_cs_o` | `81` | microSD slot, the DAT3 of the card (pull-up enabled) |
| `hdmi_clk_p`, `hdmi_clk_n` | `33` `34` | HDMI connector, TMDS clock |
| `hdmi_d0_p`, `hdmi_d0_n` | `35` `36` | HDMI connector, TMDS data 0, blue and the syncs |
| `hdmi_d1_p`, `hdmi_d1_n` | `37` `38` | HDMI connector, TMDS data 1, green |
| `hdmi_d2_p`, `hdmi_d2_n` | `39` `40` | HDMI connector, TMDS data 2, red |
| `O_sdram_*`, `IO_sdram_dq` | — | the SDRAM inside the FPGA package, connected by port name |

Every pin is LVCMOS33 but the HDMI pairs, LVDS25 through `TLVDS_OBUF` buffers; the `.cst`
places each pair by its positive pin, `IO_LOC "hdmi_clk_p" 33,34;`, and the tools place
the negative one with it. nextpnr-himbaechel finds the negative pin by the name of the
positive one, its trailing `_p` replaced with `_n`, hence the scalar ports, where litex
names bus bits. The pairs share their pins with the RGB LCD connector. The microSD slot
is used in SPI mode, and its CMD, DAT0 and DAT3 are pulled up: the card drives DAT0
only while selected. The WS2812 RGB LED keeps the last colour it latched for as long as
it is powered, whichever bitstream sent it, so `tangnano20k.sv` keeps it dark: from the
configuration of the FPGA, regardless of the reset, it sends the LED's data input a
frame of 32 zero bits every 19.4 ms, holding it low in between, which darkens within
20 ms whatever colour an earlier bitstream left the LED with. The
`.cst` also lists, commented out, the pins of the board's other features — the HDMI
connector's CEC, hot-plug and DDC lines, the RGB LCD connector, the DAT1 and DAT2 of
the microSD slot, the SPI flash, the audio amplifier and the J5/J6 header pins — each
pin once, with the other functions sharing it named in its comment. On the board's
silkscreen, the button on pin 88 is S1 and the one on pin 87 is S2, which some of
Sipeed's own examples swap.

### Console

The board needs no USB-serial dongle: its BL616 microcontroller bridges `uart_tx` and
`uart_rx` to the USB-C connector, besides serving as the JTAG programmer, so a single
USB cable carries both the console and the bitstream.

---

## Building the bitstream

The design instantiates Gowin primitives — the `rPLL` and the `CLKDIV` of
`lib/gw2apll_27_to_27_54_108.sv` and of `lib/gw2apll_27_to_25_126.sv`, the `ODDR` that
forwards the SDRAM clock, and the `OSER10` serializers and `TLVDS_OBUF` buffers of the
framebuffer — so it builds for Gowin devices only, through either of two flows reading
the same sources and `tangnano20k.cst`.

**The open-source flow** requires yosys, nextpnr-himbaechel with the Gowin database
and gowin_pack — ie: from the OSS CAD Suite — Python 3, and openFPGALoader to program
the board:

```sh
cd rv32-tangnano20k/yosys
make            # yosys, nextpnr-himbaechel, gowinbram.py, gowin_pack: tangnano20k.fs
make prog       # openFPGALoader -b tangnano20k tangnano20k.fs -f
```

The makefile synthesizes `../tangnano20k.sv` with `synth_gowin -family gw2a`, the
repository root being its include directory; places and routes it with
`nextpnr-himbaechel` for the `GW2AR-LV18QN88C8/I7` against `../tangnano20k.cst`;
writes the program into its block RAM with `tools/gowinbram.py`; and packs it with
`gowin_pack`. `make prog` writes the bitstream to the flash, from which
the FPGA configures itself at power-up; `openFPGALoader -b tangnano20k tangnano20k.fs`
instead loads it until power-off.

Four things the makefile does beyond the defaults:

- **A latch fails the build.** Before `synth_gowin`,
  `select -assert-none t:$dlatch t:$dlatchsr t:$sr` stops the synthesis when `proc`
  inferred a latch.
- **The sources are read with `read_verilog -defer`**, which elaborates each module
  only with the parameters its instantiation gives: at its default `SDRAM_TARGET`,
  `dev/sdram_sdr.sv` instantiates Xilinx primitives, which the Gowin cells lack.
- **The Gowin cells are read first.** `synth_gowin` would otherwise read them after
  that elaboration, then elaborate again each module instantiating one, which fails for
  `dev/fbuf/fbuf_hdmi.sv`: a module with parameters, whose submodules the first
  elaboration consumed.
- **Placement is retried.** nextpnr-himbaechel places with a random seed (`-r`) and
  fails when the SoC clock misses `FREQ` (54 MHz); the makefile then runs it again, up
  to `RETRY_COUNT` (10) runs in all, and stops with no bitstream when every run fails:
  run `make` again. `tangnano20k.pnr.log` keeps the last run.

`make` leaves in `yosys/` the logs of synthesis and of placement
(`tangnano20k.synth.log`, `tangnano20k.pnr.log`), the placed and routed netlist with
the placeholder contents of the SRAM (`tangnano20k.bak.json`, `tangnano20k.sram.hex`),
and the bitstream, `tangnano20k.fs`, deleting the synthesized netlist as an
intermediate file. The logs, the netlist and its placeholder are committed, so that
`make updsram` works from a checkout (see [Loading a program](#loading-a-program)).

**Gowin EDA** opens `gowin/tangnano20k.gprj`, whose settings
(`gowin/impl/project_process_config.json`) select SystemVerilog 2017, the top module
`tangnano20k` and three include paths — `..`, `../..` and `../../cpu` — which resolve
the `` `include `` directives: `../..` reaches the shared `lib/`, `dev/` and `cpu/`,
`../../cpu` the core's own relative includes. *Run All* leaves the bitstream in
`gowin/impl/pnr/tangnano20k.fs`, which the Gowin programmer or openFPGALoader loads as
above. The project places and routes for timing (*Place Option* 2, *Route Option* 1),
promotes physical-constraint warnings to errors, and the multiply of `PUIMULDSP` maps
onto the FPGA's embedded multipliers there.

Open a console at **115200 8N1** on the serial port of the BL616:

```sh
picocom -q --imap lfcrlf -b 115200 /dev/ttyUSB1     # whatever node the BL616's serial port enumerates as
```

---

## Loading a program

The on-chip RAM's contents come from `$readmemh` at elaboration time. In the
open-source flow, synthesis reads a placeholder of random words,
`yosys/tangnano20k.sram.hex`, which [`tools/gowinbram.py`](../tools/gowinbram.py)
replaces with the words of `SRAM_INITFILE` in the placed and routed netlist, as
`ecpbram` does for an ECP5 design:
being random, the bits of its words over each range of addresses identify the column of
a block RAM holding them. Hence **changing the program takes neither synthesis nor
placement**: `make updsram` takes the committed netlist, `tangnano20k.bak.json`, and
its placeholder, swaps the program in and packs the bitstream again, in seconds:

```sh
cd rv32-tangnano20k/yosys
make updsram SRAM_INITFILE=../../rv32-sim/apps/memtest/memtest.32.hex
openFPGALoader -b tangnano20k tangnano20k.fs
```

In Gowin EDA, changing the program still means running the synthesis again.

The build knobs are `` `ifndef ``-guarded defaults at the top of `tangnano20k.sv`:

```systemverilog
`ifndef CPU_COUNT
`define CPU_COUNT 1
`endif
`ifndef XWORDBITSZ
`define XWORDBITSZ 32
`endif
`ifndef SRAM_KBSIZE
`define SRAM_KBSIZE 32
`endif
`ifndef SRAM_INITFILE
`define SRAM_INITFILE "apps/ledbtn/ledbtn.32.hex"
`endif
```

`yosys/makefile` passes them as variables of its own, with the same defaults but for
`SRAM_INITFILE`, which it gives relative to `yosys/`, where it runs:

```make
CPU_COUNT ?= 1
XWORDBITSZ ?= 32
SRAM_KBSIZE ?= 32
SRAM_INITFILE ?= ../apps/ledbtn/ledbtn.${XWORDBITSZ}.hex
```

`SRAM_INITFILE` goes to `gowinbram.py`, yosys reading the placeholder instead, and a
file that it cannot read, or that holds more words than the SRAM, fails the build. The
other knobs change the netlist, and the build depends only on `../tangnano20k.sv` and
the `.cst`, hence one given on the command line calls for `make -B`, as does an edit to
a file the top includes. In Gowin EDA, the default `SRAM_INITFILE` is relative to
`rv32-tangnano20k/`, which the project's `..` include path designates, and a RAM left
zeroed by an initialisation file the tool did not find makes a board that does nothing
after a build that succeeded, so look at the synthesis messages first.

The default image is the LED/button demo in `apps/ledbtn/` (see
[The shipped program](#the-shipped-program)). Of the applications under
[`rv32-sim/apps/`](../rv32-sim/apps) only `helloworld` and `memtest` fit: with 32 KB of
on-chip RAM, **32 KB is the ceiling for a program image baked in**, and `coremark`,
`donut`, `tinyraytracer` and `isatests` are all larger; a larger program is loaded from
the microSD card by the bootloader (see [The bootloader](#the-bootloader)). `memtest` tests
the unused heap, up to just below the stack, which starts below the framebuffer's
buffers: here that is the 5.66 MB of the SDRAM below them.

To build your own, run `make` in `apps/ledbtn/` (or copy its makefile next to your
source and set `APPNAME`): it compiles with `-O3 -specs=nano.specs` and
`-Wl,-z,max-page-size=4` against the toolchain, whose linker places `.text` at `0x1000`
by default, and produces the `.elf`, the `.bin` and the whitespace-separated list of
32-bit words that `$readmemh` reads:

```sh
riscv32-unknown-elf-gcc -O3 -specs=nano.specs -Wl,-z,max-page-size=4 -o app.elf app.c
riscv32-unknown-elf-objcopy -O binary app.elf app.bin
truncate --size=%4 app.bin
hexdump -v -e '/4 "%08x "' app.bin > app.32.hex
```

`-specs=nano.specs` selects newlib-nano; linked against the full newlib, the same
source comes out much closer to the 32 KB ceiling.

The `.32.hex` suffix matters: the makefiles under [`rv32-sim/apps/`](../rv32-sim/apps)
also emit 64/128/256-bit variants for wider `XWORDBITSZ` builds (the lines are there
but commented out in `apps/ledbtn/makefile`), and this target uses a 32-bit bus.

> [!IMPORTANT]
> `make clean` in `apps/ledbtn/` deletes `ledbtn.32.hex` along with the other build
> products. They are committed on purpose — the design synthesises without a RISC-V
> toolchain installed — so restore them from git, or rebuild them, before building the
> bitstream again.

> [!NOTE]
> `SRAM_KBSIZE` must stay a power of two. Changing it moves the end of the on-chip RAM,
> and with it the SDRAM base, `WBPI_ADDRLIMIT`, the framebuffer's buffers, the initial
> stack pointer and the cacheable window — all of which are derived from it
> automatically. Widening `WBPI_ADDRLIMIT` also widens the address bus, and with it the
> window of addresses the fault address register reports exactly.

### The bootloader

`apps/bootldr/bootldr.c` is the bootloader of the repository's other tops, set for this
board. Baked into the on-chip RAM in place of the shipped program, it reads from the
microSD card a program linked at `0x1000`, as data which
[`tools/mkBootldrDat.py`](../tools/mkBootldrDat.py) formats — a signature, the count of
words, the words and their CRC32 — copies the program to `0x1000`, through the on-chip
RAM into the SDRAM, then starts it by a system reset. The header of `bootldr.c`
describes it and its `BOOTLDR_*` options; here it polls the card through the driver
`hwdrvsdspi.h` at `0xE00`, of which `apps/bootldr/` keeps a copy with `hwdrvchar.h` and
`hwdrvirqctrl.h`, and takes the data from the sector 1, in the gap which a DOS partition
table leaves before the first partition. Built at `-Os`, at which it fits the 32 KB, it
is written into the bitstream as `apps/fbuftest` is:

```sh
cd rv32-tangnano20k/yosys
make updsram SRAM_INITFILE=../apps/bootldr/bootldr.32.hex
```

The program, the `.bin` of an app built as `apps/ledbtn` is, goes on the card, here
`/dev/sdX`, whose `fdisk -l` must show `Disklabel type: dos` and a first partition
starting past the data, typically at the sector 2048:

```sh
tools/mkBootldrDat.py -o app.bldr.bin app.bin
sudo fdisk -l /dev/sdX
sudo dd if=app.bldr.bin of=/dev/sdX bs=512 seek=1 conv=fsync
```

The data must end before the first partition, which the bootloader does not check: up to
a partition at the sector 2048, the program gets 1048052 B at most. On a GPT card the
sector 1 holds the GPT header, and on a card formatted without a partition table, the
start of its filesystem: the write would destroy either. Built with
`CFLAGS="-DBOOTLDR_FIRSTU32=-1" make -B`, or `-2`, `-3`, the bootloader takes the data
from the start of the partition 2, 3 or 4 instead (the entry 1, 2 or 3 of the partition
table, which it indexes from 0), written with `dd of=/dev/sdX2`: the program then gets
the memory below the framebuffer's buffers less the bootloader's own, 5.6 MiB at most.

The bootloader prints a line for the card, one for where the data is, one for the
program loaded, its size, the time taken and its CRC32, then one as it resets into it, as
here loading `apps/fstest` from a card of 15 GB:

```text
🚀 Starting bootloader ...
💾 SD card in SPI mode at 0xe00 | 📦 31211520 blocks (14.9GB) | ⚡ 27000000 bps
📍 word 128 (512B)
📥 Loaded: 173028 B (169.0KB) | ⏱️ 0.058716 s | 📊 2.8MB/s | 🔢 CRC32 0x5eb4d1c7 ✅
🔄 Resetting into the payload at 0x1000 | 📎 a1 null
```

A failure prints a line beginning with `❌ ERROR:` instead and stops: a reset runs the
bootloader again. Once the program has started, the bootloader is gone from the memory:
a reset, by S1 held for four seconds or by `_sysreset()`, runs the program again, and
loading the bitstream again restores the bootloader.

---

## The shipped program

`apps/ledbtn/ledbtn.c` is a small underLineOS program: `main()` turns the six LEDs off,
starts a 1 ms software-PWM timer that drives them, creates a `blink()` thread and then
polls S1, the button on pin 88, every millisecond, both GPIOs through the driver
`hwdrvgpio.h` (in `ftsoc/sw`), of which `apps/ledbtn/` keeps a copy; S2, on pin 87, goes
unused. Each press toggles the sweep: `blink()` ramps one LED's duty cycle up in 20 %
steps and down in 10 % steps, one step every 1/16 s (about a second per LED), walking
from LED 0 up to LED 5 and back down again. It prints `🚀 main() thread started`,
`⏰ pwm() timer started` and `🚀 blink() thread started` as it comes up, then
`💡 blinking ...` or `❌ stopping ...` at each press. Once a second it also redraws an
uptime line, `⌚ 0d 0h 0m 12s` — days, hours, minutes and seconds since the SoC came out
of reset — in place, with a carriage return and an ANSI erase-in-line; a press message
clears that line first, and the clock resumes below it. The clock is compiled in by the
`SHOW_CLOCK` define at the top of the file; remove the define to drop it (it is tested
with `#ifdef`, so defining it as 0 does not). The output is UTF-8 and needs a terminal
that honours the erase-in-line sequence; the `picocom` line above passes both through
untouched.

Seen from the board, after programming:

1. Press S1, the button on pin 88, once — the SoC starts and the LEDs stay dark; the
   console shows the three start-up lines and the clock starts counting, the only sign
   of life. The program deliberately ignores that press (its button state starts out as
   "pressed"), so it never begins blinking on its own.
2. Press S1 again — the sweep starts. Press once more to stop it; the LED in
   progress finishes its fade first.
3. Hold S1 for four seconds — the SoC restarts and the clock starts over from
   zero.

The program is the OrangeCrab `btnled_peripheral` example re-targeted from three RGB
channels to six discrete LEDs on a GPIO. It uses the threads, software timers and time
macros of the underLineOS runtime built into the toolchain's libc (`<_os.h>`, documented
at <https://fontamsoc.github.io/underLineOS.docs/>), whose `_MSECS()` / `_SECS()` read
the SoC clock frequency from CSR `0xCC0` and whose `_clkcycles()` reads the 64-bit
`cycle` counter behind the uptime line. The runtime also enables interrupt source 0 at
start-up, so an access to an unmapped address prints an `OOPS` line naming the fault
address on the console and halts the hart, and it checks at boot that the memory reaches
past the image's end (`OOPS1` / `OOPS2`) before touching it.

The image sits at the bottom of the on-chip RAM with `.bss` right after it; the heap
begins where `.bss` ends and runs up to the stack, which starts below the framebuffer's
buffers, so the heap always reaches into the SDRAM — and so would the tail of `.bss`,
should the image ever outgrow the on-chip RAM, since `crt0` zeroes it wherever it lies.
The committed `ledbtn.elf.objdump` and `ledbtn.elf.readelf` show the exact layout.

### The framebuffer test

`apps/fbuftest/fbuftest.c` exercises the framebuffer on an HDMI display, through the
driver `hwdrvfbuf.h` (in `ftsoc/sw`), of which `apps/fbuftest/` keeps a copy, with
`hwdrvirqctrl.h`. It draws in buffer 0 eight uncompressed color bars within a 1-pixel
gray border, and in buffer 1 a checkerboard of 8 × 8 squares encoded as runs, computes
their frame sums, then alternates them every 2 s: each switch is waited for through the
framebuffer's interrupt, source 3, and checked by the frame sum, which must be the one
computed. Every fourth pair of periods, the CPU meanwhile keeps writing 256 KB of the
SDRAM with `memset()`, which the reading of frames competes with. A line per period
reports the frames, the interrupts and the underruns counted, and whether the frame sum
matched:

```text
fbuftest: buffer 0: 120 frames in 2000 ms, 2 interrupts for 2 waits, 0 underruns, frame sum ok 0x04600a5e
```

It is built as `apps/ledbtn` is, and written into the bitstream in its place:

```sh
cd rv32-tangnano20k/yosys
make updsram SRAM_INITFILE=../apps/fbuftest/fbuftest.32.hex
```

`FBUFTEST_PERIOD_MS`, `FBUFTEST_STRESS`, `FBUFTEST_STRESSSZ` and `FBUFTEST_ITERATIONS`
(null: forever) are `#ifndef` options, given as `CFLAGS="-DFBUFTEST_PERIOD_MS=100" make`
in `apps/fbuftest/`.

### The sound test

`apps/sndtest/sndtest.c` exercises the sound on an HDMI display, through the driver
`hwdrvchar.h` (in `ftsoc/sw`), with `hwdrvirqctrl.h` and `hwdrvfbuf.h`, of which
`apps/sndtest/` keeps copies, the framebuffer showing eight uncompressed color bars. At
each of the rates 48000, 44100 and 32000, it plays a tone of 440 Hz on the left channel
for 2 s, the buffer refilled from its interrupt, source 4, at half of it free, then a
tone of 660 Hz on the right channel for 2 s, the buffer refilled polling its usage while
the CPU keeps writing 256 KB of the SDRAM with `memset()`, 16 KB at a time. A line per
tone reports the samples sent, which must be those which the rate gives within 16, the
samples sent silent, which must be none, and the underruns of the framebuffer; the sound
is then turned off, the samples written getting dropped, and holding S1 for four
seconds, which resets the SoC, plays the test again:

```text
sndtest: 48000 left 440Hz: 96258 samples in 2005 ms, 96258 expected, 0 silent, ok, 188 interrupts for 188 waits, 0 underruns
```

It is written into the bitstream as `apps/fbuftest` is:

```sh
cd rv32-tangnano20k/yosys
make updsram SRAM_INITFILE=../apps/sndtest/sndtest.32.hex
```

`SNDTEST_PERIOD_MS`, `SNDTEST_TOLERANCE`, `SNDTEST_STRESSSZ` and `SNDTEST_STRESSCHUNK`
are `#ifndef` options, given as `CFLAGS="-DSNDTEST_PERIOD_MS=100" make` in
`apps/sndtest/`.

### The SD card test

`apps/sdcardtest/sdcardtest.c` benchmarks a microSD card through the driver
`hwdrvsdspi.h` (in `ftsoc/sw`), with `hwdrvchar.h` and `hwdrvirqctrl.h`, of which
`apps/sdcardtest/` keeps copies: it is the
[`sdcardtest`](../rv32-nexysa7100/apps/sdcardtest) of the Nexys A7-100T in SPI mode
only. It reads the 32 MiB which follow the first 32 MiB of the card, 128 blocks per call
of the driver, then reads each chunk again and writes it back with its own content,
timing the reads, then the writes only, so that the card is left as it was, barring a
power loss, or the card's removal, during the writes; untimed passes before and after
compare the CRC32 of the blocks. It sleeps on the interrupt of the SD card, source 5,
while it waits for the card. The driver switches a card which supports it to its high
speed mode, then sets the highest `54 MHz / 2n` within the `TRAN_SPEED` of the card:
13.5 Mbps at the default speed, 27 Mbps at high speed. The test prints the card found,
its `TRAN_SPEED` and the bitrate set, a line per timed pass, the outcome of the
comparison, and `----` once done, as here with a card which supports high speed:

```text
🚀 Starting SD-card test ...
💾 SDHC/SDXC card | 🔌 SPI mode | 📦 31211520 blocks (14.9GB)
⚡ TRAN_SPEED 0x5a @ 27000000 bps | 🛡️ CRC on | 🧹 pre-erase off
📥 Read:  33554432 B (32.0MB) copied | ⏱️ 13.517020 s | 📊 2.4MB/s
📤 Write: 33554432 B (32.0MB) copied | ⏱️ 18.333982 s | 📊 1.7MB/s
🔍 Verify: 33554432 B (32.0MB) read back | 🔢 CRC32 0x59450445 | ✅ unchanged
----
```

It is written into the bitstream as `apps/fbuftest` is, and takes about a minute and a half:

```sh
cd rv32-tangnano20k/yosys
make updsram SRAM_INITFILE=../apps/sdcardtest/sdcardtest.32.hex
```

Its `SDCARDTEST_*` defines, described in the header of `sdcardtest.c`, are `#ifndef`
options which set the region, the chunk size, the bitrate, polling, the CRC checks, the
pre-erase of the writes and the comparison, given as
`CFLAGS="-DSDCARDTEST_NBLK=1" make -B` in `apps/sdcardtest/`. It is built at `-Os`, as
the bootloader is, where the other programs use `-O3`, at which it would not fit the
32 KB of the on-chip RAM.

### The file-system test

`apps/fstest/fstest.c` tests the file functions of the C library on the FAT volume of a
microSD card, through `apps/fstest/fatfs/`: FatFs R0.16 of ChaN
(<https://elm-chan.org/fsw/ff/>), with his patches 1 and 2, unchanged but for its
configuration, `ffconf.h`, and `fatfs.c`, which mounts the volume from a constructor,
before `main()` runs, and defines the functions of underLineOS's libgloss, which are
weak — `_open()`, `_lseek()`, `_close()`, `_fstat()`, `_stat()`, `_unlink()` and the
like — and those which newlib lacks, such as `mkdir()`, `opendir()`, `ftruncate()`,
`fsync()`, `getcwd()` and `statvfs()`; the headers of `fatfs/sys/`, found first through
`-I ./fatfs`, give `<dirent.h>`, `<sys/statvfs.h>` and the `utime()` of `<utime.h>`. The
descriptors 0 to 2 remain the console's, as libgloss has them; the constructor adds
those of the files after them to the tables of libgloss through which `_read()` and
`_write()` call a function per descriptor. Linked into another app as the makefile of
`apps/fstest/` links it, `fatfs/` gives that app the files of the card through
`fopen()`, `open()` and the rest.

The test works in `/fstest.tmp`, which it creates, removing first the leftovers of an
aborted run, and removes once done; it reads nothing else but the root. Its groups of
checks cover `open()` and its flags, positions, holes and unaligned transfers,
`ftruncate()` and `truncate()`, `stat()`, `access()`, `chmod()` and `utime()`, `fsync()`,
directories, `readdir()`, `rename()`, `unlink()` and the sharing rules of FatFs, long
UTF-8 names, the streams of `<stdio.h>`, `statvfs()`, two threads at once, and the
throughput of `write()`, `read()` and `fwrite()`, the volume having as many free
clusters at the end as at the beginning. After the lines of `fatfs.c` describing the card
and the volume, each group prints a line counting its checks, as a failing check prints
its own, and the test ends with a line counting them all, then `----`, as here on the
same card, whose first partition holds a FAT32 volume of 1 GiB:

```text
💾 fatfs: SDHC/SDXC card at 0xe00 | 📦 31211520 blocks (14.9GB) | ⚡ 27000000 bps
📂 fatfs: FAT32 volume at block 2048 | 🧱 261627 clusters of 4096 B (1022.0MB)
🚀 Starting file-system test ...
📁 /fstest.tmp/run | 🧱 4096 B clusters | 🆓 255511 of 261627 free (998.1MB)
✅ open: 38 checks passed
✅ read/write/lseek: 32 checks passed
✅ truncate: 15 checks passed
✅ stat: 28 checks passed
✅ sync: 5 checks passed
✅ directories: 26 checks passed
✅ readdir: 11 checks passed
✅ rename: 26 checks passed
✅ unlink: 24 checks passed
✅ names: 11 checks passed
✅ stdio: 48 checks passed
✅ statvfs: 9 checks passed
✅ threads: 5 checks passed
📤 write(): 1048576 B (1.0MB) | ⏱️ 1.361888 s | 📊 751.9KB/s
📥 read():  1048576 B (1.0MB) | ⏱️ 0.725856 s | 📊 1.4MB/s
🔢 CRC32 0x435492bb ✅
📤 fwrite(100 B), 1 KiB buffer:  1048576 B (1.0MB) | ⏱️ 3.274581 s | 📊 312.7KB/s
📤 fwrite(100 B), 32 KiB buffer: 1048576 B (1.0MB) | ⏱️ 1.859570 s | 📊 550.7KB/s
✅ throughput: 7 checks passed
🆓 255511 of 261627 clusters free, as before ✅
✅ cleanup: 4 checks passed
✅ fstest: 289 checks passed
----
```

A stream writing 100 bytes at a time is there 76 % faster with a buffer of 32 KiB, which
`setvbuf()` gives it, than with its default of 1 KiB.

Its image, about 170 KB at `-O3`, is larger than the on-chip RAM: the bootloader loads
it from the card (see [The bootloader](#the-bootloader)), from the gap before the first
partition, whose volume the test then uses:

```sh
cd rv32-tangnano20k/apps/fstest
make
sudo dd if=fstest.bldr.bin of=/dev/sdX bs=512 seek=1 conv=fsync
```

Instead, [`tools/mkMbrImg.sh`](../tools/mkMbrImg.sh), which needs `genimage` and
`mkdosfs`, can make the image of the whole card: the test in the gap, given by `-g`, and
in the first partition an empty FAT32 volume of 33 MiB, all that the test needs; writing
the image replaces the partition table of the card and its volumes:

```sh
cd rv32-tangnano20k/apps/fstest
make
../../../tools/mkMbrImg.sh -g fstest.bldr.bin sdcard.img
sudo dd if=sdcard.img of=/dev/sdX bs=1M conv=fsync
```

As FatFs transfers at most a cluster at once, it transfers a block at a time on that
volume, whose clusters are of 512 B; from 261 MiB, given as `-s ,261`, the clusters are
of 4 KiB.

The volume is the first FAT12, FAT16 or FAT32 volume found, from the sector 0 of a card
without a partition table, else in the partitions of its MBR: a card partitioned with
GPT does not mount, nor an exFAT volume, as SDXC cards come, which `mkfs.fat -F 32`
reformats. The `FATFS_*` defines, described in the header of `fatfs/fatfs.c`, set the
device, its interrupt or polling, the partition, from 1 to 4 as fdisk numbers them, the
CRC checks, the bitrate, the counts of files and directories open at once and the lines
of the mount; the `FSTEST_*` defines, in the header of `fstest.c`, the directory, the
sizes and keeping the files; both are given as `CFLAGS="-DFATFS_PARTITION=2" make -B` in
`apps/fstest/`. As FatFs has it, a file open for writing can be neither opened again,
unlinked nor renamed (`EBUSY`), `open()` of a directory fails, `rename()` over an existing
file removes it first, and permissions are a read-only attribute; the header of
`fatfs.c` lists these deviations from POSIX.

### The music player

`apps/mplayer/mplayer.c` plays the music files of a folder of the microSD card through
the sound of the HDMI output, while the display shows their spectrum. FFmpeg 9.1 decodes
them — WAV (signed PCM of 16, 24 or 32 bits), FLAC and MP3 — on underLineOS, reading the
files through `open()`, `read()` and `lseek()` of the C library, as `apps/fstest` has
them, from `apps/mplayer/fatfs/`, a copy of `apps/fstest/fatfs/`. The tracks are the
files of the folder `MPLAYER_DIR`, `/` by default, whose extension one of FFmpeg's
demuxers claims (`.wav`, `.flac`, `.mp3`), but those whose name starts with `.`, such as
the `._*` files which macOS leaves on FAT volumes; they play in the order of `strcmp()`,
the first following the last. A track plays at its own rate, which must be one of those
of the sound, 32000, 44100 or 48000 samples per second; a mono track plays on both
channels, a track of more channels plays its first two, and samples of more than 16 bits
are rounded to 16.

The buttons:

- S1, on pin 88, pauses and resumes; held for four seconds, it resets the SoC, which
  starts the player again (see [The bootloader](#the-bootloader)); the press which
  started the SoC is ignored, as in `apps/ledbtn`;
- S2, on pin 87, released within 600 ms, plays the next track; held, it selects the
  previous track at 600 ms, then again every 600 ms as long as it stays held, the
  display showing each track selected, which plays from its start once S2 is released.

The display shows one of two views, chosen when building, both of 640 × 480:

- Rack, the default: the title, artist and album of the track, its number, its codec,
  rate and bits per sample, or bitrate; the spectrum in 28 bars of a third of an octave,
  from 31.5 Hz to 16 kHz, each of 20 segments of 3 dB, with their peaks held; the levels
  of the left and right channels, the progress, the elapsed and total times, and whether
  it plays;
- Waterfall: the same information, the spectrum in 62 bands from 31.6 Hz to 15.7 kHz, as
  bars and as a spectrogram of the last 67 frames, the newest on top, in 10 colors of
  6 dB each, and the levels of the channels over 60 dB.

The spectrum is computed `MPLAYER_FPS` times a second, from the 1024 samples which
played last, by a fixed-point FFT. The display's frames are encoded as runs of pixels
(see [Framebuffer](#framebuffer--0x00000d00)): the layout of a track is drawn and
encoded once, then each frame only rewrites the colors of its bars, segments and cells,
and the few pixels of the times, in place, in frames of about 27000 words for Rack and
42000 for Waterfall instead of 307200. Drawing and encoding a layout takes about a
quarter of a second of the CPU, which the decoding comes before while its samples run
short: the display shows a new track less than a second after its sound starts, and a
few seconds after for MP3.

At start-up, the player prints a line, then the count of tracks found; for each track a
line as it starts, with its number, its file name, its codec and rate, then once it is
decoded a line with the samples which the sound played silent meanwhile, its buffer
having run empty, but while paused: none when the decoding keeps up. A file which fails,
or whose rate the sound lacks, gets a line beginning with `❌ ERROR:` and is skipped.
Without a card, without the folder or without tracks in it, the display and the UART say
so, and S2 looks again. Here is the start of its output on the card of 15 GB of the
file-system test, whose FAT32 volume holds a FLAC track and an MP3 track, the bootloader
having loaded the image in under a third of a second:

```text
💾 fatfs: SDHC/SDXC card at 0xe00 | 📦 31211520 blocks (14.9GB) | ⚡ 27000000 bps
📂 fatfs: FAT32 volume at block 2048 | 🧱 261627 clusters of 4096 B (1022.0MB)
🎵 Starting mplayer ...
📂 2 tracks in /
▶️ 1/2 04 - First and Last.flac | FLAC 44100 Hz
⏹️ 0 silent samples
```

The FLAC track played without a sample silent.

Decoding a second of sound at 44.1 kHz takes about 26 M of the 54 M cycles which the CPU
runs in a second for FLAC, and about 6 M for WAV; MP3, at 320 kbps, takes about 61 M, so
that an MP3 track plays with gaps, the sound's buffer running empty while the decoding
catches up. `flacdsp.c` is FFmpeg's `libavcodec/flacdsp.c`, modified so that FLAC's
predictor keeps its coefficients and its window of samples in registers, which takes a
fifth off the cycles of FLAC's decoding; the makefile builds it instead of FFmpeg's.

The image, about 850 KB at `-O3`, fits the 1048052 B which the bootloader loads from the
gap before a first partition at the sector 2048 (see [The bootloader](#the-bootloader)),
the makefile warning when it exceeds them; the partition holds the volume, FAT32, FAT16
or FAT12, found as `apps/fstest` finds it, and the music:

```sh
cd rv32-tangnano20k/apps/mplayer
make
sudo dd if=mplayer.bldr.bin of=/dev/sdX bs=512 seek=1 conv=fsync
```

Instead, [`tools/mkMbrImg.sh`](../tools/mkMbrImg.sh), which needs `genimage` and
`mkdosfs`, can make the image of the whole card: the player in the gap, given by `-g`,
and in the first partition an empty FAT32 volume, here of 1 GiB, into which mtools copies
the music; writing the image replaces the partition table of the card and its volumes:

```sh
cd rv32-tangnano20k/apps/mplayer
make
../../../tools/mkMbrImg.sh -g mplayer.bldr.bin -s ,1024 sdcard.img
mcopy -i sdcard.img@@1M music/* ::/
sudo dd if=sdcard.img of=/dev/sdX bs=1M conv=fsync
```

The script refuses a player too large for the gap, and the clusters of the volume are of
4 KiB: at its default size of 33 MiB, they are of 512 B, and FatFs reads a block at a
time (see [The file-system test](#the-file-system-test)).

Its options are `#ifndef` defines of `mplayer.c`, `view/view.h`, `snd.h` and
`spectrum.h`, described there:

| Define | Default | Description |
| :--- | :--- | :--- |
| `MPLAYER_VIEW` | `MPLAYER_VIEW_RACK` | The view, `MPLAYER_VIEW_RACK` or `MPLAYER_VIEW_WATERFALL` |
| `MPLAYER_DIR` | `"/"` | The folder of the tracks; the trailing `/` is optional |
| `MPLAYER_MP3` | `1` | Null: MP3 is left out, the image losing about 80 KB of code and 220 KB of data |
| `MPLAYER_FPS` | `15` | Frames a second, a divisor of 60 |
| `MPLAYER_HOLDMS` | `600` | The hold of S2 which selects the previous track, and its repeat, in ms |
| `MPLAYER_RINGSZ` | `65536` | The samples buffered between the decoding and the sound, a power of 2 |

They are given as `make clean && CFLAGS='-DMPLAYER_DIR=\"/music/\"' make` in
`apps/mplayer/`, as are the `FATFS_*` defines of `fatfs/fatfs.c`; `make clean` is needed
since the makefile does not rebuild when only the defines change.

`apps/mplayer/ffmpeg/` holds the files of the release of FFmpeg 9.1 which the build
compiles or includes, unchanged, with its license; `ffmpeg-gen/` the files which
FFmpeg's `configure` generated for that build, and `ffmpeg.mk`, the sources and the
flags which the makefile takes. `mkffmpeg.sh` makes both again from the release's
tarball, ie: `./mkffmpeg.sh ffmpeg-9.1.tar.xz`, then `make clean && make`, as a change
of the codecs in its `--enable-*` options requires. The fonts of the views, Chakra Petch
for Rack and IBM Plex Sans and Mono for Waterfall, are in `view/fonts/`, from which
`make fonts` writes the glyph tables `view/font_*.c` again, by `view/mkfont.py`.

The title, artist and album show in the Latin script: their glyph tables cover U+0020 to
U+007E, U+00A0 to U+017F, and the quotes, dashes and ellipsis of punctuation; another
character shows as `?`, and a title too long for its place ends in `…`. As `fatfs.c` has
it, an offset in a file is at most 2 GiB less a byte, and a volume formatted exFAT, as
SDXC cards come, does not mount.

---

## Files

| Path | Description |
| :--- | :--- |
| `tangnano20k.sv` | SoC top level: build-time defaults, PLLs, reset, core complex, interconnect, peripherals, the SDRAM's arbiter |
| `tangnano20k.cst` | Every pin of the board (the unused ones commented out), I/O standards and pulls; read by both flows |
| `tangnano20k.sdc` | Clock constraint for Gowin EDA (`create_clock` on the 27 MHz input), and a `set_clock_groups` template, commented out |
| `yosys/makefile` | The open-source flow: yosys, nextpnr-himbaechel, gowinbram.py, gowin_pack, openFPGALoader |
| `yosys/tangnano20k.bak.json` | The committed placed and routed netlist, with the placeholder contents of the SRAM, which `make updsram` reuses |
| `yosys/tangnano20k.sram.hex` | That placeholder |
| `yosys/tangnano20k.synth.log`, `yosys/tangnano20k.pnr.log` | The logs of the committed build |
| `gowin/tangnano20k.gprj` | Gowin EDA project: device and source files |
| `gowin/impl/project_process_config.json` | Gowin EDA settings: top module, language, include paths, pin and bitstream options |
| `apps/ledbtn/` | The shipped program: source, a copy of the driver `hwdrvgpio.h`, makefile and committed build products, `ledbtn.32.hex` included |
| `apps/fbuftest/` | The framebuffer test: source, copies of the drivers `hwdrvfbuf.h` and `hwdrvirqctrl.h`, makefile and committed build products |
| `apps/sndtest/` | The sound test: source, copies of the drivers `hwdrvchar.h`, `hwdrvirqctrl.h` and `hwdrvfbuf.h`, makefile and committed build products |
| `apps/sdcardtest/` | The SD card test: source, copies of the drivers `hwdrvsdspi.h`, `hwdrvchar.h` and `hwdrvirqctrl.h`, makefile and committed build products |
| `apps/bootldr/` | The bootloader: source, copies of the drivers `hwdrvsdspi.h`, `hwdrvchar.h` and `hwdrvirqctrl.h`, makefile and committed build products, `bootldr.32.hex` included |
| `apps/fstest/` | The file-system test: source, makefile and committed build products, `fstest.bldr.bin` included; `fatfs/`: FatFs R0.16 with ChaN's patches 1 and 2, its configuration `ffconf.h`, `fatfs.c`, the headers of `sys/` and copies of the drivers `hwdrvsdspi.h`, `hwdrvchar.h` and `hwdrvirqctrl.h` |
| `apps/mplayer/` | The music player: sources, copies of the drivers `hwdrvfbuf.h`, `hwdrvchar.h`, `hwdrvirqctrl.h` and `hwdrvgpio.h`, makefile and committed build products, `mplayer.bldr.bin` included; `fatfs/`: a copy of `apps/fstest/fatfs/`; `ffmpeg/` and `ffmpeg-gen/`: the files of FFmpeg 9.1 which the build uses and those which its `configure` generated, which `mkffmpeg.sh` makes again; `view/`: the views, their fonts in `fonts/` and the glyph tables which `mkfont.py` makes from them |
| `.README.md/block_diagram.svg` | The block diagram above |

Shared sources come from the repository root: [`cpu/`](../cpu) (core complex),
[`dev/`](../dev) (Wishbone peripherals — the GPIO, the framebuffer, the SPI master, the
default device and the SDRAM controller included; `dev/sdram_sdr.sv` is a port of
ultra-embedded's SDRAM controller and is licensed GPL-2.0-or-later, and the `dvi_*`
files of `dev/fbuf/` are parts of ultra-embedded's DVI transmitter and Mike Field's
TMDS encoder, both MIT-licensed) and
[`lib/`](../lib) (PLLs, reset, FIFOs, interconnect, arbiter, the SPI master's shift
logic). The open-source flow also
runs [`tools/gowinbram.py`](../tools/gowinbram.py), which writes a program into the
block RAM of the placed and routed netlist, in place of the placeholder that synthesis
reads. FatFs, in `apps/fstest/fatfs/` and its copy `apps/mplayer/fatfs/`, is under
ChaN's license, a 1-clause BSD one (`fatfs/LICENSE.txt`). FFmpeg, in
`apps/mplayer/ffmpeg/` and `ffmpeg-gen/`, and `apps/mplayer/flacdsp.c`, modified from
one of its files, are under the LGPL 2.1 or later (`ffmpeg/COPYING.LGPLv2.1`); the fonts
of `apps/mplayer/view/fonts/`, Chakra Petch and IBM Plex, and the glyph tables
`view/font_*.c` made from them, under the SIL Open Font License 1.1 (`OFL.txt` and
`LICENSE.txt` beside them), IBM reserving the name "Plex".

---

## Notes and gotchas

- **Press S1 once after programming, and once more to see the LEDs.**
  The SoC is held in reset until the first press, and the shipped program starts its
  sweep on the next one; nothing lights up before that, so a freshly configured board
  looks dead — though with a console attached it shows the start-up lines and a ticking
  clock from the first press on.
- **The reset button, S1, is a user button too.** Short presses reach software through
  input 0 of the GPIO at `0xD90`; only a press held for four seconds resets the SoC.
- **The SDRAM's port names are fixed.** The tools connect the in-package SDRAM to the
  top-level ports named `O_sdram_*` and `IO_sdram_dq` only, hence these names in
  `tangnano20k.sv`, against the repository's `_o` convention.
- **Unmapped accesses are reported, not trapped.** `dfltdev` acknowledges them: a
  read returns `nop`, a write vanishes, interrupt source 0 is raised and the
  address is latched at `0xFFFFFFFC`. Programs built against the underLineOS runtime
  have source 0 enabled and halt with an `OOPS` line; a program that never enables it
  runs on past a wild pointer — poll the fault address register if in doubt. The
  lowest mapped device sits at `0xD00` precisely so that a null-pointer access is
  reported rather than decoded.
- **The fault interrupt is imprecise**, and a speculative instruction fetch can
  raise it without any instruction at that address ever executing (see
  [Interrupts](#delivery)).
- **The D-cache is write-back.** A store in the cacheable window `[0x1000, 0x5B1000)`
  reaches memory only once its entry is replaced, or an atomic access to its word comes,
  and the D-cache cannot be flushed as a whole: what a device reads from the SDRAM itself
  must lie outside the window, as the framebuffer's buffers do. Outside the window, and on
  a miss, every access is a bus transaction, and switching between devices re-walks the
  10-entry address table — 1 cycle to reach the on-chip RAM and 2 the SDRAM, which the
  table lists first for that reason, but up to 9 for a device register.
- **The video takes over a third of the SDRAM.** An uncompressed frame reads 37% of the
  SDRAM's reads during the visible lines, which the CPU's accesses to the SDRAM wait
  for, a few cycles each while the framebuffer yields to them, at least half of its
  buffer being full; while the framebuffer runs low, `urgent_o` holds them off
  altogether. A frame of runs reads far less: compressed buffers cost the CPU less.
- **Video is off at reset**, and a `CMDSETBUF` takes effect at the next frame start:
  the buffer it selects is displayed from that frame start on, and the one displayed
  before is free once it has gone by, which the framebuffer's interrupt tells.
- **Sound switches the output to HDMI**, and turning it off switches it back to DVI,
  two lines later: a display can blank for a moment at either switch, but not at a
  change of rate, which `hwdrvchar_init()` makes without going through DVI.
- **Instruction fetches are cached from anywhere**, device registers and unmapped
  space included, and only `fence.i` invalidates the I-cache — issue one after writing
  code. It walks all 2048 lines, about 38 µs at 54 MHz. It writes nothing of the D-cache
  back, and the I-cache refills from memory: write code with atomic accesses, which go
  straight to memory, as the bootloader does.
- **An `amo*` stalls the memory pipeline** until its read has returned. An atomic
  access resolves in memory, the D-cache first writing back the bytes of its word which it
  holds dirty, and allocates nothing in the D-cache; with a single hart, the
  cache-coherency caveats of the multi-hart tops do not apply here.
- **Do not build the toolchain with `-msave-restore`.** The millicode it calls enters
  through a `JALR` writing `x5` and returns through a `JALR` reading `x5`; the return
  address stack only recognises `x1`, so neither is predicted.
- **Set `mtvec` before anything can trap.** It resets to `0`, and a trap taken
  while the trap vector is still null halts the hart indefinitely — the board
  simply looks dead. A halted hart wakes only on an enabled, pending interrupt. The
  underLineOS `crt0` does this before anything else.
- **Build applications for `rv32ima_zicsr_zifencei`**, the default of the toolchain: the
  core does not trap every encoding of an extension it leaves out — ie: `clmul` without
  Zbc executes as a shift — so an image built for one, like `isatests` (Zba, Zbb, Zbc,
  Zbs), `clmultest` and `clmulbench` (Zbc), or `fpusmoke` and `fputests` (Zfinx), does not
  run correctly here.
- **Accesses to the UART data register block**: a read until a byte is available,
  a write until there is room in the 256-byte transmit buffer.
- **So do accesses to the SD card's data register**, a read until a word is received, a
  write until there is room in the transmit buffer, and its transactions must be closed:
  one begun within 100 ms of another left open goes out as that one's data (see
  [SD card](#sd-card-spi-mode--0x00000e00)).
- **The makefiles' recipes run in bash**: both set `SHELL := /bin/bash`, which
  `yosys/makefile` needs for `&>`, `((…))` and `[[ … ]]`, whatever `/bin/sh` is.
- The interconnect's own Wishbone arbiter is not instantiated here — with a single
  master (`WBPI_MDEVCOUNT = 1`) it is optimised away; the one in front of the SDRAM
  serves the CPU and the framebuffer. The bus downsizers named by `WBPI_DNSIZR` are
  likewise inactive, since `XWORDBITSZ == WORDBITSZ == 32`.
- The Verilator model in [`rv32-sim/`](../rv32-sim) cannot run this program: it has
  no GPIOs, no framebuffer, no SDRAM and no default device, so the write that clears
  the six LEDs at the top of `main()` reaches a default slave that never acknowledges
  and ends the simulation with a default-slave trap. It remains the fast way to iterate
  on code that touches only the UART and the on-chip RAM — bearing in mind that it traps
  on an unmapped access where this SoC reports one.
- **`make clean` deletes the committed program image** (see
  [Loading a program](#loading-a-program)).
- **`make updsram` reuses the netlist and placeholder in `yosys/`**, the committed ones
  until a `make` replaces them, and it rebuilds nothing: after a change to the sources
  or to a knob other than `SRAM_INITFILE`, run `make -B` first.
- **`make clean` in `yosys/` deletes the committed build** — `tangnano20k.bak.json` and
  `tangnano20k.sram.hex`, which `make updsram` needs, and the logs — along with the
  rest: restore them with git, or rebuild them with `make`.

---

<div align="center">
<sub>

SPDX-License-Identifier: **GPL-2.0-only** · © William Fonkou Tambe

</sub>
</div>
