## Created from: https://github.com/tambechristian/Zulu_A7/tree/master/SoC/vivado/RV32IMAC_ZuluA7/constraints
## (zulu_hdi.xdc, zulu_linux.xdc and zulu_original_ja.xdc); after each pin, its name in the
## package file of the xc7a35tcpg236, then after Sch= its port in those files, or for the flash,
## which they leave out, its net in the netlist of the Zulu A7 Fab B Rev 7.

## 12 MHz Clock Signal
set_property -dict { PACKAGE_PIN L17   IOSTANDARD LVCMOS33 } [get_ports { clk12mhz_i }]; #IO_L12P_T1_MRCC_14 Sch=clk_12m
create_clock -add -name clk12mhz_i -period 83.333 -waveform {0 41.667} [get_ports { clk12mhz_i }];

## RGB LED
set_property -dict { PACKAGE_PIN P17   IOSTANDARD LVCMOS33 } [get_ports { led_red_n }]; #IO_L13N_T2_MRCC_14 Sch=led0_r
set_property -dict { PACKAGE_PIN R18   IOSTANDARD LVCMOS33 } [get_ports { led_green_n }]; #IO_L14N_T2_SRCC_14 Sch=led0_g
set_property -dict { PACKAGE_PIN N17   IOSTANDARD LVCMOS33 } [get_ports { led_blue_n }]; #IO_L13P_T2_MRCC_14 Sch=led0_b

## Button
## The pad of BTN can float on the original board, as the Zulu A7's README says: it is
## pulled down, so that it reads low while BTN is not pressed.
#set_property -dict { PACKAGE_PIN N19   IOSTANDARD LVCMOS33 PULLDOWN TRUE } [get_ports { rst_i }]; #IO_L9N_T1_DQS_D13_14 Sch=btn

## UART
## The nets are named from the FT2232H: UART_FT_RXD is the input of channel B, which uart_tx drives.
set_property -dict { PACKAGE_PIN G19   IOSTANDARD LVCMOS33 } [get_ports { uart_tx }]; #IO_L4N_T0_D05_14 Sch=uart_ft_rxd
set_property -dict { PACKAGE_PIN K17   IOSTANDARD LVCMOS33 } [get_ports { uart_rx }]; #IO_L12N_T1_MRCC_14 Sch=uart_ft_txd

## Micro SD Connector
## Used in SPI mode by the SPI peripheral sdspi: the board wires CLK, CMD, DAT0 and DAT3
## only, which SPI mode uses as the clock, mosi, miso and the chip select. miso is pulled
## up, as the card drives it only while selected.
set_property -dict { PACKAGE_PIN U8    IOSTANDARD LVCMOS33 } [get_ports { sdspi_sclk_o }]; #IO_L14P_T2_SRCC_34 Sch=sd_clk
set_property -dict { PACKAGE_PIN U7    IOSTANDARD LVCMOS33 } [get_ports { sdspi_mosi_o }]; #IO_L19P_T3_34 Sch=sd_cmd
set_property -dict { PACKAGE_PIN C15   IOSTANDARD LVCMOS33 PULLUP TRUE } [get_ports { sdspi_miso_i }]; #IO_L11P_T1_SRCC_16 Sch=sd_dat0
set_property -dict { PACKAGE_PIN A16   IOSTANDARD LVCMOS33 } [get_ports { sdspi_cs_o }]; #IO_L12P_T1_MRCC_16 Sch=sd_dat3
## The device drives cs and mosi each from a register, and samples miso into
## a register, with no logic between that register and the pad: pack those
## registers in the I/O tiles, for short pad delays which placement does not
## change. The register driving sclk also feeds the logic of the device, hence
## cannot be packed.
set_property IOB TRUE [get_ports { sdspi_cs_o sdspi_mosi_o sdspi_miso_i }];

## Quad SPI Flash
## Used by the SPI peripheral spiflash, through single-bit commands, on the W25Q128JVSIQ of
## 16 MiB. Its clock is the configuration clock CCLK, which the top drives through STARTUPE2,
## hence no pin here; miso is pulled up, as the flash drives it only while selected.
set_property -dict { PACKAGE_PIN K19   IOSTANDARD LVCMOS33 } [get_ports { spiflash_cs_o }]; #IO_L6P_T0_FCS_B_14 Sch=FLASH-CS#
set_property -dict { PACKAGE_PIN D18   IOSTANDARD LVCMOS33 } [get_ports { spiflash_mosi_o }]; #IO_L1P_T0_D00_MOSI_14 Sch=FLASH-D00
set_property -dict { PACKAGE_PIN D19   IOSTANDARD LVCMOS33 PULLUP TRUE } [get_ports { spiflash_miso_i }]; #IO_L1N_T0_D01_DIN_14 Sch=FLASH-D01
set_property -dict { PACKAGE_PIN G18   IOSTANDARD LVCMOS33 } [get_ports { spiflash_wp_o }]; #IO_L2P_T0_D02_14 Sch=FLASH-D02
set_property -dict { PACKAGE_PIN F18   IOSTANDARD LVCMOS33 } [get_ports { spiflash_hold_o }]; #IO_L2N_T0_D03_14 Sch=FLASH-D03
## The device drives cs and mosi each from a register, and samples miso into
## a register, with no logic between that register and the pad: pack those
## registers in the I/O tiles, for short pad delays which placement does not
## change.
set_property IOB TRUE [get_ports { spiflash_cs_o spiflash_mosi_o spiflash_miso_i }];

## Channels
## channel[0:28] are CHAN0:CHAN28; channel[29] is CHAN-CLK.
#set_property -dict { PACKAGE_PIN B18   IOSTANDARD LVCMOS33 } [get_ports { channel[0] }]; #IO_L19P_T3_16 Sch=channel[0]
#set_property -dict { PACKAGE_PIN A18   IOSTANDARD LVCMOS33 } [get_ports { channel[1] }]; #IO_L19N_T3_VREF_16 Sch=channel[1]
#set_property -dict { PACKAGE_PIN B17   IOSTANDARD LVCMOS33 } [get_ports { channel[2] }]; #IO_L14N_T2_SRCC_16 Sch=channel[2]
#set_property -dict { PACKAGE_PIN A17   IOSTANDARD LVCMOS33 } [get_ports { channel[3] }]; #IO_L12N_T1_MRCC_16 Sch=channel[3]
#set_property -dict { PACKAGE_PIN C16   IOSTANDARD LVCMOS33 } [get_ports { channel[4] }]; #IO_L13P_T2_MRCC_16 Sch=channel[4]
#set_property -dict { PACKAGE_PIN D17   IOSTANDARD LVCMOS33 } [get_ports { channel[5] }]; #IO_0_14 Sch=channel[5]
#set_property -dict { PACKAGE_PIN H17   IOSTANDARD LVCMOS33 } [get_ports { channel[6] }]; #IO_L5P_T0_D06_14 Sch=channel[6]
#set_property -dict { PACKAGE_PIN G17   IOSTANDARD LVCMOS33 } [get_ports { channel[7] }]; #IO_L5N_T0_D07_14 Sch=channel[7]
#set_property -dict { PACKAGE_PIN J18   IOSTANDARD LVCMOS33 } [get_ports { channel[8] }]; #IO_L7N_T1_D10_14 Sch=channel[8]
#set_property -dict { PACKAGE_PIN J17   IOSTANDARD LVCMOS33 } [get_ports { channel[9] }]; #IO_L7P_T1_D09_14 Sch=channel[9]
#set_property -dict { PACKAGE_PIN J19   IOSTANDARD LVCMOS33 } [get_ports { channel[10] }]; #IO_L6N_T0_D08_VREF_14 Sch=channel[10]
#set_property -dict { PACKAGE_PIN K18   IOSTANDARD LVCMOS33 } [get_ports { channel[11] }]; #IO_L8N_T1_D12_14 Sch=channel[11]
#set_property -dict { PACKAGE_PIN E19   IOSTANDARD LVCMOS33 } [get_ports { channel[12] }]; #IO_L3N_T0_DQS_EMCCLK_14 Sch=channel[12]
set_property -dict { PACKAGE_PIN H19   IOSTANDARD LVCMOS33 PULLDOWN TRUE } [get_ports { rst_i }]; #IO_L4P_T0_D04_14 Sch=channel[13]
#set_property -dict { PACKAGE_PIN W17   IOSTANDARD LVCMOS33 } [get_ports { channel[14] }]; #IO_L20N_T3_A07_D23_14 Sch=channel[14]
#set_property -dict { PACKAGE_PIN V17   IOSTANDARD LVCMOS33 } [get_ports { channel[15] }]; #IO_L19N_T3_A09_D25_VREF_14 Sch=channel[15]
#set_property -dict { PACKAGE_PIN W16   IOSTANDARD LVCMOS33 } [get_ports { channel[16] }]; #IO_L20P_T3_A08_D24_14 Sch=channel[16]
#set_property -dict { PACKAGE_PIN U16   IOSTANDARD LVCMOS33 } [get_ports { channel[17] }]; #IO_L23N_T3_A02_D18_14 Sch=channel[17]
#set_property -dict { PACKAGE_PIN V16   IOSTANDARD LVCMOS33 } [get_ports { channel[18] }]; #IO_L19P_T3_A10_D26_14 Sch=channel[18]
#set_property -dict { PACKAGE_PIN W15   IOSTANDARD LVCMOS33 } [get_ports { channel[19] }]; #IO_L21N_T3_DQS_A06_D22_14 Sch=channel[19]
#set_property -dict { PACKAGE_PIN V15   IOSTANDARD LVCMOS33 } [get_ports { channel[20] }]; #IO_L21P_T3_DQS_14 Sch=channel[20]
#set_property -dict { PACKAGE_PIN U15   IOSTANDARD LVCMOS33 } [get_ports { channel[21] }]; #IO_L23P_T3_A03_D19_14 Sch=channel[21]
#set_property -dict { PACKAGE_PIN W14   IOSTANDARD LVCMOS33 } [get_ports { channel[22] }]; #IO_L22N_T3_A04_D20_14 Sch=channel[22]
#set_property -dict { PACKAGE_PIN V14   IOSTANDARD LVCMOS33 } [get_ports { channel[23] }]; #IO_L24N_T3_A00_D16_14 Sch=channel[23]
#set_property -dict { PACKAGE_PIN U14   IOSTANDARD LVCMOS33 } [get_ports { channel[24] }]; #IO_25_14 Sch=channel[24]
#set_property -dict { PACKAGE_PIN W13   IOSTANDARD LVCMOS33 } [get_ports { channel[25] }]; #IO_L22P_T3_A05_D21_14 Sch=channel[25]
#set_property -dict { PACKAGE_PIN V13   IOSTANDARD LVCMOS33 } [get_ports { channel[26] }]; #IO_L24P_T3_A01_D17_14 Sch=channel[26]
#set_property -dict { PACKAGE_PIN T18   IOSTANDARD LVCMOS33 } [get_ports { channel[27] }]; #IO_L17N_T2_A13_D29_14 Sch=channel[27]
#set_property -dict { PACKAGE_PIN T17   IOSTANDARD LVCMOS33 } [get_ports { channel[28] }]; #IO_L17P_T2_A14_D30_14 Sch=channel[28]
#set_property -dict { PACKAGE_PIN P18   IOSTANDARD LVCMOS33 } [get_ports { channel[29] }]; #IO_L14P_T2_SRCC_14 Sch=channel[29]

## Pmod Header JA
## Original HDI board only. R19 is I2C_SCL on no-Pmod Rev 4.
#set_property -dict { PACKAGE_PIN R19   IOSTANDARD LVCMOS33 } [get_ports { ja[4] }]; #IO_L10N_T1_D15_14 Sch=ja[4]
#set_property -dict { PACKAGE_PIN W19   IOSTANDARD LVCMOS33 } [get_ports { ja[5] }]; #IO_L16N_T2_A15_D31_14 Sch=ja[5]
#set_property -dict { PACKAGE_PIN V19   IOSTANDARD LVCMOS33 } [get_ports { ja[6] }]; #IO_L15N_T2_DQS_DOUT_CSO_B_14 Sch=ja[6]
#set_property -dict { PACKAGE_PIN U17   IOSTANDARD LVCMOS33 } [get_ports { ja[7] }]; #IO_L18P_T2_A12_D28_14 Sch=ja[7]

## SDRAM -- 64 MiB, 16-bit data bus (Alliance Memory AS4C32M16SB-7TCN).
## The drive and the slew rates are those of zulu_hdi.xdc: 8 mA, slow, and fast for the clock.
set_property -dict { PACKAGE_PIN M1    IOSTANDARD LVCMOS33 DRIVE 8 SLEW FAST } [get_ports { sdram_clk_o }]; #IO_L9N_T1_DQS_AD7N_35 Sch=sdram_clk
set_property -dict { PACKAGE_PIN M2    IOSTANDARD LVCMOS33 DRIVE 8 SLEW SLOW } [get_ports { sdram_cke_o }]; #IO_L9P_T1_DQS_AD7P_35 Sch=sdram_cke
set_property -dict { PACKAGE_PIN W2    IOSTANDARD LVCMOS33 DRIVE 8 SLEW SLOW } [get_ports { sdram_cs_o }]; #IO_L5N_T0_34 Sch=sdram_cs_n
set_property -dict { PACKAGE_PIN V3    IOSTANDARD LVCMOS33 DRIVE 8 SLEW SLOW } [get_ports { sdram_ras_o }]; #IO_L6P_T0_34 Sch=sdram_ras_n
set_property -dict { PACKAGE_PIN W3    IOSTANDARD LVCMOS33 DRIVE 8 SLEW SLOW } [get_ports { sdram_cas_o }]; #IO_L6N_T0_VREF_34 Sch=sdram_cas_n
set_property -dict { PACKAGE_PIN V4    IOSTANDARD LVCMOS33 DRIVE 8 SLEW SLOW } [get_ports { sdram_we_o }]; #IO_L11N_T1_SRCC_34 Sch=sdram_we_n
set_property -dict { PACKAGE_PIN W4    IOSTANDARD LVCMOS33 DRIVE 8 SLEW SLOW } [get_ports { sdram_dqm_o[0] }]; #IO_L12N_T1_MRCC_34 Sch=sdram_dqm[0]
set_property -dict { PACKAGE_PIN L2    IOSTANDARD LVCMOS33 DRIVE 8 SLEW SLOW } [get_ports { sdram_dqm_o[1] }]; #IO_L5N_T0_AD13N_35 Sch=sdram_dqm[1]
set_property -dict { PACKAGE_PIN V2    IOSTANDARD LVCMOS33 DRIVE 8 SLEW SLOW } [get_ports { sdram_ba_o[0] }]; #IO_L5P_T0_34 Sch=sdram_ba[0]
set_property -dict { PACKAGE_PIN U1    IOSTANDARD LVCMOS33 DRIVE 8 SLEW SLOW } [get_ports { sdram_ba_o[1] }]; #IO_L3N_T0_DQS_34 Sch=sdram_ba[1]
set_property -dict { PACKAGE_PIN U2    IOSTANDARD LVCMOS33 DRIVE 8 SLEW SLOW } [get_ports { sdram_addr_o[0] }]; #IO_L9N_T1_DQS_34 Sch=sdram_addr[0]
set_property -dict { PACKAGE_PIN T3    IOSTANDARD LVCMOS33 DRIVE 8 SLEW SLOW } [get_ports { sdram_addr_o[1] }]; #IO_L2N_T0_34 Sch=sdram_addr[1]
set_property -dict { PACKAGE_PIN T2    IOSTANDARD LVCMOS33 DRIVE 8 SLEW SLOW } [get_ports { sdram_addr_o[2] }]; #IO_L1N_T0_34 Sch=sdram_addr[2]
set_property -dict { PACKAGE_PIN T1    IOSTANDARD LVCMOS33 DRIVE 8 SLEW SLOW } [get_ports { sdram_addr_o[3] }]; #IO_L3P_T0_DQS_34 Sch=sdram_addr[3]
set_property -dict { PACKAGE_PIN R3    IOSTANDARD LVCMOS33 DRIVE 8 SLEW SLOW } [get_ports { sdram_addr_o[4] }]; #IO_L2P_T0_34 Sch=sdram_addr[4]
set_property -dict { PACKAGE_PIN R2    IOSTANDARD LVCMOS33 DRIVE 8 SLEW SLOW } [get_ports { sdram_addr_o[5] }]; #IO_L1P_T0_34 Sch=sdram_addr[5]
set_property -dict { PACKAGE_PIN P3    IOSTANDARD LVCMOS33 DRIVE 8 SLEW SLOW } [get_ports { sdram_addr_o[6] }]; #IO_L12N_T1_MRCC_35 Sch=sdram_addr[6]
set_property -dict { PACKAGE_PIN P1    IOSTANDARD LVCMOS33 DRIVE 8 SLEW SLOW } [get_ports { sdram_addr_o[7] }]; #IO_L19N_T3_VREF_35 Sch=sdram_addr[7]
set_property -dict { PACKAGE_PIN N3    IOSTANDARD LVCMOS33 DRIVE 8 SLEW SLOW } [get_ports { sdram_addr_o[8] }]; #IO_L12P_T1_MRCC_35 Sch=sdram_addr[8]
set_property -dict { PACKAGE_PIN N2    IOSTANDARD LVCMOS33 DRIVE 8 SLEW SLOW } [get_ports { sdram_addr_o[9] }]; #IO_L10P_T1_AD15P_35 Sch=sdram_addr[9]
set_property -dict { PACKAGE_PIN U3    IOSTANDARD LVCMOS33 DRIVE 8 SLEW SLOW } [get_ports { sdram_addr_o[10] }]; #IO_L9P_T1_DQS_34 Sch=sdram_addr[10]
set_property -dict { PACKAGE_PIN N1    IOSTANDARD LVCMOS33 DRIVE 8 SLEW SLOW } [get_ports { sdram_addr_o[11] }]; #IO_L10N_T1_AD15N_35 Sch=sdram_addr[11]
set_property -dict { PACKAGE_PIN M3    IOSTANDARD LVCMOS33 DRIVE 8 SLEW SLOW } [get_ports { sdram_addr_o[12] }]; #IO_L8N_T1_AD14N_35 Sch=sdram_addr[12]
set_property -dict { PACKAGE_PIN V8    IOSTANDARD LVCMOS33 DRIVE 8 SLEW SLOW } [get_ports { sdram_data_io[0] }]; #IO_L14N_T2_SRCC_34 Sch=sdram_dq[0]
set_property -dict { PACKAGE_PIN V7    IOSTANDARD LVCMOS33 DRIVE 8 SLEW SLOW } [get_ports { sdram_data_io[1] }]; #IO_L19N_T3_VREF_34 Sch=sdram_dq[1]
set_property -dict { PACKAGE_PIN W7    IOSTANDARD LVCMOS33 DRIVE 8 SLEW SLOW } [get_ports { sdram_data_io[2] }]; #IO_L13P_T2_MRCC_34 Sch=sdram_dq[2]
set_property -dict { PACKAGE_PIN W6    IOSTANDARD LVCMOS33 DRIVE 8 SLEW SLOW } [get_ports { sdram_data_io[3] }]; #IO_L13N_T2_MRCC_34 Sch=sdram_dq[3]
set_property -dict { PACKAGE_PIN U5    IOSTANDARD LVCMOS33 DRIVE 8 SLEW SLOW } [get_ports { sdram_data_io[4] }]; #IO_L16P_T2_34 Sch=sdram_dq[4]
set_property -dict { PACKAGE_PIN W5    IOSTANDARD LVCMOS33 DRIVE 8 SLEW SLOW } [get_ports { sdram_data_io[5] }]; #IO_L12P_T1_MRCC_34 Sch=sdram_dq[5]
set_property -dict { PACKAGE_PIN V5    IOSTANDARD LVCMOS33 DRIVE 8 SLEW SLOW } [get_ports { sdram_data_io[6] }]; #IO_L16N_T2_34 Sch=sdram_dq[6]
set_property -dict { PACKAGE_PIN U4    IOSTANDARD LVCMOS33 DRIVE 8 SLEW SLOW } [get_ports { sdram_data_io[7] }]; #IO_L11P_T1_SRCC_34 Sch=sdram_dq[7]
set_property -dict { PACKAGE_PIN L1    IOSTANDARD LVCMOS33 DRIVE 8 SLEW SLOW } [get_ports { sdram_data_io[8] }]; #IO_L6N_T0_VREF_35 Sch=sdram_dq[8]
set_property -dict { PACKAGE_PIN K3    IOSTANDARD LVCMOS33 DRIVE 8 SLEW SLOW } [get_ports { sdram_data_io[9] }]; #IO_L7N_T1_AD6N_35 Sch=sdram_dq[9]
set_property -dict { PACKAGE_PIN K2    IOSTANDARD LVCMOS33 DRIVE 8 SLEW SLOW } [get_ports { sdram_data_io[10] }]; #IO_L5P_T0_AD13P_35 Sch=sdram_dq[10]
set_property -dict { PACKAGE_PIN J1    IOSTANDARD LVCMOS33 DRIVE 8 SLEW SLOW } [get_ports { sdram_data_io[11] }]; #IO_L3N_T0_DQS_AD5N_35 Sch=sdram_dq[11]
set_property -dict { PACKAGE_PIN J3    IOSTANDARD LVCMOS33 DRIVE 8 SLEW SLOW } [get_ports { sdram_data_io[12] }]; #IO_L7P_T1_AD6P_35 Sch=sdram_dq[12]
set_property -dict { PACKAGE_PIN H1    IOSTANDARD LVCMOS33 DRIVE 8 SLEW SLOW } [get_ports { sdram_data_io[13] }]; #IO_L3P_T0_DQS_AD5P_35 Sch=sdram_dq[13]
set_property -dict { PACKAGE_PIN A14   IOSTANDARD LVCMOS33 DRIVE 8 SLEW SLOW } [get_ports { sdram_data_io[14] }]; #IO_L6P_T0_16 Sch=sdram_dq[14]
set_property -dict { PACKAGE_PIN A15   IOSTANDARD LVCMOS33 DRIVE 8 SLEW SLOW } [get_ports { sdram_data_io[15] }]; #IO_L6N_T0_VREF_16 Sch=sdram_dq[15]
## The device drives each pin from a register, and samples each input into a
## register, with no logic between that register and the pad: pack those
## registers in the I/O tiles, for short pad delays which placement does not
## change. The clock of the chip comes from the ddr register of its pad, and CS#
## is low for every command, a constant which no register drives.
set_property IOB TRUE [get_ports { sdram_cke_o sdram_ras_o sdram_cas_o sdram_we_o sdram_dqm_o[*] sdram_ba_o[*] sdram_addr_o[*] sdram_data_io[*] }];

## Timing of the pads of the sdram chip at 96 MHz. The device launches its pins
## on the rising edge of the clock of the soc, and forwards the clock of the
## chip, inverted, from the ddr register of its pad, which clk96mhzph_w clocks:
## the chip clock lags the clock of the soc by the phase which zulua735.sv
## gives the PLL plus 180 degrees, and the chip latches each command at the
## edge which follows its launch. The read data is sampled CAS latency 2 plus
## SDRAM_READ_DELAY 1 clockcycles after the launch of the READ command: the
## chip launches beat 0 at the chip edge which follows the one latching the
## command, hence the multicycle of 2, whose default hold check is that of the
## sampling edge of the beat against the beat which follows it; a -hold option
## would move that check a period back, hence Vivado's warning XDCH-1 of its
## absence is expected.
## The values are those of the -7 grade (Table 16 of the datasheet, Rev 1.2),
## referenced to the clock at the pin of the chip, plus the board: the copper
## of the 39 nets is 0.060 to 0.193 ns long, by the exploratory constraints of
## the Zulu A7, bounded here by 0 to 0.5 ns as they bound it; and their reserve
## of 1 ns, as the datasheet assumes edges of 1 ns (note 10) and a 30 pF load,
## while the pins switch with a slow slew rate into a single chip.
set sdram_tac     6.0;   # access time from the clock, at CAS latency 2
set sdram_toh     2.5;   # data output hold time
set sdram_tis     1.5;   # input setup time
set sdram_tih     0.8;   # input hold time
set sdram_brd_min 0.0;   # board delay of a net, min
set sdram_brd_max 0.5;   # board delay of a net, max
set sdram_reserve 1.0;   # slew, threshold and load effects
create_generated_clock -name sdram_clk -divide_by 1 -invert \
	-source [get_pins -filter {REF_PIN_NAME == C} -of_objects [get_cells -hierarchical -filter {REF_NAME == ODDR}]] \
	[get_ports { sdram_clk_o }];
set sdram_outputs [get_ports { sdram_cke_o sdram_cs_o sdram_ras_o sdram_cas_o sdram_we_o sdram_dqm_o[*] sdram_ba_o[*] sdram_addr_o[*] sdram_data_io[*] }];
set_output_delay -clock sdram_clk -max [expr {$sdram_tis + $sdram_reserve + $sdram_brd_max - $sdram_brd_min}] $sdram_outputs;
set_output_delay -clock sdram_clk -min [expr {-$sdram_tih - $sdram_reserve + $sdram_brd_min - $sdram_brd_max}] $sdram_outputs;
set_input_delay -clock sdram_clk -max [expr {$sdram_tac + $sdram_reserve + 2*$sdram_brd_max}] [get_ports { sdram_data_io[*] }];
set_input_delay -clock sdram_clk -min [expr {$sdram_toh + 2*$sdram_brd_min}] [get_ports { sdram_data_io[*] }];
set_multicycle_path -setup 2 -from [get_clocks sdram_clk] -to [get_clocks -of_objects [get_pins pll/mmcme2_adv_inst/CLKOUT0]];
## The tristate controls of the data pads have no hold to keep: the pads start
## driving after an edge at which the chip latches no data, and stop driving
## after the edge which latches the last beat of a write, leaving the bus, which
## nothing pulls, at the level of that beat for far longer than tIH; the chip
## drives the bus only clockcycles later, which the device insures.
set_false_path -hold -through [get_pins -filter {REF_PIN_NAME == T} -of_objects [get_cells -hierarchical -filter {REF_NAME == OBUFT}]];

set_property CFGBVS VCCO [current_design]
set_property CONFIG_VOLTAGE 3.3 [current_design]

set_property BITSTREAM.GENERAL.COMPRESS TRUE [current_design];
set_property BITSTREAM.CONFIG.CONFIGRATE 33 [current_design];
set_property CONFIG_MODE SPIx4 [current_design];
## As zulu_hdi.xdc sets it.
set_property BITSTREAM.CONFIG.UNUSEDPIN PULLNONE [current_design];
