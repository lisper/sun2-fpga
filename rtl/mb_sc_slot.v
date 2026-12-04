// mb_sc_slot.v - the SCSI board in a Multibus slot of sun2_ttl.v
//
// Included inside module sun2_ttl when `scsi is defined.  Puts sc_core.v
// (active high, split in/out) on the active low Multibus lines, and
// gives it a disk:
//
//   `scsi_sd   an SD card (sd_spi.v) with sd_card_model.v in the socket
//   otherwise  a file (sc_disk_sim.v), simulation only
//
// The board's BPRN\ is this board's BPRO\: serial priority, the CPU
// first.  One assign per bus line below, because the lines are separate
// nets in sun2_ttl.v.

   wire [19:0] sc_addr_i, sc_addr_o;
   wire [15:0] sc_data_i, sc_data_o;
   wire        sc_bhen_o, sc_addr_oe, sc_data_oe, sc_mrdc_o, sc_mwtc_o;
   wire        sc_xack_o, sc_busy_o, sc_cbrq_o, sc_irq;
   wire        sc_blk_rd, sc_blk_wr, sc_blk_done, sc_blk_err, sc_blk_we;
   wire [31:0] sc_blk_lba;
   wire [8:0]  sc_blk_addr;
   wire [7:0]  sc_blk_wdata, sc_blk_rdata;
   wire        sc_reset = ~INIT_n | ~POR_n;

   assign sc_addr_i = ~{P1_A19_n, P1_A18_n, P1_A17_n, P1_A16_n, P1_A15_n,
			P1_A14_n, P1_A13_n, P1_A12_n, P1_A11_n, P1_A10_n,
			P1_A9_n, P1_A8_n, P1_A7_n, P1_A6_n, P1_A5_n,
			P1_A4_n, P1_A3_n, P1_A2_n, P1_A1_n, P1_A0_n};
   assign sc_data_i = ~{P1_D15, P1_D14, P1_D13, P1_D12, P1_D11, P1_D10, P1_D9, P1_D8,
			P1_D7, P1_D6, P1_D5, P1_D4, P1_D3, P1_D2, P1_D1, P1_D0};

   assign P1_A0_n = sc_addr_oe ? ~sc_addr_o[0] : 1'bz;
   assign P1_A1_n = sc_addr_oe ? ~sc_addr_o[1] : 1'bz;
   assign P1_A2_n = sc_addr_oe ? ~sc_addr_o[2] : 1'bz;
   assign P1_A3_n = sc_addr_oe ? ~sc_addr_o[3] : 1'bz;
   assign P1_A4_n = sc_addr_oe ? ~sc_addr_o[4] : 1'bz;
   assign P1_A5_n = sc_addr_oe ? ~sc_addr_o[5] : 1'bz;
   assign P1_A6_n = sc_addr_oe ? ~sc_addr_o[6] : 1'bz;
   assign P1_A7_n = sc_addr_oe ? ~sc_addr_o[7] : 1'bz;
   assign P1_A8_n = sc_addr_oe ? ~sc_addr_o[8] : 1'bz;
   assign P1_A9_n = sc_addr_oe ? ~sc_addr_o[9] : 1'bz;
   assign P1_A10_n = sc_addr_oe ? ~sc_addr_o[10] : 1'bz;
   assign P1_A11_n = sc_addr_oe ? ~sc_addr_o[11] : 1'bz;
   assign P1_A12_n = sc_addr_oe ? ~sc_addr_o[12] : 1'bz;
   assign P1_A13_n = sc_addr_oe ? ~sc_addr_o[13] : 1'bz;
   assign P1_A14_n = sc_addr_oe ? ~sc_addr_o[14] : 1'bz;
   assign P1_A15_n = sc_addr_oe ? ~sc_addr_o[15] : 1'bz;
   assign P1_A16_n = sc_addr_oe ? ~sc_addr_o[16] : 1'bz;
   assign P1_A17_n = sc_addr_oe ? ~sc_addr_o[17] : 1'bz;
   assign P1_A18_n = sc_addr_oe ? ~sc_addr_o[18] : 1'bz;
   assign P1_A19_n = sc_addr_oe ? ~sc_addr_o[19] : 1'bz;
   assign P1_D0 = sc_data_oe ? ~sc_data_o[0] : 1'bz;
   assign P1_D1 = sc_data_oe ? ~sc_data_o[1] : 1'bz;
   assign P1_D2 = sc_data_oe ? ~sc_data_o[2] : 1'bz;
   assign P1_D3 = sc_data_oe ? ~sc_data_o[3] : 1'bz;
   assign P1_D4 = sc_data_oe ? ~sc_data_o[4] : 1'bz;
   assign P1_D5 = sc_data_oe ? ~sc_data_o[5] : 1'bz;
   assign P1_D6 = sc_data_oe ? ~sc_data_o[6] : 1'bz;
   assign P1_D7 = sc_data_oe ? ~sc_data_o[7] : 1'bz;
   assign P1_D8 = sc_data_oe ? ~sc_data_o[8] : 1'bz;
   assign P1_D9 = sc_data_oe ? ~sc_data_o[9] : 1'bz;
   assign P1_D10 = sc_data_oe ? ~sc_data_o[10] : 1'bz;
   assign P1_D11 = sc_data_oe ? ~sc_data_o[11] : 1'bz;
   assign P1_D12 = sc_data_oe ? ~sc_data_o[12] : 1'bz;
   assign P1_D13 = sc_data_oe ? ~sc_data_o[13] : 1'bz;
   assign P1_D14 = sc_data_oe ? ~sc_data_o[14] : 1'bz;
   assign P1_D15 = sc_data_oe ? ~sc_data_o[15] : 1'bz;
   assign P1_BHEN_n = sc_addr_oe ? ~sc_bhen_o : 1'bz;
   assign P1_MRDC_n = sc_addr_oe ? ~sc_mrdc_o : 1'bz;
   assign P1_MWTC_n = sc_addr_oe ? ~sc_mwtc_o : 1'bz;
   assign P1_XACK_n = sc_xack_o ? 1'b0 : 1'bz;
   assign P1_BUSY_n = sc_busy_o ? 1'b0 : 1'bz;
   assign P1_CBRQ_n = sc_cbrq_o ? 1'b0 : 1'bz;
   assign P1_INT2_n = sc_irq ? 1'b0 : 1'bz;

   sc_core sc(.clk(C100),
	      .reset(sc_reset),
	      .mb_addr_i(sc_addr_i),
	      .mb_bhen_i(~P1_BHEN_n),
	      .mb_mrdc_i(~P1_MRDC_n),
	      .mb_mwtc_i(~P1_MWTC_n),
	      .mb_data_i(sc_data_i),
	      .mb_xack_i(~P1_XACK_n),
	      .mb_bprn_i(~P1_BPRO_n),
	      .mb_busy_i(~P1_BUSY_n),
	      .mb_addr_o(sc_addr_o),
	      .mb_bhen_o(sc_bhen_o),
	      .mb_addr_oe(sc_addr_oe),
	      .mb_data_o(sc_data_o),
	      .mb_data_oe(sc_data_oe),
	      .mb_mrdc_o(sc_mrdc_o),
	      .mb_mwtc_o(sc_mwtc_o),
	      .mb_xack_o(sc_xack_o),
	      .mb_busy_o(sc_busy_o),
	      .mb_cbrq_o(sc_cbrq_o),
	      .irq(sc_irq),
	      .blk_rd(sc_blk_rd),
	      .blk_wr(sc_blk_wr),
	      .blk_lba(sc_blk_lba),
	      .blk_done(sc_blk_done),
	      .blk_err(sc_blk_err),
	      .blk_addr(sc_blk_addr),
	      .blk_wdata(sc_blk_wdata),
	      .blk_we(sc_blk_we),
	      .blk_rdata(sc_blk_rdata));

`ifdef scsi_sd
   wire        sd_cs_n, sd_sck, sd_mosi, sd_ready, sd_failed;
   tri1        sd_miso;

   sd_spi sd(.clk(C100),
	     .reset(sc_reset),
	     .blk_rd(sc_blk_rd),
	     .blk_wr(sc_blk_wr),
	     .blk_lba(sc_blk_lba),
	     .blk_done(sc_blk_done),
	     .blk_err(sc_blk_err),
	     .blk_addr(sc_blk_addr),
	     .blk_wdata(sc_blk_wdata),
	     .blk_we(sc_blk_we),
	     .blk_rdata(sc_blk_rdata),
	     .sd_cs_n(sd_cs_n),
	     .sd_sck(sd_sck),
	     .sd_mosi(sd_mosi),
	     .sd_miso(sd_miso),
	     .sd_ready(sd_ready),
	     .sd_failed(sd_failed));

   sd_card_model sdcard(.cs_n(sd_cs_n),
			.sck(sd_sck),
			.mosi(sd_mosi),
			.miso(sd_miso));
`else
   sc_disk_sim scdisk(.clk(C100),
		      .reset(sc_reset),
		      .blk_rd(sc_blk_rd),
		      .blk_wr(sc_blk_wr),
		      .blk_lba(sc_blk_lba),
		      .blk_done(sc_blk_done),
		      .blk_err(sc_blk_err),
		      .blk_addr(sc_blk_addr),
		      .blk_wdata(sc_blk_wdata),
		      .blk_we(sc_blk_we),
		      .blk_rdata(sc_blk_rdata));
`endif
