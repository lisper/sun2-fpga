//
// fuzz.cpp - random instruction comparison of ../m68010_core.v against
// the Musashi 68010 emulator.
//
// Each test puts one random instruction in memory, gives both
// processors the same random registers, runs the instruction (and any
// exception it raises) on each, and compares every register and every
// memory byte either of them wrote.
//
//   fuzz [-n tests] [-s seed] [-v] [-op hex [-mask hex]] [-berr]
//
// With -berr Musashi is not used.  Each instruction is run twice on the
// core: once normally, and once with a bus error on a random bus cycle
// and a handler that just does RTE.  Both must end in the same state.
// Instructions that use memory just below the supervisor stack pointer
// are skipped, since the exception frame overwrites it.
//
// Not compared: STOP and RESET (never generated); F620-F627, which
// Musashi half executes as the 68040's MOVE16 whatever the CPU type; the
// N flag after NBCD (undefined; Musashi sets it for a zero result); and
// tests in which the core takes an address error, which Musashi is built
// without.  Bus errors do not occur here.
//
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <cstdint>
#include <vector>
#include <map>
#include <string>
#include "Vm68010_core.h"
#include "Vm68010_core___024root.h"
#include "verilated.h"
extern "C" {
#include "m68k.h"
}

double sc_time_stamp() { return 0; }

#define MEMSIZE (1 << 24)
static uint8_t *mem0, *memA, *memB;     // pristine, core's, Musashi's
static std::vector<uint32_t> touched;

static uint64_t rs = 88172645463325252ull;
static uint32_t rnd()
{
    rs ^= rs << 13; rs ^= rs >> 7; rs ^= rs << 17;
    return (uint32_t)(rs >> 16);
}

// ---- Musashi's memory ----
extern "C" {
unsigned int m68k_read_memory_8(unsigned int a) { return memB[a & 0xffffff]; }
unsigned int m68k_read_memory_16(unsigned int a)
{ return (memB[a & 0xffffff] << 8) | memB[(a + 1) & 0xffffff]; }
unsigned int m68k_read_memory_32(unsigned int a)
{ return (m68k_read_memory_16(a) << 16) | m68k_read_memory_16(a + 2); }
void m68k_write_memory_8(unsigned int a, unsigned int v)
{ a &= 0xffffff; memB[a] = v; touched.push_back(a); }
void m68k_write_memory_16(unsigned int a, unsigned int v)
{ m68k_write_memory_8(a, v >> 8); m68k_write_memory_8(a + 1, v); }
void m68k_write_memory_32(unsigned int a, unsigned int v)
{ m68k_write_memory_16(a, v >> 16); m68k_write_memory_16(a + 2, v); }
unsigned int m68k_read_disassembler_16(unsigned int a) { return m68k_read_memory_16(a); }
unsigned int m68k_read_disassembler_32(unsigned int a) { return m68k_read_memory_32(a); }
}

struct Regs { uint32_t r[16], pc, usp, ssp, vbr, sfc, dfc; uint16_t sr; };

static Vm68010_core *cpu;
#define CORE(x) cpu->rootp->m68010_core__DOT__##x
static bool addr_error;

static void core_set(const Regs &g)
{
    bool s = g.sr & 0x2000;
    for (int i = 0; i < 15; i++) CORE(R)[i] = g.r[i];
    CORE(R)[15] = s ? g.ssp : g.usp;
    CORE(osp) = s ? g.usp : g.ssp;
    CORE(pc) = g.pc;
    CORE(sr_t) = (g.sr >> 15) & 1;
    CORE(sr_s) = s;
    CORE(sr_i) = (g.sr >> 8) & 7;
    CORE(cx) = (g.sr >> 4) & 1; CORE(cn) = (g.sr >> 3) & 1;
    CORE(cz) = (g.sr >> 2) & 1; CORE(cv) = (g.sr >> 1) & 1;
    CORE(cc) = g.sr & 1;
    CORE(vbr) = g.vbr; CORE(sfc) = g.sfc; CORE(dfc) = g.dfc;
    CORE(state) = 3;                    // S_FETCH
    CORE(trace_pend) = 0; CORE(in_be) = 0; CORE(in_rst) = 0;
    CORE(nmi_seen) = 0; CORE(ipl_r) = 0;
}

static void core_get(Regs &g)
{
    for (int i = 0; i < 16; i++) g.r[i] = CORE(R)[i];
    g.pc = CORE(pc);
    g.sr = cpu->dbg_sr;
    bool s = g.sr & 0x2000;
    g.ssp = s ? CORE(R)[15] : CORE(osp);
    g.usp = s ? CORE(osp) : CORE(R)[15];
    g.vbr = CORE(vbr); g.sfc = CORE(sfc); g.dfc = CORE(dfc);
}

// run one instruction on the core; false if it did not finish
static int fault_at = 0;                // bus cycle to fail (1 = first)
static bool faulted;
static uint32_t ssp_now;
static bool near_stack;                 // an access just below the SSP
static bool core_run()
{
    addr_error = false;
    for (int n = 0; n < 4000; n++) {
        cpu->clk = 0;
        cpu->eval();
        cpu->bus_ack = cpu->bus_berr = cpu->bus_avec = 0;
        if (cpu->bus_req && fault_at && --fault_at == 0) {
            cpu->bus_berr = 1;
            faulted = true;
            cpu->eval();
        }
        else if (cpu->bus_req) {
            uint32_t a = cpu->bus_addr & 0xfffffe;
            if (a >= ssp_now - 160 && a < ssp_now) near_stack = true;
            if (cpu->bus_rw)
                cpu->bus_din = (memA[a] << 8) | memA[a + 1];
            else {
                if (cpu->bus_uds) { memA[a] = cpu->bus_dout >> 8; touched.push_back(a); }
                if (cpu->bus_lds) { memA[a + 1] = cpu->bus_dout; touched.push_back(a + 1); }
            }
            cpu->bus_ack = 1;
            cpu->eval();
        }
        if (CORE(state) == 66 && !faulted) addr_error = true;   // S_BE0
        cpu->clk = 1;
        cpu->eval();
        if (CORE(state) == 3 && n > 0) return true;
        if (CORE(state) == 70) return false;
    }
    return false;
}

static void mus_set(const Regs &g)
{
    m68k_set_reg(M68K_REG_SR, g.sr);
    for (int i = 0; i < 15; i++)
        m68k_set_reg((m68k_register_t)(M68K_REG_D0 + i), g.r[i]);
    m68k_set_reg(M68K_REG_USP, g.usp);
    m68k_set_reg(M68K_REG_ISP, g.ssp);
    m68k_set_reg(M68K_REG_VBR, g.vbr);
    m68k_set_reg(M68K_REG_SFC, g.sfc);
    m68k_set_reg(M68K_REG_DFC, g.dfc);
    m68k_set_reg(M68K_REG_PC, g.pc);
}

static void mus_get(Regs &g)
{
    for (int i = 0; i < 16; i++)
        g.r[i] = m68k_get_reg(0, (m68k_register_t)(M68K_REG_D0 + i));
    g.pc = m68k_get_reg(0, M68K_REG_PC);
    g.sr = m68k_get_reg(0, M68K_REG_SR);
    g.usp = m68k_get_reg(0, M68K_REG_USP);
    g.ssp = m68k_get_reg(0, M68K_REG_ISP);
    g.vbr = m68k_get_reg(0, M68K_REG_VBR);
    g.sfc = m68k_get_reg(0, M68K_REG_SFC);
    g.dfc = m68k_get_reg(0, M68K_REG_DFC);
}

static uint32_t rnd_data()
{
    switch (rnd() % 8) {
    case 0: return 0;
    case 1: return 0xffffffff;
    case 2: return 0x80000000 >> (rnd() % 32);
    case 3: return rnd() & 0xff;
    case 4: return rnd() & 0xffff;
    case 5: return 0x7fff + (rnd() % 3) - 1;
    default: return rnd();
    }
}

static void dump(const char *name, const Regs &g)
{
    printf("  %-8s pc=%08x sr=%04x usp=%08x ssp=%08x vbr=%08x sfc=%x dfc=%x\n",
           name, g.pc, g.sr, g.usp, g.ssp, g.vbr, g.sfc, g.dfc);
    printf("           d:"); for (int i = 0; i < 8; i++) printf(" %08x", g.r[i]);
    printf("\n           a:"); for (int i = 8; i < 16; i++) printf(" %08x", g.r[i]);
    printf("\n");
}

int main(int argc, char **argv)
{
    Verilated::commandArgs(argc, argv);
    long ntests = 1000000;
    bool verbose = false, berr_mode = false;
    long maxshow = 6;
    int fixop = -1, fixmask = 0xffff;
    for (int i = 1; i < argc; i++) {
        if (!strcmp(argv[i], "-n")) ntests = atol(argv[++i]);
        else if (!strcmp(argv[i], "-s")) rs ^= strtoull(argv[++i], 0, 0) * 0x9e3779b97f4a7c15ull;
        else if (!strcmp(argv[i], "-v")) verbose = true;
        else if (!strcmp(argv[i], "-berr")) berr_mode = true;
        else if (!strcmp(argv[i], "-show")) maxshow = atol(argv[++i]);
        else if (!strcmp(argv[i], "-op")) fixop = strtol(argv[++i], 0, 16);
        else if (!strcmp(argv[i], "-mask")) fixmask = strtol(argv[++i], 0, 16);
    }

    mem0 = (uint8_t *)malloc(MEMSIZE);
    memA = (uint8_t *)malloc(MEMSIZE);
    memB = (uint8_t *)malloc(MEMSIZE);
    for (int i = 0; i < MEMSIZE; i += 4) {
        uint32_t v = rnd();
        memcpy(mem0 + i, &v, 4);
    }
    // vector tables at 0 and at 0x100000: vector v goes to 0x4000 + 16 v
    for (int base = 0; base <= 0x100000; base += 0x100000)
        for (int v = 0; v < 256; v++) {
            uint32_t h = 0x4000 + 16 * v;
            mem0[base + 4 * v] = 0; mem0[base + 4 * v + 1] = 0;
            mem0[base + 4 * v + 2] = h >> 8; mem0[base + 4 * v + 3] = h;
        }
    mem0[0x4020] = 0x4e; mem0[0x4021] = 0x73;   // bus error handler: RTE
    memcpy(memA, mem0, MEMSIZE);
    memcpy(memB, mem0, MEMSIZE);

    cpu = new Vm68010_core;
    cpu->reset = 1; cpu->ipl = 0;
    for (int i = 0; i < 4; i++) { cpu->clk = 0; cpu->eval(); cpu->clk = 1; cpu->eval(); }
    cpu->reset = 0;

    m68k_init();
    m68k_set_cpu_type(M68K_CPU_TYPE_68010);
    m68k_pulse_reset();
    m68k_execute(1);                    // get it out of its reset state

    long fails = 0, skipped = 0, done = 0, nfault = 0;
    static long opfail[16];
    std::map<std::string, long> byname;
    for (long t = 0; t < ntests; t++) {
        Regs g, a, b;
        uint16_t op;
        do {
            op = rnd();
            if (fixop >= 0) op = (op & ~fixmask) | (fixop & fixmask);
            else if ((op >> 12) == 0xa || (op >> 12) == 0xf) { if (rnd() % 16) op = 0x4e72; }
        } while (op == 0x4e72 || op == 0x4e70 || (op & 0xfff8) == 0xf620);

        for (int i = 0; i < 8; i++) g.r[i] = rnd_data();
        for (int i = 8; i < 15; i++) g.r[i] = (0x20000 + (rnd() % 0xd00000)) & ~1u;
        g.usp = (0x800000 + (rnd() & 0xffff)) & ~1u;
        g.ssp = (0x900000 + (rnd() & 0xffff)) & ~1u;
        g.pc = (0x10000 + (rnd() & 0x3fff)) & ~1u;
        g.sr = rnd() & 0x271f;
        if (rnd() % 4 == 0) g.sr &= ~0x2000; else g.sr |= 0x2000;
        g.vbr = (rnd() % 4) ? 0 : 0x100000;
        g.sfc = rnd() & 7; g.dfc = rnd() & 7;

        touched.clear();
        uint16_t w[6];
        w[0] = op;
        for (int i = 1; i < 6; i++) w[i] = rnd();
        if (rnd() % 2) w[1] &= 0xf8ff;          // usually a plain index word
        if (rnd() % 4 == 0) for (int i = 1; i < 6; i++) w[i] = (int16_t)(int8_t)w[i];
        for (int i = 0; i < 6; i++) {
            uint32_t p = g.pc + 2 * i;
            memA[p] = memB[p] = w[i] >> 8; memA[p + 1] = memB[p + 1] = w[i];
            touched.push_back(p); touched.push_back(p + 1);
        }
        if ((op & 0xfffe) == 0x4e7a) {          // MOVEC: Musashi lets 68020
            static const uint16_t cr[5] = { 0, 1, 0x800, 0x801, 0x00f };
            w[1] = (w[1] & 0xf000) | cr[rnd() % 5];     // codes through
            memA[g.pc + 2] = memB[g.pc + 2] = w[1] >> 8;
            memA[g.pc + 3] = memB[g.pc + 3] = w[1];
        }
        if (op == 0x4e73 && (g.sr & 0x2000) && rnd() % 4) {    // RTE: a usable frame
            uint32_t p = g.ssp;
            uint8_t f = (rnd() % 3 == 0) ? 0x80 : 0x00;
            memA[p + 6] = memB[p + 6] = f | (memA[p + 6] & 0x0f);
            memA[p] &= 0x27; memB[p] = memA[p];
            memA[p + 4] &= 0xfe; memA[p + 5] &= 0xfe; memA[p + 2] = 0; memA[p + 3] &= 0x7f;
            memcpy(memB + p, memA + p, 8);
            for (int i = 0; i < 8; i++) touched.push_back(p + i);
        }

        faulted = false;
        fault_at = 0;
        near_stack = false;
        ssp_now = g.ssp;
        core_set(g);
        bool ok = core_run();
        core_get(a);
        if (!berr_mode) {
            mus_set(g);
            m68k_execute(1);
            mus_get(b);
        } else {
            // The same instruction again with one bus cycle failing; the
            // handler is a bare RTE.  The result must be the same, apart
            // from what the frames left below the supervisor stack.
            // memB holds the faulted run's memory.
            std::vector<uint32_t> t1 = touched;
            bool ae = addr_error || near_stack;     // frames would overwrite it
            touched.clear();
            std::vector<uint8_t> keep(t1.size());
            for (size_t i = 0; i < t1.size(); i++) keep[i] = memA[t1[i]];
            for (size_t i = 0; i < t1.size(); i++) memA[t1[i]] = memB[t1[i]];
            fault_at = 1 + rnd() % 10;
            core_set(g);
            bool ok2 = core_run();
            fault_at = 0;
            if (faulted) {
                ok2 = ok2 && (CORE(pc) == 0x4020);
                if (ok2) ok2 = core_run();          // the RTE
                if (ok2) ok2 = core_run();          // the instruction again
                nfault++;
            }
            core_get(b);
            if (!ok2) b.pc = 0xdeadbeef;
            std::vector<uint32_t> t2 = touched;
            // put the clean run's bytes in memA and the faulted run's in memB
            for (size_t i = 0; i < t2.size(); i++) memB[t2[i]] = memA[t2[i]];
            for (size_t i = 0; i < t2.size(); i++) memA[t2[i]] = mem0[t2[i]];
            for (size_t i = 0; i < 12; i++) memA[g.pc + i] = memB[g.pc + i];
            for (size_t i = 0; i < t1.size(); i++) memA[t1[i]] = keep[i];
            touched.insert(touched.end(), t1.begin(), t1.end());
            for (size_t i = 0; i < touched.size(); i++)
                if (touched[i] >= g.ssp - 160 && touched[i] < g.ssp)
                    memB[touched[i]] = memA[touched[i]];
            addr_error = ae;
            faulted = false;
        }

        if ((op & 0xffc0) == 0x4800)    // NBCD: N is undefined; Musashi
            a.sr &= ~8, b.sr &= ~8;     // sets it for a zero result
        bool same = ok && !memcmp(&a, &b, sizeof a);
        bool memsame = true;
        uint32_t bad = 0;
        for (size_t i = 0; i < touched.size(); i++) {
            uint32_t p = touched[i];
            if (memA[p] != memB[p] && memsame) { memsame = false; bad = p; }
        }
        if (addr_error) skipped++;
        else {
            done++;
            if (!same || !memsame) {
                fails++;
                opfail[op >> 12]++;
                char buf[100];
                for (int i = 0; i < 6; i++) { memB[g.pc + 2 * i] = w[i] >> 8; memB[g.pc + 2 * i + 1] = w[i]; }
                m68k_disassemble(buf, g.pc, M68K_CPU_TYPE_68010);
                {
                    std::string nm(buf);
                    size_t sp = nm.find(' ');
                    if (nm.find("ILLEGAL") != std::string::npos) nm = "(illegal)";
                    else if (sp != std::string::npos) nm.resize(sp);
                    byname[nm]++;
                }
                if (fails <= maxshow || verbose) {
                    printf("MISMATCH test %ld: %04x %04x %04x  %s%s\n", t, w[0], w[1], w[2], buf,
                           ok ? "" : "  (core did not finish)");
                    dump("before", g); dump("core", a); dump(berr_mode ? "faulted" : "musashi", b);
                    if (!memsame)
                        printf("  memory at %06x: core %02x musashi %02x\n", bad, memA[bad], memB[bad]);
                }
            }
        }
        for (size_t i = 0; i < touched.size(); i++) {
            uint32_t p = touched[i];
            memA[p] = memB[p] = mem0[p];
        }
        if (!ok) {                      // get the core out of its halt
            cpu->reset = 1;
            for (int i = 0; i < 4; i++) { cpu->clk = 0; cpu->eval(); cpu->clk = 1; cpu->eval(); }
            cpu->reset = 0;
        }
    }
    printf("%ld compared, %ld skipped (address error), %ld mismatches\n", done, skipped, fails);
    if (berr_mode) printf("%ld of them with a bus error injected\n", nfault);
    if (fails) {
        printf("mismatches by opcode line:");
        for (int i = 0; i < 16; i++) if (opfail[i]) printf(" %x:%ld", i, opfail[i]);
        printf("\nby instruction:");
        for (std::map<std::string, long>::iterator it = byname.begin(); it != byname.end(); ++it)
            printf(" %s:%ld", it->first.c_str(), it->second);
        printf("\n");
    }
    return fails != 0;
}
