; SHA-256, SHA-384 and SHA-512 (FIPS 180-4).

%include "macros.inc"
%include "crypto.inc"

global sha256_desc, sha384_desc, sha512_desc

section .rodata
align 8
sha256_desc: dq 64, 32, 32, 4, sha256_iv, sha256_compress
sha384_desc: dq 128, 48, 64, 8, sha384_iv, sha512_compress
sha512_desc: dq 128, 64, 64, 8, sha512_iv, sha512_compress
%include "sha2_constants.inc"

section .text

; schedule word (rcx + n) mod 16 is at [rsp + rbp * word]
%macro WORD_INDEX 1
    lea ebp, [rcx + %1]
    and ebp, 15
%endmacro

; The two compression functions differ only in word size, round count,
; constants and rotation amounts.
;   name, word bytes, rounds, K,
;   sigma0 (rot, rot, shift), sigma1 (rot, rot, shift),
;   Sigma0 (rot, rot, rot),   Sigma1 (rot, rot, rot)
%macro SHA2_COMPRESS 16
%if %2 = 4
  %define A r8d
  %define B r9d
  %define C r10d
  %define D r11d
  %define E r12d
  %define F r13d
  %define G r14d
  %define H r15d
  %define X eax
  %define Y ebx
  %define Z edx
  %define T edi
%else
  %define A r8
  %define B r9
  %define C r10
  %define D r11
  %define E r12
  %define F r13
  %define G r14
  %define H r15
  %define X rax
  %define Y rbx
  %define Z rdx
  %define T rdi
%endif

; compress(state, block); ecx = round
%1:
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    push rdi                        ; state
    sub rsp, 16 * %2
    mov A, [rdi]
    mov B, [rdi + %2]
    mov C, [rdi + 2 * %2]
    mov D, [rdi + 3 * %2]
    mov E, [rdi + 4 * %2]
    mov F, [rdi + 5 * %2]
    mov G, [rdi + 6 * %2]
    mov H, [rdi + 7 * %2]
    xor ecx, ecx
%%round:
    cmp ecx, 16
    jae %%expand
    mov X, [rsi + rcx * %2]
    bswap X
    WORD_INDEX 0
    jmp %%have_w
%%expand:
    WORD_INDEX 1                    ; w[t-15]
    mov Y, [rsp + rbp * %2]
    mov X, Y
    ror X, %5
    mov Z, Y
    ror Z, %6
    xor X, Z
    shr Y, %7
    xor X, Y                        ; sigma0
    WORD_INDEX 14                   ; w[t-2]
    mov Y, [rsp + rbp * %2]
    mov Z, Y
    ror Z, %8
    mov T, Y
    ror T, %9
    xor Z, T
    shr Y, %10
    xor Z, Y                        ; sigma1
    add X, Z
    WORD_INDEX 9                    ; w[t-7]
    add X, [rsp + rbp * %2]
    WORD_INDEX 0                    ; w[t-16]
    add X, [rsp + rbp * %2]
%%have_w:
    mov [rsp + rbp * %2], X

    add H, X                        ; h + w
    lea rbx, [%4]
    add H, [rbx + rcx * %2]         ; + K
    mov X, E
    ror X, %14
    mov Y, E
    ror Y, %15
    xor X, Y
    mov Y, E
    ror Y, %16
    xor X, Y
    add H, X                        ; + Sigma1(e)
    mov X, F
    xor X, G
    and X, E
    xor X, G
    add H, X                        ; + Ch = T1
    add D, H

    mov X, A
    ror X, %11
    mov Y, A
    ror Y, %12
    xor X, Y
    mov Y, A
    ror Y, %13
    xor X, Y                        ; Sigma0(a)
    mov Y, A
    or Y, B
    and Y, C
    mov Z, A
    and Z, B
    or Y, Z                         ; Maj
    add X, Y
    add X, H                        ; T1 + T2

    mov H, G
    mov G, F
    mov F, E
    mov E, D                        ; d + T1
    mov D, C
    mov C, B
    mov B, A
    mov A, X
    inc ecx
    cmp ecx, %3
    jb %%round

    add rsp, 16 * %2
    pop rdi
    add [rdi], A
    add [rdi + %2], B
    add [rdi + 2 * %2], C
    add [rdi + 3 * %2], D
    add [rdi + 4 * %2], E
    add [rdi + 5 * %2], F
    add [rdi + 6 * %2], G
    add [rdi + 7 * %2], H
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret
%undef A
%undef B
%undef C
%undef D
%undef E
%undef F
%undef G
%undef H
%undef X
%undef Y
%undef Z
%undef T
%endmacro

SHA2_COMPRESS sha256_compress, 4, 64, sha256_k, 7,18,3,  17,19,10,  2,13,22,   6,11,25
SHA2_COMPRESS sha512_compress, 8, 80, sha512_k, 1,8,7,   19,61,6,   28,34,39,  14,18,41
