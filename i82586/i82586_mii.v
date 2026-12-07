// i82586_mii.v - i82586.v for an MII PHY
//
// The same chip towards the processor and the memory (see i82586.v);
// on the other side, instead of the 82586's serial pins, the nibble
// wide MII of a PHY such as the RTL8201F: TX_CLK and RX_CLK from the
// PHY (2.5 MHz at 10 Mbit), TXD[3:0], TX_EN, RXD[3:0], RX_DV, RX_ER,
// CRS, COL.  No MDIO: the PHY is expected to set itself up from its
// pins.
//
// fdx says that the link is full duplex (from the PHY's duplex LED pin,
// or tied): then nothing is deferred to, COL is ignored and the
// receiver listens while the chip sends.  With fdx low this is the
// 82586's half duplex CSMA/CD.

module i82586_mii (
    input         clk,
    input         reset,
    input         ca,
    output        irq,

    output        hold,
    input         hlda,
    output [23:0] m_addr,
    output        m_rd,
    output        m_wr,
    output [1:0]  m_be,
    output [15:0] m_wdata,
    input  [15:0] m_rdata,
    input         m_ack,

    // MII
    input         mii_tx_clk,
    output [3:0]  mii_txd,
    output        mii_tx_en,
    input         mii_rx_clk,
    input  [3:0]  mii_rxd,
    input         mii_rx_dv,
    input         mii_rx_er,
    input         mii_crs,
    input         mii_col,
    input         fdx               // full duplex
);
    wire        soft_rst;
    wire [9:0]  tf_wdata, tf_rdata, rf_wdata, rf_rdata;
    wire        tf_winc, tf_full, tf_rinc, tf_empty;
    wire        rf_winc, rf_full, rf_rinc, rf_empty;
    wire        ev_tog;
    wire [1:0]  ev_kind;
    wire [9:0]  ev_stat;
    wire [1:0]  cfg_pream;
    wire [7:0]  cfg_ifs;
    wire [10:0] cfg_slot;
    wire [3:0]  cfg_retry;
    wire        cfg_nocrc, cfg_loop;

    wire        tclk = mii_tx_clk;
    wire        rclk = mii_rx_clk;

    // their resets: on at once, off in step with their clocks
    reg         arst;
    reg         trst_a, trst, rrst_a, rrst;
    always @(posedge clk)
        arst <= reset | soft_rst;
    always @(posedge tclk or posedge arst)
        if (arst) begin trst_a <= 1'b1; trst <= 1'b1; end
        else      begin trst_a <= 1'b0; trst <= trst_a; end
    always @(posedge rclk or posedge arst)
        if (arst) begin rrst_a <= 1'b1; rrst <= 1'b1; end
        else      begin rrst_a <= 1'b0; rrst <= rrst_a; end

    i82586_ctl ctl (
        .clk(clk), .rst(reset), .ca(ca), .irq(irq),
        .soft_rst(soft_rst),
        .hold(hold), .hlda(hlda), .m_addr(m_addr), .m_rd(m_rd), .m_wr(m_wr),
        .m_be(m_be), .m_wdata(m_wdata), .m_rdata(m_rdata), .m_ack(m_ack),
        .tf_data(tf_wdata), .tf_inc(tf_winc), .tf_full(tf_full),
        .ev_tog(ev_tog), .ev_kind(ev_kind), .ev_stat(ev_stat),
        .rf_data(rf_rdata), .rf_empty(rf_empty), .rf_inc(rf_rinc),
        .cfg_pream(cfg_pream), .cfg_ifs(cfg_ifs), .cfg_slot(cfg_slot),
        .cfg_retry(cfg_retry), .cfg_nocrc(cfg_nocrc), .cfg_loop(cfg_loop));

    i82586_fifo #(10) txfifo (
        .wclk(clk), .wrst(arst), .winc(tf_winc), .wdata(tf_wdata),
        .wfull(tf_full),
        .rclk(tclk), .rrst(trst), .rinc(tf_rinc), .rdata(tf_rdata),
        .rempty(tf_empty));

    i82586_tx_mii tx (
        .clk(tclk), .rst(trst), .ce(1'b1), .txd(mii_txd), .tx_en(mii_tx_en),
        .crs(mii_crs), .col(mii_col), .fdx(fdx),
        .f_data(tf_rdata), .f_empty(tf_empty), .f_inc(tf_rinc),
        .ev_tog(ev_tog), .ev_kind(ev_kind), .ev_stat(ev_stat),
        .cfg_pream(cfg_pream), .cfg_ifs(cfg_ifs), .cfg_slot(cfg_slot),
        .cfg_retry(cfg_retry), .cfg_nocrc(cfg_nocrc));

    i82586_fifo #(10) rxfifo (
        .wclk(rclk), .wrst(rrst), .winc(rf_winc), .wdata(rf_wdata),
        .wfull(rf_full),
        .rclk(clk), .rrst(arst), .rinc(rf_rinc), .rdata(rf_rdata),
        .rempty(rf_empty));

    i82586_rx_mii rx (
        .clk(rclk), .rst(rrst), .ce(1'b1), .rxd(mii_rxd), .rx_dv(mii_rx_dv),
        .rx_er(mii_rx_er), .tx_en(mii_tx_en), .fdx(fdx),
        .f_data(rf_wdata), .f_inc(rf_winc), .f_full(rf_full),
        .cfg_loop(cfg_loop));
endmodule
