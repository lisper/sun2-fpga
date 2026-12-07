// rgmii_phy_model.v - an RGMII PHY at 10 Mbit, for simulation
//
// Between an RGMII MAC and the bit serial "wire" of the test benches
// (see mii_phy_model.v).  txc10 and rxc10 are the wire's 10 MHz clocks.
//
//   from the MAC: a nibble is taken at every rising edge of TXC (which
//   the MAC makes, 2.5 MHz) while TX_CTL is up, and goes out low bit
//   first; the wire starts when two nibbles are there
//   to the MAC: RXC = rxc10 / 4, free running.  Bits from the wire are
//   lined up with the preamble and handed over in fours with RX_CTL up.
//   Between frames RXD carries the status: link up, 10 Mbit, and
//   full duplex if FDX is set.

module rgmii_phy_model (
    input            txc10,
    output reg       txd,
    output reg       rts_n,
    input            rxc10,
    input            rxd,
    input            crs_n,

    input            rgmii_txc,
    input      [3:0] rgmii_txd,
    input            rgmii_tx_ctl,
    output           rgmii_rxc,
    output reg [3:0] rgmii_rxd,
    output reg       rgmii_rx_ctl
);
    parameter FDX = 0;
    wire [3:0] status = {FDX ? 1'b1 : 1'b0, 2'b00, 1'b1};

    reg        txc_l, tgo;
    reg [23:0] tq;
    reg [4:0]  tn;
    reg [1:0]  rc;
    reg [3:0]  rsh, pend;
    reg [1:0]  rn;
    reg        pend_v, rcv, rlast;

    initial begin
        txd = 1; rts_n = 1; txc_l = 0; tgo = 0; tq = 0; tn = 0;
        rc = 0; rsh = 0; pend = 0; rn = 0; pend_v = 0; rcv = 0; rlast = 0;
        rgmii_rxd = 0; rgmii_rx_ctl = 0;
    end

    assign rgmii_rxc = rc[1];

    always @(negedge txc10) begin
        if (rgmii_txc && !txc_l && rgmii_tx_ctl) begin
            tq[tn] = rgmii_txd[0];
            tq[tn + 1] = rgmii_txd[1];
            tq[tn + 2] = rgmii_txd[2];
            tq[tn + 3] = rgmii_txd[3];
            tn = tn + 4;
        end
        txc_l = rgmii_txc;
        if (!tgo && tn >= 8)
            tgo = 1;
        if (tgo && tn != 0) begin
            txd <= tq[0];
            rts_n <= 1'b0;
            tq = tq >> 1;
            tn = tn - 1;
        end
        else begin
            tgo = 0;
            txd <= 1'b1;
            rts_n <= 1'b1;
        end
    end

    always @(negedge rxc10) begin
        rc <= rc + 2'd1;
        if (crs_n) begin
            rcv = 1'b0;
            rn = 2'd0;
        end
        else if (!rcv) begin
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
        // the MAC takes RXD on the rising edge of RXC: change it on
        // the falling one
        if (rc == 2'd3) begin
            rgmii_rx_ctl <= pend_v;
            rgmii_rxd <= pend_v ? pend : status;
            pend_v = 1'b0;
        end
    end
endmodule
