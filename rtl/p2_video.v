// Sun-2 monochrome frame buffer ("bwtwo", the Multibus video board as
// seen from the P2 bus)
//
//   0x700000 - 0x71ffff   frame buffer: 1152 x 900, one bit per pixel,
//                         72 words per line, the most significant bit
//                         of a word the leftmost pixel, 1 = black
//   0x781800              video control register:
//                           15    video enable
//                           14    copy enable
//                           13    interrupt enable
//                           12    interrupt active (read only)
//                           11:8  jumpers, read as 0 (not 1024 x 1024,
//                                 no colour board)
//                           7:0   copy base; bits 6:1 are address bits
//                                 22:17 of the copy region
//
// Copy mode: while copy enable is set, a write to the 128K of main
// memory selected by the copy base is also made to the frame buffer
// (main memory still gets it too).
//
// Interrupt: with interrupt enable set, interrupt active is set at the
// start of each vertical retrace and stays set until interrupt enable is
// cleared.  "irq" is that bit; on the Sun-2 it goes to level 4.
//
// Bus side: the conventions of p2_ram.v.  go_n low with decode (frame
// buffer), decode_ctl (control register) or a copy region address is an
// access; wel_n / weu_n low make it a write of that byte; otherwise it
// is a read, and the data is driven without waiting for a clock.
//
// Video side: runs on pixclk.  hsync and vsync are active high, blank is
// high outside the picture, and video is the picture: 1 = white, that
// is the inverse of the memory bit, and black when video enable is off.
// The default timing is the usual 1152 x 900 at 66 Hz for a 92.94 MHz
// pixel clock (1504 x 937 total); the parameters can be changed for
// another monitor.  With pixclk not connected nothing here runs and the
// frame buffer is just memory with a control register.
//
// +define+video_debug reports every access.
//
// For simulation, the task dump writes the picture as a PBM file:
//     tb.dut.sun2.p2_bus.uvideo.dump;      -> "screen.pbm"

module p2_video(input clk,
	      input [22:0] addr,
	      input 	   decode,
	      input 	   decode_ctl,
	      input 	   wel_n,
	      input 	   weu_n,
	      input 	   go_n,
	      inout 	   wait_n,
	      input [15:0] datai,
	      inout [15:0] datao,
	      input 	   pixclk,
	      output 	   hsync,
	      output 	   vsync,
	      output 	   blank,
	      output 	   video,
	      output 	   irq);

   parameter H_ACTIVE = 1152, H_SYNC_START = 1181, H_SYNC_END = 1309,
	     H_TOTAL = 1504;
   parameter V_ACTIVE = 900, V_SYNC_START = 902, V_SYNC_END = 906,
	     V_TOTAL = 937;
   parameter WORDS_PER_LINE = 72;

   reg [15:0] vram[0:65535];		// 128K bytes
   reg 	      video_en, copy_en, int_en, int_active;
   reg [7:0]  copybase;
   integer    i;

   initial
     begin
	for (i = 0; i < 65536; i = i + 1)
	  vram[i] = 16'b0;
	video_en = 0;
	copy_en = 0;
	int_en = 0;
	int_active = 0;
	copybase = 0;
     end

   // ---- bus side ----
   wire       go = ~go_n;
   wire       wr = ~wel_n | ~weu_n;
   wire       copy_hit = copy_en & (addr[22:17] == copybase[6:1]);
   wire       fb_rd = go & decode & ~wr;
   wire       fb_wr = go & (decode | copy_hit) & wr;
   wire       cr_rd = go & decode_ctl & ~wr;
   wire       cr_wr = go & decode_ctl & wr;

   wire [15:0] cr = { video_en, copy_en, int_en, int_active, 4'b0, copybase };
   wire [15:0] fb_word = vram[addr[16:1]];

   assign datao = fb_rd ? fb_word : cr_rd ? cr : 16'bz;

   // vertical retrace seen from the bus clock
   reg 	       vb1, vb2, vb3;
   wire        in_vblank;

`ifdef video_debug
   always @(posedge clk)
     if (go & (decode | decode_ctl | copy_hit))
       $display("video: %s %s %x weu=%b wel=%b in=%x out=%x; %0t",
		wr ? "write" : "read ", decode_ctl ? "ctl" : "fb ",
		addr, ~weu_n, ~wel_n, datai, datao, $time);
`endif

   always @(posedge clk)
     begin
	if (fb_wr)
	  vram[addr[16:1]] <= { ~weu_n ? datai[15:8] : fb_word[15:8],
				~wel_n ? datai[7:0]  : fb_word[7:0] };
	if (cr_wr)
	  begin
	     if (~weu_n)
	       begin
		  video_en <= datai[15];
		  copy_en  <= datai[14];
		  int_en   <= datai[13];
	       end
	     if (~wel_n)
	       copybase <= datai[7:0];
	  end

	vb1 <= in_vblank;
	vb2 <= vb1;
	vb3 <= vb2;
	if (~int_en | (cr_wr & ~weu_n & ~datai[13]))
	  int_active <= 1'b0;
	else if (vb2 & ~vb3)
	  int_active <= 1'b1;
     end

   assign irq = int_active;

   // ---- video side ----
   reg [10:0] hcnt = 0;
   reg [9:0]  vcnt = 0;
   reg [15:0] shift = 0;
   reg [15:0] line_base = 0;		// word address of the current line
   reg 	      hs = 0, vs = 0, bl = 1, vid = 0;

   wire       h_act = (hcnt < H_ACTIVE);
   wire       v_act = (vcnt < V_ACTIVE);
   wire [15:0] scan_word = vram[line_base + {9'b0, hcnt[10:4]}];

   assign in_vblank = ~v_act;

   always @(posedge pixclk)
     begin
	if (hcnt == H_TOTAL - 1)
	  begin
	     hcnt <= 0;
	     if (vcnt == V_TOTAL - 1)
	       begin
		  vcnt <= 0;
		  line_base <= 0;
	       end
	     else
	       begin
		  vcnt <= vcnt + 10'd1;
		  if (v_act)
		    line_base <= line_base + WORDS_PER_LINE;
	       end
	  end
	else
	  hcnt <= hcnt + 11'd1;

	// a new word every 16 pixels, most significant bit first
	if (hcnt[3:0] == 4'd0)
	  shift <= scan_word;
	else
	  shift <= { shift[14:0], 1'b0 };

	// the pixel leaves one clock after its word was loaded, and the
	// sync and blank outputs are delayed to match
	vid <= h_act & v_act & video_en &
	       ~((hcnt[3:0] == 4'd0) ? scan_word[15] : shift[14]);
	bl  <= ~(h_act & v_act);
	hs  <= (hcnt >= H_SYNC_START) & (hcnt < H_SYNC_END);
	vs  <= (vcnt >= V_SYNC_START) & (vcnt < V_SYNC_END);
     end

   assign video = vid;
   assign blank = bl;
   assign hsync = hs;
   assign vsync = vs;

   // ---- simulation: write the picture as a portable bitmap ----
   task dump;
      integer f, x, y;
      reg [15:0] w;
      begin
	 f = $fopen("screen.pbm");
	 $fdisplay(f, "P1");
	 $fdisplay(f, "%0d %0d", H_ACTIVE, V_ACTIVE);
	 for (y = 0; y < V_ACTIVE; y = y + 1)
	   for (x = 0; x < WORDS_PER_LINE; x = x + 1)
	     begin
		w = vram[y * WORDS_PER_LINE + x];
		$fdisplay(f, "%b", w);
	     end
	 $fclose(f);
      end
   endtask

endmodule
