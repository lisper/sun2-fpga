// tb_sc.v - the SCSI board (sc_core.v) by itself
//
// A small stand-in for the CPU board drives the Multibus: register
// accesses the way the boot PROM's sc driver makes them, and a memory
// that answers the board's DMA cycles like the DVMA window does (bytes
// swapped as the CPU board swaps them).  What is read has to be what is
// in the disk image, what is written has to read back.
//
//   +define+sc_sd     the disk is sd_spi.v with sd_card_model.v
//   +define+sc_sd_v1  ... and the card is addressed in bytes (not SDHC)
//   (default)         the disk is sc_disk_sim.v
//
// regress.sh makes the image, regress_work/sc_test.img.
`timescale 1ns/1ns

`define SC_DISK_IMAGE "regress_work/sc_test.img"

`include "sc_core.v"
`include "sc_disk_sim.v"
`include "sd_spi.v"
`include "sd_card_model.v"

module tb;
   reg clk, reset;

   // the stand-in's side of the bus
   reg [19:0] b_addr;
   reg 	      b_bhen, b_mrdc, b_mwtc, b_busy, b_xack;
   reg [15:0] b_data;
   reg 	      b_data_oe;

   wire [19:0] s_addr;
   wire        s_bhen, s_addr_oe, s_data_oe, s_mrdc, s_mwtc, s_xack;
   wire        s_busy, s_cbrq, irq;
   wire [15:0] s_data;

   wire [19:0] addr = s_addr_oe ? s_addr : b_addr;
   wire        bhen = s_addr_oe ? s_bhen : b_bhen;
   wire        mrdc = s_addr_oe ? s_mrdc : b_mrdc;
   wire        mwtc = s_addr_oe ? s_mwtc : b_mwtc;
   wire [15:0] data = s_data_oe ? s_data : b_data_oe ? b_data : 16'h0000;

   wire        blk_rd, blk_wr, blk_done, blk_err, blk_we;
   wire [31:0] blk_lba;
   wire [8:0]  blk_addr;
   wire [7:0]  blk_wdata, blk_rdata;

   sc_core sc(.clk(clk), .reset(reset),
	      .mb_addr_i(addr), .mb_bhen_i(bhen), .mb_mrdc_i(mrdc),
	      .mb_mwtc_i(mwtc), .mb_data_i(data), .mb_xack_i(b_xack),
	      .mb_bprn_i(~b_busy), .mb_busy_i(b_busy | s_busy),
	      .mb_addr_o(s_addr), .mb_bhen_o(s_bhen), .mb_addr_oe(s_addr_oe),
	      .mb_data_o(s_data), .mb_data_oe(s_data_oe),
	      .mb_mrdc_o(s_mrdc), .mb_mwtc_o(s_mwtc), .mb_xack_o(s_xack),
	      .mb_busy_o(s_busy), .mb_cbrq_o(s_cbrq), .irq(irq),
	      .blk_rd(blk_rd), .blk_wr(blk_wr), .blk_lba(blk_lba),
	      .blk_done(blk_done), .blk_err(blk_err), .blk_addr(blk_addr),
	      .blk_wdata(blk_wdata), .blk_we(blk_we), .blk_rdata(blk_rdata));

`ifdef sc_sd
   wire        sd_cs_n, sd_sck, sd_mosi, sd_ready, sd_failed;
   tri1        sd_miso;

   sd_spi sd(.clk(clk), .reset(reset),
	     .blk_rd(blk_rd), .blk_wr(blk_wr), .blk_lba(blk_lba),
	     .blk_done(blk_done), .blk_err(blk_err), .blk_addr(blk_addr),
	     .blk_wdata(blk_wdata), .blk_we(blk_we), .blk_rdata(blk_rdata),
	     .sd_cs_n(sd_cs_n), .sd_sck(sd_sck), .sd_mosi(sd_mosi),
	     .sd_miso(sd_miso), .sd_ready(sd_ready), .sd_failed(sd_failed));

 `ifdef sc_sd_v1
   sd_card_model #(.SDHC(0)) card(.cs_n(sd_cs_n), .sck(sd_sck),
				  .mosi(sd_mosi), .miso(sd_miso));
 `else
   sd_card_model card(.cs_n(sd_cs_n), .sck(sd_sck), .mosi(sd_mosi),
		      .miso(sd_miso));
 `endif
`else
   sc_disk_sim disk(.clk(clk), .reset(reset),
		    .blk_rd(blk_rd), .blk_wr(blk_wr), .blk_lba(blk_lba),
		    .blk_done(blk_done), .blk_err(blk_err),
		    .blk_addr(blk_addr), .blk_wdata(blk_wdata),
		    .blk_we(blk_we), .blk_rdata(blk_rdata));
`endif

   always
     begin
	#50 clk = 0;
	#50 clk = 1;
     end

   // ---------------- memory behind the DVMA window ----------------
   // indexed by 68000 address
   reg [7:0] mem [0:262143];
   integer   ndma, nword;
   reg 	     nomem;		// do not answer: a DVMA bus error

   always @(posedge clk)
     if (s_addr_oe && (s_mrdc || s_mwtc) && !b_xack && !nomem)
       begin
	  repeat (3) @(posedge clk);
	  ndma = ndma + 1;
	  if (s_bhen)
	    begin
	       nword = nword + 1;
	       if (s_mwtc)
		 begin
		    mem[s_addr[17:0]] = s_data[15:8];
		    mem[s_addr[17:0] + 1] = s_data[7:0];
		 end
	       b_data = {mem[s_addr[17:0]], mem[s_addr[17:0] + 1]};
	    end
	  else
	    begin
	       if (s_mwtc)
		 mem[s_addr[17:0] ^ 18'd1] = s_data[7:0];
	       b_data = {8'h00, mem[s_addr[17:0] ^ 18'd1]};
	    end
	  b_data_oe = s_mrdc;
	  b_xack = 1;
	  while (s_mrdc || s_mwtc)
	    @(posedge clk);
	  b_data_oe = 0;
	  b_xack = 0;
       end

   // ---------------- processor bus cycles ----------------
   reg [15:0] rdata;

   task cycle;
      input [19:0] a;
      input 	   word;
      input 	   wr;
      input [15:0] d;
      begin
	 while (s_busy || s_cbrq)
	   @(posedge clk);
	 b_busy = 1;
	 @(posedge clk);
	 #1 b_addr = a;
	 b_bhen = word;
	 b_data = d;
	 b_data_oe = wr;
	 @(posedge clk);
	 #1 if (wr) b_mwtc = 1; else b_mrdc = 1;
	 while (!s_xack)
	   @(posedge clk);
	 @(negedge clk);
	 rdata = data;
	 @(posedge clk);
	 #1 b_mwtc = 0;
	 b_mrdc = 0;
	 b_data_oe = 0;
	 @(posedge clk);
	 #1 b_busy = 0;
	 @(posedge clk);
      end
   endtask

   // 68000 addresses: a byte at an even address is an odd Multibus byte
   task wr8;
      input [19:0] a;
      input [7:0]  d;
      cycle(a ^ 20'd1, 1'b0, 1'b1, {d, d});
   endtask

   task rd8;
      input [19:0] a;
      begin
	 cycle(a ^ 20'd1, 1'b0, 1'b0, 16'd0);
	 rdata = {8'h00, rdata[7:0]};
      end
   endtask

   task wr16;
      input [19:0] a;
      input [15:0] d;
      cycle(a, 1'b1, 1'b1, d);
   endtask

   task rd16;
      input [19:0] a;
      cycle(a, 1'b1, 1'b0, 16'd0);
   endtask

   parameter SC = 20'h80000;
   integer   errors, checks;

   task fail;
      input [8*40:1] what;
      begin
	 errors = errors + 1;
	 $display("tb_sc: %0s; %0t", what, $time);
      end
   endtask

   // wait for bits in the icr, like the PROM's sc_wait
   reg tmo;
   integer w;
   task waitfor;
      input [15:0] bits;
      begin
	 tmo = 0;
	 w = 0;
	 rd16(SC + 4);
	 while ((rdata & bits) != bits && !tmo)
	   begin
	      w = w + 1;
	      if (w > 40000 || rdata[14])
		tmo = 1;
	      else
		rd16(SC + 4);
	   end
      end
   endtask

   // one SCSI command the way the PROM does it: select target 0, the
   // command bytes, the data by DMA, then status and message
   reg [7:0] st, msg;
   reg [15:0] resid;
   reg 	      berr;
   reg [7:0]  cdb [0:5];
   integer    k;

   task scsi;
      input [7:0]  c0;
      input [20:0] lba;
      input [7:0]  n;
      input [19:0] ma;
      input [15:0] count;
      input [15:0] mode;	// icr while the command runs
      begin
	 cdb[0] = c0;
	 cdb[1] = {3'd0, lba[20:16]};
	 cdb[2] = lba[15:8];
	 cdb[3] = lba[7:0];
	 cdb[4] = n;
	 cdb[5] = 8'h00;
	 berr = 0;
	 st = 8'hff;
	 wr8(SC + 0, 8'h01);
	 wr16(SC + 4, 16'h0020);
	 waitfor(16'h0040);
	 if (tmo) fail("no BSY after select");
	 wr16(SC + 4, mode);
	 wr16(SC + 8, {12'd0, ma[19:16]});
	 wr16(SC + 10, ma[15:0]);
	 wr16(SC + 12, ~count);
	 for (k = 0; k < 6; k = k + 1)
	   begin
	      waitfor(16'h0800);
	      if (tmo || rdata[10:8] != 3'b010) fail("not in command phase");
	      wr8(SC + 2, cdb[k]);
	   end
	 waitfor(16'h1000);
	 berr = rdata[14];
	 if (tmo && !berr) fail("no interrupt request");
	 if (!berr)
	   begin
	      waitfor(16'h0800);
	      if (rdata[10:8] != 3'b011) fail("not in status phase");
	      rd8(SC + 2);
	      st = rdata[7:0];
	      waitfor(16'h0800);
	      if (rdata[10:8] != 3'b111) fail("not in message phase");
	      rd8(SC + 2);
	      msg = rdata[7:0];
	      rd16(SC + 4);
	      if (rdata[6]) fail("bus not free after the message");
	   end
	 rd16(SC + 12);
	 resid = ~rdata;
      end
   endtask

   // ---------------- the image, read directly ----------------
   integer fd, c, r, j;
   reg [7:0] want [0:8191];

   task expectd;
      input [31:0] lba;
      input [31:0] nbytes;
      begin
	 r = $fseek(fd, lba * 512, 0);
	 for (j = 0; j < nbytes; j = j + 1)
	   begin
	      c = $fgetc(fd);
	      want[j] = c[7:0];
	   end
      end
   endtask

   task compare;
      input [19:0]   ma;
      input [31:0]   nbytes;
      input [8*40:1] what;
      integer 	     bad;
      begin
	 bad = 0;
	 for (j = 0; j < nbytes; j = j + 1)
	   if (mem[ma + j] !== want[j])
	     begin
		if (bad == 0)
		  $display("tb_sc: %0s: byte %0d is %x, should be %x",
			   what, j, mem[ma + j], want[j]);
		bad = bad + 1;
	     end
	 checks = checks + 1;
	 if (bad != 0)
	   fail(what);
      end
   endtask

   integer i;

   initial
     begin
	$timeformat(-9, 0, "ns", 7);
	errors = 0; checks = 0; ndma = 0; nword = 0; nomem = 0;
	b_addr = 0; b_bhen = 0; b_mrdc = 0; b_mwtc = 0; b_busy = 0;
	b_xack = 0; b_data = 0; b_data_oe = 0;
	for (i = 0; i < 262144; i = i + 1)
	  mem[i] = 8'hee;
	fd = $fopen(`SC_DISK_IMAGE, "rb");
	reset = 1;
	repeat (4) @(posedge clk);
	#1 reset = 0;
	repeat (4) @(posedge clk);

	// SCSI bus reset, as every driver starts
	wr16(SC + 4, 16'h0010);
	wr16(SC + 4, 16'h0000);
	rd16(SC + 4);
	checks = checks + 1;
	if (rdata != 16'h0000) fail("icr not 0 after reset");

	// a target that is not there
	wr8(SC + 0, 8'h02);
	wr16(SC + 4, 16'h0020);
	rd16(SC + 4);
	checks = checks + 1;
	if (rdata[6]) fail("target 1 answered");
	wr16(SC + 4, 16'h0000);

	// test unit ready
	scsi(8'h00, 0, 0, 0, 0, 16'h0006);
	checks = checks + 1;
	if (st != 8'h00) fail("test unit ready");

	// one sector, word DMA
	scsi(8'h08, 21'd0, 8'd1, 20'h02000, 16'd512, 16'h0006);
	expectd(0, 512);
	compare(20'h02000, 512, "read sector 0, word DMA");
	checks = checks + 1;
	if (st != 0 || resid != 0) fail("read sector 0: status or count");
	checks = checks + 1;
	if (nword != 256 || ndma != 256) fail("word DMA did not move words");

	// three sectors to an odd address, byte DMA
	scsi(8'h08, 21'd17, 8'd3, 20'h03001, 16'd1536, 16'h0002);
	expectd(17, 1536);
	compare(20'h03001, 1536, "read 3 sectors, byte DMA");
	checks = checks + 1;
	if (mem[20'h03000] !== 8'hee || mem[20'h03601] !== 8'hee)
	  fail("byte DMA wrote outside the buffer");

	// word mode asked for, odd address: bytes
	scsi(8'h08, 21'd40, 8'd1, 20'h05001, 16'd512, 16'h0006);
	expectd(40, 512);
	compare(20'h05001, 512, "read to an odd address in word mode");

	// write two sectors and read them back
	for (i = 0; i < 1024; i = i + 1)
	  begin
	     mem[20'h08000 + i] = (i * 7 + 3) ^ (i >> 8);
	     want[i] = (i * 7 + 3) ^ (i >> 8);
	  end
	scsi(8'h0a, 21'd1000, 8'd2, 20'h08000, 16'd1024, 16'h0006);
	checks = checks + 1;
	if (st != 0 || resid != 0) fail("write: status or count");
	scsi(8'h08, 21'd1000, 8'd2, 20'h0a000, 16'd1024, 16'h0006);
	compare(20'h0a000, 1024, "write 2 sectors, read back");
	// ... and the sector after them is still the image's
	scsi(8'h08, 21'd1002, 8'd1, 20'h0a000, 16'd512, 16'h0002);
	expectd(1002, 512);
	compare(20'h0a000, 512, "sector after the written ones");

	// byte DMA write
	for (i = 0; i < 512; i = i + 1)
	  begin
	     mem[20'h0c001 + i] = 8'h5a ^ i;
	     want[i] = 8'h5a ^ i;
	  end
	scsi(8'h0a, 21'd7, 8'd1, 20'h0c001, 16'd512, 16'h0002);
	scsi(8'h08, 21'd7, 8'd1, 20'h0d000, 16'd512, 16'h0006);
	compare(20'h0d000, 512, "byte DMA write, read back");

	// a command the disk does not have, then request sense
	scsi(8'h12, 0, 0, 0, 0, 16'h0006);
	checks = checks + 1;
	if (st != 8'h02) fail("inquiry should be a check condition");
	scsi(8'h03, 0, 8'd4, 20'h0e000, 16'd4, 16'h0002);
	checks = checks + 1;
	if (st != 0 || mem[20'h0e000] !== 8'h20 || mem[20'h0e001] !== 8'h00)
	  fail("request sense");

	// read without DMA: the data register, a byte at a time
	wr8(SC + 0, 8'h01);
	wr16(SC + 4, 16'h0020);
	wr16(SC + 4, 16'h0000);
	cdb[0] = 8'h08; cdb[1] = 0; cdb[2] = 0; cdb[3] = 8'd3; cdb[4] = 1;
	cdb[5] = 0;
	for (k = 0; k < 6; k = k + 1)
	  begin
	     waitfor(16'h0800);
	     wr8(SC + 2, cdb[k]);
	  end
	expectd(3, 512);
	for (i = 0; i < 512; i = i + 1)
	  begin
	     waitfor(16'h0800);
	     if (rdata[10:8] != 3'b001) fail("not in data in phase");
	     rd8(SC + 0);
	     mem[20'h0f000 + i] = rdata[7:0];
	  end
	compare(20'h0f000, 512, "read through the data register");
	waitfor(16'h0800);
	rd8(SC + 2);
	checks = checks + 1;
	if (rdata[7:0] != 0) fail("status after the polled read");
	waitfor(16'h0800);
	rd8(SC + 2);

	// interrupt
	checks = checks + 1;
	if (irq) fail("interrupt without enable");
	wr8(SC + 0, 8'h01);
	wr16(SC + 4, 16'h0020);
	wr16(SC + 4, 16'h0001);
	for (k = 0; k < 6; k = k + 1)
	  wr8(SC + 2, 8'h00);
	repeat (4) @(posedge clk);
	checks = checks + 1;
	if (!irq) fail("no interrupt after test unit ready");
	rd16(SC + 4);
	repeat (2) @(posedge clk);
	checks = checks + 1;
	if (irq) fail("interrupt not cleared by reading the icr");
	rd8(SC + 2);
	rd8(SC + 2);
	wr16(SC + 4, 16'h0000);

	// DMA to memory that does not answer
	nomem = 1;
	scsi(8'h08, 21'd0, 8'd1, 20'h30000, 16'd512, 16'h0006);
	nomem = 0;
	checks = checks + 1;
	if (!berr) fail("no bus error bit for a DMA time out");
	wr16(SC + 4, 16'h0010);
	wr16(SC + 4, 16'h0000);

	// ... and the board still works
	scsi(8'h08, 21'd99, 8'd2, 20'h02000, 16'd1024, 16'h0006);
	expectd(99, 1024);
	compare(20'h02000, 1024, "read after the bus error");

	if (errors == 0)
	  $display("PASS: sc, %0d checks", checks);
	else
	  $display("FAIL: sc, %0d of %0d checks wrong", errors, checks);
	$finish;
     end

   initial
     begin
	#2000000000;
	$display("FAIL: sc, the test did not finish");
	$finish;
     end

endmodule
