// sd_spi.v - an SD card as the disk of sc_core.v
//
// Talks to the card in SPI mode (CS, SCK, MOSI, MISO; the four signals
// of a microSD socket's DAT3, CLK, CMD and DAT0).  After reset the card
// is initialised at a slow clock: 80 clocks with CS high, CMD0, CMD8,
// ACMD41 until the card leaves idle, CMD58 to find out whether it is
// addressed in blocks (SDHC/SDXC) or bytes, CMD16 for the latter.  Then
// each blk_rd is a CMD17 and each blk_wr a CMD24 of one 512 byte block
// at blk_lba + LBA_OFFSET.  Requests that arrive during the
// initialisation wait for it; if there is no usable card they are
// answered with blk_err.
//
// The disk image goes onto the card raw (dd if=disk.img of=/dev/sdX),
// or behind a partition table with LBA_OFFSET set to where it starts.
//
// SCK is clk / (2 * INIT_DIV) during initialisation, which has to be
// 400 kHz or less, and clk / (2 * FAST_DIV) afterwards.  The defaults
// are for a 10 MHz clk: 312 kHz and 5 MHz.
//
// CRCs are not checked and not generated (SPI mode leaves them off)
// except for the fixed ones of CMD0 and CMD8.
//
// Synthesizable.

module sd_spi (
    input             clk,
    input             reset,

    input             blk_rd,
    input             blk_wr,
    input      [31:0] blk_lba,
    output reg        blk_done,
    output reg        blk_err,
    output reg [8:0]  blk_addr,
    output reg [7:0]  blk_wdata,
    output reg        blk_we,
    input      [7:0]  blk_rdata,

    output reg        sd_cs_n,
    output reg        sd_sck,
    output reg        sd_mosi,
    input             sd_miso,

    output            sd_ready,     // initialised
    output            sd_failed     // no card, or one that does not answer
);

    parameter        INIT_DIV   = 16;
    parameter        FAST_DIV   = 1;
    parameter [31:0] LBA_OFFSET = 32'd0;
    parameter        RETRY_BITS = 18;   // bytes to wait for a data token or
                                        // for the end of a write: 2**RETRY_BITS
                                        // (0.4 s at 5 MHz)
    parameter        INIT_BITS  = 12;   // ACMD41 tries: 2**INIT_BITS

    localparam [4:0]
        S_RESET  = 5'd0,  S_PWR    = 5'd1,  S_CMD0   = 5'd2,
        S_CMD8   = 5'd3,  S_CMD8R  = 5'd4,  S_CMD55  = 5'd5,
        S_ACMD41 = 5'd6,  S_CMD58  = 5'd7,  S_CMD58R = 5'd8,
        S_CMD16  = 5'd9,  S_IDLE   = 5'd10, S_RCMD   = 5'd11,
        S_RTOKEN = 5'd12, S_RDATA  = 5'd13, S_RCRC   = 5'd14,
        S_WCMD   = 5'd15, S_WTOKEN = 5'd16, S_WDATA  = 5'd17,
        S_WCRC   = 5'd18, S_WRESP  = 5'd19, S_WBUSY  = 5'd20,
        S_FINISH = 5'd21, S_DONE   = 5'd22, S_WAIT   = 5'd23,
        S_FAIL   = 5'd24,
        // sending a command: gap, six bytes, then the R1 response
        C_GAP    = 5'd25, C_BYTE   = 5'd26, C_R1     = 5'd27;

    reg  [4:0]  st, ret;
    reg         fast, ccs, v2, err;
    reg  [RETRY_BITS:0] tries;
    reg  [9:0]  n;

    // the command being sent
    reg  [5:0]  cmd;
    reg  [31:0] arg;
    reg  [7:0]  crc;
    reg  [2:0]  cn;
    reg  [3:0]  rn;
    reg  [7:0]  r1;

    // ---------------- one byte on the wire ----------------
    reg         x_go;
    reg  [7:0]  x_tx;
    reg         x_busy, x_done;
    reg  [7:0]  x_sh, x_rx;
    reg  [3:0]  x_bit;
    reg  [7:0]  x_div;
    wire [7:0]  divm1 = fast ? (FAST_DIV - 1) : (INIT_DIV - 1);

    always @(posedge clk) begin
        x_done <= 1'b0;
        if (reset) begin
            x_busy <= 1'b0;
            sd_sck <= 1'b0;
            sd_mosi <= 1'b1;
            x_rx <= 8'hff;
            x_bit <= 4'd0;
            x_div <= 8'd0;
            x_sh <= 8'hff;
        end
        else if (!x_busy) begin
            if (x_go) begin
                x_busy <= 1'b1;
                x_sh <= x_tx;
                sd_mosi <= x_tx[7];
                x_bit <= 4'd8;
                x_div <= divm1;
            end
        end
        else if (x_div != 8'd0)
            x_div <= x_div - 8'd1;
        else begin
            x_div <= divm1;
            if (!sd_sck) begin
                sd_sck <= 1'b1;                 // the card and we sample
                x_rx <= {x_rx[6:0], sd_miso};
            end
            else begin
                sd_sck <= 1'b0;
                x_bit <= x_bit - 4'd1;
                if (x_bit == 4'd1) begin
                    x_busy <= 1'b0;
                    x_done <= 1'b1;
                    sd_mosi <= 1'b1;
                end
                else begin
                    x_sh <= {x_sh[6:0], 1'b1};
                    sd_mosi <= x_sh[6];
                end
            end
        end
    end

    assign sd_ready  = (st >= S_IDLE) & (st <= S_WAIT);
    assign sd_failed = (st == S_FAIL);

    wire [31:0] lba  = blk_lba + LBA_OFFSET;
    wire [31:0] addr = ccs ? lba : {lba[22:0], 9'd0};
    wire        idle = ~x_busy & ~x_go & ~x_done;

    // send one byte and come back with x_done
    task send;
        input [7:0] b;
        begin
            x_tx <= b;
            x_go <= 1'b1;
        end
    endtask

    // start a command; its R1 arrives in r1 in state "back"
    task command;
        input [5:0]  c;
        input [31:0] a;
        input [7:0]  k;
        input [4:0]  back;
        begin
            cmd <= c;
            arg <= a;
            crc <= k;
            ret <= back;
            sd_cs_n <= 1'b1;
            st <= C_GAP;
            cn <= 3'd0;
        end
    endtask

    always @(posedge clk) begin
        x_go <= 1'b0;
        blk_done <= 1'b0;
        blk_we <= 1'b0;

        if (reset) begin
            st <= S_RESET;
            sd_cs_n <= 1'b1;
            fast <= 1'b0;
            ccs <= 1'b0;
            v2 <= 1'b0;
            err <= 1'b0;
            blk_err <= 1'b0;
            tries <= 0;
            n <= 10'd0;
            blk_addr <= 9'd0;
            blk_wdata <= 8'd0;
            x_tx <= 8'hff;
            cn <= 3'd0;
            rn <= 4'd0;
            r1 <= 8'hff;
            cmd <= 6'd0;
            arg <= 32'd0;
            crc <= 8'hff;
            ret <= S_RESET;
        end
        else
            case (st)
            // ---------- initialisation ----------
            S_RESET: begin
                n <= 10'd0;
                tries <= 0;
                st <= S_PWR;
            end
            S_PWR:                              // 80 clocks, CS high
                if (idle) begin
                    if (n == 10'd10)
                        command(6'd0, 32'd0, 8'h95, S_CMD0);
                    else begin
                        send(8'hff);
                        n <= n + 10'd1;
                    end
                end
            S_CMD0:
                if (r1 == 8'h01)
                    command(6'd8, 32'h000001aa, 8'h87, S_CMD8);
                else if (tries[4])
                    st <= S_FAIL;
                else begin
                    tries <= tries + 1'b1;
                    command(6'd0, 32'd0, 8'h95, S_CMD0);
                end
            S_CMD8: begin
                tries <= 0;
                n <= 10'd0;
                if (r1[2]) begin                // illegal command: version 1
                    v2 <= 1'b0;
                    command(6'd55, 32'd0, 8'hff, S_CMD55);
                end
                else begin
                    v2 <= 1'b1;
                    st <= S_CMD8R;
                end
            end
            S_CMD8R:                            // four more bytes of R7
                if (x_done) begin
                    if (n == 10'd3)
                        command(6'd55, 32'd0, 8'hff, S_CMD55);
                    n <= n + 10'd1;
                end
                else if (idle)
                    send(8'hff);
            S_CMD55:
                command(6'd41, {1'b0, v2, 30'd0}, 8'hff, S_ACMD41);
            S_ACMD41:
                if (r1 == 8'h00) begin
                    n <= 10'd0;
                    if (v2)
                        command(6'd58, 32'd0, 8'hff, S_CMD58);
                    else
                        command(6'd16, 32'd512, 8'hff, S_CMD16);
                end
                else if (r1 != 8'h01 || tries[INIT_BITS])
                    st <= S_FAIL;
                else begin
                    tries <= tries + 1'b1;
                    command(6'd55, 32'd0, 8'hff, S_CMD55);
                end
            S_CMD58:
                if (r1 != 8'h00)
                    st <= S_FAIL;
                else
                    st <= S_CMD58R;
            S_CMD58R:                           // the OCR; CCS is bit 30
                if (x_done) begin
                    if (n == 10'd0)
                        ccs <= x_rx[6];
                    if (n == 10'd3) begin
                        if (ccs)
                            st <= S_FINISH;
                        else
                            command(6'd16, 32'd512, 8'hff, S_CMD16);
                    end
                    n <= n + 10'd1;
                end
                else if (idle)
                    send(8'hff);
            S_CMD16:
                if (r1 != 8'h00)
                    st <= S_FAIL;
                else
                    st <= S_FINISH;

            // ---------- requests ----------
            S_IDLE: begin
                fast <= 1'b1;
                err <= 1'b0;
                n <= 10'd0;
                tries <= 0;
                blk_addr <= 9'd0;
                if (blk_rd)
                    command(6'd17, addr, 8'hff, S_RCMD);
                else if (blk_wr)
                    command(6'd24, addr, 8'hff, S_WCMD);
            end

            S_RCMD:
                if (r1 != 8'h00) begin
                    err <= 1'b1;
                    st <= S_FINISH;
                end
                else
                    st <= S_RTOKEN;
            S_RTOKEN:                           // wait for 0xfe
                if (x_done) begin
                    if (x_rx == 8'hfe)
                        st <= S_RDATA;
                    else if (x_rx != 8'hff || tries[RETRY_BITS]) begin
                        err <= 1'b1;
                        st <= S_FINISH;
                    end
                    else
                        tries <= tries + 1'b1;
                end
                else if (idle)
                    send(8'hff);
            S_RDATA:
                if (x_done) begin
                    blk_addr <= n[8:0];
                    blk_wdata <= x_rx;
                    blk_we <= 1'b1;
                    n <= n + 10'd1;
                    if (n == 10'd511)
                        st <= S_RCRC;
                end
                else if (idle)
                    send(8'hff);
            S_RCRC:                             // two bytes, not checked
                if (x_done) begin
                    n <= n + 10'd1;
                    if (n == 10'd513)
                        st <= S_FINISH;
                end
                else if (idle)
                    send(8'hff);

            S_WCMD:
                if (r1 != 8'h00) begin
                    err <= 1'b1;
                    st <= S_FINISH;
                end
                else
                    st <= S_WTOKEN;
            S_WTOKEN:                           // a gap, then the token
                if (x_done) begin
                    n <= n + 10'd1;
                    if (n == 10'd1) begin
                        n <= 10'd0;
                        st <= S_WDATA;
                    end
                end
                else if (idle)
                    send(n == 10'd0 ? 8'hff : 8'hfe);
            S_WDATA:
                // blk_addr was set at least a byte time ago, so the
                // buffer's output is the byte it selects
                if (x_done) begin
                    n <= n + 10'd1;
                    if (n == 10'd511) begin
                        n <= 10'd0;
                        st <= S_WCRC;
                    end
                end
                else if (idle) begin
                    send(blk_rdata);
                    blk_addr <= n[8:0] + 9'd1;
                end
            S_WCRC:
                if (x_done) begin
                    n <= n + 10'd1;
                    if (n == 10'd1)
                        st <= S_WRESP;
                end
                else if (idle)
                    send(8'hff);
            S_WRESP:                            // xxx0sss1, sss 010 = taken
                if (x_done) begin
                    if (x_rx != 8'hff) begin
                        if (x_rx[4:0] != 5'b00101)
                            err <= 1'b1;
                        tries <= 0;
                        st <= S_WBUSY;
                    end
                    else if (tries[4]) begin
                        err <= 1'b1;
                        st <= S_FINISH;
                    end
                    else
                        tries <= tries + 1'b1;
                end
                else if (idle)
                    send(8'hff);
            S_WBUSY:                            // the card holds MISO low
                if (x_done) begin
                    if (x_rx == 8'hff)
                        st <= S_FINISH;
                    else if (tries[RETRY_BITS]) begin
                        err <= 1'b1;
                        st <= S_FINISH;
                    end
                    else
                        tries <= tries + 1'b1;
                end
                else if (idle)
                    send(8'hff);

            S_FINISH:                           // CS up, eight more clocks
                if (x_done)
                    st <= fast ? S_DONE : S_IDLE;
                else if (idle) begin
                    sd_cs_n <= 1'b1;
                    send(8'hff);
                end
            S_DONE: begin
                blk_done <= 1'b1;
                blk_err <= err;
                st <= S_WAIT;
            end
            S_WAIT:
                if (!blk_done && !blk_rd && !blk_wr)
                    st <= S_IDLE;

            S_FAIL: begin                       // no card
                sd_cs_n <= 1'b1;
                if ((blk_rd || blk_wr) && !blk_done) begin
                    blk_done <= 1'b1;
                    blk_err <= 1'b1;
                end
            end

            // ---------- a command ----------
            C_GAP:                              // eight clocks, CS high
                if (x_done) begin
                    sd_cs_n <= 1'b0;
                    st <= C_BYTE;
                end
                else if (idle)
                    send(8'hff);
            C_BYTE:
                if (x_done) begin
                    cn <= cn + 3'd1;
                    if (cn == 3'd5) begin
                        rn <= 4'd0;
                        st <= C_R1;
                    end
                end
                else if (idle)
                    case (cn)
                    3'd0:    send({2'b01, cmd});
                    3'd1:    send(arg[31:24]);
                    3'd2:    send(arg[23:16]);
                    3'd3:    send(arg[15:8]);
                    3'd4:    send(arg[7:0]);
                    default: send(crc | 8'h01);
                    endcase
            C_R1:                               // the first byte with bit 7 low
                if (x_done) begin
                    r1 <= x_rx;
                    rn <= rn + 4'd1;
                    if (!x_rx[7] || rn == 4'd15)
                        st <= ret;
                end
                else if (idle)
                    send(8'hff);

            default:
                st <= S_RESET;
            endcase
    end

endmodule
