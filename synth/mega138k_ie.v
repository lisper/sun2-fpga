// mega138k_ie.v - Ethernet self test for the Tang Mega 138K with its
// Dock (GW5AST-LV138PG484A, RTL8211F on the Dock, RGMII)
//
// The same as primer20k_ie.v, with the RGMII version of the chip and
// the Ethernet board's full 256 KB (in block RAM here):
//
//   mdio_setup     resets the PHY, makes it negotiate 10 Mbit only (no
//                  1000, which this MAC cannot do) and reports the link
//   mie            the Sun Ethernet board, i82586_rgmii.v, 256 KB
//   ie_selftest    plays the Sun: sets the chip up as the SunOS driver
//                  does and answers ARP and ping for IP
//
// One clock, sys_clk, taken to be 50 MHz (CLK_HZ); the receive side of
// the chip runs on the PHY's RXC.  phy_clk is sys_clk / 2: see README.md.
//
// LED 0: link (as the PHY reports it on RGMII).  LED 1: changes with
// every good frame received.  UART (115200 8N1): the letters of
// primer20k_ie.v.
//
// The pins are in mega138k_ie.cst; not all of them are known yet.

module mega138k_ie (
    input        sys_clk,
    input        rst_n,
    output       rgmii_txc,
    output [3:0] rgmii_txd,
    output       rgmii_tx_ctl,
    input        rgmii_rxc,
    input  [3:0] rgmii_rxd,
    input        rgmii_rx_ctl,
    output       phy_rst_n,
    output reg   phy_clk,
    output       mdc,
    inout        mdio,
    output [1:0] led,
    output       uart_tx
);
    parameter [47:0] MAC = 48'h02608c_533201;
    parameter [31:0] IP  = {8'd192, 8'd168, 8'd1, 8'd86};
    parameter        CLK_HZ = 50000000;
    parameter        RST_BITS = 20;     // PHY reset time, see mdio_setup.v
    parameter        LED_ON = 1'b0;     // level that lights an LED
    parameter        BAUD_DIV = CLK_HZ / 115200;

    reg  [7:0] por = 8'd0;
    wire       por_done = por[7];
    always @(posedge sys_clk)
        if (!rst_n)         por <= 8'd0;
        else if (!por_done) por <= por + 8'd1;

    initial phy_clk = 1'b0;
    always @(posedge sys_clk)
        phy_clk <= ~phy_clk;

    wire       mdio_o, mdio_oe, m_link, m_fdx, m_s100, found;
    wire [4:0] phy_addr;
    assign mdio = mdio_oe ? mdio_o : 1'bz;

    mdio_setup #(.DIV(CLK_HZ / 2000000 + 1), .RST_BITS(RST_BITS),
                 .GIGABIT(1)) physet (
        .clk(sys_clk), .reset(~por_done),
        .phy_rst_n(phy_rst_n), .mdc(mdc),
        .mdio_o(mdio_o), .mdio_oe(mdio_oe), .mdio_i(mdio),
        .found(found), .phy_addr(phy_addr),
        .link(m_link), .fdx(m_fdx), .speed100(m_s100));

    // everything else waits until the PHY is out of reset
    reg  [7:0] rst_q = 8'hff;
    wire       reset = rst_q[7];
    always @(posedge sys_clk)
        if (!phy_rst_n) rst_q <= 8'hff;
        else            rst_q <= {rst_q[6:0], 1'b0};

    wire [19:0] mb_addr;
    wire [15:0] mb_wdata, mb_rdata;
    wire        mb_bhen, mb_mrdc, mb_mwtc, mb_xack, mb_data_oe, irq;
    wire        ready, ev_rx, ev_arp, ev_ping;
    wire        link, speed100, speed1000, fdx;

    ie_selftest #(.MAC(MAC), .IP(IP)) host (
        .clk(sys_clk), .reset(reset),
        .mb_addr(mb_addr), .mb_bhen(mb_bhen), .mb_mrdc(mb_mrdc),
        .mb_mwtc(mb_mwtc), .mb_wdata(mb_wdata), .mb_rdata(mb_rdata),
        .mb_xack(mb_xack),
        .ready(ready), .ev_rx(ev_rx), .ev_arp(ev_arp), .ev_ping(ev_ping));

    mie #(.MEMBITS(18), .LOOP_MUX(0), .ETHER(MAC)) ie (
        .clk(sys_clk), .reset(reset),
        .mb_addr_i(mb_addr), .mb_bhen_i(mb_bhen), .mb_mrdc_i(mb_mrdc),
        .mb_mwtc_i(mb_mwtc), .mb_data_i(mb_wdata), .mb_data_o(mb_rdata),
        .mb_data_oe(mb_data_oe), .mb_xack_o(mb_xack), .irq(irq),
        .gclk(sys_clk), .rgmii_txc(rgmii_txc), .rgmii_txd(rgmii_txd),
        .rgmii_tx_ctl(rgmii_tx_ctl), .rgmii_rxc(rgmii_rxc),
        .rgmii_rxd(rgmii_rxd), .rgmii_rx_ctl(rgmii_rx_ctl),
        .phy_link(link), .phy_speed100(speed100),
        .phy_speed1000(speed1000), .phy_fdx(fdx));

    // ---------------- LEDs ----------------
    reg  [1:0] link_q;
    reg        rx_led;
    always @(posedge sys_clk) begin
        link_q <= {link_q[0], link};
        if (reset)      rx_led <= 1'b0;
        else if (ev_rx) rx_led <= ~rx_led;
    end
    assign led[0] = link_q[1] ? LED_ON : ~LED_ON;
    assign led[1] = rx_led ? LED_ON : ~LED_ON;

    // ---------------- UART: one letter per event ----------------
    reg  [4:0]  pend;               // I, r, A, P, link change
    reg         ready_l, link_l, link_v;
    reg  [9:0]  sh;
    reg  [3:0]  nbit;
    reg  [15:0] bdiv;
    wire [7:0]  ch = pend[0] ? "I" : pend[2] ? "A" : pend[3] ? "P" :
                     pend[4] ? (link_v ? "L" : "l") : "r";

    assign uart_tx = (nbit != 4'd0) ? sh[0] : 1'b1;

    always @(posedge sys_clk)
        if (reset) begin
            pend <= 5'd0; ready_l <= 1'b0; link_l <= 1'b0; link_v <= 1'b0;
            sh <= 10'h3ff; nbit <= 4'd0; bdiv <= 16'd0;
        end
        else begin
            ready_l <= ready;
            link_l <= link_q[1];
            if (ready & ~ready_l) pend[0] <= 1'b1;
            if (ev_rx)   pend[1] <= 1'b1;
            if (ev_arp)  pend[2] <= 1'b1;
            if (ev_ping) pend[3] <= 1'b1;
            if (link_q[1] != link_l) begin
                pend[4] <= 1'b1;
                link_v <= link_q[1];
            end

            if (nbit != 4'd0) begin
                if (bdiv == BAUD_DIV - 1) begin
                    bdiv <= 16'd0;
                    sh <= {1'b1, sh[9:1]};
                    nbit <= nbit - 4'd1;
                end
                else
                    bdiv <= bdiv + 16'd1;
            end
            else if (pend != 5'd0) begin
                sh <= {1'b1, ch, 1'b0};
                nbit <= 4'd10;
                bdiv <= 16'd0;
                if (pend[0])      pend[0] <= 1'b0;
                else if (pend[2]) pend[2] <= 1'b0;
                else if (pend[3]) pend[3] <= 1'b0;
                else if (pend[4]) pend[4] <= 1'b0;
                else              pend[1] <= 1'b0;
            end
        end
endmodule
