; AES-256-GCM (NIST SP 800-38D) on AES-NI and PCLMULQDQ.
; Only 96-bit IVs and full 128-bit tags.

%include "macros.inc"
%include "crypto.inc"

extern ct_eq

section .rodata align=16
bswap_mask: db 15, 14, 13, 12, 11, 10, 9, 8, 7, 6, 5, 4, 3, 2, 1, 0

section .text

; xmm%1 ^= (xmm%1 << 32) ^ (<< 64) ^ (<< 96), then ^= xmm2
%macro KEY_MIX 1
    movdqa xmm3, %1
%rep 3
    pslldq xmm3, 4
    pxor %1, xmm3
%endrep
    pxor %1, xmm2
%endmacro

; Even round keys: rotate and substitute the last word, add the round constant.
%macro KEY_EVEN 2
    aeskeygenassist xmm2, xmm1, %1
    pshufd xmm2, xmm2, 0xff
    KEY_MIX xmm0
    movdqu [rdi + %2 * 16], xmm0
%endmacro

; Odd round keys: substitute only.
%macro KEY_ODD 1
    aeskeygenassist xmm2, xmm0, 0
    pshufd xmm2, xmm2, 0xaa
    KEY_MIX xmm1
    movdqu [rdi + %1 * 16], xmm1
%endmacro

; aes_block: rdi = round keys, xmm0 = block in and out; clobbers xmm7
aes_block:
    movdqu xmm7, [rdi]
    pxor xmm0, xmm7
%assign round 1
%rep 13
    movdqu xmm7, [rdi + round * 16]
    aesenc xmm0, xmm7
%assign round round + 1
%endrep
    movdqu xmm7, [rdi + 14 * 16]
    aesenclast xmm0, xmm7
    ret

; gcm_init(gcmkey, key32)
FUNC gcm_init
    movdqu xmm0, [rsi]
    movdqu xmm1, [rsi + 16]
    movdqu [rdi], xmm0
    movdqu [rdi + 16], xmm1
    KEY_EVEN 0x01, 2
    KEY_ODD 3
    KEY_EVEN 0x02, 4
    KEY_ODD 5
    KEY_EVEN 0x04, 6
    KEY_ODD 7
    KEY_EVEN 0x08, 8
    KEY_ODD 9
    KEY_EVEN 0x10, 10
    KEY_ODD 11
    KEY_EVEN 0x20, 12
    KEY_ODD 13
    KEY_EVEN 0x40, 14
    pxor xmm0, xmm0
    call aes_block
    movdqa xmm1, [bswap_mask]
    pshufb xmm0, xmm1
    movdqu [rdi + GCMKEY.h], xmm0
    ret

; gfmul: xmm0 = xmm0 * xmm1 in GF(2^128), both byte-reversed.
; Intel's carry-less multiplication white paper, algorithm 5 with the
; reflected reduction. Clobbers xmm2-xmm4, xmm7-xmm11.
gfmul:
    movdqa xmm3, xmm0
    pclmulqdq xmm3, xmm1, 0x00      ; low
    movdqa xmm4, xmm0
    pclmulqdq xmm4, xmm1, 0x10
    movdqa xmm2, xmm0
    pclmulqdq xmm2, xmm1, 0x01
    movdqa xmm7, xmm0
    pclmulqdq xmm7, xmm1, 0x11      ; high
    pxor xmm4, xmm2                 ; middle
    movdqa xmm2, xmm4
    pslldq xmm2, 8
    psrldq xmm4, 8
    pxor xmm3, xmm2                 ; xmm7:xmm3 = 256-bit product
    pxor xmm7, xmm4

    movdqa xmm8, xmm3               ; shift the product left by one bit
    movdqa xmm9, xmm7
    pslld xmm3, 1
    pslld xmm7, 1
    psrld xmm8, 31
    psrld xmm9, 31
    movdqa xmm10, xmm8
    psrldq xmm10, 12
    pslldq xmm9, 4
    pslldq xmm8, 4
    por xmm3, xmm8
    por xmm7, xmm9
    por xmm7, xmm10

    movdqa xmm8, xmm3               ; reduce, first phase
    movdqa xmm9, xmm3
    movdqa xmm10, xmm3
    pslld xmm8, 31
    pslld xmm9, 30
    pslld xmm10, 25
    pxor xmm8, xmm9
    pxor xmm8, xmm10
    movdqa xmm11, xmm8
    psrldq xmm11, 4
    pslldq xmm8, 12
    pxor xmm3, xmm8

    movdqa xmm2, xmm3               ; second phase
    movdqa xmm4, xmm3
    movdqa xmm9, xmm3
    psrld xmm2, 1
    psrld xmm4, 2
    psrld xmm9, 7
    pxor xmm2, xmm4
    pxor xmm2, xmm9
    pxor xmm2, xmm11
    pxor xmm3, xmm2
    pxor xmm7, xmm3
    movdqa xmm0, xmm7
    ret

; ghash: folds rdx bytes at rsi into xmm6, zero-padding the last block.
; xmm5 = H. Clobbers rsi, rdx, rcx, rdi.
ghash:
    sub rsp, 16
.block:
    cmp rdx, 16
    jb .tail
    movdqu xmm0, [rsi]
    call .fold
    add rsi, 16
    sub rdx, 16
    jmp .block
.tail:
    test rdx, rdx
    jz .done
    pxor xmm0, xmm0
    movdqu [rsp], xmm0
    mov rdi, rsp
    mov rcx, rdx
    rep movsb
    movdqu xmm0, [rsp]
    xor edx, edx
    call .fold
.done:
    add rsp, 16
    ret
.fold:
    pshufb xmm0, [bswap_mask]
    pxor xmm0, xmm6
    movdqa xmm1, xmm5
    call gfmul
    movdqa xmm6, xmm0
    ret

; Frame shared by the helpers below. rbx = parameters.
struc GF
    .j0    resb 16                  ; IV || 00000001
    .tag   resb 16
    .block resb 16
    .pad   resq 1
endstruc

; gcm_tag(frame in r12, params in rbx, rsi = ciphertext) -> frame.tag
gcm_tag:
    push rsi
    mov rax, [rbx + GCM.key]
    movdqu xmm5, [rax + GCMKEY.h]
    pxor xmm6, xmm6
    mov rsi, [rbx + GCM.aad]
    mov rdx, [rbx + GCM.aad_len]
    call ghash
    pop rsi
    mov rdx, [rbx + GCM.len]
    call ghash
    ; lengths block: bits of AAD high, bits of ciphertext low
    mov rax, [rbx + GCM.len]
    shl rax, 3
    movq xmm0, rax
    mov rax, [rbx + GCM.aad_len]
    shl rax, 3
    pinsrq xmm0, rax, 1
    pxor xmm0, xmm6
    movdqa xmm1, xmm5
    call gfmul
    pshufb xmm0, [bswap_mask]
    movdqa xmm6, xmm0
    movdqu xmm0, [r12 + GF.j0]
    mov rdi, [rbx + GCM.key]
    call aes_block
    pxor xmm0, xmm6
    movdqu [r12 + GF.tag], xmm0
    ret

; gcm_ctr(frame in r12, params in rbx): out = in XOR keystream, counter from 2
gcm_ctr:
    mov r8, [rbx + GCM.in]
    mov r9, [rbx + GCM.out]
    mov r10, [rbx + GCM.len]
    mov r11d, 2
    mov rdi, [rbx + GCM.key]
.next:
    test r10, r10
    jz .done
    movdqu xmm0, [r12 + GF.j0]
    mov eax, r11d
    bswap eax
    pinsrd xmm0, eax, 3
    inc r11d
    call aes_block
    cmp r10, 16
    jb .partial
    movdqu xmm1, [r8]
    pxor xmm0, xmm1
    movdqu [r9], xmm0
    add r8, 16
    add r9, 16
    sub r10, 16
    jmp .next
.partial:
    movdqu [r12 + GF.block], xmm0
    xor ecx, ecx
.byte:
    mov al, [r8 + rcx]
    xor al, [r12 + GF.block + rcx]
    mov [r9 + rcx], al
    inc rcx
    cmp rcx, r10
    jb .byte
.done:
    ret

%macro GCM_ENTER 0
    push rbx
    push r12
    sub rsp, GF_size
    mov rbx, rdi
    mov r12, rsp
    mov rax, [rbx + GCM.iv]
    mov rcx, [rax]
    mov [r12 + GF.j0], rcx
    mov ecx, [rax + 8]
    mov [r12 + GF.j0 + 8], ecx
    mov dword [r12 + GF.j0 + 12], 0x01000000
%endmacro

%macro GCM_LEAVE 0
    add rsp, GF_size
    pop r12
    pop rbx
    ret
%endmacro

; gcm_seal(params)
FUNC gcm_seal
    GCM_ENTER
    call gcm_ctr
    mov rsi, [rbx + GCM.out]
    call gcm_tag
    mov rax, [rbx + GCM.tag]
    movdqu xmm0, [r12 + GF.tag]
    movdqu [rax], xmm0
    GCM_LEAVE

; gcm_open(params) -> 0 | -EBADMSG
; Authenticates before decrypting, so no unverified plaintext is ever written.
FUNC gcm_open
    GCM_ENTER
    mov rsi, [rbx + GCM.in]
    call gcm_tag
    lea rdi, [r12 + GF.tag]
    mov rsi, [rbx + GCM.tag]
    mov edx, 16
    call ct_eq
    test eax, eax
    jz .forged
    call gcm_ctr
    xor eax, eax
    jmp .out
.forged:
    mov rax, -EBADMSG
.out:
    GCM_LEAVE
