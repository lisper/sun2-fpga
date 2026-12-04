// The keyboard and mouse SCC of the Sun-2 video board, on the P2 bus
//
//   0x780000  channel B control   (mouse)
//   0x780002  channel B data
//   0x780004  channel A control   (keyboard)
//   0x780006  channel A data
//
// The registers are bytes on D15-D8.  A Sun-2 keyboard (sun2_kbd.v) is
// connected to channel A; nothing is on channel B.  "irq" is the SCC's
// interrupt request, active high; on the Sun-2 it goes to level 6.
//
// Bus side: the conventions of p2_ram.v.  The SCC is clocked by the bus
// clock, so its baud rates are relative to that.

module p2_kb(input clk,
	      input [22:0] addr,
	      input 	   decode,
	      input 	   wel_n,
	      input 	   weu_n,
	      input 	   rw_n,
	      input 	   go_n,
	      inout 	   wait_n,
	      input [15:0] datai,
	      inout [15:0] datao,
	      output 	   irq);

   wire       sel = ~go_n & decode;
   wire       wr = ~weu_n | ~wel_n;
   wire       rd_n = ~(sel & ~wr);
   wire       wr_n = ~(sel & ~weu_n);
   wire [7:0] d;
   wire       int_n, txda, rxda;

   assign d = (sel & ~weu_n) ? datai[15:8] : 8'bz;
   assign datao = (sel & ~wr) ? {d, 8'hff} : 16'bz;
   assign irq = ~int_n;

   defparam scc.PRINT = 0;

   ttl_Z8530 scc(.D(d),
		 .WRFQA_n(1'b1), .WRFQB_n(1'b1),
		 .IFI_n(1'b1), .IFO_n(),
		 .INT(int_n), .INTA_n(1'b1),
		 .AB_n(addr[2]), .DC_n(addr[1]),
		 .CE_n(1'b0), .RD_n(rd_n), .WR_n(wr_n),
		 .PCLK(clk),
		 .TXCA_n(), .RXCA_n(1'b1),
		 .TXDA(txda), .RXDA(rxda),
		 .RTSA_n(), .CTSA_n(), .DTRA_n(), .DCDA_n(), .DSRA_n(),
		 .TXCB_n(), .RXCB_n(), .TXDB(), .RXDB(),
		 .RTSB_n(), .CTSB_n(), .DTRB_n(), .DCD_n(), .DSRN_n());

   sun2_kbd kbd(.clk(clk), .rxd(txda), .txd(rxda));

endmodule
