//
// sim_main.cpp - the self test design against a host on the cable
//
// The host is ../../i82586/ie_wire.h: it asks for the board's Ethernet
// address (ARP) and then pings it; every frame is listed.  The UART's
// letters are printed as they come.
//
//   Vsim_top [-n pings] [-pcap file] [-max clocks]
//
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include "Vsim_top.h"
#include "verilated.h"
#include "ie_wire.h"

double sc_time_stamp() { return 0; }

int main(int argc, char **argv)
{
    Verilated::commandArgs(argc, argv);
    EtherWire wire;
    long max = 60000000;
    wire.ping_count = 3;
    for (int i = 1; i < argc; i++) {
        if (!strcmp(argv[i], "-n") && i + 1 < argc) wire.ping_count = atoi(argv[++i]);
        else if (!strcmp(argv[i], "-pcap") && i + 1 < argc) wire.open_pcap(argv[++i]);
        else if (!strcmp(argv[i], "-max") && i + 1 < argc) max = atol(argv[++i]);
    }
    // the host: 192.168.1.1, and it knows whom to ask for
    wire.ip = 0xc0a80101;
    wire.peer_ip = 0xc0a80156;
    wire.heard = true;
    wire.next_at = 30000;

    Vsim_top *top = new Vsim_top;
    top->base = 0; top->clk27 = 0; top->rst_n = 0;
    top->w_rxd = 1; top->w_crs_n = 1;
    int sclk_l = 0, utx_l = 1, ucnt = -1, ubit = 0, uch = 0;
    for (long t = 0; t < max; t++) {
        top->base = 1;
        if (t % 4 == 0) top->clk27 = !top->clk27;       // 25 MHz will do
        if (t == 100) top->rst_n = 1;
        top->eval();
        top->base = 0;
        top->eval();
        // one bit time: the wire's signals change when sclk falls and
        // are looked at when it rises
        if (top->sclk && !sclk_l) {
            int rxd, crs_n, cdt_n;
            wire.bit(top->w_txd, top->w_rts_n, rxd, crs_n, cdt_n);
            top->w_rxd = rxd; top->w_crs_n = crs_n;
        }
        sclk_l = top->sclk;
        // the UART: 8 ref_clk periods a bit, 16 of these steps
        if (ucnt < 0) {
            if (utx_l && !top->uart_tx) { ucnt = 24; ubit = 0; uch = 0; }
        } else if (--ucnt == 0) {
            if (ubit < 8) { uch |= top->uart_tx << ubit; ubit++; ucnt = 16; }
            else { printf("[uart: %c]\n", uch); fflush(stdout); ucnt = -1; }
        }
        utx_l = top->uart_tx;
        if (wire.ping_count && wire.ping_ok == wire.ping_count)
            break;
    }
    printf("[%d frames from the board (%d bad), %d to it, %d of %d echo replies]\n",
           wire.frames_in, wire.frames_bad, wire.frames_out, wire.ping_ok,
           wire.ping_count);
    int ok = wire.ping_count && wire.ping_ok == wire.ping_count &&
             wire.frames_bad == 0;
    printf("%s: self test design\n", ok ? "PASS" : "FAIL");
    top->final();
    delete top;
    return !ok;
}
