// tb_ie.v - the Ethernet board (mie.v, i82586.v) by itself
//
// A stand-in for the CPU board drives the Multibus the way the SunOS
// "ie" driver does: probe, reset, page map, SCP/ISCP/SCB, channel
// attention, commands, receive descriptors.  A stand-in for the
// transceiver watches what the board sends (preamble, CRC), sends
// frames to it and makes collisions.
//
//   iverilog -o tb_ie.vvp tb_ie.v && vvp tb_ie.vvp
//   cver tb_ie.v
//   (Verilator: --binary --timing -Wno-fatal --top-module tb)
//
// +define+ie_fastclk  the board's clock is 25 MHz instead of 10
// +define+ie_rmii     the board has RMII (i82586_rmii.v) and the PHY
//                     model is rmii_phy_model.v; with ie_100 as well
//                     at 100 Mbit, the board's clock then 55 MHz
// +define+ie_rgmii    the board has RGMII (i82586_rgmii.v), 10 Mbit, and
//                     the PHY model is rgmii_phy_model.v
// +define+ie_alwaysfdx  the PHY says full duplex from the start (ie_rgmii)
// +define+ie_nocol    leave out the collision test (ie_rmii, ie_rgmii)
// +define+ie_duplex   with ie_mii, ie_rmii or ie_rgmii: the full duplex
//                     check too
// +define+ie_mii      the board has an MII (i82586_mii.v); a PHY model
//                     (mii_phy_model.v) sits between it and the wire
`timescale 1ns/1ns

`include "i82586_fifo.v"
`include "i82586_tx.v"
`include "i82586_rx.v"
`include "i82586_ctl.v"
`include "i82586.v"
`include "i82586_tx_mii.v"
`include "i82586_rx_mii.v"
`include "i82586_mii.v"
`include "mii_phy_model.v"
`include "i82586_rmii.v"
`include "rmii_phy_model.v"
`include "i82586_rgmii.v"
`include "rgmii_phy_model.v"
`include "mie.v"

module tb;
   parameter [19:0] CSR = 20'h88000;
   parameter [19:0] MEM = 20'ha0000;
   parameter [23:0] BASE = 24'h000800;    // of the control blocks
   // offsets from BASE
   parameter [15:0] SCB = 16'h0020, CB0 = 16'h0040, CB1 = 16'h0050,
		    CB2 = 16'h0070, TCB = 16'h00a0, TBD0 = 16'h00c0,
		    TBD1 = 16'h00d0, MCB = 16'h00e0,
		    RFD0 = 16'h0200, RFD1 = 16'h0220, RFD2 = 16'h0240,
		    RBD0 = 16'h0280, RBD1 = 16'h0290, RBD2 = 16'h02a0,
		    RBD3 = 16'h02b0;
   // buffers, absolute
   parameter [23:0] TB0 = 24'h002001, TB1 = 24'h002100,
		    RB0 = 24'h003000, RB1 = 24'h003101, RB2 = 24'h003200,
		    RB3 = 24'h003800;

   reg clk, reset, txc, rxc;
   reg [19:0] b_addr;
   reg 	      b_bhen, b_mrdc, b_mwtc;
   reg [15:0] b_data;
   wire [15:0] s_data;
   wire        s_data_oe, s_xack, irq;
   wire        txd, rts_n;
   wire        mii_tx_clk, mii_tx_en, mii_rx_clk, mii_rx_dv, mii_rx_er;
   wire        mii_crs, mii_col;
   wire [3:0]  mii_txd, mii_rxd;
   reg 	       base, gclk;
   wire        rg_txc, rg_tx_ctl, rg_rxc, rg_rx_ctl;
   wire [3:0]  rg_txd, rg_rxd;
   wire        phy_link, phy_speed100, phy_speed1000, phy_fdx;
   wire        ref_clk, sclk, rmii_tx_en, rmii_crs_dv, rmii_rx_er;
   wire [1:0]  rmii_txd, rmii_rxd;
   reg 	       w_rxd, w_send, cdt_n;
   reg 	       fdx;
   reg 	       rts_d;

   // the transceiver: the board hears its own carrier and data.  (Not
   // in full duplex: then the two directions are separate.)
   wire        crs_n = ~(w_send | (~rts_n & ~fdx));
   wire        rxd = w_send ? w_rxd : fdx ? 1'b1 : txd;

   mie #(.CSR_BASE(CSR), .MEM_HI(MEM[19:16]), .ETHER(48'h080020010203))
   dut(.clk(clk), .reset(reset),
       .mb_addr_i(b_addr), .mb_bhen_i(b_bhen), .mb_mrdc_i(b_mrdc),
       .mb_mwtc_i(b_mwtc), .mb_data_i(b_data), .mb_data_o(s_data),
       .mb_data_oe(s_data_oe), .mb_xack_o(s_xack), .irq(irq),
`ifdef ie_rgmii
       .gclk(gclk), .rgmii_txc(rg_txc), .rgmii_txd(rg_txd),
       .rgmii_tx_ctl(rg_tx_ctl), .rgmii_rxc(rg_rxc), .rgmii_rxd(rg_rxd),
       .rgmii_rx_ctl(rg_rx_ctl), .phy_link(phy_link),
       .phy_speed100(phy_speed100), .phy_speed1000(phy_speed1000),
       .phy_fdx(phy_fdx));

   // a PHY between the board's RGMII and the wire.  It reports half
   // duplex, or full duplex with ie_duplex: this MAC takes the duplex
   // from the PHY.
 `ifdef ie_duplex
   rgmii_phy_model #(.FDX(1))
 `else
   rgmii_phy_model
 `endif
   phy(.txc10(txc), .txd(txd), .rts_n(rts_n),
       .rxc10(rxc), .rxd(rxd), .crs_n(crs_n),
       .rgmii_txc(rg_txc), .rgmii_txd(rg_txd), .rgmii_tx_ctl(rg_tx_ctl),
       .rgmii_rxc(rg_rxc), .rgmii_rxd(rg_rxd), .rgmii_rx_ctl(rg_rx_ctl));
`else
`ifdef ie_rmii
       .ref_clk(ref_clk), .rmii_txd(rmii_txd), .rmii_tx_en(rmii_tx_en),
       .rmii_rxd(rmii_rxd), .rmii_crs_dv(rmii_crs_dv),
       .rmii_rx_er(rmii_rx_er),
 `ifdef ie_100
       .speed100(1'b1),
 `else
       .speed100(1'b0),
 `endif
       .fdx(fdx));

   // a PHY between the board's RMII and the wire; the wire's clocks
   // come from it
 `ifdef ie_100
   rmii_phy_model #(.SPEED100(1))
 `else
   rmii_phy_model
 `endif
   phy(.base(base), .ref_clk(ref_clk), .sclk(sclk),
       .txd(txd), .rts_n(rts_n), .rxd(rxd), .crs_n(crs_n),
       .rmii_txd(rmii_txd), .rmii_tx_en(rmii_tx_en),
       .rmii_rxd(rmii_rxd), .rmii_crs_dv(rmii_crs_dv),
       .rmii_rx_er(rmii_rx_er));
`else
`ifdef ie_mii
       .mii_tx_clk(mii_tx_clk), .mii_txd(mii_txd), .mii_tx_en(mii_tx_en),
       .mii_rx_clk(mii_rx_clk), .mii_rxd(mii_rxd), .mii_rx_dv(mii_rx_dv),
       .mii_rx_er(mii_rx_er), .mii_crs(mii_crs), .mii_col(mii_col),
       .fdx(fdx));

   // a PHY between the board's MII and the wire
   mii_phy_model phy(.txc(txc), .txd(txd), .rts_n(rts_n),
		     .rxc(rxc), .rxd(rxd), .crs_n(crs_n), .cdt_n(cdt_n),
		     .mii_tx_clk(mii_tx_clk), .mii_txd(mii_txd),
		     .mii_tx_en(mii_tx_en), .mii_rx_clk(mii_rx_clk),
		     .mii_rxd(mii_rxd), .mii_rx_dv(mii_rx_dv),
		     .mii_rx_er(mii_rx_er), .mii_crs(mii_crs),
		     .mii_col(mii_col));
`else
       .txc(txc), .txd(txd), .rts_n(rts_n),
       .rxc(rxc), .rxd(rxd), .crs_n(crs_n), .cdt_n(cdt_n));
`endif
`endif
`endif

`ifdef ie_fastclk
   always #20 clk = ~clk;
`else
 `ifdef ie_100
   always #9 clk = ~clk;
 `else
   always #50 clk = ~clk;
 `endif
`endif
   initial gclk = 0;
   always #10 gclk = ~gclk;
`ifdef ie_rmii
   initial base = 0;
   always #5 base = ~base;
   always @(sclk) begin txc = sclk; rxc = sclk; end
`else
   always #50 txc = ~txc;
   initial begin rxc = 0; #37; forever #50 rxc = ~rxc; end
`endif

   always @(negedge txc) rts_d <= ~rts_n;

`ifdef ie_debug
   always @(posedge clk)
     if (dut.m_ack)
       $display("%0t chip %s %06x be=%b %04x", $time, dut.m_wr ? "wr" : "rd",
		dut.m_addr, dut.m_be, dut.m_wr ? dut.m_wdata : dut.m_rdata);
`endif

   integer    checks, errors;
   task chk;
      input ok;
      input [8*40:1] what;
      begin
	 checks = checks + 1;
	 if (ok !== 1'b1) begin
	    errors = errors + 1;
	    $display("IE: FAIL %0s (at %0t)", what, $time);
	 end
      end
   endtask

   // ---------------- CRC ----------------
   function [31:0] crc8;
      input [31:0] c;
      input [7:0]  d;
      integer 	   i;
      reg [31:0]   x;
      begin
	 x = c;
	 for (i = 0; i < 8; i = i + 1)
	   x = (x[0] ^ d[i]) ? ((x >> 1) ^ 32'hedb88320) : (x >> 1);
	 crc8 = x;
      end
   endfunction

   // ---------------- what the board sends ----------------
   reg [7:0]  mon [0:2047];
   integer    mon_len, mon_frames, mon_pre, mon_bits, mon_jams;
   reg 	      mon_crc_ok, mon_in, mon_sfd, mon_last;
   reg [7:0]  mon_sh;
   reg [31:0] mon_crc;
   integer    mi;

   always @(posedge txc) begin
      if (!rts_n) begin
	 if (!mon_in) begin
	    mon_in = 1; mon_sfd = 0; mon_pre = 0; mon_len = 0; mon_bits = 0;
	    mon_last = 0;
	 end
	 if (!mon_sfd) begin
	    mon_pre = mon_pre + 1;
	    if (mon_last && txd)
	      mon_sfd = 1;
	    mon_last = txd;
	 end
	 else begin
	    mon_sh = {txd, mon_sh[7:1]};
	    mon_bits = mon_bits + 1;
	    if (mon_bits == 8) begin
	       mon[mon_len] = mon_sh;
	       mon_len = mon_len + 1;
	       mon_bits = 0;
	    end
	 end
      end
      else if (mon_in) begin
	 mon_in = 0;
	 mon_crc = 32'hffffffff;
	 for (mi = 0; mi < mon_len; mi = mi + 1)
	   mon_crc = crc8(mon_crc, mon[mi]);
	 mon_crc_ok = (mon_crc == 32'hdebb20e3) && mon_bits == 0;
	 if (mon_crc_ok)
	   mon_frames = mon_frames + 1;
	 else
	   mon_jams = mon_jams + 1;
`ifdef ie_debug
	 $display("%0t wire: %0d bytes, %0d bits over, preamble %0d, crc %0s",
		  $time, mon_len, mon_bits, mon_pre, mon_crc_ok ? "ok" : "bad");
`endif
      end
   end

   // ---------------- what the wire sends ----------------
   reg [7:0]  snd [0:2047];
   integer    si, sb;
   reg [31:0] snd_crc;

   task snd_bit;
      input v;
      begin
	 @(posedge rxc);
	 w_rxd = v;
      end
   endtask

   task snd_byte;
      input [7:0] v;
      begin
	 for (sb = 0; sb < 8; sb = sb + 1)
	   snd_bit(v[sb]);
      end
   endtask

   // len bytes from snd[], then the CRC (wrong when bad is set), then
   // extra dribble bits
   task send_frame;
      input [31:0] len;
      input 	    bad;
      input [31:0] dribble;
      begin
	 @(posedge rxc);
	 w_send = 1;
	 for (si = 0; si < 62; si = si + 1)
	   snd_bit(~si[0]);
	 snd_bit(1); snd_bit(1);
	 snd_crc = 32'hffffffff;
	 for (si = 0; si < len; si = si + 1) begin
	    snd_byte(snd[si]);
	    snd_crc = crc8(snd_crc, snd[si]);
	 end
	 snd_crc = ~snd_crc;
	 if (bad) snd_crc = snd_crc ^ 32'h00010000;
	 snd_byte(snd_crc[7:0]); snd_byte(snd_crc[15:8]);
	 snd_byte(snd_crc[23:16]); snd_byte(snd_crc[31:24]);
	 for (si = 0; si < dribble; si = si + 1)
	   snd_bit(1);
	 @(posedge rxc);
	 w_send = 0;
	 w_rxd = 1;
	 repeat (120) @(posedge rxc);
      end
   endtask

   // a frame: destination, source 02:..:99, type 0x0800, len-14 bytes
   task make_frame;
      input [47:0] dst;
      input [31:0] len;
      input [7:0]  seed;
      integer 	   i;
      begin
	 snd[0] = dst[47:40]; snd[1] = dst[39:32]; snd[2] = dst[31:24];
	 snd[3] = dst[23:16]; snd[4] = dst[15:8]; snd[5] = dst[7:0];
	 snd[6] = 8'h02; snd[7] = 8'h60; snd[8] = 8'h8c; snd[9] = 8'h11;
	 snd[10] = 8'h22; snd[11] = 8'h99;
	 snd[12] = 8'h08; snd[13] = 8'h00;
	 for (i = 14; i < len; i = i + 1)
	   snd[i] = seed + i * 7;
      end
   endtask

   // ---------------- the processor's side ----------------
   reg [15:0] rdv;
   reg [7:0]  csr_ie;

   task mb_cycle;
      input [19:0] a;
      input 	   bhen;
      input 	   wr;
      input [15:0] d;
      begin
	 @(posedge clk); #3;
	 b_addr = a; b_bhen = bhen; b_data = d;
	 @(posedge clk); #3;
	 if (wr) b_mwtc = 1; else b_mrdc = 1;
	 @(posedge clk);
	 while (!s_xack) @(posedge clk);
	 rdv = s_data;
	 #3;
	 b_mwtc = 0; b_mrdc = 0;
	 @(posedge clk);
	 while (s_xack) @(posedge clk);
      end
   endtask

   // 68000 accesses: a word goes as it is, a byte at address a is the
   // Multibus byte a^1 on the low data lines
   task w16; input [19:0] a; input [15:0] d; mb_cycle(a, 1'b1, 1'b1, d); endtask
   task r16; input [19:0] a; mb_cycle(a, 1'b1, 1'b0, 16'h0000); endtask
   task w8;  input [19:0] a; input [7:0] d;
      mb_cycle(a ^ 20'd1, 1'b0, 1'b1, {8'h00, d}); endtask
   task r8;  input [19:0] a;
      begin mb_cycle(a ^ 20'd1, 1'b0, 1'b0, 16'h0000); rdv = {8'h00, rdv[7:0]}; end
   endtask

   // the chip's memory through the window (pages mapped 1:1, swab on):
   // a little endian word at chip address a
   task cw; input [23:0] a; input [15:0] d;
      w16(MEM + a[19:0], {d[7:0], d[15:8]}); endtask
   task cr; input [23:0] a;
      begin r16(MEM + a[19:0]); rdv = {rdv[7:0], rdv[15:8]}; end
   endtask
   task cwb; input [23:0] a; input [7:0] d; w8(MEM + a[19:0], d); endtask
   task crb; input [23:0] a; r8(MEM + a[19:0]); endtask
   // ... at an offset from the control block base
   task ow; input [15:0] o; input [15:0] d; cw(BASE + o, d); endtask
   task ord; input [15:0] o; cr(BASE + o); endtask

   task ca;
      begin
	 w8(CSR + 20'h840, 8'h60 | csr_ie);  // noloop, CA
	 w8(CSR + 20'h840, 8'h40 | csr_ie);
      end
   endtask

   // give the SCB a command and wait until the chip has taken it
   integer   wn;
   task scb_cmd;
      input [15:0] c;
      begin
	 ow(SCB + 16'd2, c);
	 ca;
	 wn = 0;
	 ord(SCB + 16'd2);
	 while (rdv != 16'h0000 && wn < 200) begin
	    wn = wn + 1;
	    ord(SCB + 16'd2);
	 end
	 chk(rdv == 16'h0000, "SCB command taken");
      end
   endtask

   // wait for status bits in the SCB
   task wait_stat;
      input [15:0] mask;
      input [31:0] usec;
      begin
	 wn = 0;
	 ord(SCB);
	 while ((rdv & mask) != mask && wn < usec) begin
	    #1000;
	    wn = wn + 1;
	    ord(SCB);
	 end
      end
   endtask

   // a receive frame descriptor and a receive buffer descriptor
   task mk_rfd;
      input [15:0] o;
      input [15:0] ctl;
      input [15:0] next;
      input [15:0] rbd;
      begin
	 ow(o, 16'h0000); ow(o + 16'd2, ctl); ow(o + 16'd4, next);
	 ow(o + 16'd6, rbd);
      end
   endtask
   task mk_rbd;
      input [15:0] o;
      input [15:0] next;
      input [23:0] buffer;
      input [15:0] size;
      begin
	 ow(o, 16'h0000); ow(o + 16'd2, next);
	 ow(o + 16'd4, buffer[15:0]); ow(o + 16'd6, {8'h00, buffer[23:16]});
	 ow(o + 16'd8, size);
      end
   endtask

   // compare len bytes of chip memory with snd[from...]
   integer   ci, cbad;
   task cmp_mem;
      input [23:0] a;
      input [31:0] from;
      input [31:0] len;
      begin
	 for (ci = 0; ci < len; ci = ci + 1) begin
	    crb(a + ci);
	    if (rdv[7:0] !== snd[from + ci]) cbad = cbad + 1;
	 end
      end
   endtask

   integer   i;
   reg [15:0] v0, v1;

   initial begin
      clk = 0; txc = 0; reset = 1; cdt_n = 1; w_send = 0; w_rxd = 1;
      b_addr = 0; b_bhen = 0; b_mrdc = 0; b_mwtc = 0; b_data = 0;
      rts_d = 0; csr_ie = 0; fdx = 0;
`ifdef ie_alwaysfdx
      fdx = 1;                  // the two directions are separate wires
`endif
      checks = 0; errors = 0;
      mon_in = 0; mon_frames = 0; mon_jams = 0; mon_len = 0; cbad = 0;
      mon_sh = 0; mon_bits = 0; mon_pre = 0;
      repeat (10) @(posedge clk);
      reset = 0;
      repeat (10) @(posedge clk);

      // ---- the probe: a word in the page map, the PROM does not
      // take a write
      w16(CSR, 16'h0000);
      w16(CSR + 20'h800, 16'h6789);
      r16(CSR + 20'h800);
      chk(rdv == 16'h0008, "address PROM, first byte");
      r8(CSR + 20'h80b);
      chk(rdv == 16'h0003, "address PROM, last byte");
      r16(CSR + 20'h840);
      chk(rdv == 16'h001a, "CSR after reset");

      // ---- reset the chip, the page map
      w8(CSR + 20'h840, 8'h80);
      repeat (20) @(posedge clk);
      w8(CSR + 20'h840, 8'h00);
      // a page map entry byte by byte, as the driver sets swab
      w16(CSR + 20'h004, 16'h0123);
      w8(CSR + 20'h004, 8'h81);
      r16(CSR + 20'h004);
      chk(rdv == 16'h8123, "page map byte write");
      // all pages of the memory through entry 0, as the driver clears it
      w16(CSR, 16'h0005);
      w16(MEM + 20'h10, 16'hbeef);
      w16(CSR, 16'h0006);
      w16(MEM + 20'h10, 16'hcafe);
      w16(CSR, 16'h0005);
      r16(MEM + 20'h10);
      chk(rdv == 16'hbeef, "window through the page map (1)");
      w16(CSR, 16'h0006);
      r16(MEM + 20'h10);
      chk(rdv == 16'hcafe, "window through the page map (2)");
      for (i = 0; i < 256; i = i + 1)
	w16(CSR + i * 2, 16'h8000 | i);
      w16(CSR + 20'h7fe, 16'h8000);
      r16(MEM + 20'h1410);
      chk(rdv == 16'hefbe, "swab swaps");
      w16(MEM + 20'h1800, 16'h1234);
      r8(MEM + 20'h1800); v0 = rdv;
      r8(MEM + 20'h1801);
      chk(v0 == 16'h12 && rdv == 16'h34, "bytes of a word");
      w8(MEM + 20'h1801, 8'h56);
      r16(MEM + 20'h1800);
      chk(rdv == 16'h1256, "byte write in the window");

      // ---- SCP, ISCP, SCB; the first channel attention
      cw(24'h0003f6, 16'h0000);
      cw(24'h0003fc, 16'h0010); cw(24'h0003fe, 16'h0000);
      cw(24'h000010, 16'h0001);
      cw(24'h000012, SCB);
      cw(24'h000014, BASE[15:0]); cw(24'h000016, {8'h00, BASE[23:16]});
      for (i = 0; i < 16; i = i + 2)
	ow(SCB + i, 16'h0000);
      ca;
      wait_stat(16'ha000, 200);
      chk(rdv == 16'ha000, "SCB status after initialisation");
      cr(24'h000010);
      chk(rdv[7:0] == 8'h00, "ISCP busy cleared");
      r8(CSR + 20'h840);
      chk(rdv[0] == 1'b1, "interrupt request in the CSR");
      chk(irq == 1'b0, "no interrupt while disabled");
      csr_ie = 8'h10;
      w8(CSR + 20'h840, 8'h50);
      chk(irq == 1'b1, "interrupt when enabled");
      scb_cmd(16'ha000);
      ord(SCB);
      chk(rdv == 16'h0000, "status acknowledged");
      chk(irq == 1'b0, "interrupt gone");

      // ---- diagnose, configure (the driver's values), address
      ow(CB0, 16'h0000); ow(CB0 + 16'd2, 16'h0007); ow(CB0 + 16'd4, CB1);
      ow(CB1, 16'h0000); ow(CB1 + 16'd2, 16'h0002); ow(CB1 + 16'd4, CB2);
      ow(CB1 + 16'd6, 16'h080c); ow(CB1 + 16'd8, 16'h2600);
      ow(CB1 + 16'd10, 16'h6000); ow(CB1 + 16'd12, 16'hf200);
      ow(CB1 + 16'd14, 16'h0000); ow(CB1 + 16'd16, 16'h0040);
      ow(CB2, 16'h0000); ow(CB2 + 16'd2, 16'ha001); ow(CB2 + 16'd4, 16'hffff);
      ow(CB2 + 16'd6, 16'h0008); ow(CB2 + 16'd8, 16'h0120);
      ow(CB2 + 16'd10, 16'h0302);
      ow(SCB + 16'd4, CB0);
      scb_cmd(16'h0100);
      wait_stat(16'ha000, 500);
      chk(rdv == 16'ha000, "command list done: CX, CNA, idle");
      ord(CB0); v0 = rdv; ord(CB1); v1 = rdv; ord(CB2);
      chk(v0 == 16'ha000 && v1 == 16'ha000 && rdv == 16'ha000,
	  "diagnose, configure, address: done and ok");
      scb_cmd(16'ha000);

      // ---- receive unit: three descriptors, four buffers
      mk_rfd(RFD0, 16'h0000, RFD1, RBD0);
      mk_rfd(RFD1, 16'h0000, RFD2, 16'hffff);
      mk_rfd(RFD2, 16'h8000, 16'hffff, 16'hffff);
      mk_rbd(RBD0, RBD1, RB0, 16'd64);
      mk_rbd(RBD1, RBD2, RB1, 16'd65);
      mk_rbd(RBD2, RBD3, RB2, 16'd600);
      mk_rbd(RBD3, 16'hffff, RB3, 16'h8000 | 16'd600);
      ow(SCB + 16'd6, RFD0);
      scb_cmd(16'h0010);
      wait_stat(16'h0040, 100);
      chk(rdv == 16'h0040, "receive unit ready");

      // ---- transmit: 14 byte header from the block, two buffers
      make_frame(48'h02608c112233, 14 + 91, 8'h31);
      ow(TCB, 16'h0000); ow(TCB + 16'd2, 16'ha004); ow(TCB + 16'd4, 16'hffff);
      ow(TCB + 16'd6, TBD0);
      ow(TCB + 16'd8, 16'h6002); ow(TCB + 16'd10, 16'h118c);
      ow(TCB + 16'd12, 16'h3322); ow(TCB + 16'd14, 16'h0008);
      ow(TBD0, 16'd45); ow(TBD0 + 16'd2, TBD1);
      ow(TBD0 + 16'd4, TB0[15:0]); ow(TBD0 + 16'd6, {8'h00, TB0[23:16]});
      ow(TBD1, 16'h8000 | 16'd46); ow(TBD1 + 16'd2, 16'hffff);
      ow(TBD1 + 16'd4, TB1[15:0]); ow(TBD1 + 16'd6, {8'h00, TB1[23:16]});
      for (i = 0; i < 45; i = i + 1) cwb(TB0 + i, snd[14 + i]);
      for (i = 0; i < 46; i = i + 1) cwb(TB1 + i, snd[14 + 45 + i]);
      ow(SCB + 16'd4, TCB);
      scb_cmd(16'h0100);
      wait_stat(16'ha000, 2000);
      chk(rdv == 16'ha040, "transmit done, receive unit still ready");
      ord(TCB);
      chk(rdv == 16'ha000, "transmit status");
      chk(mon_frames == 1 && mon_len == 105 + 4, "frame on the wire, CRC good");
      chk(mon_pre == 64, "64 bits of preamble");
      cbad = 0;
      for (i = 0; i < 105; i = i + 1)
	if (i >= 6 && i < 12) begin
	   if (mon[i] !== (i == 6 ? 8'h08 : i == 7 ? 8'h00 : i == 8 ? 8'h20 :
			   i == 9 ? 8'h01 : i == 10 ? 8'h02 : 8'h03))
	     cbad = cbad + 1;
	end
	else if (mon[i] !== snd[i]) cbad = cbad + 1;
      chk(cbad == 0, "frame contents, source address put in");
      ord(RFD0);
      chk(rdv == 16'h0000, "own frame not received");
      scb_cmd(16'ha000);

      // ---- receive: to our address, 14 + 150 bytes: buffers of 64,
      // 65 (odd address) and 21 of 600
      make_frame(48'h080020010203, 14 + 150, 8'h55);
      cwb(RB2 + 21, 8'hee);
      send_frame(14 + 150, 0, 0);
      wait_stat(16'h4000, 200);
      chk(rdv == 16'h4040, "frame received");
      chk(irq == 1'b1, "interrupt for it");
      ord(RFD0); v0 = rdv; ord(RFD0 + 16'd6);
      chk(v0 == 16'ha000 && rdv == RBD0, "descriptor: done, ok, first buffer");
      cbad = 0;
      cmp_mem(BASE + RFD0 + 8, 0, 14);
      chk(cbad == 0, "header in the descriptor");
      ord(RBD0); v0 = rdv; ord(RBD1); v1 = rdv; ord(RBD2);
      chk(v0 == 16'h4040 && v1 == 16'h4041 && rdv == 16'hc015,
	  "buffer counts: 64, 65, 21 and end of frame");
      cbad = 0;
      cmp_mem(RB0, 14, 64); cmp_mem(RB1, 14 + 64, 65);
      cmp_mem(RB2, 14 + 129, 21);
      chk(cbad == 0, "data in the buffers");
      crb(RB2 + 21);
      chk(rdv == 16'h00ee, "nothing behind the data (no CRC)");
      scb_cmd(16'h4000);
      chk(irq == 1'b0, "frame interrupt acknowledged");

      // ---- not for us; a bad CRC; dribble bits with a good CRC
      make_frame(48'h080020010204, 14 + 50, 8'h01);
      send_frame(14 + 50, 0, 0);
      make_frame(48'h080020010203, 14 + 50, 8'h02);
      send_frame(14 + 50, 1, 0);
      ord(RFD1); v0 = rdv; ord(SCB + 16'd8);
      chk(v0 == 16'h0000 && rdv == 16'h0001, "bad CRC: counted, not stored");
      ord(SCB);
      chk(rdv == 16'h0040, "no frame interrupt for those");
      make_frame(48'hffffffffffff, 14 + 46, 8'h03);
      send_frame(14 + 46, 0, 3);
      wait_stat(16'h4000, 200);
      ord(RFD1); v0 = rdv; ord(RFD1 + 16'd6); v1 = rdv; ord(RBD3);
      chk(v0 == 16'ha000 && v1 == RBD3 && rdv == 16'hc02e,
	  "broadcast, dribble bits: received in the next buffer");
      cbad = 0;
      cmp_mem(RB3, 14, 46);
      chk(cbad == 0, "its data");
      scb_cmd(16'h4000);

      // ---- the last descriptor, and no buffers left: no resources
      make_frame(48'h080020010203, 14 + 46, 8'h04);
      send_frame(14 + 46, 0, 0);
      wait_stat(16'h1000, 300);
      chk((rdv & 16'h5070) == 16'h5020, "out of buffers: FR, RNR, no resources");
      ord(RFD2);
      chk(rdv == 16'h8200, "descriptor says so");
      send_frame(14 + 46, 0, 0);
      ord(SCB + 16'd12);
      chk(rdv == 16'h0002, "two frames lost for lack of resources");
      scb_cmd(16'h5000);

      // ---- multicast: only after the address is set up
      mk_rfd(RFD0, 16'h8000, 16'hffff, RBD2);
      mk_rbd(RBD2, 16'hffff, RB2, 16'h8000 | 16'd600);
      ow(SCB + 16'd6, RFD0);
      scb_cmd(16'h0010);
      make_frame(48'h01005e000009, 14 + 46, 8'h05);
      send_frame(14 + 46, 0, 0);
      ord(RFD0);
      chk(rdv == 16'h0000, "multicast not received");
      ow(MCB, 16'h0000); ow(MCB + 16'd2, 16'h8003); ow(MCB + 16'd4, 16'hffff);
      ow(MCB + 16'd6, 16'd12);
      ow(MCB + 16'd8, 16'h0001); ow(MCB + 16'd10, 16'h005e);
      ow(MCB + 16'd12, 16'h0100);
      ow(MCB + 16'd14, 16'h0001); ow(MCB + 16'd16, 16'h005e);
      ow(MCB + 16'd18, 16'h0900);
      ow(SCB + 16'd4, MCB);
      scb_cmd(16'h0100);
      wait_stat(16'h2000, 300);
      ord(MCB);
      chk(rdv == 16'ha000, "multicast setup");
      send_frame(14 + 46, 0, 0);
      wait_stat(16'h4000, 200);
      ord(RFD0);
      chk(rdv == 16'ha000, "multicast received");
      scb_cmd(16'h7000);

`ifndef ie_nocol
      // ---- a collision: jam, back off, send again
      // (RMII and RGMII have no collision signal)
      mon_frames = 0; mon_jams = 0;
      ow(TCB, 16'h0000);
      ow(SCB + 16'd4, TCB);
      scb_cmd(16'h0100);
      @(negedge rts_n);
      repeat (130) @(posedge txc);
      cdt_n = 0;
      repeat (12) @(posedge txc);
      cdt_n = 1;
      wait_stat(16'ha000, 5000);
      ord(TCB);
      chk(rdv == 16'ha001, "transmit ok after one collision");
      chk(mon_jams == 1 && mon_frames == 1 && mon_len == 109,
	  "a jam and then the whole frame");
      scb_cmd(16'ha000);
`endif

      // ---- carrier: the frame waits for the wire
      mon_frames = 0;
      ow(TCB, 16'h0000);
      make_frame(48'h080020010204, 14 + 200, 8'h06);
      fork
	 send_frame(14 + 200, 0, 0);
	 begin
`ifdef ie_100
	    #4000;
`else
	    #40000;
`endif
	    ow(SCB + 16'd4, TCB);
	    scb_cmd(16'h0100);
	 end
      join
      wait_stat(16'ha000, 5000);
      ord(TCB);
`ifdef ie_alwaysfdx
      chk(rdv == 16'ha000, "full duplex all along: not deferred");
`else
      chk(rdv == 16'ha080, "transmit deferred to carrier");
`endif
      chk(mon_frames == 1, "and sent afterwards");
      scb_cmd(16'ha000);

      // ---- configured again: every address, and the header in the
      // buffers on both sides (AL-LOC)
      ow(CB1, 16'h0000); ow(CB1 + 16'd2, 16'h8002); ow(CB1 + 16'd4, 16'hffff);
      ow(CB1 + 16'd8, 16'h2e00); ow(CB1 + 16'd14, 16'h0001);
      ow(SCB + 16'd4, CB1);
      scb_cmd(16'h0100);
      wait_stat(16'h2000, 300);
      scb_cmd(16'h3000);
      mk_rfd(RFD0, 16'h4000, RFD1, RBD2);
      mk_rfd(RFD1, 16'h8000, 16'hffff, 16'hffff);
      mk_rbd(RBD2, 16'hffff, RB2, 16'h8000 | 16'd600);
      ow(SCB + 16'd6, RFD0);
      scb_cmd(16'h0010);
      make_frame(48'h0a0b0c0d0e0f, 14 + 61, 8'h07);
      send_frame(14 + 61, 0, 0);
      wait_stat(16'h5000, 200);
      chk((rdv & 16'hf070) == 16'h5010,
	  "any address taken; suspended after the frame");
      ord(RFD0); v0 = rdv; ord(RBD2);
      chk(v0 == 16'ha000 && rdv == 16'hc04b, "the whole frame in the buffer");
      cbad = 0;
      cmp_mem(RB2, 0, 75);
      chk(cbad == 0, "header and data there");
      scb_cmd(16'h5000);
      for (i = 0; i < 75; i = i + 1) cwb(TB1 + i, snd[i]);
      ow(TBD1, 16'h8000 | 16'd75);
      ow(TCB, 16'h0000); ow(TCB + 16'd6, TBD1);
      ow(SCB + 16'd4, TCB);
      mon_frames = 0;
      scb_cmd(16'h0100);
      wait_stat(16'ha000, 2000);
      ord(TCB);
      chk(rdv == 16'ha000 && mon_frames == 1 && mon_len == 79,
	  "sent from the buffer alone");
      cbad = 0;
      for (i = 0; i < 75; i = i + 1)
	if (mon[i] !== snd[i]) cbad = cbad + 1;
      chk(cbad == 0, "as it was in the buffer");
      scb_cmd(16'ha000);

`ifdef ie_duplex
      // ---- full duplex: send while a frame comes in, lose neither
      fdx = 1;
      mk_rfd(RFD1, 16'h8000, 16'hffff, RBD3);
      mk_rbd(RBD3, 16'hffff, RB3, 16'h8000 | 16'd600);
      ow(SCB + 16'd6, RFD1);
      scb_cmd(16'h0010);
      make_frame(48'h080020010203, 14 + 100, 8'h09);
      ow(TCB, 16'h0000);
      mon_frames = 0;
      fork
	 send_frame(14 + 100, 0, 0);
	 begin
`ifdef ie_100
	    #3000;
`else
	    #30000;
`endif
	    ow(SCB + 16'd4, TCB);
	    scb_cmd(16'h0100);
	 end
      join
      wait_stat(16'he000, 3000);
      ord(TCB);
      chk(rdv == 16'ha000 && mon_frames == 1, "full duplex: sent, not deferred");
      ord(RFD1); v0 = rdv; ord(RBD3);
      chk(v0 == 16'ha000 && rdv == 16'hc072, "full duplex: received meanwhile");
      cbad = 0;
      cmp_mem(RB3, 0, 114);
      chk(cbad == 0, "full duplex: its data");
      scb_cmd(16'hf000);
`ifndef ie_alwaysfdx
      fdx = 0;
`endif

`endif
      // ---- the reset command: the chip wants its SCP again
      cw(24'h000010, 16'h0001);
      ow(SCB + 16'd2, 16'h0080);
      ca;
      #20000;
      ca;
      wait_stat(16'ha000, 200);
      cr(24'h000010);
      chk(rdv[7:0] == 8'h00, "initialised again after the reset command");

      if (errors == 0)
	$display("PASS: ie, %0d checks", checks);
      else
	$display("FAIL: ie, %0d of %0d checks", errors, checks);
      $finish;
   end

   initial begin
      #200000000;
      $display("FAIL: ie, time out");
      $finish;
   end
endmodule
