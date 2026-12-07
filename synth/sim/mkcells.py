#!/usr/bin/env python3
# mkcells.py - Gowin cell models that a netlist can be simulated with
#
#   mkcells.py yosys/share/gowin/cells_sim.v gowin_bsram_sim.v > out.v
#
# Yosys's library with two changes: IOBUF's input side is put right
# (it assigns to its own input instead of to O), and the empty SP and
# SPX9 black boxes are replaced by the models in gowin_bsram_sim.v.
import sys

s = open(sys.argv[1]).read()
a = "  assign IO = OEN ? 1'bz : I;\n  assign I = IO;\n"
if a in s:
    s = s.replace(a, "  assign IO = OEN ? 1'bz : I;\n  assign O = IO;\n")
for m in ("SP", "SPX9"):
    i = s.index("(* blackbox *)\nmodule %s (" % m)
    j = s.index("endmodule", i) + len("endmodule")
    s = s[:i] + s[j:]
sys.stdout.write(s + open(sys.argv[2]).read())
