# SPDX-License-Identifier: GPL-2.0-only
# (c) William Fonkou Tambe

#*****************************************************************************
# ucsr.S
#-----------------------------------------------------------------------------
#
# Exercise the CSR instructions of U-mode. Those that its privilege allows
# must complete: the reads of the counters and of the clock frequency, and the
# accesses of fcsr and vxsat, which are probed for first as they exist only
# when the FPU and P are built in. Every other one must trap
# illegal-instruction, as must mret, sret and wfi.
#
# mstatus, mie and mip are decoded without the privilege field of the address,
# hence U-mode reaches them through 0x000, 0x004 and 0x044: writing those must
# modify none of them, which is checked back in M-mode; whether such a write
# traps is left unchecked, as for any CSR which does not exist.
#
# Cases from 2 to 19 must complete, cases from 20 to 29 may trap, cases from
# 30 to 40 must trap illegal-instruction, and cases from 41 are the checks
# made back in M-mode, which must complete; the handler skips the instruction
# of a case that traps where it may. A wfi which does not trap halts until an
# interrupt is pending, hence the machine timer is armed far ahead beforehand,
# and the handler fails its interrupt rather than the test hanging. An mret
# or sret which does not trap goes to mepc, ie: back over code already run,
# where a guard fails it rather than the test looping.
#

#include "riscv_test.h"
#include "test_macros.h"

RVTEST_RV32M
RVTEST_CODE_BEGIN

  # Probe fflags and vxsat; s2 and s3 are non-null when they exist.
  li a1, 0x1f
  csrw 0x001, a1
  csrr s2, 0x001
  csrw 0x001, x0
  li a1, 1
  csrw 0x009, a1
  csrr s3, 0x009
  csrw 0x009, x0

  # Arm the machine timer 0x10000 clockcycles ahead, its interrupt being the
  # only one enabled; nothing is delegated, the software-writable pending bits
  # are cleared, and s4 holds what mip then reads.
  csrw mideleg, x0
  csrw mie, x0
1:
  csrr a2, cycleh
  csrr a1, cycle
  csrr a3, cycleh
  bne a2, a3, 1b
  li a4, 0x10000
  add a4, a1, a4
  sltu a5, a4, a1
  add a2, a2, a5
  li a5, -1
  csrw 0x34d, a5
  csrw 0x35d, a2
  csrw 0x34d, a4
  csrw mip, x0
  csrr s4, mip
  li a1, (1 << IRQ_M_TIMER)
  csrw mie, a1

  # Enter U-mode, with the eret guards null.
  li s5, 0
  li s6, 0
  li a1, MSTATUS_MPP
  csrc mstatus, a1
  la a1, 1f
  csrw mepc, a1
  mret
1:

  # The counters and the clock frequency read without trapping.
  TEST_CASE( 2, x0, 0, csrrc  x0, cycle,    x0)
  TEST_CASE( 3, x0, 0, csrrs  x0, cycle,    x0)
  TEST_CASE( 4, x0, 0, csrrci x0, cycle,    0)
  TEST_CASE( 5, x0, 0, csrrsi x0, cycle,    0)
  TEST_CASE( 6, x0, 0, csrrs  x0, time,     x0)
  TEST_CASE( 7, x0, 0, csrrs  x0, instret,  x0)
  TEST_CASE( 8, x0, 0, csrrs  x0, cycleh,   x0)
  TEST_CASE( 9, x0, 0, csrrs  x0, timeh,    x0)
  TEST_CASE(10, x0, 0, csrrs  x0, instreth, x0)
  TEST_CASE(11, a0, 1, csrr a0, 0xcc0; snez a0, a0)
  TEST_CASE(12, a0, 1, csrr a1, instret; csrr a2, instret; sltu a0, a1, a2)

  # fcsr, as csrwrsel.S does it from M-mode.
  beqz s2, 1f
  TEST_CASE(13, a0, 0x55, li a1, 0x55; csrw 0x003, a1; csrr a0, 0x003)
  TEST_CASE(14, a0, 0x15, csrr a0, 0x001)
  TEST_CASE(15, a0, 0x02, csrr a0, 0x002)
  TEST_CASE(16, a0, 0x6a, li a1, 0x0a; csrw 0x001, a1; \
                          li a1, 0x03; csrw 0x002, a1; csrr a0, 0x003)
  csrw 0x003, x0
1:

  # vxsat.
  beqz s3, 1f
  TEST_CASE(17, a0, 1, li a1, 1; csrw 0x009, a1; csrr a0, 0x009)
  TEST_CASE(18, a0, 0, csrw 0x009, x0; csrr a0, 0x009)
1:

  # The writes which would reach mstatus, mie and mip, checked back in M-mode;
  # mie is cleared before it is set, so that a write which reached it would
  # leave the timer interrupt enabled.
  li a1, -1
  TEST_CASE(20, x0, 0, csrs 0x000, a1)
  TEST_CASE(21, x0, 0, csrc 0x004, a1)
  TEST_CASE(22, x0, 0, csrw 0x004, a1)
  TEST_CASE(23, x0, 0, csrs 0x044, a1)

  # The CSRs of S-mode and M-mode, including 0x204, which reaches mie from
  # M-mode, and the writes to read-only CSRs trap; a0 keeps 255.
  TEST_CASE(30, a0, 255, li a0, 255; csrr a0, sstatus)
  TEST_CASE(31, a0, 255, li a0, 255; csrr a0, mstatus)
  TEST_CASE(32, a0, 255, li a0, 255; csrr a0, mhartid)
  TEST_CASE(33, a0, 255, li a0, 255; csrr a0, 0x204)
  TEST_CASE(34, a0, 255, li a0, 255; csrrw a0, mscratch, x0)
  TEST_CASE(35, a0, 255, li a0, 255; csrrw a0, cycle, x0)
  TEST_CASE(36, a0, 255, li a0, 255; csrrsi a0, instret, 1)
  TEST_CASE(37, a0, 255, li a0, 255; csrrs a0, 0xcc0, a0)

  # mret and sret trap, each guarded against running twice.
  TEST_CASE(38, x0, 0, bnez s5, fail; li s5, 1; mret)
  TEST_CASE(39, x0, 0, bnez s6, fail; li s6, 1; sret)

  # wfi traps, and its trap returns to M-mode at check.
  li TESTNUM, 40
  wfi
  j fail

check:
  TEST_CASE(41, a0, (1 << IRQ_M_TIMER), csrr a0, mie)
  TEST_CASE(42, a0, 0, csrr a0, mip; xor a0, a0, s4)
  TEST_CASE(43, a0, 0, csrr a0, mstatus; \
                       li a1, MSTATUS_SIE | MSTATUS_SPIE | MSTATUS_SPP | \
                              MSTATUS_MPRV | MSTATUS_SUM | MSTATUS_MXR; \
                       and a0, a0, a1)

  # Disarm the machine timer, and leave fcsr and vxsat null.
  csrw mie, x0
  li a1, -1
  csrw 0x34d, a1
  csrw 0x35d, a1
  csrw 0x003, x0
  csrw 0x009, x0

  TEST_PASSFAIL

  .align 2
mtvec_handler:
  csrr t0, mcause
  bltz t0, fail # No interrupt is expected.
  li t1, 20
  bltu TESTNUM, t1, fail
  li t1, 30
  bltu TESTNUM, t1, 1f
  li t1, CAUSE_ILLEGAL_INSTRUCTION
  bne t0, t1, fail
  li t1, 40
  beq TESTNUM, t1, check
  bgtu TESTNUM, t1, fail
1:
  csrr t0, mepc
  addi t0, t0, 4
  csrw mepc, t0
  mret

RVTEST_CODE_END

  .data
RVTEST_DATA_BEGIN

  TEST_DATA

RVTEST_DATA_END
