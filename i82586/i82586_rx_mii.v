// i82586_rx_mii.v - the receive side for an MII PHY
//
// The same job as i82586_rx.v, a nibble at a time: runs on the PHY's
// RX_CLK, RXD[3:0], RX_DV and RX_ER are sampled on its rising edge.  A
// frame is what RX_DV frames: preamble nibbles (5), the delimiter (D),
// then bytes, low nibble first.  RX_ER anywhere in the frame makes it
// a CRC error.  An odd nibble at the end with a bad CRC is an
// alignment error.
//
// The FIFO entries are those of i82586_rx.v.
//
// In half duplex a 10 Mbit PHY shows the MAC its own frame on the
// receive side; while TX_EN is up (and until RX_DV has gone again)
// nothing is received, unless cfg_loop or fdx is set.

module i82586_rx_mii (
    input             clk,              // RX_CLK
    input             rst,              // asynchronous
    input             ce,               // 1, or one clock per nibble (RMII)
    input      [3:0]  rxd,
    input             rx_dv,
    input             rx_er,
    input             tx_en,            // from the transmit side
    input             fdx,

    output reg [9:0]  f_data,
    output reg        f_inc,
    input             f_full,

    input             cfg_loop
);
    localparam [2:0] R_IDLE = 3'd0, R_HUNT = 3'd1, R_DATA = 3'd2,
                     R_END = 3'd3, R_OWN = 3'd4;

    reg  [2:0]  r;
    reg  [1:0]  txen_q;
    reg         blind;
    reg  [3:0]  prev, lo;
    reg         half;
    reg  [31:0] dly;                    // the last four bytes
    reg  [2:0]  ndly;
    reg  [31:0] crc, crc_b;             // ... at the last whole byte
    reg         sof_sent, overrun, crc_bad, align, err;
    wire        own  = txen_q[1];
    wire        all  = cfg_loop | fdx;  // hear everything

    function [31:0] crc1;
        input [31:0] c;
        input        d;
        crc1 = (c[0] ^ d) ? ((c >> 1) ^ 32'hedb88320) : (c >> 1);
    endfunction
    function [31:0] crc4;
        input [31:0] c;
        input [3:0]  d;
        crc4 = crc1(crc1(crc1(crc1(c, d[0]), d[1]), d[2]), d[3]);
    endfunction

    wire [7:0]  byte_in = {rxd, lo};
    wire [31:0] crc_in  = crc4(crc, rxd);

    always @(posedge clk or posedge rst)
        if (rst) begin
            r <= R_IDLE; txen_q <= 2'd0; blind <= 1'b0;
            prev <= 4'd0; lo <= 4'd0; half <= 1'b0;
            dly <= 32'd0; ndly <= 3'd0;
            crc <= 32'hffffffff; crc_b <= 32'hffffffff;
            sof_sent <= 1'b0; overrun <= 1'b0; crc_bad <= 1'b0;
            align <= 1'b0; err <= 1'b0;
            f_data <= 10'd0; f_inc <= 1'b0;
        end
        else if (ce) begin
            txen_q <= {txen_q[0], tx_en};
            f_inc <= 1'b0;
            if (own)
                blind <= 1'b1;
            else if (!rx_dv)
                blind <= 1'b0;

            case (r)
            R_IDLE:
                if (rx_dv && (all || !(blind || own))) begin
                    prev <= rxd;
                    r <= R_HUNT;
                end

            // preamble: wait for a D behind a 5
            R_HUNT: begin
                prev <= rxd;
                if (!rx_dv)
                    r <= R_IDLE;
                else if (own && !all)
                    r <= R_OWN;                 // it is our own frame
                else if (rxd == 4'hd && prev == 4'h5) begin
                    half <= 1'b0;
                    ndly <= 3'd0;
                    crc <= 32'hffffffff;
                    crc_b <= 32'hffffffff;
                    sof_sent <= 1'b0;
                    overrun <= 1'b0;
                    err <= 1'b0;
                    r <= R_DATA;
                end
            end

            R_DATA:
                if (!rx_dv) begin
                    crc_bad <= (crc_b != 32'hdebb20e3) | err;
                    align <= half & (crc_b != 32'hdebb20e3);
                    r <= sof_sent ? R_END : R_IDLE;
                end
                else begin
                    if (rx_er) err <= 1'b1;
                    crc <= crc_in;
                    half <= ~half;
                    if (!half)
                        lo <= rxd;
                    else begin
                        crc_b <= crc_in;
                        dly <= {byte_in, dly[31:8]};
                        if (ndly != 3'd4)
                            ndly <= ndly + 3'd1;
                        else if (overrun)
                            ;
                        else if (f_full)
                            overrun <= 1'b1;
                        else begin
                            f_data <= {1'b0, ~sof_sent, dly[7:0]};
                            f_inc <= 1'b1;
                            sof_sent <= 1'b1;
                        end
                    end
                end

            R_OWN:
                if (!rx_dv)
                    r <= R_IDLE;

            // the end mark has to get through
            R_END:
                if (!f_full && !f_inc) begin
                    f_data <= {2'b10, 5'd0, overrun, align, crc_bad & ~align};
                    f_inc <= 1'b1;
                    r <= R_IDLE;
                end
            default: r <= R_IDLE;
            endcase
        end
endmodule
