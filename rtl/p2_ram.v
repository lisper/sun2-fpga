// The memory size is `P2_RAM_BYTES (default 512 KB; up to 4 MB).
// +define+p2_quiet leaves out the message for every access.
`ifdef P2_RAM_BYTES
`else
 `define P2_RAM_BYTES 524288
`endif

module p2_ram(input clk,
	      input [22:0] addr,
	      input 	   decode,
	      input 	   wel_n,
	      input 	   weu_n,
	      input 	   rw_n,
	      input 	   go_n, 
	      inout 	   wait_n,
	      input [15:0] datai,
	      inout [15:0] datao);

   wire wr_en, en;
   // either strobe makes it a write (a byte write has only one)
   assign wr_en = ~wel_n | ~weu_n;
   assign en = ~go_n;
   
   // for sim only
   reg [7:0] ramh[0:`P2_RAM_BYTES/2-1];
   reg [7:0] raml[0:`P2_RAM_BYTES/2-1];
   reg [15:0] do = 0;

   wire [21:0] b_addr;
   assign b_addr = addr[22:1];
   
   always @(posedge clk)
     begin
	if (en && wr_en)
	  begin
	     if (addr < `P2_RAM_BYTES)
	       begin
		  if (~wel_n)
		    raml[b_addr] <= datai[7:0];
		  if (~weu_n)
		    ramh[b_addr] <= datai[15:8];
	       end
`ifndef p2_quiet
	     if (~wel_n && ~weu_n)
	       $display("p2_ram: %x <- %x", addr, datai);
	     else
	       if (~wel_n)
		 $display("p2_ram: %x <- %x (b)", addr, datai[7:0]);
	       else
		 if (~weu_n)
		   $display("p2_ram: %x <- %x (b)", addr, datai[15:8]);
`endif
	  end
     end

   always @(posedge clk)
     begin
	if (en && ~wr_en)
	  begin
	     if (addr < `P2_RAM_BYTES)
	       begin
		  do <= { ramh[b_addr], raml[b_addr] };
`ifndef p2_quiet
		  $display("p2_ram: %x -> %x", addr, { ramh[b_addr], raml[b_addr] });
`endif
	       end
	     else
	       if (addr < 4096*1024)
		 begin
		    do <= 16'hffff;
`ifndef p2_quiet
		    $display("p2_ram: %x -> %x", addr, 16'hffff);
`endif
		 end
	  end
     end

   // The read is not clocked: the CPU board only enables the P2 data
   // buffers (go) in S6 and the processor latches the data at the end
   // of S6, so a registered output would arrive a cycle late.
   wire [15:0] rdata;
   assign rdata = { ramh[b_addr], raml[b_addr] };
   // Only drive the bus for addresses that are memory.  (This used to
   // answer every P2 read, with ffff outside its range, which fought
   // with the frame buffer and the keyboard SCC.)
   assign datao = (en & ~wr_en & (addr < `P2_RAM_BYTES)) ? rdata : 16'bz;
   
endmodule
