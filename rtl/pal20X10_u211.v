// PAL20X10
// Rev 1.1			Wed Jul  4 1984
// U211		Timer controller PAL for 120 cpu board
// Sun Microsystems Inc, Mt View CA

module pal20X10_u211 (input I0,
		      input  I1,
		      input  I2,
		      input  I3,
		      input  I4,
		      input  I5,
		      input  I6,
		      input  I7,
		      input  I8,
		      input  I9,
		      output O0,
		      output O1,
		      output O2,
		      output O3,
		      output O4,
		      output O5,
		      output O6,
		      output O7,
		      output O8,
		      output O9,
		      input  CLK,
		      input OE_n);

   wire c100, c200, por, sysb, sds, initin, ren, p_halt, as, tin;
   reg q0=0, q1=0, q2=0, q3=0, q4=0, q5=0, rreq = 0, init = 0, t=0, timeout = 0;

   // c100 /c200 /por sysb /sds /initin notused /ren /p.halt /as tin gnd
   assign c100 = CLK;
   assign c200 = ~I0;
   assign por = ~I1;
   assign sysb = I2;
   assign sds = ~I3;
   assign initin = ~I4;
   assign ren = ~I6;
   assign p_halt = ~I7;
   assign as = ~I8;
   assign tin = I9;

   // /oe /timeout /t /init /rreq /q5 /q4 /q3 /q2 /q1 /q0 vcc
   assign O0 = ~OE_n ? ~q0 : 1'bz;
   assign O1 = ~OE_n ? ~q1 : 1'bz;
   assign O2 = ~OE_n ? ~q2 : 1'bz;
   assign O3 = ~OE_n ? ~q3 : 1'bz;
   assign O4 = ~OE_n ? ~q4 : 1'bz;
   assign O5 = ~OE_n ? ~q5 : 1'bz;
   assign O6 = ~OE_n ? ~rreq : 1'bz;
   assign O7 = ~OE_n ? ~init : 1'bz;
   assign O8 = ~OE_n ? ~t : 1'bz;
   assign O9 = ~OE_n ? ~timeout : 1'bz;

//
// Macros
//
//#define Q7-	/t
//#define Q6-	/rreq
//#define CY4	c200
//#define CY8	CY4 * q0
//#define CY16	CY8 * q1
//#define CY32	CY16 * q2
//#define CY64	CY32 * q3
//#define CY128	CY64 * q4
//#define CY256	CY128 * q5
//#define CY512	CY256 * /Q6-
//#define CY1024	CY512 * /Q7-
//
//q0	:= q0 + por :+:   // C400
//	   CY4 * /por
//
//q1	:= q1 1 por :+:   // C800
//	   CY8 * /por
//
//q2	:= q2 + por :+:   // C1600
//	    CY16 * /por
//
//q3	:= q3 + por :+:   // C3200
//	   CY32 * /por
//
//q4	:= q4 + por :+:   // C6400
//	   CY64 * /por
//
//q5	:= q5 + por :+:   // C12800
//	   CY128 * /por
//
//rreq	:= rreq * /ren +
//	   CY256 * /ren
//
//init	:= init + por :+:
//	   //
//	   // watchdog reset!
//	   //
//	   CY256 * p.halt * /sds * /sysb
//	     * /por
//
//t	:= t * as :+:
//	   CY128 * as
//
//timeout	:= timeout * as +
//	   tin * as

   // A 20X10 output is the exclusive OR of two sums: "a + b :+: c" is
   // (a | b) ^ c.
   wire cy8   = c200 & q0;
   wire cy16  = cy8 & q1;
   wire cy32  = cy16 & q2;
   wire cy64  = cy32 & q3;
   wire cy128 = cy64 & q4;
   wire cy256 = cy128 & q5;

   always @(posedge c100)
     begin
	q0 <= (q0 | por) ^		// C400
	      (c200 & ~por);

	q1 <= (q1 | por) ^		// C800
	      (cy8 & ~por);

	q2 <= (q2 | por) ^		// C1600
	      (cy16 & ~por);

	q3 <= (q3 | por) ^		// C3200
	      (cy32 & ~por);

	q4 <= (q4 | por) ^		// C6400
	      (cy64 & ~por);

	q5 <= (q5 | por) ^		// C12800
	      (cy128 & ~por);

	rreq <= rreq & ~ren |
		cy256 & ~ren;

	init <= (init | por) ^
		//
		// watchdog reset!
		//
		(cy256 & p_halt & ~sds & ~sysb & ~por);

	t <= (t & as) ^
	     (cy128 & as);

	timeout <= timeout & as |
		   tin & as;
     end

endmodule
