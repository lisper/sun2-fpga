//
// sun2_dev.h - device models for sun2_sim.cpp: just enough of each chip
// for the Sun-2 boot PROM and SunOS.
//
#ifndef SUN2_DEV_H
#define SUN2_DEV_H
#include <cstdio>
#include <cstdint>
#include <cstring>
#include <string>
#include <vector>
#include <deque>

extern bool trace;
extern long cycles;
bool dvma_rw(uint32_t a, bool write, uint8_t &b);

// ---------------------------------------------------------------------
// Z8530 SCC.  Register select: 0 = B control, 1 = B data, 2 = A control,
// 3 = A data.  Channel A is the console; channel B has nothing on it.
// ---------------------------------------------------------------------
struct Zs {
    struct Chan {
        uint8_t wr[16];
        unsigned ptr;
        std::deque<uint8_t> rx;
        bool txip, rxip, extip;         // interrupts pending
        Chan() : ptr(0), txip(false), rxip(false), extip(false) {
            memset(wr, 0, sizeof wr);
        }
    } ch[2];                            // 0 = A, 1 = B
    int txcount;
    long brk_until;                     // console line held in break
    std::string recent;                 // console output, for scripting
    bool console;                       // channel A is the console (else a keyboard)
    Zs() : txcount(0), brk_until(0), console(true) {}

    bool rxroom() { return ch[0].rx.size() < 16; }
    void rxput(uint8_t c) {
        if (trace) fprintf(stderr, "zs: key %02x at %ld\n", c, cycles);
        ch[0].rx.push_back(c);
        if (ch[0].wr[1] & 0x18) ch[0].rxip = true;
    }
    bool mie() { return ch[0].wr[9] & 0x08; }
    bool irq() {
        return mie() && (ch[0].txip || ch[0].rxip || ch[0].extip ||
                         ch[1].txip || ch[1].rxip || ch[1].extip);
    }
    uint8_t rr3() {
        return (ch[0].rxip << 5) | (ch[0].txip << 4) | (ch[0].extip << 3) |
               (ch[1].rxip << 2) | (ch[1].txip << 1) | (ch[1].extip << 0);
    }
    uint8_t rr2b() {                    // vector modified by status
        unsigned s = ch[0].rxip ? 6 : ch[0].txip ? 4 : ch[0].extip ? 5 :
                     ch[1].rxip ? 2 : ch[1].txip ? 0 : ch[1].extip ? 1 : 3;
        uint8_t v = ch[0].wr[2];
        if (ch[0].wr[9] & 0x10) {       // status high
            unsigned r = ((s & 1) << 2) | (s & 2) | ((s >> 2) & 1);
            return (v & 0x8f) | (r << 4);
        }
        return (v & 0xf1) | (s << 1);
    }
    uint8_t read(unsigned r) {
        Chan &c = ch[(r & 2) ? 0 : 1];
        bool a = r & 2;
        if (r & 1) {                    // data
            uint8_t v = 0;
            if (!c.rx.empty()) { v = c.rx.front(); c.rx.pop_front(); }
            if (trace) fprintf(stderr, "zs: read data %c -> %02x\n", a ? 'A' : 'B', v);
            c.rxip = !c.rx.empty() && (c.wr[1] & 0x18);
            return v;
        }
        unsigned p = c.ptr;
        c.ptr = 0;
        if (trace && p > 0) fprintf(stderr, "zs: %c read RR%d\n", a ? 'A' : 'B', p);
        switch (p) {
        case 0: case 4:
            return 0x04 | 0x08 | 0x20 | (c.rx.empty() ? 0 : 1) | 0x40 |
                   ((a && cycles < brk_until) ? 0x80 : 0);
        case 1: case 5: return 0x01;    // all sent
        case 2: case 6: return a ? ch[0].wr[2] : rr2b();
        case 3: case 7: return a ? rr3() : 0;
        case 8: {                       // receive data
            uint8_t v = c.rx.empty() ? 0 : c.rx.front();
            if (!c.rx.empty()) c.rx.pop_front();
            return v;
        }
        case 10: case 14: return 0;
        case 12: return c.wr[12];       // baud rate constant reads back
        case 13: return c.wr[13];
        case 15: case 11: return c.wr[15] & 0xfa;
        default: return 0;
        }
    }
    void write(unsigned r, uint8_t v) {
        Chan &c = ch[(r & 2) ? 0 : 1];
        bool a = r & 2;
        if (r & 1) {                    // data
            if (a && !console) {        // a Sun-2 keyboard is on the line
                if (v == 0x01) { rxput(0xff); rxput(0x02); rxput(0x7f); }
            }
            else if (a) {
                v &= 0x7f;
                if (v && v != '\r' && v != 0x7f) { putchar(v); fflush(stdout); }
                recent += (char)v;
                if (recent.size() > 4096) recent.erase(0, 2048);
                txcount++;
            }
            if (c.wr[1] & 0x02) c.txip = true;  // empty again at once
            return;
        }
        unsigned p = c.ptr;
        c.ptr = 0;
        if (p == 0) {
            c.ptr = v & 7;
            switch ((v >> 3) & 7) {
            case 1: c.ptr |= 8; break;          // point high
            case 2: c.extip = false; break;     // reset ext/status
            case 5: c.txip = false; break;      // reset tx int pending
            default: break;
            }
            return;
        }
        if (trace) fprintf(stderr, "zs: %c WR%d <- %02x\n", a ? 'A' : 'B', p, v);
        if (p == 2 || p == 9)
            ch[0].wr[p] = ch[1].wr[p] = v;      // shared registers
        else
            c.wr[p] = v;
        if (p == 9 && (v & 0xc0)) {             // channel / hardware reset
            for (int i = 0; i < 2; i++)
                if ((v & 0xc0) == 0xc0 || ((v & 0x80) && i == 0) ||
                    ((v & 0x40) && i == 1))
                    ch[i].txip = ch[i].rxip = ch[i].extip = false;
        }
        if (p == 1) {
            if (!(v & 0x02)) c.txip = false;
            c.rxip = !c.rx.empty() && (v & 0x18);
        }
    }
};

// ---------------------------------------------------------------------
// Am9513 timer.  Port 0 = data, 1 = command.  Counters 1-5; the output
// of counter 1 is the level 7 interrupt and of counter 2 level 5.  Only
// what the Sun software uses: count down from the load register at a
// selected rate, reload at terminal count, toggle or pulse the output.
// ---------------------------------------------------------------------
struct Am9513 {
    uint16_t mode[6], load[6], hold[6], cnt[6], mm;
    bool armed[6], out[6];
    unsigned dp;                        // data pointer
    bool bytehi;
    unsigned presc;
    Am9513() : mm(0), dp(0), bytehi(false), presc(0) {
        for (int i = 0; i < 6; i++)
            mode[i] = load[i] = hold[i] = cnt[i] = 0, armed[i] = out[i] = false;
    }
    bool irq7() { return out[1]; }
    bool irq5() { return out[2]; }
    uint16_t *reg() {
        unsigned g = dp & 7, e = (dp >> 3) & 3;
        if (g >= 1 && g <= 5)
            return e == 0 ? &mode[g] : e == 1 ? &load[g] : &hold[g];
        if (g == 7 && e == 2) return &mm;
        return 0;
    }
    void next() {
        unsigned g = dp & 7, e = (dp >> 3) & 3;
        if (g >= 1 && g <= 5) {         // element cycle within a group
            if (e < 2) dp += 8;
            else dp = (dp & ~0x1f) | ((g == 5) ? 1 : g + 1);
        }
    }
    uint16_t read(unsigned port) {
        if (port) {                     // status: outputs in bits 1-5
            uint16_t s = 0;
            for (int i = 1; i <= 5; i++) s |= out[i] << i;
            return s | 0xff00;
        }
        uint16_t *r = reg(), v = r ? *r : 0;
        next();
        return v;
    }
    void write(unsigned port, uint16_t v) {
        if (trace && (v & 0xff) != 0xe1 && (v & 0xff) != 0xe2)
            fprintf(stderr, "timer: write %s %04x (dp %02x)\n", port ? "cmd" : "data", v, dp);
        if (!port) {
            uint16_t *r = reg();
            if (r) *r = v;
            next();
            return;
        }
        v &= 0xff;
        if (v < 0x20) { dp = v; return; }       // load data pointer
        unsigned sel = v & 0x1f;
        switch (v >> 5) {
        case 1:                                 // arm
            for (int i = 1; i <= 5; i++) if (sel & (1 << (i - 1))) armed[i] = true;
            break;
        case 2:                                 // load
            for (int i = 1; i <= 5; i++) if (sel & (1 << (i - 1))) cnt[i] = load[i];
            break;
        case 3:                                 // load and arm
            for (int i = 1; i <= 5; i++)
                if (sel & (1 << (i - 1))) cnt[i] = load[i], armed[i] = true;
            break;
        case 4:                                 // disarm and save
        case 6:                                 // disarm
            for (int i = 1; i <= 5; i++) if (sel & (1 << (i - 1))) armed[i] = false;
            /* fall through */
        case 5:                                 // save to hold
            if ((v >> 5) != 6)
                for (int i = 1; i <= 5; i++) if (sel & (1 << (i - 1))) hold[i] = cnt[i];
            break;
        case 7:
            if ((v & 0xf8) == 0xe8 || (v & 0xf8) == 0xe0) {
                unsigned n = v & 7;             // set / clear output n
                if (n >= 1 && n <= 5) out[n] = (v & 0x08);
            } else if (v == 0xff) {             // master reset
                for (int i = 1; i <= 5; i++)
                    mode[i] = 0x0b00, load[i] = hold[i] = 0, armed[i] = out[i] = false;
                mm = 0;
            }
            break;
        }
    }
    // The chip is clocked at 19.6608 MHz / 4 on a real Sun-2; counters
    // use that (F1) divided by 16 per frequency step.  Here one F1
    // period is taken to be two CPU clocks.
    void tick() {
        presc++;
        if (presc & 1) return;
        unsigned f1 = presc >> 1;
        for (int i = 1; i <= 5; i++) {
            if (!armed[i]) continue;
            unsigned src = (mode[i] >> 8) & 15;
            if (src < 11 || src > 15) continue;
            unsigned sh = (src - 11) * 4;
            if (f1 & ((1u << sh) - 1)) continue;
            if (--cnt[i] == 0) {
                cnt[i] = load[i];
                unsigned oc = mode[i] & 7;
                if (oc == 2) out[i] = !out[i];          // TC toggled
                else if (oc == 1) out[i] = true;        // active high pulse
                if (!(mode[i] & 0x20)) armed[i] = false; // count once
            }
        }
    }
};

// ---------------------------------------------------------------------
// MM58167 time of day clock: reads as a fixed date, never interrupts
// ---------------------------------------------------------------------
struct Tod {
    uint8_t r[32];
    Tod() {
        memset(r, 0, sizeof r);
        r[2] = 0x00; r[3] = 0x30; r[4] = 0x12; r[5] = 0x04; r[6] = 0x03;
        r[7] = 0x12;                    // 3 December, 12:30:00
    }
    uint8_t read(unsigned i) { return r[i]; }
    void write(unsigned i, uint8_t v) { r[i] = v; }
};

// ---------------------------------------------------------------------
// SCSI devices and the Sun-2 "sc" host adapter
// ---------------------------------------------------------------------
struct ScsiDev {
    virtual ~ScsiDev() {}
    bool present;
    uint8_t sense[4];
    ScsiDev() : present(false) { memset(sense, 0, 4); }
    // execute cdb.  For data out, "out" holds the data; for data in the
    // device fills "in".  Returns the status byte.  need_out is set
    // (and nothing done) when the command wants data first.
    virtual uint8_t command(const uint8_t *cdb, std::vector<uint8_t> &in,
                            const std::vector<uint8_t> *out,
                            size_t &need_out) = 0;
};

struct Disk : ScsiDev {
    FILE *f;
    Disk() : f(0) {}
    void open(const char *name) {
        f = fopen(name, "r+b");
        if (!f) f = fopen(name, "rb");
        if (!f) { perror(name); exit(1); }
        present = true;
    }
    uint8_t command(const uint8_t *c, std::vector<uint8_t> &in,
                    const std::vector<uint8_t> *out, size_t &need_out) {
        uint32_t lba = ((c[1] & 0x1f) << 16) | (c[2] << 8) | c[3];
        uint32_t n = c[4] ? c[4] : 256;
        switch (c[0]) {
        case 0x00: case 0x01: case 0x04: case 0x0b: case 0x1b: case 0x07:
            sense[0] = 0;               // test ready, rezero, format, seek
            return 0;
        case 0x03:                      // request sense
            in.assign(sense, sense + 4);
            if (c[4] > 4) in.resize(c[4], 0);
            memset(sense, 0, 4);
            return 0;
        case 0x08:                      // read
            in.assign(n * 512, 0);
            fseek(f, (long)lba * 512, SEEK_SET);
            if (fread(&in[0], 1, n * 512, f)) {}
            sense[0] = 0;
            return 0;
        case 0x0a:                      // write
            if (!out) { need_out = n * 512; return 0; }
            fseek(f, (long)lba * 512, SEEK_SET);
            fwrite(&(*out)[0], 1, out->size(), f);
            fflush(f);
            sense[0] = 0;
            return 0;
        case 0x15: case 0xc2:           // mode select
            if (!out) { need_out = c[4]; return 0; }
            return 0;
        case 0x1a:                      // mode sense
            in.assign(c[4], 0);
            return 0;
        default:
            if (trace) fprintf(stderr, "disk: command %02x\n", c[0]);
            sense[0] = 0x20;            // invalid command
            return 2;
        }
    }
};

struct Tape : ScsiDev {
    std::vector<std::string> files;
    size_t fileno;
    long pos;
    Tape() : fileno(0), pos(0) {}
    void open(const char *list) {
        std::string s(list);
        size_t a = 0;
        while (a <= s.size()) {
            size_t b = s.find(',', a);
            if (b == std::string::npos) b = s.size();
            files.push_back(s.substr(a, b - a));
            a = b + 1;
        }
        present = true;
    }
    uint8_t command(const uint8_t *c, std::vector<uint8_t> &in,
                    const std::vector<uint8_t> *out, size_t &need_out) {
        uint32_t n = (c[2] << 16) | (c[3] << 8) | c[4];
        switch (c[0]) {
        case 0x00:
            return 0;
        case 0x01:                      // rewind
            fileno = 0; pos = 0;
            return 0;
        case 0x03: {                    // request sense (MT-02 extended)
            in.assign(c[4] ? c[4] : 4, 0);
            in[0] = 0x70;
            if (in.size() > 2) in[2] = sense[2];
            if (in.size() > 7) in[7] = in.size() - 8;
            memset(sense, 0, 4);
            return 0;
        }
        case 0x08: {                    // read: always 512 byte blocks
            size_t want = n * 512;
            in.assign(want, 0);
            size_t got = 0;
            if (fileno < files.size()) {
                FILE *f = fopen(files[fileno].c_str(), "rb");
                if (f) {
                    fseek(f, pos, SEEK_SET);
                    got = fread(&in[0], 1, want, f);
                    fclose(f);
                }
            }
            pos += got;
            if (got < want) {           // filemark: next file
                in.resize(got);
                fileno++; pos = 0;
                sense[2] = 0x80;
                return 2;
            }
            return 0;
        }
        case 0x11: {                    // space
            int32_t cnt = n;
            if (cnt & 0x800000) cnt |= ~0xffffff;
            if ((c[1] & 3) == 1) {      // filemarks
                long nf = (long)fileno + cnt;
                fileno = nf < 0 ? 0 : nf;
                pos = 0;
            } else
                pos += cnt * 512L;
            return 0;
        }
        case 0x0a: case 0x10:           // write, write filemarks: ignored
            if (c[0] == 0x0a && !out) { need_out = n * 512; return 0; }
            return 0;
        case 0x15:
            if (!out) { need_out = c[4]; return 0; }
            return 0;
        case 0x1a:
            in.assign(c[4], 0);
            return 0;
        case 0x0d: case 0x19: case 0x1b: case 0x17: case 0x16:
            return 0;                   // QIC-02 format, erase, load, ...
        default:
            if (trace) fprintf(stderr, "tape: command %02x\n", c[0]);
            sense[2] = 5;
            return 2;
        }
    }
};

// The "sc" board gives software the SCSI bus almost directly: a data
// register, a register whose access handshakes one byte, and an
// interface control register with the bus signals.  This model keeps
// the bus phase itself and plays the target.
struct Sc {
    enum { FREE, SEL, CMD, DOUT, DIN, STAT, MSGIN };
    enum { ICR_PARERR = 0x8000, ICR_BUSERR = 0x4000, ICR_ODD = 0x2000,
           ICR_IRQ = 0x1000, ICR_REQ = 0x0800, ICR_MSG = 0x0400,
           ICR_CD = 0x0200, ICR_IO = 0x0100, ICR_PAR = 0x0080,
           ICR_BSY = 0x0040, ICR_SEL = 0x0020, ICR_RST = 0x0010,
           ICR_PE = 0x0008, ICR_WORD = 0x0004, ICR_DMA = 0x0002,
           ICR_IE = 0x0001 };
    Disk disk;
    Tape tape;
    int phase;
    ScsiDev *dev;
    uint8_t data_out;                   // last byte written to the data reg
    uint16_t icr_rw;                    // the writable ICR bits
    bool irq_req, buserr_f;
    uint32_t dma_addr;
    uint16_t dma_count;                 // as written (ones complement)
    uint8_t cdb[12];
    unsigned cdblen, cdbpos;
    std::vector<uint8_t> din, dout;
    size_t dpos, need;
    uint8_t status, din_status;

    Sc() : phase(FREE), dev(0), data_out(0), icr_rw(0), irq_req(false),
           buserr_f(false), dma_addr(0), dma_count(0), cdblen(0), cdbpos(0),
           dpos(0), need(0), status(0), din_status(0) {}

    bool irq() { return irq_req && (icr_rw & ICR_IE); }

    uint16_t signals() {
        switch (phase) {
        case CMD:   return ICR_BSY | ICR_REQ | ICR_CD;
        case DOUT:  return ICR_BSY | ICR_REQ;
        case DIN:   return ICR_BSY | ICR_REQ | ICR_IO;
        case STAT:  return ICR_BSY | ICR_REQ | ICR_CD | ICR_IO;
        case MSGIN: return ICR_BSY | ICR_REQ | ICR_CD | ICR_IO | ICR_MSG;
        default:    return 0;
        }
    }
    void to_status(uint8_t st) {
        status = st;
        phase = STAT;
        irq_req = true;
    }
    void execute() {
        din.clear();
        need = 0;
        uint8_t st;
        if ((cdb[1] >> 5) != 0 && cdb[0] != 0x03) {     // only LUN 0 exists
            dev->sense[0] = 0x25;
            st = 2;
        } else
            st = dev->command(cdb, din, 0, need);
        dpos = 0;
        din_status = st;
        if (need) { dout.clear(); phase = DOUT; }
        else if (!din.empty()) phase = DIN;
        else to_status(st);
        if (trace)
            fprintf(stderr, "scsi: %ld cdb %02x %02x %02x %02x %02x %02x -> %s %zu\n", cycles,
                    cdb[0], cdb[1], cdb[2], cdb[3], cdb[4], cdb[5],
                    need ? "out" : din.empty() ? "status" : "in",
                    need ? need : din.size());
    }
    // one byte moves in the current phase; returns the byte for input
    uint8_t handshake(uint8_t out) {
        uint8_t v = 0;
        switch (phase) {
        case CMD:
            if (cdbpos == 0)
                cdblen = (out >> 5) == 0 ? 6 : (out >> 5) == 1 ? 10 : 6;
            cdb[cdbpos++] = out;
            if (cdbpos >= cdblen)
                execute();
            break;
        case DOUT:
            dout.push_back(out);
            if (dout.size() >= need) {
                size_t n2 = 0;
                to_status(dev->command(cdb, din, &dout, n2));
            }
            break;
        case DIN:
            v = din[dpos++];
            if (dpos >= din.size())
                to_status(din_status);
            break;
        case STAT:
            v = status;
            phase = MSGIN;
            break;
        case MSGIN:
            v = 0;                      // command complete
            phase = FREE;
            dev = 0;
            break;
        }
        return v;
    }
    void select() {
        uint8_t id = data_out & 0x7f;   // bit 7 would be the host
        ScsiDev *d = (id == 0x01) ? (ScsiDev *)&disk :
                     (id == 0x10) ? (ScsiDev *)&tape : 0;
        if (phase == FREE && d && d->present) {
            dev = d;
            phase = CMD;
            cdbpos = 0;
        }
    }
    // DMA runs in a data phase when enabled
    void poll() {
        if (!(icr_rw & ICR_DMA) || (phase != DIN && phase != DOUT))
            return;
        uint16_t count = ~dma_count;
        while (count && (phase == DIN || phase == DOUT)) {
            uint8_t b = 0;
            if (phase == DIN) {
                b = handshake(0);
                if (!dvma_rw(dma_addr, true, b)) { buserr_f = true; break; }
            } else {
                if (!dvma_rw(dma_addr, false, b)) { buserr_f = true; break; }
                handshake(b);
            }
            dma_addr++;
            count--;
        }
        dma_count = ~count;
        if (count == 0 || buserr_f || phase == STAT)
            irq_req = true;
    }
    uint16_t read(unsigned reg, bool uds, bool lds) {
        switch (reg) {
        case 0x0:                       // data
            if (phase == DIN || phase == DOUT) return handshake(0) << 8;
            return (phase == STAT ? status : 0) << 8;
        case 0x2:                       // cmd_stat
            return handshake(0) << 8;
        case 0x4: {
            uint16_t v = signals() | icr_rw | (irq_req ? ICR_IRQ : 0) |
                         (buserr_f ? ICR_BUSERR : 0);
            irq_req = false;
            return v;
        }
        case 0x8: return dma_addr >> 16;
        case 0xa: return dma_addr;
        case 0xc: return dma_count;
        }
        return 0;
    }
    void write(unsigned reg, bool uds, bool lds, uint16_t v) {
        switch (reg) {
        case 0x0:
            data_out = v >> 8;
            if (phase == DOUT) handshake(v >> 8);
            else if (icr_rw & ICR_SEL) select();
            break;
        case 0x2:
            handshake(v >> 8);
            break;
        case 0x4:
            irq_req = false;
            if (v & ICR_RST) {
                phase = FREE; dev = 0; buserr_f = false;
            }
            if (v & ICR_SEL)
                select();
            icr_rw = v & 0x003f;
            break;
        case 0x8: dma_addr = (dma_addr & 0xffff) | (v << 16); break;
        case 0xa: dma_addr = (dma_addr & 0xffff0000) | v; break;
        case 0xc: dma_count = v; buserr_f = false; break;
        }
    }
};

#endif
