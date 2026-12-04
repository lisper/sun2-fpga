// sd_card_model.v - an SD card in SPI mode, for simulation
//
// Enough of a card for sd_spi.v: CMD0, CMD8, CMD55/ACMD41 (idle for the
// first two tries), CMD58, CMD16, CMD17 and CMD24.  SPI mode 0: MOSI is
// sampled on the rising edge of SCK, MISO changes on the falling edge.
// With SDHC = 1 the card is addressed in blocks, otherwise in bytes.
// The sectors are those of sim_blkstore (sc_disk_sim.v).

module sd_card_model(input cs_n,
		     input  sck,
		     input  mosi,
		     output miso);

   parameter SDHC = 1;

   sim_blkstore store();

   reg [7:0] rx, tx;
   reg [2:0] bitn;
   reg [7:0] txq [0:1023];
   integer   head, tail;
   reg [47:0] cmdbuf;
   integer    ncmd;
   reg 	      idle_f, acmd, inited;
   integer    tries;
   integer    wstate;		// 0 none, 1 wait for token, 2 data
   integer    wn;
   reg [31:0] waddr;
   integer    i;
   integer    ncmds;

   assign miso = cs_n ? 1'bz : tx[7];

   initial
     begin
	rx = 0; tx = 8'hff; bitn = 0;
	head = 0; tail = 0;
	ncmd = 0; idle_f = 0; acmd = 0; inited = 0; tries = 0;
	wstate = 0; wn = 0; waddr = 0; ncmds = 0;
     end

   task put;
      input [7:0] b;
      begin
	 txq[tail] = b;
	 tail = (tail + 1) % 1024;
      end
   endtask

   function [31:0] lba_of;
      input [31:0] a;
      lba_of = SDHC ? a : (a >> 9);
   endfunction

   task docmd;
      reg [5:0]  c;
      reg [31:0] a;
      begin
	 c = cmdbuf[45:40];
	 a = cmdbuf[39:8];
	 ncmds = ncmds + 1;
`ifdef sd_debug
	 $display("sdcard: cmd%0d %x; %0t", c, a, $time);
`endif
	 put(8'hff);			// one byte before the response
	 if (acmd && c == 6'd41)
	   begin
	      tries = tries + 1;
	      if (tries > 2)
		begin
		   idle_f = 0;
		   inited = 1;
		end
	      put({7'd0, idle_f});
	   end
	 else
	   case (c)
	     6'd0:
	       begin
		  idle_f = 1; inited = 0; tries = 0;
		  put(8'h01);
	       end
	     6'd8:
	       begin
		  put({7'd0, idle_f});
		  put(8'h00); put(8'h00); put(8'h01); put(a[7:0]);
	       end
	     6'd55:
	       put({7'd0, idle_f});
	     6'd58:
	       begin
		  put({7'd0, idle_f});
		  put(SDHC ? 8'hc0 : 8'h80);
		  put(8'hff); put(8'h80); put(8'h00);
	       end
	     6'd16:
	       put(8'h00);
	     6'd17:
	       if (!inited)
		 put(8'h05);
	       else
		 begin
		    put(8'h00);
		    put(8'hff);
		    put(8'hfe);
		    store.rd(lba_of(a));
		    for (i = 0; i < 512; i = i + 1)
		      put(store.sec[i]);
		    put(8'h12); put(8'h34);
		 end
	     6'd24:
	       if (!inited)
		 put(8'h05);
	       else
		 begin
		    put(8'h00);
		    waddr = lba_of(a);
		    wstate = 1;
		 end
	     default:
	       put({5'd0, 1'b1, 1'b0, idle_f});	// illegal command
	   endcase
	 acmd = (c == 6'd55);
      end
   endtask

   // a byte has arrived
   task dobyte;
      input [7:0] b;
      begin
	 if (wstate == 1)
	   begin
	      if (b == 8'hfe)
		begin
		   wstate = 2;
		   wn = 0;
		end
	   end
	 else if (wstate == 2)
	   begin
	      if (wn < 512)
		store.sec[wn] = b;
	      wn = wn + 1;
	      if (wn == 514)
		begin
		   store.wr(waddr);
		   wstate = 0;
		   put(8'he5);		// data accepted
		   put(8'h00);		// busy
		   put(8'h00);
		end
	   end
	 else if (ncmd == 0)
	   begin
	      if (b[7:6] == 2'b01)
		begin
		   cmdbuf = {40'd0, b};
		   ncmd = 1;
		end
	   end
	 else
	   begin
	      cmdbuf = {cmdbuf[39:0], b};
	      ncmd = ncmd + 1;
	      if (ncmd == 6)
		begin
		   ncmd = 0;
		   docmd;
		end
	   end
      end
   endtask

   always @(posedge sck)
     if (!cs_n)
       begin
	  rx = {rx[6:0], mosi};
	  bitn = bitn + 3'd1;
	  if (bitn == 3'd0)
	    dobyte(rx);
       end

   always @(negedge sck)
     if (!cs_n)
       begin
	  if (bitn == 3'd0)
	    begin
	       if (head != tail)
		 begin
		    tx = txq[head];
		    head = (head + 1) % 1024;
		 end
	       else
		 tx = 8'hff;
	    end
	  else
	    tx = {tx[6:0], 1'b1};
       end

   always @(posedge cs_n)
     begin
	bitn = 0;
	tx = 8'hff;
     end

endmodule
