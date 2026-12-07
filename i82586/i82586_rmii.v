// i82586_rmii.v - i82586.v for an RMII PHY (the RTL8201F on the Tang
// Primer 20K Dock is wired this way)
//
// The same chip towards the processor and the memory (see i82586.v).
// On the other side RMII: one 50 MHz clock for both directions,
// TXD[1:0] and TX_EN, RXD[1:0] and CRS_DV.  The nibble wide transmit
// and receive sides of the MII version do the work, on ref_clk with a
// clock enable once per nibble; this file cuts the nibbles into the
// two bit pieces of RMII and back.
//
//   speed100   0: 10 Mbit, every piece stays for ten clocks
//              1: 100 Mbit, one piece per clock.  The memory side then
//                 has to move a byte every 80 ns.
//   fdx        full duplex (see i82586_mii.v)
//
// Both have to come from outside (the PHY's management registers or
// its pins) and may only change while nothing is on the wire.
//
// Receive: CRS_DV with RXD = 00 is carrier; the first 01 is the first
// piece of the preamble and sets the phase.  A nibble is good if
// CRS_DV is up in its second piece (towards the end of a frame the PHY
// lets CRS_DV drop in the first one), and the frame ends where it is
// not.
//
// Half duplex over RMII has no collision signal.  With COL_DETECT set,
// a collision is carrier while the chip sends; that is only right for
// a PHY that does not show carrier for the chip's own frame.  Without
// it (the default) the chip defers to carrier but never sees a
// collision.

module i82586_rmii (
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

    input         ref_clk,          // 50 MHz
    output reg [1:0] rmii_txd,
    output reg    rmii_tx_en,
    input  [1:0]  rmii_rxd,
    input         rmii_crs_dv,
    input         rmii_rx_er,
    input         speed100,
    input         fdx
);
    parameter COL_DETECT = 0;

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

    // reset for the ref_clk side: on at once, off in step
    reg         arst;
    reg         xrst_a, xrst;
    always @(posedge clk)
        arst <= reset | soft_rst;
    always @(posedge ref_clk or posedge arst)
        if (arst) begin xrst_a <= 1'b1; xrst <= 1'b1; end
        else      begin xrst_a <= 1'b0; xrst <= xrst_a; end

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

    // ---------------- transmit ----------------
    // t_cnt runs through one nibble: 2 clocks at 100 Mbit, 20 at 10
    reg  [4:0]  t_cnt;
    wire [4:0]  t_last = speed100 ? 5'd1 : 5'd19;
    wire [4:0]  t_half = speed100 ? 5'd1 : 5'd10;
    wire        tx_ce  = (t_cnt == t_last);
    wire [3:0]  t_nib;
    wire        t_en;
    reg  [3:0]  t_nib_r;
    reg         t_en_r;
    reg  [1:0]  crs_q;
    wire        rx_act;                 // a frame is coming in

    always @(posedge ref_clk or posedge xrst)
        if (xrst) begin
            t_cnt <= 5'd0; t_nib_r <= 4'd0; t_en_r <= 1'b0;
            rmii_txd <= 2'b00; rmii_tx_en <= 1'b0; crs_q <= 2'b00;
        end
        else begin
            t_cnt <= tx_ce ? 5'd0 : t_cnt + 5'd1;
            crs_q <= {crs_q[0], rmii_crs_dv};
            // the nibble the transmit side made in the last round goes
            // out in this one, low half first
            if (tx_ce) begin
                t_nib_r <= t_nib;
                t_en_r <= t_en;
                rmii_txd <= t_en ? t_nib[1:0] : 2'b00;
                rmii_tx_en <= t_en;
            end
            else if (t_cnt == t_half - 5'd1)
                rmii_txd <= t_en_r ? t_nib_r[3:2] : 2'b00;
        end

    wire        t_crs = crs_q[1] | t_en;
    wire        t_col = (COL_DETECT != 0) & crs_q[1] & rx_act & t_en;

    i82586_fifo #(10) txfifo (
        .wclk(clk), .wrst(arst), .winc(tf_winc), .wdata(tf_wdata),
        .wfull(tf_full),
        .rclk(ref_clk), .rrst(xrst), .rinc(tf_rinc & tx_ce),
        .rdata(tf_rdata), .rempty(tf_empty));

    i82586_tx_mii tx (
        .clk(ref_clk), .rst(xrst), .ce(tx_ce), .txd(t_nib), .tx_en(t_en),
        .crs(t_crs), .col(t_col), .fdx(fdx),
        .f_data(tf_rdata), .f_empty(tf_empty), .f_inc(tf_rinc),
        .ev_tog(ev_tog), .ev_kind(ev_kind), .ev_stat(ev_stat),
        .cfg_pream(cfg_pream), .cfg_ifs(cfg_ifs), .cfg_slot(cfg_slot),
        .cfg_retry(cfg_retry), .cfg_nocrc(cfg_nocrc));

    // ---------------- receive ----------------
    reg  [1:0]  r_d;                    // RXD, CRS_DV, RX_ER: one register
    reg         r_dv, r_er;
    reg         r_in;                   // in a frame, phase known
    reg  [3:0]  r_cnt;                  // clocks in the piece (10 Mbit)
    reg         r_half;                 // second piece of the nibble
    reg  [1:0]  r_lo;
    reg  [3:0]  r_nib;
    reg         r_nib_dv, r_nib_er, r_ce, r_erl;
    wire        r_tick = speed100 | (r_cnt == 4'd9);

    assign rx_act = r_in;

    always @(posedge ref_clk or posedge xrst)
        if (xrst) begin
            r_d <= 2'b00; r_dv <= 1'b0; r_er <= 1'b0; r_in <= 1'b0;
            r_cnt <= 4'd0; r_half <= 1'b0; r_lo <= 2'b00;
            r_nib <= 4'd0; r_nib_dv <= 1'b0; r_nib_er <= 1'b0;
            r_ce <= 1'b0; r_erl <= 1'b0;
        end
        else begin
            r_d <= rmii_rxd;
            r_dv <= rmii_crs_dv;
            r_er <= rmii_rx_er;
            r_ce <= 1'b0;
            if (!r_in) begin
                // between frames the receive side runs on every clock
                r_nib_dv <= 1'b0;
                r_ce <= 1'b1;
                if (r_dv && r_d == 2'b01) begin
                    r_in <= 1'b1;
                    r_lo <= r_d;
                    r_half <= 1'b1;
                    r_cnt <= 4'd0;
                    r_erl <= r_er;
                    r_ce <= 1'b0;
                end
            end
            else begin
                r_cnt <= r_tick ? 4'd0 : r_cnt + 4'd1;
                if (r_tick) begin
                    r_half <= ~r_half;
                    if (!r_half) begin
                        r_lo <= r_d;
                        r_erl <= r_er;
                    end
                    else begin
                        r_nib <= {r_d, r_lo};
                        r_nib_dv <= r_dv;
                        r_nib_er <= r_er | r_erl;
                        r_ce <= 1'b1;
                        if (!r_dv)
                            r_in <= 1'b0;
                    end
                end
            end
        end

    i82586_fifo #(10) rxfifo (
        .wclk(ref_clk), .wrst(xrst), .winc(rf_winc & r_ce), .wdata(rf_wdata),
        .wfull(rf_full),
        .rclk(clk), .rrst(arst), .rinc(rf_rinc), .rdata(rf_rdata),
        .rempty(rf_empty));

    i82586_rx_mii rx (
        .clk(ref_clk), .rst(xrst), .ce(r_ce), .rxd(r_nib), .rx_dv(r_nib_dv),
        .rx_er(r_nib_er), .tx_en(t_en), .fdx(fdx),
        .f_data(rf_wdata), .f_inc(rf_winc), .f_full(rf_full),
        .cfg_loop(cfg_loop));
endmodule
