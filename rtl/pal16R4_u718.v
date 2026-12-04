// PAL16R4             u718                     arb
// Rev 1.2             Jul  6 1984              JM
// 120 CPU P1 Bus (Multibus) Arbiter
// Sun Microsystems Inc                  Mt View, CA

module pal16R4_u718(input D0,
		     input D1,
		     input D2,
		     input D3,
		     input D4,
		     input D5,
		     input D6,
		     input D7,
		     output O0_n,
		     inout  O1_n,
		     output Q0_n,
		     output Q1_n,
		     output Q2_n,
		     output Q3_n,
		     inout  O2_n,
		     output O3_n,
		    input CLK,
		    input OE_n);

   wire clk, p1bprn, p1init, sysb, test;
   wire p1bpro, p1busy, p1cbrq;
   reg 	cbrqo = 0, aen = 0, q0 = 1, q1 = 1;
   wire p1breq;

   // clk /p1bprn /p1init sysb /test vcc vcc vcc vcc gnd
   assign clk = CLK;
   assign p1bprn = ~D0;
   assign p1init = ~D1;
   assign sysb = D2;
   assign test = ~D3;

   // /oe /p1breq /p1cbrq /cbrqo q0 q1 /aen /p1busy /p1bpro vcc
   //  11    12      13      14   15 16  17     18      19
   assign O0_n = ~p1bpro;				// pin 19
   assign O1_n = aen ? 1'b0 : 1'bz;			// pin 18, if (aen) p1busy = aen
   assign Q0_n = ~OE_n ? ~aen : 1'bz;			// pin 17
   assign Q1_n = ~OE_n ? q1 : 1'bz;			// pin 16
   assign Q2_n = ~OE_n ? q0 : 1'bz;			// pin 15
   assign Q3_n = ~OE_n ? ~cbrqo : 1'bz;		// pin 14
   assign O2_n = cbrqo ? 1'b0 : 1'bz;			// pin 13, if (cbrqo) p1cbrq = cbrqo
   assign O3_n = ~p1breq;				// pin 12

   // /p1busy and /p1cbrq are open bus lines: the equations see the
   // pins, which another master may be driving
   assign p1busy = ~O1_n;
   assign p1cbrq = ~O2_n;

   assign p1bpro = q1 & q0 & p1bprn & ~p1init;

   assign p1breq = ~q1 & ~p1init |
		   ~q0 & ~p1init;

   always @(posedge clk)
     begin
	cbrqo <= q1 & ~q0 & p1busy & ~p1init |
		 q1 & ~q0 & ~p1bprn & ~p1init |
		 q1 & q0 & sysb & ~p1init;

	aen <= ~q1 & q0 & ~p1init |
	       ~q1 & sysb & ~p1init |
	       ~q0 & ~test & sysb & ~p1busy & p1bprn & ~p1init;

	// /q1 := ...
	q1 <= ~(~q1 & ~p1cbrq & p1bprn & ~p1init |
		~q1 & q0 & ~p1init |
		~q1 & sysb & ~p1init |
		q1 & ~q0 & ~p1busy & p1bprn & ~p1init);

	// /q0 := ...
	q0 <= ~(~q1 & ~q0 & ~p1cbrq & p1bprn & ~p1init |
		q1 & ~q0 & p1busy & ~p1init |
		q1 & ~q0 & ~p1bprn & ~p1init |
		sysb & ~p1init);
     end

endmodule
