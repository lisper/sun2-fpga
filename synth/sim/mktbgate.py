#!/usr/bin/env python3
# mktbgate.py - ../i82586/tb_ie.v for the synthesized board
#
# The includes of the board's sources are replaced by the netlist and
# the cell models (build/gate_mie.v, build/cells.v), and the board is
# instantiated without parameters: they are fixed in the netlist.
import sys

s = open(sys.argv[1]).read()
i = s.index('`include "i82586_fifo.v"')
j = s.index('`include "mie.v"') + len('`include "mie.v"')
s = (s[:i] + '`include "build/gate_mie.v"\n`include "build/cells.v"\n'
     '`include "../i82586/rmii_phy_model.v"' + s[j:])
a = s[s.index("   mie #("):s.index("   dut(.clk(clk)")]
sys.stdout.write(s.replace(a, "   mie\n"))
