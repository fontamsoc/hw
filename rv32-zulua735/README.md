<div align="center">

# RV32 SoC — Zulu A7

**A single-core RISC-V system-on-chip built around the FonTamPU (`ftpu`) core complex,
targeting the Zulu A7.**

![Board](https://img.shields.io/badge/board-Zulu%20A7-8A2BE2)
![FPGA](https://img.shields.io/badge/FPGA-xc7a35tcpg236--2-blue)
![ISA](https://img.shields.io/badge/ISA-RV32IMA-orange)
![Clock](https://img.shields.io/badge/f__core-96%20MHz-brightgreen)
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
- [Files](#files)
- [Notes and gotchas](#notes-and-gotchas)

---

## Overview

`zulua735.sv` is the top level of a compact RV32 SoC for the
[Zulu A7](https://github.com/tambechristian/Zulu_A7): one `ftpu` hart with private
instruction and data caches, a Wishbone peripheral interconnect, an interrupt
controller, a UART console, a SPI master driving the microSD slot in SPI mode, a second
SPI master on the configuration flash, 128 KB of on-chip SRAM, the 64 MiB SDRAM of the
board through an SDR SDRAM controller, and a *default device* that acknowledges and
reports every access to an address no other device maps.

The program is baked into the SRAM at synthesis time via `$readmemh`, so the SoC
boots straight into application code at `0x1000`. That program can be
[`apps/bootldr`](apps/bootldr), a bootloader which loads the application from the SPI
flash or the SD card into the SDRAM, so that the application changes without a new
bitstream and can use the SDRAM. [`linux/`](linux) builds NOMMU Linux, which bootldr
loads from the SD card.

---

## Block diagram

<p align="center">
  <img src=".README.md/block_diagram.svg" alt="Zulu A7 SoC block diagram: FonTamPU core complex mastering a 32-bit Wishbone bus with irqctrl, serial_uart, sram, sdram_sdr, sdspi, spiflash and dfltdev slaves; an MMCM off the 12 MHz oscillator clocks the SoC, and sdram_sdr through a second output shifted by a phase; dfltdev, serial_uart, sdspi and spiflash raise interrupt sources 0, 1, 2 and 3 at irqctrl" width="960">
</p>

<div align="center">
<sub>Solid lines are Wishbone, clock/reset and I/O paths · dashed lines are interrupt paths</sub>
</div>


---

## At a glance

| | |
| :--- | :--- |
| **Board** | Zulu A7 |
| **FPGA** | Xilinx Artix-7 `xc7a35tcpg236-2` (XC7A35T-2CPG236I) |
| **Harts** | 1 (`CPU_COUNT = 1`) |
| **ISA** | RV32IMA + Zicsr, Machine and Supervisor privilege |
| **Pipeline** | 4-stage in-order, single issue, branch / JAL / RET prediction |
| **Core & bus clock** | 96 MHz, from an MMCM off the 12 MHz oscillator |
| **Bus** | Wishbone, 32-bit data (`XWORDBITSZ = 32`), single master |
| **Caches** | 16 KB I-cache + 16 KB D-cache, direct-mapped |
| **RAM** | 128 KB on-chip BRAM (`SRAM_KBSIZE = 128`) and 64 MiB of SDRAM |
| **SDRAM** | Alliance Memory AS4C32M16SB-7TCN, 64 MiB at `0x00021000`, 16 bits wide, through `dev/sdram_sdr.sv` at 96 MHz, CAS latency 2; initialized by its controller after each reset |
| **Console** | UART on channel B of the FT2232H, 115200 8N1 by default, 2 KB RX + 2 KB TX buffers |
| **SD card** | SPI master on the microSD slot, mode 0, 400 kbps at reset, up to 48 Mbps, 2 KB RX + 2 KB TX buffers |
| **SPI flash** | Second SPI master on the configuration flash, a 16 MiB Winbond W25Q128JV: `cs` high during control words, `miso` sampled on the falling edge, `sclk` through `STARTUPE2`, up to 48 Mbps, 2 KB RX + 2 KB TX buffers |
| **Unmapped access** | Acknowledged by `dfltdev`: reads as `nop`, writes dropped, IRQ source 0 raised, address latched at `0xFFFFFFFC` |
| **Interrupt sources** | 4 — `dfltdev` (0), `serial_uart` (1), `sdspi` (2), `spiflash` (3) |
| **Reset vector** | `0x00001000` |
| **Initial `sp`** | `0x00021000` (end of the SRAM); bootldr gives its payload the end of the SDRAM, `0x04021000`, in `a1` |
| **Toolchain** | Vivado 2020.2 · `riscv32-unknown-elf` GCC |

---

## Memory map

All bases and sizes below are **byte** addresses. The interconnect table in
`zulua735.sv` (`WBPI_SDEVS`) stores them as byte values and `lib/wb_mux.sv`
converts them to word indices internally. The table below follows `WBPI_SDEVS`, whose
order is that of the decode walk, the memories first (see
[How the decode works](#how-the-decode-works)); the map after it is in address order.

| # | Device | Module | Base | Last | Size | Cached |
| :-: | :--- | :--- | :--- | :--- | ---: | :-: |
| 0 | SRAM | `dev/sram.sv` | `0x00001000` | `0x00020FFF` | 128 KB | yes |
| 1 | SDRAM | `dev/sdram_sdr.sv` | `0x00021000` | `0x04020FFF` | 64 MiB | yes |
| 2 | SD card | `dev/spi.sv` | `0x00000E00` | `0x00000E07` | 8 B (2 words) | no |
| 3 | SPI flash | `dev/spi.sv` | `0x00000E40` | `0x00000E47` | 8 B (2 words) | no |
| 4 | Interrupt controller | `dev/irqctrl.sv` | `0x00000F00` | `0x00000F03` | 4 B (1 word) | no |
| 5 | UART console | `dev/serial_uart.sv` | `0x00000F80` | `0x00000F87` | 8 B (2 words) | no |
| 6 | Default device | `dev/dfltdev.sv` | *every other address* | — | — | no |
| ↳ | Fault address register | `dev/dfltdev.sv` | `0xFFFFFFFC` | `0xFFFFFFFF` | 4 B (1 word) | no |

```
 0x00000000        · · · unmapped → dfltdev · · ·    address 0 included
 0x00000DFF
 0x00000E00 ┌────────────────────────────────────┐
            │   sdspi · 8 B                      │   0xE00 data · 0xE04 command
 0x00000E07 └────────────────────────────────────┘
 0x00000E08        · · · unmapped → dfltdev · · ·
 0x00000E3F
 0x00000E40 ┌────────────────────────────────────┐
            │   spiflash · 8 B                   │   0xE40 data · 0xE44 command
 0x00000E47 └────────────────────────────────────┘
 0x00000E48        · · · unmapped → dfltdev · · ·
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
            │                                    │
            │   SRAM · 128 KB · cacheable        │   .text .data .bss
            │                                    │
 0x00020FFF └────────────────────────────────────┘   sp starts at 0x00021000
 0x00021000 ┌────────────────────────────────────┐
            │                                    │
            │   SDRAM · 64 MiB · cacheable       │   initialized by its controller
            │                                    │
 0x04020FFF └────────────────────────────────────┘   a1 from bootldr: 0x04021000
 0x04021000        · · · unmapped → dfltdev · · ·
 0xFFFFFFFB
 0xFFFFFFFC ┌────────────────────────────────────┐
            │   dfltdev · fault address · 4 B    │   read OK · write faults
 0xFFFFFFFF └────────────────────────────────────┘
```

### How the decode works

`WBPI_ADDRLIMIT` is `0x1000 + 128 KB + 64 MiB = 0x4021000`, and the interconnect sizes
its address bus from that: only bits `[26:2]` of the byte address are carried, with bits
`[31:27]` OR-reduced into a single extra "out of range" bit so **nothing aliases back
into a real device** for any access at or above `0x08000000`.

Slave 6 (`dev/dfltdev.sv`) is the catch-all for every address the table does not
claim. It never drives `bsy` and acknowledges every access on the following cycle,
so **an unmapped access always completes**. A read returns the instruction `nop`
(`0x00000013`) and a write is dropped. Both are faults: the address is latched in
the fault address register and interrupt source 0 is raised (see
[Device registers](#default-device--every-unmapped-address)). The only access
to unmapped space that is *not* a fault is a read of the fault address register
itself, at `0xFFFFFFFC`.

Decode is a sequential walk of `WBPI_SDEVS` (`lib/wb_mux.sv`): when an address falls
outside the currently selected device's range, the interconnect — once any
outstanding acknowledgements have drained — restarts at entry 0 and advances one
entry per cycle, holding the bus busy, until it finds the range containing the
address or exhausts the table (which selects the default device). Reaching entry *j*
therefore costs at least *j* + 1 stalled cycles: **1 for the SRAM, 2 for the SDRAM**,
3 for the SD card, 4 for the SPI flash, 5 for the interrupt controller, 6 for the UART
and 7 for the default device. Back-to-back accesses within one device cost nothing
extra; alternating between two devices re-walks the table at every switch, hence the
order of the table: the program switches between the two memories far more often than
it touches a device register; the SD card and the SPI flash, whose data words a
transfer accesses once per word, come before the interrupt controller and the UART;
and the default device must be the last entry, where the walk ends. The default-device
selection is valid only for the address it was walked for: another address presented
in that cycle restarts the walk rather than being handed the default device.

> [!NOTE]
> The core marks everything outside `[0x1000, 0x4021000)`, the SRAM and the SDRAM, as
> non-cacheable (`cpu_dcache_miss_w`), so device registers — the fault address register
> included — are always accessed straight through the bus and never sit stale in the
> D-cache.

> [!NOTE]
> The Verilator simulator (`rv32-sim/`) has no default device: its default slave
> never acknowledges, so the same access ends the simulation with a default-slave
> trap instead of raising an interrupt. Interrupt source 0 is reserved there so
> that source numbering matches the FPGA tops.

---

## Device registers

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
controller, which restarts its reset pulse, so every CPU, cache and device resets,
the SDRAM controller included, which initializes the SDRAM again without losing its
content, and the SoC boots again from `0x1000` with its memory contents intact (see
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

Reset defaults: **115200 baud**, 2048-byte RX and TX buffers (`BUFSZ = 2048`),
**interrupt disabled**. At 96 MHz, `CMDSETSPEED` for 115200 baud takes
`96000000 / 115200 = 833`.

> [!IMPORTANT]
> Reading the data register while the receive buffer is empty holds `wb_bsy_o` — the
> read **blocks** until a byte arrives. That is intentional (it makes `getchar()`
> work), but on a multi-hart build a blocked read holds the bus grant, which is why
> `lib/wb_arbiter.sv` bounds grant duration with `GRANTHELDLIMIT`.

### SD card (SPI mode) — `0x00000E00`

`dev/spi.sv`, instance `sdspi`, is a SPI master in mode 0 (`CPOL = 0`, `CPHA = 0`) on the
microSD slot of the board, which it drives in SPI mode, on the four lines of the slot
which the constraints of the Zulu A7 place: `sclk` on CLK, `mosi` on CMD, `miso` on DAT0
and `cs` on DAT3; DAT1 and DAT2 are not used. It transfers a 32-bit word at a time,
most significant bit of least significant byte first: a buffer in memory goes out, and
comes in, in address order. Its registers and commands are those of the UART console,
so the character-device driver `hwdrvchar.h` drives it, every count in bytes, with
`HWDRVCHAR_DATATYPE` defined to `uintptr_t` before including it, so that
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
| `0b11` | `CMDSETSPEED` | `arg = PHYCLKFREQ / bitrate`; sets the highest bitrate `96 MHz / 2n` not above `96 MHz / arg`, from 48 Mbps down to about 100 kbps, `arg = 0` selecting the lowest. Returns `PHYCLKFREQ` |

Reset defaults: **400 kbps**, 2048-byte (512-word) RX and TX buffers (`BUFSZ = 512`),
**interrupt disabled**. At 96 MHz, `CMDSETSPEED` for 24 Mbps takes
`96000000 / 24000000 = 4`.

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

The driver `hwdrvsdspi.h` (in `ftsoc/sw`) drives an SD card through it, a transaction
per command: it initializes the card at 400 kbps, switches it to its high speed mode
when it supports it, then sets the highest bitrate which the card then supports, ie:
24 Mbps for a card of 25 MHz, 48 Mbps for one in its high speed mode.

[`apps/sdcardtest`](apps/sdcardtest) benchmarks the card: it reads the 32 MiB which
follow the first 32 MiB of the card, 128 blocks per call of the driver, then reads each
chunk again and writes it back with its own content, timing the reads, then the writes
only, so that the card is left as it was, barring a power loss during the writes;
untimed passes before and after compare the CRC32 of the blocks. Its `SDCARDTEST_*`
defines, described in the header of `sdcardtest.c`, set the region, the chunk size, the
bitrate, polling, the CRC checks, and the mode; its defaults, SPI mode
(`SDCARDTEST_MODE=0`), the address `0xe00` and the interrupt source 2, are those of this
top.

### SPI flash — `0x00000E40`

A second `dev/spi.sv`, `spiflash`, drives the configuration flash of the board, a
Winbond W25Q128JV of 16 MiB, through single-bit commands. Its registers, commands,
buffers, control word and transactions are those of the
[SD card](#sd-card-spi-mode--0x00000e00) above, with these differences:

| | |
| :--- | :--- |
| `CTRLCSHIGH = 1` | `cs` is **high** while the 32 ones are transmitted in place of the control word, and falls one clock cycle after their last falling edge of `sclk`, a full half-period before the next rising edge: the flash, which takes the first byte after the fall of its chip select for an instruction, is sent nothing before the command |
| Byte 1 of the control word | The count of bytes, after the control word, during which `cs` is low: `cs` rises on the falling edge of `sclk` which ends the last of them, and stays high to the end, `sclk` and `mosi` going on; `0xFF`, the reserved value, keeps it low until the end, `0x00` never lets it fall. Hence `0xFFFF01FF` followed by `0xFFFFFF06` sends WRITE ENABLE alone, `cs` rising right after its eighth bit, as the flash requires, the other three bytes being clocked with `cs` high |
| `LATESAMPLE = 1` | `miso` is sampled on the falling edge of `sclk` which ends each bit, instead of the rising edge which begins it: the flash changes its output on the falling edge, and at 48 Mbps the output delay of the pad, the clock-to-output of the flash and the input delay can exceed the 10.4 ns of half a period, but typically not the 20.8 ns of a full one. It is not for an SD card in high speed mode, which changes its output on the rising edge |
| Clock | `sclk` reaches the flash as the configuration clock `CCLK` (pin `C11`), a dedicated pin which no xdc places, through the `STARTUPE2` primitive; its first three cycles after configuration are not output (AMD answer record 52626), which the cycles of the first control word, `cs` high, absorb |
| Control bit 0 | Must remain `1`: the wait for a `0` bit would happen with `cs` high, on a flash not selected, until the 100 ms timeout, and the bit would be sampled on the wrong edge |

The driver `hwdrvspiflash.h` (in `ftsoc/sw`) reads with READ (`03h`), writes with
PAGE PROGRAM (`02h`), each page preceded by WRITE ENABLE (`06h`), and checks the
status register with READ STATUS REGISTER (`05h`), sending WRITE DISABLE (`04h`)
where a write is refused; it never erases. A page program only clears bits, so a
write leaves null the bits which were null: write locations erased by other means,
or data clearing bits only — writing back the data read leaves the flash unchanged,
which `apps/spiflashtest` does, benchmarking the 4 MiB which follow the first 4 MiB
and checking them with CRC32s.

> [!WARNING]
> The bitstream occupies the beginning of the flash, about 2.09 MiB uncompressed and
> less with the compression this project enables, below the 4 MiB where
> `apps/bootldr`'s data begins: a write there corrupts the configuration, which then
> fails at the next power-up.

### SDRAM — `0x00021000`

`dev/sdram_sdr.sv`, instance `sdram`, maps the SDRAM of the board, an Alliance Memory
AS4C32M16SB-7TCN of 64 MiB — 4 banks of 8192 rows of 1024 columns of 16 bits — at
`0x00021000` – `0x04020FFF`. It runs the chip at 96 MHz, the clock of the SoC, at
CAS latency 2: a 32-bit word is two consecutive columns, which a burst of two beats
covers in a single command. The row of each bank stays open until a refresh closes
them all, or until an access to another row of that bank; accesses to open rows
pipeline, a read or a write every other clock cycle, switching between reads and
writes taking a few cycles. The D-cache of the core caches the SDRAM as it does the
SRAM.

The controller initializes the chip by itself after each reset of the system, and
holds the accesses made meanwhile: after the first reset which follows the
configuration of the FPGA, it waits 200 µs (`SDRAM_START_US`), the power-up wait which
the datasheet asks, then 1 µs after any later reset (`SDRAM_RESTART_US`), as a row
which a reset finds open stays open until the initialization precharges all banks,
which the 120 µs of tRAS(max) bounds. The chip keeps its content across the reset
of the system (`BTN`, `_sysreset()`), not across a configuration of the FPGA. It is
refreshed 8192 times every 64 ms, once every 750 clock cycles. Its tRCD and tRP of
21 ns, and tRFC of 63 ns, are met by the counts of the controller, each command
waiting a clock cycle more than its count: 3 clock cycles, 31.3 ns, from ACTIVE to
READ or WRITE and from PRECHARGE to ACTIVE, and 8, 83.3 ns, after REFRESH.

The controller launches every pin from a register clocked by the clock of the SoC,
and forwards the clock of the chip, inverted, from the ddr register of its pad,
which the second output of the MMCM clocks: that output lags the clock of the SoC by
`CLKOUT1_PHASE`, 73.125° in `zulua735.sv`, so the clock of the chip lags it by
253.125°, 7.32 ns, and the chip latches each command at the edge which follows its
launch. That lag and the delays of the pads bring beat 0 of a read a clock cycle later
than CAS latency 2 alone gives: `SDRAM_READ_DELAY = 1` samples it CAS latency plus one
clock cycles after the launch of the READ command.

`zulua735.xdc` times those pads: the clock of the chip is a clock generated on the pin
`sdram_clk_o`, inverted from the clock pin of the ddr register; the output delays come
from the tIS of 1.5 ns and the tIH of 0.8 ns of the -7 grade, the input delays from its
tAC of 6.0 ns and tOH of 2.5 ns at CAS latency 2, the board adding 0 to 0.5 ns per net
(the copper of the 39 nets is 0.060 to 0.193 ns long by the exploratory constraints of
the Zulu A7), and each a reserve of 1 ns, as the datasheet's values assume edges of
1 ns and a load of 30 pF, while the pins switch with a slow slew rate into a single
chip. The reads take a multicycle of 2, for the setup only: its default hold check,
that of the sampling edge of beat 0 against the beat which follows it, is the one to
keep, hence Vivado's warning XDCH-1 of the missing `-hold` is expected. The tristate
controls of the data pads have no hold check: the pads start driving after an edge at
which the chip latches no data, and stop after the edge which latches the last beat of
a write, the bus keeping that beat for far longer than tIH.

With these constraints, the 21 implementation runs (Vivado 2025.2) report the same
slacks on the pads, whatever their placement:

| Paths | Setup | Hold |
| :--- | ---: | ---: |
| reads, from `sdram_clk` to the clock of the SoC | +0.205 ns | +0.312 ns |
| commands, addresses and write data, from the clock of the SoC to `sdram_clk` | +2.456 ns | +0.492 ns |

`CLKOUT1_PHASE` steps by 5.625°, 0.163 ns at 96 MHz, and a step later moves 0.163 ns
of the reads from their setup to their hold, and of the outputs from their hold to
their setup. A first implementation at 61.875° reported the reads at +0.530 ns of
setup and −0.013 ns of hold: the reads meet the constraints from about 62° to 80°, the
outputs from about −12° to 90°, and 73.125° is the step nearest the center of the
reads' window. Should a change of the design or of the constraints move them, take
from a timing report the setup slack *S* and the hold slack *H* of the reads: the
center lies (*S* − *H*) / 0.326 steps later, which, rounded to a step, gives the new
`CLKOUT1_PHASE`; then check that the outputs keep a positive slack. The constraints
time the pads of the FPGA against the datasheet; they are no analysis of the signal
integrity of the nets of the board.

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
whether or not source 0 is enabled.

The value read is the address **as seen on the bus**, sign-extended: bits `[26:2]`
are exact, bit `27` is the OR of bits `[31:27]` of the faulting address and is
replicated into bits `[31:28]`, and bits `[1:0]` always read zero (the bus carries
word addresses, so the byte offset of the access is lost). Hence:

| Faulting address | Reads back as |
| :--- | :--- |
| below `0x08000000` (fits the address bus) | exactly |
| `0xF8000000` – `0xFFFFFFFF` (a small negative pointer) | exactly |
| anything else | a negative value whose bits `[26:2]` are the faulting address's — the exact address is not recoverable |

Two details worth knowing:

- The register is **not cleared** by the read: it keeps the last latched address
  (`0` after reset) until the next fault overwrites it.
- Because only bits `[26:2]` and the OR bit travel on the bus, `0xFFFFFFFC` is the
  canonical address of the register but not the only one that reaches it: any
  address whose bits `[26:2]` are all ones and whose bits `[31:27]` are not all zero
  does. Use `(uintptr_t)-4`.

---

## Interrupts

The SoC instantiates `IRQSRCCOUNT = 4` sources and `IRQDSTCOUNT = CPU_COUNT = 1`
destination.

### Sources

| Index | Source | Constant | Raised when |
| :-: | :--- | :--- | :--- |
| 0 | `dfltdev` | `IRQ_DFLTDEV` | Any access to an unmapped address, other than a read of the fault address register |
| 1 | `serial_uart` | `IRQ_SERIAL` | RX buffer usage reaches the threshold set by `CMDSETINTERRUPT` |
| 2 | `sdspi` | `IRQ_SDSPI` | RX buffer usage reaches the threshold set by `CMDSETINTERRUPT` |
| 3 | `spiflash` | `IRQ_SPIFLASH` | RX buffer usage reaches the threshold set by `CMDSETINTERRUPT` |

Source 0 is reserved for the default device by convention on every top in the
repository, including `rv32-sim/` where it never fires.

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
- **The UART, SD card and SPI flash interrupts disarm themselves.** Each is disabled at
  reset (so no spurious interrupt can fire immediately after release) and disabled
  again each time a raised interrupt is acknowledged, so the handler must re-enable it.
  On the SD card and the SPI flash, `CMDSETINTERRUPT 0` also closes the transmission in
  progress: disable the interrupt within a transaction with a threshold of 2049
  instead.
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

Selected in the header of `zulua735.sv`:

| Feature | Setting | Effect |
| :--- | :-: | :--- |
| `PURV32M` | on | `M` extension — `mul` / `div` / `rem` |
| `PUIMULDSP` | on | Multiplies in DSP48 slices instead of iterative radix-4 shift-add |
| `PUIDIVDSP` | off | Divide uses the default radix-4 digit-recurrence |
| `PUPREDICTJAL` | on | JAL prediction |
| `PUPREDICTBRANCH` | on | Branch prediction, BHT 4096 entries |
| `PUPREDICTRET` | on | Return prediction, RAS 8 entries |
| `PUEARLYREDIRECTFETCH` | on | Fetches a mispredicted branch target one cycle earlier (one lost slot instead of two) |
| `PUICACHEFILLBYPASS` | on | Hands the fetch stage the refilled word directly (an I-cache miss costs three slots instead of four) |
| `PUICACHERWCHECK` | on | I-cache block RAMs keep their read-during-write behaviour (READ_FIRST write port): a read colliding with a refill write returns the old tag and word, and is not made again |
| `PUFWDREG` | on | Operands forwarded from registers alone: a slow result locks its gpr as it leaves decode, the D-cache response is registered, and a load that hits retires in its own write-back slot, so a load-use costs one cycle |
| `PURV32ZBA/ZBB/ZBC/ZBS` | off | Bit-manipulation extensions disabled |
| `PUCLMUL1` | on | Pre-selects the single-cycle EX-stage `clmul` over the 2-cycle unit for a Zbc build; inert while `PURV32ZBC` is off |
| `PURV32ZFINX` | off | No FPU — software floating point |
| `PUFDIVDSP2` / `PUFSQRTDSP2` | on | Pre-selects correctly-rounded DSP Newton-Raphson `fdiv` / `fsqrt` for a Zfinx build; inert while `PURV32ZFINX` is off |

Atomics (`lr` / `sc` / `amo*`) are always present, so the effective ISA string is
**RV32IMA**. Caches are `ICACHESZ = DCACHESZ = 16` KB with `ICACHEWAYCNT =
DCACHEWAYCNT = 1` (direct-mapped). `IMULCNT` is left at the `ccx` default of 1:
the pipelined multiplier accepts a new multiply while results queue for
write-back, so a second instance would buy no cycles.

The core is reset with `rstaddr_i = rstaddr2_i = 0x1000` and `spval_i = 0x21000`, so
execution starts at the bottom of the SRAM with the stack pointer at the top of it:
the SDRAM, beyond the end of memory which the reset gives, is memory which
`apps/bootldr` hands to its payload, and in which its resident mode puts a Linux
kernel.

---

## Clocking

`lib/xc7pll_12_to_96_96_192.sv` turns the 12 MHz board oscillator into 96, 96 and
192 MHz through an `MMCME2_ADV`, which multiplies it by 64 to a 768 MHz VCO and divides
that by 8, 8 and 4: a `PLLE2` cannot lock from 12 MHz, its minimum input being 19 MHz
and its largest multiplier, 64, leaving the VCO below its 800 MHz floor. Its first
96 MHz is the clock of the whole SoC — CPU, interconnect, UART and SPI PHYs, SDRAM
controller — which runs in that single **96 MHz** domain, so there is no clock-domain
crossing (`USEMEMCLKDOM` evaluates to 0 for a single hart with a D-cache). Its second
96 MHz lags the first by `CLKOUT1_PHASE`, which `zulua735.sv` sets to 73.125°, a
multiple of the 5.625° step of the MMCM at the divide 8: the SDRAM controller forwards
it, inverted, as the clock of the chip (see [SDRAM](#sdram--0x00021000)).

> [!NOTE]
> The 192 MHz output and the MMCM `locked` signal are generated but not currently
> consumed. They are there for peripherals that need them.

---

## Reset behaviour

`lib/rstctrl.sv` is instantiated with `RSTDURATION = 96` cycles (1 µs) and
`RSTTHRESH = 384000000` cycles (**4 s**) off `rst_i` (the `BTN` button, pin `N19`).
`BTN`, the button of the board, serves as its reset button; it is active high and
reaches `rstctrl` without inversion. Its behaviour is deliberate and surprising the
first time:

| Event | Result |
| :--- | :--- |
| Power-on / after configuration | SoC is **held in reset** — it does not start on its own |
| First press of `BTN` | Releases reset after a 1 µs pulse; the SoC begins executing |
| Short press afterwards | **Ignored** |
| Press held ≥ 4 s | Asserts a fresh 1 µs reset pulse |
| Software request (`_sysreset()`, ie: `CMDINTDST` with the destination `-1`) | Asserts a fresh 1 µs reset pulse at once, no button hold needed |

The reset of the SoC is that of `rstctrl` alone: it does not wait for the MMCM to lock,
whose `locked` is unused. The SDRAM controller resets with the SoC and initializes the
chip again, which keeps its content: it waits 200 µs after the release of the hold
which follows the configuration of the FPGA, 1 µs after any later reset (see
[SDRAM](#sdram--0x00021000)).

> [!TIP]
> If the board appears dead after programming, press `BTN` once — that is the
> intended way to start it. To reset a running system, hold `BTN` for four seconds,
> or have the program request it with `_sysreset()`.

---

## Pin assignment

From `zulua735.xdc`, made from the constraints of the Zulu A7 (`zulu_hdi.xdc`,
`zulu_linux.xdc` and `zulu_original_ja.xdc`), the name of each pin in the package file
of the `xc7a35tcpg236` and its net following it on its line:

| Signal | Pin | Standard | Board net |
| :--- | :-: | :--- | :--- |
| `clk12mhz_i` | `L17` | LVCMOS33 | `clk_12m`, 12 MHz oscillator |
| `rst_i` | `N19` | LVCMOS33, pull-down | `btn` (`BTN` button, active high) |
| `uart_rx` | `K17` | LVCMOS33 | `uart_ft_txd` (from channel B of the FT2232H) |
| `uart_tx` | `G19` | LVCMOS33 | `uart_ft_rxd` (to channel B of the FT2232H) |
| `led_red_n` `led_green_n` `led_blue_n` | `P17` `R18` `N17` | LVCMOS33 | `led0_r` `led0_g` `led0_b`, RGB LED, active low — driven high, it stays dark |
| `sdspi_sclk_o` | `U8` | LVCMOS33 | `sd_clk` (microSD slot) |
| `sdspi_mosi_o` | `U7` | LVCMOS33 | `sd_cmd` |
| `sdspi_miso_i` | `C15` | LVCMOS33, pull-up | `sd_dat0` |
| `sdspi_cs_o` | `A16` | LVCMOS33 | `sd_dat3` |
| `spiflash_cs_o` | `K19` | LVCMOS33 | `FLASH-CS#` (configuration flash) |
| `spiflash_mosi_o` | `D18` | LVCMOS33 | `FLASH-D00` |
| `spiflash_miso_i` | `D19` | LVCMOS33, pull-up | `FLASH-D01` |
| `spiflash_wp_o` | `G18` | LVCMOS33, driven high | `FLASH-D02` (`W#`) |
| `spiflash_hold_o` | `F18` | LVCMOS33, driven high | `FLASH-D03` (`HOLD#`) |
| `sdram_clk_o` | `M1` | LVCMOS33, 8 mA, fast slew | `sdram_clk` |
| `sdram_cke_o` | `M2` | LVCMOS33, 8 mA, slow slew | `sdram_cke` |
| `sdram_cs_o` `sdram_ras_o` `sdram_cas_o` `sdram_we_o` | `W2` `V3` `W3` `V4` | LVCMOS33, 8 mA, slow slew | `sdram_cs_n` `sdram_ras_n` `sdram_cas_n` `sdram_we_n` |
| `sdram_dqm_o[0]` `sdram_dqm_o[1]` | `W4` `L2` | LVCMOS33, 8 mA, slow slew | `sdram_dqm[0]` `sdram_dqm[1]` |
| `sdram_ba_o[0]` `sdram_ba_o[1]` | `V2` `U1` | LVCMOS33, 8 mA, slow slew | `sdram_ba[0]` `sdram_ba[1]` |
| `sdram_addr_o[0]` … `sdram_addr_o[12]` | `U2` `T3` `T2` `T1` `R3` `R2` `P3` `P1` `N3` `N2` `U3` `N1` `M3` | LVCMOS33, 8 mA, slow slew | `sdram_addr[0]` … `sdram_addr[12]` |
| `sdram_data_io[0]` … `sdram_data_io[15]` | `V8` `V7` `W7` `W6` `U5` `W5` `V5` `U4` `L1` `K3` `K2` `J1` `J3` `H1` `A14` `A15` | LVCMOS33, 8 mA, slow slew | `sdram_dq[0]` … `sdram_dq[15]` |

The pad of `BTN` can float on the original board, as the Zulu A7's README says: it is
pulled down in the FPGA, so that it reads low while `BTN` is not pressed.

The registers driving `sdspi_cs_o` and `sdspi_mosi_o`, and the one sampling
`sdspi_miso_i`, are packed in the I/O tiles (`IOB TRUE`); the one driving
`sdspi_sclk_o` also feeds the logic of the device, hence is not. `miso` is pulled up,
as the card drives it only while selected.

The clock of the flash is the configuration clock `CCLK`, which `STARTUPE2` drives,
hence no pin in the xdc; the registers driving `spiflash_cs_o` and
`spiflash_mosi_o`, and the one sampling `spiflash_miso_i`, are packed in the I/O
tiles (`IOB TRUE`). `W#` and `HOLD#` are held high, as single-bit commands use
neither.

The 39 pins of the SDRAM, `sdram_*`, in the banks 34 and 35, but for `DQ14` and `DQ15`
in bank 16, have the drive of 8 mA and the slow slew rate of the Zulu A7's constraints,
the clock switching fast. Every one but the clock and `CS#` is driven, or sampled, by a
register packed in its I/O tile (`IOB TRUE`), for short pad delays which placement does
not change: the clock comes from the ddr register of its pad, and `CS#` is low for every
command, a constant which no register drives. The xdc also constrains their timing (see
[SDRAM](#sdram--0x00021000)).

The 30 pins of the channels `CHAN0` – `CHAN28` and `CHAN-CLK`, and the 4 of the
Pmod JA of the original board, absent from the no-Pmod Rev 4, are listed in the xdc,
commented out.

Bitstream settings: compression enabled, `CONFIGRATE 33`, `CONFIG_MODE SPIx4`,
`CFGBVS VCCO` at 3.3 V, and the unused pins left floating (`UNUSEDPIN PULLNONE`), as
the constraints of the Zulu A7 set it.

---

## Building the bitstream

Requires **Vivado 2020.2** (the project file declares that version; newer Vivado will
offer to upgrade it).

```sh
cd rv32-zulua735/vivado
vivado zulua735.xpr
```

Then run synthesis, implementation and *Generate Bitstream*, and program the board
from the Hardware Manager.

> [!WARNING]
> The FT2232H of the board carries the JTAG of the FPGA on its channel A and the UART
> on its channel B, and the board wires `ADBUS5` of channel A to the `DONE` pin of the
> FPGA. The Hardware Manager reaches the board once the EEPROM of the FT2232H is
> programmed for it, which `SoC/FTDI_programming_setps.txt` of the
> [Zulu A7's repository](https://github.com/tambechristian/Zulu_A7) describes, and its
> `SoC/SPI_Flash_programming.txt` warns that some JTAG profiles can drive `ADBUS5`
> against `DONE`: check it as those notes ask before Vivado opens the target.

The project's top module is `zulua735`, sourced directly from `../zulua735.sv`,
with the Verilog include directories set to the repository root and `cpu/` — that
is how the `` `include "lib/..." `` and `` `include "cpu/..." `` directives in
`zulua735.sv` resolve. If you build outside this project, reproduce both include
paths.

Three things the project does beyond the defaults:

- **A latch fails the build.** A project message rule raises `Synth 8-327`
  (*inferring latch*) from warning to error, so a synthesis run that infers a latch
  stops at `synth_design` instead of quietly completing.
- **A constraint that matches nothing fails the build.** A second rule raises
  `Common 17-55` from critical warning to error. Vivado reports it when a
  `set_property` is handed an empty object list — what a `get_ports` or `get_cells`
  pattern matching nothing returns — so a mistyped or stale name in `zulua735.xdc`
  is caught when it is written instead of silently constraining nothing.
- **Twenty-one implementation runs.** `impl_1` builds on the default strategy;
  `impl_2` … `impl_21` each apply one of Vivado's *Performance_\** / *Congestion_\**
  strategies off the same `synth_1`. Launching them all is how timing closure at
  96 MHz is swept. The margin is thin, and which strategies meet it changes with
  every change of the design, so take the bitstream from a run whose timing summary
  shows it met.

Open a console on channel B of the FT2232H at **115200 8N1**:

```sh
picocom -q --imap lfcrlf -b 115200 /dev/ttyUSB1     # or screen, minicom, ...
```

---

## Loading a program

SRAM contents come from `$readmemh` at elaboration time, so on this top as committed —
one console, no gdb channel — **changing the program baked in means re-running
synthesis and implementation**, unless that program is the bootloader
[`apps/bootldr`](#from-the-spi-flash-or-the-sd-card-appsbootldr), which loads the
application from the SPI flash or the SD card.

The build knobs are `` `ifndef ``-guarded defaults at the top of `zulua735.sv`, so
they can be overridden from the Vivado *Verilog options* (`verilog_define`) without
editing the file:

```systemverilog
`ifndef CPU_COUNT
`define CPU_COUNT 1
`endif
`ifndef ATOMIC_COHERENCE
`define ATOMIC_COHERENCE 0
`endif
`ifndef XWORDBITSZ
`define XWORDBITSZ 32
`endif
`ifndef SRAM_KBSIZE
`define SRAM_KBSIZE 128
`endif
`ifndef SRAM_INITFILE
`define SRAM_INITFILE "../../../../rv32-sim/apps/coremark/rv32/coremark.32.hex"
`endif
```

`SRAM_INITFILE` is resolved by `$readmemh` relative to the synthesis run directory
(`vivado/zulua735.runs/synth_1/`), which is why the default climbs four levels
to reach the repository root.

`ATOMIC_COHERENCE`, when non-null, makes the atomics of the harts take part in their
cache coherency, which matters only with `CPU_COUNT` above 1, and which SMP Linux
needs: see the atomics notes of [cpu/README.md](../cpu/README.md).

The default image is CoreMark. Any application under [`rv32-sim/apps/`](../rv32-sim/apps)
whose image fits in the 128 KB of on-chip SRAM — `helloworld`, `donut`, `tinyraytracer`,
… — can be dropped in by pointing `SRAM_INITFILE` at its `*.32.hex`, as can
[`apps/spiflashtest`](apps/spiflashtest), the benchmark of the SPI flash, with
`../../../apps/spiflashtest/spiflashtest.32.hex`, and
[`apps/sdcardtest`](apps/sdcardtest), the benchmark of the SD card, with
`../../../apps/sdcardtest/sdcardtest.32.hex`. [`rv32-sim/apps/memtest`](../rv32-sim/apps/memtest),
a memory diagnostic over the unused memory from its heap to its stack, is the program
to start with on a new board, loaded by `apps/bootldr`, which hands it the SDRAM.

To build your own, link at `0x1000` and emit a whitespace-separated list of 32-bit
words:

```sh
riscv32-unknown-elf-gcc -O3 -Wl,-z,max-page-size=4 -o app.elf app.c
riscv32-unknown-elf-objcopy -O binary app.elf app.bin
truncate --size=%4 app.bin
hexdump -v -e '/4 "%08x "' app.bin > app.32.hex
```

The `.32.hex` suffix matters: the same makefiles also emit 64/128/256-bit variants
for wider `XWORDBITSZ` builds, and this target uses a 32-bit bus.

> [!NOTE]
> `SRAM_KBSIZE` must stay a power of two, and 128 is the most this device holds.
> Changing it moves the end of the SRAM, and with it the base of the SDRAM,
> `WBPI_ADDRLIMIT`, the initial stack pointer and the cacheable window — all of which
> are derived from it automatically. Widening `WBPI_ADDRLIMIT` also widens the address
> bus, and with it the window of addresses the fault address register reports exactly.
> It does not move the end of memory which `sdramend()` of
> `apps/bootldr/bootldr_init_array.c` gives, `0x4021000`, nor the kernel of `linux/`,
> linked at `0x21000`: change them with it.

### From the SPI flash or the SD card: `apps/bootldr`

[`apps/bootldr`](apps/bootldr) is a bootloader baked into the SRAM in place of the
application. Started by the first press of `BTN`, it raises its end of memory to the
end of the SDRAM, then reads the data at byte `0x400000` of the SPI flash, right past
the 4 MiB kept for the bitstream, into the SDRAM, checks the CRC32 of the payload it
holds, copies the payload to `0x1000`, and starts it with the system reset that
`_sysreset()` also requests: the CPU, its caches and the devices restart, but the SRAM
and the SDRAM keep their content. The payload gets the end of the SDRAM, `0x04021000`,
in register `a1`, which underLineOS's `crt0.S` takes for its end of memory.

1. Build the bitstream with `SRAM_INITFILE` set to `"../../../apps/bootldr/bootldr.32.hex"`.
2. In the Vivado Tcl console, with the project open, set `run` to the implementation run
   the bitstream came from. The paths below derive from `root`, the project directory
   (`rv32-zulua735/vivado`), so they work whatever Vivado's working directory is:
   ```tcl
   set run  impl_1
   set root [file normalize [get_property DIRECTORY [current_project]]]
   ```
3. Format the application, a `.bin` linked at `0x1000`, into `$root/app.bldr.bin` with
   [`tools/mkBootldrDat.py`](../tools/mkBootldrDat.py):
   ```tcl
   exec python $root/../../tools/mkBootldrDat.py -o $root/app.bldr.bin $root/../../rv32-sim/apps/helloworld/helloworld.bin
   ```
   If Python is not on Vivado's `PATH`, run it from a shell in `rv32-zulua735/vivado`
   instead: `python ../../tools/mkBootldrDat.py -o app.bldr.bin ../../rv32-sim/apps/helloworld/helloworld.bin`.
   The data is the signature `"BLDR"`, the count of 32-bit words of the payload, the
   payload, then its CRC32 (zlib's).
4. Combine the bitstream and the data into one configuration file, the data at byte
   `0x400000`:
   ```tcl
   write_cfgmem -force -format mcs -size 16 -interface SPIx4 \
       -loadbit  "up 0x00000000 $root/zulua735.runs/$run/zulua735.bit" \
       -loaddata "up 0x00400000 $root/app.bldr.bin" \
       -file $root/zulua735_bootldr.mcs
   ```
5. In the Hardware Manager, add the configuration memory device of the flash, the
   Winbond W25Q128JV, which `SoC/SPI_Flash_programming.txt` of the Zulu A7's
   repository finds as `w25q128jvq-spi-x1_x2_x4` in Vivado 2026.1, then program it with
   `zulua735_bootldr.mcs`, keeping the default address range, *Configuration File Only*.

From the SD card instead, the data, as `tools/mkBootldrDat.py` writes it, lies at the
beginning of an MBR partition of the card, ie: written with `dd` to its second partition,
`/dev/sdX2`, and bootldr is built for the card in SPI mode:

```sh
cd rv32-zulua735/apps/bootldr
make clean && CFLAGS='-DBOOTLDR_DEVTYPE=1 -DBOOTLDR_DEVADDR=0xe00 -DBOOTLDR_FIRSTU32=-1' make
```

`BOOTLDR_FIRSTU32` of `-1`, `-2` or `-3` selects the entry 1, 2 or 3 of the partition
table, entries counting from 0 where fdisk and Linux number the partitions from 1: the
entry 1 is the partition 2.

The payload, read into the SDRAM, is bounded by its medium: the 12 MiB of the flash
which follow its first 4 MiB, or, from the SD card, the 64 MiB of the SDRAM. A failure,
ie: no data, a CRC32 mismatch or a payload too large, prints a line beginning with
`❌ ERROR:` and stops, with nothing at `0x1000` changed, so holding `BTN` runs bootldr
again. Once the application has started, it is what sits at `0x1000`: holding `BTN`
restarts the application, and bootldr runs again only at the next configuration of the
FPGA.

bootldr's options are `BOOTLDR_*` defines, set through `CFLAGS` and described in the
header of `bootldr.c`: the device and its driver (the SPI flash by default, or the SD
card in SPI mode through `hwdrvsdspi.h`), the word where the data lies or an MBR
partition of a card, and a file of stack data, ie: a device tree blob, which bootldr
embeds and stores right below the end of memory, register `a1` giving its address to
the application, with `ra` set to -1 and `a0` to 0, which tell it from what a later
reset leaves in `a1`; underLineOS's `crt0.S` then ends memory at `a1`, at that boot and
at the warm boots which follow, and the application finds the data at `__rst_sp`.
Functions run before the load are those of `__bootldr_init_array`: by default of its
`SRCS`, the makefile compiles `bootldr_init_array.c`, whose `sdramend()` raises
`__bootldr_ram_end`, the end of memory given to the payload, to the end of the SDRAM,
which its controller initializes by itself. `SRCS= make` leaves the SDRAM out, the
payload then getting at most about 84 KiB of the SRAM, or about 74 KiB from the SD
card, whose driver is larger.

With `BOOTLDR_LOADADDR` set to another address than `0x1000`, its default, bootldr stays
resident: the payload, linked at that address, at or above the end of memory which the
reset gives, ie: a Linux kernel at `0x21000`, the start of the SDRAM, as
[`linux/`](linux) builds it, is copied there and started by a jump, with `ra`, `a0` and
`a1` set as above, the stack data being then its device tree blob. With stack data,
`bootldr_init_array.c` puts in `__bootldr_init_array`, after `sdramend()`, a function
which, in a device tree blob, sets to `"okay"` the status `"disabled"` of the harts
which the bitstream has. Any later reset, ie: Linux's `reboot` or holding `BTN`, then
runs bootldr again, which loads the payload again.

---

## Files

| Path | Description |
| :--- | :--- |
| `zulua735.sv` | SoC top level: build-time defaults, MMCM, reset, core complex, interconnect, peripherals |
| `zulua735.xdc` | Pin, clock and bitstream constraints, and the timing of the pads of the SDRAM |
| `vivado/zulua735.xpr` | Vivado 2020.2 project: one synthesis run, 21 implementation runs, latch-is-an-error and unmatched-constraint-is-an-error rules |
| `apps/sdcardtest/` | Benchmark and data check of the SD card, in SPI mode by default, with copies of its drivers |
| `apps/spiflashtest/` | Benchmark and data check of the SPI flash, with copies of its drivers |
| `apps/bootldr/` | Bootloader which loads the application from the SPI flash or the SD card into the SDRAM, with copies of its drivers |
| `linux/` | Buildroot external tree of NOMMU Linux for this board, described in its README |
| `.README.md/block_diagram.svg` | The block diagram above |

Shared sources come from the repository root: [`cpu/`](../cpu) (core complex),
[`dev/`](../dev) (Wishbone peripherals — the SDRAM controller `sdram_sdr.sv`, the SPI
master `spi.sv` and the default device among them) and [`lib/`](../lib) (the MMCM
wrapper `xc7pll_12_to_96_96_192.sv`, reset, FIFOs, interconnect);
[`tools/mkBootldrDat.py`](../tools/mkBootldrDat.py) formats the data which
`apps/bootldr` loads.

---

## Notes and gotchas

- **Press `BTN` once after programming** — the SoC is held in reset until you do.
- **The SDRAM is beyond the end of memory which the reset gives.** A program baked
  into the SRAM ends its memory at `0x21000`, where its stack starts; it gets the
  SDRAM from `apps/bootldr`, through `a1`, or by addressing `0x00021000` – `0x04020FFF`
  itself.
- **Unmapped accesses are reported, not trapped.** `dfltdev` acknowledges them: a
  read returns `nop`, a write vanishes, interrupt source 0 is raised and the
  address is latched at `0xFFFFFFFC`. A program that never enables source 0
  therefore runs on past a wild pointer — poll the fault address register if in
  doubt. The lowest mapped device sits at `0xE00` precisely so that a
  null-pointer access is reported rather than decoded.
- **The fault interrupt is imprecise**, and a speculative instruction fetch can
  raise it without any instruction at that address ever executing (see
  [Interrupts](#delivery)).
- **Atomics bypass the D-cache** and do not participate in cache coherency, as
  `ATOMIC_COHERENCE` is null by default. A variable manipulated atomically must be
  accessed *only* through atomic instructions, and must be initialised atomically if
  it lives in runtime-allocated memory. Statically allocated variables start zeroed
  and are safe. Built with more than one hart, `ATOMIC_COHERENCE` non-null lifts
  those rules, as SMP Linux requires.
- **Do not build the toolchain with `-msave-restore`.** The millicode it calls enters
  through a `JALR` writing `x5` and returns through a `JALR` reading `x5`; the return
  address stack only recognises `x1`, so neither is predicted.
- **Set `mtvec` before anything can trap.** It resets to `0`, and a trap taken
  while the trap vector is still null halts the hart indefinitely — the board
  simply looks dead. A halted hart wakes only on an enabled, pending interrupt.
- **Build applications for `rv32ima_zicsr_zifencei`**, the default of the toolchain: the
  core does not trap every encoding of an extension it leaves out — ie: `clmul` without
  Zbc executes as a shift — so an image built for one, like `isatests` (Zba, Zbb, Zbc,
  Zbs), `clmultest` and `clmulbench` (Zbc), or `fpusmoke` and `fputests` (Zfinx), does not
  run correctly here.
- **A read of the UART data register blocks** until a byte is available.
- The Wishbone arbiter is not instantiated here — with a single master
  (`WBPI_MDEVCOUNT = 1`) it is optimised away. The bus downsizers named by
  `WBPI_DNSIZR` are likewise inactive, since `XWORDBITSZ == WORDBITSZ == 32`.
- The RGB LED is driven high, which keeps it dark.
- For iterating on software, the Verilator model in [`rv32-sim/`](../rv32-sim) runs
  the same RTL far faster than the synthesis loop — but note it traps on an
  unmapped access where this SoC reports one.

---

<div align="center">
<sub>

SPDX-License-Identifier: **GPL-2.0-only** · © William Fonkou Tambe

</sub>
</div>
