; Streaming interface for the Merkle-Damgard hashes (SHA-1 and SHA-2).

%include "macros.inc"
%include "crypto.inc"

extern mem_copy

section .text

; hash_init(ctx, desc)
FUNC hash_init
    mov [rdi + HASHCTX.desc], rsi
    mov qword [rdi + HASHCTX.total], 0
    mov rcx, [rsi + HASHDESC.state]
    mov rsi, [rsi + HASHDESC.iv]
    add rdi, HASHCTX.state
    rep movsb
    ret

; hash_update(ctx, data, len)
FUNC hash_update
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov rbx, rdi                ; ctx
    mov r12, rsi                ; data
    mov r13, rdx                ; remaining
    mov rax, [rbx + HASHCTX.desc]
    mov r14, [rax + HASHDESC.block]

    mov r15, [rbx + HASHCTX.total]
    lea rax, [r14 - 1]
    and r15, rax                ; bytes already buffered
    add [rbx + HASHCTX.total], r13

    test r15, r15
    jz .blocks
    mov rax, r14
    sub rax, r15
    cmp rax, r13
    cmova rax, r13              ; take = min(space, remaining)
    lea rdi, [rbx + HASHCTX.buf + r15]
    mov rsi, r12
    mov rcx, rax
    rep movsb
    add r12, rax
    sub r13, rax
    add r15, rax
    cmp r15, r14
    jb .out
    lea rsi, [rbx + HASHCTX.buf]
    call .compress

.blocks:
    cmp r13, r14
    jb .tail
    mov rsi, r12
    call .compress
    add r12, r14
    sub r13, r14
    jmp .blocks
.tail:
    lea rdi, [rbx + HASHCTX.buf]
    mov rsi, r12
    mov rdx, r13
    call mem_copy
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

.compress:                      ; rsi = block
    lea rdi, [rbx + HASHCTX.state]
    mov rax, [rbx + HASHCTX.desc]
    jmp [rax + HASHDESC.compress]

; hash_final(ctx, out)          (the context is spent afterwards)
FUNC hash_final
    push rbx
    push r12
    push r13
    push r14
    mov rbx, rdi
    mov r12, rsi                ; out
    mov rax, [rbx + HASHCTX.desc]
    mov r13, [rax + HASHDESC.block]
    mov r14, [rbx + HASHCTX.total]
    lea rax, [r13 - 1]
    and r14, rax                ; fill

    mov byte [rbx + HASHCTX.buf + r14], 0x80
    inc r14
    mov rax, r13
    shr rax, 3                  ; length field: 8 or 16 bytes
    mov rcx, r13
    sub rcx, rax
    cmp r14, rcx
    jbe .pad
    lea rdi, [rbx + HASHCTX.buf + r14]
    mov rcx, r13
    sub rcx, r14
    xor eax, eax
    rep stosb
    call .compress
    xor r14d, r14d
.pad:
    lea rdi, [rbx + HASHCTX.buf + r14]
    lea rcx, [r13 - 8]
    sub rcx, r14
    xor eax, eax
    rep stosb
    mov rax, [rbx + HASHCTX.total]
    shl rax, 3                  ; bits; totals stay far below 2^61 bytes
    bswap rax
    mov [rbx + HASHCTX.buf + r13 - 8], rax
    call .compress

    mov rax, [rbx + HASHCTX.desc]
    mov rcx, [rax + HASHDESC.digest]
    cmp qword [rax + HASHDESC.word], 8
    je .words8
    xor edx, edx
.words4:
    mov eax, [rbx + HASHCTX.state + rdx]
    bswap eax
    mov [r12 + rdx], eax
    add rdx, 4
    cmp rdx, rcx
    jb .words4
    jmp .out
.words8:
    xor edx, edx
.next8:
    mov rax, [rbx + HASHCTX.state + rdx]
    bswap rax
    mov [r12 + rdx], rax
    add rdx, 8
    cmp rdx, rcx
    jb .next8
.out:
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

.compress:
    lea rdi, [rbx + HASHCTX.state]
    lea rsi, [rbx + HASHCTX.buf]
    mov rax, [rbx + HASHCTX.desc]
    jmp [rax + HASHDESC.compress]

; hash_oneshot(desc, data, len, out)
FUNC hash_oneshot
    push rbx
    push r12
    push r13
    push r14
    sub rsp, HASHCTX_size
    mov rbx, rsi
    mov r12, rdx
    mov r13, rcx
    mov rsi, rdi
    mov rdi, rsp
    call hash_init
    mov rdi, rsp
    mov rsi, rbx
    mov rdx, r12
    call hash_update
    mov rdi, rsp
    mov rsi, r13
    call hash_final
    add rsp, HASHCTX_size
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
