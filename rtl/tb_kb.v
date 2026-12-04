// tb_kb.v - unit test for p2_kb.v: the keyboard SCC on the P2 bus with
// the keyboard model behind it.  Programs channel A the way the PROM
// does, resets the keyboard and reads its answer, then presses a key.
//
//   iverilog -g2005 -Dscc_fast -o tb_kb.vvp tb_kb.v && vvp tb_kb.vvp
//   cver +define+scc_fast tb_kb.v       (also passes without scc_fast)
`timescale 1ns/1ns
`include "ttl_Z8530.v"
`include "sun2_kbd.v"
`include "p2_kb.v"

module tb_kb;
   reg clk = 0;
   reg [22:0] addr = 0;
   reg 	      decode = 0, wel_n = 1, weu_n = 1, go_n = 1;
   reg [15:0] dout = 0;
   wire [15:0] datao;
   wire        irq;
   reg [7:0]   v;
   integer     errors = 0, n;

   p2_kb kb(.clk(clk), .addr(addr), .decode(decode), .wel_n(wel_n),
	    .weu_n(weu_n), .rw_n(1'b1), .go_n(go_n), .datai(dout),
	    .datao(datao), .irq(irq));

   always #40 clk = ~clk;

   task wr(input [22:0] a, input [7:0] d);
      begin
	 @(negedge clk);
	 addr = a; decode = 1; dout = {d, d};
	 go_n = 0; weu_n = 0;
	 repeat (2) @(negedge clk);
	 go_n = 1; weu_n = 1;
	 @(negedge clk);
      end
   endtask

   task rd(input [22:0] a);
      begin
	 @(negedge clk);
	 addr = a; decode = 1;
	 go_n = 0;
	 repeat (2) @(negedge clk);
	 v = datao[15:8];
	 go_n = 1;
	 @(negedge clk);
      end
   endtask

   task wreg(input [3:0] r, input [7:0] d);
      begin
	 wr(23'h780004, {4'b0, r});
	 wr(23'h780004, d);
      end
   endtask

   // wait for a received character and read it
   task getc;
      begin
	 n = 0;
	 rd(23'h780004);
	 while (!v[0] && n < 20000)
	   begin
	      repeat (20) @(negedge clk);
	      n = n + 1;
	      rd(23'h780004);
	   end
	 rd(23'h780006);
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
	wreg(9, 8'hc0);
	wreg(4, 8'h46);
	wreg(3, 8'hc0);
	wreg(5, 8'he2);
	wreg(11, 8'h51);
	wreg(12, 8'h7e);		// 1200 baud
	wreg(13, 8'h00);
	wreg(14, 8'h03);
	wreg(3, 8'hc1);
	wreg(5, 8'hea);

	wr(23'h780006, 8'h01);		// reset the keyboard
	getc; check(v, 8'hff, "reset answer");
	getc; check(v, 8'h02, "keyboard type");
	getc; check(v, 8'h7f, "idle");

	kb.kbd.key_down(7'h4d);
	getc; check(v, 8'h4d, "key down");
	kb.kbd.key_up(7'h4d);
	getc; check(v, 8'hcd, "key up");
	getc; check(v, 8'h7f, "idle after key up");

	// with interrupts
	wreg(9, 8'h08);
	wreg(1, 8'h10);
	check({7'b0, irq}, 0, "irq idle");
	kb.kbd.key_down(7'h01);
	n = 0;
	while (!irq && n < 400000) begin @(negedge clk); n = n + 1; end
	check({7'b0, irq}, 1, "irq on key");
	rd(23'h780006); check(v, 8'h01, "key by interrupt");
	check({7'b0, irq}, 0, "irq after read");

	if (errors == 0) $display("PASS");
	else $display("%0d errors", errors);
	$finish;
     end
endmodule
