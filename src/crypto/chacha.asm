; ChaCha20, Poly1305 and the AEAD built from them (RFC 8439). The AEAD takes
; the same parameter block as AES-GCM (struct GCM), with .key pointing at the
; 32 key bytes. No branch or memory index depends on a secret.

%include "macros.inc"
%include "crypto.inc"

extern ct_eq

section .rodata align=16
sigma:  db "expand 32-byte k"
rot16:  db 2, 3, 0, 1, 6, 7, 4, 5, 10, 11, 8, 9, 14, 15, 12, 13
rot8:   db 3, 0, 1, 2, 7, 4, 5, 6, 11, 8, 9, 10, 15, 12, 13, 14
one:    dd 1, 0, 0, 0

section .text

%macro ROTL 2                       ; register, bits (by shifting; clobbers xmm4)
    movdqa xmm4, %1
    pslld %1, %2
    psrld xmm4, 32 - %2
    por %1, xmm4
%endmacro

%macro QUARTER 0
    paddd xmm0, xmm1
    pxor xmm3, xmm0
    pshufb xmm3, [rot16]
    paddd xmm2, xmm3
    pxor xmm1, xmm2
    ROTL xmm1, 12
    paddd xmm0, xmm1
    pxor xmm3, xmm0
    pshufb xmm3, [rot8]
    paddd xmm2, xmm3
    pxor xmm1, xmm2
    ROTL xmm1, 7
%endmacro

; chacha_block: state rows in xmm8-xmm11, keystream in xmm0-xmm3
chacha_block:
    movdqa xmm0, xmm8
    movdqa xmm1, xmm9
    movdqa xmm2, xmm10
    movdqa xmm3, xmm11
    mov eax, 10
.round:
    QUARTER
    pshufd xmm1, xmm1, 0x39         ; line the diagonals up in columns
    pshufd xmm2, xmm2, 0x4e
    pshufd xmm3, xmm3, 0x93
    QUARTER
    pshufd xmm1, xmm1, 0x93
    pshufd xmm2, xmm2, 0x4e
    pshufd xmm3, xmm3, 0x39
    dec eax
    jnz .round
    paddd xmm0, xmm8
    paddd xmm1, xmm9
    paddd xmm2, xmm10
    paddd xmm3, xmm11
    ret

; chacha20_xor(key32, counter, nonce12, in, len, out)     (out may equal in)
FUNC chacha20_xor
    sub rsp, 72
    movdqa xmm8, [sigma]
    movdqu xmm9, [rdi]
    movdqu xmm10, [rdi + 16]
    movd xmm11, esi
    pinsrd xmm11, dword [rdx], 1
    pinsrd xmm11, dword [rdx + 4], 2
    pinsrd xmm11, dword [rdx + 8], 3
.next:
    test r8, r8
    jz .done
    call chacha_block
    paddd xmm11, [one]
    cmp r8, 64
    jb .partial
    movdqu xmm4, [rcx]
    pxor xmm0, xmm4
    movdqu xmm4, [rcx + 16]
    pxor xmm1, xmm4
    movdqu xmm4, [rcx + 32]
    pxor xmm2, xmm4
    movdqu xmm4, [rcx + 48]
    pxor xmm3, xmm4
    movdqu [r9], xmm0
    movdqu [r9 + 16], xmm1
    movdqu [r9 + 32], xmm2
    movdqu [r9 + 48], xmm3
    add rcx, 64
    add r9, 64
    sub r8, 64
    jmp .next
.partial:
    movdqu [rsp], xmm0
    movdqu [rsp + 16], xmm1
    movdqu [rsp + 32], xmm2
    movdqu [rsp + 48], xmm3
    xor edx, edx
.byte:
    mov al, [rcx + rdx]
    xor al, [rsp + rdx]
    mov [r9 + rdx], al
    inc rdx
    cmp rdx, r8
    jb .byte
.done:
    add rsp, 72
    ret

; --------------------------------------------------------------- Poly1305 ----

struc POLY
    .h0 resq 1
    .h1 resq 1
    .h2 resq 1
    .r0 resq 1
    .r1 resq 1
    .s1 resq 1                      ; r1 * 5 / 4
    .pad resq 2
endstruc

; poly_init(rdi = POLY, rsi = 32-byte one-time key)
poly_init:
    xor eax, eax
    mov [rdi + POLY.h0], rax
    mov [rdi + POLY.h1], rax
    mov [rdi + POLY.h2], rax
    mov rax, 0x0ffffffc0fffffff
    and rax, [rsi]
    mov [rdi + POLY.r0], rax
    mov rax, 0x0ffffffc0ffffffc
    and rax, [rsi + 8]
    mov [rdi + POLY.r1], rax
    mov rcx, rax
    shr rcx, 2
    add rax, rcx
    mov [rdi + POLY.s1], rax
    mov rax, [rsi + 16]
    mov [rdi + POLY.pad], rax
    mov rax, [rsi + 24]
    mov [rdi + POLY.pad + 8], rax
    ret

; poly_block(rdi = POLY, rsi = 16 bytes, rdx = the bit above them, 1 or 0)
; h = (h + block) * r, partially reduced mod 2^130 - 5
poly_block:
    push rbx
    mov r8, [rdi + POLY.h0]
    mov r9, [rdi + POLY.h1]
    mov r10, [rdi + POLY.h2]
    add r8, [rsi]
    adc r9, [rsi + 8]
    adc r10, rdx

    mov rax, r8                     ; d0 = h0 r0 + h1 s1
    mul qword [rdi + POLY.r0]
    mov r11, rax
    mov rbx, rdx
    mov rax, r9
    mul qword [rdi + POLY.s1]
    add r11, rax
    adc rbx, rdx

    mov rax, r8                     ; d1 = h0 r1 + h1 r0 + h2 s1
    mul qword [rdi + POLY.r1]
    mov r8, rax
    mov rcx, rdx
    mov rax, r9
    mul qword [rdi + POLY.r0]
    add r8, rax
    adc rcx, rdx
    mov rax, [rdi + POLY.s1]
    imul rax, r10
    add r8, rax
    adc rcx, 0

    imul r10, [rdi + POLY.r0]       ; d2 = h2 r0
    add r8, rbx
    adc rcx, 0
    add r10, rcx

    mov rax, r10                    ; 2^130 = 5: fold what is above bit 130
    and rax, -4
    mov rcx, r10
    shr rcx, 2
    add rax, rcx
    and r10, 3
    add r11, rax
    adc r8, 0
    adc r10, 0
    mov [rdi + POLY.h0], r11
    mov [rdi + POLY.h1], r8
    mov [rdi + POLY.h2], r10
    pop rbx
    ret

; poly_padded(rdi = POLY, rsi = data, rdx = len): whole blocks, the last one
; filled with zeros
poly_padded:
    push r12
    push r13
    sub rsp, 24
    mov r12, rsi
    mov r13, rdx
.next:
    cmp r13, 16
    jb .tail
    mov rsi, r12
    mov edx, 1
    call poly_block
    add r12, 16
    sub r13, 16
    jmp .next
.tail:
    test r13, r13
    jz .done
    mov qword [rsp], 0
    mov qword [rsp + 8], 0
    xor ecx, ecx
.byte:
    mov al, [r12 + rcx]
    mov [rsp + rcx], al
    inc rcx
    cmp rcx, r13
    jb .byte
    mov rsi, rsp
    mov edx, 1
    call poly_block
.done:
    add rsp, 24
    pop r13
    pop r12
    ret

; poly_finish(rdi = POLY, rsi = 16-byte tag)
poly_finish:
    mov rax, [rdi + POLY.h0]
    mov rcx, [rdi + POLY.h1]
    mov rdx, [rdi + POLY.h2]
    mov r8, rax
    mov r9, rcx
    mov r10, rdx
    add r8, 5
    adc r9, 0
    adc r10, 0
    shr r10, 2                      ; h + 5 reached 2^130: h was at least p
    test r10, r10
    cmovnz rax, r8
    cmovnz rcx, r9
    add rax, [rdi + POLY.pad]
    adc rcx, [rdi + POLY.pad + 8]
    mov [rsi], rax
    mov [rsi + 8], rcx
    ret

; poly1305(tag16, key32, msg, len)
FUNC poly1305
    push rbx
    push r12
    push r13
    push r14
    sub rsp, POLY_size + 24
    mov rbx, rdi
    mov r12, rdx
    mov r13, rcx
    mov rdi, rsp
    call poly_init
.next:
    cmp r13, 16
    jb .tail
    mov rdi, rsp
    mov rsi, r12
    mov edx, 1
    call poly_block
    add r12, 16
    sub r13, 16
    jmp .next
.tail:
    test r13, r13
    jz .done
    ; a short last block: the 1 bit goes right after its bytes
    mov qword [rsp + POLY_size], 0
    mov qword [rsp + POLY_size + 8], 0
    xor ecx, ecx
.byte:
    mov al, [r12 + rcx]
    mov [rsp + POLY_size + rcx], al
    inc rcx
    cmp rcx, r13
    jb .byte
    mov byte [rsp + POLY_size + rcx], 1
    mov rdi, rsp
    lea rsi, [rsp + POLY_size]
    xor edx, edx
    call poly_block
.done:
    mov rdi, rsp
    mov rsi, rbx
    call poly_finish
    add rsp, POLY_size + 24
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; ------------------------------------------------------------------- AEAD ----

struc AE
    .poly    resb POLY_size
    .block   resb 64                ; block 0 of the keystream: the MAC key
    .lengths resq 2
    .tag     resb 16
    .pad     resq 1
endstruc

; aead_key(params in rbx): block 0 into the caller's frame, as the MAC key
aead_key:
    lea rdi, [rsp + 8 + AE.block]
    xor eax, eax
    mov ecx, 8
    rep stosq
    mov rdi, [rbx + GCM.key]
    xor esi, esi
    mov rdx, [rbx + GCM.iv]
    lea rcx, [rsp + 8 + AE.block]
    mov r8d, 64
    mov r9, rcx
    jmp chacha20_xor

; aead_tag(params in rbx, rsi = ciphertext): the tag into the frame
%macro AEAD_TAG 1                   ; register holding the ciphertext
    mov r12, %1
    lea rdi, [rsp + AE.poly]
    lea rsi, [rsp + AE.block]
    call poly_init
    lea rdi, [rsp + AE.poly]
    mov rsi, [rbx + GCM.aad]
    mov rdx, [rbx + GCM.aad_len]
    call poly_padded
    lea rdi, [rsp + AE.poly]
    mov rsi, r12
    mov rdx, [rbx + GCM.len]
    call poly_padded
    mov rax, [rbx + GCM.aad_len]
    mov [rsp + AE.lengths], rax
    mov rax, [rbx + GCM.len]
    mov [rsp + AE.lengths + 8], rax
    lea rdi, [rsp + AE.poly]
    lea rsi, [rsp + AE.lengths]
    mov edx, 1
    call poly_block
    lea rdi, [rsp + AE.poly]
    lea rsi, [rsp + AE.tag]
    call poly_finish
%endmacro

%macro AEAD_CRYPT 0
    mov rdi, [rbx + GCM.key]
    mov esi, 1
    mov rdx, [rbx + GCM.iv]
    mov rcx, [rbx + GCM.in]
    mov r8, [rbx + GCM.len]
    mov r9, [rbx + GCM.out]
    call chacha20_xor
%endmacro

; chacha_seal(params)
FUNC chacha_seal
    push rbx
    push r12
    sub rsp, AE_size
    mov rbx, rdi
    call aead_key
    AEAD_CRYPT
    mov rax, [rbx + GCM.out]
    AEAD_TAG rax
    mov rax, [rbx + GCM.tag]
    movdqu xmm0, [rsp + AE.tag]
    movdqu [rax], xmm0
    add rsp, AE_size
    pop r12
    pop rbx
    ret

; chacha_open(params) -> 0 | -EBADMSG
; Authenticates before decrypting, so no unverified plaintext is ever written.
FUNC chacha_open
    push rbx
    push r12
    sub rsp, AE_size
    mov rbx, rdi
    call aead_key
    mov rax, [rbx + GCM.in]
    AEAD_TAG rax
    lea rdi, [rsp + AE.tag]
    mov rsi, [rbx + GCM.tag]
    mov edx, 16
    call ct_eq
    test eax, eax
    jz .forged
    AEAD_CRYPT
    xor eax, eax
    jmp .out
.forged:
    mov rax, -EBADMSG
.out:
    add rsp, AE_size
    pop r12
    pop rbx
    ret
