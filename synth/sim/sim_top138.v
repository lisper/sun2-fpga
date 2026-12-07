// sim_top138.v - mega138k_ie.v with a PHY in front of it, for Verilator
// (sim_main.cpp is the other end of the cable).  base is 100 MHz: the
// board's 50 MHz and the wire's 10 MHz are made from it.

module sim_top (
    input        base,
    input        clk27,         // not used
    input        rst_n,
    output       sclk,
    output       w_txd,
    output       w_rts_n,
    input        w_rxd,
    input        w_crs_n,
    output [1:0] led,
    output       uart_tx
);
    reg        sys_clk = 0;
    reg  [3:0] d10 = 0;
    always @(posedge base) begin
        sys_clk <= ~sys_clk;
        d10 <= (d10 == 4'd9) ? 4'd0 : d10 + 4'd1;
    end
    assign sclk = (d10 >= 4'd5);

    wire       txc, tx_ctl, rxc, rx_ctl, phy_rst_n, phy_clk, mdc, mdio;
    wire [3:0] txd, rxd;
    pullup (mdio);

    mega138k_ie #(.RST_BITS(4), .BAUD_DIV(8)) dut (
        .sys_clk(sys_clk), .rst_n(rst_n),
        .rgmii_txc(txc), .rgmii_txd(txd), .rgmii_tx_ctl(tx_ctl),
        .rgmii_rxc(rxc), .rgmii_rxd(rxd), .rgmii_rx_ctl(rx_ctl),
        .phy_rst_n(phy_rst_n), .phy_clk(phy_clk), .mdc(mdc), .mdio(mdio),
        .led(led), .uart_tx(uart_tx));

    rgmii_phy_model #(.FDX(1)) phy (
        .txc10(sclk), .txd(w_txd), .rts_n(w_rts_n),
        .rxc10(sclk), .rxd(w_rxd), .crs_n(w_crs_n),
        .rgmii_txc(txc), .rgmii_txd(txd), .rgmii_tx_ctl(tx_ctl),
        .rgmii_rxc(rxc), .rgmii_rxd(rxd), .rgmii_rx_ctl(rx_ctl));

    mdio_phy_model mphy (.mdc(mdc), .mdio(mdio));
endmodule
