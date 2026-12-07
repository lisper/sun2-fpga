// rmii_phy_model.v - an RMII PHY, for simulation
//
// Between an RMII MAC and the bit serial "wire" of the test benches
// (see mii_phy_model.v).  Everything runs from base, a 100 MHz clock:
//
//   ref_clk   50 MHz, base / 2.  The RMII outputs change on its falling
//             edge and the MAC's are taken there.
//   sclk      the wire's bit clock for both directions: base / 10 at
//             10 Mbit, base itself (inverted) at 100.  Bits change and
//             are taken on its falling edge.
//
// At 10 Mbit a two bit piece stays on RMII for ten ref_clk periods.
// Bits from the wire are lined up with the preamble (a 1, then a 0);
// CRS_DV goes up with carrier, RXD is 00 until the first piece.  Both
// directions wait for two pieces before they start, so they never run
// dry in the middle of a frame.

module rmii_phy_model (
    input            base,
    output reg       ref_clk,
    output           sclk,

    // the wire
    output reg       txd,
    output reg       rts_n,
    input            rxd,
    input            crs_n,

    // the MAC
    input      [1:0] rmii_txd,
    input            rmii_tx_en,
    output reg [1:0] rmii_rxd,
    output reg       rmii_crs_dv,
    output           rmii_rx_er
);
    parameter SPEED100 = 0;
    localparam P = SPEED100 ? 1 : 10;       // base clocks per bit
    localparam H = SPEED100 ? 1 : 10;       // ref_clk periods per piece

    reg [3:0]  b;                   // place in the bit
    reg [15:0] tq;                  // MAC to wire, bits
    reg [4:0]  tn;
    reg        tgo, ten_l;
    reg [3:0]  th;
    reg [15:0] rq;                  // wire to MAC, bits
    reg [4:0]  rn;
    reg        rgo, rcv, rlast, rodd, rbit;
    reg [3:0]  rh;

    initial begin
        ref_clk = 0; b = 0; txd = 1; rts_n = 1;
        tq = 0; tn = 0; tgo = 0; ten_l = 0; th = 0;
        rq = 0; rn = 0; rgo = 0; rcv = 0; rlast = 0; rodd = 0; rbit = 0;
        rh = 0; rmii_rxd = 0; rmii_crs_dv = 0;
    end

    assign sclk = SPEED100 ? ~base : (b >= 4'd5);
    assign rmii_rx_er = 1'b0;

    always @(posedge base) begin
        ref_clk <= ~ref_clk;

        // ---- the MAC's side, once per ref_clk period
        if (ref_clk) begin
            // transmit: one piece every H periods, taken in the middle
            if (rmii_tx_en) begin
                if (!ten_l)
                    th = 0;
                if (th == H / 2) begin
                    tq[tn] = rmii_txd[0];
                    tq[tn + 1] = rmii_txd[1];
                    tn = tn + 2;
                end
                th = (th == H - 1) ? 0 : th + 1;
            end
            ten_l = rmii_tx_en;

            // receive
            if (!rgo && rn >= 4) begin
                rgo = 1;
                rh = 0;
            end
            if (rgo) begin
                if (rh == 0) begin
                    if (rn >= 2) begin
                        rmii_rxd <= rq[1:0];
                        rq = rq >> 2;
                        rn = rn - 2;
                    end
                    else begin
                        rgo = 0;
                        rn = 0;
                        rmii_rxd <= 2'b00;
                    end
                end
                rh = (rh == H - 1) ? 0 : rh + 1;
            end
            rmii_crs_dv <= rcv | rgo;
        end

        // ---- the wire's side, once per bit
        if (b == P - 1) begin
            b <= 0;
            // out
            if (!tgo && tn >= 4)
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
            // in
            if (crs_n) begin
                rcv = 0;
                rodd = 0;
            end
            else if (!rcv) begin
                if (rlast && !rxd) begin
                    rcv = 1;
                    rq[rn] = 1'b1;
                    rq[rn + 1] = 1'b0;
                    rn = rn + 2;
                end
            end
            else if (!rodd) begin
                rbit = rxd;
                rodd = 1;
            end
            else begin
                rq[rn] = rbit;
                rq[rn + 1] = rxd;
                rn = rn + 2;
                rodd = 0;
            end
            rlast = ~crs_n & rxd;
        end
        else
            b <= b + 4'd1;
    end
endmodule
