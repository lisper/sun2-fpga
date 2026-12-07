// i82586.v - a 10 Mbit Ethernet MAC that software takes for an Intel
// 82586
//
// What is the chip's: the memory structures (SCP at fffff6, ISCP, SCB,
// command blocks, transmit and receive descriptors and buffers), channel
// attention, the interrupt, and the serial interface to the encoder
// (TXD, TXC\, RTS\, CTS\, RXD, RXC\, CRS\, CDT\; NRZ data, CSMA/CD).
//
// What is not: the pins on the processor side.  The chip has an 8086
// style multiplexed bus; this has a plain one:
//
//   hold, hlda            asks for the bus before every cycle and keeps
//                         it until the cycle is over (tie hlda to hold
//                         when the memory is the chip's own)
//   m_addr, m_be          24 bit byte address, always even, and one
//                         enable per byte (m_be[0]: the even address)
//   m_rd, m_wr, m_wdata   stay until m_ack has been high for one clock
//   m_rdata               taken in that clock
//
// clk can be anything from the bit rate up; reset is synchronous to it
// and has to last a few periods of the slowest of the three clocks.
// txc and rxc are the 10 MHz clocks from the encoder or PHY.  As on the
// chip, TXD and RTS\ change on the falling edge of TXC\ and RXD and
// CRS\ are sampled on the falling edge of RXC\.  RXC\ has to keep
// running for some periods after carrier has gone.  Two 16 byte FIFOs
// sit between clk and the serial clocks.
//
// See README.md for what is and is not implemented.

module i82586 (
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

    input         txc,
    output        txd,
    output        rts_n,
    input         cts_n,
    input         rxc,
    input         rxd,
    input         crs_n,
    input         cdt_n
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

    // the serial sides work on the falling edges
    wire        tclk = ~txc;
    wire        rclk = ~rxc;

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

    i82586_tx tx (
        .clk(tclk), .rst(trst), .txd(txd), .rts_n(rts_n), .cts_n(cts_n),
        .crs_n(crs_n), .cdt_n(cdt_n),
        .f_data(tf_rdata), .f_empty(tf_empty), .f_inc(tf_rinc),
        .ev_tog(ev_tog), .ev_kind(ev_kind), .ev_stat(ev_stat),
        .cfg_pream(cfg_pream), .cfg_ifs(cfg_ifs), .cfg_slot(cfg_slot),
        .cfg_retry(cfg_retry), .cfg_nocrc(cfg_nocrc));

    i82586_fifo #(10) rxfifo (
        .wclk(rclk), .wrst(rrst), .winc(rf_winc), .wdata(rf_wdata),
        .wfull(rf_full),
        .rclk(clk), .rrst(arst), .rinc(rf_rinc), .rdata(rf_rdata),
        .rempty(rf_empty));

    i82586_rx rx (
        .clk(rclk), .rst(rrst), .rxd(rxd), .crs_n(crs_n), .rts_n(rts_n),
        .f_data(rf_wdata), .f_inc(rf_winc), .f_full(rf_full),
        .cfg_loop(cfg_loop));
endmodule
