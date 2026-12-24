; Process entry point: no libc, so the kernel's stack layout is read directly.

%include "macros.inc"

extern env_init, log_init, config_load, server_run

section .text

global _start:function
_start:
    xor ebp, ebp
    mov rax, [rsp]                  ; argc
    lea rdi, [rsp + rax * 8 + 16]   ; envp
    and rsp, -16
    call env_init
    call log_init
    call config_load
    test rax, rax
    mov edi, 1
    js .exit
    call server_run
    mov edi, eax
.exit:
    SYSCALL SYS_exit_group
