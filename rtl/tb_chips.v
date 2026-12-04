// tb_chips.v - checks of the TTL part models against their data sheets
//
//   iverilog -g2005 -o tb_chips.vvp tb_chips.v && vvp tb_chips.vvp
//
// One line per part: "PASS: name" or "FAIL: name".  regress.sh runs
// this and compares the result with regress_chips.golden.
`timescale 1ns/1ns

`include "ttl_74LS534.v"
`include "ttl_74LS393.v"
`include "ttl_74LS633.v"
`include "ttl_74F74.v"

module tb;
   integer errors;

   task result(input [8*10:1] name);
      begin
	 if (errors == 0)
	   $display("PASS: %0s", name);
	 else
	   $display("FAIL: %0s", name);
	 errors = 0;
      end
   endtask

   task expect8(input [8*20:1] what, input [7:0] got, input [7:0] exp);
      if (got !== exp)
	begin
	   errors = errors + 1;
	   $display("   %0s: got %b, expected %b", what, got, exp);
	end
   endtask

   // ---- 74LS534: octal D flip-flop, inverting 3-state outputs ----
   reg [7:0]  d534;
   reg 	      ck534, oe534;
   wire [7:0] q534;
   ttl_74LS534 u534(.D1(d534[0]), .D2(d534[1]), .D3(d534[2]), .D4(d534[3]),
		    .D5(d534[4]), .D6(d534[5]), .D7(d534[6]), .D8(d534[7]),
		    .Q1(q534[0]), .Q2(q534[1]), .Q3(q534[2]), .Q4(q534[3]),
		    .Q5(q534[4]), .Q6(q534[5]), .Q7(q534[6]), .Q8(q534[7]),
		    .CK(ck534), .OE_n(oe534));

   task t534;
      begin
	 ck534 = 0; oe534 = 0; d534 = 8'ha5;
	 #10 ck534 = 1;
	 #10 expect8("534 q after clock", q534, 8'h5a);
	 d534 = 8'h0f;
	 #10 expect8("534 q holds", q534, 8'h5a);
	 ck534 = 0;
	 #10 expect8("534 q holds on falling edge", q534, 8'h5a);
	 ck534 = 1;
	 #10 expect8("534 q second clock", q534, 8'hf0);
	 oe534 = 1;
	 #10 expect8("534 q disabled", q534, 8'hzz);
	 result("74LS534");
      end
   endtask

   // ---- 74LS393: dual 4-bit ripple counter, counts on the falling
   //      edge of the clock, asynchronous clear (active high) ----
   reg 	      a393, clr393;
   wire [3:0] qa393;
   ttl_74LS393 u393(.A(a393), .B(1'b0),
		    .A0(qa393[0]), .A1(qa393[1]), .A2(qa393[2]), .A3(qa393[3]),
		    .B0(), .B1(), .B2(), .B3(),
		    .CA(clr393), .CB(1'b1));

   task t393;
      begin
	 a393 = 1; clr393 = 1;
	 #10 clr393 = 0;
	 #10 expect8("393 cleared", {4'b0, qa393}, 8'h00);
	 a393 = 0;			// falling edge: count
	 #10 expect8("393 after falling edge", {4'b0, qa393}, 8'h01);
	 a393 = 1;			// rising edge: nothing
	 #10 expect8("393 after rising edge", {4'b0, qa393}, 8'h01);
	 a393 = 0;
	 #10 expect8("393 second falling edge", {4'b0, qa393}, 8'h02);
	 clr393 = 1;
	 #10 expect8("393 clear", {4'b0, qa393}, 8'h00);
	 result("74LS393");
      end
   endtask

   // ---- 74LS533: octal transparent latch, inverting 3-state outputs.
   //      (ttl_74LS633.v is the model of this part.)  Transparent
   //      while the enable is high, holds when it goes low. ----
   reg [7:0]  d533;
   reg 	      en533, oe533;
   wire [7:0] q533;
   ttl_74LS633 u533(.D1(d533[0]), .D2(d533[1]), .D3(d533[2]), .D4(d533[3]),
		    .D5(d533[4]), .D6(d533[5]), .D7(d533[6]), .D8(d533[7]),
		    .Q1(q533[0]), .Q2(q533[1]), .Q3(q533[2]), .Q4(q533[3]),
		    .Q5(q533[4]), .Q6(q533[5]), .Q7(q533[6]), .Q8(q533[7]),
		    .EN(en533), .OE_n(oe533));

   task t533;
      begin
	 en533 = 1; oe533 = 0; d533 = 8'h3c;
	 #10 expect8("533 transparent", q533, 8'hc3);
	 d533 = 8'h55;
	 #10 expect8("533 follows", q533, 8'haa);
	 en533 = 0;
	 #10 d533 = 8'hff;
	 #10 expect8("533 holds", q533, 8'haa);
	 oe533 = 1;
	 #10 expect8("533 disabled", q533, 8'hzz);
	 oe533 = 0; en533 = 1;
	 #10 expect8("533 transparent again", q533, 8'h00);
	 result("74LS533");
      end
   endtask

   // ---- 74F74: D flip-flop with preset and clear ----
   reg 	      d74, ck74, s74, r74;
   wire       q74, qn74;
   ttl_74F74 u74(.D(d74), .CLK(ck74), .S(s74), .R(r74), .Q(q74), .Q_n(qn74));

   // ... and one wired like U709b: clear tied to its own Q
   reg 	      d74b, ck74b, s74b;
   wire       q74b;
   ttl_74F74 u74b(.D(d74b), .CLK(ck74b), .S(s74b), .R(q74b), .Q(q74b),
		  .Q_n());

   // ... and one like U201b: preset tied to its own Q\
   reg 	      d74c, ck74c, r74c;
   wire       q74c, qn74c;
   ttl_74F74 u74c(.D(d74c), .CLK(ck74c), .S(qn74c), .R(r74c), .Q(q74c),
		  .Q_n(qn74c));

   task t74;
      begin
	 d74 = 1; ck74 = 0; s74 = 1; r74 = 1;
	 #10 ck74 = 1;
	 #10 expect8("74 clocks 1", {6'd0, q74, qn74}, 8'b10);
	 ck74 = 0; d74 = 0;
	 #10 expect8("74 holds", {6'd0, q74, qn74}, 8'b10);
	 ck74 = 1;
	 #10 expect8("74 clocks 0", {6'd0, q74, qn74}, 8'b01);
	 s74 = 0;
	 #10 expect8("74 preset", {6'd0, q74, qn74}, 8'b10);
	 r74 = 0;
	 #10 expect8("74 both low: both high", {6'd0, q74, qn74}, 8'b11);
	 s74 = 1;
	 #10 expect8("74 preset released first", {6'd0, q74, qn74}, 8'b01);
	 s74 = 0;
	 #10 r74 = 1;
	 #10 expect8("74 clear released first", {6'd0, q74, qn74}, 8'b10);
	 s74 = 1; d74 = 0; ck74 = 0;
	 #10 r74 = 0;
	 #10 ck74 = 1; d74 = 1;
	 #10 expect8("74 no clocking while cleared", {6'd0, q74, qn74}, 8'b01);
	 r74 = 1;
	 #10 expect8("74 releasing clear loads nothing", {6'd0, q74, qn74}, 8'b01);

	 // U709b: preset low gives 1 and it stays; a clocked 0 latches
	 // until the next preset
	 d74b = 1; ck74b = 0; s74b = 0;
	 #10 expect8("709b preset", {7'd0, q74b}, 8'd1);
	 s74b = 1;
	 #10 expect8("709b stays", {7'd0, q74b}, 8'd1);
	 ck74b = 1;
	 #10 expect8("709b clocks 1", {7'd0, q74b}, 8'd1);
	 ck74b = 0; d74b = 0;
	 #10 ck74b = 1;
	 #10 expect8("709b clocks 0", {7'd0, q74b}, 8'd0);
	 ck74b = 0; d74b = 1;
	 #10 ck74b = 1;
	 #10 expect8("709b holds 0", {7'd0, q74b}, 8'd0);
	 s74b = 0;
	 #10 expect8("709b preset again", {7'd0, q74b}, 8'd1);
	 s74b = 1;
	 #10 expect8("709b stays again", {7'd0, q74b}, 8'd1);
	 // U201b: preset tied to its own Q\, clear from outside
	 d74c = 1; ck74c = 0; r74c = 0;
	 #10 expect8("201b cleared", {6'd0, q74c, qn74c}, 8'b01);
	 r74c = 1;
	 #10 ck74c = 1;
	 #10 expect8("201b clocks 1", {6'd0, q74c, qn74c}, 8'b10);
	 ck74c = 0; d74c = 0;
	 #10 ck74c = 1;
	 #10 expect8("201b holds 1", {6'd0, q74c, qn74c}, 8'b10);
	 r74c = 0;
	 #10 expect8("201b cleared again", {6'd0, q74c, qn74c}, 8'b01);
	 result("74F74");
      end
   endtask

   initial
     begin
	errors = 0;
	t534;
	t393;
	t533;
	t74;
	$finish;
     end
endmodule
