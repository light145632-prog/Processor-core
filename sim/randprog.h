// Генератор случайных программ. Смысла в них нет, но они нарочно собраны из
// неудобных для конвейера ситуаций: плотные зависимости, обращения в память
// подряд, циклы, вызовы, ошибочные команды, исключения, правка собственного кода.
#pragma once
#include <random>
#include "iss.h"

struct RandProg {
  std::mt19937 rng;
  std::vector<uint32_t> code;
  static constexpr uint32_t DATA = RAM_BASE + 0x40000;

  explicit RandProg(uint32_t seed) : rng(seed) {}
  uint32_t r(uint32_t n) { return rng() % n; }
  bool     p(uint32_t percent) { return r(100) < percent; }

  // ---- Кодирование -------------------------------------------------------------
  void w(uint32_t i) { code.push_back(i); }
  void R(uint32_t f7, uint32_t b, uint32_t a, uint32_t f3, uint32_t d, uint32_t op = 0x33) {
    w(f7 << 25 | b << 20 | a << 15 | f3 << 12 | d << 7 | op);
  }
  void I(int32_t imm, uint32_t a, uint32_t f3, uint32_t d, uint32_t op = 0x13) {
    w(uint32_t(imm) << 20 | a << 15 | f3 << 12 | d << 7 | op);
  }
  void S(int32_t imm, uint32_t b, uint32_t a, uint32_t f3) {
    w((uint32_t(imm) >> 5 & 127) << 25 | b << 20 | a << 15 | f3 << 12 | (uint32_t(imm) & 31) << 7 | 0x23);
  }
  static uint32_t B(int32_t o, uint32_t b, uint32_t a, uint32_t f3) {
    uint32_t u = uint32_t(o);
    return (u >> 12 & 1) << 31 | (u >> 5 & 63) << 25 | b << 20 | a << 15 | f3 << 12 | (u >> 1 & 15) << 8 | (u >> 11 & 1) << 7 | 0x63;
  }
  static uint32_t J(int32_t o, uint32_t d) {
    uint32_t u = uint32_t(o);
    return (u >> 20 & 1) << 31 | (u >> 1 & 1023) << 21 | (u >> 11 & 1) << 20 | (u >> 12 & 255) << 12 | d << 7 | 0x6F;
  }
  void li(uint32_t d, uint32_t v) {
    w(((v + 0x800) & 0xFFFFF000u) | d << 7 | 0x37);
    I(int32_t(v << 20) >> 20, d, 0, d);
  }

  // ---- Выбор регистров: их мало, чтобы зависимости были частыми ------------------
  // x7 - счётчик циклов, x8/x9 - указатели на данные.
  uint32_t src() { return p(85) ? 10 + r(6) : r(32); }
  uint32_t dst() {
    uint32_t d = p(90) ? 10 + r(6) : r(32);
    return (d >= 7 && d <= 9) ? 0 : d;
  }
  static constexpr uint32_t BR[6] = {0, 1, 4, 5, 6, 7};

  void alu() {
    static constexpr uint32_t f7s[] = {0, 0, 0, 0x20};
    if (p(50)) {
      uint32_t f3 = r(8);
      R((f3 == 0 || f3 == 5) ? f7s[r(4)] : 0, src(), src(), f3, dst());
    } else {
      uint32_t f3 = r(8);
      int32_t imm = f3 == 1 ? int32_t(r(32)) : f3 == 5 ? int32_t(r(32) | (p(50) ? 0x400 : 0))
                  : p(30) ? int32_t(r(3)) - 1 : int32_t(r(4096)) - 2048;
      I(imm, src(), f3, dst());
    }
  }
  void mem() {
    static constexpr uint32_t LD[5] = {0, 1, 2, 4, 5};
    uint32_t base = p(97) ? 8 + r(2) : src();
    if (p(55)) {
      uint32_t f3 = LD[r(5)], sz = 1u << (f3 & 3);
      int32_t off = int32_t(r(64)) - 32;
      if (p(97)) off &= -int32_t(sz);
      I(off, base, f3, dst(), 0x03);
    } else {
      uint32_t f3 = r(3), sz = 1u << f3;
      int32_t off = int32_t(r(64)) - 32;
      if (p(97)) off &= -int32_t(sz);
      S(off, src(), base, f3);
    }
  }
  void csr() {
    static constexpr uint32_t C[] = {0x300, 0x301, 0x304, 0x340, 0x341, 0x342, 0x343, 0x344, 0x310, 0x320, 0xB00, 0xB02,
                                     0xB80, 0xB82, 0xC00, 0xC02, 0xC82, 0xF11, 0xF13, 0xF14, 0xF15, 0xB05, 0x325, 0x7C0, 0x180, 0xC01};
    I(int32_t(C[r(sizeof C / sizeof *C)]), p(40) ? 0 : src(), 1 + r(3) + (p(40) ? 4 : 0), dst(), 0x73);
  }

  void item(int depth) {
    uint32_t k = r(1000);
    if      (k < 430) alu();
    else if (k < 620) mem();
    else if (k < 680) R(1, src(), src(), r(4), dst());             // умножение
    else if (k < 705) R(1, src(), src(), 4 + r(4), dst());         // деление
    else if (k < 750) w((rng() & 0xFFFFF000u) | dst() << 7 | (p(50) ? 0x37 : 0x17));
    else if (k < 850) {                                            // переход вперёд
      int32_t off = 4 * int32_t(1 + r(8)) + (p(1) ? 2 : 0);
      w(B(off, src(), src(), BR[r(6)]));
    } else if (k < 880) w(J(4 * int32_t(1 + r(8)) + (p(1) ? 2 : 0), p(50) ? 1 : p(50) ? 0 : dst()));
    else if (k < 910) {                                            // косвенный переход
      uint32_t t = 10 + r(6);
      w(t << 7 | 0x17);
      if (p(40)) alu();
      I(int32_t(8 + 4 * r(8)) + (p(3) ? int32_t(r(4)) : 0), t, 0, p(50) ? 1 : 0, 0x67);
    } else if (k < 935) {                                          // функция и возврат
      uint32_t n = 1 + r(4);
      size_t call = code.size(); w(0);
      size_t skip = code.size(); w(0);
      code[call] = J(8, 1);
      for (uint32_t q = 0; q < n; q++) p(70) ? alu() : mem();
      I(0, 1, 0, 0, 0x67);                                         // ret -> skip
      code[skip] = J(int32_t(code.size() - skip) * 4, 0);
    } else if (k < 960 && depth < 2) {                             // цикл
      if (depth == 0) {
        I(int32_t(2 + r(12)), 0, 0, 7);
        size_t top = code.size();
        uint32_t n = 1 + r(10);
        for (uint32_t q = 0; q < n; q++) item(2);
        I(-1, 7, 0, 7);
        int32_t back = -4 * int32_t(code.size() - top);
        w(B(back, 0, 7, 1));
      } else alu();
    } else if (k < 975) csr();
    else if (k < 980) I(int32_t(r(256)) - 128, 9, 0, 8);           // подвинуть указатель
    else if (k < 984) w(p(50) ? 0x0FF0000F : 0x0000100F);          // FENCE, FENCE.I
    else if (k < 988) w(p(50) ? 0x73 : 0x00100073);                // ECALL, EBREAK
    else if (k < 991) w(0x30200073);                               // MRET
    else if (k < 994) { li(31, 0x888); I(0x304, 31, 2, 0, 0x73); w(0x10500073); }  // WFI
    else if (k < 997) w(rng());                                    // что попало
    else {                                                         // правка своего кода
      w(30u << 7 | 0x17);
      I(int32_t(4 * r(32)), 30, 2, 29, 0x03);
      S(int32_t(4 * (4 + r(32))), 29, 30, 2);
      w(0x0000100F);
    }
  }

  // ---- Вся программа ---------------------------------------------------------------
  // Тел два, второе - ровно на 1 МБ выше. Предсказатель различает адреса не
  // полностью, и на таком расстоянии путает их: это проверяет, что ядро
  // замечает "переход" на месте обычной команды.
  static constexpr uint32_t FAR = 0x100000;

  void body(uint32_t length, uint32_t other) {
    code.clear();
    while (code.size() < length) item(0);
    code.resize(length);
    for (int q = 0; q < 24; q++) w(0x13);            // сюда попадают переходы за конец
    li(31, other);
    I(0, 31, 0, 0, 0x67);
  }

  void build(std::vector<uint8_t> &ram, uint32_t length) {
    static constexpr uint32_t BODY = 0x280;
    const uint32_t end = BODY + 4 * (length + 27);
    auto put = [&](uint32_t at) { std::memcpy(&ram[at], code.data(), code.size() * 4); };

    // Обработчик: прерывание - вернуться, исключение - перешагнуть команду,
    // а если pc улетел за пределы программы - начать её заново.
    w(J(0x100, 0));                                  // 0x00: сброс
    while (code.size() < 16) w(0x13);
    for (int q = 0; q < 12; q++) w(J(4 * (12 - q), 0));  // 0x40: таблица векторов
    I(0x342, 0, 2, 31, 0x73);                        // 0x70: csrr x31, mcause
    size_t to_out = code.size(); w(0);               //       bltz x31, выход
    I(0x341, 0, 2, 31, 0x73);                        //       csrr x31, mepc
    I(4, 31, 0, 31);
    I(22, 31, 5, 30);                                //       x30 = pc >> 22
    I(-0x200, 30, 0, 30);
    size_t bad1 = code.size(); w(0);                 //       bnez x30, заново
    I(12, 31, 1, 30);
    I(12, 30, 5, 30);                                //       x30 = pc & 0xFFFFF
    li(29, end);
    size_t bad2 = code.size(); w(0);                 //       bgeu x30, x29, заново
    I(BODY, 0, 0, 29);
    size_t good = code.size(); w(0);                 //       bgeu x30, x29, хорошо
    const size_t again = code.size();
    li(31, RAM_BASE + BODY);
    const size_t setepc = code.size();
    I(0x341, 31, 1, 0, 0x73);                        //       csrw mepc, x31
    const size_t out = code.size();
    w(0x30200073);
    auto off = [&](size_t from, size_t to) { return 4 * (int32_t(to) - int32_t(from)); };
    code[to_out] = B(off(to_out, out), 0, 31, 4);
    code[bad1]   = B(off(bad1, again), 0, 30, 1);
    code[bad2]   = B(off(bad2, again), 29, 30, 7);
    code[good]   = B(off(good, setepc), 29, 30, 7);
    if (code.size() > 0x40) { fprintf(stderr, "обработчик не влез\n"); exit(2); }
    while (code.size() < 0x40) w(0x13);

    // 0x100: подготовка
    li(31, RAM_BASE + 0x40 + (p(50) ? 1 : 0));
    I(0x305, 31, 1, 0, 0x73);
    li(31, p(80) ? 0x888 : r(4096)); I(0x304, 31, 1, 0, 0x73);
    for (uint32_t d = 1; d < 31; d++) li(d, p(30) ? r(8) : rng());
    li(7, 0); li(8, DATA + 64); li(9, DATA);
    I(0x300, 8, 6, 0, 0x73);                         // включить прерывания
    if (code.size() > BODY / 4) { fprintf(stderr, "подготовка не влезла\n"); exit(2); }
    while (code.size() < BODY / 4) w(0x13);
    put(0);

    body(length, RAM_BASE + FAR + BODY); put(BODY);
    body(length, RAM_BASE + BODY);       put(FAR + BODY);
    for (uint32_t q = 0; q < 0x400; q++) ram[DATA - RAM_BASE - 0x200 + q] = uint8_t(rng());
  }
};
