// Sun-2 keyboard, the serial side
//
// The keyboard talks at 1200 baud, 8 data bits, no parity.  It answers
// the reset command (0x01) with 0xFF, its type (2) and 0x7F (no keys
// down); the other commands (bell, click) are accepted and ignored.  A
// key going down sends its code, a key going up sends the code with bit
// 7 set, and 0x7F follows when no key is left down.
//
// BITPER is the bit time in clock periods.  It has to match the SCC the
// keyboard is connected to: 4096 for 1200 baud from a time constant of
// 126 with a x16 clock, or 16 when the SCC is built with scc_fast.
//
// In simulation keys are pressed with the tasks:
//     kbd.key_down(8'h4d);  kbd.key_up(8'h4d);

module sun2_kbd(input  clk,
		input  rxd,		// from the SCC's TXD
		output txd);		// to the SCC's RXD

`ifdef scc_fast
   parameter BITPER = 16;
`else
   parameter BITPER = 4096;
`endif

   // receiver
   reg 	       rbusy = 0;
   reg [3:0]   rbits = 0;
   reg [15:0]  rcnt = 0;
   reg [7:0]   rsr = 0;

   // transmitter: a small queue of bytes to send
   reg [7:0]   q[0:15];
   reg [3:0]   qhead = 0, qtail = 0;
   reg [9:0]   tsr = 10'h3ff;
   reg [3:0]   tbits = 0;
   reg [15:0]  tcnt = 0;
   reg [7:0]   ndown = 0;

   assign txd = (tbits != 0) ? tsr[0] : 1'b1;

   task send;
      input [7:0] b;
      begin
	 q[qtail] = b;
	 qtail = qtail + 4'd1;
      end
   endtask

   task key_down;
      input [6:0] code;
      begin
	 send({1'b0, code});
	 ndown = ndown + 8'd1;
      end
   endtask

   task key_up;
      input [6:0] code;
      begin
	 send({1'b1, code});
	 if (ndown != 0) ndown = ndown - 8'd1;
	 if (ndown == 0) send(8'h7f);
      end
   endtask

   always @(posedge clk)
     begin
	// receive a command
	if (!rbusy)
	  begin
	     if (rxd === 1'b0)
	       begin
		  rbusy <= 1;
		  rbits <= 0;
		  rcnt  <= BITPER / 2;
	       end
	  end
	else if (rcnt != 0)
	  rcnt <= rcnt - 16'd1;
	else
	  begin
	     rcnt  <= BITPER - 1;
	     rbits <= rbits + 4'd1;
	     if (rbits == 0)
	       begin
		  if (rxd !== 1'b0) rbusy <= 0;
	       end
	     else if (rbits <= 8)
	       rsr <= {rxd === 1'b1, rsr[7:1]};
	     else
	       begin
		  rbusy <= 0;
		  if (rsr == 8'h01)		// reset
		    begin
		       ndown = 0;
		       send(8'hff);
		       send(8'h02);
		       send(8'h7f);
		    end
	       end
	  end

	// send what is queued
	if (tbits != 0)
	  begin
	     if (tcnt != 0)
	       tcnt <= tcnt - 16'd1;
	     else
	       begin
		  tsr   <= {1'b1, tsr[9:1]};
		  tbits <= tbits - 4'd1;
		  tcnt  <= BITPER - 1;
	       end
	  end
	else if (qhead != qtail)
	  begin
	     tsr   <= {1'b1, q[qhead], 1'b0};
	     qhead <= qhead + 4'd1;
	     tbits <= 4'd11;			// one extra stop bit
	     tcnt  <= BITPER - 1;
	  end
     end

endmodule
