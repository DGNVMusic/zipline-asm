; HMAC (RFC 2104) and PBKDF2 (RFC 8018).

%include "macros.inc"
%include "crypto.inc"

extern hash_init, hash_update, hash_final, hash_oneshot, mem_copy

section .text

; hmac_init(hmac, desc, key, key_len)
FUNC hmac_init
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, HASH_MAX_BLOCK + HASH_MAX_DIGEST
    mov rbx, rdi
    mov r12, rsi                    ; desc
    mov r13, rdx                    ; key
    mov r14, rcx                    ; key length
    mov r15, [r12 + HASHDESC.block]

    cmp r14, r15
    jbe .fits
    mov rdi, r12
    mov rsi, r13
    mov rdx, r14
    lea rcx, [rsp + HASH_MAX_BLOCK]
    call hash_oneshot
    lea r13, [rsp + HASH_MAX_BLOCK]
    mov r14, [r12 + HASHDESC.digest]
.fits:
    mov rdi, rsp
    mov rsi, r13
    mov rdx, r14
    call mem_copy
    mov rdi, rax
    mov rcx, r15
    sub rcx, r14
    xor eax, eax
    rep stosb

    xor ecx, ecx
.ipad:
    xor byte [rsp + rcx], 0x36
    inc rcx
    cmp rcx, r15
    jb .ipad
    lea rdi, [rbx + HMACCTX.inner]
    mov rsi, r12
    call hash_init
    lea rdi, [rbx + HMACCTX.inner]
    mov rsi, rsp
    mov rdx, r15
    call hash_update

    xor ecx, ecx
.opad:
    xor byte [rsp + rcx], 0x36 ^ 0x5c
    inc rcx
    cmp rcx, r15
    jb .opad
    lea rdi, [rbx + HMACCTX.outer]
    mov rsi, r12
    call hash_init
    lea rdi, [rbx + HMACCTX.outer]
    mov rsi, rsp
    mov rdx, r15
    call hash_update

    add rsp, HASH_MAX_BLOCK + HASH_MAX_DIGEST
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; hmac_update(hmac, data, len)
FUNC hmac_update
    jmp hash_update                 ; .inner is at offset 0

; hmac_final(hmac, out)             (the context is spent afterwards)
FUNC hmac_final
    push rbx
    push r12
    sub rsp, HASH_MAX_DIGEST
    mov rbx, rdi
    mov r12, rsi
    mov rsi, rsp
    call hash_final
    lea rdi, [rbx + HMACCTX.outer]
    mov rax, [rbx + HMACCTX.outer + HASHCTX.desc]
    mov rsi, rsp
    mov rdx, [rax + HASHDESC.digest]
    call hash_update
    lea rdi, [rbx + HMACCTX.outer]
    mov rsi, r12
    call hash_final
    add rsp, HASH_MAX_DIGEST
    pop r12
    pop rbx
    ret

; hmac(desc, key, key_len, data, data_len, out)
FUNC hmac
    push rbx
    push r12
    push r13
    sub rsp, HMACCTX_size
    mov rbx, rcx
    mov r12, r8
    mov r13, r9
    mov rcx, rdx
    mov rdx, rsi
    mov rsi, rdi
    mov rdi, rsp
    call hmac_init
    mov rdi, rsp
    mov rsi, rbx
    mov rdx, r12
    call hmac_update
    mov rdi, rsp
    mov rsi, r13
    call hmac_final
    add rsp, HMACCTX_size
    pop r13
    pop r12
    pop rbx
    ret

; pbkdf2(params)
; The key is absorbed once; every iteration starts from a copy of that state.
struc PB
    .base  resb HMACCTX_size
    .work  resb HMACCTX_size
    .u     resb HASH_MAX_DIGEST
    .t     resb HASH_MAX_DIGEST
    .index resd 1
    .pad   resd 1
endstruc

FUNC pbkdf2
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, PB_size
    mov rbx, rdi                    ; params
    mov rax, [rbx + PBKDF2.desc]
    mov r12, [rax + HASHDESC.digest]
    mov r13, [rbx + PBKDF2.out]
    mov r14, [rbx + PBKDF2.out_len]

    lea rdi, [rsp + PB.base]
    mov rsi, rax
    mov rdx, [rbx + PBKDF2.pass]
    mov rcx, [rbx + PBKDF2.pass_len]
    call hmac_init
    mov dword [rsp + PB.index], 0
.block:
    test r14, r14
    jz .done
    inc dword [rsp + PB.index]
    call .restart
    lea rdi, [rsp + PB.work]
    mov rsi, [rbx + PBKDF2.salt]
    mov rdx, [rbx + PBKDF2.salt_len]
    call hmac_update
    mov eax, [rsp + PB.index]
    bswap eax
    mov [rsp + PB.u], eax
    lea rdi, [rsp + PB.work]
    lea rsi, [rsp + PB.u]
    mov edx, 4
    call hmac_update
    lea rdi, [rsp + PB.work]
    lea rsi, [rsp + PB.u]
    call hmac_final
    lea rdi, [rsp + PB.t]
    lea rsi, [rsp + PB.u]
    mov rdx, r12
    call mem_copy

    mov r15, [rbx + PBKDF2.iter]
    dec r15
.iterate:
    test r15, r15
    jz .emit
    call .restart
    lea rdi, [rsp + PB.work]
    lea rsi, [rsp + PB.u]
    mov rdx, r12
    call hmac_update
    lea rdi, [rsp + PB.work]
    lea rsi, [rsp + PB.u]
    call hmac_final
    xor ecx, ecx
.mix:
    mov al, [rsp + PB.u + rcx]
    xor [rsp + PB.t + rcx], al
    inc rcx
    cmp rcx, r12
    jb .mix
    dec r15
    jmp .iterate
.emit:
    mov rdx, r12
    cmp rdx, r14
    cmova rdx, r14
    sub r14, rdx
    mov rdi, r13
    lea rsi, [rsp + PB.t]
    call mem_copy
    mov r13, rax
    jmp .block
.done:
    add rsp, PB_size
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

.restart:                           ; work = base (rsp is 8 lower here)
    lea rsi, [rsp + 8 + PB.base]
    lea rdi, [rsp + 8 + PB.work]
    mov ecx, HMACCTX_size
    rep movsb
    ret
