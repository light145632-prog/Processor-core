// Маленькая "стандартная библиотека" для программ, которые запускаются на стенде.
#pragma once
#include <stdarg.h>
#include <stddef.h>
#include <stdint.h>

#define IO(off)      (*(volatile uint32_t *)(0x10000000u + (off)))
#define IO_PUTC      IO(0x00)
#define IO_EXIT      IO(0x04)
#define IO_MTIME     IO(0x08)
#define IO_MTIMECMP  IO(0x10)
#define IO_MTIMECMPH IO(0x14)
#define IO_SOFT_IRQ  IO(0x18)

#define csr_read(name)       ({ uint32_t v_; __asm__ volatile("csrr %0, " #name : "=r"(v_)); v_; })
#define csr_write(name, v)   __asm__ volatile("csrw " #name ", %0" ::"r"(v))
#define csr_set(name, v)     __asm__ volatile("csrs " #name ", %0" ::"r"(v))
#define csr_clear(name, v)   __asm__ volatile("csrc " #name ", %0" ::"r"(v))
#define wait_for_interrupt() __asm__ volatile("wfi")

void _Noreturn exit(int code);
int  printf(const char *fmt, ...);

// Вызывается при исключении или прерывании; возвращает адрес, с которого продолжить.
uint32_t trap_handler(uint32_t cause, uint32_t pc);
