// sim_ie.v - top level for ../cpu/sim with the Ethernet board
//
// The Verilog 68010 and the Ethernet board side by side, not connected:
// sun2_sim.cpp is the rest of the machine and sits between them.  The
// processor's ports keep their names.

module sim_ie (
    input             clk,
    input             reset,
    output            bus_req,
    output     [23:0] bus_addr,
    output            bus_rw,
    output            bus_uds,
    output            bus_lds,
    output     [2:0]  bus_fc,
    output     [15:0] bus_dout,
    input      [15:0] bus_din,
    input             bus_ack,
    input             bus_berr,
    input             bus_avec,
    input      [2:0]  ipl,
    output            reset_out,
    output            halted,
    output            stopped,
    output     [31:0] dbg_pc,
    output     [15:0] dbg_ir,
    output     [15:0] dbg_sr,
    output            dbg_fetch,

    input             ie_clk,
    input             ie_reset,
    input      [19:0] ie_addr,
    input             ie_bhen,
    input             ie_mrdc,
    input             ie_mwtc,
    input      [15:0] ie_din,
    output     [15:0] ie_dout,
    output            ie_xack,
    output            ie_irq,
    input             ie_txc,
    output            ie_txd,
    output            ie_rts_n,
    input             ie_rxc,
    input             ie_rxd,
    input             ie_crs_n,
    input             ie_cdt_n
);
    m68010_core cpu (
        .clk(clk), .reset(reset), .bus_req(bus_req), .bus_addr(bus_addr),
        .bus_rw(bus_rw), .bus_uds(bus_uds), .bus_lds(bus_lds),
        .bus_fc(bus_fc), .bus_dout(bus_dout), .bus_din(bus_din),
        .bus_ack(bus_ack), .bus_berr(bus_berr), .bus_avec(bus_avec),
        .ipl(ipl), .reset_out(reset_out), .halted(halted),
        .stopped(stopped), .dbg_pc(dbg_pc), .dbg_ir(dbg_ir),
        .dbg_sr(dbg_sr), .dbg_fetch(dbg_fetch));

    wire ie_data_oe;
`ifdef ie_mii
    // the MII version of the board, and a PHY between it and the cable
    wire       mii_tx_clk, mii_tx_en, mii_rx_clk, mii_rx_dv, mii_rx_er;
    wire       mii_crs, mii_col;
    wire [3:0] mii_txd, mii_rxd;

    mie ie (
        .clk(ie_clk), .reset(ie_reset),
        .mb_addr_i(ie_addr), .mb_bhen_i(ie_bhen), .mb_mrdc_i(ie_mrdc),
        .mb_mwtc_i(ie_mwtc), .mb_data_i(ie_din), .mb_data_o(ie_dout),
        .mb_data_oe(ie_data_oe), .mb_xack_o(ie_xack), .irq(ie_irq),
        .mii_tx_clk(mii_tx_clk), .mii_txd(mii_txd), .mii_tx_en(mii_tx_en),
        .mii_rx_clk(mii_rx_clk), .mii_rxd(mii_rxd), .mii_rx_dv(mii_rx_dv),
        .mii_rx_er(mii_rx_er), .mii_crs(mii_crs), .mii_col(mii_col),
        .fdx(1'b0));

    mii_phy_model phy (
        .txc(ie_txc), .txd(ie_txd), .rts_n(ie_rts_n),
        .rxc(ie_rxc), .rxd(ie_rxd), .crs_n(ie_crs_n), .cdt_n(ie_cdt_n),
        .mii_tx_clk(mii_tx_clk), .mii_txd(mii_txd), .mii_tx_en(mii_tx_en),
        .mii_rx_clk(mii_rx_clk), .mii_rxd(mii_rxd), .mii_rx_dv(mii_rx_dv),
        .mii_rx_er(mii_rx_er), .mii_crs(mii_crs), .mii_col(mii_col));
`else
    mie ie (
        .clk(ie_clk), .reset(ie_reset),
        .mb_addr_i(ie_addr), .mb_bhen_i(ie_bhen), .mb_mrdc_i(ie_mrdc),
        .mb_mwtc_i(ie_mwtc), .mb_data_i(ie_din), .mb_data_o(ie_dout),
        .mb_data_oe(ie_data_oe), .mb_xack_o(ie_xack), .irq(ie_irq),
        .txc(ie_txc), .txd(ie_txd), .rts_n(ie_rts_n),
        .rxc(ie_rxc), .rxd(ie_rxd), .crs_n(ie_crs_n), .cdt_n(ie_cdt_n));
`endif
endmodule
