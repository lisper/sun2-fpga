//
// sun2_sim.cpp - a Sun-2/120 around the Verilog 68010 (Verilator)
//
// The processor is ../m68010_core.v.  Everything else on the CPU board
// that software can see is modelled here, at the level of what a bus
// cycle does: the Sun-2 MMU (contexts, segment map, page map, bus error
// and enable registers, boot state), main memory, the boot PROM, the
// IDPROM, the console serial port (Z8530 channel A = ttya, on stdin and
// stdout), the Am9513 timer, the time of day clock and the Multibus
// "sc" SCSI board with a disk and a tape.
//
//   sun2_sim [options]
//     -prom file     boot PROM image (default ../../media/sun2-multi-rev-R.bin)
//     -ram n         megabytes of memory, 1-7 (default 4)
//     -disk file     SCSI disk image, target 0
//     -tape f1,f2..  SCSI tape, target 4: one file per tape file
//     -t             trace every instruction to stderr
//     -ta n          trace instructions from clock n on
//     -fb            a frame buffer at 0x700000 with its control register,
//                    and the keyboard SCC at 0x780000 with a Sun-2
//                    keyboard that answers a reset; the PROM then
//                    uses the screen for output
//     -fbdump file   the same, and write the screen to a PBM file at the end
//     -d             report SCSI commands and bus errors on stderr
//     -max n         stop after n clocks
//   built with the Ethernet board (make ie; see ../../i82586):
//     -ie            the Multibus Ethernet board at 0x88000, memory at
//                    0xa0000, level 3; at the other end of the cable a
//                    host, 192.9.200.2, that answers ARP and ping
//     -ieping n      ... which, once it has heard from the Sun, pings
//                    it n times
//     -iepcap file   ... and writes all frames to a pcap file
//     -x "str" "txt" when the console has printed str, type txt (\r is
//                    return, \b a
//                    break).  May be repeated; the pairs are used in
//                    order.
//
// Ctrl-E quits when stdin is a terminal.
//
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <cstdint>
#include <string>
#include <vector>
#include <unistd.h>
#include <termios.h>
#include <poll.h>
#ifdef WITH_IE
#include "Vsim_ie.h"
typedef Vsim_ie Top;
#include "ie_wire.h"
#else
#include "Vm68010_core.h"
typedef Vm68010_core Top;
#endif
#include "verilated.h"
#include "sun2_dev.h"

double sc_time_stamp() { return 0; }

// ---------------------------------------------------------------------
// machine state
// ---------------------------------------------------------------------
static uint8_t  *ram;
static uint32_t ramsize = 4 << 20;
static uint8_t  prom[0x8000];
static uint32_t pgmap[256 * 16];
static uint8_t  segmap[8 * 512];
static uint8_t  ctx_sys, ctx_user, diagreg;
static uint16_t buserr, enable;
static uint8_t  idprom[32];
static uint8_t  fbmem[0x20000];
static bool     have_fb = false;
static uint16_t vidctl;
static const char *fbdump = 0;

bool trace = false;          // device and bus error messages
static bool itrace = false;  // every instruction
static long itrace_at = 0;   // ... from this clock on
long cycles = 0;

enum { BE_PARL = 1, BE_PARU = 2, BE_TIMEOUT = 4, BE_PROT = 8, BE_VALID = 0x80 };
enum { ENA_SOFT1 = 2, ENA_SOFT2 = 4, ENA_SOFT3 = 8, ENA_INTS = 0x40,
       ENA_NOTBOOT = 0x80 };

static Zs zs0, zs1;                 // console; keyboard and mouse
static Am9513 timer;
static Tod tod;
Sc sc;

#ifdef WITH_IE
// ---------------------------------------------------------------------
// The Ethernet board is Verilog (../../i82586/mie.v), in the same
// model as the processor.  One tick is one bit time on the cable: two
// clocks for the board, one each for its transmit and receive side.
// The board only gets ticks while something is going on.
// ---------------------------------------------------------------------
static Top *top;
static bool have_ie = false;
static EtherWire wire;
static long ie_awake = 0;

static void ie_tick()
{
    int rxd, crs_n, cdt_n;
    if (wire.now < cycles) wire.now = cycles;   // its clock is the machine's
    wire.bit(top->ie_txd, top->ie_rts_n, rxd, crs_n, cdt_n);
    top->ie_rxd = rxd; top->ie_crs_n = crs_n; top->ie_cdt_n = cdt_n;
    top->ie_clk = 1; top->ie_txc = 1; top->ie_rxc = 1; top->eval();
    top->ie_clk = 0; top->eval();
    top->ie_clk = 1; top->ie_txc = 0; top->ie_rxc = 0; top->eval();
    top->ie_clk = 0; top->eval();
}

// a Multibus cycle
static uint16_t ie_cycle(uint32_t a, bool bhen, bool wr, uint16_t d)
{
    top->ie_addr = a; top->ie_bhen = bhen; top->ie_din = d;
    ie_tick();
    if (wr) top->ie_mwtc = 1; else top->ie_mrdc = 1;
    int n = 0;
    do ie_tick(); while (!top->ie_xack && ++n < 1000);
    uint16_t v = top->ie_dout;
    top->ie_mwtc = top->ie_mrdc = 0;
    do ie_tick(); while (top->ie_xack);
    ie_awake = 4000000;
    return v;
}
#endif

// ---------------------------------------------------------------------
// physical buses.  Each returns false if nothing answers (timeout).
// Accesses are a word wide; uds/lds say which bytes count.
// ---------------------------------------------------------------------
static bool obmem(uint32_t pa, bool rw, bool uds, bool lds, uint16_t out,
                  uint16_t &in)
{
    pa &= ~1u;
    if (pa < ramsize) {
        if (rw)
            in = (ram[pa] << 8) | ram[pa + 1];
        else {
            if (uds) ram[pa] = out >> 8;
            if (lds) ram[pa + 1] = out;
        }
        return true;
    }
    if (pa >= 0xef0000 && pa <= 0xefffff) {
        in = (prom[pa & 0x7ffe] << 8) | prom[(pa & 0x7ffe) + 1];
        return true;
    }
    if (have_fb && pa >= 0x700000 && pa < 0x720000) {  // frame buffer
        uint8_t *f = fbmem + (pa - 0x700000);
        if (rw) in = (f[0] << 8) | f[1];
        else { if (uds) f[0] = out >> 8; if (lds) f[1] = out; }
        return true;
    }
    if (have_fb && pa >= 0x780000 && pa < 0x780008) {  // keyboard SCC
        if (rw) in = zs1.read((pa >> 1) & 3) << 8;
        else if (uds) zs1.write((pa >> 1) & 3, out >> 8);
        return true;
    }
    if (have_fb && pa == 0x781800) {                    // video control
        if (rw) in = vidctl;
        else {
            if (uds) vidctl = (vidctl & 0x00ff) | (out & 0xe000);
            if (lds) vidctl = (vidctl & 0xff00) | (out & 0x00ff);
        }
        return true;
    }
    if (trace && pa >= 0x780000 && pa < 0x782000)
        fprintf(stderr, "p2: %s %06x%s %04x\n", rw ? "rd" : "wr", pa,
                uds && lds ? "" : uds ? " (hi)" : " (lo)", out);
    in = 0xffff;                        // nothing there: no timeout on
    return true;                        // this bus, the data lines float
}

static bool obio(uint32_t pa, uint32_t va, bool rw, bool uds, bool lds,
                 uint16_t out, uint16_t &in)
{
    uint32_t off = pa & 0x7ff;
    switch (pa >> 11) {
    case 0:                             // the PROM, which is addressed by
        in = (prom[va & 0x7ffe] << 8) | prom[(va & 0x7ffe) + 1];
        return true;                    // the unmapped address lines
    case 0x2000 >> 11:                  // zs0: the registers are bytes on D15-D8
        if (rw) in = zs0.read((off >> 1) & 3) << 8;
        else if (uds) zs0.write((off >> 1) & 3, out >> 8);
        return true;
    case 0x2800 >> 11:
        if (rw) in = timer.read((off >> 1) & 1);
        else timer.write((off >> 1) & 1, out);
        return true;
    case 0x3800 >> 11:
        if (rw) in = tod.read((off >> 1) & 31) << 8;
        else if (uds) tod.write((off >> 1) & 31, out >> 8);
        return true;
    }
    return false;
}

// DVMA: the SCSI board's view of memory.  Multibus address a is system
// context virtual address 0xf00000 + a.
static bool translate(uint32_t va, bool sup, bool write, uint32_t &pte_out,
                      bool fault);

bool dvma_rw(uint32_t a, bool write, uint8_t &b)
{
    uint32_t va = 0xf00000 + (a & 0x3ffff), pte;
    if (!translate(va, true, write, pte, false))
        return false;
    if ((pte >> 22) & 3)
        return false;
    uint32_t pa = ((pte & 0xfff) << 11) | (va & 0x7ff);
    if (pa >= ramsize)
        return false;
    if (write) ram[pa] = b; else b = ram[pa];
    return true;
}

static bool mbmem(uint32_t pa, bool rw, bool uds, bool lds, uint16_t out,
                  uint16_t &in)
{
    if (pa >= 0x80000 && pa < 0x80010) {
        if (rw) in = sc.read(pa & 0xe, uds, lds);
        else sc.write(pa & 0xe, uds, lds, out);
        return true;
    }
#ifdef WITH_IE
    // a word goes over as it is; a byte is on the low data lines, at
    // the address with the last bit turned over
    if (have_ie && ((pa >= 0x88000 && pa < 0x89000) ||
                    (pa >= 0xa0000 && pa < 0xe0000))) {
        if (trace && (pa < 0xa0000 || (!rw && out)))
            fprintf(stderr, "ie: cpu %s %05x %c%c %04x\n", rw ? "rd" : "wr",
                    pa, uds ? 'u' : '-', lds ? 'l' : '-', rw ? 0 : out);
        if (uds && lds) {
            uint16_t v = ie_cycle(pa & ~1u, true, !rw, out);
            if (rw) in = v;
        } else if (uds) {
            uint16_t v = ie_cycle(pa | 1, false, !rw, out >> 8);
            if (rw) in = (v << 8) | 0xff;
        } else {
            uint16_t v = ie_cycle(pa & ~1u, false, !rw, out & 0xff);
            if (rw) in = 0xff00 | (v & 0xff);
        }
        return true;
    }
#endif
    return false;
}

// ---------------------------------------------------------------------
// MMU
// ---------------------------------------------------------------------
static bool translate(uint32_t va, bool sup, bool write, uint32_t &pte_out,
                      bool fault)
{
    unsigned ctx = sup ? ctx_sys : ctx_user;
    unsigned pmeg = segmap[(ctx & 7) * 512 + ((va >> 15) & 511)];
    uint32_t &pte = pgmap[pmeg * 16 + ((va >> 11) & 15)];
    pte_out = pte;
    if (!(pte & 0x80000000)) {
        if (fault) buserr = BE_PROT;
        return false;
    }
    bool r = sup ? (pte >> 30) & 1 : (pte >> 27) & 1;
    bool w = sup ? (pte >> 29) & 1 : (pte >> 26) & 1;
    if (!r || (write && !w)) {
        if (fault) buserr = BE_VALID | BE_PROT;
        return false;
    }
    pte |= 0x00200000 | (write ? 0x00100000 : 0);
    return true;
}

static bool control(uint32_t a, bool rw, bool uds, bool lds, uint16_t out,
                    uint16_t &in)
{
    // Only A3-A1 pick the register.  The kernel reads the page map
    // entry of an address by clearing its low byte and nothing else
    // (getpgmap), so A10-A4 can be anything.
    unsigned reg = a & 0xe;
    unsigned idx = (a >> 11) & 0x1fff;
    unsigned seg = (ctx_user & 7) * 512 + ((a >> 15) & 511);
    uint32_t &pte = pgmap[segmap[seg] * 16 + ((a >> 11) & 15)];
    uint16_t v = 0;

    switch (reg) {
    case 0x0: v = pte >> 16; break;
    case 0x2: v = pte; break;
    case 0x4: v = segmap[seg]; break;
    case 0x6: v = (ctx_sys << 8) | ctx_user; break;
    case 0x8: v = (idx < 32 ? idprom[idx] : 0) << 8; break;
    case 0xa: v = diagreg; break;
    case 0xc: v = buserr; break;
    case 0xe: v = enable; break;
    }
    if (rw) {
        in = v;
        if (reg == 0xc) buserr = 0;
        return true;
    }
    if (uds) v = (v & 0x00ff) | (out & 0xff00);
    if (lds) v = (v & 0xff00) | (out & 0x00ff);
    switch (reg) {
    case 0x0: pte = (pte & 0x0000ffff) | (v << 16); break;
    case 0x2: pte = (pte & 0xffff0000) | v; break;
    case 0x4: segmap[seg] = v; break;
    case 0x6: ctx_sys = (v >> 8) & 7; ctx_user = v & 7; break;
    case 0xa: diagreg = v; break;
    case 0xc: buserr = 0; break;
    case 0xe:
        if (trace && v != enable) fprintf(stderr, "enable <- %04x\n", v);
        enable = v;
        break;
    }
    return true;
}

// one CPU bus cycle; returns false for a bus error
static bool cycle(uint32_t a, unsigned fc, bool rw, bool uds, bool lds,
                  uint16_t out, uint16_t &in)
{
    in = 0xffff;
    if (fc == 3)
        return control(a, rw, uds, lds, out, in);
    bool sup = fc & 4;
    if (!(enable & ENA_NOTBOOT) && fc == 6) {
        in = (prom[a & 0x7ffe] << 8) | prom[(a & 0x7ffe) + 1];
        return true;
    }
    uint32_t pte;
    if (!translate(a, sup, !rw, pte, true))
        return false;
    uint32_t pa = ((pte & 0xfff) << 11) | (a & 0x7ff);
    bool ok;
    switch ((pte >> 22) & 3) {
    case 0: ok = obmem(pa, rw, uds, lds, out, in); break;
    case 1: ok = obio(pa, a, rw, uds, lds, out, in); break;
    case 2: ok = mbmem(pa, rw, uds, lds, out, in); break;
    default: ok = false; break;
    }
    if (!ok)
        buserr = BE_VALID | BE_TIMEOUT;
    return ok;
}

static unsigned ipl()
{
    unsigned l = 0;
    if (!(enable & ENA_INTS))
        return 0;
    if (enable & ENA_SOFT1) l = 1;
    if (enable & ENA_SOFT2) l = 2;
    if (sc.irq()) l = 2;
    if (enable & ENA_SOFT3) l = 3;
#ifdef WITH_IE
    if (have_ie && top->ie_irq) l = 3;
#endif
    if (timer.irq5()) l = 5;
    if (zs0.irq() || zs1.irq()) l = 6;
    if (timer.irq7()) l = 7;
    return l;
}

// ---------------------------------------------------------------------
static struct termios saved;
static bool rawmode = false;
static void restore() { if (rawmode) tcsetattr(0, TCSANOW, &saved); }

static void load(const char *name, uint8_t *buf, size_t n)
{
    FILE *f = fopen(name, "rb");
    if (!f || fread(buf, 1, n, f) != n) {
        perror(name);
        exit(1);
    }
    fclose(f);
}

int main(int argc, char **argv)
{
    Verilated::commandArgs(argc, argv);
    const char *promfile = "../../media/sun2-multi-rev-R.bin";
    const char *diskfile = 0, *tapefiles = 0;
    std::string typed;
    std::vector<std::string> expects, sends;
    size_t xi = 0;
    long maxcycles = 0;

    for (int i = 1; i < argc; i++) {
        if (!strcmp(argv[i], "-t")) itrace = true;
        else if (!strcmp(argv[i], "-d")) trace = true;
        else if (!strcmp(argv[i], "-fb")) have_fb = true;
        else if (!strcmp(argv[i], "-fbdump") && i + 1 < argc) { have_fb = true; fbdump = argv[++i]; }
        else if (!strcmp(argv[i], "-ta") && i + 1 < argc) itrace_at = atol(argv[++i]);
        else if (!strcmp(argv[i], "-prom") && i + 1 < argc) promfile = argv[++i];
        else if (!strcmp(argv[i], "-ram") && i + 1 < argc) ramsize = atoi(argv[++i]) << 20;
        else if (!strcmp(argv[i], "-disk") && i + 1 < argc) diskfile = argv[++i];
        else if (!strcmp(argv[i], "-tape") && i + 1 < argc) tapefiles = argv[++i];
        else if (!strcmp(argv[i], "-max") && i + 1 < argc) maxcycles = atol(argv[++i]);
        else if (!strcmp(argv[i], "-x") && i + 2 < argc) {
            std::string t;
            expects.push_back(argv[++i]);
            for (const char *p = argv[++i]; *p; p++)
                if (p[0] == '\\' && p[1] == 'r') { t += '\r'; p++; }
                else if (p[0] == '\\' && p[1] == 'b') { t += '\b'; p++; }
                else t += *p;
            sends.push_back(t);
        }
#ifdef WITH_IE
        else if (!strcmp(argv[i], "-ie")) have_ie = true;
        else if (!strcmp(argv[i], "-ieping") && i + 1 < argc) { have_ie = true; wire.ping_count = atoi(argv[++i]); }
        else if (!strcmp(argv[i], "-iepcap") && i + 1 < argc) { have_ie = true; wire.open_pcap(argv[++i]); }
#endif
        else if (argv[i][0] == '+') ;
        else { fprintf(stderr, "unknown option %s\n", argv[i]); return 1; }
    }
    if (ramsize < (1 << 20) || ramsize > (7 << 20)) ramsize = 4 << 20;
    ram = (uint8_t *)calloc(ramsize, 1);
    load(promfile, prom, sizeof prom);
    zs1.console = false;
    if (diskfile) sc.disk.open(diskfile);
    if (tapefiles) sc.tape.open(tapefiles);

    // IDPROM: format 1, machine type 1 (2/120), an ethernet address,
    // date, serial number, checksum
    static const uint8_t id[15] = { 1, 1, 8, 0, 0x20, 1, 2, 3,
                                    0x20, 0, 0, 0, 0, 0x12, 0x34 };
    memcpy(idprom, id, 15);
    for (int i = 0; i < 15; i++) idprom[15] ^= idprom[i];

    bool tty = isatty(0);
    if (tty) {
        struct termios t;
        tcgetattr(0, &saved);
        t = saved;
        cfmakeraw(&t);
        t.c_oflag |= OPOST | ONLCR;
        tcsetattr(0, TCSANOW, &t);
        rawmode = true;
        atexit(restore);
    }

    Top *cpu = new Top;
    cpu->clk = 0;
    cpu->reset = 1;
#ifdef WITH_IE
    top = cpu;
    cpu->ie_clk = cpu->ie_txc = cpu->ie_rxc = 0;
    cpu->ie_mrdc = cpu->ie_mwtc = cpu->ie_bhen = 0;
    cpu->ie_rxd = cpu->ie_crs_n = cpu->ie_cdt_n = 1;
    cpu->ie_reset = 1;
    for (int i = 0; i < 16; i++) ie_tick();
    cpu->ie_reset = 0;
    wire.in = false;                    // forget what it saw before the reset
#endif
    cpu->bus_ack = cpu->bus_berr = cpu->bus_avec = 0;
    cpu->ipl = 0;
    size_t typos = 0;
    long quiet = 0;
    bool seen_output = false;
    int rc = 0;

    while (!Verilated::gotFinish()) {
        cpu->clk = 0;
        cpu->eval();
        cpu->bus_ack = cpu->bus_berr = cpu->bus_avec = 0;
        if (cpu->bus_req) {
            if (cpu->bus_fc == 7) {
                cpu->bus_ack = cpu->bus_avec = 1;       // all autovectors
                unsigned lvl = (cpu->bus_addr >> 1) & 7;
                if (lvl >= 1 && lvl <= 3)
                    ;                                   // soft: cleared by software
            } else {
                uint16_t in;
                if (cycle(cpu->bus_addr, cpu->bus_fc, cpu->bus_rw,
                          cpu->bus_uds, cpu->bus_lds, cpu->bus_dout, in))
                    cpu->bus_ack = 1;
                else {
                    cpu->bus_berr = 1;
                    if (trace)
                        fprintf(stderr, "berr: a=%06x fc=%d %s buserr=%02x\n",
                                cpu->bus_addr, cpu->bus_fc,
                                cpu->bus_rw ? "rd" : "wr", buserr);
                }
                cpu->bus_din = in;
            }
            cpu->eval();
        }
        if (itrace_at && cycles >= itrace_at) itrace = true;
        if (itrace && cpu->dbg_fetch)
            fprintf(stderr, "%06x %04x sr=%04x\n", cpu->dbg_pc & 0xffffff,
                    cpu->dbg_ir, cpu->dbg_sr);
        cpu->clk = 1;
        cpu->eval();
        cycles++;
        if (cycles == 4)
            cpu->reset = 0;

        timer.tick();
#ifdef WITH_IE
        if (have_ie && (ie_awake > 0 || wire.busy() || cpu->ie_irq)) {
            ie_tick();
            ie_awake--;
        }
#endif
        if ((cycles & 0x3ff) == 0) {
            sc.poll();
            // console input
            if (xi < expects.size() && typos >= typed.size() &&
                zs0.recent.find(expects[xi]) != std::string::npos) {
                typed = sends[xi++];
                typos = 0;
                zs0.recent.clear();
            }
            if (zs0.txcount) seen_output = true;
            quiet = zs0.txcount ? 0 : quiet + 1;
            zs0.txcount = 0;
            if (zs0.rxroom()) {
                if (typos < typed.size() && seen_output) {
                    if (quiet > 20) {
                        if (typed[typos] == '\b')       // a break
                            zs0.brk_until = cycles + 4000000, typos++;
                        else
                            zs0.rxput(typed[typos++]);
                        quiet = 0;
                    }
                } else if (tty) {
                    struct pollfd p = { 0, POLLIN, 0 };
                    unsigned char c;
                    if (poll(&p, 1, 0) > 0 && read(0, &c, 1) == 1) {
                        if (c == 005) break;
                        zs0.rxput(c);
                    }
                }
            }
        }
        cpu->ipl = ipl();

        if (cpu->halted) {
            printf("\n[CPU halted: double bus fault, pc=%06x]\n",
                   cpu->dbg_pc & 0xffffff);
            rc = 1;
            break;
        }
        if (maxcycles && cycles >= maxcycles)
            break;
    }
    if (fbdump) {
        FILE *f = fopen(fbdump, "w");
        fprintf(f, "P4\n1152 900\n");
        fwrite(fbmem, 1, 1152 * 900 / 8, f);
        fclose(f);
    }
    printf("\n[%ld clocks, pc=%06x]\n", cycles, cpu->dbg_pc & 0xffffff);
#ifdef WITH_IE
    if (have_ie)
        printf("[ie: %d frames from the Sun (%d bad), %d to it, %d collisions, "
               "%d of %d echo replies]\n", wire.frames_in, wire.frames_bad,
               wire.frames_out, wire.collisions, wire.ping_ok, wire.ping_count);
#endif
    cpu->final();
    delete cpu;
    return rc;
}
