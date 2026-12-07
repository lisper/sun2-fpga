// mdio_setup.v - get an Ethernet PHY into a known state over MDIO
//
// After reset: hold the PHY's reset, let it wake up, look for it (the
// first address whose register 2 is not ffff or 0000), make it offer
// only what ADV says (10 Mbit half and full duplex unless changed) and
// start auto-negotiation again.  Then read the status register for
// ever and report:
//
//   link       the link is up
//   fdx        the common mode is full duplex
//   speed100   ... and 100 Mbit
//
// Written for the RTL8201F on the Tang Primer 20K Dock, but uses only
// the registers every PHY has (0, 1, 2, 4, 5; 9 with GIGABIT, for the
// RTL8211F on the Tang Mega 138K).  clk can be anything;
// DIV sets MDC to clk / (2 * DIV), which has to stay under 2.5 MHz.

module mdio_setup (
    input            clk,
    input            reset,
    output reg       phy_rst_n,
    output reg       mdc,
    output           mdio_o,
    output           mdio_oe,
    input            mdio_i,
    output reg       found,
    output reg [4:0] phy_addr,
    output reg       link,
    output reg       fdx,
    output reg       speed100
);
    parameter        DIV      = 16;         // 27 MHz / 32 = 0.84 MHz
    parameter        RST_BITS = 20;         // reset and wake up: 2**RST_BITS
                                            // MDC periods each
    parameter [15:0] ADV      = 16'h0061;   // register 4: 10 Mbit only
    parameter        GIGABIT  = 0;          // a gigabit PHY: write 0 to
                                            // register 9 so that it does
                                            // not offer 1000 Mbit

    localparam [3:0] S_RST = 4'd0, S_WAKE = 4'd1, S_FIND = 4'd2,
                     S_ADV = 4'd3, S_RESTART = 4'd4, S_STAT = 4'd5,
                     S_LPA = 4'd6, S_NEXT = 4'd7, S_GIG = 4'd8;

    reg [7:0]  div;
    reg [3:0]  s;
    reg [RST_BITS:0] wait_n;
    reg [6:0]  bitn;                // place in the 64 bit frame
    reg        busy, wr;
    reg [4:0]  regn;
    reg [15:0] wdata, rdata, lpa;
    reg        o, oe;

    assign mdio_o  = o;
    assign mdio_oe = oe;

    // the 32 bits after the preamble
    wire [31:0] frame = {2'b01, wr ? 2'b01 : 2'b10, phy_addr, regn,
                         2'b10, wdata};
    wire        tick  = (div == DIV - 1);

    always @(posedge clk)
        if (reset) begin
            div <= 8'd0; mdc <= 1'b0; s <= S_RST; wait_n <= 0;
            bitn <= 7'd0; busy <= 1'b0; wr <= 1'b0; regn <= 5'd0;
            wdata <= 16'd0; rdata <= 16'd0; lpa <= 16'd0;
            o <= 1'b1; oe <= 1'b0; phy_rst_n <= 1'b0;
            found <= 1'b0; phy_addr <= 5'd0; link <= 1'b0; fdx <= 1'b0;
            speed100 <= 1'b0;
        end
        else begin
            div <= tick ? 8'd0 : div + 8'd1;
            if (tick)
                mdc <= ~mdc;

            // one frame: the data line changes when MDC falls, and is
            // read just before MDC rises
            if (tick && mdc && busy) begin
                if (bitn == 7'd64) begin
                    busy <= 1'b0;
                    oe <= 1'b0;
                end
                else begin
                    if (bitn < 7'd32) begin
                        o <= 1'b1; oe <= 1'b1;
                    end
                    else begin
                        o <= frame[5'd31 - bitn[4:0]];
                        // a read lets go for the turnaround and the data
                        oe <= wr | (bitn < 7'd46);
                    end
                    bitn <= bitn + 7'd1;
                end
            end
            if (tick && !mdc && busy && !wr && bitn > 7'd48)
                rdata <= {rdata[14:0], mdio_i};

            if (tick && mdc && !busy)
                case (s)
                S_RST: begin
                    phy_rst_n <= 1'b0;
                    wait_n <= wait_n + 1'b1;
                    if (wait_n[RST_BITS]) begin wait_n <= 0; s <= S_WAKE; end
                end
                S_WAKE: begin
                    phy_rst_n <= 1'b1;
                    wait_n <= wait_n + 1'b1;
                    if (wait_n[RST_BITS]) begin
                        wait_n <= 0;
                        regn <= 5'd2; wr <= 1'b0; bitn <= 7'd0; busy <= 1'b1;
                        s <= S_FIND;
                    end
                end
                // register 2 of phy_addr has been read
                S_FIND:
                    if (rdata != 16'hffff && rdata != 16'h0000) begin
                        found <= 1'b1;
                        regn <= 5'd4; wdata <= ADV; wr <= 1'b1;
                        bitn <= 7'd0; busy <= 1'b1;
                        s <= S_ADV;
                    end
                    else begin
                        phy_addr <= phy_addr + 5'd1;
                        bitn <= 7'd0; busy <= 1'b1;
                    end
                S_ADV:
                    if (GIGABIT != 0) begin
                        regn <= 5'd9; wdata <= 16'h0000; wr <= 1'b1;
                        bitn <= 7'd0; busy <= 1'b1;
                        s <= S_GIG;
                    end
                    else begin
                        regn <= 5'd0; wdata <= 16'h1200; wr <= 1'b1;
                        bitn <= 7'd0; busy <= 1'b1;
                        s <= S_RESTART;
                    end
                S_GIG: begin
                    regn <= 5'd0; wdata <= 16'h1200; wr <= 1'b1;
                    bitn <= 7'd0; busy <= 1'b1;
                    s <= S_RESTART;
                end
                S_RESTART, S_NEXT: begin
                    regn <= 5'd1; wr <= 1'b0; bitn <= 7'd0; busy <= 1'b1;
                    s <= S_STAT;
                end
                S_STAT: begin
                    // link up and negotiation complete
                    link <= rdata[2] & rdata[5];
                    regn <= 5'd5; wr <= 1'b0; bitn <= 7'd0; busy <= 1'b1;
                    s <= S_LPA;
                end
                S_LPA: begin
                    lpa <= rdata;
                    // the best of what both sides offer
                    speed100 <= |(rdata[8:7] & ADV[8:7]);
                    fdx <= (rdata[8] & ADV[8]) |
                           (~(rdata[7] & ADV[7]) & rdata[6] & ADV[6]);
                    s <= S_NEXT;
                end
                default: s <= S_RST;
                endcase
        end
endmodule
