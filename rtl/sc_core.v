// sc_core.v - Sun-2 Multibus SCSI board ("sc", 501-1006) with the disk
// built in
//
// The real board is a host adapter: registers that expose the SCSI bus
// almost signal for signal, and a DMA engine that moves the data phase
// to or from memory through the CPU board's DVMA window.  This module
// keeps the register interface and the DMA engine and replaces the SCSI
// bus by the target itself: one disk, SCSI id 0, LUN 0, whose sectors
// come from a block device behind the blk_ ports.  Two block devices
// exist: sc_disk_sim.v (a file, simulation only) and sd_spi.v (an SD
// card).
//
// Registers, at Multibus memory address BASE (68000 addresses and byte
// order; the CPU board swaps bytes on the way to the Multibus):
//
//   +0  data      byte   SCSI data lines; an access in a data phase
//                        handshakes one byte
//   +2  cmd_stat  byte   an access handshakes one byte in any phase
//   +4  icr       word   interface control, see the ICR_ bits
//   +8  dma_addr  long   68000 address less 0xf00000
//   +c  dma_count word   ones complement of the bytes still to move
//
// All Multibus signals here are active high and split into in, out and
// output enable; mb_sc_slot.v puts them on the active low bus lines.
// Everything is clocked by clk, which has to be the CPU board's bus
// clock or faster; the bus inputs are sampled, not used as clocks.
//
// Synthesizable.  The sector buffer is a 512 byte RAM with a registered
// read, shared with the block device.
//
// The behaviour follows cpu/sim/sun2_dev.h (struct Sc), which the boot
// PROM and SunOS 3.2 are known to work with.

module sc_core (
    input         clk,
    input         reset,

    // Multibus, as a slave and as a master
    input  [19:0] mb_addr_i,
    input         mb_bhen_i,
    input         mb_mrdc_i,
    input         mb_mwtc_i,
    input  [15:0] mb_data_i,
    input         mb_xack_i,
    input         mb_bprn_i,        // we may take the bus
    input         mb_busy_i,        // somebody has it

    output [19:0] mb_addr_o,
    output        mb_bhen_o,
    output        mb_addr_oe,       // address, BHEN and commands driven
    output [15:0] mb_data_o,
    output        mb_data_oe,
    output        mb_mrdc_o,
    output        mb_mwtc_o,
    output        mb_xack_o,        // open collector: drive low when set
    output        mb_busy_o,        // the same
    output        mb_cbrq_o,        // the same
    output        irq,

    // block device: 512 byte sectors.  blk_rd or blk_wr stays up until
    // the device answers with one clock of blk_done (and blk_err).  In
    // between the device owns the sector buffer.
    output reg        blk_rd,
    output reg        blk_wr,
    output reg [31:0] blk_lba,
    input             blk_done,
    input             blk_err,
    input      [8:0]  blk_addr,
    input      [7:0]  blk_wdata,
    input             blk_we,
    output     [7:0]  blk_rdata
);

    parameter [19:0] BASE = 20'h80000;
    parameter        TMO  = 12;         // DMA cycle time out, 2**TMO clocks

    // interface control register
    localparam ICR_BUSERR = 14, ICR_IRQ = 12, ICR_REQ = 11, ICR_MSG = 10,
               ICR_CD = 9, ICR_IO = 8, ICR_BSY = 6;
    // writable: 5 SEL, 4 RST, 3 parity enable, 2 word mode, 1 DMA
    // enable, 0 interrupt enable

    // SCSI bus phase
    localparam [2:0] FREE = 3'd0, CMD = 3'd1, DOUT = 3'd2, DIN = 3'd3,
                     STAT = 3'd4, MSGIN = 3'd5;

    // target
    localparam [2:0] T_IDLE = 3'd0, T_EXEC = 3'd1, T_RDBLK = 3'd2,
                     T_RDSET = 3'd3, T_DIN = 3'd4, T_DOUT = 3'd5,
                     T_WRBLK = 3'd6, T_ABORT = 3'd7;

    // DMA
    localparam [3:0] D_IDLE = 4'd0, D_GET2 = 4'd1, D_REQ = 4'd2,
                     D_ADDR = 4'd3, D_CMD = 4'd4, D_END = 4'd5,
                     D_REL = 4'd6, D_PUT1 = 4'd7, D_PUT2 = 4'd8,
                     D_FIN = 4'd9;

    localparam [1:0] SRC_SECTOR = 2'd0, SRC_SENSE = 2'd1, SRC_ZERO = 2'd2;

    reg  [2:0]  phase;
    reg  [2:0]  t;
    reg         ready;              // REQ: a byte can be handshaken
    reg  [7:0]  c0, c1, c2, c3, c4;
    reg  [3:0]  cdbpos, cdblen;
    reg  [17:0] remain;             // bytes left in the data phase
    reg  [17:0] dix;                // bytes moved in the data phase
    reg  [8:0]  bpos;               // place in the sector buffer
    reg  [1:0]  src;
    reg         dowrite;
    reg  [7:0]  status;
    reg  [7:0]  sense, sense_l;

    reg  [7:0]  data_out;
    reg  [5:0]  icr_rw;
    reg         irq_req, buserr;
    reg  [23:0] dma_addr;
    reg  [15:0] dma_count;

    reg  [3:0]  d;
    reg         d_wr, d_word;
    reg  [15:0] d_data;
    reg         own;                // we are the bus master
    reg         xack_s;
    reg  [TMO:0] tmo;

    // ---------------- sector buffer ----------------
    reg  [7:0]  sbuf [0:511];
    reg  [7:0]  sbuf_q;
    wire        be_active = blk_rd | blk_wr;
    wire        fe_we;
    wire [7:0]  fe_wdata;
    wire [8:0]  sb_addr  = be_active ? blk_addr : bpos;
    wire        sb_we    = be_active ? blk_we : fe_we;
    wire [7:0]  sb_wdata = be_active ? blk_wdata : fe_wdata;

    always @(posedge clk) begin
        if (sb_we)
            sbuf[sb_addr] <= sb_wdata;
        sbuf_q <= sbuf[sb_addr];
    end
    assign blk_rdata = sbuf_q;

    // ---------------- Multibus slave ----------------
    reg         s_cmd_s, s_ack, s_rd;
    reg  [15:0] s_rdata;

    wire        s_sel  = (mb_addr_i[19:4] == BASE[19:4]) & ~own;
    wire        s_cmd  = mb_mrdc_i | mb_mwtc_i;
    wire        acc    = s_cmd_s & s_cmd & s_sel & ~s_ack;
    wire [2:0]  regn   = mb_addr_i[3:1];
    wire        a_word = mb_bhen_i;
    // a byte at an even 68000 address (D15-8) is an odd Multibus byte
    wire        a_hi   = a_word | mb_addr_i[0];
    wire        a_lo   = a_word | ~mb_addr_i[0];
    wire [15:0] wv     = a_word ? mb_data_i :
                         {mb_data_i[7:0], mb_data_i[7:0]};
    wire        a_rd   = acc & mb_mrdc_i;
    wire        a_wr   = acc & mb_mwtc_i & ~mb_mrdc_i;

    assign mb_xack_o = s_ack & s_cmd;

    // ---------------- target bytes ----------------
    wire [7:0]  din_byte = (src == SRC_SECTOR) ? sbuf_q :
                           (src == SRC_SENSE && dix == 18'd0) ? sense_l :
                           8'h00;
    wire [7:0]  tgt_byte = (phase == DIN) ? din_byte :
                           (phase == STAT) ? status : 8'h00;

    wire        in_din  = (phase == DIN) & (t == T_DIN) & ready;
    wire        in_dout = (phase == DOUT) & (t == T_DOUT) & ready;
    wire        in_cmd  = (phase == CMD) & (t == T_IDLE) & ready;

    // handshakes asked for by the processor
    wire        sl_in  = a_rd & a_hi &
                         ((regn == 3'd0 & in_din) |
                          (regn == 3'd1 & (in_din | phase == STAT |
                                           phase == MSGIN)));
    wire        sl_out = a_wr & a_hi &
                         ((regn == 3'd0 & in_dout) |
                          (regn == 3'd1 & (in_dout | in_cmd)));

    // ... and by the DMA engine
    wire [15:0] cnt     = ~dma_count;
    wire        dma_go  = icr_rw[1] & ~buserr & ~acc & (cnt != 16'd0) &
                          (in_din | in_dout);
    wire        w_word  = icr_rw[2] & ~dma_addr[0] & (cnt >= 16'd2) &
                          (remain >= 18'd2);
    wire        dm_in   = ~acc & ((d == D_IDLE & dma_go & in_din) |
                                  (d == D_GET2 & in_din));
    wire        dm_out  = ~acc & ((d == D_PUT1 | d == D_PUT2) & in_dout);

    wire        hs_in   = sl_in | dm_in;
    wire        hs_out  = sl_out | dm_out;
    wire [7:0]  hs_byte = sl_out ? wv[15:8] :
                          (d == D_PUT1) ? d_data[15:8] : d_data[7:0];

    assign fe_we    = hs_out & (phase == DOUT) & dowrite;
    assign fe_wdata = hs_byte;

    // ---------------- register read ----------------
    wire [15:0] icr = {1'b0, buserr, 1'b0, irq_req,
                       ready & (phase != FREE),                 // REQ
                       phase == MSGIN,                          // MSG
                       phase == CMD | phase == STAT | phase == MSGIN,
                       phase == DIN | phase == STAT | phase == MSGIN,
                       1'b0, phase != FREE, icr_rw};
    reg  [15:0] rv;
    always @(*)
        case (regn)
        3'd0:    rv = {(phase == DIN | phase == STAT) ? tgt_byte : 8'h00,
                       8'h00};
        3'd1:    rv = {tgt_byte, 8'h00};
        3'd2:    rv = icr;
        3'd4:    rv = {8'h00, dma_addr[23:16]};
        3'd5:    rv = dma_addr[15:0];
        3'd6:    rv = dma_count;
        default: rv = 16'h0000;
        endcase

    assign mb_data_oe = (s_ack & s_rd & mb_mrdc_i) |
                        (own & d_wr & (d == D_ADDR | d == D_CMD | d == D_END));
    assign mb_data_o  = own ? (d_word ? d_data : {8'h00, d_data[15:8]}) :
                        s_rdata;

    // ---------------- Multibus master ----------------
    assign mb_cbrq_o  = (d == D_REQ);
    assign mb_busy_o  = own;
    assign mb_addr_oe = own;
    assign mb_addr_o  = d_word ? dma_addr[19:0] :
                        {dma_addr[19:1], ~dma_addr[0]};
    assign mb_bhen_o  = d_word;
    assign mb_mrdc_o  = own & (d == D_CMD) & ~d_wr;
    assign mb_mwtc_o  = own & (d == D_CMD) & d_wr;

    assign irq = irq_req & icr_rw[0];

    wire [3:0]  len0 = (hs_byte[7:5] == 3'd1) ? 4'd10 : 4'd6;
    wire [3:0]  clen = (cdbpos == 4'd0) ? len0 : cdblen;
    wire [8:0]  nblk = (c4 == 8'd0) ? 9'd256 : {1'b0, c4};
    wire        sel_ok = (phase == FREE) & (t == T_IDLE);

    always @(posedge clk) begin
        xack_s  <= mb_xack_i;
        s_cmd_s <= s_cmd & s_sel;

        if (reset) begin
            phase <= FREE; t <= T_IDLE; ready <= 1'b0;
            cdbpos <= 4'd0; cdblen <= 4'd6;
            remain <= 18'd0; dix <= 18'd0; bpos <= 9'd0;
            src <= SRC_ZERO; dowrite <= 1'b0;
            status <= 8'h00; sense <= 8'h00; sense_l <= 8'h00;
            data_out <= 8'h00; icr_rw <= 6'd0;
            irq_req <= 1'b0; buserr <= 1'b0;
            dma_addr <= 24'd0; dma_count <= 16'd0;
            d <= D_IDLE; d_wr <= 1'b0; d_word <= 1'b0; d_data <= 16'd0;
            own <= 1'b0; tmo <= 0;
            blk_rd <= 1'b0; blk_wr <= 1'b0; blk_lba <= 32'd0;
            s_ack <= 1'b0; s_rd <= 1'b0; s_rdata <= 16'd0;
            c0 <= 8'd0; c1 <= 8'd0; c2 <= 8'd0; c3 <= 8'd0; c4 <= 8'd0;
        end
        else begin
            // ---------- the target ----------
            case (t)
            T_IDLE:
                if (hs_out && phase == CMD) begin
                    case (cdbpos)
                    4'd0: c0 <= hs_byte;
                    4'd1: c1 <= hs_byte;
                    4'd2: c2 <= hs_byte;
                    4'd3: c3 <= hs_byte;
                    4'd4: c4 <= hs_byte;
                    default: ;
                    endcase
                    if (cdbpos == 4'd0)
                        cdblen <= len0;
                    cdbpos <= cdbpos + 4'd1;
                    if (cdbpos + 4'd1 >= clen) begin
                        ready <= 1'b0;
                        t <= T_EXEC;
                    end
                end
                else if (hs_in && phase == STAT)
                    phase <= MSGIN;
                else if (hs_in && phase == MSGIN) begin
                    phase <= FREE;
                    ready <= 1'b0;
                end

            T_EXEC: begin
                dix <= 18'd0;
                bpos <= 9'd0;
                t <= T_IDLE;
                if (c1[7:5] != 3'd0 && c0 != 8'h03) begin
                    // only LUN 0 exists
                    sense <= 8'h25;
                    status <= 8'h02; phase <= STAT; ready <= 1'b1;
                    irq_req <= 1'b1;
                end
                else
                    case (c0)
                    8'h00, 8'h01, 8'h04, 8'h07, 8'h0b, 8'h1b: begin
                        // test unit ready, rezero, format, seek, start
                        sense <= 8'h00;
                        status <= 8'h00; phase <= STAT; ready <= 1'b1;
                        irq_req <= 1'b1;
                    end
                    8'h03: begin                // request sense
                        sense_l <= sense;
                        sense <= 8'h00;
                        src <= SRC_SENSE;
                        remain <= (c4 > 8'd4) ? {10'd0, c4} : 18'd4;
                        phase <= DIN; ready <= 1'b1; t <= T_DIN;
                    end
                    8'h08: begin                // read
                        sense <= 8'h00;
                        blk_lba <= {11'd0, c1[4:0], c2, c3};
                        remain <= {nblk, 9'd0};
                        src <= SRC_SECTOR;
                        blk_rd <= 1'b1;
                        phase <= DIN; t <= T_RDBLK;
                    end
                    8'h0a: begin                // write
                        blk_lba <= {11'd0, c1[4:0], c2, c3};
                        remain <= {nblk, 9'd0};
                        dowrite <= 1'b1;
                        phase <= DOUT; ready <= 1'b1; t <= T_DOUT;
                    end
                    8'h15, 8'hc2:               // mode select: ignored
                        if (c4 == 8'd0) begin
                            status <= 8'h00; phase <= STAT; ready <= 1'b1;
                            irq_req <= 1'b1;
                        end
                        else begin
                            remain <= {10'd0, c4};
                            dowrite <= 1'b0;
                            phase <= DOUT; ready <= 1'b1; t <= T_DOUT;
                        end
                    8'h1a:                      // mode sense: zeros
                        if (c4 == 8'd0) begin
                            status <= 8'h00; phase <= STAT; ready <= 1'b1;
                            irq_req <= 1'b1;
                        end
                        else begin
                            src <= SRC_ZERO;
                            remain <= {10'd0, c4};
                            phase <= DIN; ready <= 1'b1; t <= T_DIN;
                        end
                    default: begin              // invalid command
                        sense <= 8'h20;
                        status <= 8'h02; phase <= STAT; ready <= 1'b1;
                        irq_req <= 1'b1;
                    end
                    endcase
            end

            T_RDBLK:
                if (blk_done) begin
                    blk_rd <= 1'b0;
                    if (blk_err) begin
                        sense <= 8'h11;         // read error
                        status <= 8'h02; phase <= STAT; ready <= 1'b1;
                        irq_req <= 1'b1;
                        t <= T_IDLE;
                    end
                    else
                        t <= T_RDSET;
                end

            T_RDSET: begin                      // the buffer output settles
                ready <= 1'b1;
                t <= T_DIN;
            end

            T_DIN:
                if (hs_in) begin
                    remain <= remain - 18'd1;
                    dix <= dix + 18'd1;
                    ready <= 1'b0;
                    if (src == SRC_SECTOR)
                        bpos <= bpos + 9'd1;
                    if (remain == 18'd1) begin
                        status <= 8'h00; phase <= STAT; ready <= 1'b1;
                        irq_req <= 1'b1;
                        t <= T_IDLE;
                    end
                    else if (src == SRC_SECTOR && bpos == 9'd511) begin
                        blk_lba <= blk_lba + 32'd1;
                        blk_rd <= 1'b1;
                        t <= T_RDBLK;
                    end
                    else
                        t <= T_RDSET;
                end

            T_DOUT:
                if (hs_out) begin
                    remain <= remain - 18'd1;
                    dix <= dix + 18'd1;
                    if (dowrite)
                        bpos <= bpos + 9'd1;
                    if (dowrite && bpos == 9'd511) begin
                        ready <= 1'b0;
                        blk_wr <= 1'b1;
                        t <= T_WRBLK;
                    end
                    else if (remain == 18'd1) begin
                        status <= 8'h00; phase <= STAT; ready <= 1'b1;
                        irq_req <= 1'b1;
                        t <= T_IDLE;
                    end
                end

            T_WRBLK:
                if (blk_done) begin
                    blk_wr <= 1'b0;
                    if (blk_err) begin
                        sense <= 8'h03;         // write fault
                        status <= 8'h02; phase <= STAT; ready <= 1'b1;
                        irq_req <= 1'b1;
                        t <= T_IDLE;
                    end
                    else if (remain == 18'd0) begin
                        sense <= 8'h00;
                        status <= 8'h00; phase <= STAT; ready <= 1'b1;
                        irq_req <= 1'b1;
                        t <= T_IDLE;
                    end
                    else begin
                        blk_lba <= blk_lba + 32'd1;
                        ready <= 1'b1;
                        t <= T_DOUT;
                    end
                end

            T_ABORT:                            // reset during a transfer
                if (blk_done) begin
                    blk_rd <= 1'b0;
                    blk_wr <= 1'b0;
                    t <= T_IDLE;
                end
            endcase

            // ---------- DMA ----------
            case (d)
            D_IDLE:
                if (dma_go) begin
                    d_wr <= in_din;
                    d_word <= w_word;
                    if (in_din) begin
                        d_data[15:8] <= tgt_byte;
                        d <= w_word ? D_GET2 : D_REQ;
                    end
                    else
                        d <= D_REQ;
                end
            D_GET2:                             // second byte of a word
                if (dm_in) begin
                    d_data[7:0] <= tgt_byte;
                    d <= D_REQ;
                end
                else if (phase != DIN) begin
                    d_word <= 1'b0;
                    d <= D_REQ;
                end
            D_REQ:
                if (mb_bprn_i & ~mb_busy_i) begin
                    own <= 1'b1;
                    d <= D_ADDR;
                end
            D_ADDR: begin
                tmo <= 0;
                d <= D_CMD;
            end
            D_CMD: begin
                tmo <= tmo + 1'b1;
                if (xack_s) begin
                    if (!d_wr)
                        d_data <= d_word ? mb_data_i :
                                  {mb_data_i[7:0], 8'h00};
                    d <= D_END;
                end
                else if (tmo[TMO]) begin
                    buserr <= 1'b1;
                    d <= D_END;
                end
            end
            D_END:
                d <= D_REL;
            D_REL:
                if (!xack_s && !mb_xack_i) begin
                    own <= 1'b0;
                    if (buserr) begin
                        irq_req <= 1'b1;
                        d <= D_IDLE;
                    end
                    else begin
                        dma_addr <= dma_addr + (d_word ? 24'd2 : 24'd1);
                        dma_count <= dma_count + (d_word ? 16'd2 : 16'd1);
                        d <= d_wr ? D_FIN : D_PUT1;
                    end
                end
            D_PUT1:
                if (dm_out)
                    d <= d_word ? D_PUT2 : D_FIN;
                else if (phase != DOUT)
                    d <= D_FIN;
            D_PUT2:
                if (dm_out || phase != DOUT)
                    d <= D_FIN;
            D_FIN: begin
                if (cnt == 16'd0)
                    irq_req <= 1'b1;
                d <= D_IDLE;
            end
            default:
                d <= D_IDLE;
            endcase

            // ---------- the processor's side ----------
            if (acc) begin
                s_ack <= 1'b1;
                s_rd <= mb_mrdc_i;
                s_rdata <= a_word ? rv :
                           mb_addr_i[0] ? {8'h00, rv[15:8]} :
                           {8'h00, rv[7:0]};
            end
            else if (!s_cmd)
                s_ack <= 1'b0;

            if (a_rd && regn == 3'd2)
                irq_req <= 1'b0;

            if (a_wr)
                case (regn)
                3'd0:
                    if (a_hi) begin
                        data_out <= wv[15:8];
                        if (!in_dout && icr_rw[5] && sel_ok &&
                            wv[14:8] == 7'h01) begin
                            phase <= CMD; cdbpos <= 4'd0; ready <= 1'b1;
                        end
                    end
                3'd2:
                    if (a_lo) begin
                        irq_req <= 1'b0;
                        icr_rw <= wv[5:0];
                        if (wv[4]) begin        // SCSI bus reset
                            phase <= FREE;
                            ready <= 1'b0;
                            buserr <= 1'b0;
                            t <= be_active ? T_ABORT : T_IDLE;
                        end
                        else if (wv[5] && sel_ok && data_out[6:0] == 7'h01) begin
                            phase <= CMD; cdbpos <= 4'd0; ready <= 1'b1;
                        end
                    end
                3'd4:
                    if (a_lo)
                        dma_addr[23:16] <= wv[7:0];
                3'd5: begin
                    if (a_hi) dma_addr[15:8] <= wv[15:8];
                    if (a_lo) dma_addr[7:0] <= wv[7:0];
                end
                3'd6: begin
                    if (a_hi) dma_count[15:8] <= wv[15:8];
                    if (a_lo) dma_count[7:0] <= wv[7:0];
                    buserr <= 1'b0;
                end
                default: ;
                endcase
        end
    end

endmodule
