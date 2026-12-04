// tb_cpu.v - runs the boot PROM on the Verilog 68010 (../cpu)
//
//   iverilog -g2005 -Drtl_cpu -o tb_cpu.vvp tb_cpu.v && vvp tb_cpu.vvp
//   cver +define+rtl_cpu tb_cpu.v
//
//   +define+TRACE     print every instruction
//   +define+VCD       dump waves to sun2.vcd
//   +define+SCREEN    write the frame buffer to screen.pbm at the end
//   +define+MAXNS=n   stop after n ns (default 20 ms)
//   +define+NOBERR    ignore BERR, as m68010_cosim.v does
`timescale 1ns/1ns

`ifdef MAXNS
`else
 `define MAXNS 20000000
`endif

`include "top_ttl.v"

module tb();
   reg clk40;
   reg cpu_trace = 0;
   integer ninstr = 0;

   top dut(.clk40(clk40));

`ifdef NOBERR
   defparam dut.m68010.IGNORE_BERR = 1;
`endif

   always
     begin
	#10 clk40 = 0;
	#10 clk40 = 1;
     end

   always @(posedge dut.C100)
     if (dut.m68010.dbg_fetch)
       begin
	  ninstr = ninstr + 1;
`ifdef TRACE
	  $display("%06x %04x sr=%04x d0=%08x d1=%08x a0=%08x a7=%08x; %0t",
		   dut.m68010.dbg_pc[23:0], dut.m68010.dbg_ir,
		   dut.m68010.dbg_sr,
		   dut.m68010.core.R[0], dut.m68010.core.R[1],
		   dut.m68010.core.R[8], dut.m68010.core.R[15], $time);
`endif
       end

   always @(posedge dut.m68010.c_halted)
     begin
	$display("CPU HALTED (double bus fault) pc=%x; %0t",
		 dut.m68010.dbg_pc, $time);
	#100 $finish;
     end

   initial
     begin
	$timeformat(-9, 0, "ns", 7);
`ifdef VCD
	$dumpfile("sun2.vcd");
	$dumpvars(0, dut);
`endif
	#`MAXNS;
`ifdef SCREEN
	dut.sun2.p2_bus.uvideo.dump;		// screen.pbm
`endif
	$display("stop: %0d instructions, pc=%x leds=%x", ninstr,
		 dut.m68010.dbg_pc, dut.sun2.diag_reg);
	$finish;
     end

endmodule
