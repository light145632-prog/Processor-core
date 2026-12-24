// Эталонная модель RV32IM: выполняет по одной команде, просто и без оптимизаций.
// Написана по спецификации независимо от RTL; ядро сверяется с ней после
// каждой завершённой команды.
#pragma once
#include <cstdint>
#include <algorithm>
#include <cstring>
#include <unordered_map>
#include <vector>

constexpr uint32_t RAM_BASE = 0x80000000u;
constexpr uint32_t RAM_SIZE = 4u << 20;
constexpr uint32_t IO_BASE  = 0x10000000u;   // см. IO_* в tb.cpp
constexpr uint32_t IO_SIZE  = 0x100u;

inline bool in_ram(uint32_t a) { return a - RAM_BASE < RAM_SIZE; }
inline bool in_io(uint32_t a)  { return a - IO_BASE < IO_SIZE; }

struct Retired {           // что видно снаружи после одной команды
  uint32_t pc = 0, insn = 0, npc = 0;
  bool     trap = false;
  uint32_t rd = 0, rd_val = 0;
  uint32_t mem_addr = 0, mem_wdata = 0;
  uint32_t rmask = 0, wmask = 0;
};

struct Iss {
  uint32_t x[32] = {};
  uint32_t pc = RAM_BASE;
  std::vector<uint8_t> ram = std::vector<uint8_t>(RAM_SIZE);

  bool     mie = false, mpie = false;
  uint32_t ie = 0, tvec = 0, scratch = 0, epc = 0, cause = 0, tval = 0, hartid = 0;
  uint64_t instret = 0;

  // Значения, которые модель знать не может, приходят от ядра:
  // счётчик тактов, состояние линий прерываний, чтение устройств.
  uint32_t outside = 0;
  bool     used_outside = false;

  uint32_t load32(uint32_t a) const {
    uint32_t v; std::memcpy(&v, &ram[a - RAM_BASE], 4); return v;
  }

  // До FENCE.I ядро вправе выполнять старую версию только что изменённой
  // команды. Помним прежние значения слов, записанных с последней FENCE.I.
  std::unordered_map<uint32_t, std::vector<uint32_t>> stale;

  uint32_t fetch(uint32_t seen) {
    const uint32_t now = load32(pc);
    if (seen == now) return now;
    auto it = stale.find(pc);
    if (it != stale.end() && std::count(it->second.begin(), it->second.end(), seen)) return seen;
    return now;
  }

  void enter(uint32_t c, uint32_t at, uint32_t val, bool irq) {
    epc = at & ~3u; cause = (irq ? 0x80000000u : 0) | c; tval = val;
    mpie = mie; mie = false;
    pc = (tvec & ~3u) + ((irq && (tvec & 1)) ? 4 * c : 0);
  }

  bool csr_read(uint32_t a, uint32_t &v) {
    v = 0;
    switch (a) {
      case 0x300: v = 0x1800u | (mpie << 7) | (mie << 3); return true;
      case 0x301: v = 0x40001100u; return true;
      case 0x304: v = ie; return true;
      case 0x305: v = tvec; return true;
      case 0x310: case 0x320: return true;
      case 0x340: v = scratch; return true;
      case 0x341: v = epc; return true;
      case 0x342: v = cause; return true;
      case 0x343: v = tval; return true;
      case 0x344: case 0xB00: case 0xB80: case 0xC00: case 0xC80:
        v = outside; used_outside = true; return true;
      case 0xB02: case 0xC02: v = uint32_t(instret); return true;
      case 0xB82: case 0xC82: v = uint32_t(instret >> 32); return true;
      case 0xF11: case 0xF12: case 0xF15: return true;
      case 0xF13: v = 0x00010000u; return true;
      case 0xF14: v = hartid; return true;
    }
    return (a >= 0xB03 && a <= 0xB1F) || (a >= 0xB83 && a <= 0xB9F) || (a >= 0x323 && a <= 0x33F);
  }

  bool instret_written = false;
  void csr_write(uint32_t a, uint32_t v) {
    switch (a) {
      case 0x300: mie = v >> 3 & 1; mpie = v >> 7 & 1; break;
      case 0x304: ie = v & 0x888u; break;
      case 0x305: tvec = (v & ~3u) | ((v & 3) == 1 ? 1 : 0); break;
      case 0x340: scratch = v; break;
      case 0x341: epc = v & ~3u; break;
      case 0x342: cause = v & 0x8000000Fu; break;
      case 0x343: tval = v; break;
      case 0xB02: instret = (instret & ~0xFFFFFFFFull) | v; instret_written = true; break;
      case 0xB82: instret = (instret & 0xFFFFFFFFull) | (uint64_t(v) << 32); instret_written = true; break;
    }
  }

  // seen - команда, которую в этот момент выполнило ядро
  Retired step(uint32_t seen) {
    Retired r;
    r.pc = pc;
    used_outside = instret_written = false;
    auto trap = [&](uint32_t c, uint32_t val) {
      r.trap = true; enter(c, r.pc, val, false); r.npc = pc; return r;
    };

    if (!in_ram(pc)) return trap(1, 0);
    const uint32_t i = r.insn = fetch(seen);
    const uint32_t rd = i >> 7 & 31, f3 = i >> 12 & 7, rs1 = i >> 15 & 31, rs2 = i >> 20 & 31, f7 = i >> 25;
    const uint32_t a = x[rs1], b = x[rs2];
    const int32_t  sa = int32_t(a), sb = int32_t(b);
    const int32_t  imm_i = int32_t(i) >> 20;
    const int32_t  imm_s = (int32_t(i) >> 25) * 32 + int32_t(rd);
    const int32_t  imm_b = int32_t((i >> 31 ? 0xFFFFF000u : 0) | (i & 0x80) << 4 | (i >> 20 & 0x7E0) | (i >> 7 & 0x1E));
    const int32_t  imm_j = int32_t((i >> 31 ? 0xFFF00000u : 0) | (i & 0xFF000) | (i >> 9 & 0x800) | (i >> 20 & 0x7FE));
    uint32_t next = pc + 4, val = 0;
    bool wr = true;

    switch (i & 0x7F) {
      case 0x37: val = i & 0xFFFFF000u; break;
      case 0x17: val = pc + (i & 0xFFFFF000u); break;
      case 0x6F:
        next = pc + uint32_t(imm_j); val = pc + 4;
        if (next & 2) return trap(0, next);
        break;
      case 0x67:
        if (f3) return trap(2, 0);
        next = (a + uint32_t(imm_i)) & ~1u; val = pc + 4;
        if (next & 2) return trap(0, next);
        break;
      case 0x63: {
        bool t;
        switch (f3) {
          case 0: t = a == b; break;  case 1: t = a != b; break;
          case 4: t = sa < sb; break; case 5: t = sa >= sb; break;
          case 6: t = a < b; break;   case 7: t = a >= b; break;
          default: return trap(2, 0);
        }
        wr = false;
        if (t) { next = pc + uint32_t(imm_b); if (next & 2) return trap(0, next); }
        break;
      }
      case 0x03: {
        static const int size[8] = {1, 2, 4, 0, 1, 2, 0, 0};
        if (!size[f3]) return trap(2, 0);
        const uint32_t ad = a + uint32_t(imm_i);
        if (ad & uint32_t(size[f3] - 1)) return trap(4, ad);
        if (!in_ram(ad) && !in_io(ad)) return trap(5, ad);
        uint32_t w;
        if (in_io(ad)) { w = outside; used_outside = true; }
        else w = load32(ad & ~3u);
        w >>= 8 * (ad & 3);
        val = f3 == 0 ? uint32_t(int8_t(w)) : f3 == 1 ? uint32_t(int16_t(w)) :
              f3 == 4 ? (w & 0xFF) : f3 == 5 ? (w & 0xFFFF) : w;
        r.mem_addr = ad & ~3u; r.rmask = ((1u << size[f3]) - 1) << (ad & 3);
        break;
      }
      case 0x23: {
        if (f3 > 2) return trap(2, 0);
        const uint32_t n = 1u << f3, ad = a + uint32_t(imm_s);
        if (ad & (n - 1)) return trap(6, ad);
        if (!in_ram(ad) && !in_io(ad)) return trap(7, ad);
        wr = false;
        r.mem_addr = ad & ~3u; r.wmask = ((1u << n) - 1) << (ad & 3); r.mem_wdata = b << (8 * (ad & 3));
        if (in_ram(ad)) {
          if (((ad - RAM_BASE) & 0xFFFFF) < 0x20000) stale[ad & ~3u].push_back(load32(ad & ~3u));
          std::memcpy(&ram[ad - RAM_BASE], &b, n);
        }
        break;
      }
      case 0x13:
        switch (f3) {
          case 0: val = a + uint32_t(imm_i); break;
          case 1: if (f7) return trap(2, 0); val = a << rs2; break;
          case 2: val = sa < imm_i; break;
          case 3: val = a < uint32_t(imm_i); break;
          case 4: val = a ^ uint32_t(imm_i); break;
          case 5:
            if (f7 == 0) val = a >> rs2;
            else if (f7 == 0x20) val = uint32_t(sa >> rs2);
            else return trap(2, 0);
            break;
          case 6: val = a | uint32_t(imm_i); break;
          case 7: val = a & uint32_t(imm_i); break;
        }
        break;
      case 0x33:
        if (f7 == 1) {
          const bool ovf = a == 0x80000000u && b == 0xFFFFFFFFu;
          switch (f3) {
            case 0: val = a * b; break;
            case 1: val = uint32_t(uint64_t(int64_t(sa) * int64_t(sb)) >> 32); break;
            case 2: val = uint32_t(uint64_t(int64_t(sa) * int64_t(uint64_t(b))) >> 32); break;
            case 3: val = uint32_t((uint64_t(a) * uint64_t(b)) >> 32); break;
            case 4: val = !b ? ~0u : ovf ? a : uint32_t(sa / sb); break;
            case 5: val = !b ? ~0u : a / b; break;
            case 6: val = !b ? a : ovf ? 0 : uint32_t(sa % sb); break;
            case 7: val = !b ? a : a % b; break;
          }
        } else if (f7 == 0) {
          switch (f3) {
            case 0: val = a + b; break;  case 1: val = a << (b & 31); break;
            case 2: val = sa < sb; break; case 3: val = a < b; break;
            case 4: val = a ^ b; break;  case 5: val = a >> (b & 31); break;
            case 6: val = a | b; break;  case 7: val = a & b; break;
          }
        } else if (f7 == 0x20 && f3 == 0) val = a - b;
        else if (f7 == 0x20 && f3 == 5) val = uint32_t(sa >> (b & 31));
        else return trap(2, 0);
        break;
      case 0x0F:
        if (f3 > 1) return trap(2, 0);
        if (f3 == 1) stale.clear();
        wr = false;
        break;
      case 0x73:
        if (f3 == 0) {
          wr = false;
          if (i == 0x00000073u) return trap(11, 0);
          if (i == 0x00100073u) return trap(3, 0);
          if (i == 0x30200073u) { next = epc; mie = mpie; mpie = true; }
          else if (i != 0x10500073u) return trap(2, 0);
        } else {
          if (f3 == 4) return trap(2, 0);
          const uint32_t csr = i >> 20, src = (f3 & 4) ? rs1 : a;
          const bool w = (f3 & 3) == 1 || rs1 != 0;
          uint32_t old;
          if (!csr_read(csr, old) || (w && (csr >> 10) == 3)) return trap(2, 0);
          if (w) csr_write(csr, (f3 & 3) == 1 ? src : (f3 & 3) == 2 ? old | src : old & ~src);
          val = old;
        }
        break;
      default: return trap(2, 0);
    }

    if (wr && rd) { x[rd] = val; r.rd = rd; r.rd_val = val; }
    pc = r.npc = next;
    if (!instret_written) instret++;
    return r;
  }
};
