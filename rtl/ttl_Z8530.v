// Z8530 SCC
//
// A working model of the parts of the chip that the Sun-2 PROM and
// SunOS use for an asynchronous console:
//
//   - the register pointer (WR0) and its commands: point high, reset
//     ext/status interrupts, reset tx interrupt pending, error reset
//   - WR1 (interrupt enables), WR2 (vector), WR3 (rx enable), WR4
//     (clock mode), WR5 (tx enable, RTS, DTR), WR9 (master interrupt
//     enable, status high/low, resets), WR12/13 (baud rate time
//     constant), WR14, WR15
//   - RR0 (rx character available, tx buffer empty; DCD and CTS always
//     read as asserted), RR1 (all sent), RR2 (vector; in channel B
//     modified by the interrupt status), RR3 (interrupts pending, in
//     channel A), RR8, RR12, RR13, RR15
//   - a transmitter and a receiver per channel: 8 data bits, no parity,
//     one stop bit, three character receive FIFO.  The bit time is
//     2 x (time constant + 2) x clock mode periods of PCLK.
//   - /INT, asserted while an enabled interrupt is pending and MIE is
//     set.  There is no interrupt under service logic and /INTACK is
//     ignored (the Sun-2 autovectors).
//
// Not modelled: synchronous modes, parity, 5/6/7 bit characters, break,
// the modem inputs, external/status interrupts, the DPLL, WR6/7/10/11.
//
// The pin names and directions are those of the original stub, so the
// instance in sun2_ttl.v is unchanged.  "INT" is the active low /INT
// pin; AB_n and DC_n are A//B (high = channel A) and D//C (high = data).
// Pins the stub had as outputs that are inputs on the chip (CTS, DCD,
// RXDB, ...) are left alone.
//
// A bus access takes effect when its strobe ends, and the strobes are
// sampled with PCLK, so each must be low across a rising edge of PCLK.
//
//   +define+scc_fast     16 PCLK periods per bit whatever the time
//                        constant, to make simulations shorter
//   +define+scc_noprint  do not print what channel A transmits (the
//                        parameter PRINT = 0 does it for one instance)
//   +define+scc_debug    report every register access
//

module z8530_channel (
    input            clk,
    input            is_a,
    input            sel,           // this channel is addressed
    input            dc,            // data (1) or control (0)
    input            rd_end,        // a read / write has just ended
    input            wr_end,
    input      [7:0] wdata,
    output reg [7:0] rdata,
    input      [7:0] wr2,           // shared registers
    input      [7:0] wr9,
    input      [7:0] rr2b,
    input      [7:0] rr3,
    output           sh_wr,         // write of a shared register
    output     [3:0] sh_reg,
    input            reset,
    output           txd,
    input            rxd,
    output           rxip,
    output reg       txip,
    output reg       extip,
    output           rts_n,
    output           dtr_n
);

    parameter PRINT = 1;            // print what is transmitted

    reg  [3:0]  ptr;
    reg  [7:0]  wr1, wr3, wr4, wr5, wr12, wr13, wr14, wr15;

    // transmitter
    reg  [7:0]  txbuf;
    reg         txfull;
    reg  [9:0]  tsr;
    reg  [3:0]  tbits;
    reg  [23:0] tcnt;
    reg  [7:0]  tchar;

    // receiver
    reg  [7:0]  rxq0, rxq1, rxq2;
    reg  [1:0]  rxn;
    reg         rbusy;
    reg  [3:0]  rbits;
    reg  [7:0]  rsr;
    reg  [23:0] rcnt;

    wire        tbusy = (tbits != 4'd0);

    // bit time in PCLK periods
`ifdef scc_fast
    wire [23:0] bitper = 24'd16;
`else
    wire [23:0] mult   = (wr4[7:6] == 2'd0) ? 24'd1 :
                         (wr4[7:6] == 2'd1) ? 24'd16 :
                         (wr4[7:6] == 2'd2) ? 24'd32 : 24'd64;
    wire [23:0] bitper = ({8'b0, wr13, wr12} + 24'd2) * 24'd2 * mult;
`endif

    wire [7:0] rr0 = {1'b0, 1'b1, 1'b1, 1'b0, 1'b1, ~txfull, 1'b0,
                      rxn != 2'd0};
    wire [7:0] rr1 = {7'b0, ~txfull & ~tbusy};

    always @(*)
        if (dc)
            rdata = rxq0;
        else
            case (ptr)
            4'd0, 4'd4:  rdata = rr0;
            4'd1, 4'd5:  rdata = rr1;
            4'd2, 4'd6:  rdata = is_a ? wr2 : rr2b;
            4'd3, 4'd7:  rdata = is_a ? rr3 : 8'b0;
            4'd8:        rdata = rxq0;
            4'd12:       rdata = wr12;
            4'd13:       rdata = wr13;
            4'd11, 4'd15: rdata = wr15 & 8'hfa;
            default:     rdata = 8'b0;
            endcase

    wire rd_data = sel & rd_end & (dc | (ptr == 4'd8));
    wire wr_data = sel & wr_end & (dc | (ptr == 4'd8));
    wire wr_reg  = sel & wr_end & ~dc & (ptr != 4'd0) & (ptr != 4'd8);

    assign sh_wr  = wr_reg & (ptr == 4'd2 || ptr == 4'd9);
    assign sh_reg = ptr;

    assign rxip  = (rxn != 2'd0) & (wr1[4:3] != 2'b00);
    assign txd   = tbusy ? tsr[0] : 1'b1;
    assign rts_n = ~wr5[1];
    assign dtr_n = ~wr5[7];

    initial begin
        ptr = 0; wr1 = 0; wr3 = 0; wr4 = 8'h04; wr5 = 0; wr12 = 0;
        wr13 = 0; wr14 = 0; wr15 = 8'hf8;
        txfull = 0; tsr = 10'h3ff; tbits = 0; tcnt = 0; tchar = 0;
        txbuf = 0; txip = 0; extip = 0;
        rxq0 = 0; rxq1 = 0; rxq2 = 0; rxn = 0;
        rbusy = 0; rbits = 0; rsr = 0; rcnt = 0;
    end

    always @(posedge clk) begin
        // ---- transmitter ----
        if (tbusy) begin
            if (tcnt != 24'd0)
                tcnt <= tcnt - 24'd1;
            else begin
                tsr   <= {1'b1, tsr[9:1]};
                tbits <= tbits - 4'd1;
                tcnt  <= bitper - 24'd1;
`ifndef scc_noprint
                if (PRINT != 0 && tbits == 4'd1 && tchar[6:0] != 7'h0d &&
                    tchar[6:0] != 7'h00)
                    $write("%c", {1'b0, tchar[6:0]});
`endif
            end
        end
        else if (txfull && wr5[3]) begin
            tsr    <= {1'b1, txbuf, 1'b0};
            tchar  <= txbuf;
            tbits  <= 4'd10;
            tcnt   <= bitper - 24'd1;
            txfull <= 1'b0;
            if (wr1[1])
                txip <= 1'b1;               // buffer empty again
        end

        // ---- receiver ----
        if (!wr3[0])
            rbusy <= 1'b0;
        else if (!rbusy) begin
            if (rxd === 1'b0) begin
                rbusy <= 1'b1;
                rbits <= 4'd0;
                rcnt  <= {1'b0, bitper[23:1]};  // middle of the start bit
            end
        end
        else if (rcnt != 24'd0)
            rcnt <= rcnt - 24'd1;
        else begin
            rcnt  <= bitper - 24'd1;
            rbits <= rbits + 4'd1;
            if (rbits == 4'd0) begin
                if (rxd !== 1'b0)
                    rbusy <= 1'b0;          // not a start bit after all
            end
            else if (rbits <= 4'd8)
                rsr <= {rxd === 1'b1, rsr[7:1]};
            else begin
                rbusy <= 1'b0;              // stop bit
                if (rxn != 2'd3) begin
                    case (rxn)
                    2'd0: rxq0 <= rsr;
                    2'd1: rxq1 <= rsr;
                    default: rxq2 <= rsr;
                    endcase
                    rxn <= rxn + 2'd1;
                end
            end
        end

        // ---- bus ----
        if (rd_data && rxn != 2'd0) begin
            rxq0 <= rxq1;
            rxq1 <= rxq2;
            rxn  <= rxn - 2'd1;
        end
        if (sel && rd_end && !dc)
            ptr <= 4'd0;
        if (wr_data) begin
            txbuf  <= wdata;
            txfull <= 1'b1;
            txip   <= 1'b0;
            if (!dc)
                ptr <= 4'd0;
        end
        if (sel && wr_end && !dc && ptr == 4'd0) begin
            ptr <= {wdata[5:3] == 3'd1, wdata[2:0]};
            case (wdata[5:3])
            3'd2: extip <= 1'b0;            // reset ext/status interrupts
            3'd5: txip  <= 1'b0;            // reset tx interrupt pending
            default: ;
            endcase
        end
        if (wr_reg) begin
            ptr <= 4'd0;
            case (ptr)
            4'd1: begin
                wr1 <= wdata;
                if (!wdata[1])
                    txip <= 1'b0;
            end
            4'd3:  wr3  <= wdata;
            4'd4:  wr4  <= wdata;
            4'd5:  wr5  <= wdata;
            4'd12: wr12 <= wdata;
            4'd13: wr13 <= wdata;
            4'd14: wr14 <= wdata;
            4'd15: wr15 <= wdata;
            default: ;
            endcase
        end

        if (reset) begin
            ptr    <= 4'd0;
            wr1    <= 8'b0;
            wr3    <= 8'b0;
            wr5    <= 8'b0;
            wr15   <= 8'hf8;
            txfull <= 1'b0;
            tbits  <= 4'd0;
            txip   <= 1'b0;
            extip  <= 1'b0;
            rxn    <= 2'd0;
            rbusy  <= 1'b0;
        end
    end

endmodule

module ttl_Z8530 (inout [7:0] D,
		  input WRFQA_n,
		  input WRFQB_n,
		  input IFI_n,
		  output IFO_n,
		  output INT,
		  input INTA_n,
		  input AB_n,
		  input DC_n,
		  input CE_n,
		  input RD_n,
		  input WR_n,
		  input PCLK,
		  output TXCA_n,
		  input RXCA_n,
		  output TXDA,
		  input RXDA,
		  output RTSA_n,
		  output CTSA_n,
		  output DTRA_n,
		  output DCDA_n,
		  output DSRA_n,
		  output TXCB_n,
		  output RXCB_n,
		  output TXDB,
		  output RXDB,
		  output RTSB_n,
		  output CTSB_n,
		  output DTRB_n,
		  output DCD_n,
		  output DSRN_n);

    parameter PRINT = 1;            // print what channel A transmits

    wire clk = PCLK;

    reg        rd_d, wr_d;      // strobe seen low at the last clock
    reg        a_l, dc_l;       // address of the access in progress
    reg  [7:0] wlat;
    reg  [7:0] wr2, wr9;

    wire rd_now = (CE_n === 1'b0) & (RD_n === 1'b0);
    wire wr_now = (CE_n === 1'b0) & (WR_n === 1'b0);
    wire rd_end = rd_d & ~rd_now;
    wire wr_end = wr_d & ~wr_now;

    // D//C as latched, except at the very start of an access
    wire dc_sel = ((rd_now | wr_now) & ~(rd_d | wr_d)) ? (DC_n === 1'b1) :
                                                         dc_l;

    wire [7:0] rda, rdb;
    wire       a_rxip, a_txip, a_extip, b_rxip, b_txip, b_extip;
    wire       a_shwr, b_shwr;
    wire [3:0] a_shreg, b_shreg;

    // WR9: 7:6 reset (01 channel B, 10 channel A, 11 hardware), 4 status
    // high, 3 master interrupt enable
    wire       sh_wr  = a_shwr | b_shwr;
    wire [3:0] sh_reg = a_shwr ? a_shreg : b_shreg;
    wire       w9     = sh_wr & (sh_reg == 4'd9);
    wire       rst_a  = w9 & wlat[7];
    wire       rst_b  = w9 & (wlat[7:6] == 2'b01 || wlat[7:6] == 2'b11);

    wire [7:0] rr3 = {2'b0, a_rxip, a_txip, a_extip,
                      b_rxip, b_txip, b_extip};

    // interrupt status for the modified vector, highest priority first
    wire [2:0] stat = a_rxip ? 3'd6 : a_txip ? 3'd4 : a_extip ? 3'd5 :
                      b_rxip ? 3'd2 : b_txip ? 3'd0 : b_extip ? 3'd1 : 3'd3;
    wire [7:0] rr2b = wr9[4] ? {wr2[7], stat[0], stat[1], stat[2], wr2[3:0]} :
                               {wr2[7:4], stat, wr2[0]};

    initial begin
        rd_d = 0; wr_d = 0; a_l = 0; dc_l = 0; wlat = 0; wr2 = 0; wr9 = 0;
    end

    always @(posedge clk) begin
        rd_d <= rd_now;
        wr_d <= wr_now;
        if (rd_now | wr_now) begin
            a_l  <= (AB_n === 1'b1);
            dc_l <= (DC_n === 1'b1);
        end
        if (wr_now)
            wlat <= D;
`ifdef scc_debug
        if (rd_end)
            $display("scc: read  %s %s -> %x; %0t", a_l ? "A" : "B",
                     dc_l ? "data" : "ctl ", a_l ? rda : rdb, $time);
        if (wr_end)
            $display("scc: write %s %s <- %x; %0t", a_l ? "A" : "B",
                     dc_l ? "data" : "ctl ", wlat, $time);
`endif
        if (sh_wr) begin
            if (sh_reg == 4'd2)
                wr2 <= wlat;
            else
                wr9 <= (wlat[7:6] == 2'b11) ? 8'b0 : {2'b0, wlat[5:0]};
        end
    end

    defparam cha.PRINT = PRINT;
    defparam chb.PRINT = 0;

    z8530_channel cha (
        .clk(clk), .is_a(1'b1), .sel(a_l), .dc(dc_sel),
        .rd_end(rd_end), .wr_end(wr_end), .wdata(wlat), .rdata(rda),
        .wr2(wr2), .wr9(wr9), .rr2b(rr2b), .rr3(rr3),
        .sh_wr(a_shwr), .sh_reg(a_shreg), .reset(rst_a),
        .txd(TXDA), .rxd(RXDA),
        .rxip(a_rxip), .txip(a_txip), .extip(a_extip),
        .rts_n(RTSA_n), .dtr_n(DTRA_n));

    z8530_channel chb (
        .clk(clk), .is_a(1'b0), .sel(~a_l), .dc(dc_sel),
        .rd_end(rd_end), .wr_end(wr_end), .wdata(wlat), .rdata(rdb),
        .wr2(wr2), .wr9(wr9), .rr2b(rr2b), .rr3(rr3),
        .sh_wr(b_shwr), .sh_reg(b_shreg), .reset(rst_b),
        .txd(TXDB), .rxd(1'b1),
        .rxip(b_rxip), .txip(b_txip), .extip(b_extip),
        .rts_n(RTSB_n), .dtr_n(DTRB_n));

    // The channels see the address latched during the strobe; the data
    // out uses the pins directly so that it is valid from the first
    // moment of a read.
    wire       a_now  = (AB_n === 1'b1);
    wire [7:0] rd_mux = (rd_d ? a_l : a_now) ? rda : rdb;

    assign D   = rd_now ? rd_mux : 8'bz;
    assign INT = ~(wr9[3] & (rr3 != 8'b0));         // active low

endmodule
