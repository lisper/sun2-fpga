// mb_ie_slot.v - the Ethernet board in a Multibus slot of
// ../rtl/sun2_ttl.v
//
// Included inside module sun2_ttl when `ether is defined.  Puts mie.v
// (active high, split in/out) on the active low Multibus lines; the
// interrupt is INT3\.  The board is a slave only, so the address and
// command lines are just read.
//
// There is no cable in this simulation: a 10 MHz clock for both
// directions, and the board hears its own carrier and data as it would
// through a transceiver.  A test bench can reach the pins as
// dut.sun2.ie_txd and so on.  With `ie_mii as well, the board is the
// MII version.

   wire [19:0] ie_addr_i;
   wire [15:0] ie_data_i, ie_data_o;
   wire        ie_data_oe, ie_xack_o, ie_irq;
   wire        ie_txd, ie_rts_n;
   reg         ie_xc;
   wire        ie_reset = ~INIT_n | ~POR_n;

   initial ie_xc = 0;
   always #50 ie_xc = ~ie_xc;

   assign ie_addr_i = ~{P1_A19_n, P1_A18_n, P1_A17_n, P1_A16_n, P1_A15_n,
			P1_A14_n, P1_A13_n, P1_A12_n, P1_A11_n, P1_A10_n,
			P1_A9_n, P1_A8_n, P1_A7_n, P1_A6_n, P1_A5_n,
			P1_A4_n, P1_A3_n, P1_A2_n, P1_A1_n, P1_A0_n};
   assign ie_data_i = ~{P1_D15, P1_D14, P1_D13, P1_D12, P1_D11, P1_D10, P1_D9, P1_D8,
			P1_D7, P1_D6, P1_D5, P1_D4, P1_D3, P1_D2, P1_D1, P1_D0};

   assign P1_D0 = ie_data_oe ? ~ie_data_o[0] : 1'bz;
   assign P1_D1 = ie_data_oe ? ~ie_data_o[1] : 1'bz;
   assign P1_D2 = ie_data_oe ? ~ie_data_o[2] : 1'bz;
   assign P1_D3 = ie_data_oe ? ~ie_data_o[3] : 1'bz;
   assign P1_D4 = ie_data_oe ? ~ie_data_o[4] : 1'bz;
   assign P1_D5 = ie_data_oe ? ~ie_data_o[5] : 1'bz;
   assign P1_D6 = ie_data_oe ? ~ie_data_o[6] : 1'bz;
   assign P1_D7 = ie_data_oe ? ~ie_data_o[7] : 1'bz;
   assign P1_D8 = ie_data_oe ? ~ie_data_o[8] : 1'bz;
   assign P1_D9 = ie_data_oe ? ~ie_data_o[9] : 1'bz;
   assign P1_D10 = ie_data_oe ? ~ie_data_o[10] : 1'bz;
   assign P1_D11 = ie_data_oe ? ~ie_data_o[11] : 1'bz;
   assign P1_D12 = ie_data_oe ? ~ie_data_o[12] : 1'bz;
   assign P1_D13 = ie_data_oe ? ~ie_data_o[13] : 1'bz;
   assign P1_D14 = ie_data_oe ? ~ie_data_o[14] : 1'bz;
   assign P1_D15 = ie_data_oe ? ~ie_data_o[15] : 1'bz;
   assign P1_XACK_n = ie_xack_o ? 1'b0 : 1'bz;
   assign P1_INT3_n = ie_irq ? 1'b0 : 1'bz;

`ifdef ie_mii
   // the MII version: 2.5 MHz for both directions, carrier while the
   // board sends, nothing coming in
   reg [1:0]   ie_div;
   wire [3:0]  ie_mii_txd;
   wire        ie_mii_tx_en;

   initial ie_div = 0;
   always @(posedge ie_xc) ie_div <= ie_div + 2'd1;

   mie ie(.clk(C100),
	  .reset(ie_reset),
	  .mb_addr_i(ie_addr_i),
	  .mb_bhen_i(~P1_BHEN_n),
	  .mb_mrdc_i(~P1_MRDC_n),
	  .mb_mwtc_i(~P1_MWTC_n),
	  .mb_data_i(ie_data_i),
	  .mb_data_o(ie_data_o),
	  .mb_data_oe(ie_data_oe),
	  .mb_xack_o(ie_xack_o),
	  .irq(ie_irq),
	  .mii_tx_clk(ie_div[1]),
	  .mii_txd(ie_mii_txd),
	  .mii_tx_en(ie_mii_tx_en),
	  .mii_rx_clk(ie_div[1]),
	  .mii_rxd(4'h0),
	  .mii_rx_dv(1'b0),
	  .mii_rx_er(1'b0),
	  .mii_crs(ie_mii_tx_en),
	  .mii_col(1'b0),
	  .fdx(1'b0));
`else
   mie ie(.clk(C100),
	  .reset(ie_reset),
	  .mb_addr_i(ie_addr_i),
	  .mb_bhen_i(~P1_BHEN_n),
	  .mb_mrdc_i(~P1_MRDC_n),
	  .mb_mwtc_i(~P1_MWTC_n),
	  .mb_data_i(ie_data_i),
	  .mb_data_o(ie_data_o),
	  .mb_data_oe(ie_data_oe),
	  .mb_xack_o(ie_xack_o),
	  .irq(ie_irq),
	  .txc(ie_xc),
	  .txd(ie_txd),
	  .rts_n(ie_rts_n),
	  .rxc(ie_xc),
	  .rxd(ie_txd),
	  .crs_n(ie_rts_n),
	  .cdt_n(1'b1));
`endif
