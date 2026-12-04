//
// m68010.v - MC68010 with the real chip's bus and pins
//
// Wraps m68010_core.v with the asynchronous 68000 bus.  The port list is
// the one rtl/m68010_cosim.v and rtl/m68010_model.v use, so it drops into
// rtl/top_ttl.v in their place.
//
// A bus cycle follows the manual's states (half clocks of C100):
//
//   S0  function code and address driven, R/W high
//   S2  AS asserted; read: UDS/LDS asserted; write: R/W low
//   S3  write: data driven
//   S4  write: UDS/LDS asserted.  DTACK, BERR and VPA are sampled on the
//       falling edge that ends S4 and, while none is asserted, on every
//       falling edge after it (wait states)
//   S6  read data latched on the falling edge that ends it
//   S7  AS, UDS, LDS negated; the cycle ends on the next rising edge
//
// One idle clock follows every cycle, so a cycle takes five clocks where
// the real chip can run them back to back in four.
//
// Reset: RESET low resets the processor (HALT is not required as well).
// The RESET instruction is not driven onto the pin unless DRIVE_RESET is
// set, because rtl/sun2_ttl.v drives that net itself.
//
// Bus arbitration: when BR is low and no cycle is running, BG is asserted
// and the bus is released until BR and BGACK are both high again.
//
// A data bus bit that is undriven or unknown in simulation is read as 0.
//
// HALT: while HALT is low no new bus cycle starts.  BERR with HALT low
// ends the cycle without telling the processor, and the same cycle is
// run again once HALT is high (the rerun the Sun-2 uses to break a
// Multibus/DVMA deadlock).  The bus can be granted in between.
//
// Not implemented: the 6800 peripheral cycle (E/VMA; VPA only selects an autovector), and the
// read-modify-write cycle (TAS runs as a read followed by a write).
//
`timescale 1ns / 1ns

module m68010 (
    input  C100,
    input  P_VPA_n,
    input  P_BERR_n,
    input  P_DTACK_n,
    input  P_BR_n,
    input  P_BGACK_n,           // an input on the 68010

    inout  P_RESET_n,
    inout  P_HALT_n,

    inout  P_AS_n,
    inout  P_RW_n,
    inout  P_UDS_n,
    inout  P_LDS_n,
    inout  P_BG_n,

    input  IPL2_n,
    input  IPL1_n,
    input  IPL0_n,

    output P_FC2,
    inout  P_FC1,
    output P_FC0,

    inout  P_A1,  inout  P_A2,  inout  P_A3,  inout  P_A4,
    inout  P_A5,  inout  P_A6,  inout  P_A7,  inout  P_A8,
    inout  P_A9,  inout  P_A10, inout  P_A11, inout  P_A12,
    inout  P_A13, inout  P_A14, inout  P_A15, inout  P_A16,
    inout  P_A17, inout  P_A18, inout  P_A19, inout  P_A20,
    inout  P_A21, inout  P_A22, inout  P_A23,

    inout  P_D0,  inout  P_D1,  inout  P_D2,  inout  P_D3,
    inout  P_D4,  inout  P_D5,  inout  P_D6,  inout  P_D7,
    inout  P_D8,  inout  P_D9,  inout  P_D10, inout  P_D11,
    inout  P_D12, inout  P_D13, inout  P_D14, inout  P_D15
);

    parameter DRIVE_RESET = 0;
    parameter IGNORE_BERR = 0;      // treat BERR as not connected

    localparam [2:0] IDLE = 3'd0, T1 = 3'd1, T2 = 3'd2, T3 = 3'd3,
                     T4 = 3'd4, GRANT = 3'd5;

    wire        c_req;
    wire [23:0] c_addr;
    wire        c_rw;
    wire        c_uds, c_lds;
    wire [2:0]  c_fc;
    wire [15:0] c_dout;
    wire        c_reset_out;
    wire        c_halted;
    wire        c_stopped;
    wire [31:0] dbg_pc;
    wire [15:0] dbg_ir;
    wire [15:0] dbg_sr;
    wire        dbg_fetch;

    // rising edge side
    reg  [2:0]  st;
    reg         rst;
    reg  [23:1] a_l;
    reg  [2:0]  fc_l;
    reg         rw_l;
    reg         uds_l, lds_l;
    reg  [15:0] do_l;
    reg  [2:0]  ipl_s;

    // falling edge side
    reg         half;           // second half of T2 has been reached
    reg         term;           // DTACK, BERR or VPA seen
    reg         be_l, vpa_l;
    reg         rr_l;           // BERR came with HALT: rerun the cycle
    reg         retry;          // a rerun is owed
    reg         fin;            // S7: strobes off, data latched
    reg  [15:0] di_l;

    wire [15:0] dbus = {P_D15, P_D14, P_D13, P_D12, P_D11, P_D10, P_D9,
                        P_D8, P_D7, P_D6, P_D5, P_D4, P_D3, P_D2, P_D1,
                        P_D0};

    wire berr     = (IGNORE_BERR == 0) & (P_BERR_n === 1'b0);
    wire done     = (st == T4) & fin;
    wire halt_in  = (P_HALT_n === 1'b0);
    wire c_ack    = done & ~be_l;
    wire c_berr   = done & be_l & ~rr_l;
    wire c_avec   = vpa_l;

    initial begin
        st = IDLE;
        rst = 1'b1;
        half = 1'b0;
        term = 1'b0;
        fin = 1'b0;
        be_l = 1'b0;
        vpa_l = 1'b0;
        rr_l = 1'b0;
        retry = 1'b0;
        rw_l = 1'b1;
        a_l = 23'b0;
        fc_l = 3'b0;
        uds_l = 1'b0;
        lds_l = 1'b0;
        do_l = 16'b0;
        di_l = 16'b0;
        ipl_s = 3'b0;
    end

    m68010_core core (
        .clk(C100), .reset(rst),
        .bus_req(c_req), .bus_addr(c_addr), .bus_rw(c_rw),
        .bus_uds(c_uds), .bus_lds(c_lds), .bus_fc(c_fc),
        .bus_dout(c_dout), .bus_din(di_l),
        .bus_ack(c_ack), .bus_berr(c_berr), .bus_avec(c_avec),
        .ipl(ipl_s),
        .reset_out(c_reset_out), .halted(c_halted), .stopped(c_stopped),
        .dbg_pc(dbg_pc), .dbg_ir(dbg_ir), .dbg_sr(dbg_sr),
        .dbg_fetch(dbg_fetch));

    always @(posedge C100) begin
        rst   <= (P_RESET_n === 1'b0) & ~c_reset_out;
        ipl_s <= {IPL2_n === 1'b0, IPL1_n === 1'b0, IPL0_n === 1'b0};

        if (rst) begin
            st <= IDLE;
            retry <= 1'b0;
        end
        else
            case (st)
            IDLE:
                if (P_BR_n === 1'b0)
                    st <= GRANT;
                else if (halt_in)
                    st <= IDLE;
                else if (retry) begin
                    retry <= 1'b0;
                    st    <= T1;
                end
                else if (c_req) begin
                    a_l   <= c_addr[23:1];
                    fc_l  <= c_fc;
                    rw_l  <= c_rw;
                    uds_l <= c_uds;
                    lds_l <= c_lds;
                    do_l  <= c_dout;
                    st    <= T1;
                end
            T1: st <= T2;
            T2: st <= T3;
            T3: if (term)
                    st <= T4;
            T4: begin
                    if (fin & be_l & rr_l)
                        retry <= 1'b1;
                    st <= IDLE;
                end
            GRANT:
                if (P_BR_n !== 1'b0 && P_BGACK_n !== 1'b0)
                    st <= IDLE;
            default: st <= IDLE;
            endcase
    end

    always @(negedge C100) begin
        half <= (st == T2) | (st == T3) | (st == T4);
        if (st == T3 && !term) begin
            term  <= (P_DTACK_n === 1'b0) | berr | (P_VPA_n === 1'b0);
            be_l  <= berr;
            rr_l  <= berr & halt_in;
            vpa_l <= (P_VPA_n === 1'b0) & ~berr;
        end
        else if (st != T3 && st != T4)
            term <= 1'b0;
        fin <= (st == T4);
        if (st == T4 && !fin) begin
            di_l <= dbus & ~(dbus ^ dbus);      // unknown bits read as 0
            // A late bus error: BERR up to one clock after DTACK, at
            // the edge that latches the data, still ends the cycle as
            // a bus error.  The Sun-2 depends on it: for a page that
            // is valid but protected DTACK (C.S5) and BERR (U105, on
            // the falling clock) arrive together, and BERR is not
            // there yet when DTACK is first seen.
            if (berr && !vpa_l) begin
                be_l <= 1'b1;
                rr_l <= halt_in;
            end
        end
    end

    wire granted = (st == GRANT);
    wire cyc     = (st == T2) | (st == T3) | ((st == T4) & ~fin);
    wire wds     = (st == T3) | ((st == T4) & ~fin);
    wire wcyc    = ~rw_l & ((st == T2) | (st == T3) | (st == T4));
    wire ddrive  = ~rw_l & (((st == T2) & half) | (st == T3) | (st == T4));

    assign P_AS_n  = granted ? 1'bz : ~cyc;
    assign P_RW_n  = granted ? 1'bz : ~wcyc;
    assign P_UDS_n = granted ? 1'bz : ~(uds_l & (rw_l ? cyc : wds));
    assign P_LDS_n = granted ? 1'bz : ~(lds_l & (rw_l ? cyc : wds));
    assign P_BG_n  = ~granted;

    assign P_FC2 = granted ? 1'bz : fc_l[2];
    assign P_FC1 = granted ? 1'bz : fc_l[1];
    assign P_FC0 = granted ? 1'bz : fc_l[0];

    assign P_RESET_n = (DRIVE_RESET != 0 && c_reset_out) ? 1'b0 : 1'bz;
    assign P_HALT_n  = c_halted ? 1'b0 : 1'bz;

    assign {P_A23, P_A22, P_A21, P_A20, P_A19, P_A18, P_A17, P_A16, P_A15,
            P_A14, P_A13, P_A12, P_A11, P_A10, P_A9, P_A8, P_A7, P_A6,
            P_A5, P_A4, P_A3, P_A2, P_A1} = granted ? 23'bz : a_l;

    assign {P_D15, P_D14, P_D13, P_D12, P_D11, P_D10, P_D9, P_D8, P_D7,
            P_D6, P_D5, P_D4, P_D3, P_D2, P_D1, P_D0} =
           ddrive ? do_l : 16'bz;

endmodule
