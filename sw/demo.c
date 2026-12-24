// Демонстрация: обычная программа на C, которую выполняет ядро Tandem.
#include "tandem.h"

static uint32_t cyc0, ins0;
static void start(void) { cyc0 = csr_read(mcycle); ins0 = csr_read(minstret); }
static void report(void) {
  const uint32_t c = csr_read(mcycle) - cyc0, n = csr_read(minstret) - ins0;
  const uint32_t ipc = n * 10 / (c / 10);
  printf("   [%u команд за %u тактов: %u.%02u команды за такт]\n\n", n, c, ipc / 100, ipc % 100);
}

// ---- 1. Простые числа ------------------------------------------------------------
static uint8_t composite[100000];
static void primes(void) {
  start();
  uint32_t count = 0, last = 0;
  for (uint32_t i = 2; i < sizeof composite; i++) {
    if (composite[i]) continue;
    count++; last = i;
    for (uint32_t j = i * 2; j < sizeof composite; j += i) composite[j] = 1;
  }
  printf("1. Простых чисел до 100000: %u, самое большое %u\n", count, last);
  report();
}

// ---- 2. Число пи, 95 знаков после запятой, только целые числа ------------------------
static uint32_t rest[336];
static void pi(void) {
  start();
  printf("2. Пи = ");
  const uint32_t len = sizeof rest / sizeof *rest;
  for (uint32_t i = 0; i < len; i++) rest[i] = 2000;
  uint32_t carry = 0;
  for (uint32_t left = len; left >= 14; left -= 14) {
    uint32_t sum = 0;
    for (uint32_t i = left - 1; i > 0; i--) {
      sum = sum * i + rest[i] * 10000;
      rest[i] = sum % (2 * i - 1);
      sum /= 2 * i - 1;
    }
    const uint32_t group = carry + sum / 10000;
    if (left == len) printf("%u.%03u", group / 1000, group % 1000);
    else printf("%04u", group);
    carry = sum % 10000;
  }
  printf("\n");
  report();
}

// ---- 3. Множество Мандельброта в числах с фиксированной точкой ------------------------
static int32_t mul12(int32_t a, int32_t b) { return (int32_t)(((int64_t)a * b) >> 12); }
static void mandelbrot(void) {
  start();
  printf("3. Множество Мандельброта\n");
  for (int32_t y = -10; y <= 10; y++) {
    printf("   ");
    for (int32_t x = -50; x <= 18; x++) {
      const int32_t cr = x * 178, ci = y * 460;
      int32_t zr = 0, zi = 0, n = 0;
      for (; n < 60; n++) {
        const int32_t rr = mul12(zr, zr), ii = mul12(zi, zi);
        if (rr + ii > 4 << 12) break;
        zi = 2 * mul12(zr, zi) + ci;
        zr = rr - ii + cr;
      }
      printf("%c", n == 60 ? '#' : " .,:;-=+*%"[n < 20 ? n / 2 : 9]);
    }
    printf("\n");
  }
  report();
}

// ---- 4. Прерывания по таймеру ------------------------------------------------------------
static volatile uint32_t ticks;
uint32_t trap_handler(uint32_t cause, uint32_t pc) {
  if (cause != 0x80000007u) { printf("неожиданное исключение %x по адресу %x\n", cause, pc); exit(1); }
  ticks++;
  IO_MTIMECMP += 1000;
  return pc;
}
static void timer(void) {
  IO_MTIMECMP = IO_MTIME + 1000;
  IO_MTIMECMPH = 0;
  csr_set(mie, 1 << 7);
  csr_set(mstatus, 1 << 3);
  while (ticks < 5) wait_for_interrupt();
  csr_clear(mstatus, 1 << 3);
  printf("4. Таймер разбудил ядро %u раз\n", ticks);
}

int main(void) {
  printf("\nПрограмма работает на ядре Tandem\n\n");
  primes();
  pi();
  mandelbrot();
  timer();
  printf("\nГотово\n");
  return 0;
}
