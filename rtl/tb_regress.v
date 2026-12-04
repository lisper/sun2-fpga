// tb_regress.v - regression test for the TTL board model
//
// Runs the boot PROM on the Verilog 68010 until the monitor prints its
// ">" prompt on the console SCC, and writes what was sent to a file
// (regress_serial.out unless one of the OUT_ defines is given).  regress.sh builds and runs this and compares the
// output with regress_serial.golden.
//
//   +define+MAXMS=n   give up after n ms of simulated time (default 6000)
`timescale 1ns/1ns

`ifdef MAXMS
`else
 `define MAXMS 6000
`endif

// One output file per simulator, so that regress.sh can run them side
// by side.
`ifdef OUT_CVER
 `define OUTFILE "regress_work/serial.cver.out"
`else
 `ifdef OUT_IVERILOG
  `define OUTFILE "regress_work/serial.iverilog.out"
 `else
  `ifdef OUT_VERILATOR
   `define OUTFILE "regress_work/serial.verilator.out"
  `else
   `define OUTFILE "regress_serial.out"
  `endif
 `endif
`endif

`include "top_ttl.v"

module tb();
   reg clk40;
   integer ninstr;
   integer nchar;
   integer f;
   integer ms;
   reg [7:0] prev;
   reg [7:0] leds;
   reg 	     prompt;
   wire [7:0] ch = {1'b0, dut.sun2.u806.cha.tchar[6:0]};

   top dut(.clk40(clk40));

   always
     begin
	#10 clk40 = 0;
	#10 clk40 = 1;
     end

   always @(posedge dut.C100)
     if (dut.m68010.dbg_fetch)
       ninstr = ninstr + 1;

   // a character leaves the console transmitter
   always @(posedge dut.sun2.u806.cha.clk)
     if (dut.sun2.u806.cha.tbusy && dut.sun2.u806.cha.tcnt == 24'd0 &&
	 dut.sun2.u806.cha.tbits == 4'd1)
       begin
	  if (ch != 8'h0d && ch != 8'h00)
	    $fwrite(f, "%c", ch);
	  nchar = nchar + 1;
	  if (ch == 8'h3e && prev == 8'h0a)
	    prompt = 1;
	  if (ch != 8'h0d)
	    prev = ch;
       end

   always @(posedge dut.C100)
     if (dut.sun2.diag_reg !== leds)
       begin
	  leds = dut.sun2.diag_reg;
	  $display("REGRESS: leds %x at %0d instructions; %0t",
		   leds, ninstr, $time);
       end

   always @(posedge dut.m68010.c_halted)
     begin
	$display("REGRESS: FAIL, CPU halted (double bus fault) pc=%x; %0t",
		 dut.m68010.dbg_pc, $time);
	$fclose(f);
	#100 $finish;
     end

   initial
     begin
	$timeformat(-9, 0, "ns", 7);
	ninstr = 0;
	nchar = 0;
	prev = 0;
	leds = 0;
	prompt = 0;
	f = $fopen(`OUTFILE, "w");
	ms = 0;
	while (ms < `MAXMS && !prompt)
	  begin
	     #1000000;
	     ms = ms + 1;
	  end
	// let the transmitter go quiet
	#2000000;
	$fwrite(f, "\n");
	$fclose(f);
	if (prompt)
	  $display("REGRESS: prompt after %0d instructions, %0d chars, %0d ms",
		   ninstr, nchar, ms);
	else
	  $display("REGRESS: FAIL, no prompt after %0d ms; %0d instructions, %0d chars, pc=%x leds=%x",
		   ms, ninstr, nchar, dut.m68010.dbg_pc, dut.sun2.diag_reg);
	$finish;
     end

endmodule
