// mii_phy_model.v - a 10 Mbit MII PHY, for simulation
//
// Between an MII MAC and the bit serial "wire" that the test benches
// and ../cpu/sim's cable model already speak (the 82586's own signals:
// TXD/RTS\ out, RXD/CRS\/CDT\ in, with their 10 MHz clocks).
//
//   TX_CLK = txc / 4, RX_CLK = rxc / 4, both free running
//   a nibble from the MAC goes out low bit first
//   bits from the wire are taken in fours, lined up with the preamble
//   (a 1 followed by a 0), so that it arrives as 5s and the delimiter
//   as D; bits left over at the end are dropped
//   CRS and COL follow the wire directly
//
// As a 10 Mbit PHY in half duplex does, it shows the MAC its own frame
// on the receive side if the wire echoes it.

module mii_phy_model (
    // the wire
    input            txc,
    output reg       txd,
    output reg       rts_n,
    input            rxc,
    input            rxd,
    input            crs_n,
    input            cdt_n,

    // the MAC
    output           mii_tx_clk,
    input      [3:0] mii_txd,
    input            mii_tx_en,
    output           mii_rx_clk,
    output reg [3:0] mii_rxd,
    output reg       mii_rx_dv,
    output           mii_rx_er,
    output           mii_crs,
    output           mii_col
);
    reg [1:0] tc, rc;
    reg [3:0] tsh;
    reg [3:0] rsh, pend;
    reg [1:0] rn;
    reg       pend_v, rcv, rlast;

    initial begin
        tc = 0; rc = 0; txd = 1; rts_n = 1; tsh = 0;
        rsh = 0; pend = 0; rn = 0; pend_v = 0; rcv = 0; rlast = 0;
        mii_rxd = 0; mii_rx_dv = 0;
    end

    assign mii_tx_clk = tc[1];
    assign mii_rx_clk = rc[1];
    assign mii_rx_er  = 1'b0;
    assign mii_crs    = ~crs_n;
    assign mii_col    = ~cdt_n;

    // The MAC changes TXD at the rising edge of TX_CLK (tc 1 -> 2); it
    // is taken at the falling edge (3 -> 0) and goes out over the next
    // four bit times.
    always @(negedge txc) begin
        tc <= tc + 2'd1;
        if (tc == 2'd3) begin
            tsh <= mii_txd;
            txd <= mii_tx_en ? mii_txd[0] : 1'b1;
            rts_n <= ~mii_tx_en;
        end
        else
            txd <= rts_n ? 1'b1 : tsh[tc + 2'd1];
    end

    // Four bits make a nibble; it is handed to the MAC at the next
    // falling edge of RX_CLK.
    always @(negedge rxc) begin
        rc <= rc + 2'd1;
        if (crs_n) begin
            rcv = 1'b0;
            rn = 2'd0;
        end
        else if (!rcv) begin
            // line up with the preamble: a 1 and then a 0 are the first
            // two bits of a nibble
            if (rlast && !rxd) begin
                rcv = 1'b1;
                rsh[0] = 1'b1;
                rsh[1] = 1'b0;
                rn = 2'd2;
            end
        end
        else begin
            rsh[rn] = rxd;
            if (rn == 2'd3) begin
                pend = rsh;
                pend_v = 1'b1;
            end
            rn = rn + 2'd1;
        end
        rlast = ~crs_n & rxd;
        if (rc == 2'd3) begin
            mii_rx_dv <= pend_v;
            if (pend_v)
                mii_rxd <= pend;
            pend_v = 1'b0;
        end
    end
endmodule
