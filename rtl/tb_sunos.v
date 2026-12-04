// tb_sunos.v - boot SunOS on the TTL board model from the SCSI board
//
// The boot PROM finds the Multibus SCSI board (sc_core.v), boots the
// disk by itself (sd(0,0,0): boot block, /boot, /vmunix) and SunOS
// comes up on the serial console.  The console output goes to the log
// a line at a time and to `OUTFILE; the run ends at the single user
// shell's "# " prompt, on a double bus fault, or after MAXMS.
//
//   +define+scsi        (needed) the SCSI board, with a file as the disk
//   +define+scsi_sd     the disk is an SD card model behind sd_spi.v
//   +define+MAXMS=n     give up after n ms of simulated time
//   +define+SCREEN      (without novideo) write the frame buffer to
//                       screen.pbm every two seconds; the console is
//                       then the screen, and only MAXMS ends the run
//
// The disk image is regress_work/sunos_a.img; see regress.sh sunos.
`timescale 1ns/1ns

`ifdef MAXMS
`else
 `define MAXMS 120000
`endif
`ifdef OUTFILE
`else
 `ifdef scsi_sd
  `define OUTFILE "regress_work/sunos_sd.out"
 `else
  `define OUTFILE "regress_work/sunos.out"
 `endif
`endif

`include "top_ttl.v"

module tb();
   reg clk40;
   integer ninstr, nchar, f, ms, nrerun, ndvma, nirq2;
   reg [7:0] prev, prev2;
   reg [7:0] leds;
   reg 	     done;
   reg [8*200:1] line;
   integer 	 ll;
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

   // bus cycles run again after BERR with HALT, DVMA cycles, and
   // interrupts from the SCSI board
   always @(posedge dut.m68010.retry)
     nrerun = nrerun + 1;
   always @(negedge dut.sun2.XEN_n)
     ndvma = ndvma + 1;
   always @(negedge dut.sun2.P1_INT2_n)
     nirq2 = nirq2 + 1;

   // a character leaves the console transmitter
   always @(posedge dut.sun2.u806.cha.clk)
     if (dut.sun2.u806.cha.tbusy && dut.sun2.u806.cha.tcnt == 24'd0 &&
	 dut.sun2.u806.cha.tbits == 4'd1)
       begin
	  nchar = nchar + 1;
	  if (ch == 8'h0a)
	    begin
	       $display("CONSOLE: %0s", line);
	       $fwrite(f, "%0s\n", line);
	       line = 0;
	       ll = 0;
	    end
	  else if (ch >= 8'h20 && ch < 8'h7f && ll < 200)
	    begin
	       line = {line[8*199:1], ch};
	       ll = ll + 1;
	    end
	  // the shell prompt: "# " at the start of a line
	  if (ch == 8'h20 && prev == 8'h23 && prev2 == 8'h0a)
	    done = 1;
	  if (ch != 8'h0d && ch != 8'h00)
	    begin
	       prev2 = prev;
	       prev = ch;
	    end
       end

   always @(posedge dut.C100)
     if (dut.sun2.diag_reg !== leds)
       begin
	  leds = dut.sun2.diag_reg;
	  $display("SUNOS: leds %x at %0d instructions; %0t",
		   leds, ninstr, $time);
       end

   always @(posedge dut.m68010.c_halted)
     begin
	$display("SUNOS: FAIL, CPU halted (double bus fault) pc=%x; %0t",
		 dut.m68010.dbg_pc, $time);
	$display("CONSOLE: %0s", line);
	$fclose(f);
	#100 $finish;
     end

`ifdef ictrace
   // Bus cycles in the user context, MMU accesses and bus errors from
   // the time the kernel reaches icode() (`ictrace is its address).
   reg ict_on;
   integer ict_n;
   initial begin ict_on = 0; ict_n = 0; end
   always @(posedge dut.C100)
     begin
	if (dut.m68010.dbg_fetch && dut.m68010.dbg_pc == `ictrace)
	  ict_on = 1;
	if (ict_on && dut.m68010.done && ict_n < 40000 &&
	    (!dut.m68010.fc_l[2] || dut.m68010.be_l ||
	     dut.m68010.fc_l == 3'd3))
	  begin
	     ict_n = ict_n + 1;
	     $display("ICT: pc=%x fc=%d a=%x %s%s%s out=%x in=%x be=%b rr=%b valid=%b prot=%b%b%b%b%b%b cs4=%b cx=%b%b%b pmeg=%b%b%b%b%b%b%b%b; %0t",
		      dut.m68010.dbg_pc, dut.m68010.fc_l,
		      {dut.m68010.a_l, 1'b0}, dut.m68010.rw_l ? "R" : "W",
		      dut.m68010.uds_l ? "U" : "-", dut.m68010.lds_l ? "L" : "-",
		      dut.m68010.do_l, dut.m68010.dbus, dut.m68010.be_l,
		      dut.m68010.rr_l, dut.sun2.VALID,
		      dut.sun2.PROT5, dut.sun2.PROT4, dut.sun2.PROT3,
		      dut.sun2.PROT2, dut.sun2.PROT1, dut.sun2.PROT0,
		      !dut.sun2.C_S4_n,
		      dut.sun2.cx_a2, dut.sun2.cx_a1, dut.sun2.cx_a0,
		      dut.sun2.IA23, dut.sun2.IA22, dut.sun2.IA21,
		      dut.sun2.IA20, dut.sun2.IA19, dut.sun2.IA18,
		      dut.sun2.IA17, dut.sun2.IA16, $time);
	  end
     end
`endif

`ifdef dbg_halt
   // every clock around a rerun or a reset
   integer dbgn;
   initial dbgn = 0;
   always @(posedge dut.C100)
     if ($time > `dbg_halt && dbgn < 4000 &&
	 (!dut.sun2.XHALT_n || !dut.sun2.INIT_n || !dut.sun2.RREQ_n ||
	  dut.sun2.SYSB || dut.m68010.retry
`ifdef scsi
	  || dut.sun2.sc.d != 0
`endif
	  ))
       begin
	  dbgn = dbgn + 1;
	  $display("DBG %0t xhalt %b xberr %b rreq %b ren %b ben %b aen %b sysb %b sds %b as %b br %b bg %b back %b st %0d retry %b init %b dtack %b berr %b halt %b busy %b bpro %b q %b%b a %x cy %b",
		   $time, !dut.sun2.XHALT_n, !dut.sun2.XBERR_n,
		   !dut.sun2.RREQ_n, !dut.sun2.REN_n, !dut.sun2.BEN_n,
		   !dut.sun2.AEN_n, dut.sun2.SYSB, !dut.sun2.SDS_n,
		   !dut.P_AS_n, !dut.P_BR_n, !dut.P_BG_n, !dut.sun2.P_BACK_n,
		   dut.m68010.st, dut.m68010.retry, !dut.sun2.INIT_n,
		   !dut.P_DTACK_n, !dut.P_BERR_n, !dut.P_HALT_n,
		   !dut.sun2.P1_BUSY_n, !dut.sun2.P1_BPRO_n,
		   dut.sun2.u718.q1, dut.sun2.u718.q0, {dut.m68010.a_l, 1'b0},
		   dut.sun2.u211.cy256
`ifdef scsi
		   , " d ", dut.sun2.sc.d, " xreq ", !dut.sun2.XREQ_n,
		   " xen ", !dut.sun2.XEN_n, " xack ", !dut.sun2.P1_XACK_n,
		   " cs7 ", dut.sun2.C_S7, " mrwc ", !dut.sun2.P1_MRWC_n,
		   " cbrq ", !dut.sun2.P1_CBRQ_n
`endif
		   );
       end
`endif

   task stats;
      begin
	 $display("SUNOS: %0d ms, %0d instructions, %0d chars, pc=%x; %0d sectors read, %0d written, %0d DVMA cycles, %0d reruns, %0d SCSI interrupts",
		  ms, ninstr, nchar, dut.m68010.dbg_pc,
`ifdef scsi_sd
		  dut.sun2.sdcard.store.nrd, dut.sun2.sdcard.store.nwr,
`else
		  dut.sun2.scdisk.store.nrd, dut.sun2.scdisk.store.nwr,
`endif
		  ndvma, nrerun, nirq2);
      end
   endtask

   initial
     begin
	$timeformat(-9, 0, "ns", 7);
	ninstr = 0; nchar = 0; prev = 0; prev2 = 0; leds = 0; done = 0;
	nrerun = 0; ndvma = 0; nirq2 = 0;
	line = 0; ll = 0;
	f = $fopen(`OUTFILE, "w");
	ms = 0;
	while (ms < `MAXMS && !done)
	  begin
	     #1000000;
	     ms = ms + 1;
	     if (ms % 1000 == 0)
	       stats;
`ifdef SCREEN
	     // the frame buffer, to screen.pbm, every two seconds
	     if (ms % 2000 == 0)
	       dut.sun2.p2_bus.uvideo.dump;
`endif
	  end
	#2000000;
	if (ll != 0)
	  begin
	     $display("CONSOLE: %0s", line);
	     $fwrite(f, "%0s\n", line);
	  end
	$fclose(f);
	stats;
`ifdef SCREEN
	dut.sun2.p2_bus.uvideo.dump;
`endif
	if (done)
	  $display("SUNOS: PASS, shell prompt after %0d ms", ms);
	else
	  $display("SUNOS: FAIL, no shell prompt after %0d ms", ms);
	$finish;
     end

endmodule
