//
// ie_wire.h - the other end of the Ethernet cable, for ../cpu/sim
//
// Stands where the transceiver is: every bit time it is given TXD and
// RTS\ and gives RXD, CRS\ and CDT\.  It puts the frames the board
// sends back together (preamble, start delimiter, CRC), lists them and
// can write them to a pcap file, and it is a small host of its own
// (02:60:8c:00:00:02, 192.9.200.2 unless told otherwise) that
//
//   - answers ARP requests for its address and ICMP echo requests
//   - with ping_count set: once it has heard from the other side, asks
//     for its Ethernet address (ARP) and then sends that many ICMP echo
//     requests, a tenth of a second apart, and reports the replies
//
#include <cstdio>
#include <cstdint>
#include <cstring>
#include <deque>
#include <vector>

struct EtherWire {
    typedef std::vector<uint8_t> Frame;

    uint8_t  mac[6];
    uint32_t ip;                    // ours
    uint32_t peer_ip;
    uint8_t  peer_mac[6];
    bool     heard, have_mac;
    int      ping_count, ping_sent, ping_ok;
    long     now, next_at;          // bit times (100 ns); the caller may
                                    // move now forward
    FILE     *pcap;
    bool     quiet_log;
    int      frames_in, frames_bad, frames_out, collisions;

    // from the board
    bool     in, sfd, last;
    int      nbits;
    uint8_t  sh;
    Frame    rxf;

    // to the board
    std::deque<Frame> q;
    std::vector<uint8_t> bits;
    size_t   pos;
    bool     sending;
    long     idle;
    int      cdt;

    EtherWire() : ip(0xc009c802), peer_ip(0), heard(false), have_mac(false),
                  ping_count(0), ping_sent(0), ping_ok(0), now(0), next_at(0),
                  pcap(0), quiet_log(false), frames_in(0), frames_bad(0),
                  frames_out(0), collisions(0), in(false), sfd(false),
                  last(false), nbits(0), sh(0), pos(0), sending(false),
                  idle(0), cdt(0) {
        static const uint8_t m[6] = { 0x02, 0x60, 0x8c, 0x00, 0x00, 0x02 };
        memcpy(mac, m, 6);
    }

    static uint32_t crc32(const uint8_t *p, size_t n) {
        uint32_t c = 0xffffffff;
        for (size_t i = 0; i < n; i++) {
            c ^= p[i];
            for (int k = 0; k < 8; k++)
                c = (c & 1) ? (c >> 1) ^ 0xedb88320 : c >> 1;
        }
        return ~c;
    }
    static uint16_t cksum(const uint8_t *p, size_t n) {
        uint32_t s = 0;
        for (size_t i = 0; i + 1 < n; i += 2) s += (p[i] << 8) | p[i + 1];
        if (n & 1) s += p[n - 1] << 8;
        while (s >> 16) s = (s & 0xffff) + (s >> 16);
        return ~s;
    }
    static uint32_t get32(const uint8_t *p) {
        return (p[0] << 24) | (p[1] << 16) | (p[2] << 8) | p[3];
    }
    static void put32(uint8_t *p, uint32_t v) {
        p[0] = v >> 24; p[1] = v >> 16; p[2] = v >> 8; p[3] = v;
    }

    bool busy() const {
        return in || sending || !q.empty() ||
               (ping_count && heard && ping_sent < ping_count);
    }

    void open_pcap(const char *name) {
        pcap = fopen(name, "wb");
        if (!pcap) { perror(name); return; }
        uint32_t h[6] = { 0xa1b2c3d4, 0x00040002, 0, 0, 65535, 1 };
        fwrite(h, 4, 6, pcap);
    }
    void record(const Frame &f) {
        if (!pcap) return;
        uint32_t h[4] = { (uint32_t)(now / 10000000),
                          (uint32_t)(now % 10000000) / 10,
                          (uint32_t)f.size(), (uint32_t)f.size() };
        fwrite(h, 4, 4, pcap);
        fwrite(f.data(), 1, f.size(), pcap);
        fflush(pcap);
    }

    void describe(const char *dir, const Frame &f) {
        if (quiet_log) return;
        unsigned type = (f[12] << 8) | f[13];
        printf("[ie %8.3fs %s %3zu bytes %02x:%02x:%02x:%02x:%02x:%02x > "
               "%02x:%02x:%02x:%02x:%02x:%02x ", now / 1e7, dir, f.size(),
               f[6], f[7], f[8], f[9], f[10], f[11],
               f[0], f[1], f[2], f[3], f[4], f[5]);
        if (type == 0x0806 && f.size() >= 42)
            printf("ARP %s %d.%d.%d.%d -> %d.%d.%d.%d]\n",
                   f[21] == 1 ? "request" : "reply",
                   f[28], f[29], f[30], f[31], f[38], f[39], f[40], f[41]);
        else if (type == 0x0800 && f.size() >= 34)
            printf("IP proto %d %d.%d.%d.%d -> %d.%d.%d.%d]\n", f[23],
                   f[26], f[27], f[28], f[29], f[30], f[31], f[32], f[33]);
        else
            printf("type %04x]\n", type);
        fflush(stdout);
    }

    // queue a frame for the board (padded to the minimum)
    void send(Frame f) {
        while (f.size() < 60) f.push_back(0);
        describe("<-", f);
        record(f);
        frames_out++;
        q.push_back(f);
    }

    void send_arp(int op, const uint8_t *tmac, uint32_t tip) {
        Frame f(42);
        static const uint8_t bc[6] = { 255, 255, 255, 255, 255, 255 };
        memcpy(&f[0], op == 1 ? bc : tmac, 6);
        memcpy(&f[6], mac, 6);
        f[12] = 0x08; f[13] = 0x06;
        f[14] = 0; f[15] = 1; f[16] = 0x08; f[17] = 0; f[18] = 6; f[19] = 4;
        f[20] = 0; f[21] = op;
        memcpy(&f[22], mac, 6); put32(&f[28], ip);
        if (op == 2) memcpy(&f[32], tmac, 6);
        put32(&f[38], tip);
        send(f);
    }

    void send_echo(int type, uint32_t dst, const uint8_t *dmac, unsigned id,
                   unsigned seq, const uint8_t *data, size_t n) {
        Frame f(14 + 20 + 8 + n);
        memcpy(&f[0], dmac, 6); memcpy(&f[6], mac, 6);
        f[12] = 0x08; f[13] = 0x00;
        uint8_t *iph = &f[14];
        iph[0] = 0x45; iph[1] = 0;
        iph[2] = (28 + n) >> 8; iph[3] = 28 + n;
        iph[4] = seq >> 8; iph[5] = seq; iph[6] = iph[7] = 0;
        iph[8] = 64; iph[9] = 1; iph[10] = iph[11] = 0;
        put32(iph + 12, ip); put32(iph + 16, dst);
        uint16_t c = cksum(iph, 20);
        iph[10] = c >> 8; iph[11] = c;
        uint8_t *ic = &f[34];
        ic[0] = type; ic[1] = 0; ic[2] = ic[3] = 0;
        ic[4] = id >> 8; ic[5] = id; ic[6] = seq >> 8; ic[7] = seq;
        if (n) memcpy(ic + 8, data, n);
        c = cksum(ic, 8 + n);
        ic[2] = c >> 8; ic[3] = c;
        send(f);
    }

    // a whole frame from the board, CRC still on it
    void received() {
        if (rxf.empty() && nbits == 0)
            return;                             // RTS\ without a frame
        if (rxf.size() < 64 || nbits != 0 ||
            crc32(rxf.data(), rxf.size() - 4) != get32rev(&rxf[rxf.size() - 4])) {
            frames_bad++;
            if (!quiet_log)
                printf("[ie -> bad frame: %zu bytes, %d bits over]\n",
                       rxf.size(), nbits);
            return;
        }
        Frame f(rxf.begin(), rxf.end() - 4);
        frames_in++;
        describe("->", f);
        record(f);
        unsigned type = (f[12] << 8) | f[13];
        if (type == 0x0806 && f[21] == 1) {
            uint32_t sip = get32(&f[28]), tip = get32(&f[38]);
            if (sip && !heard) {
                heard = true;
                peer_ip = sip;
                next_at = now + 500000;         // 50 ms
            }
            if (tip == ip)
                send_arp(2, &f[22], sip);
        }
        else if (type == 0x0806 && f[21] == 2) {
            if (get32(&f[28]) == peer_ip) {
                memcpy(peer_mac, &f[22], 6);
                have_mac = true;
                next_at = now + 100000;
            }
        }
        else if (type == 0x0800 && f[23] == 1 && get32(&f[30]) == ip) {
            size_t ihl = (f[14] & 15) * 4, tot = (f[16] << 8) | f[17];
            if (tot < ihl + 8 || 14 + tot > f.size()) return;
            const uint8_t *ic = &f[14 + ihl];
            size_t n = tot - ihl - 8;
            unsigned id = (ic[4] << 8) | ic[5], seq = (ic[6] << 8) | ic[7];
            if (ic[0] == 8)
                send_echo(0, get32(&f[26]), &f[6], id, seq, ic + 8, n);
            else if (ic[0] == 0) {
                bool good = cksum(ic, 8 + n) == 0;
                for (size_t i = 0; i < n; i++)
                    if (ic[8 + i] != (uint8_t)(seq * 16 + i)) good = false;
                if (good) ping_ok++;
                printf("[ie: echo reply %d from %d.%d.%d.%d, %zu bytes%s]\n",
                       seq, f[26], f[27], f[28], f[29], n,
                       good ? "" : ", DAMAGED");
                fflush(stdout);
            }
        }
    }
    static uint32_t get32rev(const uint8_t *p) {
        return p[0] | (p[1] << 8) | (p[2] << 16) | ((uint32_t)p[3] << 24);
    }

    void timers() {
        if (!ping_count || !heard || now < next_at || ping_sent >= ping_count)
            return;
        if (!have_mac) {
            send_arp(1, 0, peer_ip);
            next_at = now + 5000000;            // again in half a second
        } else {
            uint8_t d[56];
            ping_sent++;
            for (int i = 0; i < 56; i++) d[i] = ping_sent * 16 + i;
            send_echo(8, peer_ip, peer_mac, 0x1234, ping_sent, d, 56);
            next_at = now + 1000000;
        }
    }

    // one bit time
    void bit(int txd, int rts_n, int &rxd, int &crs_n, int &cdt_n) {
        now++;
        // what the board sends
        if (!rts_n) {
            if (!in) {
                in = true; sfd = false; last = false; nbits = 0;
                rxf.clear();
            }
            if (!sfd) {
                if (last && txd) sfd = true;
                last = txd;
            } else {
                sh = (sh >> 1) | (txd ? 0x80 : 0);
                if (++nbits == 8) { rxf.push_back(sh); nbits = 0; }
            }
        } else if (in) {
            in = false;
            received();
        }
        timers();

        // what we send
        if (sending && !rts_n) {                // both at once
            sending = false;
            cdt = 40;
            collisions++;
        }
        idle = (!rts_n || sending) ? 0 : idle + 1;
        if (!sending && !q.empty() && idle > 120) {
            const Frame &f = q.front();
            bits.clear();
            for (int i = 0; i < 62; i++) bits.push_back(~i & 1);
            bits.push_back(1); bits.push_back(1);
            uint32_t c = crc32(f.data(), f.size());
            for (size_t i = 0; i < f.size() + 4; i++) {
                uint8_t b = i < f.size() ? f[i] : c >> (8 * (i - f.size()));
                for (int k = 0; k < 8; k++) bits.push_back((b >> k) & 1);
            }
            pos = 0;
            sending = true;
        }
        if (sending) {
            rxd = bits[pos++];
            crs_n = 0;
            if (pos == bits.size()) {
                sending = false;
                q.pop_front();
            }
        } else {
            rxd = txd;                          // the board hears itself
            crs_n = rts_n;
        }
        cdt_n = cdt ? 0 : 1;
        if (cdt) cdt--;
    }
};
