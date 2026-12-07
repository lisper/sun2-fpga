// i82586_rgmii.v - i82586.v for an RGMII PHY at 10 or 100 Mbit (the
// RTL8211F on the Tang Mega 138K docks is wired this way)
//
// The same chip towards the processor and the memory (see i82586.v).
// RGMII at 10 and 100 Mbit is MII with fewer wires: nibbles on the
// rising edge of a 2.5 or 25 MHz clock, RX_CTL and TX_CTL where MII
// has RX_DV and TX_EN, and the MAC makes the transmit clock.  So this
// is the MII version's transmit and receive sides again:
//
//   receive    on rgmii_rxc, the PHY's clock
//   transmit   on gclk with a clock enable once per nibble; rgmii_txc
//              is made from gclk too, rising in the middle of the
//              nibble.  gclk is CLKS10 times 2.5 MHz and CLKS100 times
//              25 MHz (50 MHz with the defaults)
//
// Between frames the PHY tells link, speed and duplex on RXD; that is
// where link, speed100 and fdx come from (the RTL8211F has to have
// this "in-band status" on).  At 1000 Mbit RGMII is something else
// (bytes, half on each clock edge) and this MAC cannot do it: the PHY
// has to be kept from offering it, over MDIO.
//
// The falling edge half of RX_CTL (the error bit) is not looked at.
// Half duplex is as in i82586_rmii.v: carrier is deferred to, a
// collision is not seen unless COL_DETECT is set.

module i82586_rgmii (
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

    // RGMII
    input         gclk,             // for the transmit side, see above
    output reg    rgmii_txc,
    output reg [3:0] rgmii_txd,
    output reg    rgmii_tx_ctl,
    input         rgmii_rxc,
    input  [3:0]  rgmii_rxd,
    input         rgmii_rx_ctl,
    // what the PHY says between frames
    output reg    link,
    output reg    speed100,
    output reg    speed1000,        // nothing works then
    output reg    fdx
);
    parameter CLKS10  = 20;         // gclk periods per nibble at 10 Mbit
    parameter CLKS100 = 2;          // ... at 100 Mbit
    parameter COL_DETECT = 0;       // see i82586_rmii.v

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

    wire        tclk = gclk;
    wire        rclk = rgmii_rxc;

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

    // ---------------- transmit: nibbles and the clock from gclk ----------------
    reg  [5:0]  t_cnt;
    reg  [1:0]  s100_q, fdx_q, dv_q;
    wire [5:0]  t_last = s100_q[1] ? CLKS100 - 1 : CLKS10 - 1;
    wire [5:0]  t_mid  = s100_q[1] ? CLKS100 / 2 - 1 : CLKS10 / 2 - 1;
    wire        tx_ce  = (t_cnt >= t_last);
    wire [3:0]  t_nib;
    wire        t_en;

    always @(posedge tclk or posedge trst)
        if (trst) begin
            t_cnt <= 6'd0; rgmii_txc <= 1'b0; rgmii_txd <= 4'd0;
            rgmii_tx_ctl <= 1'b0; s100_q <= 2'b00; fdx_q <= 2'b00;
            dv_q <= 2'b00;
        end
        else begin
            t_cnt <= tx_ce ? 6'd0 : t_cnt + 6'd1;
            s100_q <= {s100_q[0], speed100};
            fdx_q <= {fdx_q[0], fdx};
            dv_q <= {dv_q[0], rgmii_rx_ctl};
            // the data changes with the falling edge of TXC and stays
            // for the whole period: the same on both edges, as RGMII
            // wants it at 10 and 100 Mbit
            if (tx_ce) begin
                rgmii_txd <= t_nib;
                rgmii_tx_ctl <= t_en;
                rgmii_txc <= 1'b0;
            end
            else if (t_cnt == t_mid)
                rgmii_txc <= 1'b1;
        end

    wire        t_crs = dv_q[1] | t_en;
    wire        t_col = (COL_DETECT != 0) & dv_q[1] & t_en;

    // ---------------- receive: the PHY's status between frames ----------------
    // RX_CTL low: RXD is {duplex, speed[1:0], link}.  Taken when it has
    // been the same twice.
    reg  [3:0]  st_l;
    always @(posedge rclk or posedge rrst)
        if (rrst) begin
            st_l <= 4'd0; link <= 1'b0; speed100 <= 1'b0;
            speed1000 <= 1'b0; fdx <= 1'b0;
        end
        else if (!rgmii_rx_ctl) begin
            st_l <= rgmii_rxd;
            if (st_l == rgmii_rxd) begin
                link <= rgmii_rxd[0];
                speed100 <= (rgmii_rxd[2:1] == 2'b01);
                speed1000 <= rgmii_rxd[2];
                fdx <= rgmii_rxd[3];
            end
        end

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
        .rclk(tclk), .rrst(trst), .rinc(tf_rinc & tx_ce), .rdata(tf_rdata),
        .rempty(tf_empty));

    i82586_tx_mii tx (
        .clk(tclk), .rst(trst), .ce(tx_ce), .txd(t_nib), .tx_en(t_en),
        .crs(t_crs), .col(t_col), .fdx(fdx_q[1]),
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
        .clk(rclk), .rst(rrst), .ce(1'b1), .rxd(rgmii_rxd), .rx_dv(rgmii_rx_ctl),
        .rx_er(1'b0), .tx_en(t_en), .fdx(fdx),
        .f_data(rf_wdata), .f_inc(rf_winc), .f_full(rf_full),
        .cfg_loop(cfg_loop));
endmodule
