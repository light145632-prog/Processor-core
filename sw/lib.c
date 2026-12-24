#include "tandem.h"

void _Noreturn exit(int code) {
  IO_EXIT = (uint32_t)code;
  for (;;) {}
}

__attribute__((weak)) uint32_t trap_handler(uint32_t cause, uint32_t pc) {
  printf("\nнеожиданное исключение: причина %x, адрес %x\n", cause, pc);
  exit(1);
}

void *memcpy(void *d, const void *s, size_t n) {
  char *a = d; const char *b = s;
  while (n--) *a++ = *b++;
  return d;
}
void *memset(void *d, int c, size_t n) {
  char *a = d;
  while (n--) *a++ = (char)c;
  return d;
}
size_t strlen(const char *s) { size_t n = 0; while (s[n]) n++; return n; }

// Поддерживает %d %u %x %c %s %%, ширину и дополнение нулями
int printf(const char *fmt, ...) {
  va_list ap;
  va_start(ap, fmt);
  int count = 0;
  for (; *fmt; fmt++) {
    if (*fmt != '%') { IO_PUTC = (uint8_t)*fmt; count++; continue; }
    char pad = ' ', buf[12];
    int width = 0, n = 0;
    if (*++fmt == '0') pad = *fmt++;
    while (*fmt >= '0' && *fmt <= '9') width = width * 10 + (*fmt++ - '0');
    while (*fmt == 'l') fmt++;
    switch (*fmt) {
      case 'c': IO_PUTC = (uint8_t)va_arg(ap, int); count++; break;
      case 's': for (const char *s = va_arg(ap, const char *); *s; s++, count++) IO_PUTC = (uint8_t)*s; break;
      case 'd': case 'u': case 'x': {
        uint32_t v = va_arg(ap, uint32_t);
        const uint32_t base = *fmt == 'x' ? 16 : 10;
        const int neg = *fmt == 'd' && (int32_t)v < 0;
        if (neg) v = -v;
        do { buf[n++] = "0123456789abcdef"[v % base]; v /= base; } while (v);
        if (neg) buf[n++] = '-';
        for (int i = n; i < width; i++, count++) IO_PUTC = (uint8_t)pad;
        while (n) { IO_PUTC = (uint8_t)buf[--n]; count++; }
        break;
      }
      default: IO_PUTC = (uint8_t)*fmt; count++;
    }
  }
  va_end(ap);
  return count;
}
