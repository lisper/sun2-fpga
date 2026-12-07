// sim_top.v - primer20k_ie.v with a PHY in front of it, for Verilator
// (sim_main.cpp is the other end of the cable)

module sim_top (
    input        base,          // 100 MHz
    input        clk27,
    input        rst_n,
    output       sclk,          // the wire's bit clock
    output       w_txd,
    output       w_rts_n,
    input        w_rxd,
    input        w_crs_n,
    output [1:0] led,
    output       uart_tx
);
    wire       ref_clk, tx_en, crs_dv, rx_er, phy_rst_n, mdc, mdio;
    wire [1:0] txd, rxd;
    pullup (mdio);

    primer20k_ie #(.RST_BITS(4), .BAUD_DIV(8)) dut (
        .clk27(clk27), .rst_n(rst_n),
        .rmii_clk(ref_clk), .rmii_txd(txd), .rmii_tx_en(tx_en),
        .rmii_rxd(rxd), .rmii_crs_dv(crs_dv),
        .phy_rst_n(phy_rst_n), .mdc(mdc), .mdio(mdio),
        .led(led), .uart_tx(uart_tx));

    rmii_phy_model phy (
        .base(base), .ref_clk(ref_clk), .sclk(sclk),
        .txd(w_txd), .rts_n(w_rts_n), .rxd(w_rxd), .crs_n(w_crs_n),
        .rmii_txd(txd), .rmii_tx_en(tx_en),
        .rmii_rxd(rxd), .rmii_crs_dv(crs_dv), .rmii_rx_er(rx_er));

    mdio_phy_model mphy (.mdc(mdc), .mdio(mdio));
endmodule
