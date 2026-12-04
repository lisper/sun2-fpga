// sc_disk_sim.v - a disk for sc_core.v that is a file.  Simulation only.
//
// sim_blkstore holds the sectors: reads come from the image file, writes
// go to memory (the file is never changed, so every run starts from the
// same disk).  sd_card_model.v uses it as well.
//
// The image is `SC_DISK_IMAGE, by default regress_work/sunos_a.img (see
// regress.sh sunos).

`ifdef SC_DISK_IMAGE
`else
 `define SC_DISK_IMAGE "regress_work/sunos_a.img"
`endif

module sim_blkstore;
   parameter NSECT = 136000;	// sectors on the disk
   parameter NOVL = 16384;	// sectors that can be written (8 MB)

   reg [7:0]  sec [0:511];	// the sector read, or to be written
   reg [15:0] idx [0:NSECT-1];	// written sectors: place in ovl, plus 1
   reg [7:0]  ovl [0:NOVL*512-1];
   integer    fd, nov, nrd, nwr;
   integer    i, c, r, o;

   initial
     begin
	fd = $fopen(`SC_DISK_IMAGE, "rb");
	if (fd == 0)
	  begin
	     $display("sim_blkstore: cannot open %s", `SC_DISK_IMAGE);
	     $finish;
	  end
	nov = 0;
	nrd = 0;
	nwr = 0;
	for (i = 0; i < NSECT; i = i + 1)
	  idx[i] = 16'd0;
     end

   task rd;
      input [31:0] lba;
      begin
	 nrd = nrd + 1;
	 if (lba >= NSECT)
	   for (i = 0; i < 512; i = i + 1)
	     sec[i] = 8'h00;
	 else if (idx[lba] != 16'd0)
	   begin
	      o = (idx[lba] - 1) * 512;
	      for (i = 0; i < 512; i = i + 1)
		sec[i] = ovl[o + i];
	   end
	 else
	   begin
	      r = $fseek(fd, lba * 512, 0);
	      for (i = 0; i < 512; i = i + 1)
		begin
		   c = $fgetc(fd);
		   if (c < 0 || c > 255)
		     c = 0;
		   sec[i] = c[7:0];
		end
	   end
      end
   endtask

   task wr;
      input [31:0] lba;
      begin
	 nwr = nwr + 1;
	 if (lba < NSECT)
	   begin
	      if (idx[lba] == 16'd0)
		begin
		   if (nov >= NOVL)
		     begin
			$display("sim_blkstore: more than %0d sectors written", NOVL);
			$finish;
		     end
		   nov = nov + 1;
		   idx[lba] = nov;
		end
	      o = (idx[lba] - 1) * 512;
	      for (i = 0; i < 512; i = i + 1)
		ovl[o + i] = sec[i];
	   end
      end
   endtask
endmodule

module sc_disk_sim(input clk,
		   input 	    reset,
		   input 	    blk_rd,
		   input 	    blk_wr,
		   input [31:0]     blk_lba,
		   output reg 	    blk_done,
		   output reg 	    blk_err,
		   output reg [8:0] blk_addr,
		   output reg [7:0] blk_wdata,
		   output reg 	    blk_we,
		   input [7:0] 	    blk_rdata);

   sim_blkstore store();

   reg [2:0] 			    st;
   reg [9:0] 			    n;

   parameter IDLE = 3'd0, RD = 3'd1, W0 = 3'd2, W1 = 3'd3, W2 = 3'd4,
     DONE = 3'd5, WAIT = 3'd6;

   initial
     begin
	st = IDLE;
	blk_done = 0;
	blk_err = 0;
	blk_we = 0;
	blk_addr = 0;
	blk_wdata = 0;
	n = 0;
     end

   always @(posedge clk)
     if (reset)
       begin
	  st <= IDLE;
	  blk_done <= 1'b0;
	  blk_we <= 1'b0;
       end
     else
       case (st)
	 IDLE:
	   begin
	      n <= 10'd0;
	      if (blk_rd)
		begin
`ifdef sc_debug
		   $display("disk: read %0d; %0t", blk_lba, $time);
`endif
		   store.rd(blk_lba);
		   st <= RD;
		end
	      else if (blk_wr)
		begin
`ifdef sc_debug
		   $display("disk: write %0d; %0t", blk_lba, $time);
`endif
		   blk_addr <= 9'd0;
		   st <= W0;
		end
	   end
	 RD:				// one byte a clock into the buffer
	   if (n == 10'd512)
	     begin
		blk_we <= 1'b0;
		blk_done <= 1'b1;
		st <= DONE;
	     end
	   else
	     begin
		blk_addr <= n[8:0];
		blk_wdata <= store.sec[n[8:0]];
		blk_we <= 1'b1;
		n <= n + 10'd1;
	     end
	 W0:				// address out
	   st <= W1;
	 W1:				// the buffer reads
	   st <= W2;
	 W2:
	   begin
	      store.sec[n[8:0]] = blk_rdata;
	      if (n == 10'd511)
		begin
		   store.wr(blk_lba);
		   blk_done <= 1'b1;
		   st <= DONE;
		end
	      else
		begin
		   n <= n + 10'd1;
		   blk_addr <= n[8:0] + 9'd1;
		   st <= W0;
		end
	   end
	 DONE:
	   begin
	      blk_done <= 1'b0;
	      st <= WAIT;
	   end
	 WAIT:
	   if (!blk_rd && !blk_wr)
	     st <= IDLE;
	 default:
	   st <= IDLE;
       endcase

endmodule
