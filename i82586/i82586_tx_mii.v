// i82586_tx_mii.v - the transmit side for an MII PHY (RTL8201F and the
// like)
//
// The same job as i82586_tx.v, a nibble at a time: runs on the PHY's
// TX_CLK (2.5 MHz at 10 Mbit), TXD[3:0] and TX_EN change on its rising
// edge.  Preamble is 5 5 5 ... D, the low nibble of a byte goes first.
// CRS and COL come from the PHY whenever they like and are
// synchronised here.
//
// The FIFO entries and the events are those of i82586_tx.v.  The
// chip's times are in bit times; they are divided by four here.
//
// fdx: full duplex.  Nothing is deferred to, COL is ignored and "no
// carrier" is never reported (a PHY in full duplex shows CRS for
// received frames only).

module i82586_tx_mii (
    input             clk,              // TX_CLK
    input             rst,              // asynchronous
    input             ce,               // 1, or one clock per nibble (RMII)
    output reg [3:0]  txd,
    output reg        tx_en,
    input             crs,
    input             col,
    input             fdx,

    input      [9:0]  f_data,
    input             f_empty,
    output reg        f_inc,

    output reg        ev_tog,
    output reg [1:0]  ev_kind,
    output reg [9:0]  ev_stat,          // nocarr, nocts, underrun, defer,
                                        // heart, xcoll, ncoll[3:0]
    input      [1:0]  cfg_pream,
    input      [7:0]  cfg_ifs,
    input      [10:0] cfg_slot,
    input      [3:0]  cfg_retry,
    input             cfg_nocrc
);
    localparam [1:0] EV_OK = 2'd0, EV_RETRY = 2'd1, EV_FAIL = 2'd2;

    localparam [3:0] T_IDLE = 4'd0, T_PRE = 4'd1, T_LO = 4'd2,
                     T_HI = 4'd3, T_CRC = 4'd4, T_JAM = 4'd5,
                     T_SQE = 4'd6, T_EVENT = 4'd7, T_DRAIN = 4'd8;

    reg  [3:0]  t;
    reg  [1:0]  crs_q, col_q;
    wire        crs_s = crs_q[1];
    wire        col_s = col_q[1] & ~fdx;

    reg  [3:0]  hi;
    reg         last;
    reg  [5:0]  cnt;                    // preamble, CRC, jam, SQE window
    reg  [31:0] crc;
    reg  [6:0]  ifs;                    // nibbles since the wire went quiet
    reg  [4:0]  ncoll;
    reg  [9:0]  bo_slots;
    reg  [8:0]  bo_nib;
    reg  [15:0] lfsr;
    reg         defer, heart, crs_seen;
    reg  [1:0]  kind;
    reg         underrun, xcoll;

    // nibbles of preamble with the delimiter, less one
    wire [5:0]  pre_last = (cfg_pream == 2'd0) ? 6'd3 :
                           (cfg_pream == 2'd1) ? 6'd7 :
                           (cfg_pream == 2'd2) ? 6'd15 : 6'd31;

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

    wire [3:0]  bo_exp  = (ncoll >= 5'd9) ? 4'd10 : ncoll[3:0] + 4'd1;
    wire [9:0]  bo_mask = ~(10'h3ff << bo_exp);
    wire        backing = (bo_slots != 10'd0) | (bo_nib != 9'd0);
    wire        ifs_ok  = fdx | ifs[6] | (ifs[5:0] >= cfg_ifs[7:2]);

    always @(posedge clk or posedge rst)
        if (rst) begin
            t <= T_IDLE; txd <= 4'd0; tx_en <= 1'b0; f_inc <= 1'b0;
            ev_tog <= 1'b0; ev_kind <= 2'd0; ev_stat <= 10'd0;
            crs_q <= 2'd0; col_q <= 2'd0;
            hi <= 4'd0; last <= 1'b0; cnt <= 6'd0;
            crc <= 32'hffffffff; ifs <= 7'd0; ncoll <= 5'd0;
            bo_slots <= 10'd0; bo_nib <= 9'd0; lfsr <= 16'hace1;
            defer <= 1'b0; heart <= 1'b0; crs_seen <= 1'b0;
            kind <= 2'd0; underrun <= 1'b0; xcoll <= 1'b0;
        end
        else if (ce) begin
            crs_q <= {crs_q[0], crs};
            col_q <= {col_q[0], col};
            lfsr <= {lfsr[14:0], lfsr[15] ^ lfsr[13] ^ lfsr[12] ^ lfsr[10]};
            f_inc <= 1'b0;

            if (crs_s || tx_en)
                ifs <= 7'd0;
            else if (!ifs[6])
                ifs <= ifs + 7'd1;

            if (bo_nib != 9'd0)
                bo_nib <= bo_nib - 9'd1;
            else if (bo_slots != 10'd0) begin
                bo_slots <= bo_slots - 10'd1;
                bo_nib <= cfg_slot[10:2] - 9'd1;
            end

            case (t)
            T_IDLE:
                if (!f_empty && !f_inc) begin
                    if (f_data[9])              // a stray marker
                        f_inc <= 1'b1;
                    else if (backing)
                        ;
                    else if (ifs_ok) begin
                        tx_en <= 1'b1;
                        txd <= (pre_last == 6'd0) ? 4'hd : 4'h5;
                        cnt <= 6'd1;
                        crc <= 32'hffffffff;
                        crs_seen <= 1'b0;
                        heart <= 1'b0;
                        underrun <= 1'b0;
                        xcoll <= 1'b0;
                        t <= T_PRE;
                    end
                    else if (crs_s)
                        defer <= 1'b1;
                end

            T_PRE: begin
                txd <= (cnt == pre_last) ? 4'hd : 4'h5;
                cnt <= cnt + 6'd1;
                if (cnt == pre_last)
                    t <= T_LO;
                if (col_s) begin cnt <= 6'd0; t <= T_JAM; end
            end

            // the low nibble: the byte comes out of the FIFO here
            T_LO: begin
                if (crs_s) crs_seen <= 1'b1;
                if (f_empty || f_inc || f_data[9]) begin
                    underrun <= 1'b1;           // the control side was too slow
                    kind <= EV_FAIL;
                    tx_en <= 1'b0;
                    txd <= 4'd0;
                    t <= T_EVENT;
                end
                else begin
                    txd <= f_data[3:0];
                    hi <= f_data[7:4];
                    last <= f_data[8];
                    crc <= crc4(crc, f_data[3:0]);
                    f_inc <= 1'b1;
                    t <= T_HI;
                end
                if (col_s) begin cnt <= 6'd0; t <= T_JAM; end
            end
            T_HI: begin
                txd <= hi;
                crc <= crc4(crc, hi);
                cnt <= 6'd0;
                t <= !last ? T_LO : cfg_nocrc ? T_SQE : T_CRC;
                if (col_s) begin cnt <= 6'd0; t <= T_JAM; end
            end

            // eight nibbles; T_SQE takes TX_EN away
            T_CRC: begin
                if (crs_s) crs_seen <= 1'b1;
                txd <= ~crc[3:0];
                crc <= crc >> 4;
                cnt <= cnt + 6'd1;
                if (cnt == 6'd7) begin
                    cnt <= 6'd0;
                    t <= T_SQE;
                end
                if (col_s) begin cnt <= 6'd0; t <= T_JAM; end
            end

            // 32 bits of jam, then count the collision
            T_JAM: begin
                txd <= 4'hf;
                cnt <= cnt + 6'd1;
                if (cnt == 6'd8) begin
                    tx_en <= 1'b0;
                    txd <= 4'd0;
                    ncoll <= ncoll + 5'd1;
                    if (ncoll[3:0] == cfg_retry || ncoll == 5'd15) begin
                        xcoll <= 1'b1;
                        kind <= EV_FAIL;
                    end
                    else begin
                        kind <= EV_RETRY;
                        bo_slots <= lfsr[9:0] & bo_mask;
                        bo_nib <= 9'd0;
                    end
                    t <= T_EVENT;
                end
            end

            // the frame is out; the heartbeat (COL for a moment) may
            // follow
            T_SQE: begin
                tx_en <= 1'b0;
                txd <= 4'd0;
                if (col_s && cnt != 6'd0) heart <= 1'b1;
                cnt <= cnt + 6'd1;
                if (cnt == 6'd8) begin
                    kind <= EV_OK;
                    t <= T_EVENT;
                end
            end

            T_EVENT: begin
                ev_kind <= kind;
                ev_stat <= {~crs_seen & ~fdx & (kind == EV_OK), 1'b0,
                            underrun, defer, heart, xcoll,
                            (kind == EV_OK || xcoll) ? ncoll[3:0] : 4'd0};
                ev_tog <= ~ev_tog;
                defer <= 1'b0;
                if (kind == EV_OK) begin
                    ncoll <= 5'd0;
                    t <= T_IDLE;
                end
                else begin
                    if (kind == EV_FAIL) ncoll <= 5'd0;
                    t <= T_DRAIN;
                end
            end

            T_DRAIN:
                if (!f_empty && !f_inc) begin
                    f_inc <= 1'b1;
                    if (f_data[9])
                        t <= T_IDLE;
                end

            default: t <= T_IDLE;
            endcase
        end
endmodule
