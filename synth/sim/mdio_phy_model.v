// mdio_phy_model.v - the management side of a PHY, for simulation
//
// Answers at address ADDR.  Registers 2 and 3 read as an RTL8201's
// identifier, 1 says link up and negotiation complete once register 0
// has been written, 5 says the other side offers everything; 0 and 4
// read back what was written.

module mdio_phy_model (
    input  mdc,
    inout  mdio
);
    parameter [4:0] ADDR = 5'd1;

    reg [5:0]  ones;
    reg [6:0]  n;
    reg        act, rd, mine, o, oe, started;
    reg [13:0] hdr;
    reg [15:0] d, r0, r4;
    wire       in = mdio;

    initial begin
        ones = 0; n = 0; act = 0; rd = 0; mine = 0; o = 1; oe = 0;
        started = 0; hdr = 0; d = 0; r0 = 16'h3100; r4 = 16'h01e1;
    end
    assign mdio = oe ? o : 1'bz;

    function [15:0] regval;
        input [4:0] r;
        case (r)
        5'd0: regval = r0 & 16'hfdff;
        5'd1: regval = started ? 16'h782d : 16'h7809;
        5'd2: regval = 16'h001c;
        5'd3: regval = 16'hc816;
        5'd4: regval = r4;
        5'd5: regval = 16'h45e1;
        default: regval = 16'h0000;
        endcase
    endfunction

    always @(posedge mdc) begin
        if (!act) begin
            oe <= 0;
            if (in)
                ones <= (ones == 6'd32) ? 6'd32 : ones + 6'd1;
            else begin
                // a 0 after the preamble: the start
                if (ones == 6'd32) begin
                    act <= 1;
                    n <= 0;
                end
                ones <= 0;
            end
        end
        else begin
            n <= n + 7'd1;
            if (n < 7'd13)
                hdr <= {hdr[12:0], in};
            // hdr after 13 bits: 1, op[1:0], phy[4:0], reg[4:0]
            if (n == 7'd13) begin
                rd <= (hdr[11:10] == 2'b10);
                mine <= (hdr[9:5] == ADDR);
                d <= regval(hdr[4:0]);
                if (hdr[11:10] == 2'b10 && hdr[9:5] == ADDR) begin
                    oe <= 1; o <= 0;            // turnaround
                end
            end
            // read: the 16 bits go out one clock ahead of where the
            // master takes them
            if (rd && mine && n >= 7'd14 && n < 7'd30) begin
                o <= d[15];
                d <= {d[14:0], 1'b0};
            end
            // write: they come in behind the two turnaround bits
            if (!rd && n >= 7'd15)
                d <= {d[14:0], in};
            if (n == 7'd30) begin
                oe <= 0;
                if (!rd && mine) begin
                    if (hdr[4:0] == 5'd0) begin r0 <= {d[14:0], in}; started <= 1; end
                    if (hdr[4:0] == 5'd4) r4 <= {d[14:0], in};
                end
                act <= 0;
                ones <= 0;
            end
        end
    end
endmodule
