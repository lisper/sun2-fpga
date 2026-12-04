// tb_video.v - unit test for p2_video.v: frame buffer and control
// register access, byte writes, copy mode, scan-out against the memory
// contents, sync timing and the vertical retrace interrupt.
//
//   iverilog -g2005 -o tb_video.vvp tb_video.v && vvp tb_video.vvp
//   cver tb_video.v
`timescale 1ns/1ns
`include "p2_video.v"

module tb_video;
   reg clk = 0, pixclk = 0;
   reg [22:0] addr = 0;
   reg 	      decode = 0, decode_ctl = 0, wel_n = 1, weu_n = 1, go_n = 1;
   reg [15:0] dout = 0;
   reg 	      drive = 0;
   wire [15:0] datao;
   wire        hsync, vsync, blank, video, irq;
   reg [15:0]  v;
   integer     errors = 0;
   integer     x, y, bad, hs_len, hs_cnt, vs_lines, total;
   time        t0, t1, t2;

   p2_video fb(.clk(clk), .addr(addr), .decode(decode),
	       .decode_ctl(decode_ctl), .wel_n(wel_n), .weu_n(weu_n),
	       .go_n(go_n), .datai(dout), .datao(datao),
	       .pixclk(pixclk), .hsync(hsync), .vsync(vsync), .blank(blank),
	       .video(video), .irq(irq));

   always #40 clk = ~clk;
   always #5 pixclk = ~pixclk;

   // the address decode p2_intf.v does
   task access(input [22:0] a, input wu, input wl, input [15:0] d);
      begin
	 @(negedge clk);
	 addr = a;
	 decode = (a[22:17] == 6'h38);
	 decode_ctl = (a[22:11] == 12'hf03);
	 dout = d;
	 go_n = 0; weu_n = ~wu; wel_n = ~wl;
	 @(negedge clk);
	 v = datao;
	 go_n = 1; weu_n = 1; wel_n = 1;
      end
   endtask

   task check(input [15:0] got, input [15:0] want, input [8*28:1] what);
      if (got !== want)
	begin
	   $display("FAIL %0s: got %x, expected %x", what, got, want);
	   errors = errors + 1;
	end
   endtask

   // expected memory bit for pixel x, y of the test pattern
   function pat;
      input [31:0] px, py;
      begin
	 pat = (px == py) | (px == 0) | (px == 1151) | (py == 0) |
	       (py == 899) | ((px[5] ^ py[5]) & (px > 600));
      end
   endfunction

   initial
     begin
	#200;
	// memory
	access(23'h700000, 1, 1, 16'h1234);
	access(23'h71fffe, 1, 1, 16'habcd);
	access(23'h700000, 0, 0, 0); check(v, 16'h1234, "first word");
	access(23'h71fffe, 0, 0, 0); check(v, 16'habcd, "last word");
	access(23'h700000, 1, 0, 16'h5600);
	access(23'h700000, 0, 0, 0); check(v, 16'h5634, "upper byte write");
	access(23'h700000, 0, 1, 16'h0078);
	access(23'h700000, 0, 0, 0); check(v, 16'h5678, "lower byte write");

	// control register
	access(23'h781800, 0, 0, 0); check(v, 16'h0000, "control after reset");
	access(23'h781800, 1, 1, 16'hcf22);
	access(23'h781800, 0, 0, 0); check(v, 16'hc022, "control read back");

	// copy mode: base 0x220000
	access(23'h220010, 1, 1, 16'hbeef);
	access(23'h700010, 0, 0, 0); check(v, 16'hbeef, "copied write");
	access(23'h240010, 1, 1, 16'h1111);
	access(23'h700010, 0, 0, 0); check(v, 16'hbeef, "outside copy region");
	access(23'h781800, 1, 1, 16'h8022);		// copy off
	access(23'h220010, 1, 1, 16'h2222);
	access(23'h700010, 0, 0, 0); check(v, 16'hbeef, "copy disabled");

	// a test pattern, loaded directly
	for (y = 0; y < 900; y = y + 1)
	  for (x = 0; x < 1152; x = x + 16)
	    begin
	       v = 0;
	       for (bad = 0; bad < 16; bad = bad + 1)
		 v[15 - bad] = pat(x + bad, y);
	       fb.vram[y * 72 + x / 16] = v;
	    end
	fb.dump;

	// scan-out: one whole frame against the pattern.  Everything is
	// sampled on the falling edge of the pixel clock.
	@(negedge vsync);
	@(negedge pixclk);
	while (blank) @(negedge pixclk);
	bad = 0;
	for (y = 0; y < 900; y = y + 1)
	  begin
	     for (x = 0; x < 1152; x = x + 1)
	       begin
		  if (blank !== 1'b0 || video !== ~pat(x, y))
		    begin
		       bad = bad + 1;
		       if (bad <= 8)
			 $display("  pixel %0d,%0d: blank %b video %b", x, y,
				  blank, video);
		    end
		  @(negedge pixclk);
	       end
	     if (y < 899)
	       begin
		  if (blank !== 1'b1) bad = bad + 1;
		  while (blank) @(negedge pixclk);
	       end
	  end
	check(bad, 0, "pixels wrong in a frame");

	// video enable off: black
	access(23'h781800, 1, 1, 16'h0000);
	@(negedge vsync);
	@(negedge pixclk);
	while (blank) @(negedge pixclk);
	bad = 0;
	repeat (3000)
	  begin
	     if (video !== 1'b0) bad = bad + 1;
	     @(negedge pixclk);
	  end
	check(bad, 0, "video with enable off");

	// timing: hsync width and period, vsync width, lines per frame
	@(posedge hsync);
	hs_len = 0; total = 0;
	@(negedge pixclk);
	while (hsync) begin hs_len = hs_len + 1; total = total + 1; @(negedge pixclk); end
	while (!hsync) begin total = total + 1; @(negedge pixclk); end
	check(hs_len, 128, "hsync width");
	check(total, 1504, "pixels per line");
	@(posedge vsync); t0 = $time;
	@(negedge vsync); t1 = $time;
	@(posedge vsync); t2 = $time;
	check((t1 - t0) / 15040, 4, "vsync width in lines");
	check((t2 - t0) / 15040, 937, "lines per frame");

	// vertical retrace interrupt
	check({15'b0, irq}, 0, "irq before enable");
	access(23'h781800, 1, 1, 16'ha000);
	@(posedge vsync);
	repeat (4) @(negedge clk);
	check({15'b0, irq}, 1, "irq at retrace");
	access(23'h781800, 0, 0, 0); check(v, 16'hb000, "interrupt active bit");
	access(23'h781800, 1, 1, 16'h8000);
	@(negedge clk);
	check({15'b0, irq}, 0, "irq after disable");

	if (errors == 0) $display("PASS");
	else $display("%0d errors", errors);
	$finish;
     end
endmodule
