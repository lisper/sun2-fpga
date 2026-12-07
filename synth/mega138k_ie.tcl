# mega138k_ie.tcl - build the Ethernet self test for the Tang Mega 138K
# with Gowin's own tools:
#
#     gw_sh mega138k_ie.tcl        (or: make mega138k GOWIN=/path/to/IDE)
#
# The bit stream is impl/pnr/mega138k_ie.fs.
#
# NOT RUN YET: written without the tools at hand.  The device version
# (B or C) has to match the chip on the board: boards sold from July
# 2025 on have version C according to Sipeed.
set_device GW5AST-LV138PG484AC1/I0 -device_version B

add_file -type verilog mega138k_ie.v
add_file -type verilog ie_selftest.v
add_file -type verilog mdio_setup.v
add_file -type verilog mie_rgmii.v
add_file -type verilog ../i82586/i82586_rgmii.v
add_file -type verilog ../i82586/i82586_ctl.v
add_file -type verilog ../i82586/i82586_tx_mii.v
add_file -type verilog ../i82586/i82586_rx_mii.v
add_file -type verilog ../i82586/i82586_fifo.v
add_file -type cst mega138k_ie.cst
add_file -type sdc mega138k_ie.sdc

set_option -top_module mega138k_ie
set_option -include_path {../i82586}
set_option -verilog_std v2001
set_option -output_base_name mega138k_ie

run all
