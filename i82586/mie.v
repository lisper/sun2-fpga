// mie.v - the Sun-2 Multibus Ethernet board ("ie", Sun's "Intel EDLC"
// board) around i82586.v
//
// The board gives the 82586 a memory of its own, 256 KB, and lets the
// processor into the same memory through a window on the Multibus.
// Both go through a page map: 1024 entries, 1 KB pages.
//
// Multibus memory space (68000 addresses and byte order):
//
//   CSR_BASE + 000  page map, 1024 words
//                     15     swab: bytes of a word swapped between the
//                            Multibus and the memory (set, a byte has
//                            the same address for the 68000 and the
//                            chip; software sets it everywhere)
//                     13     P2 memory instead of the board's own: not
//                            implemented, kept and ignored
//                     11-0   page number
//            + 800  address PROM, 32 words, the bytes in the low halves
//            + 840  control and status
//                     15 reset the chip    14 no loopback
//                     13 channel attention 12 interrupt enable
//                     11 parity interrupt enable (kept, no parity here)
//                     9  parity error (0)  8  the chip's interrupt
//                     5  P2 enable (kept)  4  256 KB (1)
//                     3-0 high address bits of the memory window
//            + 844  parity control and error address: reads 0
//   MEM_HI<<16      the window, 256 KB.  Window page n goes through
//                   page map entry n; the chip's address a through
//                   entry a[19:10] (it has no more address bits here).
//
// +define+ie_mii: the chip is i82586_mii.v and the board's pins are an
// MII (for a PHY such as the RTL8201F) instead of the 82586's serial
// interface.  +define+ie_rmii: i82586_rmii.v and RMII.
// +define+ie_rgmii: i82586_rgmii.v and RGMII at 10 or 100 Mbit.
//
// With "no loopback" off the serial side is turned round: the chip
// hears itself and nothing reaches the wire.  That switches the
// receive clock to the transmit clock: see README.md.
//
// All Multibus signals are active high and split, as in ../rtl/sc_core.v;
// the bus is sampled with clk.  The board is only ever a slave.
//
// Synthesizable: the page map and the two halves of the memory are
// single port RAMs with a registered read.

module mie (
    input         clk,
    input         reset,

    input  [19:0] mb_addr_i,
    input         mb_bhen_i,
    input         mb_mrdc_i,
    input         mb_mwtc_i,
    input  [15:0] mb_data_i,
    output [15:0] mb_data_o,
    output        mb_data_oe,
    output        mb_xack_o,        // open collector: drive low when set
    output        irq,

`ifdef ie_rgmii
    // to an RGMII PHY (10 and 100 Mbit)
    input         gclk,             // see i82586_rgmii.v
    output        rgmii_txc,
    output [3:0]  rgmii_txd,
    output        rgmii_tx_ctl,
    input         rgmii_rxc,
    input  [3:0]  rgmii_rxd,
    input         rgmii_rx_ctl,
    output        phy_link,         // what the PHY reports
    output        phy_speed100,
    output        phy_speed1000,
    output        phy_fdx
`else
`ifdef ie_rmii
    // to an RMII PHY
    input         ref_clk,          // 50 MHz
    output [1:0]  rmii_txd,
    output        rmii_tx_en,
    input  [1:0]  rmii_rxd,
    input         rmii_crs_dv,
    input         rmii_rx_er,
    input         speed100,
    input         fdx
`else
`ifdef ie_mii
    // to an MII PHY
    input         mii_tx_clk,
    output [3:0]  mii_txd,
    output        mii_tx_en,
    input         mii_rx_clk,
    input  [3:0]  mii_rxd,
    input         mii_rx_dv,
    input         mii_rx_er,
    input         mii_crs,
    input         mii_col,
    input         fdx               // the link is full duplex
`else
    // to the encoder or PHY
    input         txc,
    output        txd,
    output        rts_n,            // sending
    input         rxc,
    input         rxd,
    input         crs_n,
    input         cdt_n
`endif
`endif
`endif
);
    parameter [19:0] CSR_BASE = 20'h88000;
    parameter [3:0]  MEM_HI   = 4'ha;
    parameter        MEMBITS  = 18;                 // 256 KB
    parameter [47:0] ETHER    = 48'h0800_2001_06e0; // in the address PROM
    // 1: with "no loopback" off the chip hears itself, which puts a
    //    multiplexer in front of its receive clock.  Fine in simulation.
    // 0: it then hears nothing (and still sends nothing).  For an FPGA:
    //    no logic in a clock path.
    parameter        LOOP_MUX = 1;

    localparam [2:0] B_IDLE = 3'd0, B_C1 = 3'd1, B_C2 = 3'd2, B_M1 = 3'd3,
                     B_M2 = 3'd4, B_R1 = 3'd5;

    reg  [2:0]  b;
    reg         s_cmd_s, s_ack, s_rd;
    reg  [15:0] s_rdata;
    reg         c_reset, c_noloop, c_ca, c_ie, c_pie, c_p2;

    // ---------------- the chip ----------------
    wire        hold, m_rd, m_wr, chip_irq;
    wire [23:0] m_addr;
    wire [1:0]  m_be;
    wire [15:0] m_wdata;
    wire [15:0] m_rdata;
    wire        m_ack;
    wire        loop = ~c_noloop;
    wire        lmux = loop & (LOOP_MUX != 0);

`ifdef ie_rgmii
    wire [3:0]  txd_c;
    wire        txen_c;

    // "no loopback" off: nothing is sent and nothing heard
    i82586_rgmii chip (
        .clk(clk), .reset(reset | c_reset), .ca(c_ca), .irq(chip_irq),
        .hold(hold), .hlda(hold),
        .m_addr(m_addr), .m_rd(m_rd), .m_wr(m_wr), .m_be(m_be),
        .m_wdata(m_wdata), .m_rdata(m_rdata), .m_ack(m_ack),
        .gclk(gclk), .rgmii_txc(rgmii_txc), .rgmii_txd(txd_c),
        .rgmii_tx_ctl(txen_c),
        .rgmii_rxc(rgmii_rxc), .rgmii_rxd(rgmii_rxd),
        .rgmii_rx_ctl(rgmii_rx_ctl & ~loop),
        .link(phy_link), .speed100(phy_speed100),
        .speed1000(phy_speed1000), .fdx(phy_fdx));

    assign rgmii_txd    = txd_c;
    assign rgmii_tx_ctl = txen_c & ~loop;
`else
`ifdef ie_rmii
    wire [1:0]  txd_c;
    wire        txen_c;

    // one clock for both directions, so loopback needs no clock switch
    i82586_rmii chip (
        .clk(clk), .reset(reset | c_reset), .ca(c_ca), .irq(chip_irq),
        .hold(hold), .hlda(hold),
        .m_addr(m_addr), .m_rd(m_rd), .m_wr(m_wr), .m_be(m_be),
        .m_wdata(m_wdata), .m_rdata(m_rdata), .m_ack(m_ack),
        .ref_clk(ref_clk), .rmii_txd(txd_c), .rmii_tx_en(txen_c),
        .rmii_rxd(loop ? txd_c : rmii_rxd),
        .rmii_crs_dv(loop ? txen_c : rmii_crs_dv),
        .rmii_rx_er(rmii_rx_er & ~loop),
        .speed100(speed100), .fdx(fdx));

    assign rmii_txd   = txd_c;
    assign rmii_tx_en = txen_c & ~loop;
`else
`ifdef ie_mii
    wire [3:0]  txd_c;
    wire        txen_c;

    i82586_mii chip (
        .clk(clk), .reset(reset | c_reset), .ca(c_ca), .irq(chip_irq),
        .hold(hold), .hlda(hold),
        .m_addr(m_addr), .m_rd(m_rd), .m_wr(m_wr), .m_be(m_be),
        .m_wdata(m_wdata), .m_rdata(m_rdata), .m_ack(m_ack),
        .mii_tx_clk(mii_tx_clk), .mii_txd(txd_c), .mii_tx_en(txen_c),
        .mii_rx_clk(lmux ? mii_tx_clk : mii_rx_clk),
        .mii_rxd(lmux ? txd_c : mii_rxd),
        .mii_rx_dv(lmux ? txen_c : mii_rx_dv & ~loop),
        .mii_rx_er(mii_rx_er & ~loop),
        .mii_crs(loop ? txen_c : mii_crs),
        .mii_col(mii_col & ~loop),
        .fdx(fdx));

    assign mii_txd   = txd_c;
    assign mii_tx_en = loop ? 1'b0 : txen_c;
`else
    wire        txd_c, rts_c;

    i82586 chip (
        .clk(clk), .reset(reset | c_reset), .ca(c_ca), .irq(chip_irq),
        .hold(hold), .hlda(hold),
        .m_addr(m_addr), .m_rd(m_rd), .m_wr(m_wr), .m_be(m_be),
        .m_wdata(m_wdata), .m_rdata(m_rdata), .m_ack(m_ack),
        .txc(txc), .txd(txd_c), .rts_n(rts_c), .cts_n(1'b0),
        .rxc(lmux ? txc : rxc),
        .rxd(lmux ? txd_c : rxd),
        .crs_n(lmux ? rts_c : crs_n | loop),
        .cdt_n(cdt_n | loop));

    assign txd   = txd_c;
    assign rts_n = loop ? 1'b1 : rts_c;
`endif
`endif
`endif
    assign irq   = c_ie & chip_irq;

    // ---------------- Multibus decode ----------------
    wire        s_cmd   = mb_mrdc_i | mb_mwtc_i;
    wire        sel_reg = (mb_addr_i[19:12] == CSR_BASE[19:12]);
    wire [19:0] m_off   = mb_addr_i - {MEM_HI, 16'h0000};
    wire        sel_mem = (mb_addr_i[19:16] >= MEM_HI) &
                          (m_off[19:MEMBITS] == 0);
    wire        acc     = s_cmd_s & s_cmd & (sel_reg | sel_mem) & ~s_ack;
    wire        a_word  = mb_bhen_i;
    // a byte at an even 68000 address (D15-8) is an odd Multibus byte
    wire        a_hi    = a_word | mb_addr_i[0];
    wire        a_lo    = a_word | ~mb_addr_i[0];
    wire [15:0] wv      = a_word ? mb_data_i : {mb_data_i[7:0], mb_data_i[7:0]};
    wire        r_pg    = sel_reg & ~mb_addr_i[11];             // the map
    wire        r_prom  = sel_reg & (mb_addr_i[11:6] == 6'b100000);
    wire        r_csr   = sel_reg & (mb_addr_i[11:1] == 11'h420);

    assign mb_xack_o  = s_ack & s_cmd;
    assign mb_data_oe = s_ack & s_rd & mb_mrdc_i;
    assign mb_data_o  = s_rdata;

    // ---------------- page map ----------------
    reg  [15:0] pgmap [0:1023];
    reg  [15:0] pg_q;
    wire        chip_req = m_rd | m_wr;
    wire [9:0]  pg_a  = (b == B_R1) ? mb_addr_i[10:1] :
                        chip_req    ? m_addr[19:10] :
                        r_pg        ? mb_addr_i[10:1] :
                                      {2'b00, m_off[17:10]};
    wire        pg_we = (b == B_R1) & mb_mwtc_i;
    wire [15:0] pg_wd = {a_hi ? wv[15:8] : pg_q[15:8],
                         a_lo ? wv[7:0] : pg_q[7:0]};

    always @(posedge clk) begin
        if (pg_we)
            pgmap[pg_a] <= pg_wd;
        pg_q <= pgmap[pg_a];
    end

    // ---------------- memory ----------------
    // even and odd bytes, in the chip's byte order
    reg  [7:0]  ram_e [0:(1 << (MEMBITS - 1)) - 1];
    reg  [7:0]  ram_o [0:(1 << (MEMBITS - 1)) - 1];
    reg  [7:0]  q_e, q_o;

    wire        swab  = pg_q[15];
    wire        mb_op = (b == B_M1);
    wire [MEMBITS-2:0] ra = {pg_q[MEMBITS-11:0],
                             mb_op ? m_off[9:1] : m_addr[9:1]};
    // which Multibus byte lands on the even and on the odd memory byte
    wire        mb_e  = swab ? a_hi : a_lo;
    wire        mb_o  = swab ? a_lo : a_hi;
    wire        we_e  = mb_op ? (mb_mwtc_i & mb_e) :
                        (b == B_C1) & m_wr & m_be[0];
    wire        we_o  = mb_op ? (mb_mwtc_i & mb_o) :
                        (b == B_C1) & m_wr & m_be[1];
    wire [7:0]  wd_e  = mb_op ? (swab ? wv[15:8] : wv[7:0]) : m_wdata[7:0];
    wire [7:0]  wd_o  = mb_op ? (swab ? wv[7:0] : wv[15:8]) : m_wdata[15:8];

    always @(posedge clk) begin
        if (we_e) ram_e[ra] <= wd_e;
        if (we_o) ram_o[ra] <= wd_o;
        q_e <= ram_e[ra];
        q_o <= ram_o[ra];
    end

    reg         swab_r;
    wire [15:0] mem_rv = swab_r ? {q_e, q_o} : {q_o, q_e};

    // the chip's cycle ends in C2
    assign m_rdata = {q_o, q_e};
    assign m_ack   = (b == B_C2);

`ifdef IE_TRACE
    // every memory cycle of the chip
    always @(posedge clk)
        if (m_ack)
            $display("ie: %s %06x be=%b %04x", m_wr ? "wr" : "rd", m_addr,
                     m_be, m_wr ? m_wdata : m_rdata);
`endif

    // ---------------- registers ----------------
    wire [4:0]  prom_n = mb_addr_i[5:1];
    wire [7:0]  prom_b = (prom_n == 5'd0) ? ETHER[47:40] :
                         (prom_n == 5'd1) ? ETHER[39:32] :
                         (prom_n == 5'd2) ? ETHER[31:24] :
                         (prom_n == 5'd3) ? ETHER[23:16] :
                         (prom_n == 5'd4) ? ETHER[15:8] :
                         (prom_n == 5'd5) ? ETHER[7:0] : 8'h00;
    wire [15:0] csr = {c_reset, c_noloop, c_ca, c_ie, c_pie, 2'b00, chip_irq,
                       2'b00, c_p2, 1'b1, MEM_HI};
    wire [15:0] reg_rv = r_prom ? {8'h00, prom_b} :
                         r_csr  ? csr : 16'h0000;

    // a word, or the byte asked for in the low half
    function [15:0] pick;
        input [15:0] v;
        input        word;
        input        odd;
        pick = word ? v : odd ? {8'h00, v[15:8]} : {8'h00, v[7:0]};
    endfunction

    always @(posedge clk)
        if (reset) begin
            b <= B_IDLE; s_cmd_s <= 1'b0; s_ack <= 1'b0; s_rd <= 1'b0;
            c_reset <= 1'b0; c_noloop <= 1'b0; c_ca <= 1'b0; c_ie <= 1'b0;
            c_pie <= 1'b0; c_p2 <= 1'b0;
        end
        else begin
            s_cmd_s <= s_cmd;
            if (!s_cmd)
                s_ack <= 1'b0;

            case (b)
            // the page map is read at the end of this clock; the chip
            // goes first
            B_IDLE:
                if (chip_req)
                    b <= B_C1;
                else if (acc) begin
                    s_rd <= mb_mrdc_i;
                    if (sel_mem)
                        b <= B_M1;
                    else if (r_pg)
                        b <= B_R1;
                    else begin
                        s_rdata <= pick(reg_rv, a_word, mb_addr_i[0]);
                        if (r_csr && mb_mwtc_i) begin
                            if (a_hi) begin
                                c_reset <= wv[15];
                                c_noloop <= wv[14];
                                c_ca <= wv[13];
                                c_ie <= wv[12];
                                c_pie <= wv[11];
                            end
                            if (a_lo)
                                c_p2 <= wv[5];
                        end
                        s_ack <= 1'b1;
                    end
                end

            // the chip: memory at the end of C1, answer in C2
            B_C1: b <= B_C2;
            B_C2: b <= B_IDLE;

            // the processor in the memory
            B_M1: begin swab_r <= swab; b <= B_M2; end
            B_M2: begin
                s_rdata <= pick(mem_rv, a_word, mb_addr_i[0]);
                s_ack <= 1'b1;
                b <= B_IDLE;
            end

            // the processor in the page map
            B_R1: begin
                s_rdata <= pick(pg_q, a_word, mb_addr_i[0]);
                s_ack <= 1'b1;
                b <= B_IDLE;
            end

            default: b <= B_IDLE;
            endcase
        end
endmodule
