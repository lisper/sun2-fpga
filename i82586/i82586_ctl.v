// i82586_ctl.v - the control side: everything that reads or writes
// memory
//
// Three sequencers share the bus (the receive unit first, then the
// control block, then the command unit):
//
//   SCB   initialisation after reset (SCP at fffff6, ISCP), then for
//         every channel attention: read the command word, do what it
//         says, clear it, write the status word and set the interrupt
//   CU    walks the command list: NOP, IA setup, configure, multicast
//         setup, transmit, TDR, dump, diagnose
//   RU    takes frames from the receive FIFO, matches the destination
//         address and fills frame descriptors and buffers
//
// A memory cycle: the address, the data and m_rd or m_wr stay until
// m_ack has been high for one clock; m_rdata is taken in that clock.
// Words are little endian, m_be[0] is the byte at the even address.
//
// Each sequencer state runs for one clock when its previous memory
// cycle has finished: it uses what was read (x_d) and starts the next
// cycle.

module i82586_ctl (
    input             clk,
    input             rst,              // synchronous
    input             ca,               // channel attention, falling edge
    output reg        irq,
    output            soft_rst,         // the SCB reset command, a few clocks

    output            hold,
    input             hlda,
    output     [23:0] m_addr,
    output            m_rd,
    output            m_wr,
    output     [1:0]  m_be,
    output     [15:0] m_wdata,
    input      [15:0] m_rdata,
    input             m_ack,

    // transmit FIFO and the transmitter's events
    output reg [9:0]  tf_data,
    output reg        tf_inc,
    input             tf_full,
    input             ev_tog,
    input      [1:0]  ev_kind,
    input      [9:0]  ev_stat,

    // receive FIFO
    input      [9:0]  rf_data,
    input             rf_empty,
    output reg        rf_inc,

    // configuration for the serial side
    output reg [1:0]  cfg_pream,
    output reg [7:0]  cfg_ifs,
    output reg [10:0] cfg_slot,
    output reg [3:0]  cfg_retry,
    output reg        cfg_nocrc,
    output            cfg_loop
);
    // ------------------------------------------------------------
    // state
    // ------------------------------------------------------------
    localparam [3:0] SC_WAIT = 4'd0, SC_I1 = 4'd1, SC_I2 = 4'd2,
                     SC_I3 = 4'd3, SC_I4 = 4'd4, SC_I5 = 4'd5,
                     SC_I6 = 4'd6, SC_I7 = 4'd7, SC_IDLE = 4'd8,
                     SC_CMD = 4'd9, SC_CBL = 4'd10, SC_RFA = 4'd11,
                     SC_CLR = 4'd12, SC_WST = 4'd13, SC_WD = 4'd14,
                     SC_RST = 4'd15;

    localparam [5:0] CU_IDLE = 6'd0, CU_FETCH = 6'd1, CU_F1 = 6'd2,
                     CU_F2 = 6'd3, CU_IA1 = 6'd4, CU_IA2 = 6'd5,
                     CU_IA3 = 6'd6, CU_CFG = 6'd7, CU_MC0 = 6'd8,
                     CU_MC1 = 6'd9, CU_DONE = 6'd10, CU_NEXT = 6'd11,
                     // transmit: everything from CU_TX0 up
                     CU_TX0 = 6'd16, CU_TXH = 6'd17, CU_TXH1 = 6'd18,
                     CU_TXH2 = 6'd19, CU_TXH3 = 6'd20, CU_TXH4 = 6'd21,
                     CU_TXHP = 6'd22, CU_TBD = 6'd23, CU_TBD1 = 6'd24,
                     CU_TBD2 = 6'd25, CU_TBD3 = 6'd26, CU_TBD4 = 6'd27,
                     CU_TXD = 6'd28, CU_TXD1 = 6'd29, CU_TXD2 = 6'd30,
                     CU_TXD3 = 6'd31, CU_TXEND = 6'd32, CU_TXW = 6'd33,
                     CU_TXMK = 6'd34;

    localparam [4:0] RU_IDLE = 5'd0, RU_ST1 = 5'd1, RU_HDR = 5'd2,
                     RU_MATCH = 5'd3, RU_M1 = 5'd4, RU_M2 = 5'd5,
                     RU_BYTE = 5'd6, RU_B1 = 5'd7, RU_B2 = 5'd8,
                     RU_B3 = 5'd9, RU_B4 = 5'd10, RU_BFULL = 5'd11,
                     RU_EOF = 5'd12, RU_E1 = 5'd13, RU_E2 = 5'd14,
                     RU_ADV = 5'd15, RU_NORES = 5'd16, RU_SKIP = 5'd17,
                     RU_CNT = 5'd18, RU_CNT1 = 5'd19;

    localparam [1:0] CUS_IDLE = 2'd0, CUS_SUSP = 2'd1, CUS_ACT = 2'd2;
    localparam [2:0] RUS_IDLE = 3'd0, RUS_SUSP = 3'd1, RUS_NORES = 3'd2,
                     RUS_READY = 3'd4;
    localparam [1:0] EV_OK = 2'd0, EV_RETRY = 2'd1;
    // stat bits
    localparam CX = 3, FR = 2, CNA = 1, RNR = 0;

    reg  [3:0]  sc;
    reg  [5:0]  cu;
    reg  [4:0]  ru;

    // the three bus requesters
    reg         sc_req, sc_wr, cu_req, cu_wr, ru_req, ru_wr;
    reg  [1:0]  sc_be, cu_be, ru_be;
    reg  [23:0] sc_addr, cu_addr, ru_addr;
    reg  [15:0] sc_wd, cu_wd, ru_wd;
    reg  [15:0] sc_d, cu_d, ru_d;

    reg  [1:0]  ca_q;
    reg         ca_pend;
    reg  [5:0]  srst;
    reg         do_reset, freeze;
    reg         inited;
    reg  [3:0]  stat, stat_w;           // CX, FR, CNA, RNR; as last written
    reg  [3:0]  ev_set, ack_clr;        // one clock: bits to set, to clear
    reg  [1:0]  cus, cus_w;
    reg  [2:0]  rus, rus_w;
    // the status word in memory is behind
    wire        dirty = inited & ({stat, cus, rus} != {stat_w, cus_w, rus_w});
    reg  [15:0] tmp, cmd, scb_off;
    reg  [23:0] iscp, base;

    // requests from the SCB to the units
    reg         cu_f_start, cu_f_resume, cu_f_susp, cu_f_abort;
    reg         ru_f_start, ru_f_resume, ru_f_susp, ru_f_abort;
    reg  [15:0] cu_new, ru_new;

    // command unit
    reg  [15:0] cb, cmdw, link, cstat;
    reg  [2:0]  cn;
    reg  [3:0]  cfg_n;
    reg  [47:0] ia;
    reg         cfg_savbf, cfg_alloc, cfg_intlp, cfg_extlp;
    reg         cfg_promisc, cfg_nobrd;
    reg  [7:0]  cfg_minfrm;
    reg  [63:0] hash;
    reg  [13:0] mccnt;
    reg  [15:0] mcoff;
    reg  [1:0]  mcph;
    reg  [31:0] mcrc;
    reg  [15:0] tbd0, tbd, tnext, typ, tw;
    reg  [47:0] hdr;
    reg  [3:0]  hp;
    reg  [13:0] trem;
    reg         teof;
    reg  [23:0] taddr;
    reg  [7:0]  pb;
    reg         pbv;
    reg         ev_s1, ev_s2, ev_seen;
    reg  [1:0]  evk;
    reg  [9:0]  evs;

    // receive unit
    reg  [15:0] rfd, rbd, rcw, rlink, bnext, first_rbd;
    reg  [13:0] n, bsize, bcnt;
    reg  [47:0] da;
    reg  [31:0] hcrc;
    reg  [2:0]  rep;
    reg  [7:0]  hb;
    reg         hbv, rbd_loaded, bel, first_valid;
    reg  [23:0] baddr;
    reg  [2:0]  est;
    reg  [1:0]  cnt_sel;
    reg         cnt_v;

    assign cfg_loop = cfg_intlp | cfg_extlp;
    assign soft_rst = (srst != 6'd0);

    // ------------------------------------------------------------
    // the bus
    // ------------------------------------------------------------
    reg         gv;
    reg  [1:0]  g;                      // 0 RU, 1 SCB, 2 CU

    always @(posedge clk)
        if (rst)
            gv <= 1'b0;
        else if (!gv) begin
            if (hlda) begin
                if (ru_req)      begin g <= 2'd0; gv <= 1'b1; end
                else if (sc_req) begin g <= 2'd1; gv <= 1'b1; end
                else if (cu_req) begin g <= 2'd2; gv <= 1'b1; end
            end
        end
        else if (m_ack)
            gv <= 1'b0;

    wire        g_wr = (g == 2'd0) ? ru_wr : (g == 2'd1) ? sc_wr : cu_wr;
    assign m_addr  = (g == 2'd0) ? ru_addr : (g == 2'd1) ? sc_addr : cu_addr;
    assign m_wdata = (g == 2'd0) ? ru_wd : (g == 2'd1) ? sc_wd : cu_wd;
    assign m_be    = (g == 2'd0) ? ru_be : (g == 2'd1) ? sc_be : cu_be;
    assign m_rd    = gv & ~g_wr;
    assign m_wr    = gv & g_wr;
    assign hold    = ru_req | sc_req | cu_req | gv;

    wire        ru_ack = gv & m_ack & (g == 2'd0);
    wire        sc_ack = gv & m_ack & (g == 2'd1);
    wire        cu_ack = gv & m_ack & (g == 2'd2);

    // ------------------------------------------------------------
    // helpers
    // ------------------------------------------------------------
    // control blocks are at 16 bit offsets from the base in the ISCP
    wire [23:0] scb    = base + {8'd0, scb_off};
    wire [23:0] cb_a   = base + {8'd0, cb};
    wire [23:0] tbd_a  = base + {8'd0, tbd};
    wire [23:0] mc_a   = base + {8'd0, mcoff};
    wire [23:0] rfd_a  = base + {8'd0, rfd};
    wire [23:0] rbd_a  = base + {8'd0, rbd};
    wire [23:0] rnew_a = base + {8'd0, ru_new};

    function [31:0] crc8;
        input [31:0] c;
        input [7:0]  d;
        integer      i;
        reg   [31:0] x;
        begin
            x = c;
            for (i = 0; i < 8; i = i + 1)
                x = (x[0] ^ d[i]) ? ((x >> 1) ^ 32'hedb88320) : (x >> 1);
            crc8 = x;
        end
    endfunction

    task sc_rd; input [23:0] a;
        begin sc_req <= 1'b1; sc_wr <= 1'b0; sc_addr <= a; sc_be <= 2'b11; end
    endtask
    task sc_w; input [23:0] a; input [15:0] d; input [1:0] be;
        begin sc_req <= 1'b1; sc_wr <= 1'b1; sc_addr <= a; sc_wd <= d; sc_be <= be; end
    endtask
    task cu_rd; input [23:0] a;
        begin cu_req <= 1'b1; cu_wr <= 1'b0; cu_addr <= a; cu_be <= 2'b11; end
    endtask
    task cu_w; input [23:0] a; input [15:0] d; input [1:0] be;
        begin cu_req <= 1'b1; cu_wr <= 1'b1; cu_addr <= a; cu_wd <= d; cu_be <= be; end
    endtask
    task ru_rd; input [23:0] a;
        begin ru_req <= 1'b1; ru_wr <= 1'b0; ru_addr <= a; ru_be <= 2'b11; end
    endtask
    task ru_w; input [23:0] a; input [15:0] d; input [1:0] be;
        begin ru_req <= 1'b1; ru_wr <= 1'b1; ru_addr <= a; ru_wd <= d; ru_be <= be; end
    endtask

    // one byte towards the transmit FIFO.  The byte before it is kept
    // back (pb), because the last one of the frame has to be marked.
    wire        tf_ok    = ~tf_full & ~tf_inc;
    wire        can_emit = ~pbv | tf_ok;
    task emit; input [7:0] b;
        begin
            if (pbv) begin tf_data <= {2'b00, pb}; tf_inc <= 1'b1; end
            pb <= b;
            pbv <= 1'b1;
        end
    endtask

    wire        ev_pend = (ev_s2 != ev_seen);
    wire        in_tx   = (cu >= CU_TX0) & (cu != CU_TXMK);

    wire [47:0] hdr_s   = hdr >> {hp, 3'b000};
    wire [47:0] ia_s    = ia >> {hp - 4'd6, 3'b000};
    wire [7:0]  hp_byte = (hp < 4'd6)  ? hdr_s[7:0] :
                          (hp < 4'd12) ? ia_s[7:0] :
                          hp[0]        ? typ[15:8] : typ[7:0];

    wire [31:0] mcrc2 = crc8(crc8(mcrc, cu_d[7:0]), cu_d[15:8]);

    // receive: where the next byte comes from
    wire        rf_ok   = ~rf_empty & ~rf_inc;
    wire        rb_have = (rep != 3'd0) | rf_ok;
    wire        rb_eof  = (rep == 3'd0) & rf_data[9];
    wire [7:0]  rb      = (rep != 3'd0) ? da[7:0] : rf_data[7:0];

    wire        a_bc    = &da;
    wire        a_match = cfg_promisc | (da == ia) | (a_bc & ~cfg_nobrd) |
                          (da[0] & ~a_bc & hash[hcrc[31:26]]);
    wire        f_short = ({2'b00, n} + 16'd4 < {8'd0, cfg_minfrm});
    wire        f_bad   = (|est) | f_short;

    // ------------------------------------------------------------
    always @(posedge clk)
        if (rst || do_reset)
            stat <= 4'd0;
        else
            stat <= (stat & ~ack_clr) | ev_set;

    always @(posedge clk)
        if (rst || do_reset) begin
            sc <= SC_WAIT; cu <= CU_IDLE; ru <= RU_IDLE;
            sc_req <= 1'b0; cu_req <= 1'b0; ru_req <= 1'b0;
            sc_wr <= 1'b0; cu_wr <= 1'b0; ru_wr <= 1'b0;
            irq <= 1'b0; ca_q <= 2'b00; ca_pend <= 1'b0;
            srst <= do_reset ? 6'd63 : 6'd0;
            do_reset <= 1'b0; freeze <= 1'b0;
            inited <= 1'b0; stat_w <= 4'd0; cus_w <= CUS_IDLE; rus_w <= RUS_IDLE;
            ev_set <= 4'd0; ack_clr <= 4'd0;
            cus <= CUS_IDLE; rus <= RUS_IDLE;
            cu_f_start <= 1'b0; cu_f_resume <= 1'b0; cu_f_susp <= 1'b0;
            cu_f_abort <= 1'b0; ru_f_start <= 1'b0; ru_f_resume <= 1'b0;
            ru_f_susp <= 1'b0; ru_f_abort <= 1'b0;
            tf_inc <= 1'b0; rf_inc <= 1'b0; tf_data <= 10'd0;
            pbv <= 1'b0; ev_s1 <= 1'b0; ev_s2 <= 1'b0; ev_seen <= 1'b0;
            hbv <= 1'b0; rbd_loaded <= 1'b0; rep <= 3'd0; cnt_v <= 1'b0;
            first_valid <= 1'b0;
            base <= 24'd0; scb_off <= 16'd0; iscp <= 24'd0;
            // the chip's configuration after reset
            ia <= 48'd0; hash <= 64'd0;
            cfg_pream <= 2'd2; cfg_ifs <= 8'd96; cfg_slot <= 11'd512;
            cfg_retry <= 4'd15; cfg_nocrc <= 1'b0; cfg_savbf <= 1'b0;
            cfg_alloc <= 1'b0; cfg_intlp <= 1'b0; cfg_extlp <= 1'b0;
            cfg_promisc <= 1'b0; cfg_nobrd <= 1'b0; cfg_minfrm <= 8'd64;
        end
        else begin
            tf_inc <= 1'b0;
            rf_inc <= 1'b0;
            ca_q <= {ca_q[0], ca};
            if (ca_q == 2'b10)
                ca_pend <= 1'b1;
            if (srst != 6'd0)
                srst <= srst - 6'd1;
            ev_s1 <= ev_tog;
            ev_s2 <= ev_s1;

            ev_set <= 4'd0;
            ack_clr <= 4'd0;

            // The units come first and the SCB last: where both assign
            // a request flag in the same clock, the SCB setting it wins
            // over the unit taking the one before.

            // ====================================================
            // command unit
            // ====================================================
            if (freeze)
                ;
            else if (cu_req) begin
                if (cu_ack) begin cu_req <= 1'b0; cu_d <= m_rdata; end
            end
            else if (in_tx && ev_pend) begin
                // the transmitter has finished one try
                ev_seen <= ev_s2;
                if (ev_kind == EV_OK) begin
                    cstat <= {3'b101, 2'b00, ev_stat[9:4], 1'b0, ev_stat[3:0]};
                    cu <= CU_DONE;
                end
                else begin
                    evk <= ev_kind;
                    evs <= ev_stat;
                    cu <= CU_TXMK;
                end
            end
            else case (cu)
            CU_IDLE:
                if (cu_f_start) begin
                    cu_f_start <= 1'b0;
                    cb <= cu_new;
                    cus <= CUS_ACT;
                    cu <= CU_FETCH;
                end
                else if (cu_f_resume) begin
                    cu_f_resume <= 1'b0;
                    if (cus == CUS_SUSP) begin
                        cus <= CUS_ACT;
                            cu <= CU_FETCH;
                    end
                end
                else if (cu_f_susp)
                    cu_f_susp <= 1'b0;
                else if (cu_f_abort) begin
                    cu_f_abort <= 1'b0;
                    if (cus != CUS_IDLE) begin
                        cus <= CUS_IDLE;
                        ev_set[CNA] <= 1'b1;
                        end
                end

            CU_FETCH: begin cu_rd(cb_a + 24'd2); cu <= CU_F1; end
            CU_F1: begin cmdw <= cu_d; cu_rd(cb_a + 24'd4); cu <= CU_F2; end
            CU_F2: begin
                link <= cu_d;
                cstat <= 16'ha000;              // done, ok
                cn <= 3'd0;
                case (cmdw[2:0])
                3'd1: begin cu_rd(cb_a + 24'd6); cu <= CU_IA1; end
                3'd2: begin cu_rd(cb_a + 24'd6); cu <= CU_CFG; end
                3'd3: begin cu_rd(cb_a + 24'd6); cu <= CU_MC0; end
                3'd4: begin cu_rd(cb_a + 24'd6); cu <= CU_TX0; end
                3'd5: begin                     // TDR: the link is fine
                    cu_w(cb_a + 24'd6, 16'h8000, 2'b11);
                    cu <= CU_DONE;
                end
                default: cu <= CU_DONE;         // NOP, dump, diagnose
                endcase
            end

            // individual address
            CU_IA1: begin ia[15:0] <= cu_d; cu_rd(cb_a + 24'd8); cu <= CU_IA2; end
            CU_IA2: begin ia[31:16] <= cu_d; cu_rd(cb_a + 24'd10); cu <= CU_IA3; end
            CU_IA3: begin ia[47:32] <= cu_d; cu <= CU_DONE; end

            // configure: word cn of up to six
            CU_CFG: begin
                case (cn)
                3'd0: cfg_n <= cu_d[3:0];
                3'd1: begin
                    cfg_savbf <= cu_d[7];
                    cfg_alloc <= cu_d[11];
                    cfg_pream <= cu_d[13:12];
                    cfg_intlp <= cu_d[14];
                    cfg_extlp <= cu_d[15];
                end
                3'd2: cfg_ifs <= cu_d[15:8];
                3'd3: begin
                    cfg_slot <= cu_d[10:0];
                    cfg_retry <= cu_d[15:12];
                end
                3'd4: begin
                    cfg_promisc <= cu_d[0];
                    cfg_nobrd <= cu_d[1];
                    cfg_nocrc <= cu_d[4];
                end
                3'd5: cfg_minfrm <= cu_d[7:0];
                default: ;
                endcase
                if (cn == 3'd5 ||
                    {cn, 1'b0} + 4'd2 >= ((cn == 3'd0) ? cu_d[3:0] : cfg_n))
                    cu <= CU_DONE;
                else begin
                    cn <= cn + 3'd1;
                    cu_rd(cb_a + 24'd8 + {20'd0, cn, 1'b0});
                end
            end

            // multicast: a 64 bit hash table
            CU_MC0: begin
                mccnt <= cu_d[13:0];
                hash <= 64'd0;
                mcph <= 2'd0;
                mcrc <= 32'hffffffff;
                mcoff <= cb + 16'd10;
                if (cu_d[13:0] < 14'd6)
                    cu <= CU_DONE;
                else begin
                    cu_rd(cb_a + 24'd8);
                    cu <= CU_MC1;
                end
            end
            CU_MC1: begin
                mcoff <= mcoff + 16'd2;
                if (mcph == 2'd2) begin
                    hash[mcrc2[31:26]] <= 1'b1;
                    mcrc <= 32'hffffffff;
                    mcph <= 2'd0;
                    mccnt <= mccnt - 14'd6;
                    if (mccnt < 14'd12)
                        cu <= CU_DONE;
                    else
                        cu_rd(mc_a);
                end
                else begin
                    mcrc <= mcrc2;
                    mcph <= mcph + 2'd1;
                    cu_rd(mc_a);
                end
            end

            // ---------------- transmit ----------------
            CU_TX0: begin tbd0 <= cu_d; tbd <= cu_d; cu <= CU_TXH; end
            CU_TXH: begin               // also where a retry starts
                pbv <= 1'b0;
                hp <= 4'd0;
                if (cfg_alloc)
                    cu <= CU_TBD;
                else begin
                    cu_rd(cb_a + 24'd8);
                    cu <= CU_TXH1;
                end
            end
            CU_TXH1: begin hdr[15:0] <= cu_d; cu_rd(cb_a + 24'd10); cu <= CU_TXH2; end
            CU_TXH2: begin hdr[31:16] <= cu_d; cu_rd(cb_a + 24'd12); cu <= CU_TXH3; end
            CU_TXH3: begin hdr[47:32] <= cu_d; cu_rd(cb_a + 24'd14); cu <= CU_TXH4; end
            CU_TXH4: begin typ <= cu_d; cu <= CU_TXHP; end
            // destination, our address, type
            CU_TXHP:
                if (can_emit) begin
                    emit(hp_byte);
                    hp <= hp + 4'd1;
                    if (hp == 4'd13)
                        cu <= CU_TBD;
                end

            CU_TBD:
                if (tbd == 16'hffff)
                    cu <= CU_TXEND;
                else begin
                    cu_rd(tbd_a);
                    cu <= CU_TBD1;
                end
            CU_TBD1: begin
                trem <= cu_d[13:0];
                teof <= cu_d[15];
                cu_rd(tbd_a + 24'd2);
                cu <= CU_TBD2;
            end
            CU_TBD2: begin tnext <= cu_d; cu_rd(tbd_a + 24'd4); cu <= CU_TBD3; end
            CU_TBD3: begin taddr[15:0] <= cu_d; cu_rd(tbd_a + 24'd6); cu <= CU_TBD4; end
            CU_TBD4: begin taddr[23:16] <= cu_d[7:0]; cu <= CU_TXD; end

            CU_TXD:
                if (trem == 14'd0) begin
                    if (teof)
                        cu <= CU_TXEND;
                    else begin
                        tbd <= tnext;
                        cu <= CU_TBD;
                    end
                end
                else begin
                    cu_rd({taddr[23:1], 1'b0});
                    cu <= CU_TXD1;
                end
            CU_TXD1: begin tw <= cu_d; cu <= CU_TXD2; end
            CU_TXD2:
                if (can_emit) begin
                    emit(taddr[0] ? tw[15:8] : tw[7:0]);
                    taddr <= taddr + 24'd1;
                    trem <= trem - 14'd1;
                    cu <= (!taddr[0] && trem > 14'd1) ? CU_TXD3 : CU_TXD;
                end
            CU_TXD3:
                if (can_emit) begin
                    emit(tw[15:8]);
                    taddr <= taddr + 24'd1;
                    trem <= trem - 14'd1;
                    cu <= CU_TXD;
                end

            CU_TXEND:
                if (!pbv)
                    cu <= CU_DONE;              // nothing to send
                else if (tf_ok) begin
                    tf_data <= {2'b01, pb};
                    tf_inc <= 1'b1;
                    pbv <= 1'b0;
                    cu <= CU_TXW;
                end
            CU_TXW: ;                           // until the event
            // a try has failed: the marker, then again or give up
            CU_TXMK:
                if (tf_ok) begin
                    tf_data <= {2'b10, 8'h00};
                    tf_inc <= 1'b1;
                    pbv <= 1'b0;
                    if (evk == EV_RETRY) begin
                        tbd <= tbd0;
                        cu <= CU_TXH;
                    end
                    else begin
                        cstat <= {3'b100, 2'b00, evs[9:4], 1'b0, evs[3:0]};
                        cu <= CU_DONE;
                    end
                end

            CU_DONE: begin cu_w(cb_a, cstat, 2'b11); cu <= CU_NEXT; end
            CU_NEXT: begin
                if (cmdw[13]) begin
                    ev_set[CX] <= 1'b1;
                end
                if (cu_f_abort) begin
                    cu_f_abort <= 1'b0;
                    cus <= CUS_IDLE;
                    ev_set[CNA] <= 1'b1;
                    cu <= CU_IDLE;
                end
                else if (cmdw[15]) begin
                    cus <= CUS_IDLE;
                    ev_set[CNA] <= 1'b1;
                    cu <= CU_IDLE;
                end
                else if (cmdw[14] || cu_f_susp) begin
                    cu_f_susp <= 1'b0;
                    cus <= CUS_SUSP;
                    cb <= link;
                    ev_set[CNA] <= 1'b1;
                    cu <= CU_IDLE;
                end
                else begin
                    cb <= link;
                    cu <= CU_FETCH;
                end
            end
            default: cu <= CU_IDLE;
            endcase

            // ====================================================
            // receive unit
            // ====================================================
            if (freeze)
                ;
            else if (ru_req) begin
                if (ru_ack) begin ru_req <= 1'b0; ru_d <= m_rdata; end
            end
            else case (ru)
            RU_IDLE:
                if (ru_f_start) begin
                    ru_f_start <= 1'b0;
                    rfd <= ru_new;
                    ru_rd(rnew_a + 24'd6);   // the first free buffer
                    ru <= RU_ST1;
                end
                else if (ru_f_resume) begin
                    ru_f_resume <= 1'b0;
                    if (rus == RUS_SUSP) begin
                        rus <= RUS_READY;
                        end
                end
                else if (ru_f_susp) begin
                    ru_f_susp <= 1'b0;
                    if (rus == RUS_READY) begin
                        rus <= RUS_SUSP;
                        ev_set[RNR] <= 1'b1;
                        end
                end
                else if (ru_f_abort) begin
                    ru_f_abort <= 1'b0;
                    if (rus != RUS_IDLE) begin
                        rus <= RUS_IDLE;
                        ev_set[RNR] <= 1'b1;
                        end
                end
                else if (rf_ok) begin
                    rf_inc <= 1'b1;
                    if (rf_data[9:8] == 2'b01) begin
                        da <= {rf_data[7:0], da[47:8]};
                        hcrc <= crc8(32'hffffffff, rf_data[7:0]);
                        n <= 14'd1;
                        ru <= RU_HDR;
                    end
                end
            RU_ST1: begin
                rbd <= ru_d;
                rbd_loaded <= 1'b0;
                rus <= RUS_READY;
                ru <= RU_IDLE;
            end

            // the destination address
            RU_HDR:
                if (rf_ok) begin
                    rf_inc <= 1'b1;
                    if (rf_data[9])
                        ru <= RU_IDLE;          // over already
                    else begin
                        da <= {rf_data[7:0], da[47:8]};
                        hcrc <= crc8(hcrc, rf_data[7:0]);
                        n <= n + 14'd1;
                        if (n == 14'd5)
                            ru <= RU_MATCH;
                    end
                end
            RU_MATCH:
                if (a_match && rus == RUS_READY) begin
                    ru_rd(rfd_a + 24'd2);
                    ru <= RU_M1;
                end
                else begin
                    // for us and nowhere to put it: count it
                    cnt_v <= a_match && rus == RUS_NORES;
                    cnt_sel <= 2'd2;
                    ru <= RU_SKIP;
                end
            RU_M1: begin rcw <= ru_d; ru_rd(rfd_a + 24'd4); ru <= RU_M2; end
            RU_M2: begin
                rlink <= ru_d;
                n <= 14'd0;
                rep <= 3'd6;                    // the address again, to store it
                hbv <= 1'b0;
                first_valid <= 1'b0;
                rbd_loaded <= 1'b0;
                ru <= RU_BYTE;
            end

            // one byte: into the descriptor (the header) or a buffer
            RU_BYTE:
                if (rb_have) begin
                    if (rb_eof) begin
                        rf_inc <= 1'b1;
                        est <= rf_data[2:0];
                        ru <= RU_EOF;
                    end
                    else if (!cfg_alloc && n < 14'd14) begin
                        if (rep != 3'd0) begin
                            rep <= rep - 3'd1;
                            da <= {8'h00, da[47:8]};
                        end
                        else
                            rf_inc <= 1'b1;
                        n <= n + 14'd1;
                        if (!n[0])
                            hb <= rb;
                        else
                            ru_w(rfd_a + 24'd8 + {10'd0, n[13:1], 1'b0},
                                 {rb, hb}, 2'b11);
                    end
                    else if (!rbd_loaded) begin
                        if (rbd == 16'hffff)
                            ru <= RU_NORES;
                        else begin
                            ru_rd(rbd_a + 24'd8);
                            ru <= RU_B1;
                        end
                    end
                    else begin
                        if (rep != 3'd0) begin
                            rep <= rep - 3'd1;
                            da <= {8'h00, da[47:8]};
                        end
                        else
                            rf_inc <= 1'b1;
                        n <= n + 14'd1;
                        baddr <= baddr + 24'd1;
                        bcnt <= bcnt + 14'd1;
                        if (hbv) begin
                            hbv <= 1'b0;
                            ru_w(baddr - 24'd1, {rb, hb}, 2'b11);
                        end
                        else if (!baddr[0] && bsize - bcnt >= 14'd2) begin
                            hb <= rb;
                            hbv <= 1'b1;
                        end
                        else
                            ru_w(baddr, {rb, rb}, baddr[0] ? 2'b10 : 2'b01);
                        if (!(!hbv && !baddr[0] && bsize - bcnt >= 14'd2) &&
                            bcnt + 14'd1 == bsize)
                            ru <= RU_BFULL;
                    end
                end
            RU_B1: begin
                bsize <= ru_d[13:0];
                bel <= ru_d[15];
                ru_rd(rbd_a + 24'd4);
                ru <= RU_B2;
            end
            RU_B2: begin baddr[15:0] <= ru_d; ru_rd(rbd_a + 24'd6); ru <= RU_B3; end
            RU_B3: begin baddr[23:16] <= ru_d[7:0]; ru_rd(rbd_a + 24'd2); ru <= RU_B4; end
            RU_B4: begin
                bnext <= ru_d;
                bcnt <= 14'd0;
                rbd_loaded <= 1'b1;
                if (!first_valid) begin
                    first_rbd <= rbd;
                    first_valid <= 1'b1;
                end
                ru <= (bsize == 14'd0) ? RU_BFULL : RU_BYTE;
            end
            RU_BFULL: begin
                ru_w(rbd_a, {2'b01, bcnt}, 2'b11);     // used, not the last
                rbd <= bel ? 16'hffff : bnext;
                rbd_loaded <= 1'b0;
                ru <= RU_BYTE;
            end

            RU_EOF:
                if (hbv) begin
                    hbv <= 1'b0;
                    ru_w(baddr - 24'd1, {hb, hb}, 2'b01);
                end
                else if (f_bad && !cfg_savbf) begin
                    // not kept: the descriptor and the buffers are
                    // used again
                    if (first_valid)
                        rbd <= first_rbd;
                    rbd_loaded <= 1'b0;
                    cnt_sel <= est[1] ? 2'd1 : est[0] ? 2'd0 : 2'd3;
                    ru <= (|est) ? RU_CNT : RU_IDLE;
                end
                else begin
                    if (rbd_loaded) begin
                        ru_w(rbd_a, {2'b11, bcnt}, 2'b11);
                        rbd <= bel ? 16'hffff : bnext;
                        rbd_loaded <= 1'b0;
                    end
                    ru <= RU_E1;
                end
            RU_E1: begin
                ru_w(rfd_a + 24'd6, first_valid ? first_rbd : 16'hffff, 2'b11);
                ru <= RU_E2;
            end
            RU_E2: begin
                ru_w(rfd_a, {1'b1, 1'b0, ~f_bad, 1'b0, est[0], est[1], 1'b0,
                              est[2], f_short, 7'd0}, 2'b11);
                ev_set[FR] <= 1'b1;
                ru <= RU_ADV;
            end
            RU_ADV: begin
                if (rcw[15]) begin              // the last descriptor
                    rus <= RUS_NORES;
                    ev_set[RNR] <= 1'b1;
                end
                else begin
                    rfd <= rlink;
                    if (rcw[14]) begin
                        rus <= RUS_SUSP;
                        ev_set[RNR] <= 1'b1;
                        end
                end
                ru <= RU_IDLE;
            end

            // out of buffers in the middle of a frame
            RU_NORES: begin
                ru_w(rfd_a, 16'h8200, 2'b11);
                ev_set[FR] <= 1'b1;
                ev_set[RNR] <= 1'b1;
                rus <= RUS_NORES;
                if (!rcw[15])
                    rfd <= rlink;
                rep <= 3'd0;
                cnt_v <= 1'b1;
                cnt_sel <= 2'd2;
                ru <= RU_SKIP;
            end
            RU_SKIP:
                if (rf_ok) begin
                    rf_inc <= 1'b1;
                    if (rf_data[9])
                        ru <= cnt_v ? RU_CNT : RU_IDLE;
                end
            // one of the four error counters behind the SCB
            RU_CNT: begin
                ru_rd(scb + 24'd8 + {21'd0, cnt_sel, 1'b0});
                ru <= RU_CNT1;
            end
            RU_CNT1: begin
                ru_w(scb + 24'd8 + {21'd0, cnt_sel, 1'b0}, ru_d + 16'd1, 2'b11);
                cnt_v <= 1'b0;
                ru <= RU_IDLE;
            end
            default: ru <= RU_IDLE;
            endcase

            // ====================================================
            // SCB
            // ====================================================
            if (sc_req) begin
                if (sc_ack) begin sc_req <= 1'b0; sc_d <= m_rdata; end
            end
            else case (sc)
            SC_WAIT:
                if (ca_pend && srst == 6'd0) begin
                    ca_pend <= 1'b0;
                    sc_rd(24'hfffff6);          // bus width: not used
                    sc <= SC_I1;
                end
            SC_I1: begin sc_rd(24'hfffffc); sc <= SC_I2; end
            SC_I2: begin tmp <= sc_d; sc_rd(24'hfffffe); sc <= SC_I3; end
            SC_I3: begin
                iscp <= {sc_d[7:0], tmp};
                sc_rd({sc_d[7:0], tmp} + 24'd2);
                sc <= SC_I4;
            end
            SC_I4: begin scb_off <= sc_d; sc_rd(iscp + 24'd4); sc <= SC_I5; end
            SC_I5: begin tmp <= sc_d; sc_rd(iscp + 24'd6); sc <= SC_I6; end
            SC_I6: begin
                base <= {sc_d[7:0], tmp};
                sc_w(iscp, 16'h0000, 2'b01);    // busy off
                sc <= SC_I7;
            end
            SC_I7: begin
                inited <= 1'b1;
                ev_set[CX] <= 1'b1;
                ev_set[CNA] <= 1'b1;
                sc <= SC_IDLE;
            end

            SC_IDLE:
                if (ca_pend) begin
                    ca_pend <= 1'b0;
                    sc_rd(scb + 24'd2);
                    sc <= SC_CMD;
                end
                else if (dirty)
                    sc <= SC_WST;

            SC_CMD: begin
                cmd <= sc_d;
                if (sc_d[7]) begin              // reset
                    freeze <= 1'b1;
                    sc <= SC_RST;
                end
                else begin
                    ack_clr <= sc_d[15:12];
                    if (sc_d[10:8] == 3'd1) begin
                        sc_rd(scb + 24'd4);
                        sc <= SC_CBL;
                    end
                    else if (sc_d[6:4] == 3'd1) begin
                        sc_rd(scb + 24'd6);
                        sc <= SC_RFA;
                    end
                    else
                        sc <= SC_CLR;
                end
            end
            SC_CBL: begin
                cu_new <= sc_d;
                cu_f_start <= 1'b1;
                if (cmd[6:4] == 3'd1) begin
                    sc_rd(scb + 24'd6);
                    sc <= SC_RFA;
                end
                else
                    sc <= SC_CLR;
            end
            SC_RFA: begin
                ru_new <= sc_d;
                ru_f_start <= 1'b1;
                sc <= SC_CLR;
            end
            SC_CLR: begin
                case (cmd[10:8])
                3'd2: cu_f_resume <= 1'b1;
                3'd3: cu_f_susp <= 1'b1;
                3'd4: cu_f_abort <= 1'b1;
                default: ;
                endcase
                case (cmd[6:4])
                3'd2: ru_f_resume <= 1'b1;
                3'd3: ru_f_susp <= 1'b1;
                3'd4: ru_f_abort <= 1'b1;
                default: ;
                endcase
                sc_w(scb + 24'd2, 16'h0000, 2'b11);     // command accepted
                sc <= SC_WST;
            end
            SC_WST: begin
                stat_w <= stat;
                cus_w <= cus;
                rus_w <= rus;
                sc_w(scb, {stat, 1'b0, 1'b0, cus, 1'b0, rus, 4'b0000}, 2'b11);
                sc <= SC_WD;
            end
            SC_WD: begin
                irq <= |stat_w;
                sc <= SC_IDLE;
            end
            SC_RST:
                if (!cu_req && !ru_req && !gv)
                    do_reset <= 1'b1;
            default: sc <= SC_WAIT;
            endcase
        end
endmodule
