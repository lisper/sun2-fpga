//
// Am9513 system timing controller (U804)
//
// A register level model along the lines of the one in
// ../cpu/sim/sun2_dev.h, which is enough for the Sun-2 boot PROM and
// for SunOS: five 16 bit down counters clocked from the internal
// frequency scaler, the load, hold and mode registers reached through
// the data pointer, the arm/load/disarm/save commands, and outputs that
// toggle or go high at terminal count and can be set and cleared by
// command.
//
// Not modelled: 8 bit bus mode (the Sun always selects 16 bit mode),
// the gate and source inputs, counting up or in BCD, the alarm
// registers and comparators, and FOUT.
//
// CD_n is the chip's C/D\ pin: high for the command and status port,
// low for the data port.
//
// X2 is taken as the F1 clock; F2 to F5 are F1 divided by 16, 256,
// 4096 and 65536.
//
// +define+am9513_debug prints the writes.

module ttl_am9513 (inout [15:0] D,
		   input  CD_n,
		   input  CS_n,
		   input  RD_n,
		   input  WR_n,
		   input  X1,
		   input  X2,
		   input  FOUT,
		   input  SRC1,
		   input  SRC2,
		   input  SRC3,
		   input  SRC4,
		   input  SRC5,
		   input  SRC6,
		   input  GAT1,
		   input  GAT2,
		   input  GAT3,
		   input  GAT4,
		   input  GAT5,
		   output OUT1,
		   output OUT2,
		   output OUT3,
		   output OUT4,
		   output OUT5);

   wire        clk = X2;

   reg [15:0]  mode[1:5];
   reg [15:0]  load[1:5];
   reg [15:0]  hold[1:5];
   reg [15:0]  cnt[1:5];
   reg [5:1]   armed;
   reg [5:1]   out;
   reg [15:0]  mm;		// master mode
   reg [4:0]   dp;		// data pointer: element in 4:3, group in 2:0
   reg [15:0]  presc;		// frequency scaler

   assign OUT1 = out[1];
   assign OUT2 = out[2];
   assign OUT3 = out[3];
   assign OUT4 = out[4];
   assign OUT5 = out[5];

   wire [2:0]  grp = dp[2:0];
   wire [1:0]  elt = dp[4:3];
   wire        grp_ctr = (grp >= 3'd1 && grp <= 3'd5);

   // ---- bus side ----
   //
   // A write is taken at the end of the strobe, with the data that was
   // on the bus while it was low; a read moves the data pointer on at
   // the end of the strobe.  Both are passed to the counter clock as a
   // toggle, so the length of the strobe does not matter.

   reg [15:0]  din_l;
   always @(WR_n or CS_n or D)
     if (~WR_n & ~CS_n)
       din_l = D;

   reg [15:0]  wdata;
   reg 	       wcmd;
   reg 	       wtog, wtog_s;
   reg 	       rdat;
   reg 	       rtog, rtog_s;

   always @(posedge WR_n)
     if (~CS_n)
       begin
	  wdata <= din_l;
	  wcmd <= CD_n;
	  wtog <= ~wtog;
       end

   always @(posedge RD_n)
     if (~CS_n)
       begin
	  rdat <= ~CD_n;
	  rtog <= ~rtog;
       end

   reg [15:0]  rdata;
   always @(dp or mm or grp or elt or grp_ctr)
     begin
	rdata = 16'h0000;
	if (grp_ctr)
	  case (elt)
	    2'd0: rdata = mode[grp];
	    2'd1: rdata = load[grp];
	    default: rdata = hold[grp];
	  endcase
	else if (grp == 3'd7 && elt == 2'd2)
	  rdata = mm;
     end

   wire [15:0] status = {8'hff, 2'b00, out[5:1], 1'b0};
   wire        read = ~RD_n & ~CS_n;

   assign D = read ? (CD_n ? status : rdata) : 16'bz;

   // ---- counters ----

   integer     i;
   reg [3:0]   src;
   reg [15:0]  mask;
   reg [15:0]  c;
   reg [7:0]   cmd;
   reg [15:0]  m;		// mode of the counter being stepped

   initial
     begin
	for (i = 1; i <= 5; i = i + 1)
	  begin
	     mode[i] = 16'h0b00;
	     load[i] = 16'h0000;
	     hold[i] = 16'h0000;
	     cnt[i] = 16'h0000;
	  end
	armed = 5'b0;
	out = 5'b0;
	mm = 16'h0000;
	dp = 5'h00;
	presc = 16'h0000;
	wtog = 1'b0;
	wtog_s = 1'b0;
	rtog = 1'b0;
	rtog_s = 1'b0;
	wdata = 16'h0000;
	wcmd = 1'b0;
	rdat = 1'b0;
	din_l = 16'h0000;
     end

   // the element cycle within a counter group: mode, load, hold, then
   // the next group
   task next_dp;
      begin
	 if (grp_ctr)
	   begin
	      if (elt < 2'd2)
		dp[4:3] = elt + 2'd1;
	      else
		begin
		   dp[4:3] = 2'd0;
		   dp[2:0] = (grp == 3'd5) ? 3'd1 : grp + 3'd1;
		end
	   end
      end
   endtask

   always @(posedge clk)
     begin
	// count
	presc = presc + 16'd1;
	for (i = 1; i <= 5; i = i + 1)
	  if (armed[i])
	    begin
	       m = mode[i];
	       src = m[11:8];
	       if (src >= 4'd11)
		 begin
		    // F1 to F5: every 1, 16, 256, 4096, 65536 clocks
		    case (src)
		      4'd11: mask = 16'h0000;
		      4'd12: mask = 16'h000f;
		      4'd13: mask = 16'h00ff;
		      4'd14: mask = 16'h0fff;
		      default: mask = 16'hffff;
		    endcase
		    if ((presc & mask) == 16'h0000)
		      begin
			 c = cnt[i] - 16'd1;
			 if (c == 16'h0000)
			   begin
			      c = load[i];
			      case (m[2:0])
				3'd1: out[i] = 1'b1;	// high at terminal count
				3'd2: out[i] = ~out[i];	// toggled
				default: ;
			      endcase
			      if (~m[5])		// count once
				armed[i] = 1'b0;
			   end
			 cnt[i] = c;
		      end
		 end
	    end

	// a read of the data port has ended
	if (rtog != rtog_s)
	  begin
	     rtog_s = rtog;
	     if (rdat)
	       next_dp;
	  end

	// a write has ended
	if (wtog != wtog_s)
	  begin
	     wtog_s = wtog;
	     if (~wcmd)
	       begin
`ifdef am9513_debug
		  $display("am9513: data %x -> group %0d element %0d; %0t",
			   wdata, grp, elt, $time);
`endif
		  if (grp_ctr)
		    case (elt)
		      2'd0: mode[grp] = wdata;
		      2'd1: load[grp] = wdata;
		      default: hold[grp] = wdata;
		    endcase
		  else if (grp == 3'd7 && elt == 2'd2)
		    mm = wdata;
		  next_dp;
	       end
	     else
	       begin
		  cmd = wdata[7:0];
`ifdef am9513_debug
		  $display("am9513: command %x; %0t", cmd, $time);
`endif
		  case (cmd[7:5])
		    3'd0:			// load data pointer
		      dp = cmd[4:0];
		    3'd1:			// arm
		      armed = armed | cmd[4:0];
		    3'd2:			// load
		      for (i = 1; i <= 5; i = i + 1)
			if (cmd[i-1])
			  cnt[i] = load[i];
		    3'd3:			// load and arm
		      begin
			 for (i = 1; i <= 5; i = i + 1)
			   if (cmd[i-1])
			     cnt[i] = load[i];
			 armed = armed | cmd[4:0];
		      end
		    3'd4:			// disarm and save
		      begin
			 armed = armed & ~cmd[4:0];
			 for (i = 1; i <= 5; i = i + 1)
			   if (cmd[i-1])
			     hold[i] = cnt[i];
		      end
		    3'd5:			// save
		      for (i = 1; i <= 5; i = i + 1)
			if (cmd[i-1])
			  hold[i] = cnt[i];
		    3'd6:			// disarm
		      armed = armed & ~cmd[4:0];
		    default:
		      if (cmd[7:4] == 4'he && cmd[2:0] >= 3'd1 &&
			  cmd[2:0] <= 3'd5)
			out[cmd[2:0]] = cmd[3];	// set or clear an output
		      else if (cmd == 8'hff)	// master reset
			begin
			   for (i = 1; i <= 5; i = i + 1)
			     begin
				mode[i] = 16'h0b00;
				load[i] = 16'h0000;
				hold[i] = 16'h0000;
			     end
			   armed = 5'b0;
			   out = 5'b0;
			   mm = 16'h0000;
			end
		  endcase
	       end
	  end
     end

endmodule
