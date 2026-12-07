// i82586_tx.v - the transmit side of the serial interface
//
// Runs on the transmit clock (10 MHz from the encoder or the PHY; TXD
// and RTS\ change on its falling edge, as on the chip).  Takes a frame
// a byte at a time from the transmit FIFO and sends preamble, start
// delimiter, the bytes least significant bit first and the CRC.
// Carrier is deferred to, a collision is jammed and the frame is tried
// again after the truncated binary exponential backoff.
//
// FIFO entries: {flag[1:0], byte}
//   00  a byte          01  the last byte of the frame
//   10  a marker: see below
//
// Each try ends in one event to the control side: ev_tog flips and
// ev_kind/ev_stat hold still until the next one.
//   EV_OK     frame sent
//   EV_RETRY  collision; send me the frame again
//   EV_FAIL   given up (too many collisions, or the FIFO ran dry)
// After EV_RETRY and EV_FAIL the control side puts a marker in the
// FIFO behind whatever it had already written; this side throws
// everything away up to and including the marker.

module i82586_tx (
    input             clk,              // TXC\ inverted: see i82586.v
    input             rst,              // asynchronous
    output reg        txd,
    output reg        rts_n,
    input             cts_n,
    input             crs_n,
    input             cdt_n,

    input      [9:0]  f_data,
    input             f_empty,
    output reg        f_inc,

    output reg        ev_tog,
    output reg [1:0]  ev_kind,
    output reg [9:0]  ev_stat,          // nocarr, nocts, underrun, defer,
                                        // heart, xcoll, ncoll[3:0]
    // configuration (changes only while nothing is being sent)
    input      [1:0]  cfg_pream,        // 2, 4, 8, 16 bytes with the delimiter
    input      [7:0]  cfg_ifs,          // interframe spacing, bit times
    input      [10:0] cfg_slot,         // slot time, bit times
    input      [3:0]  cfg_retry,        // retries after a collision
    input             cfg_nocrc
);
    localparam [1:0] EV_OK = 2'd0, EV_RETRY = 2'd1, EV_FAIL = 2'd2;

    localparam [3:0] T_IDLE = 4'd0, T_PRE = 4'd1, T_DATA = 4'd2,
                     T_CRC = 4'd3, T_JAM = 4'd4, T_SQE = 4'd5,
                     T_EVENT = 4'd6, T_DRAIN = 4'd7, T_POP = 4'd8;

    reg  [3:0]  t;
    reg  [1:0]  crs_q, cdt_q, cts_q;
    wire        crs = crs_q[1], cdt = cdt_q[1], cts = cts_q[1];

    reg  [7:0]  sh;
    reg  [2:0]  bitn;
    reg         last;
    reg  [7:0]  cnt;                    // preamble, CRC, jam, SQE window
    reg  [31:0] crc;
    reg  [8:0]  ifs;                    // bit times since the wire went quiet
    reg  [4:0]  ncoll;
    reg  [9:0]  bo_slots;               // backoff still to wait
    reg  [10:0] bo_bits;
    reg  [15:0] lfsr;
    reg         defer, heart, crs_seen, nocts;
    reg  [1:0]  kind;
    reg         underrun, xcoll;

    wire [7:0]  pre_bits = (cfg_pream == 2'd0) ? 8'd15 :
                           (cfg_pream == 2'd1) ? 8'd31 :
                           (cfg_pream == 2'd2) ? 8'd63 : 8'd127;

    // CRC-32, one bit, the data bit goes in at the low end
    function [31:0] crc1;
        input [31:0] c;
        input        d;
        crc1 = (c[0] ^ d) ? ((c >> 1) ^ 32'hedb88320) : (c >> 1);
    endfunction

    // the backoff: a random number of slots below 2**min(n, 10)
    wire [3:0]  bo_exp  = (ncoll >= 5'd9) ? 4'd10 : ncoll[3:0] + 4'd1;
    wire [9:0]  bo_mask = ~(10'h3ff << bo_exp);
    wire        backing = (bo_slots != 10'd0) | (bo_bits != 11'd0);

    always @(posedge clk or posedge rst)
        if (rst) begin
            t <= T_IDLE; txd <= 1'b1; rts_n <= 1'b1; f_inc <= 1'b0;
            ev_tog <= 1'b0; ev_kind <= 2'd0; ev_stat <= 10'd0;
            crs_q <= 2'd0; cdt_q <= 2'd0; cts_q <= 2'd0;
            sh <= 8'd0; bitn <= 3'd0; last <= 1'b0; cnt <= 8'd0;
            crc <= 32'hffffffff; ifs <= 9'd0; ncoll <= 5'd0;
            bo_slots <= 10'd0; bo_bits <= 11'd0; lfsr <= 16'hace1;
            defer <= 1'b0; heart <= 1'b0; crs_seen <= 1'b0; nocts <= 1'b0;
            kind <= 2'd0; underrun <= 1'b0; xcoll <= 1'b0;
        end
        else begin
            crs_q <= {crs_q[0], ~crs_n};
            cdt_q <= {cdt_q[0], ~cdt_n};
            cts_q <= {cts_q[0], ~cts_n};
            lfsr <= {lfsr[14:0], lfsr[15] ^ lfsr[13] ^ lfsr[12] ^ lfsr[10]};
            f_inc <= 1'b0;

            // interframe spacing: time since carrier or our own frame
            if (crs || !rts_n)
                ifs <= 9'd0;
            else if (!ifs[8])
                ifs <= ifs + 9'd1;

            // backoff runs whatever else happens
            if (bo_bits != 11'd0)
                bo_bits <= bo_bits - 11'd1;
            else if (bo_slots != 10'd0) begin
                bo_slots <= bo_slots - 10'd1;
                bo_bits <= cfg_slot - 11'd1;
            end

            case (t)
            T_IDLE: begin
                if (!f_empty && !f_inc) begin
                    if (f_data[9])              // a stray marker
                        f_inc <= 1'b1;
                    else if (backing)
                        ;
                    else if (ifs[8] || ifs[7:0] >= cfg_ifs) begin
                        rts_n <= 1'b0;          // with the first bit
                        txd <= 1'b1;
                        cnt <= 8'd1;
                        crc <= 32'hffffffff;
                        crs_seen <= 1'b0;
                        nocts <= 1'b0;
                        heart <= 1'b0;
                        underrun <= 1'b0;
                        xcoll <= 1'b0;
                        t <= T_PRE;
                    end
                    else if (crs)
                        defer <= 1'b1;
                end
            end

            // 1010...1011
            T_PRE: begin
                txd <= (cnt == pre_bits) ? 1'b1 : ~cnt[0];
                cnt <= cnt + 8'd1;
                if (cnt == pre_bits) begin
                    bitn <= 3'd0;
                    t <= T_POP;
                end
                if (cdt) begin cnt <= 8'd0; t <= T_JAM; end
            end

            // the first byte, straight behind the delimiter
            T_POP: begin
                if (f_empty) begin
                    underrun <= 1'b1;
                    kind <= EV_FAIL;
                    rts_n <= 1'b1;
                    t <= T_EVENT;
                end
                else begin
                    txd <= f_data[0];
                    crc <= crc1(crc, f_data[0]);
                    sh <= {1'b0, f_data[7:1]};
                    last <= f_data[8];
                    f_inc <= 1'b1;
                    bitn <= 3'd1;
                    t <= T_DATA;
                end
                if (cdt) begin cnt <= 8'd0; t <= T_JAM; end
            end

            T_DATA: begin
                if (crs) crs_seen <= 1'b1;
                if (!cts) nocts <= 1'b1;
                if (bitn != 3'd0) begin
                    txd <= sh[0];
                    crc <= crc1(crc, sh[0]);
                    sh <= {1'b0, sh[7:1]};
                    bitn <= bitn + 3'd1;
                end
                else if (last) begin
                    if (cfg_nocrc) begin
                        txd <= 1'b1;
                        rts_n <= 1'b1;
                        cnt <= 8'd0;
                        t <= T_SQE;
                    end
                    else begin
                        txd <= ~crc[0];
                        crc <= crc >> 1;
                        cnt <= 8'd1;
                        t <= T_CRC;
                    end
                end
                else if (f_empty || f_inc || f_data[9]) begin
                    // nothing to send: the control side was too slow
                    underrun <= 1'b1;
                    kind <= EV_FAIL;
                    txd <= 1'b1;
                    rts_n <= 1'b1;
                    t <= T_EVENT;
                end
                else begin
                    txd <= f_data[0];
                    crc <= crc1(crc, f_data[0]);
                    sh <= {1'b0, f_data[7:1]};
                    last <= f_data[8];
                    f_inc <= 1'b1;
                    bitn <= 3'd1;
                end
                if (cdt) begin cnt <= 8'd0; t <= T_JAM; end
            end

            T_CRC: begin
                if (crs) crs_seen <= 1'b1;
                if (cnt == 8'd32) begin
                    txd <= 1'b1;
                    rts_n <= 1'b1;
                    cnt <= 8'd0;
                    t <= T_SQE;
                end
                else begin
                    txd <= ~crc[0];
                    crc <= crc >> 1;
                    cnt <= cnt + 8'd1;
                end
                if (cdt) begin cnt <= 8'd0; t <= T_JAM; end
            end

            // 32 bits of jam, then count the collision
            T_JAM: begin
                txd <= 1'b1;
                cnt <= cnt + 8'd1;
                if (cnt == 8'd31) begin
                    rts_n <= 1'b1;
                    ncoll <= ncoll + 5'd1;
                    if (ncoll[3:0] == cfg_retry || ncoll == 5'd15) begin
                        xcoll <= 1'b1;
                        kind <= EV_FAIL;
                    end
                    else begin
                        kind <= EV_RETRY;
                        bo_slots <= lfsr[9:0] & bo_mask;
                        bo_bits <= 11'd0;
                    end
                    t <= T_EVENT;
                end
            end

            // the transceiver's heartbeat: collision detect for a moment
            // just after the frame
            T_SQE: begin
                if (cdt) heart <= 1'b1;
                cnt <= cnt + 8'd1;
                if (cnt == 8'd31) begin
                    kind <= EV_OK;
                    t <= T_EVENT;
                end
            end

            T_EVENT: begin
                ev_kind <= kind;
                ev_stat <= {~crs_seen & (kind == EV_OK), nocts & (kind == EV_OK),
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

            // throw away the rest of this try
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
