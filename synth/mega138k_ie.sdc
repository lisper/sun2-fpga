// the board's oscillator (taken to be 50 MHz) and the PHY's receive
// clock at 100 Mbit, the fastest it gets here
create_clock -name sys_clk -period 20 [get_ports {sys_clk}]
create_clock -name rgmii_rxc -period 40 [get_ports {rgmii_rxc}]
set_clock_groups -asynchronous -group [get_clocks {sys_clk}] -group [get_clocks {rgmii_rxc}]
