// Стенд для ядра Tandem: память, устройства, прерывания и сверка с эталоном.
//
//   tb программа.elf [ключи]      выполнить программу
//   tb --random СИД КОЛИЧЕСТВО    прогнать случайные программы
//
// Ключи:
//   --stall P      память отвечает с задержкой с вероятностью P %
//   --seed S       начальное значение генератора случайных чисел
//   --max N        ограничение по тактам
//   --no-check     без сверки с эталоном (быстрее)
//   --stats        показать скорость
//   --log N        напечатать первые N завершённых команд
#include <cstdio>
#include <cstdlib>
#include <deque>
#include <fstream>
#include <memory>
#include <string>
#include "Vtandem_core.h"
#include "verilated.h"
#include "iss.h"
#include "randprog.h"

// ---- Устройства ------------------------------------------------------------------
enum : uint32_t {
  IO_PUTC = 0x00, IO_EXIT = 0x04,
  IO_MTIME = 0x08, IO_MTIMEH = 0x0C, IO_CMP = 0x10, IO_CMPH = 0x14, IO_SOFT = 0x18, IO_EXT = 0x1C
};

struct Options {
  uint32_t stall = 0, seed = 1;
  uint64_t max = 200'000'000, log = 0;
  bool     check = true, stats = false, random_irq = false;
};

struct Elf { uint32_t entry = 0, tohost = 0; };

static Elf load_elf(const char *path, std::vector<uint8_t> &ram) {
  std::ifstream f(path, std::ios::binary);
  std::vector<uint8_t> d((std::istreambuf_iterator<char>(f)), {});
  auto u16 = [&](size_t o) { return uint32_t(d.at(o) | d.at(o + 1) << 8); };
  auto u32 = [&](size_t o) { return u16(o) | u16(o + 2) << 16; };
  if (d.size() < 52 || u32(0) != 0x464C457F || d[4] != 1 || u16(18) != 243) {
    fprintf(stderr, "%s: это не 32-битный ELF для RISC-V\n", path); exit(2);
  }
  Elf e; e.entry = u32(24);
  for (uint32_t i = 0, o = u32(28); i < u16(44); i++, o += 32) {
    if (u32(o) != 1) continue;
    const uint32_t off = u32(o + 4), pa = u32(o + 12), n = u32(o + 16);
    if (!n) continue;
    if (!in_ram(pa) || pa - RAM_BASE + n > RAM_SIZE) { fprintf(stderr, "%s: сегмент вне памяти\n", path); exit(2); }
    std::copy_n(d.begin() + off, n, ram.begin() + (pa - RAM_BASE));
  }
  for (uint32_t i = 0, o = u32(32); i < u16(48); i++, o += 40) {   // найти tohost
    if (u32(o + 4) != 2) continue;
    const uint32_t off = u32(o + 16), n = u32(o + 20), str = u32(u32(32) + 40 * u32(o + 24) + 16);
    for (uint32_t s = off; s < off + n; s += 16)
      if (!strcmp(reinterpret_cast<char *>(&d.at(str + u32(s))), "tohost")) e.tohost = u32(s + 4);
  }
  return e;
}

// ---- Модель памяти с задержками ------------------------------------------------------
struct Port {
  struct Item { uint64_t when; uint64_t data; bool err; };
  std::deque<Item> q;
  uint64_t last = 0;
  void add(uint64_t now, uint32_t extra, uint64_t data, bool err) {
    last = std::max(last + 1, now + 1 + extra);     // ответы строго по порядку
    q.push_back({last, data, err});
  }
};

struct Bench {
  VerilatedContext              ctx;
  std::unique_ptr<Vtandem_core> top;
  Options                       opt;
  std::mt19937                  rng;
  std::vector<uint8_t>          ram = std::vector<uint8_t>(RAM_SIZE);
  Iss                           iss;
  Port                          ip, dp;
  uint32_t tohost = 0;

  uint64_t cycle = 0, retired = 0, pairs = 0, misses = 0, traps = 0, irqs = 0;
  uint64_t cmp = ~0ull;        // mtimecmp
  uint32_t soft = 0, ext = 0;
  uint32_t lines_hist = 0;          // по 4 бита на такт: ext, timer, soft
  uint64_t line_since[3] = {};      // с какого такта линия поднята непрерывно (0 - опущена)
  uint64_t must_irq = 0;            // такт, начиная с которого прерывание обязано сработать
  bool     done = false;
  int      code = 0;

  // Обращения, принятые памятью, но ещё не подтверждённые завершённой командой.
  // Лишнего обращения быть не должно: для устройства это побочный эффект.
  struct Access { uint32_t addr; bool we; uint32_t be; };
  std::deque<Access> accesses;

  explicit Bench(const Options &o) : opt(o), rng(o.seed) {
    ctx.randReset(2);               // регистры без сброса стартуют со случайными битами
    ctx.randSeed(int(o.seed & 0x7FFFFFFF) + 1);
    top = std::make_unique<Vtandem_core>(&ctx);
  }

  bool     chance(uint32_t pct) { return pct && rng() % 100 < pct; }
  uint32_t delay() { return chance(opt.stall) ? 1 + rng() % 6 : 0; }

  uint32_t io_read(uint32_t off) {
    switch (off & ~3u) {
      case IO_MTIME:  return uint32_t(cycle);
      case IO_MTIMEH: return uint32_t(cycle >> 32);
      case IO_CMP:    return uint32_t(cmp);
      case IO_CMPH:   return uint32_t(cmp >> 32);
      case IO_SOFT:   return soft;
      case IO_EXT:    return ext;
    }
    return 0;
  }
  void io_write(uint32_t off, uint32_t v) {
    switch (off & ~3u) {
      case IO_PUTC: putchar(int(v & 0xFF)); break;
      case IO_EXIT: done = true; code = int(v); break;
      case IO_CMP:  cmp = (cmp & ~0xFFFFFFFFull) | v; break;
      case IO_CMPH: cmp = (cmp & 0xFFFFFFFFull) | uint64_t(v) << 32; break;
      case IO_SOFT: soft = v & 1; break;
      case IO_EXT:  ext = v & 1; break;
    }
  }

  void accept_data(uint32_t a, bool we, uint32_t be, uint32_t v) {
    const uint32_t extra = delay();
    if (in_io(a)) {
      const uint32_t r = we ? 0 : io_read(a - IO_BASE);
      if (we) io_write(a - IO_BASE, v);
      dp.add(cycle, extra, r, false);
    } else if (in_ram(a)) {
      uint32_t old; std::memcpy(&old, &ram[a - RAM_BASE], 4);
      if (we) {
        uint32_t m = 0;
        for (int i = 0; i < 4; i++) if (be >> i & 1) m |= 0xFFu << (8 * i);
        const uint32_t nv = (old & ~m) | (v & m);
        std::memcpy(&ram[a - RAM_BASE], &nv, 4);
        if (tohost && a == tohost && nv) { done = true; code = nv == 1 ? 0 : int(nv >> 1); }
      }
      dp.add(cycle, extra, we ? rng() : old, false);
    } else dp.add(cycle, extra, rng(), true);
  }

  void drive(Port &p, bool instr) {
    const bool hit = !p.q.empty() && p.q.front().when <= cycle;
    const uint64_t data = hit ? p.q.front().data : (uint64_t(rng()) << 32 | rng());
    const bool err = hit ? p.q.front().err : rng() & 1;
    if (instr) { top->imem_rvalid = hit; top->imem_rdata = data; top->imem_err = err; }
    else       { top->dmem_rvalid = hit; top->dmem_rdata = uint32_t(data); top->dmem_err = err; }
    if (hit) p.q.pop_front();
  }

  [[noreturn]] void fail(const char *what, const Retired &e, int s) {
    fflush(stdout);
    fprintf(stderr, "\nРАСХОЖДЕНИЕ (%s): такт %llu, команда №%llu, слот %d, сид %u, stall %u\n", what,
            (unsigned long long)cycle, (unsigned long long)retired, s, opt.seed, opt.stall);
    auto sel = [&](uint64_t v) { return uint32_t(v >> (32 * s)); };
    fprintf(stderr, "           ядро      эталон\n");
    fprintf(stderr, "  pc       %08x  %08x\n  команда  %08x  %08x\n  след.pc  %08x  %08x\n  trap     %d         %d\n",
            sel(top->rvfi_pc_rdata), e.pc, sel(top->rvfi_insn), e.insn, sel(top->rvfi_pc_wdata), e.npc,
            top->rvfi_trap >> s & 1, e.trap);
    fprintf(stderr, "  rd       x%-2d       x%-2d\n  значение %08x  %08x\n", top->rvfi_rd_addr >> (5 * s) & 31, e.rd,
            sel(top->rvfi_rd_wdata), e.rd_val);
    fprintf(stderr, "  адрес    %08x  %08x\n  маски    r%x w%x     r%x w%x\n", sel(top->rvfi_mem_addr), e.mem_addr,
            top->rvfi_mem_rmask >> (4 * s) & 15, top->rvfi_mem_wmask >> (4 * s) & 15, e.rmask, e.wmask);
    exit(1);
  }

  void check(int s) {
    auto sel = [&](uint64_t v) { return uint32_t(v >> (32 * s)); };
    const uint32_t rm = top->rvfi_mem_rmask >> (4 * s) & 15, wm = top->rvfi_mem_wmask >> (4 * s) & 15;
    const uint32_t insn = sel(top->rvfi_insn);

    // Если команда включила прерывание, а запрос уже давно ждёт, следующей
    // команде завершиться нельзя (WFI - исключение: она завершается первой).
    if (must_irq && line_waiting(must_irq) && insn != 0x10500073) {
      fprintf(stderr, "\nПРЕРЫВАНИЕ ОПОЗДАЛО: такт %llu, сид %u\n", (unsigned long long)cycle, opt.seed);
      exit(1);
    }
    must_irq = 0;

    iss.outside = rm ? sel(top->rvfi_mem_rdata) : sel(top->rvfi_rd_wdata);
    const Retired e = iss.step(insn);
    if (retired < opt.log)
      printf("%8llu  [%d]  %08x: %08x  %s%s", (unsigned long long)cycle, s, e.pc, e.insn, e.trap ? "trap " : "", "");
    if (retired < opt.log) { if (e.rd) printf("x%d=%08x", e.rd, e.rd_val); putchar('\n'); }
    if (e.pc != sel(top->rvfi_pc_rdata))                    fail("адрес команды", e, s);
    const bool fetch_fault = e.trap && iss.cause == 1;
    if (!fetch_fault && e.insn != insn)                     fail("код команды", e, s);
    if (e.trap != bool(top->rvfi_trap >> s & 1))            fail("исключение", e, s);
    if (e.npc != sel(top->rvfi_pc_wdata))                   fail("следующий адрес", e, s);
    if (e.rd != (top->rvfi_rd_addr >> (5 * s) & 31))        fail("номер регистра", e, s);
    if (e.rd && e.rd_val != sel(top->rvfi_rd_wdata))        fail("результат", e, s);
    if (e.rmask != rm || e.wmask != wm)                     fail("маска памяти", e, s);
    if ((rm | wm) && e.mem_addr != sel(top->rvfi_mem_addr)) fail("адрес памяти", e, s);
    for (int i = 0; i < 4; i++)
      if ((wm >> i & 1) && ((e.mem_wdata ^ sel(top->rvfi_mem_wdata)) >> (8 * i) & 0xFF)) fail("данные записи", e, s);
    if (e.trap) traps++;
    if (!e.trap && (insn & 0x7F) == 0x73 && insn != 0x10500073 && cycle > 6 && line_waiting(cycle - 6)) must_irq = cycle - 6;

    // Команда с ошибкой доступа (причины 5 и 7) к памяти обращалась, с остальными - нет
    const bool fault = e.trap && (iss.cause == 5 || iss.cause == 7);
    if (rm || wm || fault) {
      if (accesses.empty()) stray("команда завершилась без обращения в память");
      const Access a = accesses.front(); accesses.pop_front();
      const uint32_t addr = fault ? iss.tval & ~3u : e.mem_addr;
      const bool we = fault ? iss.cause == 7 : wm != 0;
      if (a.addr != addr || a.we != we || (!fault && a.be != (rm | wm))) stray("обращение не совпадает с командой");
    }
  }

  // Есть ли разрешённый запрос, поднятый непрерывно с такта t
  bool line_waiting(uint64_t t) const {
    static const int bit[3] = {3, 7, 11};
    for (int i = 0; i < 3; i++)
      if (iss.mie && (iss.ie >> bit[i] & 1) && line_since[i] && line_since[i] <= t) return true;
    return false;
  }

  [[noreturn]] void stray(const char *what) {
    fprintf(stderr, "\nПАМЯТЬ: %s: такт %llu, сид %u\n", what, (unsigned long long)cycle, opt.seed);
    exit(1);
  }

  void check_irq() {
    // Решение о прерывании принято 3 такта назад по линиям, пришедшим в ядро ещё тактом раньше
    const uint32_t c = top->trace_irq_cause;
    const uint32_t seen = lines_hist >> 12 & 7;
    const uint32_t en = (iss.ie >> 11 & 1) << 2 | (iss.ie >> 7 & 1) << 1 | (iss.ie >> 3 & 1);
    const uint32_t act = seen & en;
    const uint32_t want = act & 4 ? 11 : act & 1 ? 3 : act & 2 ? 7 : 99;
    if (in_ram(iss.pc) && iss.load32(iss.pc) == 0x10500073) {
      fprintf(stderr, "\nПРЕРЫВАНИЕ НА WFI: обработчик вернулся бы в неё снова, такт %llu, сид %u\n", (unsigned long long)cycle, opt.seed);
      exit(1);
    }
    if (!iss.mie || c != want) {
      fprintf(stderr, "\nЛИШНЕЕ ПРЕРЫВАНИЕ: такт %llu, причина %u, ожидалась %u (MIE=%d, сид %u)\n",
              (unsigned long long)cycle, c, want, iss.mie, opt.seed);
      exit(1);
    }
    iss.enter(c, iss.pc, 0, true);
    must_irq = 0;
    irqs++;
  }

  void tick() {
    if (opt.random_irq) {
      // Редкие короткие запросы: линия может погаснуть раньше, чем ядро её заметит
      auto flip = [&](bool on) { return rng() % (on ? 15 : 600) == 0; };
      if (flip(soft)) soft ^= 1;
      if (flip(ext)) ext ^= 1;
      if (flip(cmp == 0)) cmp = ~cmp;
    }
    top->clk = 0;
    drive(ip, true);
    drive(dp, false);
    top->imem_gnt  = !chance(opt.stall);
    top->dmem_gnt  = !chance(opt.stall);
    top->irq_soft  = soft;
    top->irq_timer = cycle >= cmp;
    top->irq_ext   = ext;
    top->eval();

    lines_hist = lines_hist << 4 | top->irq_ext << 2 | top->irq_timer << 1 | top->irq_soft;

    const bool line[3] = {bool(top->irq_soft), bool(top->irq_timer), bool(top->irq_ext)};
    for (int i = 0; i < 3; i++) line_since[i] = !line[i] ? 0 : line_since[i] ? line_since[i] : cycle;

    if (top->rst_n) {
      if (top->imem_req && top->imem_gnt) {
        const uint32_t a = top->imem_addr;
        if (a & 7) { fprintf(stderr, "imem_addr не выровнен\n"); exit(1); }
        uint64_t v = 0;
        if (in_ram(a)) std::memcpy(&v, &ram[a - RAM_BASE], 8);
        ip.add(cycle, delay(), v, !in_ram(a));
      }
      if (top->dmem_req && top->dmem_gnt)
        accept_data(top->dmem_addr, top->dmem_we, top->dmem_be, top->dmem_wdata);

      // Обращение, принятое в этом же такте, принадлежит более молодой команде,
      // поэтому в список оно попадёт после разбора завершённых.
      const uint32_t v = top->rvfi_valid;
      if (v == 2) { fprintf(stderr, "слот 1 завершился без слота 0\n"); exit(1); }
      if (opt.check) {
        if (v & 1) check(0);
        if (v & 2) check(1);
        if (top->trace_irq) check_irq();
        if (accesses.size() > (top->rvfi_valid ? 0u : 1u)) stray("принято обращение, которого нет в программе");
        if (top->dmem_req && top->dmem_gnt)
          accesses.push_back({top->dmem_addr, bool(top->dmem_we), top->dmem_be});
      }
      retired += (v & 1) + (v >> 1);
      pairs   += v >> 1;
      misses  += top->trace_miss;
    }
    top->clk = 1;
    top->eval();
    cycle++;
  }

  void reset(uint32_t hart = 0) {
    top->hart_id = hart;
    top->rst_n = 0;
    for (int i = 0; i < 4; i++) tick();
    top->rst_n = 1;
    iss.ram = ram;
    iss.hartid = hart;
  }

  // Итоговое состояние памяти тоже должно совпасть
  void compare_ram() {
    for (uint32_t i = 0; i < RAM_SIZE; i++)
      if (ram[i] != iss.ram[i]) {
        fprintf(stderr, "\nРАСХОЖДЕНИЕ в памяти: %08x: ядро %02x, эталон %02x, сид %u\n", RAM_BASE + i, ram[i], iss.ram[i], opt.seed);
        exit(1);
      }
  }
};

static int run_elf(const char *path, const Options &o) {
  Bench b(o);
  const Elf e = load_elf(path, b.ram);
  b.tohost = e.tohost;
  if (e.entry != RAM_BASE) { fprintf(stderr, "%s: точка входа должна быть %08x\n", path, RAM_BASE); return 2; }
  b.reset();
  const uint64_t start = b.cycle;
  uint64_t idle = 0, last = 0;
  while (!b.done && b.cycle < o.max) {
    b.tick();
    if (b.retired != last) { last = b.retired; idle = 0; }
    else if (++idle > 100000) { fprintf(stderr, "ядро зависло на такте %llu\n", (unsigned long long)b.cycle); return 3; }
  }
  fflush(stdout);
  if (!b.done) { fprintf(stderr, "не уложилось в %llu тактов\n", (unsigned long long)o.max); return 3; }
  if (o.stats) {
    const double c = double(b.cycle - start), n = double(b.retired);
    fprintf(stderr, "тактов %.0f, команд %.0f, команд за такт %.2f, в парах %.0f%%, промахов предсказателя %.1f на 1000 команд\n",
            c, n, n / c, 200.0 * double(b.pairs) / n, 1000.0 * double(b.misses) / n);
  }
  return b.code;
}

static int run_random(uint32_t seed, uint32_t count) {
  uint64_t insns = 0, cycles = 0, traps = 0, irqs = 0, pairs = 0, misses = 0;
  static const uint32_t stalls[4] = {0, 0, 15, 50};
  for (uint32_t s = seed; s < seed + count; s++) {
    Options o;
    o.seed = s; o.stall = stalls[s % 4]; o.random_irq = s % 3 != 0;
    Bench b(o);
    RandProg g(s);
    g.build(b.ram, 300 + g.r(2000));
    b.reset(s);
    uint64_t idle = 0, last = 0;
    while (b.retired < 20000) {
      b.tick();
      if (b.retired != last) { last = b.retired; idle = 0; }
      else if (++idle > 20000) {
        // WFI при выключенных прерываниях может законно ждать вечно
        if (b.iss.load32(b.iss.pc) == 0x10500073 && !(b.iss.ie && o.random_irq)) break;
        fprintf(stderr, "ядро зависло: сид %u, такт %llu, pc %08x\n", s, (unsigned long long)b.cycle, b.iss.pc);
        return 3;
      }
    }
    // Последняя запись могла попасть в память раньше, чем завершилась её команда
    for (int i = 0; i < 20000 && !b.accesses.empty(); i++) b.tick();
    b.compare_ram();
    insns += b.retired; cycles += b.cycle; traps += b.traps; irqs += b.irqs; pairs += b.pairs; misses += b.misses;
  }
  printf("случайных программ %u: команд %llu, тактов %llu, пар %llu, исключений %llu, прерываний %llu, промахов %llu - расхождений нет\n",
         count, (unsigned long long)insns, (unsigned long long)cycles, (unsigned long long)pairs,
         (unsigned long long)traps, (unsigned long long)irqs, (unsigned long long)misses);
  return 0;
}

double sc_time_stamp() { return 0; }

int main(int argc, char **argv) {
  if (argc == 4 && !strcmp(argv[1], "--random")) return run_random(uint32_t(atoi(argv[2])), uint32_t(atoi(argv[3])));
  Options o;
  const char *path = nullptr;
  for (int i = 1; i < argc; i++) {
    const std::string a = argv[i];
    auto num = [&] { return i + 1 < argc ? strtoull(argv[++i], nullptr, 0) : 0ull; };
    if      (a == "--stall")    o.stall = uint32_t(num());
    else if (a == "--seed")     o.seed = uint32_t(num());
    else if (a == "--max")      o.max = num();
    else if (a == "--log")      o.log = num();
    else if (a == "--no-check") o.check = false;
    else if (a == "--stats")    o.stats = true;
    else if (a[0] != '-')       path = argv[i];
    else { fprintf(stderr, "неизвестный ключ %s\n", a.c_str()); return 2; }
  }
  if (!path) { fprintf(stderr, "использование: tb программа.elf [ключи] | tb --random СИД КОЛИЧЕСТВО\n"); return 2; }
  return run_elf(path, o);
}
