# Что происходит до main: регистры, стек, обнуление .bss. После main - выход.
  .section .text.start
  .globl _start
_start:
  .irp r, 1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
  li x\r, 0
  .endr
  .option push
  .option norelax
  la gp, __global_pointer$
  .option pop
  la sp, __stack_top
  la t0, trap_entry
  csrw mtvec, t0
  la t0, __bss_start
  la t1, __bss_end
1:
  bgeu t0, t1, 2f
  sw zero, 0(t0)
  addi t0, t0, 4
  j 1b
2:
  call main
  call exit
3:
  j 3b

# Прерывание: сохранить всё, что вправе испортить функция на C, и вызвать trap_handler
  .balign 4
trap_entry:
  addi sp, sp, -64
  sw x1, 0(sp)
  sw x5, 4(sp)
  sw x6, 8(sp)
  sw x7, 12(sp)
  sw x10, 16(sp)
  sw x11, 20(sp)
  sw x12, 24(sp)
  sw x13, 28(sp)
  sw x14, 32(sp)
  sw x15, 36(sp)
  sw x16, 40(sp)
  sw x17, 44(sp)
  sw x28, 48(sp)
  sw x29, 52(sp)
  sw x30, 56(sp)
  sw x31, 60(sp)
  csrr a0, mcause
  csrr a1, mepc
  call trap_handler
  csrw mepc, a0
  lw x1, 0(sp)
  lw x5, 4(sp)
  lw x6, 8(sp)
  lw x7, 12(sp)
  lw x10, 16(sp)
  lw x11, 20(sp)
  lw x12, 24(sp)
  lw x13, 28(sp)
  lw x14, 32(sp)
  lw x15, 36(sp)
  lw x16, 40(sp)
  lw x17, 44(sp)
  lw x28, 48(sp)
  lw x29, 52(sp)
  lw x30, 56(sp)
  lw x31, 60(sp)
  addi sp, sp, 64
  mret
