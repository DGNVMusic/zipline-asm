; X25519 (RFC 7748). Field elements mod p = 2^255 - 19 are four 64-bit limbs,
; least significant first, kept below 2^256 and reduced fully only at the end.
; Nothing branches or indexes memory on secret data.

%include "macros.inc"

section .rodata
align 8
basepoint: dq 9, 0, 0, 0

section .text

; fe_mul(rdi = r, rsi = a, rdx = b); r may be a or b. Also used by Ed25519.
FUNC fe_mul
    push rbx
    push r12
    sub rsp, 64                     ; the 512-bit product
    mov rbx, rdx
    xor eax, eax
%assign i 0
%rep 8
    mov [rsp + 8 * i], rax
%assign i i + 1
%endrep
%assign i 0
%rep 4
    mov r8, [rsi + 8 * i]
    xor r9d, r9d                    ; carry
%assign j 0
%rep 4
    mov rax, r8
    mul qword [rbx + 8 * j]
    add rax, r9
    adc rdx, 0
    add [rsp + 8 * (i + j)], rax
    adc rdx, 0
    mov r9, rdx
%assign j j + 1
%endrep
    mov [rsp + 8 * (i + 4)], r9
%assign i i + 1
%endrep
    ; 2^256 = 38 mod p
    mov r12d, 38
    xor r9d, r9d
%assign j 0
%rep 4
    mov rax, [rsp + 8 * (j + 4)]
    mul r12
    add rax, r9
    adc rdx, 0
    add rax, [rsp + 8 * j]
    adc rdx, 0
    mov [rsp + 8 * j], rax
    mov r9, rdx
%assign j j + 1
%endrep
    imul rax, r9, 38
    add [rsp], rax
    adc qword [rsp + 8], 0
    adc qword [rsp + 16], 0
    adc qword [rsp + 24], 0
    sbb rax, rax
    and rax, 38
    add [rsp], rax                  ; cannot carry: the limb is small here
    mov rax, [rsp]
    mov [rdi], rax
    mov rax, [rsp + 8]
    mov [rdi + 8], rax
    mov rax, [rsp + 16]
    mov [rdi + 16], rax
    mov rax, [rsp + 24]
    mov [rdi + 24], rax
    add rsp, 64
    pop r12
    pop rbx
    ret

; fe_add/fe_sub(rdi = r, rsi = a, rdx = b)
%macro FE_ADDSUB 3                  ; name, op, op with carry
FUNC %1
    mov r8, [rsi]
    mov r9, [rsi + 8]
    mov r10, [rsi + 16]
    mov r11, [rsi + 24]
    %2 r8, [rdx]
    %3 r9, [rdx + 8]
    %3 r10, [rdx + 16]
    %3 r11, [rdx + 24]
    sbb rax, rax
    and rax, 38
    %2 r8, rax
    %3 r9, 0
    %3 r10, 0
    %3 r11, 0
    sbb rax, rax
    and rax, 38
    %2 r8, rax
    mov [rdi], r8
    mov [rdi + 8], r9
    mov [rdi + 16], r10
    mov [rdi + 24], r11
    ret
%endmacro

FE_ADDSUB fe_add, add, adc
FE_ADDSUB fe_sub, sub, sbb

; fe_cswap(rdi = a, rsi = b, rdx = 0 or 1)
fe_cswap:
    neg rdx
%assign i 0
%rep 4
    mov rax, [rdi + 8 * i]
    mov rcx, [rsi + 8 * i]
    mov r8, rax
    xor r8, rcx
    and r8, rdx
    xor rax, r8
    xor rcx, r8
    mov [rdi + 8 * i], rax
    mov [rsi + 8 * i], rcx
%assign i i + 1
%endrep
    ret

; fe_reduce(rdi = r, rsi = a): the one representative below p
FUNC fe_reduce
    ; fold bit 255, then subtract p if still not below it
    mov r8, [rsi]
    mov r9, [rsi + 8]
    mov r10, [rsi + 16]
    mov r11, [rsi + 24]
    mov rax, r11
    shr rax, 63
    imul rax, rax, 19
    btr r11, 63
    add r8, rax
    adc r9, 0
    adc r10, 0
    adc r11, 0
    ; x >= p exactly when x + 19 reaches 2^255
    mov rax, r8
    mov rcx, r9
    mov rdx, r10
    mov rsi, r11
    add rax, 19
    adc rcx, 0
    adc rdx, 0
    adc rsi, 0
    btr rsi, 63                     ; CF = that bit
    cmovc r8, rax
    cmovc r9, rcx
    cmovc r10, rdx
    cmovc r11, rsi
    mov [rdi], r8
    mov [rdi + 8], r9
    mov [rdi + 16], r10
    mov [rdi + 24], r11
    ret

struc LD
    .k   resb 32
    .x1  resb 32
    .x2  resb 32
    .z2  resb 32
    .x3  resb 32
    .z3  resb 32
    .a   resb 32
    .aa  resb 32
    .b   resb 32
    .bb  resb 32
    .e   resb 32
    .c   resb 32
    .d   resb 32
    .da  resb 32
    .cb  resb 32
    .k24 resb 32
    .out resq 1
    .swap resq 1
endstruc

%macro OP3 4                        ; function, r, a, b
    lea rdi, [rsp + LD.%2]
    lea rsi, [rsp + LD.%3]
    lea rdx, [rsp + LD.%4]
    call %1
%endmacro
%define MUL3(r, a, b) OP3 fe_mul, r, a, b

%macro SWAP 0
    lea rdi, [rsp + LD.x2]
    lea rsi, [rsp + LD.x3]
    mov rdx, r13
    call fe_cswap
    lea rdi, [rsp + LD.z2]
    lea rsi, [rsp + LD.z3]
    mov rdx, r13
    call fe_cswap
%endmacro

; x25519(out32, scalar32, point32) -> 0 | -EBADMSG when the result is all zero
; (a point of small order). out is written either way.
FUNC x25519
    push rbx
    push r12
    push r13
    push r14
    sub rsp, LD_size + 8
    mov [rsp + LD.out], rdi

    ; clamped scalar
%assign i 0
%rep 4
    mov rax, [rsi + 8 * i]
    mov [rsp + LD.k + 8 * i], rax
%assign i i + 1
%endrep
    and byte [rsp + LD.k], 248
    and byte [rsp + LD.k + 31], 127
    or byte [rsp + LD.k + 31], 64

    ; u, with the top bit ignored
%assign i 0
%rep 4
    mov rax, [rdx + 8 * i]
    mov [rsp + LD.x1 + 8 * i], rax
    mov [rsp + LD.x3 + 8 * i], rax
%assign i i + 1
%endrep
    btr qword [rsp + LD.x1 + 24], 63
    btr qword [rsp + LD.x3 + 24], 63

    xor eax, eax
%assign i 0
%rep 4
    mov [rsp + LD.x2 + 8 * i], rax
    mov [rsp + LD.z2 + 8 * i], rax
    mov [rsp + LD.z3 + 8 * i], rax
    mov [rsp + LD.k24 + 8 * i], rax
%assign i i + 1
%endrep
    mov qword [rsp + LD.x2], 1
    mov qword [rsp + LD.z3], 1
    mov qword [rsp + LD.k24], 121665
    mov qword [rsp + LD.swap], 0
    mov r12d, 254                   ; bit of the scalar

.ladder:
    mov eax, r12d
    shr eax, 3
    movzx r14d, byte [rsp + LD.k + rax]
    mov ecx, r12d
    and ecx, 7
    shr r14d, cl
    and r14d, 1
    mov r13, [rsp + LD.swap]
    xor r13, r14
    mov [rsp + LD.swap], r14
    SWAP

    OP3 fe_add, a, x2, z2
    MUL3(aa, a, a)
    OP3 fe_sub, b, x2, z2
    MUL3(bb, b, b)
    OP3 fe_sub, e, aa, bb
    OP3 fe_add, c, x3, z3
    OP3 fe_sub, d, x3, z3
    MUL3(da, d, a)
    MUL3(cb, c, b)
    OP3 fe_add, x3, da, cb
    MUL3(x3, x3, x3)
    OP3 fe_sub, z3, da, cb
    MUL3(z3, z3, z3)
    MUL3(z3, z3, x1)
    MUL3(x2, aa, bb)
    MUL3(z2, e, k24)
    OP3 fe_add, z2, z2, aa
    MUL3(z2, z2, e)

    dec r12d
    jns .ladder

    mov r13, [rsp + LD.swap]
    SWAP

    ; x2 / z2 as x2 * z2^(p - 2); p - 2 = 2^255 - 21
    ; a = z2^(p - 2), by square and multiply over the public exponent
%assign i 0
%rep 4
    mov rax, [rsp + LD.z2 + 8 * i]
    mov [rsp + LD.a + 8 * i], rax
%assign i i + 1
%endrep
    mov r12d, 253                   ; bit 254 is the starting value
.invert:
    MUL3(a, a, a)
    cmp r12d, 2                     ; the two clear bits of ...11101011
    je .next
    cmp r12d, 4
    je .next
    MUL3(a, a, z2)
.next:
    dec r12d
    jns .invert
    MUL3(x2, x2, a)

    lea rdi, [rsp + LD.x2]
    mov rsi, rdi
    call fe_reduce

    mov r8, [rsp + LD.x2]
    mov r9, [rsp + LD.x2 + 8]
    mov r10, [rsp + LD.x2 + 16]
    mov r11, [rsp + LD.x2 + 24]
    mov rdi, [rsp + LD.out]
    mov [rdi], r8
    mov [rdi + 8], r9
    mov [rdi + 16], r10
    mov [rdi + 24], r11
    or r8, r9
    or r8, r10
    or r8, r11
    neg r8                          ; CF = nonzero
    sbb rax, rax
    not rax
    and rax, -EBADMSG
    add rsp, LD_size + 8
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; x25519_base(out32, scalar32) -> 0: the public key
FUNC x25519_base
    lea rdx, [basepoint]
    jmp x25519
