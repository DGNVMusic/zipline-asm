; Memory the master and every worker share, mapped before the first fork.
;
; A settings change bumps a generation number; each worker notices before its
; next request and reads the settings again.

%include "macros.inc"

extern runtime_reload

%define SHARED_SIZE 4096

section .bss align=8
shared:  resq 1            ; the mapping, or 0
seen:    resq 1            ; the generation this process has loaded
global on_reload
on_reload: resq 1          ; what else a new set of settings needs

section .text

; shared_init() -> 0 | -errno
FUNC shared_init
    xor edi, edi
    mov esi, SHARED_SIZE
    mov edx, PROT_READ | PROT_WRITE
    mov r10d, MAP_SHARED | MAP_ANONYMOUS
    mov r8, -1
    xor r9d, r9d
    SYSCALL SYS_mmap
    cmp rax, -4095
    jae .out
    mov [shared], rax
    xor eax, eax
.out:
    ret

; settings_changed(): tell every process
FUNC settings_changed
    mov rax, [shared]
    test rax, rax
    jz .out
    lock inc qword [rax]
.out:
    ret

; settings_sync(): load the settings again when they have changed
FUNC settings_sync
    mov rax, [shared]
    test rax, rax
    jz .out
    mov rax, [rax]
    cmp rax, [seen]
    je .out
    push rax
    call runtime_reload
    test rax, rax
    pop rax
    jnz .out                        ; try again on the next request
    mov [seen], rax
    cmp qword [on_reload], 0
    je .out
    jmp [on_reload]
.out:
    ret
