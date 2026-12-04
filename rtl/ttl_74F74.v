// 74F74: D flip-flop with preset (S, active low) and clear (R, active
// low).
//
// With preset and clear both low both outputs are high, and the one
// that is released last decides the state.  U709b depends on that (its
// clear is tied to its own Q), and U201b has its preset tied to its
// own Q\.
//
// The outputs follow preset and clear directly, without going through
// the stored state, so such a loop settles whatever order a simulator
// evaluates it in.  The state only records what is left when preset or
// clear is released.

module ttl_74F74(input D,
		 input 	CLK,
		 input 	S,
		 input 	R,
		 output Q,
		 output Q_n);

   reg q = 0;

   always @(posedge CLK)
     if (R & S)
       q <= D;

   // The state also follows a preset or clear when it starts, so that
   // it is already right when the pin is released.  (Setting it only
   // at the release left the old state on Q for a moment: a zero
   // width pulse on C.S6 at the start of every memory cycle, which
   // wrote garbage into the page map statistics bits.)
   always @(negedge S)
     if (R)
       q = 1'b1;

   always @(negedge R)
     if (S)
       q = 1'b0;

   always @(posedge S)		// preset released: clear, if low, wins
     q = R ? 1'b1 : 1'b0;

   always @(posedge R)		// clear released: preset, if low, wins
     q = S ? 1'b0 : 1'b1;

   assign Q = ~S ? 1'b1 : ~R ? 1'b0 : q;
   assign Q_n = ~R ? 1'b1 : ~S ? 1'b0 : ~q;

endmodule
