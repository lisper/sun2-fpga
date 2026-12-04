//
// m68010_core.v - MC68010 processor core
//
// The complete MC68010 instruction set and exception model behind a
// simple synchronous bus.  m68010.v wraps this core with the real chip's
// asynchronous bus and pins.
//
// This is a behavioural, multi-cycle implementation: one state machine
// that fetches an instruction, resolves its effective addresses and
// executes it.  It is not derived from the Motorola microcode, it is not
// cycle accurate, and it has no prefetch (the word after the opcode is
// read only when the instruction needs it).
//
// Bus (everything changes on / is sampled at the rising edge of clk):
//
//   bus_req        a cycle is wanted; address, fc, rw, uds/lds and dout
//                  are valid and stay so until the cycle ends
//   bus_ack        the cycle is done (read data on bus_din); one clock
//   bus_berr       the cycle ended in a bus error; one clock
//   bus_avec       with bus_ack on an interrupt acknowledge: autovector
//   bus_fc         function code; 7 = interrupt acknowledge, where the
//                  level is on bus_addr[3:1] and the vector number is
//                  returned on bus_din[7:0]
//   bus_uds/lds    byte strobes (D15-D8 / D7-D0).  A byte being written
//                  is on both halves of bus_dout.
//   ipl            interrupt level, active high (0 = none)
//
// Bus error and address error: the 68010 stacks a 29 word frame (format
// $8) holding its internal state and RTE continues the instruction from
// there.  This core instead undoes the instruction: every register is
// put back to its value at the start of the instruction, the frame is
// stacked with that instruction's address as the PC, and RTE of a format
// $8 frame simply returns there, so the whole instruction runs again.
// For a handler that fixes the cause and returns (demand paging) the
// effect is the same.  (One case needs help: if the second word of a
// long that the instruction read and is updating cannot be written, the
// first word is put back before the exception is taken.)  The special
// status word, fault address, data
// buffers and instruction buffer in the frame are filled in; the 16
// internal words are zero.  The RR (rerun) bit set by a handler is
// ignored.
//
// Other departures from the real chip: no loop mode (DBcc loops behave
// the same, only slower), illegal effective address modes are not all
// trapped, undefined flag results follow the Musashi emulator, and the
// 6800 peripheral cycle (E, VMA) does not exist; VPA is honoured only for
// autovectors.
//

module m68010_core (
    input             clk,
    input             reset,

    output            bus_req,
    output     [23:0] bus_addr,
    output            bus_rw,
    output            bus_uds,
    output            bus_lds,
    output     [2:0]  bus_fc,
    output     [15:0] bus_dout,
    input      [15:0] bus_din,
    input             bus_ack,
    input             bus_berr,
    input             bus_avec,

    input      [2:0]  ipl,

    output            reset_out,        // RESET instruction in progress
    output            halted,           // double bus fault
    output            stopped,          // STOP, waiting for an interrupt

    output     [31:0] dbg_pc,           // address of the current instruction
    output     [15:0] dbg_ir,
    output     [15:0] dbg_sr,
    output            dbg_fetch         // an instruction starts executing
);

    localparam SZ_B = 2'd0, SZ_W = 2'd1, SZ_L = 2'd2;

    localparam [6:0]
        S_RST0   = 7'd0,  S_RST1   = 7'd1,  S_RST2   = 7'd2,
        S_FETCH  = 7'd3,  S_DECODE = 7'd4,  S_MEM    = 7'd5,
        S_EA0    = 7'd6,  S_EA1    = 7'd7,  S_EA2    = 7'd8,
        S_EARD   = 7'd9,  S_IMM1   = 7'd10, S_RMW1   = 7'd11,
        S_SRC1   = 7'd12, S_BITI   = 7'd13, S_BIT1   = 7'd14,
        S_MOVE1  = 7'd15, S_MOVE2  = 7'd16, S_UN1    = 7'd17,
        S_WRSV   = 7'd18, S_TOCCR  = 7'd19, S_NBCD   = 7'd20,
        S_PEA    = 7'd21, S_LEA    = 7'd22, S_JSR    = 7'd23,
        S_JMPEA  = 7'd24, S_TAS    = 7'd25, S_CHK    = 7'd26,
        S_MOVEM0 = 7'd27, S_MOVEM2 = 7'd28, S_MOVEM3 = 7'd29,
        S_MOVEP0 = 7'd30, S_MOVEP2 = 7'd31, S_MOVEP3 = 7'd32,
        S_MOVES1 = 7'd33, S_MOVES2 = 7'd34, S_MOVES3 = 7'd35,
        S_LINK1  = 7'd36, S_LINK2  = 7'd37, S_UNLK1  = 7'd38,
        S_RTS1   = 7'd39, S_RTD1   = 7'd40, S_RTD2   = 7'd41,
        S_RTR1   = 7'd42, S_RTR2   = 7'd43, S_RTE1   = 7'd44,
        S_RTE2   = 7'd45, S_RTE3   = 7'd46, S_STOP1  = 7'd47,
        S_STOPPED= 7'd48, S_RSTI   = 7'd49, S_MOVEC1 = 7'd50,
        S_SCC    = 7'd51, S_DBCC   = 7'd52, S_BCC16  = 7'd53,
        S_ADDA   = 7'd54, S_X1     = 7'd55, S_X2     = 7'd56,
        S_MUL    = 7'd57, S_DIV    = 7'd58, S_SHM    = 7'd59,
        S_EXC0   = 7'd60, S_EXC1   = 7'd61, S_EXC2   = 7'd62,
        S_EXC3   = 7'd63, S_EXC4   = 7'd64, S_EXC5   = 7'd65,
        S_BE0    = 7'd66, S_BE1    = 7'd67, S_BE2    = 7'd68,
        S_IACK   = 7'd69, S_HALT   = 7'd70, S_ADDQA  = 7'd71;

    localparam [3:0]
        A_ADD = 4'd0, A_SUB = 4'd1, A_AND = 4'd2, A_OR = 4'd3,
        A_EOR = 4'd4, A_ADDX = 4'd5, A_SUBX = 4'd6;

    // ------------------------------------------------------------------
    // programmer's model
    // ------------------------------------------------------------------
    reg [31:0] R [0:15];        // D0-D7, A0-A7 (A7 = active stack pointer)
    reg [31:0] osp;             // the other stack pointer (USP or SSP)
    reg [31:0] pc;
    reg        sr_t, sr_s;
    reg [2:0]  sr_i;
    reg        cx, cn, cz, cv, cc;
    reg [31:0] vbr;
    reg [2:0]  sfc, dfc;

    wire [15:0] srw = {sr_t, 1'b0, sr_s, 2'b0, sr_i, 3'b0, cx, cn, cz, cv, cc};

    // state at the start of the instruction, for bus error restart
    reg [31:0] R_sv [0:15];
    reg [31:0] osp_sv;
    reg [15:0] sr_sv;
    reg [31:0] pc0;

    // ------------------------------------------------------------------
    // sequencing
    // ------------------------------------------------------------------
    reg [6:0]  state;
    reg [15:0] ir;
    reg        trace_pend;
    reg        in_be;           // processing a bus / address error
    reg        in_rst;
    reg        nmi_seen;
    reg [2:0]  ipl_r;
    reg [2:0]  ilvl;

    // memory access micro-operation
    reg [31:0] maddr;
    reg [1:0]  msz;
    reg        mwr;
    reg [2:0]  mfc;
    reg [31:0] mdat;
    reg [6:0]  mret;
    reg        mhi;
    reg        undo_en;         // the long being written was read first
    reg [31:0] mdr;

    // effective address micro-operation
    reg [2:0]  ea_m, ea_r;
    reg [1:0]  ea_sz;
    reg        ea_rd;
    reg [6:0]  ea_ret;
    reg [31:0] ea;
    reg [31:0] eabase;
    reg [31:0] opv;

    // instruction temporaries
    reg [31:0] srcv;
    reg [3:0]  aluop;
    reg [1:0]  asz;
    reg        nowr;
    reg [15:0] mmask;
    reg [3:0]  mreg;
    reg [2:0]  cnt;
    reg [15:0] mext;
    reg [15:0] tsr;
    reg [31:0] tpc;
    reg [7:0]  rcnt;

    // exception processing
    reg [7:0]  evec;
    reg [31:0] epc;
    reg [15:0] esr;
    reg        eint;
    reg [31:0] faddr;
    reg [15:0] fssw;
    reg [15:0] fdob, fdib;
    reg [7:0]  fvec;
    reg [5:0]  bcnt;

    integer    i;

    // the opcode: straight from the fetch in S_DECODE, then from ir
    wire [15:0] op = (state == S_DECODE) ? mdr[15:0] : ir;
    wire [1:0]  osz = op[7:6];
    wire [2:0]  om  = op[5:3];
    wire [2:0]  orr = op[2:0];
    wire [2:0]  orx = op[11:9];

    wire [31:0] sp = R[15];

    // ------------------------------------------------------------------
    // bus
    // ------------------------------------------------------------------
    wire m_odd = (msz != SZ_B) & maddr[0];

    assign bus_req  = ((state == S_MEM) & ~m_odd) | (state == S_IACK);
    assign bus_addr = (state == S_IACK) ? {20'hfffff, ilvl, 1'b1} :
                                          maddr[23:0];
    assign bus_rw   = ~((state == S_MEM) & mwr);
    assign bus_uds  = (state == S_IACK) ? 1'b0 : (msz != SZ_B) | ~maddr[0];
    assign bus_lds  = (state == S_IACK) ? 1'b1 : (msz != SZ_B) | maddr[0];
    assign bus_fc   = (state == S_IACK) ? 3'd7 : mfc;
    assign bus_dout = (msz == SZ_B) ? {mdat[7:0], mdat[7:0]} :
                      (msz == SZ_L && !mhi) ? mdat[31:16] : mdat[15:0];

    assign reset_out = (state == S_RSTI);
    assign halted    = (state == S_HALT);
    assign stopped   = (state == S_STOPPED);
    assign dbg_pc    = pc0;
    assign dbg_ir    = op;
    assign dbg_sr    = srw;
    assign dbg_fetch = (state == S_DECODE);

    wire int_pend = (ipl_r > sr_i) | ((ipl_r == 3'd7) & ~nmi_seen);

    // ------------------------------------------------------------------
    // functions
    // ------------------------------------------------------------------
    function [31:0] sext;               // sign extend by size
        input [1:0]  sz;
        input [31:0] v;
        begin
            case (sz)
            SZ_B:    sext = {{24{v[7]}}, v[7:0]};
            SZ_W:    sext = {{16{v[15]}}, v[15:0]};
            default: sext = v;
            endcase
        end
    endfunction

    function [31:0] merge;              // write a byte/word/long into a reg
        input [1:0]  sz;
        input [31:0] old;
        input [31:0] v;
        begin
            case (sz)
            SZ_B:    merge = {old[31:8], v[7:0]};
            SZ_W:    merge = {old[31:16], v[15:0]};
            default: merge = v;
            endcase
        end
    endfunction

    function msb;
        input [1:0]  sz;
        input [31:0] v;
        begin
            msb = (sz == SZ_B) ? v[7] : (sz == SZ_W) ? v[15] : v[31];
        end
    endfunction

    function zer;
        input [1:0]  sz;
        input [31:0] v;
        begin
            zer = (sz == SZ_B) ? (v[7:0] == 8'b0) :
                  (sz == SZ_W) ? (v[15:0] == 16'b0) : (v == 32'b0);
        end
    endfunction

    function [31:0] incr;               // (An)+ / -(An) step
        input [1:0] sz;
        input [2:0] r;
        begin
            incr = (sz == SZ_L) ? 32'd4 : (sz == SZ_W) ? 32'd2 :
                   (r == 3'd7) ? 32'd2 : 32'd1;
        end
    endfunction

    // condition codes test
    function cond;
        input [3:0] c;
        input       n, z, v, cy;
        reg         t;
        begin
            case (c[3:1])
            3'd0: t = 1'b1;
            3'd1: t = ~cy & ~z;         // HI
            3'd2: t = ~cy;              // CC
            3'd3: t = ~z;               // NE
            3'd4: t = ~v;               // VC
            3'd5: t = ~n;               // PL
            3'd6: t = ~(n ^ v);         // GE
            default: t = ~(n ^ v) & ~z; // GT
            endcase
            cond = t ^ c[0];
        end
    endfunction

    // arithmetic / logic: returns {X, N, Z, V, C, result}
    function [36:0] alu;
        input [3:0]  f;
        input [1:0]  sz;
        input [31:0] s;
        input [31:0] d;
        input        x;
        input        z;
        reg   [32:0] r;
        reg   [31:0] sm, dm, rm;
        reg          sn, dn, rn, c, v, zz, xo;
        begin
            sm = (sz == SZ_B) ? {24'b0, s[7:0]} :
                 (sz == SZ_W) ? {16'b0, s[15:0]} : s;
            dm = (sz == SZ_B) ? {24'b0, d[7:0]} :
                 (sz == SZ_W) ? {16'b0, d[15:0]} : d;
            case (f)
            A_ADD:   r = {1'b0, dm} + {1'b0, sm};
            A_ADDX:  r = {1'b0, dm} + {1'b0, sm} + {32'b0, x};
            A_SUB:   r = {1'b0, dm} - {1'b0, sm};
            A_SUBX:  r = {1'b0, dm} - {1'b0, sm} - {32'b0, x};
            A_AND:   r = {1'b0, dm & sm};
            A_OR:    r = {1'b0, dm | sm};
            default: r = {1'b0, dm ^ sm};
            endcase
            rm = (sz == SZ_B) ? {24'b0, r[7:0]} :
                 (sz == SZ_W) ? {16'b0, r[15:0]} : r[31:0];
            sn = msb(sz, sm);
            dn = msb(sz, dm);
            rn = msb(sz, rm);
            c  = (sz == SZ_B) ? r[8] : (sz == SZ_W) ? r[16] : r[32];
            zz = (rm == 32'b0);
            xo = x;
            v  = 1'b0;
            case (f)
            A_ADD, A_ADDX: begin
                v  = (sn ^ rn) & (dn ^ rn);
                xo = c;
            end
            A_SUB, A_SUBX: begin
                v  = (sn ^ dn) & (rn ^ dn);
                xo = c;
            end
            default: c = 1'b0;
            endcase
            if (f == A_ADDX || f == A_SUBX)
                zz = z & zz;
            alu = {xo, rn, zz, v, c, rm};
        end
    endfunction

    // shifts and rotates: returns {X, N, Z, V, C, result}
    // typ: 0 arithmetic, 1 logical, 2 rotate through X, 3 rotate
    function [36:0] shifter;
        input [1:0]  typ;
        input        left;
        input [1:0]  sz;
        input [5:0]  n;
        input [31:0] val;
        input        x;
        reg   [31:0] v;
        reg          c, xo, ov, b, sign;
        integer      k, top;
        begin
            top = (sz == SZ_B) ? 7 : (sz == SZ_W) ? 15 : 31;
            v = (sz == SZ_B) ? {24'b0, val[7:0]} :
                (sz == SZ_W) ? {16'b0, val[15:0]} : val;
            xo = x;
            c  = (typ == 2'd2) ? x : 1'b0;
            ov = 1'b0;
            for (k = 0; k < 63; k = k + 1)
                if (k < n) begin
                    if (left) begin
                        b = v[top];
                        v = v << 1;
                        case (typ)
                        2'd2: v[0] = xo;
                        2'd3: v[0] = b;
                        default: ;
                        endcase
                        if (typ == 2'd0 && v[top] != b)
                            ov = 1'b1;
                    end
                    else begin
                        b = v[0];
                        sign = v[top];
                        v = v >> 1;
                        case (typ)
                        2'd0: v[top] = sign;
                        2'd2: v[top] = xo;
                        2'd3: v[top] = b;
                        default: ;
                        endcase
                    end
                    c = b;
                    if (typ != 2'd3)
                        xo = b;
                    if (sz == SZ_B)
                        v = {24'b0, v[7:0]};
                    else if (sz == SZ_W)
                        v = {16'b0, v[15:0]};
                end
            shifter = {xo, v[top], (v == 32'b0), ov, c, v};
        end
    endfunction

    // BCD add / subtract (d + s + x, d - s - x): {X/C, N, V, result}
    function [10:0] bcd;
        input        sub;
        input [7:0]  s;
        input [7:0]  d;
        input        x;
        reg   [9:0]  r, r0;
        reg          c;
        begin
            if (!sub) begin
                r = {6'b0, s[3:0]} + {6'b0, d[3:0]} + {9'b0, x};
                r0 = ~r;
                if (r > 10'd9)
                    r = r + 10'd6;
                r = r + {2'b0, s[7:4], 4'b0} + {2'b0, d[7:4], 4'b0};
                c = (r > 10'h99);
                if (c)
                    r = r - 10'ha0;
                bcd = {c, r[7], r0[7] & r[7], r[7:0]};
            end
            else begin
                r = {6'b0, d[3:0]} - {6'b0, s[3:0]} - {9'b0, x};
                r0 = ~r;
                if (r[9] | (r[8:0] > 9'd9))
                    r = r - 10'd6;
                r = r + {2'b0, d[7:4], 4'b0} - {2'b0, s[7:4], 4'b0};
                c = r[9] | (r[8:0] > 9'h99);
                if (c)
                    r = r + 10'ha0;
                bcd = {c, r[7], r0[7] & r[7], r[7:0]};
            end
        end
    endfunction

    // is this opcode's effective address field one the instruction
    // allows?  (Opcodes that are illegal for other reasons are caught
    // in the decode.)
    function legal;
        input [15:0] o;
        reg   [2:0]  m, r;
        reg   [1:0]  sz;
        reg          dn, an, ind, pi, pd, d16, idx, ab, pcr, imm;
        reg          memalt, dalt, data, all, ctl;
        begin
            m = o[5:3];
            r = o[2:0];
            sz = o[7:6];
            dn  = (m == 3'd0);
            an  = (m == 3'd1);
            ind = (m == 3'd2);
            pi  = (m == 3'd3);
            pd  = (m == 3'd4);
            d16 = (m == 3'd5);
            idx = (m == 3'd6);
            ab  = (m == 3'd7) & (r < 3'd2);
            pcr = (m == 3'd7) & (r == 3'd2 || r == 3'd3);
            imm = (m == 3'd7) & (r == 3'd4);
            memalt = ind | pi | pd | d16 | idx | ab;
            dalt = dn | memalt;
            data = dalt | pcr | imm;
            all  = data | an;
            ctl  = ind | d16 | idx | ab | pcr;
            case (o[15:12])
            4'h0:
                if (o[8])
                    legal = an | ((sz == 2'd0) ? data : dalt);
                else
                    case (o[11:9])
                    3'd4: legal = (sz == 2'd0) ? (dalt | pcr) : dalt;
                    3'd7: legal = memalt;
                    3'd0, 3'd1, 3'd5:
                        legal = (o[5:0] == 6'h3c && !sz[1]) | dalt;
                    default: legal = dalt;
                    endcase
            4'h1, 4'h2, 4'h3:
                legal = all & ~(an & (o[13:12] == 2'd1)) &
                        ((o[8:6] == 3'd1) ? (o[13:12] != 2'd1) :
                         (o[8:6] == 3'd7) ? (o[11:9] < 3'd2) : 1'b1);
            4'h4:
                if (o[8])
                    legal = (sz == 2'd2) ? data : ctl;
                else
                    case (o[11:9])
                    3'd0, 3'd1: legal = dalt;
                    3'd2, 3'd3: legal = (sz == 2'd3) ? data : dalt;
                    3'd4:
                        case (sz)
                        2'd0: legal = dalt;
                        2'd1: legal = dn | an | ctl;
                        default: legal = dn | ind | pd | d16 | idx | ab;
                        endcase
                    3'd5: legal = dalt;
                    3'd6: legal = ind | pi | d16 | idx | ab | pcr;
                    default: legal = (sz == 2'd1) | ctl;
                    endcase
            4'h5:
                legal = (sz == 2'd3) ? (an | dalt) : (dalt | (an & (sz != 2'd0)));
            4'h8, 4'hc:
                legal = (sz == 2'd3) ? data :
                        o[8] ? ((o[5:4] == 2'b00) | memalt) : data;
            4'h9, 4'hd:
                legal = (sz == 2'd3) ? all :
                        o[8] ? ((o[5:4] == 2'b00) | memalt) :
                               (all & ~(an & (sz == 2'd0)));
            4'hb:
                legal = (sz == 2'd3) ? all :
                        !o[8] ? (all & ~(an & (sz == 2'd0))) : (an | dalt);
            4'he:
                legal = (sz == 2'd3) ? memalt : 1'b1;
            default: legal = 1'b1;
            endcase
        end
    endfunction

    // scratch for the functions' results
    reg [36:0] t;
    reg [10:0] tb;
    reg [31:0] t32, q32, r32;
    reg [4:0]  bitn;
    reg [5:0]  scnt;
    reg        tc;

    // ------------------------------------------------------------------
    // tasks
    // ------------------------------------------------------------------
    task mem;
        input [31:0] a;
        input [1:0]  sz;
        input        w;
        input [2:0]  f;
        input [31:0] d;
        input [6:0]  ret;
        begin
            maddr <= a;
            msz   <= sz;
            mwr   <= w;
            mfc   <= f;
            mdat  <= d;
            mret  <= ret;
            mhi   <= 1'b0;
            state <= S_MEM;
        end
    endtask

    task rd;                            // read data space
        input [31:0] a;
        input [1:0]  sz;
        input [6:0]  ret;
        begin
            mem(a, sz, 1'b0, {sr_s, 2'b01}, 32'b0, ret);
        end
    endtask

    task wr;                            // write data space
        input [31:0] a;
        input [1:0]  sz;
        input [31:0] d;
        input [6:0]  ret;
        begin
            mem(a, sz, 1'b1, {sr_s, 2'b01}, d, ret);
        end
    endtask

    task fetch;                         // next word(s) of the instruction
        input [1:0]  sz;
        input [6:0]  ret;
        begin
            mem(pc, sz, 1'b0, {sr_s, 2'b10}, 32'b0, ret);
            pc <= pc + ((sz == SZ_L) ? 32'd4 : 32'd2);
        end
    endtask

    task ea_go;                         // resolve an effective address
        input [2:0]  m;
        input [2:0]  r;
        input [1:0]  sz;
        input        read;
        input [6:0]  ret;
        begin
            ea_m   <= m;
            ea_r   <= r;
            ea_sz  <= sz;
            ea_rd  <= read;
            ea_ret <= ret;
            state  <= S_EA0;
        end
    endtask

    task wr_ea;                         // store to the last resolved EA
        input [31:0] v;
        input [1:0]  sz;
        input [6:0]  ret;
        begin
            if (ea_m == 3'd0) begin
                R[{1'b0, ea_r}] <= merge(sz, R[{1'b0, ea_r}], v);
                state <= ret;
            end
            else if (ea_m == 3'd1) begin
                R[{1'b1, ea_r}] <= v;
                state <= ret;
            end
            else begin
                undo_en <= ea_rd;
                wr(ea, sz, v, ret);
            end
        end
    endtask

    task set_sr;                        // load SR, switching stacks
        input [15:0] v;
        input [31:0] nsp;               // value for the current SP
        begin
            sr_t <= v[15];
            sr_s <= v[13];
            sr_i <= v[10:8];
            cx <= v[4];
            cn <= v[3];
            cz <= v[2];
            cv <= v[1];
            cc <= v[0];
            if (v[13] != sr_s) begin
                R[15] <= osp;
                osp   <= nsp;
            end
            else
                R[15] <= nsp;
        end
    endtask

    task exc;                           // start exception processing
        input [7:0]  vec;
        input [31:0] pcv;
        input        isint;
        begin
            evec  <= vec;
            epc   <= pcv;
            eint  <= isint;
            state <= S_EXC0;
        end
    endtask

    task illegal;
        begin
            trace_pend <= 1'b0;
            exc(8'd4, pc0, 1'b0);
        end
    endtask

    task privilege;
        begin
            trace_pend <= 1'b0;
            exc(8'd8, pc0, 1'b0);
        end
    endtask

    task setnz;                         // N, Z from a value; V = C = 0
        input [1:0]  sz;
        input [31:0] v;
        begin
            cn <= msb(sz, v);
            cz <= zer(sz, v);
            cv <= 1'b0;
            cc <= 1'b0;
        end
    endtask

    task setf;                          // all five from an alu result
        input [36:0] f;
        begin
            cx <= f[36];
            cn <= f[35];
            cz <= f[34];
            cv <= f[33];
            cc <= f[32];
        end
    endtask

    // ------------------------------------------------------------------
    // the machine
    // ------------------------------------------------------------------
    always @(posedge clk) begin
        ipl_r <= ipl;
        if (ipl_r != 3'd7)
            nmi_seen <= 1'b0;

        if (reset) begin
            state      <= S_RST0;
            sr_t       <= 1'b0;
            sr_s       <= 1'b1;
            sr_i       <= 3'd7;
            cx <= 1'b0; cn <= 1'b0; cz <= 1'b0; cv <= 1'b0; cc <= 1'b0;
            vbr        <= 32'b0;
            sfc        <= 3'b0;
            dfc        <= 3'b0;
            trace_pend <= 1'b0;
            in_be      <= 1'b0;
            undo_en    <= 1'b0;
            in_rst     <= 1'b1;
            nmi_seen   <= 1'b0;
            pc         <= 32'b0;
            pc0        <= 32'b0;
            ir         <= 16'b0;
            osp        <= 32'b0;
            for (i = 0; i < 16; i = i + 1)
                R[i] <= 32'b0;
        end
        else
        case (state)

        // ---- reset: SSP from 0, PC from 4 ----
        S_RST0: begin
            mem(32'd0, SZ_L, 1'b0, 3'd6, 32'b0, S_RST1);
        end
        S_RST1: begin
            R[15] <= mdr;
            mem(32'd4, SZ_L, 1'b0, 3'd6, 32'b0, S_RST2);
        end
        S_RST2: begin
            pc     <= mdr;
            in_rst <= 1'b0;
            state  <= S_FETCH;
        end

        // ---- instruction boundary ----
        S_FETCH: begin
            for (i = 0; i < 16; i = i + 1)
                R_sv[i] <= R[i];
            osp_sv <= osp;
            sr_sv  <= srw;
            pc0    <= pc;
            in_be  <= 1'b0;
            undo_en <= 1'b0;
            if (trace_pend) begin
                trace_pend <= 1'b0;
                exc(8'd9, pc, 1'b0);
            end
            else if (int_pend) begin
                ilvl <= ipl_r;
                if (ipl_r == 3'd7)
                    nmi_seen <= 1'b1;
                state <= S_IACK;
            end
            else begin
                trace_pend <= sr_t;
                fetch(SZ_W, S_DECODE);
            end
        end

        // ---- one bus cycle (two for a long word) ----
        S_MEM: begin
            if (!m_odd && bus_berr && mwr && mhi && undo_en && !in_be) begin
                // The first half of a long that the instruction read
                // and is now updating has been written, and the second
                // half cannot be.  Put the first half back, so that the
                // instruction can be run again from the start.
                faddr <= maddr;
                fssw  <= {2'b0, 2'b01, 1'b0, 3'b000, 5'b0, mfc};
                fdob  <= bus_dout;
                fdib  <= bus_din;
                fvec  <= 8'd2;
                undo_en <= 1'b0;
                mem(maddr - 32'd2, SZ_W, 1'b1, mfc, {16'b0, opv[31:16]},
                    S_BE0);
            end
            else if (m_odd | bus_berr) begin
                faddr <= maddr;
                fssw  <= {2'b0, mfc[1:0] == 2'b10, mfc[1:0] != 2'b10, 1'b0,
                          (msz == SZ_B) & ~maddr[0], msz == SZ_B, ~mwr,
                          5'b0, mfc};
                fdob  <= bus_dout;
                fdib  <= bus_din;
                fvec  <= m_odd ? 8'd3 : 8'd2;
                state <= (in_be | in_rst) ? S_HALT : S_BE0;
            end
            else if (bus_ack) begin
                if (msz == SZ_L && !mhi) begin
                    mdr[15:0] <= bus_din;
                    mhi   <= 1'b1;
                    maddr <= maddr + 32'd2;
                end
                else begin
                    if (msz == SZ_B)
                        mdr <= {24'b0, maddr[0] ? bus_din[7:0] :
                                                  bus_din[15:8]};
                    else if (msz == SZ_W)
                        mdr <= {16'b0, bus_din};
                    else
                        mdr <= {mdr[15:0], bus_din};
                    state <= mret;
                end
            end
        end

        // ---- effective address ----
        S_EA0: begin
            case (ea_m)
            3'd0: begin
                opv   <= R[{1'b0, ea_r}];
                state <= ea_ret;
            end
            3'd1: begin
                opv   <= R[{1'b1, ea_r}];
                state <= ea_ret;
            end
            3'd2: begin
                ea <= R[{1'b1, ea_r}];
                if (ea_rd)
                    rd(R[{1'b1, ea_r}], ea_sz, S_EARD);
                else
                    state <= ea_ret;
            end
            3'd3: begin
                ea <= R[{1'b1, ea_r}];
                R[{1'b1, ea_r}] <= R[{1'b1, ea_r}] + incr(ea_sz, ea_r);
                if (ea_rd)
                    rd(R[{1'b1, ea_r}], ea_sz, S_EARD);
                else
                    state <= ea_ret;
            end
            3'd4: begin
                t32 = R[{1'b1, ea_r}] - incr(ea_sz, ea_r);
                ea <= t32;
                R[{1'b1, ea_r}] <= t32;
                if (ea_rd)
                    rd(t32, ea_sz, S_EARD);
                else
                    state <= ea_ret;
            end
            3'd5, 3'd6: begin
                eabase <= R[{1'b1, ea_r}];
                fetch(SZ_W, S_EA1);
            end
            default:
                case (ea_r)
                3'd0: fetch(SZ_W, S_EA2);
                3'd1: fetch(SZ_L, S_EA2);
                3'd2, 3'd3: begin
                    eabase <= pc;
                    fetch(SZ_W, S_EA1);
                end
                3'd4: fetch((ea_sz == SZ_L) ? SZ_L : SZ_W, S_EA2);
                default: illegal;
                endcase
            endcase
        end

        // displacement or index word is in mdr
        S_EA1: begin
            if (ea_m == 3'd5 || (ea_m == 3'd7 && ea_r == 3'd2))
                t32 = eabase + {{16{mdr[15]}}, mdr[15:0]};
            else begin
                t32 = R[mdr[15:12]];
                if (!mdr[11])
                    t32 = {{16{t32[15]}}, t32[15:0]};
                t32 = eabase + {{24{mdr[7]}}, mdr[7:0]} + t32;
            end
            ea <= t32;
            if (ea_rd)
                mem(t32, ea_sz, 1'b0,
                    {sr_s, (ea_m == 3'd7) ? 2'b10 : 2'b01}, 32'b0, S_EARD);
            else
                state <= ea_ret;
        end

        // absolute address or immediate data is in mdr
        S_EA2: begin
            if (ea_r == 3'd4) begin
                opv   <= (ea_sz == SZ_B) ? {24'b0, mdr[7:0]} : mdr;
                state <= ea_ret;
            end
            else begin
                t32 = (ea_r == 3'd0) ? {{16{mdr[15]}}, mdr[15:0]} : mdr;
                ea <= t32;
                if (ea_rd)
                    rd(t32, ea_sz, S_EARD);
                else
                    state <= ea_ret;
            end
        end

        S_EARD: begin
            opv   <= mdr;
            state <= ea_ret;
        end

        // ---- decode ----
        S_DECODE: begin
            ir   <= op;
            nowr <= 1'b0;
            asz  <= osz;
            if (!legal(op))
                illegal;
            else
            case (op[15:12])

            4'h0: begin
                if (op[8]) begin
                    if (om == 3'd1)
                        fetch(SZ_W, S_MOVEP0);
                    else begin
                        srcv <= R[{1'b0, orx}];
                        ea_go(om, orr, (om == 3'd0) ? SZ_L : SZ_B, 1'b1,
                              S_BIT1);
                    end
                end
                else
                    case (orx)
                    3'd4: fetch(SZ_W, S_BITI);
                    3'd7: begin
                        if (osz == 2'd3)
                            illegal;
                        else if (!sr_s)
                            privilege;
                        else
                            fetch(SZ_W, S_MOVES1);
                    end
                    default: begin
                        case (orx)
                        3'd0: aluop <= A_OR;
                        3'd1: aluop <= A_AND;
                        3'd2: aluop <= A_SUB;
                        3'd3: aluop <= A_ADD;
                        3'd5: aluop <= A_EOR;
                        default: begin
                            aluop <= A_SUB;         // CMPI
                            nowr  <= 1'b1;
                        end
                        endcase
                        if (osz == 2'd3)
                            illegal;
                        else if (op[5:0] == 6'h3c && osz == SZ_W && !sr_s)
                            privilege;
                        else
                            ea_go(3'd7, 3'd4, osz, 1'b1, S_IMM1);
                    end
                    endcase
            end

            4'h1, 4'h2, 4'h3: begin
                asz <= (op[13:12] == 2'd1) ? SZ_B :
                       (op[13:12] == 2'd3) ? SZ_W : SZ_L;
                ea_go(om, orr, (op[13:12] == 2'd1) ? SZ_B :
                               (op[13:12] == 2'd3) ? SZ_W : SZ_L,
                      1'b1, S_MOVE1);
            end

            4'h4: begin
                if (op[8]) begin
                    if (op[7:6] == 2'd2)
                        ea_go(om, orr, SZ_W, 1'b1, S_CHK);
                    else if (op[7:6] == 2'd3)
                        ea_go(om, orr, SZ_L, 1'b0, S_LEA);
                    else
                        illegal;
                end
                else
                    case (orx)
                    3'd0:
                        if (osz == 2'd3) begin          // MOVE SR,<ea>
                            if (!sr_s)
                                privilege;
                            else begin
                                srcv <= {16'b0, srw};
                                ea_go(om, orr, SZ_W, 1'b0, S_WRSV);
                            end
                        end
                        else
                            ea_go(om, orr, osz, 1'b1, S_UN1);
                    3'd1:
                        if (osz == 2'd3) begin          // MOVE CCR,<ea>
                            srcv <= {24'b0, srw[7:0]};
                            ea_go(om, orr, SZ_W, 1'b0, S_WRSV);
                        end
                        else
                            ea_go(om, orr, osz, 1'b0, S_UN1);   // CLR
                    3'd2:
                        if (osz == 2'd3)
                            ea_go(om, orr, SZ_W, 1'b1, S_TOCCR);
                        else
                            ea_go(om, orr, osz, 1'b1, S_UN1);
                    3'd3:
                        if (osz == 2'd3) begin          // MOVE <ea>,SR
                            if (!sr_s)
                                privilege;
                            else
                                ea_go(om, orr, SZ_W, 1'b1, S_TOCCR);
                        end
                        else
                            ea_go(om, orr, osz, 1'b1, S_UN1);
                    3'd4:
                        case (op[7:6])
                        2'd0: ea_go(om, orr, SZ_B, 1'b1, S_NBCD);
                        2'd1:
                            if (om == 3'd0) begin       // SWAP
                                r32 = R[{1'b0, orr}];
                                t32 = {r32[15:0], r32[31:16]};
                                R[{1'b0, orr}] <= t32;
                                setnz(SZ_L, t32);
                                state <= S_FETCH;
                            end
                            else if (om == 3'd1)
                                illegal;                // BKPT
                            else
                                ea_go(om, orr, SZ_L, 1'b0, S_PEA);
                        default:
                            if (om == 3'd0) begin       // EXT
                                r32 = R[{1'b0, orr}];
                                if (op[6]) begin
                                    t32 = {{16{r32[15]}}, r32[15:0]};
                                    setnz(SZ_L, t32);
                                end
                                else begin
                                    t32 = {r32[31:16], {8{r32[7]}},
                                           r32[7:0]};
                                    setnz(SZ_W, t32);
                                end
                                R[{1'b0, orr}] <= t32;
                                state <= S_FETCH;
                            end
                            else
                                fetch(SZ_W, S_MOVEM0);
                        endcase
                    3'd5:
                        if (osz == 2'd3) begin
                            if (op[5:0] == 6'h3c)
                                illegal;                // ILLEGAL
                            else
                                ea_go(om, orr, SZ_B, 1'b1, S_TAS);
                        end
                        else
                            ea_go(om, orr, osz, 1'b1, S_UN1);   // TST
                    3'd6:
                        if (op[7])
                            fetch(SZ_W, S_MOVEM0);
                        else
                            illegal;
                    default:
                        case (op[7:6])
                        2'd1:
                            case (om)
                            3'd0, 3'd1:                 // TRAP
                                exc({4'h2, op[3:0]}, pc, 1'b0);
                            3'd2: fetch(SZ_W, S_LINK1);
                            3'd3: rd(R[{1'b1, orr}], SZ_L, S_UNLK1);
                            3'd4:                       // MOVE An,USP
                                if (!sr_s)
                                    privilege;
                                else begin
                                    osp   <= R[{1'b1, orr}];
                                    state <= S_FETCH;
                                end
                            3'd5:                       // MOVE USP,An
                                if (!sr_s)
                                    privilege;
                                else begin
                                    R[{1'b1, orr}] <= osp;
                                    state <= S_FETCH;
                                end
                            3'd6:
                                case (orr)
                                3'd0:                   // RESET
                                    if (!sr_s)
                                        privilege;
                                    else begin
                                        rcnt  <= 8'd0;
                                        state <= S_RSTI;
                                    end
                                3'd1: state <= S_FETCH; // NOP
                                3'd2:                   // STOP
                                    if (!sr_s)
                                        privilege;
                                    else
                                        fetch(SZ_W, S_STOP1);
                                3'd3:                   // RTE
                                    if (!sr_s)
                                        privilege;
                                    else
                                        rd(sp, SZ_W, S_RTE1);
                                3'd4: fetch(SZ_W, S_RTD1);
                                3'd5: rd(sp, SZ_L, S_RTS1);
                                3'd6:                   // TRAPV
                                    if (cv)
                                        exc(8'd7, pc, 1'b0);
                                    else
                                        state <= S_FETCH;
                                default: rd(sp, SZ_W, S_RTR1);
                                endcase
                            default:                    // MOVEC
                                if (orr != 3'd2 && orr != 3'd3)
                                    illegal;
                                else if (!sr_s)
                                    privilege;
                                else
                                    fetch(SZ_W, S_MOVEC1);
                            endcase
                        2'd2: ea_go(om, orr, SZ_L, 1'b0, S_JSR);
                        2'd3: ea_go(om, orr, SZ_L, 1'b0, S_JMPEA);
                        default: illegal;
                        endcase
                    endcase
            end

            4'h5: begin
                if (osz == 2'd3) begin
                    if (om == 3'd1)
                        fetch(SZ_W, S_DBCC);
                    else
                        ea_go(om, orr, SZ_B, 1'b0, S_SCC);
                end
                else begin
                    srcv    <= {28'b0, orx == 3'd0, orx};
                    aluop <= op[8] ? A_SUB : A_ADD;
                    if (om == 3'd1)
                        state <= S_ADDQA;
                    else
                        ea_go(om, orr, osz, 1'b1, S_RMW1);
                end
            end

            4'h6: begin
                if (op[7:0] == 8'h00)
                    fetch(SZ_W, S_BCC16);
                else begin
                    t32 = pc + {{24{op[7]}}, op[7:0]};
                    if (op[11:8] == 4'h1) begin         // BSR
                        ea    <= t32;
                        R[15] <= sp - 32'd4;
                        wr(sp - 32'd4, SZ_L, pc, S_JMPEA);
                    end
                    else begin
                        if (cond(op[11:8], cn, cz, cv, cc))
                            pc <= t32;
                        state <= S_FETCH;
                    end
                end
            end

            4'h7: begin
                if (op[8])
                    illegal;
                else begin
                    t32 = {{24{op[7]}}, op[7:0]};
                    R[{1'b0, orx}] <= t32;
                    setnz(SZ_L, t32);
                    state <= S_FETCH;
                end
            end

            4'h8, 4'h9, 4'hb, 4'hc, 4'hd: begin
                case (op[15:12])
                4'h8: aluop <= A_OR;
                4'h9: aluop <= A_SUB;
                4'hb: aluop <= op[8] ? A_EOR : A_SUB;
                4'hc: aluop <= A_AND;
                default: aluop <= A_ADD;
                endcase
                if (osz == 2'd3) begin
                    case (op[15:12])
                    4'h8: ea_go(om, orr, SZ_W, 1'b1, S_DIV);
                    4'hc: ea_go(om, orr, SZ_W, 1'b1, S_MUL);
                    default:                            // ADDA SUBA CMPA
                        ea_go(om, orr, op[8] ? SZ_L : SZ_W, 1'b1, S_ADDA);
                    endcase
                end
                else if (op[15:12] == 4'hb) begin
                    if (!op[8]) begin                   // CMP
                        nowr <= 1'b1;
                        ea_go(om, orr, osz, 1'b1, S_SRC1);
                    end
                    else if (om == 3'd1)                // CMPM
                        ea_go(3'd3, orr, osz, 1'b1, S_X1);
                    else begin                          // EOR
                        srcv <= R[{1'b0, orx}];
                        ea_go(om, orr, osz, 1'b1, S_RMW1);
                    end
                end
                else if (op[8] && op[5:4] == 2'b00) begin
                    if (op[15:12] == 4'hc && osz != 2'd0) begin     // EXG
                        if (op[7:3] == 5'b01000) begin
                            R[{1'b0, orx}] <= R[{1'b0, orr}];
                            R[{1'b0, orr}] <= R[{1'b0, orx}];
                            state <= S_FETCH;
                        end
                        else if (op[7:3] == 5'b01001) begin
                            R[{1'b1, orx}] <= R[{1'b1, orr}];
                            R[{1'b1, orr}] <= R[{1'b1, orx}];
                            state <= S_FETCH;
                        end
                        else if (op[7:3] == 5'b10001) begin
                            R[{1'b0, orx}] <= R[{1'b1, orr}];
                            R[{1'b1, orr}] <= R[{1'b0, orx}];
                            state <= S_FETCH;
                        end
                        else
                            illegal;
                    end
                    else if ((op[15:12] == 4'h8 || op[15:12] == 4'hc) &&
                             osz != 2'd0)
                        illegal;
                    else                // ADDX SUBX ABCD SBCD
                        ea_go(op[3] ? 3'd4 : 3'd0, orr, osz, 1'b1, S_X1);
                end
                else if (op[8]) begin                   // Dn,<ea>
                    srcv <= R[{1'b0, orx}];
                    ea_go(om, orr, osz, 1'b1, S_RMW1);
                end
                else                                    // <ea>,Dn
                    ea_go(om, orr, osz, 1'b1, S_SRC1);
            end

            4'he: begin
                if (osz == 2'd3) begin
                    if (op[11])
                        illegal;
                    else
                        ea_go(om, orr, SZ_W, 1'b1, S_SHM);
                end
                else begin
                    r32 = R[{1'b0, orx}];
                    scnt = op[5] ? r32[5:0] :
                                   {2'b0, orx == 3'd0, orx};
                    t = shifter(op[4:3], op[8], osz, scnt,
                                R[{1'b0, orr}], cx);
                    R[{1'b0, orr}] <= merge(osz, R[{1'b0, orr}], t[31:0]);
                    setf(t);
                    state <= S_FETCH;
                end
            end

            4'ha: begin
                trace_pend <= 1'b0;
                exc(8'd10, pc0, 1'b0);
            end
            default: begin
                trace_pend <= 1'b0;
                exc(8'd11, pc0, 1'b0);
            end
            endcase
        end

        // ---- immediate source: ORI ANDI SUBI ADDI EORI CMPI ----
        S_IMM1: begin
            srcv <= opv;
            if (ir[5:0] == 6'h3c) begin                 // to CCR / to SR
                t32 = {16'b0, srw};
                case (aluop)
                A_OR:    t32[15:0] = srw | opv[15:0];
                A_AND:   t32[15:0] = srw & opv[15:0];
                A_EOR:   t32[15:0] = srw ^ opv[15:0];
                default: t32[15:0] = srw;
                endcase
                if (aluop != A_OR && aluop != A_AND && aluop != A_EOR)
                    illegal;
                else begin
                    if (asz == SZ_B)
                        t32[15:8] = srw[15:8];
                    set_sr(t32[15:0] & 16'ha71f, sp);
                    state <= S_FETCH;
                end
            end
            else
                ea_go(ir[5:3], ir[2:0], asz, 1'b1, S_RMW1);
        end

        // ---- source in srcv, destination operand in opv ----
        S_RMW1: begin
            t = alu(aluop, asz, srcv, opv, cx, cz);
            setf(t);
            if (nowr) begin
                cx    <= cx;                            // CMPI leaves X
                state <= S_FETCH;
            end
            else
                wr_ea(t[31:0], asz, S_FETCH);
        end

        // ---- <ea>,Dn: source in opv ----
        S_SRC1: begin
            t = alu(aluop, asz, opv, R[{1'b0, ir[11:9]}], cx, cz);
            setf(t);
            if (nowr)
                cx <= cx;                               // CMP leaves X
            else
                R[{1'b0, ir[11:9]}] <=
                    merge(asz, R[{1'b0, ir[11:9]}], t[31:0]);
            state <= S_FETCH;
        end

        // ---- ADDQ / SUBQ to an address register ----
        S_ADDQA: begin
            if (aluop == A_ADD)
                R[{1'b1, ir[2:0]}] <= R[{1'b1, ir[2:0]}] + srcv;
            else
                R[{1'b1, ir[2:0]}] <= R[{1'b1, ir[2:0]}] - srcv;
            state <= S_FETCH;
        end

        // ---- ADDA SUBA CMPA ----
        S_ADDA: begin
            t32 = ir[8] ? opv : {{16{opv[15]}}, opv[15:0]};
            if (ir[15:12] == 4'hb) begin
                t = alu(A_SUB, SZ_L, t32, R[{1'b1, ir[11:9]}], cx, cz);
                cn <= t[35];
                cz <= t[34];
                cv <= t[33];
                cc <= t[32];
            end
            else if (ir[15:12] == 4'hd)
                R[{1'b1, ir[11:9]}] <= R[{1'b1, ir[11:9]}] + t32;
            else
                R[{1'b1, ir[11:9]}] <= R[{1'b1, ir[11:9]}] - t32;
            state <= S_FETCH;
        end

        // ---- bit operations ----
        S_BITI: begin
            srcv <= mdr;
            ea_go(ir[5:3], ir[2:0], (ir[5:3] == 3'd0) ? SZ_L : SZ_B, 1'b1,
                  S_BIT1);
        end
        S_BIT1: begin
            bitn = (ea_m == 3'd0) ? srcv[4:0] : {2'b0, srcv[2:0]};
            cz  <= ~opv[bitn];
            t32 = opv;
            case (ir[7:6])
            2'd1: t32[bitn] = ~opv[bitn];
            2'd2: t32[bitn] = 1'b0;
            2'd3: t32[bitn] = 1'b1;
            default: ;
            endcase
            if (ir[7:6] == 2'd0)
                state <= S_FETCH;
            else
                wr_ea(t32, ea_sz, S_FETCH);
        end

        // ---- MOVE ----
        S_MOVE1: begin
            srcv <= opv;
            if (ir[8:6] == 3'd1) begin                  // MOVEA
                R[{1'b1, ir[11:9]}] <= sext(asz, opv);
                state <= S_FETCH;
            end
            else begin
                setnz(asz, opv);
                ea_go(ir[8:6], ir[11:9], asz, 1'b0, S_MOVE2);
            end
        end
        S_MOVE2: begin
            wr_ea(srcv, asz, S_FETCH);
        end

        // ---- NEGX CLR NEG NOT TST ----
        S_UN1: begin
            case (ir[11:9])
            3'd0: t = alu(A_SUBX, asz, opv, 32'b0, cx, cz);
            3'd1: t = alu(A_AND, asz, 32'b0, 32'b0, cx, cz);
            3'd2: t = alu(A_SUB, asz, opv, 32'b0, cx, cz);
            3'd3: t = alu(A_EOR, asz, 32'hffffffff, opv, cx, cz);
            default: t = alu(A_OR, asz, 32'b0, opv, cx, cz);
            endcase
            setf(t);
            if (ir[11:9] == 3'd5)
                state <= S_FETCH;
            else
                wr_ea(t[31:0], asz, S_FETCH);
        end

        S_WRSV: begin                                         // MOVE SR/CCR,<ea>
            wr_ea(srcv, SZ_W, S_FETCH);
        end

        S_TOCCR: begin                                  // MOVE <ea>,CCR/SR
            if (ir[9])
                set_sr(opv[15:0] & 16'ha71f, sp);
            else
                set_sr({srw[15:8], opv[7:0]} & 16'ha71f, sp);
            state <= S_FETCH;
        end

        S_NBCD: begin
            // ten's complement: 0x9a - operand - X, then decimal adjust
            t32 = {24'b0, 8'h9a - opv[7:0] - {7'b0, cx}};
            if (t32[7:0] == 8'h9a) begin              // operand 0 (or FF, X)
                t32[7:0] = opv[7:0];                    // is left as it is
                cx <= 1'b0;
                cc <= 1'b0;
                cv <= 1'b0;
            end
            else begin
                tc = ~t32[7];
                if (t32[3:0] == 4'ha)
                    t32[7:0] = {t32[7:4], 4'h0} + 8'h10;
                cv <= tc & t32[7];
                cx <= 1'b1;
                cc <= 1'b1;
                if (t32[7:0] != 8'b0)
                    cz <= 1'b0;
            end
            cn <= t32[7] & (opv[7:0] != 8'h00);
            wr_ea(t32, SZ_B, S_FETCH);
        end

        S_PEA: begin
            R[15] <= sp - 32'd4;
            wr(sp - 32'd4, SZ_L, ea, S_FETCH);
        end
        S_LEA: begin
            R[{1'b1, ir[11:9]}] <= ea;
            state <= S_FETCH;
        end
        S_JSR: begin
            R[15] <= sp - 32'd4;
            wr(sp - 32'd4, SZ_L, pc, S_JMPEA);
        end
        S_JMPEA: begin
            pc    <= ea;
            state <= S_FETCH;
        end

        S_TAS: begin
            setnz(SZ_B, opv);
            wr_ea({24'b0, 1'b1, opv[6:0]}, SZ_B, S_FETCH);
        end

        S_CHK: begin
            t32 = R[{1'b0, ir[11:9]}];
            cz <= (t32[15:0] == 16'b0);
            cv <= 1'b0;
            cc <= 1'b0;
            if (t32[15]) begin
                cn <= 1'b1;
                exc(8'd6, pc, 1'b0);
            end
            else if (opv[15] || t32[14:0] > opv[14:0]) begin
                cn <= 1'b0;
                exc(8'd6, pc, 1'b0);
            end
            else
                state <= S_FETCH;
        end

        // ---- MOVEM ----
        S_MOVEM0: begin
            mmask <= mdr[15:0];
            asz   <= ir[6] ? SZ_L : SZ_W;
            if (ir[5:3] == 3'd4 || (ir[5:3] == 3'd3 && ir[10])) begin
                ea    <= R[{1'b1, ir[2:0]}];
                state <= S_MOVEM2;
            end
            else
                ea_go(ir[5:3], ir[2:0], SZ_L, 1'b0, S_MOVEM2);
        end
        S_MOVEM2: begin
            if (mmask == 16'b0) begin
                if (ir[5:3] == 3'd3 || ir[5:3] == 3'd4)
                    R[{1'b1, ir[2:0]}] <= ea;
                state <= S_FETCH;
            end
            else begin
                mreg = 4'd0;
                for (i = 15; i >= 0; i = i - 1)
                    if (mmask[i])
                        mreg = i;
                mmask[mreg] <= 1'b0;
                t32 = (asz == SZ_L) ? 32'd4 : 32'd2;
                if (!ir[10]) begin                      // registers to memory
                    if (ir[5:3] == 3'd4) begin
                        ea <= ea - t32;
                        wr(ea - t32, asz, R[~mreg], S_MOVEM2);
                    end
                    else begin
                        ea <= ea + t32;
                        wr(ea, asz, R[mreg], S_MOVEM2);
                    end
                end
                else begin
                    ea <= ea + t32;
                    mem(ea, asz, 1'b0,
                        {sr_s, (ir[5:3] == 3'd7 && ir[1]) ? 2'b10 : 2'b01},
                        32'b0, S_MOVEM3);
                end
            end
        end
        S_MOVEM3: begin
            R[mreg] <= sext(asz, mdr);
            state   <= S_MOVEM2;
        end

        // ---- MOVEP ----
        S_MOVEP0: begin
            ea    <= R[{1'b1, ir[2:0]}] + {{16{mdr[15]}}, mdr[15:0]};
            cnt   <= ir[6] ? 3'd4 : 3'd2;
            srcv    <= R[{1'b0, ir[11:9]}];
            state <= S_MOVEP2;
        end
        S_MOVEP2: begin
            if (cnt == 3'd0) begin
                if (!ir[7])
                    R[{1'b0, ir[11:9]}] <=
                        merge(ir[6] ? SZ_L : SZ_W, R[{1'b0, ir[11:9]}], srcv);
                state <= S_FETCH;
            end
            else begin
                cnt <= cnt - 3'd1;
                ea  <= ea + 32'd2;
                if (ir[7]) begin
                    case (cnt)
                    3'd4: wr(ea, SZ_B, {24'b0, srcv[31:24]}, S_MOVEP2);
                    3'd3: wr(ea, SZ_B, {24'b0, srcv[23:16]}, S_MOVEP2);
                    3'd2: wr(ea, SZ_B, {24'b0, srcv[15:8]}, S_MOVEP2);
                    default: wr(ea, SZ_B, {24'b0, srcv[7:0]}, S_MOVEP2);
                    endcase
                end
                else
                    rd(ea, SZ_B, S_MOVEP3);
            end
        end
        S_MOVEP3: begin
            srcv    <= {srcv[23:0], mdr[7:0]};
            state <= S_MOVEP2;
        end

        // ---- MOVES ----
        S_MOVES1: begin
            mext <= mdr[15:0];
            ea_go(ir[5:3], ir[2:0], ir[7:6], 1'b0, S_MOVES2);
        end
        S_MOVES2: begin
            if (mext[11])
                mem(ea, asz, 1'b1, dfc, R[mext[15:12]], S_FETCH);
            else
                mem(ea, asz, 1'b0, sfc, 32'b0, S_MOVES3);
        end
        S_MOVES3: begin
            if (mext[15])
                R[mext[15:12]] <= sext(asz, mdr);
            else
                R[mext[15:12]] <= merge(asz, R[mext[15:12]], mdr);
            state <= S_FETCH;
        end

        // ---- LINK UNLK ----
        S_LINK1: begin
            srcv    <= {{16{mdr[15]}}, mdr[15:0]};
            R[15] <= sp - 32'd4;
            // LINK A7 stacks the stack pointer after it has moved
            wr(sp - 32'd4, SZ_L,
               (ir[2:0] == 3'd7) ? sp - 32'd4 : R[{1'b1, ir[2:0]}], S_LINK2);
        end
        S_LINK2: begin
            R[{1'b1, ir[2:0]}] <= sp;
            R[15] <= sp + srcv;
            state <= S_FETCH;
        end
        S_UNLK1: begin
            R[15] <= R[{1'b1, ir[2:0]}] + 32'd4;
            R[{1'b1, ir[2:0]}] <= mdr;
            state <= S_FETCH;
        end

        // ---- returns ----
        S_RTS1: begin
            pc    <= mdr;
            R[15] <= sp + 32'd4;
            state <= S_FETCH;
        end
        S_RTD1: begin
            srcv <= {{16{mdr[15]}}, mdr[15:0]};
            rd(sp, SZ_L, S_RTD2);
        end
        S_RTD2: begin
            pc    <= mdr;
            R[15] <= sp + 32'd4 + srcv;
            state <= S_FETCH;
        end
        S_RTR1: begin
            tsr <= mdr[15:0];
            rd(sp + 32'd2, SZ_L, S_RTR2);
        end
        S_RTR2: begin
            pc <= mdr;
            cx <= tsr[4];
            cn <= tsr[3];
            cz <= tsr[2];
            cv <= tsr[1];
            cc <= tsr[0];
            R[15] <= sp + 32'd6;
            state <= S_FETCH;
        end
        S_RTE1: begin
            tsr <= mdr[15:0];
            rd(sp + 32'd2, SZ_L, S_RTE2);
        end
        S_RTE2: begin
            tpc <= mdr;
            rd(sp + 32'd6, SZ_W, S_RTE3);
        end
        S_RTE3: begin
            if (mdr[15:12] == 4'h0 || mdr[15:12] == 4'h8) begin
                pc <= tpc;
                set_sr(tsr & 16'ha71f,
                       sp + ((mdr[15:12] == 4'h8) ? 32'd58 : 32'd8));
                trace_pend <= 1'b0;
                state <= S_FETCH;
            end
            else begin
                trace_pend <= 1'b0;
                exc(8'd14, pc, 1'b0);                   // format error
            end
        end

        // ---- STOP RESET MOVEC ----
        S_STOP1: begin
            set_sr(mdr[15:0] & 16'ha71f, sp);
            state <= S_STOPPED;
        end
        S_STOPPED:
            if (int_pend | trace_pend)
                state <= S_FETCH;
        S_RSTI: begin
            rcnt <= rcnt + 8'd1;
            if (rcnt == 8'd123)
                state <= S_FETCH;
        end
        S_MOVEC1: begin
            state <= S_FETCH;
            r32 = R[mdr[15:12]];
            if (ir[0])                                  // Rn to control
                case (mdr[11:0])
                12'h000: sfc <= r32[2:0];
                12'h001: dfc <= r32[2:0];
                12'h800: osp <= R[mdr[15:12]];
                12'h801: vbr <= R[mdr[15:12]];
                default: illegal;
                endcase
            else
                case (mdr[11:0])
                12'h000: R[mdr[15:12]] <= {29'b0, sfc};
                12'h001: R[mdr[15:12]] <= {29'b0, dfc};
                12'h800: R[mdr[15:12]] <= osp;
                12'h801: R[mdr[15:12]] <= vbr;
                default: illegal;
                endcase
        end

        // ---- Scc DBcc Bcc ----
        S_SCC: begin
            wr_ea(cond(ir[11:8], cn, cz, cv, cc) ? 32'hff : 32'h00, SZ_B,
                  S_FETCH);
        end
        S_DBCC: begin
            if (!cond(ir[11:8], cn, cz, cv, cc)) begin
                t32 = R[{1'b0, ir[2:0]}];
                R[{1'b0, ir[2:0]}] <= {t32[31:16], t32[15:0] - 16'd1};
                if (t32[15:0] != 16'd0)
                    pc <= pc - 32'd2 + {{16{mdr[15]}}, mdr[15:0]};
            end
            state <= S_FETCH;
        end
        S_BCC16: begin
            t32 = pc - 32'd2 + {{16{mdr[15]}}, mdr[15:0]};
            if (ir[11:8] == 4'h1) begin
                ea    <= t32;
                R[15] <= sp - 32'd4;
                wr(sp - 32'd4, SZ_L, pc, S_JMPEA);
            end
            else begin
                if (cond(ir[11:8], cn, cz, cv, cc))
                    pc <= t32;
                state <= S_FETCH;
            end
        end

        // ---- ADDX SUBX ABCD SBCD CMPM ----
        S_X1: begin
            srcv <= opv;
            ea_go(ea_m, ir[11:9], asz, 1'b1, S_X2);
        end
        S_X2: begin
            case (ir[15:12])
            4'h8, 4'hc: begin
                tb = bcd(ir[15:12] == 4'h8, srcv[7:0], opv[7:0], cx);
                cx <= tb[10];
                cc <= tb[10];
                cn <= tb[9];
                cv <= tb[8];
                if (tb[7:0] != 8'b0)
                    cz <= 1'b0;
                wr_ea({24'b0, tb[7:0]}, SZ_B, S_FETCH);
            end
            4'hb: begin                                 // CMPM
                t = alu(A_SUB, asz, srcv, opv, cx, cz);
                cn <= t[35];
                cz <= t[34];
                cv <= t[33];
                cc <= t[32];
                state <= S_FETCH;
            end
            default: begin
                t = alu((ir[15:12] == 4'h9) ? A_SUBX : A_ADDX, asz, srcv,
                        opv, cx, cz);
                setf(t);
                wr_ea(t[31:0], asz, S_FETCH);
            end
            endcase
        end

        // ---- MULU MULS ----
        S_MUL: begin
            q32 = R[{1'b0, ir[11:9]}];
            t32 = {16'b0, q32[15:0]};
            r32 = {16'b0, opv[15:0]};
            tc  = 1'b0;
            if (ir[8]) begin
                if (t32[15]) begin
                    t32 = {16'b0, -t32[15:0]};
                    tc  = ~tc;
                end
                if (r32[15]) begin
                    r32 = {16'b0, -r32[15:0]};
                    tc  = ~tc;
                end
            end
            q32 = t32 * r32;
            if (tc)
                q32 = -q32;
            R[{1'b0, ir[11:9]}] <= q32;
            setnz(SZ_L, q32);
            state <= S_FETCH;
        end

        // ---- DIVU DIVS ----
        S_DIV: begin
            t32 = R[{1'b0, ir[11:9]}];
            r32 = {16'b0, opv[15:0]};
            state <= S_FETCH;
            if (opv[15:0] == 16'b0)
                exc(8'd5, pc, 1'b0);
            else if (!ir[8]) begin
                q32 = t32 / r32;
                r32 = t32 % r32;
                if (q32[31:16] != 16'b0)
                    cv <= 1'b1;
                else begin
                    R[{1'b0, ir[11:9]}] <= {r32[15:0], q32[15:0]};
                    setnz(SZ_W, q32);
                end
            end
            else if (t32 == 32'h80000000 && opv[15:0] == 16'hffff) begin
                R[{1'b0, ir[11:9]}] <= 32'b0;
                cn <= 1'b0;
                cz <= 1'b1;
                cv <= 1'b0;
                cc <= 1'b0;
            end
            else begin
                tc = t32[31];                           // sign of dividend
                if (t32[31])
                    t32 = -t32;
                if (r32[15])
                    r32 = {16'b0, -r32[15:0]};
                q32 = t32 / r32;
                r32 = t32 % r32;
                if (tc ^ opv[15])
                    q32 = -q32;
                if (tc)
                    r32 = -r32;
                if (q32[31:15] != 17'b0 && q32[31:15] != 17'h1ffff)
                    cv <= 1'b1;
                else begin
                    R[{1'b0, ir[11:9]}] <= {r32[15:0], q32[15:0]};
                    setnz(SZ_W, q32);
                end
            end
        end

        // ---- memory shift by one ----
        S_SHM: begin
            t = shifter(ir[10:9], ir[8], SZ_W, 6'd1, opv, cx);
            setf(t);
            wr_ea(t[31:0], SZ_W, S_FETCH);
        end

        // ---- exception: short frame, then the vector ----
        S_EXC0: begin
            esr  <= srw;
            sr_t <= 1'b0;
            sr_s <= 1'b1;
            if (eint)
                sr_i <= ilvl;
            if (!sr_s) begin
                R[15] <= osp;
                osp   <= sp;
            end
            state <= S_EXC1;
        end
        S_EXC1: begin
            wr(sp - 32'd2, SZ_W, {22'b0, evec, 2'b00}, S_EXC2);
        end
        S_EXC2: begin
            wr(sp - 32'd6, SZ_L, epc, S_EXC3);
        end
        S_EXC3: begin
            R[15] <= sp - 32'd8;
            wr(sp - 32'd8, SZ_W, {16'b0, esr}, S_EXC4);
        end
        S_EXC4: begin
            rd(vbr + {22'b0, evec, 2'b00}, SZ_L, S_EXC5);
        end
        S_EXC5: begin
            pc    <= mdr;
            state <= S_FETCH;
        end

        // ---- bus error / address error: undo, long frame ----
        S_BE0: begin
            for (i = 0; i < 16; i = i + 1)
                R[i] <= R_sv[i];
            osp  <= osp_sv;
            sr_t <= sr_sv[15];
            sr_s <= sr_sv[13];
            sr_i <= sr_sv[10:8];
            cx <= sr_sv[4];
            cn <= sr_sv[3];
            cz <= sr_sv[2];
            cv <= sr_sv[1];
            cc <= sr_sv[0];
            trace_pend <= 1'b0;
            in_be <= 1'b1;
            state <= S_BE1;
        end
        S_BE1: begin
            sr_t <= 1'b0;
            sr_s <= 1'b1;
            if (!sr_s) begin
                R[15] <= osp;
                osp   <= sp;
            end
            bcnt  <= 6'd0;
            state <= S_BE2;
        end
        S_BE2: begin
            if (bcnt == 6'd29) begin
                R[15] <= sp - 32'd58;
                evec  <= fvec;
                state <= S_EXC4;
            end
            else begin
                bcnt <= bcnt + 6'd1;
                case (bcnt)
                6'd0:  t32 = {16'b0, sr_sv};
                6'd1:  t32 = {16'b0, pc0[31:16]};
                6'd2:  t32 = {16'b0, pc0[15:0]};
                6'd3:  t32 = {16'b0, 4'h8, 2'b0, fvec, 2'b00};
                6'd4:  t32 = {16'b0, fssw};
                6'd5:  t32 = {16'b0, faddr[31:16]};
                6'd6:  t32 = {16'b0, faddr[15:0]};
                6'd8:  t32 = {16'b0, fdob};
                6'd10: t32 = {16'b0, fdib};
                6'd12: t32 = {16'b0, ir};
                default: t32 = 32'b0;
                endcase
                wr(sp - 32'd58 + {25'b0, bcnt, 1'b0}, SZ_W, t32, S_BE2);
            end
        end

        // ---- interrupt acknowledge ----
        S_IACK: begin
            if (bus_berr)
                exc(8'd24, pc, 1'b1);                   // spurious
            else if (bus_ack) begin
                if (bus_avec)
                    exc({5'b00011, ilvl}, pc, 1'b1);
                else
                    exc(bus_din[7:0], pc, 1'b1);
            end
        end

        S_HALT:
            state <= S_HALT;

        default:
            state <= S_HALT;
        endcase
    end

endmodule
