; BLAKE2b (RFC 7693), unkeyed, 1..64 byte output. argon2 is its only user.

%include "macros.inc"
%include "crypto.inc"

extern mem_copy

section .rodata
align 8
blake2b_iv:
    dq 0x6a09e667f3bcc908, 0xbb67ae8584caa73b, 0x3c6ef372fe94f82b, 0xa54ff53a5f1d36f1
    dq 0x510e527fade682d1, 0x9b05688c2b3e6c1f, 0x1f83d9abfb41bd6b, 0x5be0cd19137e2179
; message word order for rounds 0..11
sigma:
    db  0, 1, 2, 3, 4, 5, 6, 7, 8, 9,10,11,12,13,14,15
    db 14,10, 4, 8, 9,15,13, 6, 1,12, 0, 2,11, 7, 5, 3
    db 11, 8,12, 0, 5, 2,15,13,10,14, 3, 6, 7, 1, 9, 4
    db  7, 9, 3, 1,13,12,11,14, 2, 6, 5,10, 4, 0,15, 8
    db  9, 0, 5, 7, 2, 4,10,15,14, 1,11,12, 6, 8, 3,13
    db  2,12, 6,10, 0,11, 8, 3, 4,13, 7, 5,15,14, 1, 9
    db 12, 5, 1,15,14,13, 4,10, 0, 7, 6, 3, 9, 2, 8,11
    db 13,11, 7,14,12, 1, 3, 9, 5, 0,15, 4, 8, 6, 2,10
    db  6,15,14, 9,11, 3, 0, 8,12, 2,13, 7, 1, 4,10, 5
    db 10, 2, 8, 4, 7, 6, 1, 5,15,11, 9,14, 3,12,13, 0
    db  0, 1, 2, 3, 4, 5, 6, 7, 8, 9,10,11,12,13,14,15
    db 14,10, 4, 8, 9,15,13, 6, 1,12, 0, 2,11, 7, 5, 3
sigma_end:

section .text

; G on work words a, b, c, d with the k-th message pair of this round.
; rsi = message block, r8 = sigma row, rsp = v[16]
%macro G 5
    mov rax, [rsp + 8 * %1]
    mov rbx, [rsp + 8 * %2]
    mov rcx, [rsp + 8 * %3]
    mov rdx, [rsp + 8 * %4]
    movzx r9d, byte [r8 + 2 * %5]
    add rax, rbx
    add rax, [rsi + 8 * r9]
    xor rdx, rax
    ror rdx, 32
    add rcx, rdx
    xor rbx, rcx
    ror rbx, 24
    movzx r9d, byte [r8 + 2 * %5 + 1]
    add rax, rbx
    add rax, [rsi + 8 * r9]
    xor rdx, rax
    ror rdx, 16
    add rcx, rdx
    xor rbx, rcx
    ror rbx, 63
    mov [rsp + 8 * %1], rax
    mov [rsp + 8 * %2], rbx
    mov [rsp + 8 * %3], rcx
    mov [rsp + 8 * %4], rdx
%endmacro

; compress(ctx in rdi, block in rsi, last in edx)
compress:
    push rbx
    sub rsp, 128
    xor ecx, ecx
.load:
    mov rax, [rdi + BLAKE2B.h + 8 * rcx]
    mov [rsp + 8 * rcx], rax
    lea rax, [blake2b_iv]
    mov rax, [rax + 8 * rcx]
    mov [rsp + 64 + 8 * rcx], rax
    inc ecx
    cmp ecx, 8
    jb .load
    mov rax, [rdi + BLAKE2B.t]
    xor [rsp + 8 * 12], rax
    test edx, edx
    jz .rounds
    not qword [rsp + 8 * 14]
.rounds:
    lea r8, [sigma]
    lea r10, [sigma_end]
.round:
    G 0, 4, 8, 12, 0
    G 1, 5, 9, 13, 1
    G 2, 6, 10, 14, 2
    G 3, 7, 11, 15, 3
    G 0, 5, 10, 15, 4
    G 1, 6, 11, 12, 5
    G 2, 7, 8, 13, 6
    G 3, 4, 9, 14, 7
    add r8, 16
    cmp r8, r10
    jb .round
    xor ecx, ecx
.fold:
    mov rax, [rsp + 8 * rcx]
    xor rax, [rsp + 64 + 8 * rcx]
    xor [rdi + BLAKE2B.h + 8 * rcx], rax
    inc ecx
    cmp ecx, 8
    jb .fold
    add rsp, 128
    pop rbx
    ret

; blake2b_init(ctx, outlen)
FUNC blake2b_init
    mov [rdi + BLAKE2B.outlen], rsi
    mov qword [rdi + BLAKE2B.t], 0
    mov qword [rdi + BLAKE2B.fill], 0
    lea rdx, [blake2b_iv]
    xor ecx, ecx
.load:
    mov rax, [rdx + 8 * rcx]
    mov [rdi + BLAKE2B.h + 8 * rcx], rax
    inc ecx
    cmp ecx, 8
    jb .load
    mov rax, 0x01010000             ; fanout 1, depth 1, no key
    or rax, rsi
    xor [rdi + BLAKE2B.h], rax
    ret

; blake2b_update(ctx, data, len)
; A full buffer is compressed only once more input shows it is not the last.
FUNC blake2b_update
    push rbx
    push r12
    push r13
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
.loop:
    test r13, r13
    jz .out
    cmp qword [rbx + BLAKE2B.fill], 128
    jb .absorb
    add qword [rbx + BLAKE2B.t], 128
    mov rdi, rbx
    lea rsi, [rbx + BLAKE2B.buf]
    xor edx, edx
    call compress
    mov qword [rbx + BLAKE2B.fill], 0
.absorb:
    mov rax, 128
    sub rax, [rbx + BLAKE2B.fill]
    cmp rax, r13
    cmova rax, r13
    mov rdi, rbx
    add rdi, [rbx + BLAKE2B.fill]
    add rdi, BLAKE2B.buf
    mov rsi, r12
    mov rcx, rax
    rep movsb
    add [rbx + BLAKE2B.fill], rax
    add r12, rax
    sub r13, rax
    jmp .loop
.out:
    pop r13
    pop r12
    pop rbx
    ret

; blake2b_final(ctx, out)
FUNC blake2b_final
    push rbx
    push r12
    mov rbx, rdi
    mov r12, rsi
    mov rax, [rbx + BLAKE2B.fill]
    add [rbx + BLAKE2B.t], rax
    lea rdi, [rbx + BLAKE2B.buf + rax]
    mov ecx, 128
    sub rcx, rax
    xor eax, eax
    rep stosb
    mov rdi, rbx
    lea rsi, [rbx + BLAKE2B.buf]
    mov edx, 1
    call compress
    mov rdi, r12
    lea rsi, [rbx + BLAKE2B.h]
    mov rdx, [rbx + BLAKE2B.outlen]
    call mem_copy
    pop r12
    pop rbx
    ret
