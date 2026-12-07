// ie_selftest.v - a stand-in for the Sun and its "ie" driver
//
// Drives the Ethernet board (../i82586/mie.v) over its Multibus pins
// the way the driver does, so that the board, the MAC and the PHY can
// be tried on a development board with nothing else around:
//
//   - resets the chip, fills the page map (64 pages, swab on)
//   - builds SCP, ISCP, SCB, a configure and an address setup command,
//     one receive frame descriptor with one 1536 byte buffer, one
//     transmit command with one buffer
//   - channel attention, waits for the chip, runs the two commands,
//     starts the receive unit
//   - then for every frame received: an ARP request for IP gets an
//     ARP reply, an ICMP echo request to IP gets an echo reply (the
//     packet copied with the addresses swapped, the type changed and
//     the checksum corrected); the receive unit is started again
//
// One frame at a time: what arrives while a frame is being looked at
// is lost (the chip counts it).  Only word accesses, and only what the
// chip is known to do under SunOS.
//
// Chip addresses (the window shows them 1:1):
//   0000 ISCP   0010 SCB   0030 configure   0050 address setup
//   0060 transmit command  0070 its buffer descriptor
//   0080 receive frame descriptor   00a0 its buffer descriptor
//   03f6 SCP    0800 receive buffer   1000 transmit buffer

module ie_selftest (
    input             clk,
    input             reset,

    output reg [19:0] mb_addr,
    output            mb_bhen,
    output reg        mb_mrdc,
    output reg        mb_mwtc,
    output reg [15:0] mb_wdata,
    input      [15:0] mb_rdata,
    input             mb_xack,

    output reg        ready,            // the receive unit has been started
    output reg        ev_rx,            // one clock: a good frame came in
    output reg        ev_arp,           // ... an ARP reply went out
    output reg        ev_ping           // ... an echo reply went out
);
    parameter [47:0] MAC = 48'h02608c_533201;
    parameter [31:0] IP  = {8'd192, 8'd168, 8'd1, 8'd86};
    parameter [19:0] CSR = 20'h88000;
    parameter [19:0] MEM = 20'ha0000;

    assign mb_bhen = 1'b1;

    // ---------------- the script ----------------
    // {op, address, data}.  M() is a chip address in the window; the
    // chip's words are little endian and the window (swab) keeps byte
    // addresses, so a chip word goes over with its bytes swapped: S().
    localparam [1:0] OP_W = 2'd0,       // write
                     OP_CA = 2'd1,      // channel attention
                     OP_CMD0 = 2'd2,    // wait until the SCB command is 0
                     OP_STAT = 2'd3;    // wait for SCB status bits (data)

    function [15:0] S; input [15:0] v; S = {v[7:0], v[15:8]}; endfunction

    localparam [5:0] NSCRIPT = 6'd48;
    reg [5:0]  pc;
    reg [37:0] sw;
    always @(*)
        case (pc)
        // reset the chip; the SCP's page
        6'd0:  sw = {OP_W, CSR + 20'h840, 16'h8000};
        6'd1:  sw = {OP_W, CSR + 20'h840, 16'h0000};
        6'd2:  sw = {OP_W, CSR + 20'h7fe, 16'h8000};
        // SCP: 16 bit bus, ISCP at 0
        6'd3:  sw = {OP_W, MEM + 20'h3f6, S(16'h0000)};
        6'd4:  sw = {OP_W, MEM + 20'h3fc, S(16'h0000)};
        6'd5:  sw = {OP_W, MEM + 20'h3fe, S(16'h0000)};
        // ISCP: busy, SCB at 0010, base 0
        6'd6:  sw = {OP_W, MEM + 20'h000, S(16'h0001)};
        6'd7:  sw = {OP_W, MEM + 20'h002, S(16'h0010)};
        6'd8:  sw = {OP_W, MEM + 20'h004, S(16'h0000)};
        6'd9:  sw = {OP_W, MEM + 20'h006, S(16'h0000)};
        // SCB
        6'd10: sw = {OP_W, MEM + 20'h010, S(16'h0000)};
        6'd11: sw = {OP_W, MEM + 20'h012, S(16'h0000)};
        6'd12: sw = {OP_W, MEM + 20'h014, S(16'h0030)};
        6'd13: sw = {OP_W, MEM + 20'h016, S(16'h0080)};
        // configure, as SunOS does; then the address, end of list
        6'd14: sw = {OP_W, MEM + 20'h030, S(16'h0000)};
        6'd15: sw = {OP_W, MEM + 20'h032, S(16'h0002)};
        6'd16: sw = {OP_W, MEM + 20'h034, S(16'h0050)};
        6'd17: sw = {OP_W, MEM + 20'h036, S(16'h080c)};
        6'd18: sw = {OP_W, MEM + 20'h038, S(16'h2600)};
        6'd19: sw = {OP_W, MEM + 20'h03a, S(16'h6000)};
        6'd20: sw = {OP_W, MEM + 20'h03c, S(16'hf200)};
        6'd21: sw = {OP_W, MEM + 20'h03e, S(16'h0000)};
        6'd22: sw = {OP_W, MEM + 20'h040, S(16'h0040)};
        6'd23: sw = {OP_W, MEM + 20'h050, S(16'h0000)};
        6'd24: sw = {OP_W, MEM + 20'h052, S(16'h8001)};
        6'd25: sw = {OP_W, MEM + 20'h054, S(16'hffff)};
        6'd26: sw = {OP_W, MEM + 20'h056, MAC[47:32]};
        6'd27: sw = {OP_W, MEM + 20'h058, MAC[31:16]};
        6'd28: sw = {OP_W, MEM + 20'h05a, MAC[15:0]};
        // transmit command and its buffer descriptor
        6'd29: sw = {OP_W, MEM + 20'h062, S(16'h8004)};
        6'd30: sw = {OP_W, MEM + 20'h064, S(16'hffff)};
        6'd31: sw = {OP_W, MEM + 20'h066, S(16'h0070)};
        6'd32: sw = {OP_W, MEM + 20'h072, S(16'hffff)};
        6'd33: sw = {OP_W, MEM + 20'h074, S(16'h1000)};
        6'd34: sw = {OP_W, MEM + 20'h076, S(16'h0000)};
        // receive frame descriptor (the only one) and its buffer
        6'd35: sw = {OP_W, MEM + 20'h080, S(16'h0000)};
        6'd36: sw = {OP_W, MEM + 20'h082, S(16'h8000)};
        6'd37: sw = {OP_W, MEM + 20'h084, S(16'hffff)};
        6'd38: sw = {OP_W, MEM + 20'h086, S(16'h00a0)};
        6'd39: sw = {OP_W, MEM + 20'h0a0, S(16'h0000)};
        6'd40: sw = {OP_W, MEM + 20'h0a2, S(16'hffff)};
        6'd41: sw = {OP_W, MEM + 20'h0a4, S(16'h0800)};
        6'd42: sw = {OP_W, MEM + 20'h0a6, S(16'h0000)};
        6'd43: sw = {OP_W, MEM + 20'h0a8, S(16'h8600)};
        // wake the chip: it sets CX and CNA
        6'd44: sw = {OP_CA, 20'd0, 16'd0};
        6'd45: sw = {OP_STAT, 20'd0, 16'h2000};
        // acknowledge and run the command list
        6'd46: sw = {OP_W, MEM + 20'h012, S(16'ha100)};
        6'd47: sw = {OP_CA, 20'd0, 16'd0};
        default: sw = {OP_CMD0, 20'd0, 16'd0};
        endcase

    // ---------------- states ----------------
    localparam [5:0] X_PGMAP = 6'd0, X_SCRIPT = 6'd1, X_CA2 = 6'd2,
                     X_POLL = 6'd3, X_POLLR = 6'd4, X_CUDONE = 6'd5,
                     X_CUACK = 6'd6, X_CUACK2 = 6'd7, X_RUGO = 6'd8,
                     X_RUGO2 = 6'd9, X_RUGO3 = 6'd10, X_RUGO4 = 6'd11,
                     X_RUGO5 = 6'd12, X_RUGO6 = 6'd13,
                     X_IDLE = 6'd14, X_IDLE2 = 6'd15, X_ACK = 6'd16,
                     X_ACK2 = 6'd17, X_ACK3 = 6'd18, X_RFD = 6'd19,
                     X_RFD2 = 6'd20, X_TYPE = 6'd21, X_CNT = 6'd22,
                     X_A1 = 6'd23, X_A2 = 6'd24, X_A3 = 6'd25,
                     X_I1 = 6'd26, X_I2 = 6'd27, X_I3 = 6'd28,
                     X_I4 = 6'd29, X_HDR = 6'd30, X_HDR2 = 6'd31,
                     X_COPY = 6'd32, X_COPY2 = 6'd33, X_TBD = 6'd34,
                     X_TCB = 6'd35, X_GO = 6'd36, X_GO2 = 6'd37,
                     X_GO3 = 6'd38, X_GO4 = 6'd39, X_SENT = 6'd40,
                     X_SENT2 = 6'd41, X_SENT3 = 6'd42, X_I5 = 6'd43,
                     X_CA1 = 6'd44;

    reg [5:0]  x, x_ret;
    reg [6:0]  pg;
    reg        a_req, a_wr, a_ph;
    reg [15:0] a_d;
    reg [1:0]  m;
    reg        isarp;
    reg [15:0] etype, stat;
    reg [10:0] n, i;
    reg [2:0]  h;

    task rd; input [19:0] a;
        begin a_req <= 1'b1; a_wr <= 1'b0; mb_addr <= a; end
    endtask
    task wr; input [19:0] a; input [15:0] d;
        begin a_req <= 1'b1; a_wr <= 1'b1; mb_addr <= a; mb_wdata <= d; end
    endtask

    // where word i of the reply comes from, and what it becomes
    wire [10:0] src_i = isarp ? ((i >= 11'd18 && i < 11'd28) ? i - 11'd10 : i) :
                        (i == 11'd12 || i == 11'd14) ? i + 11'd4 :
                        (i == 11'd16 || i == 11'd18) ? i - 11'd4 : i;
    wire [16:0] csum  = {1'b0, a_d} + 17'h00800;
    reg  [15:0] out_w;
    always @(*)
        if (isarp)
            case (i)
            11'd6:   out_w = 16'h0002;
            11'd8:   out_w = MAC[47:32];
            11'd10:  out_w = MAC[31:16];
            11'd12:  out_w = MAC[15:0];
            11'd14:  out_w = IP[31:16];
            11'd16:  out_w = IP[15:0];
            default: out_w = (i >= 11'd28) ? 16'h0000 : a_d;
            endcase
        else
            case (i)
            11'd20:  out_w = {8'h00, a_d[7:0]};
            11'd22:  out_w = csum[15:0] + {15'd0, csum[16]};
            default: out_w = a_d;
            endcase

    always @(posedge clk)
        if (reset) begin
            x <= X_PGMAP; pc <= 6'd0; pg <= 7'd0; a_req <= 1'b0;
            a_wr <= 1'b0; a_ph <= 1'b0; m <= 2'd0;
            mb_mrdc <= 1'b0; mb_mwtc <= 1'b0; mb_addr <= 20'd0;
            mb_wdata <= 16'd0;
            ready <= 1'b0; ev_rx <= 1'b0; ev_arp <= 1'b0; ev_ping <= 1'b0;
        end
        else begin
            ev_rx <= 1'b0; ev_arp <= 1'b0; ev_ping <= 1'b0;

            // ---- one Multibus cycle: address, command until XACK,
            // command off until XACK has gone
            if (a_req)
                case (m)
                2'd0: begin
                    if (a_wr) mb_mwtc <= 1'b1; else mb_mrdc <= 1'b1;
                    m <= 2'd1;
                end
                2'd1:
                    if (mb_xack) begin
                        a_d <= mb_rdata;
                        mb_mwtc <= 1'b0; mb_mrdc <= 1'b0;
                        m <= 2'd2;
                    end
                default:
                    if (!mb_xack) begin
                        a_req <= 1'b0;
                        m <= 2'd0;
                    end
                endcase
            else case (x)
            X_PGMAP: begin
                wr(CSR + {12'd0, pg, 1'b0}, {9'h100, pg});
                pg <= pg + 7'd1;
                if (pg == 7'd63)
                    x <= X_SCRIPT;
            end

            X_SCRIPT:
                if (pc == NSCRIPT)
                    x <= X_CUDONE;
                else case (sw[37:36])
                OP_W: begin wr(sw[35:16], sw[15:0]); pc <= pc + 6'd1; end
                OP_CA: begin x_ret <= X_SCRIPT; pc <= pc + 6'd1; x <= X_CA1; end
                default: begin
                    stat <= sw[15:0];
                    pc <= pc + 6'd1;
                    x <= X_POLL;
                end
                endcase
            // channel attention: the bit on and off again (and no
            // loopback)
            X_CA1: begin wr(CSR + 20'h840, 16'h6000); x <= X_CA2; end
            X_CA2: begin wr(CSR + 20'h840, 16'h4000); x <= x_ret; end
            // wait for SCB status bits
            X_POLL: begin rd(MEM + 20'h010); x <= X_POLLR; end
            X_POLLR: x <= ((S(a_d) & stat) == stat) ? X_SCRIPT : X_POLL;

            // the command list has been started: wait until the chip
            // has taken the command and both commands are done
            X_CUDONE: begin rd(MEM + 20'h050); x <= X_CUACK; end
            X_CUACK:
                if (a_d[7]) begin               // the C bit, bytes swapped
                    wr(MEM + 20'h012, S(16'ha000));
                    x_ret <= X_CUACK2;
                    x <= X_CA1;
                end
                else
                    x <= X_CUDONE;
            X_CUACK2: begin rd(MEM + 20'h012); x <= X_RUGO; end

            // ---- start the receive unit (again): wait for the last
            // command to be taken, clear the descriptors, start
            X_RUGO:
                if (a_d != 16'h0000) begin
                    rd(MEM + 20'h012);
                end
                else begin
                    wr(MEM + 20'h080, 16'h0000);
                    x <= X_RUGO2;
                end
            X_RUGO2: begin wr(MEM + 20'h086, S(16'h00a0)); x <= X_RUGO3; end
            X_RUGO3: begin wr(MEM + 20'h0a0, 16'h0000); x <= X_RUGO4; end
            X_RUGO4: begin wr(MEM + 20'h016, S(16'h0080)); x <= X_RUGO5; end
            X_RUGO5: begin
                wr(MEM + 20'h012, S(16'h0010));
                x_ret <= X_RUGO6;
                x <= X_CA1;
            end
            X_RUGO6: begin ready <= 1'b1; x <= X_IDLE; end

            // ---- wait for a frame
            X_IDLE: begin rd(MEM + 20'h010); x <= X_IDLE2; end
            X_IDLE2:
                // FR or RNR (the status word's high byte is a_d[7:0])
                if (a_d[6] | a_d[4]) begin
                    stat <= S(a_d);
                    x <= X_ACK;
                end
                else
                    x <= X_IDLE;
            X_ACK: begin rd(MEM + 20'h012); x <= X_ACK2; end
            X_ACK2:
                if (a_d != 16'h0000)
                    x <= X_ACK;
                else begin
                    wr(MEM + 20'h012, S({stat[15:12], 12'h000}));
                    x_ret <= X_ACK3;
                    x <= X_CA1;
                end
            X_ACK3: begin rd(MEM + 20'h012); x <= X_RFD; end
            X_RFD:
                if (a_d != 16'h0000)
                    rd(MEM + 20'h012);
                else begin
                    rd(MEM + 20'h080);
                    x <= X_RFD2;
                end
            X_RFD2:
                // done and ok?
                if (a_d[7] & a_d[5]) begin
                    ev_rx <= 1'b1;
                    rd(MEM + 20'h080 + 20'd20);         // the type field
                    x <= X_TYPE;
                end
                else begin
                    a_d <= 16'h0000;
                    x <= X_RUGO;
                end
            X_TYPE: begin etype <= a_d; rd(MEM + 20'h0a0); x <= X_CNT; end
            X_CNT: begin
                n <= {a_d[2:0], a_d[15:8]};
                if (etype == 16'h0806) begin
                    rd(MEM + 20'h800 + 20'd6);          // operation
                    x <= X_A1;
                end
                else if (etype == 16'h0800) begin
                    rd(MEM + 20'h800 + 20'd8);          // TTL, protocol
                    x <= X_I1;
                end
                else begin
                    a_d <= 16'h0000;
                    x <= X_RUGO;
                end
            end
            // ARP: a request for our address?
            X_A1:
                if (a_d == 16'h0001) begin rd(MEM + 20'h800 + 20'd24); x <= X_A2; end
                else begin a_d <= 16'h0000; x <= X_RUGO; end
            X_A2:
                if (a_d == IP[31:16]) begin rd(MEM + 20'h800 + 20'd26); x <= X_A3; end
                else begin a_d <= 16'h0000; x <= X_RUGO; end
            X_A3:
                if (a_d == IP[15:0]) begin isarp <= 1'b1; n <= 11'd46; x <= X_HDR; end
                else begin a_d <= 16'h0000; x <= X_RUGO; end
            // IP: ICMP echo request to our address, no IP options?
            X_I1:
                if (a_d[7:0] == 8'd1) begin rd(MEM + 20'h800 + 20'd0); x <= X_I2; end
                else begin a_d <= 16'h0000; x <= X_RUGO; end
            X_I2:
                if (a_d[15:8] == 8'h45) begin rd(MEM + 20'h800 + 20'd16); x <= X_I3; end
                else begin a_d <= 16'h0000; x <= X_RUGO; end
            X_I3:
                if (a_d == IP[31:16]) begin rd(MEM + 20'h800 + 20'd18); x <= X_I4; end
                else begin a_d <= 16'h0000; x <= X_RUGO; end
            X_I4:
                if (a_d == IP[15:0]) begin rd(MEM + 20'h800 + 20'd20); x <= X_I5; end
                else begin a_d <= 16'h0000; x <= X_RUGO; end
            X_I5:
                if (a_d[15:8] == 8'd8) begin isarp <= 1'b0; x <= X_HDR; end
                else begin a_d <= 16'h0000; x <= X_RUGO; end

            // ---- the reply.  Its header: to the sender, same type
            // (source address and type of the frame are at 14..21 of
            // the descriptor, destination and type of ours at 8..15 of
            // the command)
            X_HDR: begin h <= 3'd0; i <= 11'd0; x <= X_HDR2; rd(MEM + 20'h080 + 20'd14); end
            X_HDR2: begin
                wr(MEM + 20'h060 + 20'd8 + {16'd0, h, 1'b0}, a_d);
                h <= h + 3'd1;
                x <= (h == 3'd3) ? X_COPY : X_TBD;
            end
            X_TBD: begin rd(MEM + 20'h080 + 20'd14 + {16'd0, h, 1'b0}); x <= X_HDR2; end
            // its data, a word at a time
            X_COPY:
                if (i >= n)
                    x <= X_TCB;
                else begin
                    rd(MEM + 20'h800 + {9'd0, src_i});
                    x <= X_COPY2;
                end
            X_COPY2: begin
                wr(MEM + 20'h1000 + {9'd0, i}, out_w);
                i <= i + 11'd2;
                x <= X_COPY;
            end
            X_TCB: begin wr(MEM + 20'h070, S({1'b1, 4'd0, n})); x <= X_GO; end
            X_GO: begin wr(MEM + 20'h060, 16'h0000); x <= X_GO2; end
            X_GO2: begin wr(MEM + 20'h014, S(16'h0060)); x <= X_GO3; end
            X_GO3: begin
                wr(MEM + 20'h012, S(16'h0100));
                x_ret <= X_GO4;
                x <= X_CA1;
            end
            // wait until it has been sent
            X_GO4: begin rd(MEM + 20'h060); x <= X_SENT; end
            X_SENT:
                if (a_d[7]) begin
                    if (isarp) ev_arp <= 1'b1; else ev_ping <= 1'b1;
                    rd(MEM + 20'h012);
                    x <= X_SENT2;
                end
                else
                    x <= X_GO4;
            X_SENT2:
                if (a_d != 16'h0000)
                    rd(MEM + 20'h012);
                else begin
                    wr(MEM + 20'h012, S(16'ha000));
                    x_ret <= X_SENT3;
                    x <= X_CA1;
                end
            X_SENT3: begin rd(MEM + 20'h012); x <= X_RUGO; end

            default: x <= X_PGMAP;
            endcase
        end
endmodule
