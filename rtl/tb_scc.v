// tb_scc.v - unit test for ttl_Z8530.v: register access, a character
// sent on channel A and received back (TXDA wired to RXDA), and the
// interrupt logic.
//
//   iverilog -g2005 -o tb_scc.vvp tb_scc.v && vvp tb_scc.vvp
//   cver tb_scc.v
`timescale 1ns/1ns
`define scc_noprint
`include "ttl_Z8530.v"

module tb_scc;
   reg clk = 0;
   reg ab = 0, dc = 0, rd_n = 1, wr_n = 1;
   reg [7:0] dout = 0;
   reg       drive = 0;
   wire [7:0] D;
   wire       int_n, txda;
   reg [7:0]  v;
   integer    errors = 0;

   assign D = drive ? dout : 8'bz;

   ttl_Z8530 scc(.D(D), .IFI_n(1'b1), .INT(int_n), .INTA_n(1'b1),
		 .AB_n(ab), .DC_n(dc), .CE_n(1'b0), .RD_n(rd_n), .WR_n(wr_n),
		 .PCLK(clk), .TXDA(txda), .RXDA(txda), .RXCA_n(1'b1),
		 .WRFQA_n(1'b1), .WRFQB_n(1'b1));

   always #40 clk = ~clk;

   task wr(input a, input d, input [7:0] val);
      begin
	 @(negedge clk);
	 ab = a; dc = d; dout = val; drive = 1;
	 #10 wr_n = 0;
	 repeat (2) @(negedge clk);
	 wr_n = 1;
	 #10 drive = 0;
	 @(negedge clk);
      end
   endtask

   task rd(input a, input d, output [7:0] val);
      begin
	 @(negedge clk);
	 ab = a; dc = d;
	 #10 rd_n = 0;
	 repeat (2) @(negedge clk);
	 val = D;
	 rd_n = 1;
	 @(negedge clk);
      end
   endtask

   task wreg(input a, input [3:0] r, input [7:0] val);
      begin
	 if (r != 0) wr(a, 0, {r[3] ? 5'b00001 : 5'b00000, r[2:0]});
	 wr(a, 0, val);
      end
   endtask

   task rreg(input a, input [3:0] r, output [7:0] val);
      begin
	 if (r != 0) wr(a, 0, {r[3] ? 5'b00001 : 5'b00000, r[2:0]});
	 rd(a, 0, val);
      end
   endtask

   task check(input [7:0] got, input [7:0] want, input [8*24:1] what);
      if (got !== want)
	begin
	   $display("FAIL %0s: got %x, expected %x", what, got, want);
	   errors = errors + 1;
	end
   endtask

   initial
     begin
	#200;
	wreg(1, 9, 8'hc0);			// hardware reset
	wreg(1, 4, 8'h44);			// x16 clock, 1 stop bit
	wreg(1, 12, 8'h01);			// time constant 1: 96 clocks a bit
	wreg(1, 13, 8'h00);
	wreg(1, 14, 8'h03);
	wreg(1, 3, 8'hc1);			// rx enable
	wreg(1, 5, 8'hea);			// tx enable

	rreg(1, 12, v); check(v, 8'h01, "RR12");
	wreg(0, 12, 8'h5a);
	rreg(0, 12, v); check(v, 8'h5a, "RR12 channel B");
	rreg(1, 12, v); check(v, 8'h01, "RR12 channel A again");
	wreg(1, 15, 8'hff);
	rreg(1, 15, v); check(v, 8'hfa, "RR15");

	rreg(1, 0, v); check(v & 8'h05, 8'h04, "RR0 idle");
	rreg(1, 1, v); check(v & 8'h01, 8'h01, "RR1 all sent");
	check({7'b0, int_n}, 8'h01, "INT idle");

	// polled: send a character, receive it back
	wr(1, 1, 8'ha5);
	rreg(1, 1, v); check(v & 8'h01, 8'h00, "RR1 while sending");
	#(96 * 80 * 12);
	rreg(1, 0, v); check(v & 8'h05, 8'h05, "RR0 after loopback");
	rd(1, 1, v); check(v, 8'ha5, "received data");
	rreg(1, 0, v); check(v & 8'h01, 8'h00, "RR0 after read");

	// two characters queue up in the receiver
	wr(1, 1, 8'h31);
	#(96 * 80 * 12);
	wr(1, 1, 8'h32);
	#(96 * 80 * 12);
	rd(1, 1, v); check(v, 8'h31, "first of two");
	rreg(1, 8, v); check(v, 8'h32, "second of two, by RR8");

	// interrupts
	wreg(1, 2, 8'h40);			// vector
	wreg(1, 9, 8'h08);			// MIE, status low
	wreg(1, 1, 8'h12);			// rx and tx interrupts
	check({7'b0, int_n}, 8'h01, "INT before");
	wr(1, 1, 8'h55);
	#(80 * 20);
	check({7'b0, int_n}, 8'h00, "INT for tx empty");
	rreg(1, 3, v); check(v, 8'h10, "RR3 tx A");
	rreg(0, 2, v); check(v, 8'h48, "RR2B tx A");
	wr(1, 0, 8'h28);			// reset tx int pending
	check({7'b0, int_n}, 8'h01, "INT after reset tx");
	#(96 * 80 * 12);
	check({7'b0, int_n}, 8'h00, "INT for rx");
	rreg(1, 3, v); check(v, 8'h20, "RR3 rx A");
	rreg(0, 2, v); check(v, 8'h4c, "RR2B rx A");
	rd(1, 1, v); check(v, 8'h55, "received data 2");
	check({7'b0, int_n}, 8'h01, "INT after read");
	wreg(1, 9, 8'h00);			// MIE off

	if (errors == 0) $display("PASS");
	else $display("%0d errors", errors);
	$finish;
     end
endmodule
