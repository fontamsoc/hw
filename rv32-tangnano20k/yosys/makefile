# SPDX-License-Identifier: GPL-2.0-only
# (c) William Fonkou Tambe

SHELL := /bin/bash

TOP ?= tangnano20k

FAMILY := GW2A-18C
DEVICE := GW2AR-LV18QN88C8/I7

CPU_COUNT ?= 1
XWORDBITSZ ?= 32
SRAM_KBSIZE ?= 32
SRAM_INITFILE ?= ../apps/ledbtn/ledbtn.${XWORDBITSZ}.hex

# Frequency in MHz of the soc clock, which the pll of ${TOP}.sv generates.
FREQ ?= 54

RETRY_COUNT ?= 10

.PHONY: all
all: ${TOP}.fs

# read_verilog -defer elaborates each module only with the parameters given by
# its instantiation, hence the hierarchy pass ahead of the latch check, which
# covers then the design as built rather than modules at default parameters;
# the default SDRAM_TARGET of dev/sdram_sdr.sv instantiates xilinx primitives,
# which hierarchy -check would otherwise fail to find among the gowin cells.
# The gowin cells are read first: synth_gowin would otherwise read them after
# that hierarchy pass, then elaborate again each module instantiating one,
# which fails for a module with parameters whose own submodules that pass
# already derived, ie: dev/fbuf/fbuf_hdmi.sv and its OSER10 primitives.
%.json: ../%.sv
	yosys -p "verilog_defines -DCPU_COUNT=${CPU_COUNT} -DXWORDBITSZ=${XWORDBITSZ} -DSRAM_KBSIZE=${SRAM_KBSIZE} -DSRAM_INITFILE=\"${SRAM_INITFILE}\"; \
		read_verilog -specify -lib +/gowin/cells_sim.v +/gowin/cells_xtra_gw2a.v; \
		read_verilog -defer -sv -I../../ $<; hierarchy -top ${TOP}; proc; select -assert-none t:\$$dlatch t:\$$dlatchsr t:\$$sr; synth_gowin -family gw2a -top ${TOP} -json $@" &>$*.synth.log
# nextpnr-himbaechel runs without --vopt ioreg_in_iob: the gowin_pack of
# oss-cad-suite 20261124 leaves unconfigured the input registers which that
# option packs into the iologic, so that they read 0, as every sdram read did;
# dev/sdram_sdr.sv samples the sdram read data on the falling edge instead,
# which its flops in the fabric make in time.
%_pnr.json: %.json ../%.cst
	$(info # Running nextpnr-himbaechel ...)
	@cntr=0; until \
		nextpnr-himbaechel -r --json $< --write $@ --device ${DEVICE} --vopt family=${FAMILY} --vopt cst=../${TOP}.cst --freq ${FREQ} &>$*.pnr.log; \
	do \
		fgrep 'ERROR: Max frequency' $*.pnr.log; \
		((cntr++)); [[ cntr -eq ${RETRY_COUNT} ]] && exit 1; \
	done; fgrep 'Max frequency' $*.pnr.log | fgrep PASS; test -f $@ # using `test` to workaround unexpected fail.
%.fs: %_pnr.json
	gowin_pack -d ${FAMILY} -o $@ $<

.PHONY: prog
prog: ${TOP}.fs
	# Writes the bitstream to the flash, from which the FPGA configures
	# itself at power-up; omitting -f loads it until power-off instead.
	openFPGALoader -b tangnano20k $< -f

.PHONY: clean
clean:
	rm -rf *.log *.fs *.json
