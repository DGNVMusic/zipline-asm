; Bump allocator with an inaccessible page on both sides.

%include "macros.inc"
%include "structs.inc"

%define PAGE 4096

section .text

; arena_init(arena, size) -> 0 | -errno
FUNC arena_init
    push rbx
    push r12
    mov rbx, rdi
    lea r12, [rsi + PAGE - 1]
    and r12, -PAGE              ; usable size

    xor edi, edi
    lea rsi, [r12 + 2 * PAGE]
    mov edx, PROT_NONE
    mov r10d, MAP_PRIVATE | MAP_ANONYMOUS
    mov r8, -1
    xor r9d, r9d
    SYSCALL SYS_mmap
    cmp rax, -4095
    jae .out

    add rax, PAGE
    mov [rbx + ARENA.base], rax
    mov [rbx + ARENA.cur], rax
    lea rcx, [rax + r12]
    mov [rbx + ARENA.end], rcx

    mov rdi, rax
    mov rsi, r12
    mov edx, PROT_READ | PROT_WRITE
    SYSCALL SYS_mprotect
.out:
    pop r12
    pop rbx
    ret

; arena_alloc(arena, size) -> pointer (16-byte aligned) | -ENOMEM
FUNC arena_alloc
    mov rax, [rdi + ARENA.cur]
    mov rcx, [rdi + ARENA.end]
    sub rcx, rax
    cmp rsi, rcx
    ja .full
    add rsi, 15                 ; cannot pass .end: both bounds are aligned
    and rsi, -16
    add [rdi + ARENA.cur], rsi
    ret
.full:
    mov rax, -ENOMEM
    ret

; arena_reset(arena)
FUNC arena_reset
    mov rax, [rdi + ARENA.base]
    mov [rdi + ARENA.cur], rax
    ret
