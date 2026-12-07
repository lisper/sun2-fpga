// ooc_wrap.v - the Ethernet board with its pins folded into two shift
// registers, so that it can be placed and routed on any package for a
// resource and timing report ("make ooc").  Not a design to load.

module ooc_wrap (
    input  clk,
    input  mii_tx_clk,
    input  mii_rx_clk,
    input  sin,
    input  load,
    output sout
);
    reg [47:0] si;
    reg [23:0] so;
    wire [15:0] d_o;
    wire [3:0]  txd;
    wire        d_oe, xack, irq, tx_en;

    always @(posedge clk) begin
        si <= {si[46:0], sin};
        so <= load ? {d_o, txd, d_oe, xack, irq, tx_en} : {so[22:0], 1'b0};
    end
    assign sout = so[23];

    mie #(.MEMBITS(`MEMBITS), .LOOP_MUX(0)) ie (
        .clk(clk), .reset(si[0]),
        .mb_addr_i(si[20:1]), .mb_bhen_i(si[21]), .mb_mrdc_i(si[22]),
        .mb_mwtc_i(si[23]), .mb_data_i(si[39:24]),
        .mb_data_o(d_o), .mb_data_oe(d_oe), .mb_xack_o(xack), .irq(irq),
        .mii_tx_clk(mii_tx_clk), .mii_txd(txd), .mii_tx_en(tx_en),
        .mii_rx_clk(mii_rx_clk), .mii_rxd(si[43:40]), .mii_rx_dv(si[44]),
        .mii_rx_er(si[45]), .mii_crs(si[46]), .mii_col(si[47]),
        .fdx(1'b0));
endmodule
