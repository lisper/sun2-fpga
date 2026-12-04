// PAL16R4
// Rev 1.0             Thu Jun 29 1984                    JM
// U316                Statistic Bit Logic Pal for 120 cpu board
// Sun Microsystems Inc. Mt View CA

module pal16R4_u316 (input D0,
		     input  D1,
		     input  D2,
		     input  D3,
		     input  D4,
		     input  D5,
		     input  D6,
		     input  D7,

		     output O0,
		     input  O1,
		     inout  Q0,
		     inout  Q1,
		     inout  Q2,
		     inout  Q3,
		     input  O2,
		     input  O3,

		     input  CLK,
		     input  OE_n);

   wire read, p_fc0, p_fc1, booten;
   reg type0_r = 0, type1_r = 0, acc_r = 0, mod_r = 0;
   wire c_s5c, en, type0, type1, mod, acc;
   wire dis, p_back;

   // c.s5c type1 type0 mod en read p.fc0 p.fc1 /booten gnd
   assign c_s5c = CLK;
   assign type1 = D0;
   assign type0 = D1;
   assign mod = D2;
   assign en = D3;
   assign read = D4;
   assign p_fc0 = D5;
   assign p_fc1 = D6;
   assign booten = ~D7;

   // /c.s6 c.s5 /p.back acc. mod. type0. type1. acc /dis vcc
   //   11   12     13    14   15    16     17    18   19
   assign O0 = ~dis;
   assign acc = O1;
   assign p_back = ~O2;

   // The outputs are written back into the page map RAM, whose write
   // enable ends on the same edge that turns these outputs off.  The
   // real part takes longer to let go of the pins than the gate takes
   // to end the write; 2 ns stands for that here.
   reg oe = 0;
   always @(OE_n)
     if (~OE_n)
       oe = 1'b1;
     else
       oe <= #2 1'b0;

   assign Q0 = oe ? type1_r : 1'bz;
   assign Q1 = oe ? type0_r : 1'bz;
   assign Q2 = oe ? mod_r : 1'bz;
   assign Q3 = oe ? acc_r : 1'bz;

   // The inputs come from the same RAM, which stops driving them when
   // the clock edge starts the write.  Hold what was there while the
   // clock was low, so that the edge registers the value from before.
   reg type0_h, type1_h, mod_h, acc_h, en_h, read_h, dis_h;
   always @(c_s5c or type0 or type1 or mod or acc or en or read or dis)
     if (~c_s5c)
       begin
	  type0_h = type0;
	  type1_h = type1;
	  mod_h = mod;
	  acc_h = acc;
	  en_h = en;
	  read_h = read;
	  dis_h = dis;
       end

   always @(posedge c_s5c)
     begin
	// /type1. := /type1			; write back
	type1_r <= type1_h;

	// /type0. := /type0			; write back
	type0_r <= type0_h;

	// /acc. := /acc * /en * /dis +	; keep old acc when not enabled
	//          /acc * dis			; keep old acc when disabled
	acc_r <= ~(~acc_h & ~en_h & ~dis_h |
		   ~acc_h & dis_h);

	// /mod. := /mod * read * en * /dis +	; keep mod value on read cycles
	//          /mod * /en * /dis +	; old value if not enabled
	//          /mod * dis			; old value if disabled
	mod_r <= ~(~mod_h & read_h & en_h & ~dis_h |
		   ~mod_h & ~en_h & ~dis_h |
		   ~mod_h & dis_h);
     end

   assign dis = p_fc0 & p_fc1 & ~p_back |       // mmu reference
		p_fc1 & p_back |                // refresh
		booten;

endmodule
