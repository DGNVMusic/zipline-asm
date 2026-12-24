; Shared by every translation unit.
;
; Conventions:
;   * arguments in rdi, rsi, rdx, rcx, r8, r9; result in rax (and rdx)
;   * rbx, rbp, r12-r15 are callee-saved, everything else is scratch
;   * strings are (pointer, length) pairs, NUL-terminated only for the kernel
;   * failures return a negative errno in rax
;   * the direction flag is always clear

default rel

%include "syscalls.inc"

section .note.GNU-stack noalloc noexec nowrite progbits
section .text

; Arguments must already be in rdi, rsi, rdx, r10, r8, r9.
; The kernel clobbers rax, rcx and r11.
%macro SYSCALL 1
    mov eax, %1
    syscall
%endmacro

%macro FUNC 1
global %1:function
%1:
%endmacro

; LSTR name, "text"  ->  name (the bytes) and name_len
%macro LSTR 2+
%1: db %2
%1_len equ $ - %1
%endmacro
