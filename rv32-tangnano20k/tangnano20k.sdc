create_clock -name clk27mhz_i -period 37.037 [get_ports {clk27mhz_i}]

// The soc runs on an rPLL output, whose clock Gowin's timing analyzer derives
// from the clock created above; check that its report lists that derived clock,
// as without it every soc path would go unanalyzed. nextpnr-himbaechel does not
// read this file: yosys/makefile hands it the soc clock frequency instead.

// rst_i and the UART pins are asynchronous to the soc clock and have no external timing budget.
// Uncomment to silence the unconstrained-I/O warnings once the core logic closes timing.
//set_false_path -from [get_ports {rst_i}]   -to [all_registers]
//set_false_path -from [get_ports {uart_rx}] -to [all_registers]
//set_false_path -from [all_registers]       -to [get_ports {uart_tx}]
