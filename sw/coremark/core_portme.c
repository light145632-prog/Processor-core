// Время считается в тактах, "секунда" равна миллиону тактов. Поэтому строка
// Iterations/Sec в отчёте CoreMark - это сразу CoreMark/МГц.
#include "coremark.h"

#define TICKS_PER_SEC 1000000u

volatile ee_s32 seed1_volatile = 0x0;
volatile ee_s32 seed2_volatile = 0x0;
volatile ee_s32 seed3_volatile = 0x66;
volatile ee_s32 seed4_volatile = ITERATIONS;
volatile ee_s32 seed5_volatile = 0;
ee_u32 default_num_contexts = 1;

static uint32_t t0, t1;
void       start_time(void) { t0 = csr_read(mcycle); }
void       stop_time(void)  { t1 = csr_read(mcycle); }
CORE_TICKS get_time(void)   { return t1 - t0; }
secs_ret   time_in_secs(CORE_TICKS ticks) { return ticks / TICKS_PER_SEC; }

void portable_init(core_portable *p, int *argc, char *argv[]) {
  (void)argc; (void)argv;
  p->portable_id = 1;
}
void portable_fini(core_portable *p) {
  p->portable_id = 0;
  const uint32_t score = ITERATIONS * 1000000u / (get_time() / 100);
  printf("CoreMark/MHz (simulation): %u.%02u\n", score / 100, score % 100);
}
