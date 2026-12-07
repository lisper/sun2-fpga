// i82586_rx.v - the receive side of the serial interface
//
// Runs on the receive clock (RXD and CRS\ are sampled on its falling
// edge, as on the chip).  The clock has to keep running for a few
// periods after carrier has gone.  Finds the start delimiter, puts the
// bytes together least significant bit first, checks the CRC and hands
// the frame, without its CRC, to the receive FIFO.
//
// FIFO entries: {flag[1:0], byte}
//   01  the first byte of a frame      00  a byte
//   10  end of frame; the byte is {5'b0, overrun, alignment, CRC error}
// A frame too short to have anything in front of its CRC leaves no
// trace.  Overrun: the FIFO was full, bytes are missing.
//
// While the chip sends (RTS\, and until the carrier it caused has gone)
// nothing is received, unless cfg_loop is set.  RTS\ comes from the
// other clock and arrives here two clocks late, when carrier may be up
// already: a reception is given up if RTS\ shows up during the
// preamble.

module i82586_rx (
    input             clk,              // RXC\ inverted: see i82586.v
    input             rst,              // asynchronous
    input             rxd,
    input             crs_n,
    input             rts_n,            // from the transmit side

    output reg [9:0]  f_data,
    output reg        f_inc,
    input             f_full,

    input             cfg_loop
);
    localparam [2:0] R_IDLE = 3'd0, R_HUNT = 3'd1, R_DATA = 3'd2,
                     R_END = 3'd3, R_OWN = 3'd4;

    reg  [2:0]  r;
    reg  [1:0]  rts_q;
    reg         blind;
    reg  [7:0]  sh;
    reg  [2:0]  bitn;
    reg  [31:0] dly;                    // the last four bytes
    reg  [2:0]  ndly;
    reg  [31:0] crc;
    reg  [31:0] crc_b;                  // ... at the last whole byte
    reg         sof_sent, overrun, crc_bad, align;
    wire        crs = ~crs_n;
    wire        rts = rts_q[1];

    function [31:0] crc1;
        input [31:0] c;
        input        d;
        crc1 = (c[0] ^ d) ? ((c >> 1) ^ 32'hedb88320) : (c >> 1);
    endfunction

    wire [7:0]  byte_in = {rxd, sh[7:1]};
    wire [31:0] crc_in  = crc1(crc, rxd);

    always @(posedge clk or posedge rst)
        if (rst) begin
            r <= R_IDLE; rts_q <= 2'd0; blind <= 1'b0; sh <= 8'd0;
            bitn <= 3'd0; dly <= 32'd0; ndly <= 3'd0;
            crc <= 32'hffffffff; sof_sent <= 1'b0; overrun <= 1'b0;
            crc_b <= 32'hffffffff;
            crc_bad <= 1'b0; align <= 1'b0;
            f_data <= 10'd0; f_inc <= 1'b0;
        end
        else begin
            rts_q <= {rts_q[0], ~rts_n};
            f_inc <= 1'b0;
            if (rts)
                blind <= 1'b1;
            else if (!crs)
                blind <= 1'b0;

            case (r)
            R_IDLE:
                if (crs && (cfg_loop || !(blind || rts))) begin
                    sh <= 8'd0;
                    r <= R_HUNT;
                end

            // preamble: wait for 10101011
            R_HUNT: begin
                sh <= byte_in;
                if (!crs)
                    r <= R_IDLE;
                else if (rts && !cfg_loop)
                    r <= R_OWN;                 // it is our own frame
                else if (byte_in == 8'hd5) begin
                    bitn <= 3'd0;
                    ndly <= 3'd0;
                    crc <= 32'hffffffff;
                    crc_b <= 32'hffffffff;
                    sof_sent <= 1'b0;
                    overrun <= 1'b0;
                    r <= R_DATA;
                end
            end

            R_DATA:
                if (!crs) begin
                    // left over bits and a bad CRC: an alignment error
                    crc_bad <= (crc_b != 32'hdebb20e3);
                    align <= (bitn != 3'd0) & (crc_b != 32'hdebb20e3);
                    r <= sof_sent ? R_END : R_IDLE;
                end
                else begin
                    sh <= byte_in;
                    bitn <= bitn + 3'd1;
                    crc <= crc_in;
                    if (bitn == 3'd7) begin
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

            // our own carrier: wait until it has gone
            R_OWN:
                if (!crs)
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
