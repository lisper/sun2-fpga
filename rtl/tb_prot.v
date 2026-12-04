// Protection check test.  A small ROM (prot_rom_[hl].v) maps a page
// with every permission and writes to it, then maps it valid with no
// permissions and writes again, once as user data (moves, function
// code 1) and once as supervisor data.  The first write must reach
// the memory; the other two must end in a bus error and must not.
// Run with "./regress.sh prot".
`timescale 1ns/1ns
`include "top_ttl.v"
module tb();
   reg clk40;
   integer nb, nok, nw;
   top dut(.clk40(clk40));
   always begin #10 clk40 = 0; #10 clk40 = 1; end
   initial begin nb = 0; nok = 0; nw = 0; end
   always @(posedge dut.C100)
     begin
`ifdef prot_debug
	if (!dut.P_AS_n && {dut.m68010.a_l, 1'b0} == 24'h002000 && dut.m68010.fc_l != 3)
	  $display("%0t st=%d fc=%d as=%b dtack=%b berr=%b cs3=%b ens4=%b cs4=%b cs5=%b valid=%b prot=%b%b%b%b%b%b proterr_n=%b err_n=%b dis_n=%b type=%b%b",
		   $time, dut.m68010.st, dut.m68010.fc_l, !dut.P_AS_n, !dut.P_DTACK_n, !dut.P_BERR_n,
		   dut.sun2.C_S3, dut.sun2.EN_S4, dut.sun2.C_S4, dut.sun2.C_S5, dut.sun2.VALID,
		   dut.sun2.PROT5, dut.sun2.PROT4, dut.sun2.PROT3, dut.sun2.PROT2, dut.sun2.PROT1, dut.sun2.PROT0,
		   dut.sun2.PROTERR_n, dut.sun2.ERR_n, dut.sun2.DIS_n, dut.sun2.TYPE1, dut.sun2.TYPE0);
`endif
	if (dut.m68010.done && {dut.m68010.a_l, 1'b0} == 24'h002000 &&
	    dut.m68010.fc_l != 3 && !dut.m68010.rw_l)
	  begin
	     nb = nb + 1;
	     $display("PROT: write %0d fc=%0d bus error=%b, memory writes so far %0d",
		      nb, dut.m68010.fc_l, dut.m68010.be_l, nw);
	     if (dut.m68010.be_l == (nb != 1) && nw == 1) nok = nok + 1;
	     if (nb == 3)
	       begin
		  if (nok == 3) $display("PROT: PASS");
		  else $display("PROT: FAIL");
		  $finish;
	       end
	  end
     end
   always @(posedge dut.sun2.p2_bus.uram.clk)
     if (dut.sun2.p2_bus.uram.en && dut.sun2.p2_bus.uram.wr_en &&
	 dut.sun2.p2_bus.uram.addr < 23'h000800)
       nw = nw + 1;
   initial begin #400000; $display("PROT: FAIL, the writes did not happen (%0d)", nb); $finish; end
endmodule
