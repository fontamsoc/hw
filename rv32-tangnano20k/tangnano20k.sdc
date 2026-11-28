create_clock -name clk27mhz_i -period 37.037 [get_ports {clk27mhz_i}]

// The soc runs on an rPLL output, whose clock Gowin's timing analyzer derives
// from the clock created above; check that its report lists that derived clock,
// as without it every soc path would go unanalyzed. nextpnr-himbaechel does not
// read this file: yosys/makefile hands it the soc clock frequency instead.

// The pixel clock of the framebuffer and its serial clock come from a second
// rPLL; every path between them and the soc clock crosses a synchronizer or
// lib/fifo_fwft_async.sv, ie: they are asynchronous to it. Uncomment, with the
// names of the derived clocks which Gowin's report lists, to say so.
//set_clock_groups -asynchronous -group [get_clocks {<soc clock>}] -group [get_clocks {<pixel clock>} {<serial clock>}]

// rst_i and the UART pins are asynchronous to the soc clock and have no external timing budget.
// Uncomment to silence the unconstrained-I/O warnings once the core logic closes timing.
//set_false_path -from [get_ports {rst_i}]   -to [all_registers]
//set_false_path -from [get_ports {uart_rx}] -to [all_registers]
//set_false_path -from [all_registers]       -to [get_ports {uart_tx}]
