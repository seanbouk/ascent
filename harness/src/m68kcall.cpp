// m68kcall: run 68000 routines on the cycle-exact Moira core and report cycles.
//
// Memory is a flat 512KB at address 0, like the Mega CD sub CPU's program RAM.
// Every bus access costs the core's own timing plus an optional number of wait
// states per access for the region it falls in (--wait start:end:n). The default
// is zero wait states everywhere, which is an ASSUMPTION for the sub CPU.
//
// Usage:
//   m68kcall [options] prog.bin prog.sym entry < calls.txt > results.txt
// Options:
//   --load-addr ADDR      where prog.bin goes (default 0x1000)
//   --mem FILE@ADDR       load a data file into RAM before the first call
//   --wait START:END:N    add N wait cycles to each bus access in [START,END)
//   --out ADDR:LEN        after each call, print LEN bytes from ADDR in hex
//   --reset-mem           reload --mem files before every call
//   --profile             at the end, print to stderr the cycles spent in each
//                         code region (from one text symbol to the next)
// prog.sym is `nm` output ("addr type name"); entry is a symbol name or address.
//
// Each input line holds up to 8 data-register values and optionally, after a
// '|', up to 7 address-register values, all in hex (0x optional). Lines that
// start with '#' are skipped. A token @ADDR=HEXBYTES anywhere on the line
// writes those bytes to memory before the call (inputs passed in RAM), and
// !SYMBOL calls another entry point. Memory persists from call to call. For each line the tool sets the registers, calls
// the entry point as if by JSR, runs until it returns, and prints:
//   cycles waits d0 d1 d2 d3 d4 d5 d6 d7 [| out-bytes]
// cycles counts from the first instruction of the routine up to and including
// its final RTS (16 cycles), plus any wait states. waits is the wait-state part.

#include "Moira.h"
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>
#include <map>
#include <fstream>
#include <sstream>
#include <iostream>
#include <algorithm>

using namespace moira;

static const u32 RAM_SIZE = 512 * 1024;
static const u32 HALT_ADDR = 0x0400;   // holds STOP #$2700; calls return here
static const u32 STACK_TOP = RAM_SIZE - 16;

struct Region { u32 start, end; int waits; };

class Machine : public Moira {
public:
    std::vector<u8> ram = std::vector<u8>(RAM_SIZE, 0);
    std::vector<Region> regions;
    mutable i64 waitCycles = 0;

    Machine() { setModel(CPUModel::M68000); }

    void charge(u32 addr) const {
        for (auto &r : regions) if (addr >= r.start && addr < r.end) { waitCycles += r.waits; return; }
    }
    u8 peek8(u32 a) const { return a < RAM_SIZE ? ram[a] : 0xFF; }
    u8 read8(u32 a) const override { charge(a); return peek8(a); }
    u16 read16(u32 a) const override { charge(a); return u16(peek8(a) << 8 | peek8(a + 1)); }
    u32 read32(u32 a) const override { return u32(read16(a)) << 16 | read16(a + 2); }
    void write32(u32 a, u32 v) const override { write16(a, u16(v >> 16)); write16(a + 2, u16(v)); }
    void poke8(u32 a, u8 v) { if (a < RAM_SIZE) ram[a] = v; }
    void write8(u32 a, u8 v) const override { charge(a); const_cast<Machine*>(this)->poke8(a, v); }
    void write16(u32 a, u16 v) const override {
        charge(a); auto m = const_cast<Machine*>(this); m->poke8(a, u8(v >> 8)); m->poke8(a + 1, u8(v));
    }
    void poke32(u32 a, u32 v) { for (int i = 0; i < 4; i++) poke8(a + i, u8(v >> (24 - 8 * i))); }

    bool loadFile(const std::string &path, u32 addr) {
        std::ifstream f(path, std::ios::binary);
        if (!f) return false;
        std::vector<char> buf((std::istreambuf_iterator<char>(f)), {});
        if (addr + buf.size() > RAM_SIZE) return false;
        memcpy(&ram[addr], buf.data(), buf.size());
        return true;
    }
};

static u32 num(const std::string &s) { return (u32)strtoul(s.c_str(), nullptr, 16); }

int main(int argc, char **argv) {
    u32 loadAddr = 0x1000;
    std::vector<std::pair<std::string, u32>> mems;
    std::vector<Region> regions;
    std::vector<std::pair<u32, u32>> outs;
    bool resetMem = false, profile = false;
    std::vector<std::string> pos;
    for (int i = 1; i < argc; i++) {
        std::string a = argv[i];
        auto next = [&]() { if (i + 1 >= argc) { fprintf(stderr, "%s needs a value\n", a.c_str()); exit(2); } return std::string(argv[++i]); };
        if (a == "--load-addr") loadAddr = (u32)strtoul(next().c_str(), nullptr, 0);
        else if (a == "--mem") { auto v = next(); auto at = v.rfind('@'); mems.push_back({v.substr(0, at), (u32)strtoul(v.substr(at + 1).c_str(), nullptr, 0)}); }
        else if (a == "--wait") { auto v = next(); Region r; if (sscanf(v.c_str(), "%x:%x:%d", &r.start, &r.end, &r.waits) != 3) { fprintf(stderr, "bad --wait\n"); return 2; } regions.push_back(r); }
        else if (a == "--out") { auto v = next(); unsigned ad, ln; if (sscanf(v.c_str(), "%x:%x", &ad, &ln) != 2) { fprintf(stderr, "bad --out\n"); return 2; } outs.push_back({ad, ln}); }
        else if (a == "--reset-mem") resetMem = true;
        else if (a == "--profile") profile = true;
        else pos.push_back(a);
    }
    if (pos.size() != 3) { fprintf(stderr, "usage: m68kcall [options] prog.bin prog.sym entry < calls.txt\n"); return 2; }

    Machine m;
    m.regions = regions;
    if (!m.loadFile(pos[0], loadAddr)) { fprintf(stderr, "cannot load %s\n", pos[0].c_str()); return 1; }
    auto loadMems = [&]() { for (auto &[f, ad] : mems) if (!m.loadFile(f, ad)) { fprintf(stderr, "cannot load %s\n", f.c_str()); exit(1); } };
    loadMems();

    std::map<std::string, u32> syms;
    std::vector<std::pair<u32, std::string>> regionsByAddr;
    { std::ifstream f(pos[1]); std::string ad, ty, nm;
      while (f >> ad >> ty >> nm) { syms[nm] = num(ad); if (ty == "t" || ty == "T") regionsByAddr.push_back({num(ad), nm}); } }
    std::sort(regionsByAddr.begin(), regionsByAddr.end());
    std::vector<i64> regionCycles(regionsByAddr.size() + 1, 0);
    auto regionOf = [&](u32 pc) -> size_t {
        size_t lo = 0, hi = regionsByAddr.size();
        while (lo < hi) { size_t mid = (lo + hi) / 2; if (regionsByAddr[mid].first <= pc) lo = mid + 1; else hi = mid; }
        return lo == 0 ? regionsByAddr.size() : lo - 1;
    };
    u32 entry;
    if (syms.count(pos[2])) entry = syms[pos[2]];
    else if (isxdigit((unsigned char)pos[2][0])) entry = num(pos[2]);
    else { fprintf(stderr, "no symbol %s\n", pos[2].c_str()); return 1; }

    // Reset vectors and the halt stub, then reset the CPU once.
    m.poke32(0, STACK_TOP); m.poke32(4, HALT_ADDR);
    m.poke8(HALT_ADDR, 0x4E); m.poke8(HALT_ADDR + 1, 0x72); m.poke8(HALT_ADDR + 2, 0x27); m.poke8(HALT_ADDR + 3, 0x00);
    m.reset();

    std::string line;
    while (std::getline(std::cin, line)) {
        if (line.empty() || line[0] == '#') continue;
        if (resetMem) loadMems();
        // Tokens of the form @ADDR=HEXBYTES write memory before the call;
        // !SYMBOL calls that symbol instead of the default entry point.
        std::string rest;
        u32 callEntry = entry;
        { std::istringstream ts(line); std::string tok;
          while (ts >> tok) {
              if (tok[0] == '!') {
                  auto nm = tok.substr(1);
                  if (!syms.count(nm)) { fprintf(stderr, "no symbol %s\n", nm.c_str()); return 1; }
                  callEntry = syms[nm];
              } else if (tok[0] == '@') {
                  auto eq = tok.find('=');
                  u32 ad = num(tok.substr(1, eq - 1));
                  for (size_t k = eq + 1; k + 1 < tok.size(); k += 2) m.poke8(ad++, (u8)strtoul(tok.substr(k, 2).c_str(), nullptr, 16));
              } else rest += tok + " ";
          } }
        std::string dpart = rest, apart;
        auto bar = rest.find('|');
        if (bar != std::string::npos) { dpart = rest.substr(0, bar); apart = rest.substr(bar + 1); }
        std::istringstream ds(dpart), as(apart);
        std::string t;
        for (int n = 0; n < 8; n++) m.setD(n, 0);
        for (int n = 0; n < 8 && ds >> t; n++) m.setD(n, num(t));
        for (int n = 0; n < 7; n++) m.setA(n, 0);
        for (int n = 0; n < 7 && as >> t; n++) m.setA(n, num(t));

        // Push the halt address as the return address and jump to the routine.
        u32 sp = STACK_TOP - 4;
        m.poke32(sp, HALT_ADDR);
        m.setSR(0x2700);
        m.setA(7, sp);
        m.jump(callEntry);
        i64 c0 = m.getClock();
        m.waitCycles = 0;
        long guard = 0;
        while (m.getPC0() != HALT_ADDR) {
            u32 pc = m.getPC0();
            i64 before = m.getClock() + m.waitCycles;
            m.execute();
            if (profile) regionCycles[regionOf(pc)] += m.getClock() + m.waitCycles - before;
            if (++guard > 50000000) { fprintf(stderr, "routine did not return\n"); return 1; }
        }
        i64 cycles = m.getClock() - c0 + m.waitCycles;
        printf("%lld %lld", (long long)cycles, (long long)m.waitCycles);
        for (int n = 0; n < 8; n++) printf(" %08x", m.getD(n));
        if (!outs.empty()) {
            printf(" |");
            for (auto &[ad, ln] : outs) { printf(" "); for (u32 k = 0; k < ln; k++) printf("%02x", m.peek8(ad + k)); }
        }
        printf("\n");
    }
    if (profile) {
        for (size_t r = 0; r < regionsByAddr.size(); r++)
            if (regionCycles[r]) fprintf(stderr, "PROFILE %s %lld\n", regionsByAddr[r].second.c_str(), (long long)regionCycles[r]);
        if (regionCycles.back()) fprintf(stderr, "PROFILE ? %lld\n", (long long)regionCycles.back());
    }
    return 0;
}
