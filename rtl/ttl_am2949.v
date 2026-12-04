// octal tri state bidirectional buffer
module ttl_am2949( inout A0,
		   inout A1,
		   inout A2,
		   inout A3,
		   inout A4,
		   inout A5,
		   inout A6,
		   inout A7,
		   inout B0,
		   inout B1,
		   inout B2,
		   inout B3,
		   inout B4,
		   inout B5,
		   inout B6,
		   inout B7,
		   input T_n,
		   input R_n);

   wire [7:0] a, b;
   assign a = { A7, A6, A5, A4, A3, A2, A1, A0 };
   assign b = { B7, B6, B5, B4, B3, B2, B1, B0 };
   
   assign B0 = ~T_n ? A0 : 1'bz;
   assign B1 = ~T_n ? A1 : 1'bz;
   assign B2 = ~T_n ? A2 : 1'bz;
   assign B3 = ~T_n ? A3 : 1'bz;
   assign B4 = ~T_n ? A4 : 1'bz;
   assign B5 = ~T_n ? A5 : 1'bz;
   assign B6 = ~T_n ? A6 : 1'bz;
   assign B7 = ~T_n ? A7 : 1'bz;

   // B to A.  The part takes a few ns to let go of the A pins after
   // R\ goes away (2 ns stands for that here).  The page map RAMs are
   // written through these buffers by the same strobe that enables
   // them, so with no turn-off time the order in which the write ends
   // and the bus is released is up to the simulator.  (This was not
   // behind any failure seen so far; it removes the race.)
   reg r_on = 0;
   always @(R_n)
     if (~R_n)
       r_on = 1'b1;
     else
       r_on <= #2 1'b0;

   assign A0 = r_on ? B0 : 1'bz;
   assign A1 = r_on ? B1 : 1'bz;
   assign A2 = r_on ? B2 : 1'bz;
   assign A3 = r_on ? B3 : 1'bz;
   assign A4 = r_on ? B4 : 1'bz;
   assign A5 = r_on ? B5 : 1'bz;
   assign A6 = r_on ? B6 : 1'bz;
   assign A7 = r_on ? B7 : 1'bz;

endmodule


