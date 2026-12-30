# NOMMU Linux on the Zulu A7

This directory is a [Buildroot](https://buildroot.org) external tree. It builds Linux
6.18.60, without MMU, for the FonTamSOC of [`rv32-zulua735`](..), whose ftpu core is
RV32IMA with no MMU. It also builds a uClibc-ng userland with BusyBox, of FLAT binaries,
on an ext2 root file system.

The kernel runs in machine mode. There is no firmware below it:
- [`apps/bootldr`](../apps/bootldr), in its resident mode, raises its end of memory to
  the end of the SDRAM, which `dev/sdram_sdr.sv` initializes by itself;
- it loads the kernel from the partition 3 of the SD card, in SPI mode;
- it copies the kernel to `0x21000`, the start of the SDRAM, with the device tree blob
  as its stack data;
- then it jumps to the kernel.

bootldr stays in the SRAM. A reboot, or holding BTN for 4 seconds, runs it again, and it
loads the kernel again.

## Contents

| Path | What |
|---|---|
| `configs/zulua735_defconfig` | The Buildroot configuration |
| `linux.config` | The configuration of the kernel, which has a single hart |
| `patches/linux/` | The kernel patch series |
| `patches/busybox/` | A fix of BusyBox's shell, whose `read` builtin would spin once the shell has run a trap |
| `dts/fontamsoc/` | The device tree: `zulua735.dts`, which includes `zulua735.dtsi` |
| `busybox.fragment` | Adds `hexdump` and `taskset` to BusyBox |
| `post-image.sh` | Formats the kernel for bootldr, and builds bootldr for it |
| `external.mk` | Installs the kernel as `vmlinux.bin`, and builds uClibc-ng with soft-float math, as the RISC-V port otherwise assumes an FPU |
| `override.mk` | Buildroot's package override file, as the defconfig sets: puts the images in `images/`, and includes the default `local.mk` |

The patch series is that of [`rv32-orangecrab0285/linux`](../../rv32-orangecrab0285/linux):
that of [`rv32-nexysa7100/linux`](../../rv32-nexysa7100/linux), plus the driver of the SD
card in SPI mode. It adds:
- the platform `ARCH_FONTAMSOC`: the timebase read from the CSR `0xcc0`, the idle `wfi`,
  which the ftpu executes only with interrupts enabled, the write-back of the data-cache
  before `fence.i`, and the start of the other harts by IPI;
- a driver for each device of the SoC:

| Device | Driver | Linux |
|---|---|---|
| Timer of the ftpu | `drivers/clocksource/timer-ftpu.c` | clocksource, sched_clock, clockevent per hart |
| Interrupt controller | `drivers/irqchip/irq-fontamsoc-irqctrl.c` | interrupts, IPIs, system reset |
| UART | `drivers/tty/serial/fontamsoc-serial.c` | `ttyS0`, console, earlycon |
| SD card, SPI mode | `drivers/block/fontamsoc-sdspi.c` | `sd0`, partitions `sd0p1`... |
| SPI flash | `drivers/spi/spi-fontamsoc.c` | `spi-nor`, `/dev/mtd0` (bitstream, read-only), `/dev/mtd1` |
| Default device | `drivers/misc/fontamsoc-dfltdev.c` | reports accesses to unmapped addresses |

The series also carries the driver of the SD card in SD mode,
`drivers/block/fontamsoc-sdsdio.c`, which `linux.config` leaves out. The drivers use
copies of the FonTamSOC drivers `hwdrvchar.h`, `hwdrvirqctrl.h`, `hwdrvsdsdio.h` and
`hwdrvsdspi.h`, unchanged, in `include/soc/fontamsoc/`.

## Building

From a Buildroot tree, ie: a clone of its branch `2026.08.x`, which this directory last
used 125 commits past `2026.08.1`:

```sh
make BR2_EXTERNAL=/path/to/rv32-zulua735/linux zulua735_defconfig
make
```

A Buildroot output holds the kernels of one board. In an output which built another
board, ie: [`rv32-orangecrab0285/linux`](../../rv32-orangecrab0285/linux), run
`make linux-dirclean linux-smp-dirclean` before the defconfig, so that the kernel is
configured and built again, and the multi-hart kernel of that board does not stay
behind; the rest, ie: the toolchain, is kept. Back to that board, run
`make linux-dirclean` alone before its defconfig: this tree has no `linux-smp`, whose
`dirclean` is then not a target. Otherwise, give each board its own output, with `O=`.

`post-image.sh` builds bootldr with the ftpu toolchain, which it expects at
`/opt/ftpu-toolchain/bin`. The images land in `images/` of this directory, where
`override.mk` puts them, and which git ignores:

| File | What |
|---|---|
| `vmlinux.bin` | The `Image` of the kernel, linked at `0x21000` |
| `vmlinux.bldr.bin` | The kernel as [`tools/mkBootldrDat.py`](../../tools/mkBootldrDat.py) formats it for bootldr |
| `bootldr.32.hex` | bootldr in its resident mode, with `zulua735.dtb` as its stack data, for `SRAM_INITFILE` |
| `zulua735.dtb` | The device tree |
| `rootfs.ext2` | The root file system |

## The bitstream and the SD card

1. Build the bitstream with `SRAM_INITFILE` set to `"../../../linux/images/bootldr.32.hex"`,
   as described in [Loading a program](../README.md#loading-a-program).
2. Make the image of the SD card with [`tools/mkMbrImg.sh`](../../tools/mkMbrImg.sh),
   which needs `genimage` and `mkdosfs`: an MBR whose partition 3 holds the kernel, and
   partition 4 the root file system. Partitions 1 and 2 are not used: the partition 1 is
   an empty FAT file system, the partition 2 a placeholder of one block. From this
   directory:

   ```sh
   ../../tools/mkMbrImg.sh -3 images/vmlinux.bldr.bin \
       -4 images/rootfs.ext2 images/sdcard.img
   ```

3. Write the image to the microSD card, whose partition table it replaces:

   ```sh
   dd if=images/sdcard.img of=/dev/sdX bs=1M conv=fsync
   ```

The console is the UART, at 115200 bauds. The kernel mounts `/dev/sd0p4` read-only;
BusyBox's init remounts it read-write, then gives a login prompt on the console: `root`,
without password.

## Limits

- **One hart.** The SoC of one hart, with its 128 KB of SRAM, takes 48.5 of the 50 block
  RAMs of the XC7A35T: the caches of a second hart do not fit.
- **The SRAM stays bootldr's.** Linux gets the 64 MiB of the SDRAM only, from `0x21000`.
- **A reboot is a warm boot of bootldr**, which loads the kernel again from the SD card.
  There is no power-off: `poweroff` halts.
