; Randomness from getrandom(2).

%include "macros.inc"

section .rodata
charset: db "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789"
CHARSET_LEN equ $ - charset
CHARSET_MAX equ 256 - (256 % CHARSET_LEN)

section .text

; random_bytes(buf, len) -> 0 | -errno
FUNC random_bytes
    mov r8, rdi
    mov r9, rsi
.loop:
    test r9, r9
    jz .done
    mov rdi, r8
    mov rsi, r9
    xor edx, edx
    SYSCALL SYS_getrandom
    cmp rax, -EINTR
    je .loop
    test rax, rax
    js .out
    add r8, rax
    sub r9, rax
    jmp .loop
.done:
    xor eax, eax
.out:
    ret

; random_chars(buf, len) -> 0 | -errno
; Letters and digits, rejecting bytes that would bias the choice (the same
; method as upstream's randomCharacters).
FUNC random_chars
    push rbx
    push r12
    push r13
    sub rsp, 64
    mov rbx, rdi
    mov r12, rsi
.refill:
    test r12, r12
    jz .done
    mov rdi, rsp
    mov esi, 64
    call random_bytes
    test rax, rax
    js .out
    xor r13d, r13d
.next:
    cmp r13d, 64
    je .refill
    test r12, r12
    jz .done
    movzx eax, byte [rsp + r13]
    inc r13d
    cmp eax, CHARSET_MAX
    jae .next
    xor edx, edx
    mov ecx, CHARSET_LEN
    div ecx
    lea rax, [charset]
    mov al, [rax + rdx]
    mov [rbx], al
    inc rbx
    dec r12
    jmp .next
.done:
    xor eax, eax
.out:
    add rsp, 64
    pop r13
    pop r12
    pop rbx
    ret
