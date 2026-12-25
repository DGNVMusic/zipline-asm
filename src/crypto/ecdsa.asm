; ECDSA verification on P-256 and P-384 (FIPS 186-4). Points are in Jacobian
; coordinates with every field element in Montgomery form. Verification handles
; no secrets. The working storage is static: a process verifies one signature at
; a time.

%include "macros.inc"
%include "crypto.inc"
%include "asn1.inc"

extern bn_from_be, bn_to_be, bn_is_zero, bn_cmp, bn_sub, bn_add_mod, bn_sub_mod
extern mont_init, mont_mul, mont_to, mont_from, mont_exp
extern der_init, der_enter, der_uint, der_done, mem_copy

%define LIMBS    6                  ; P-384
%define ELEMENT  (8 * LIMBS)
%define POINT    (3 * ELEMENT)
%define PX       0
%define PY       ELEMENT
%define PZ       (2 * ELEMENT)

struc CURVE
    .n     resq 1                   ; limbs
    .bytes resq 1
    .p     resb 48                  ; big-endian from here on
    .order resb 48
    .b     resb 48
    .gx    resb 48
    .gy    resb 48
endstruc

section .rodata
p256:
    dq 4, 32
    db 0xff,0xff,0xff,0xff,0x00,0x00,0x00,0x01,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00
    db 0x00,0x00,0x00,0x00,0xff,0xff,0xff,0xff,0xff,0xff,0xff,0xff,0xff,0xff,0xff,0xff
    times 16 db 0
    db 0xff,0xff,0xff,0xff,0x00,0x00,0x00,0x00,0xff,0xff,0xff,0xff,0xff,0xff,0xff,0xff
    db 0xbc,0xe6,0xfa,0xad,0xa7,0x17,0x9e,0x84,0xf3,0xb9,0xca,0xc2,0xfc,0x63,0x25,0x51
    times 16 db 0
    db 0x5a,0xc6,0x35,0xd8,0xaa,0x3a,0x93,0xe7,0xb3,0xeb,0xbd,0x55,0x76,0x98,0x86,0xbc
    db 0x65,0x1d,0x06,0xb0,0xcc,0x53,0xb0,0xf6,0x3b,0xce,0x3c,0x3e,0x27,0xd2,0x60,0x4b
    times 16 db 0
    db 0x6b,0x17,0xd1,0xf2,0xe1,0x2c,0x42,0x47,0xf8,0xbc,0xe6,0xe5,0x63,0xa4,0x40,0xf2
    db 0x77,0x03,0x7d,0x81,0x2d,0xeb,0x33,0xa0,0xf4,0xa1,0x39,0x45,0xd8,0x98,0xc2,0x96
    times 16 db 0
    db 0x4f,0xe3,0x42,0xe2,0xfe,0x1a,0x7f,0x9b,0x8e,0xe7,0xeb,0x4a,0x7c,0x0f,0x9e,0x16
    db 0x2b,0xce,0x33,0x57,0x6b,0x31,0x5e,0xce,0xcb,0xb6,0x40,0x68,0x37,0xbf,0x51,0xf5
    times 16 db 0
p384:
    dq 6, 48
    db 0xff,0xff,0xff,0xff,0xff,0xff,0xff,0xff,0xff,0xff,0xff,0xff,0xff,0xff,0xff,0xff
    db 0xff,0xff,0xff,0xff,0xff,0xff,0xff,0xff,0xff,0xff,0xff,0xff,0xff,0xff,0xff,0xfe
    db 0xff,0xff,0xff,0xff,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0xff,0xff,0xff,0xff
    db 0xff,0xff,0xff,0xff,0xff,0xff,0xff,0xff,0xff,0xff,0xff,0xff,0xff,0xff,0xff,0xff
    db 0xff,0xff,0xff,0xff,0xff,0xff,0xff,0xff,0xc7,0x63,0x4d,0x81,0xf4,0x37,0x2d,0xdf
    db 0x58,0x1a,0x0d,0xb2,0x48,0xb0,0xa7,0x7a,0xec,0xec,0x19,0x6a,0xcc,0xc5,0x29,0x73
    db 0xb3,0x31,0x2f,0xa7,0xe2,0x3e,0xe7,0xe4,0x98,0x8e,0x05,0x6b,0xe3,0xf8,0x2d,0x19
    db 0x18,0x1d,0x9c,0x6e,0xfe,0x81,0x41,0x12,0x03,0x14,0x08,0x8f,0x50,0x13,0x87,0x5a
    db 0xc6,0x56,0x39,0x8d,0x8a,0x2e,0xd1,0x9d,0x2a,0x85,0xc8,0xed,0xd3,0xec,0x2a,0xef
    db 0xaa,0x87,0xca,0x22,0xbe,0x8b,0x05,0x37,0x8e,0xb1,0xc7,0x1e,0xf3,0x20,0xad,0x74
    db 0x6e,0x1d,0x3b,0x62,0x8b,0xa7,0x9b,0x98,0x59,0xf7,0x41,0xe0,0x82,0x54,0x2a,0x38
    db 0x55,0x02,0xf2,0x5d,0xbf,0x55,0x29,0x6c,0x3a,0x54,0x5e,0x38,0x72,0x76,0x0a,0xb7
    db 0x36,0x17,0xde,0x4a,0x96,0x26,0x2c,0x6f,0x5d,0x9e,0x98,0xbf,0x92,0x92,0xdc,0x29
    db 0xf8,0xf4,0x1d,0xbd,0x28,0x9a,0x14,0x7c,0xe9,0xda,0x31,0x13,0xb5,0xf0,0xb8,0xc0
    db 0x0a,0x60,0xb1,0xce,0x1d,0x7e,0x81,0x9d,0x7a,0x43,0x1d,0x7c,0x90,0xea,0x0e,0x5f

section .bss align=16
curve:    resq 1
nlimbs:   resq 1
nbytes:   resq 1
mp:       resb MONT_size            ; the field
mn:       resb MONT_size            ; the group order
p_limbs:  resb ELEMENT
p_rr:     resb ELEMENT
n_limbs:  resb ELEMENT
n_rr:     resb ELEMENT
b_mont:   resb ELEMENT
one:      resb ELEMENT              ; 1, plain
one_mont: resb ELEMENT
sig_r:    resb ELEMENT
sig_s:    resb ELEMENT
digest:   resb ELEMENT
w:        resb ELEMENT
u1:       resb ELEMENT
u2:       resb ELEMENT
tmp:      resb ELEMENT
tmp2:     resb ELEMENT
exp_be:   resb ELEMENT
pt_g:     resb POINT
pt_q:     resb POINT
pt_gq:    resb POINT
pt_r:     resb POINT
in1:      resb POINT
in2:      resb POINT
t1:       resb ELEMENT
t2:       resb ELEMENT
t3:       resb ELEMENT
t4:       resb ELEMENT
t5:       resb ELEMENT
t6:       resb ELEMENT
t7:       resb ELEMENT
t8:       resb ELEMENT

section .text

%macro FMUL 3
    lea rdi, [mp]
    lea rsi, [%1]
    lea rdx, [%2]
    lea rcx, [%3]
    call mont_mul
%endmacro
%macro FADD 3
    lea rdi, [%1]
    lea rsi, [%2]
    lea rdx, [%3]
    lea rcx, [mp]
    call bn_add_mod
%endmacro
%macro FSUB 3
    lea rdi, [%1]
    lea rsi, [%2]
    lea rdx, [%3]
    lea rcx, [mp]
    call bn_sub_mod
%endmacro
%macro IS_ZERO 1
    lea rdi, [%1]
    mov rsi, [nlimbs]
    call bn_is_zero
%endmacro

copy_point:                         ; rdi = destination, rsi = source
    mov ecx, POINT / 8
    rep movsq
    ret

; pt_double(rdi = result, rsi = point): a = -3
pt_double:
    push rbx
    mov rbx, rdi
    lea rdi, [in1]
    call copy_point
    FMUL t1, in1 + PZ, in1 + PZ     ; delta
    FMUL t2, in1 + PY, in1 + PY     ; gamma
    FMUL t3, in1 + PX, t2           ; beta
    FSUB t4, in1 + PX, t1
    FADD t5, in1 + PX, t1
    FMUL t4, t4, t5
    FADD t5, t4, t4
    FADD t4, t5, t4                 ; alpha = 3 (X - delta)(X + delta)
    FADD t3, t3, t3
    FADD t3, t3, t3                 ; 4 beta
    FADD t5, t3, t3                 ; 8 beta
    FMUL t6, t4, t4
    FSUB t6, t6, t5                 ; X3
    FADD t7, in1 + PY, in1 + PZ
    FMUL t7, t7, t7
    FSUB t7, t7, t2
    FSUB t7, t7, t1                 ; Z3
    FSUB t3, t3, t6
    FMUL t3, t4, t3
    FMUL t2, t2, t2
    FADD t2, t2, t2
    FADD t2, t2, t2
    FADD t2, t2, t2                 ; 8 gamma^2
    FSUB t3, t3, t2                 ; Y3
    lea rdi, [rbx + PX]
    lea rsi, [t6]
    mov ecx, LIMBS
    rep movsq
    lea rsi, [t3]
    mov ecx, LIMBS
    rep movsq
    lea rsi, [t7]
    mov ecx, LIMBS
    rep movsq
    pop rbx
    ret

; pt_add(rdi = result, rsi = a, rdx = b)
pt_add:
    push rbx
    push r12
    push r13
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    lea rdi, [r12 + PZ]
    mov rsi, [nlimbs]
    call bn_is_zero
    test eax, eax
    jnz .take_b
    lea rdi, [r13 + PZ]
    mov rsi, [nlimbs]
    call bn_is_zero
    test eax, eax
    jnz .take_a
    lea rdi, [in1]
    mov rsi, r12
    call copy_point
    lea rdi, [in2]
    mov rsi, r13
    call copy_point
    FMUL t1, in1 + PZ, in1 + PZ     ; Z1Z1
    FMUL t2, in2 + PZ, in2 + PZ     ; Z2Z2
    FMUL t3, in1 + PX, t2           ; U1
    FMUL t4, in2 + PX, t1           ; U2
    FMUL t5, in2 + PZ, t2
    FMUL t5, in1 + PY, t5           ; S1
    FMUL t6, in1 + PZ, t1
    FMUL t6, in2 + PY, t6           ; S2
    FSUB t4, t4, t3                 ; H
    FSUB t6, t6, t5                 ; R
    IS_ZERO t4
    test eax, eax
    jz .general
    IS_ZERO t6
    test eax, eax
    jnz .double
    mov rdi, rbx                    ; opposite points: infinity
    xor eax, eax
    mov ecx, POINT / 8
    rep stosq
    jmp .done
.double:
    mov rdi, rbx
    lea rsi, [in1]
    call pt_double
    jmp .done
.general:
    FMUL t7, t4, t4                 ; HH
    FMUL t8, t4, t7                 ; HHH
    FMUL t3, t3, t7                 ; V
    FMUL t7, t6, t6                 ; R^2
    FSUB t7, t7, t8
    FSUB t7, t7, t3
    FSUB t7, t7, t3                 ; X3
    FSUB t3, t3, t7
    FMUL t3, t6, t3
    FMUL t5, t5, t8
    FSUB t3, t3, t5                 ; Y3
    FMUL t1, in1 + PZ, in2 + PZ
    FMUL t1, t1, t4                 ; Z3
    lea rdi, [rbx + PX]
    lea rsi, [t7]
    mov ecx, LIMBS
    rep movsq
    lea rsi, [t3]
    mov ecx, LIMBS
    rep movsq
    lea rsi, [t1]
    mov ecx, LIMBS
    rep movsq
    jmp .done
.take_b:
    mov rdi, rbx
    mov rsi, r13
    call copy_point
    jmp .done
.take_a:
    mov rdi, rbx
    mov rsi, r12
    call copy_point
.done:
    pop r13
    pop r12
    pop rbx
    ret

; load(rdi = limbs, rsi = big-endian curve constant)
load:
    mov rdx, rsi
    mov rsi, [nlimbs]
    mov rcx, [nbytes]
    jmp bn_from_be

; setup(rbx = curve)
setup:
    mov [curve], rbx
    mov rax, [rbx + CURVE.n]
    mov [nlimbs], rax
    mov rax, [rbx + CURVE.bytes]
    mov [nbytes], rax
    lea rdi, [one]
    xor eax, eax
    mov ecx, LIMBS
    rep stosq
    mov qword [one], 1
    lea rdi, [p_limbs]
    lea rsi, [rbx + CURVE.p]
    call load
    lea rdi, [n_limbs]
    lea rsi, [rbx + CURVE.order]
    call load
    lea rdi, [mp]
    lea rsi, [p_limbs]
    mov rdx, [nlimbs]
    lea rcx, [p_rr]
    call mont_init
    lea rdi, [mn]
    lea rsi, [n_limbs]
    mov rdx, [nlimbs]
    lea rcx, [n_rr]
    call mont_init
    lea rdi, [tmp]
    lea rsi, [rbx + CURVE.b]
    call load
    lea rdi, [mp]
    lea rsi, [b_mont]
    lea rdx, [tmp]
    call mont_to
    lea rdi, [mp]
    lea rsi, [one_mont]
    lea rdx, [one]
    call mont_to
    ret

; load_point(rdi = point, rsi = x, rdx = y) -> 0 | -EBADMSG when a coordinate
; is not below p
load_point:
    push rbx
    push r12
    push r13
    mov rbx, rdi
    mov r12, rdx
    lea rdi, [tmp]
    call load
    lea rdi, [tmp2]
    mov rsi, r12
    call load
    lea rdi, [tmp]
    lea rsi, [p_limbs]
    mov rdx, [nlimbs]
    call bn_cmp
    test rax, rax
    jns .bad
    lea rdi, [tmp2]
    lea rsi, [p_limbs]
    mov rdx, [nlimbs]
    call bn_cmp
    test rax, rax
    jns .bad
    lea rdi, [mp]
    lea rsi, [rbx + PX]
    lea rdx, [tmp]
    call mont_to
    lea rdi, [mp]
    lea rsi, [rbx + PY]
    lea rdx, [tmp2]
    call mont_to
    lea rdi, [rbx + PZ]
    lea rsi, [one_mont]
    mov ecx, LIMBS
    rep movsq
    xor eax, eax
    jmp .out
.bad:
    mov rax, -EBADMSG
.out:
    pop r13
    pop r12
    pop rbx
    ret

; on_curve(pt_q) -> 0 | -EBADMSG: y^2 = x^3 - 3 x + b
on_curve:
    sub rsp, 8
    FMUL t1, pt_q + PY, pt_q + PY
    FMUL t2, pt_q + PX, pt_q + PX
    FMUL t2, t2, pt_q + PX
    FSUB t2, t2, pt_q + PX
    FSUB t2, t2, pt_q + PX
    FSUB t2, t2, pt_q + PX
    FADD t2, t2, b_mont
    lea rdi, [t1]
    lea rsi, [t2]
    mov rdx, [nlimbs]
    call bn_cmp
    test rax, rax
    mov eax, 0
    jz .ok
    mov rax, -EBADMSG
.ok:
    add rsp, 8
    ret

; scalar(rdi = limbs, rsi = magnitude, rdx = length) -> 0 | -EBADMSG unless
; 0 < value < group order
scalar:
    push rbx
    mov rbx, rdi
    mov rcx, rdx
    mov rdx, rsi
    mov rsi, [nlimbs]
    call bn_from_be
    test rax, rax
    jnz .bad
    mov rdi, rbx
    mov rsi, [nlimbs]
    call bn_is_zero
    test eax, eax
    jnz .bad
    mov rdi, rbx
    lea rsi, [n_limbs]
    mov rdx, [nlimbs]
    call bn_cmp
    test rax, rax
    jns .bad
    xor eax, eax
    pop rbx
    ret
.bad:
    mov rax, -EBADMSG
    pop rbx
    ret

; exponent_minus_2(rsi = modulus limbs): exp_be = modulus - 2
exponent_minus_2:
    lea rdi, [tmp2]
    xor eax, eax
    mov ecx, LIMBS
    rep stosq
    mov qword [tmp2], 2
    lea rdi, [tmp]
    lea rdx, [tmp2]
    mov rcx, [nlimbs]
    call bn_sub
    lea rdi, [exp_be]
    mov rsi, [nbytes]
    lea rdx, [tmp]
    mov rcx, [nlimbs]
    jmp bn_to_be

; verify(rbx = curve, r12 = SIGCHECK) -> 0 | -EBADMSG
verify:
    push r13
    push r14
    sub rsp, 2 * DER_size + 8
    call setup

    ; the public key: 04 X Y
    mov rsi, [r12 + SIGCHECK.key]
    mov rax, [nbytes]
    lea rax, [2 * rax + 1]
    cmp [r12 + SIGCHECK.key_len], rax
    jne .bad
    cmp byte [rsi], 4
    jne .bad
    lea rdi, [pt_q]
    inc rsi
    mov rdx, rsi
    add rdx, [nbytes]
    call load_point
    test rax, rax
    jnz .bad
    call on_curve
    test rax, rax
    jnz .bad

    ; SEQUENCE { INTEGER r, INTEGER s }
    mov rdi, rsp
    mov rsi, [r12 + SIGCHECK.sig]
    mov rdx, [r12 + SIGCHECK.sig_len]
    call der_init
    mov rdi, rsp
    mov esi, DER_SEQUENCE
    lea rdx, [rsp + DER_size]
    call der_enter
    test rax, rax
    jnz .bad
    mov rdi, rsp
    call der_done
    test rax, rax
    jnz .bad
    lea rdi, [rsp + DER_size]
    call der_uint
    test rax, rax
    jnz .bad
    lea rdi, [sig_r]
    call scalar
    test rax, rax
    jnz .bad
    lea rdi, [rsp + DER_size]
    call der_uint
    test rax, rax
    jnz .bad
    lea rdi, [sig_s]
    call scalar
    test rax, rax
    jnz .bad
    lea rdi, [rsp + DER_size]
    call der_done
    test rax, rax
    jnz .bad

    ; the digest, cut to the order's length
    mov rax, [r12 + SIGCHECK.desc]
    mov rcx, [rax + HASHDESC.digest]
    cmp rcx, [nbytes]
    cmova rcx, [nbytes]
    lea rdi, [digest]
    mov rsi, [nlimbs]
    mov rdx, [r12 + SIGCHECK.hash]
    call bn_from_be
    lea rdi, [digest]
    lea rsi, [n_limbs]
    mov rdx, [nlimbs]
    call bn_cmp
    test rax, rax
    js .reduced
    lea rdi, [digest]
    mov rsi, rdi
    lea rdx, [n_limbs]
    mov rcx, [nlimbs]
    call bn_sub
.reduced:
    ; w = s^-1, u1 = e w, u2 = r w  (mod the order)
    lea rsi, [n_limbs]
    call exponent_minus_2
    lea rdi, [mn]
    lea rsi, [w]
    lea rdx, [sig_s]
    lea rcx, [exp_be]
    mov r8, [nbytes]
    call mont_exp
    lea rdi, [mn]
    lea rsi, [tmp]
    lea rdx, [digest]
    lea rcx, [w]
    call mont_mul
    lea rdi, [mn]
    lea rsi, [u1]
    lea rdx, [tmp]
    call mont_to
    lea rdi, [mn]
    lea rsi, [tmp]
    lea rdx, [sig_r]
    lea rcx, [w]
    call mont_mul
    lea rdi, [mn]
    lea rsi, [u2]
    lea rdx, [tmp]
    call mont_to

    ; R = u1 G + u2 Q, bit by bit over both at once
    lea rdi, [pt_g]
    lea rsi, [rbx + CURVE.gx]
    lea rdx, [rbx + CURVE.gy]
    call load_point
    lea rdi, [pt_gq]
    lea rsi, [pt_g]
    lea rdx, [pt_q]
    call pt_add
    lea rdi, [pt_r]
    xor eax, eax
    mov ecx, POINT / 8
    rep stosq
    mov r13, [nbytes]
    shl r13, 3
.bit:
    dec r13
    js .summed
    lea rdi, [pt_r]
    lea rsi, [pt_r]
    call pt_double
    xor r14d, r14d
    bt [u1], r13
    adc r14d, 0
    bt [u2], r13
    jnc .chosen
    add r14d, 2
.chosen:
    test r14d, r14d
    jz .bit
    lea rdx, [pt_g]
    cmp r14d, 1
    je .add
    lea rdx, [pt_q]
    cmp r14d, 2
    je .add
    lea rdx, [pt_gq]
.add:
    lea rdi, [pt_r]
    lea rsi, [pt_r]
    call pt_add
    jmp .bit
.summed:
    IS_ZERO pt_r + PZ
    test eax, eax
    jnz .bad

    ; x = X / Z^2, and r has to equal x mod the order
    lea rsi, [p_limbs]
    call exponent_minus_2
    lea rdi, [mp]
    lea rsi, [tmp]
    lea rdx, [pt_r + PZ]
    call mont_from
    lea rdi, [mp]
    lea rsi, [w]                    ; 1 / Z
    lea rdx, [tmp]
    lea rcx, [exp_be]
    mov r8, [nbytes]
    call mont_exp
    lea rdi, [mp]
    lea rsi, [tmp]
    lea rdx, [w]
    call mont_to
    FMUL tmp2, tmp, w               ; 1 / Z^2, plain
    FMUL tmp, pt_r + PX, tmp2       ; x, plain
    lea rdi, [tmp]
    lea rsi, [n_limbs]
    mov rdx, [nlimbs]
    call bn_cmp
    test rax, rax
    js .compare
    lea rdi, [tmp]
    mov rsi, rdi
    lea rdx, [n_limbs]
    mov rcx, [nlimbs]
    call bn_sub
.compare:
    lea rdi, [tmp]
    lea rsi, [sig_r]
    mov rdx, [nlimbs]
    call bn_cmp
    test rax, rax
    jnz .bad
    xor eax, eax
    jmp .out
.bad:
    mov rax, -EBADMSG
.out:
    add rsp, 2 * DER_size + 8
    pop r14
    pop r13
    ret

; ecdsa_p256_verify(sigcheck) / ecdsa_p384_verify(sigcheck) -> 0 | -EBADMSG
%macro ENTRY 2
FUNC %1
    push rbx
    push r12
    sub rsp, 8
    lea rbx, [%2]
    mov r12, rdi
    call verify
    add rsp, 8
    pop r12
    pop rbx
    ret
%endmacro

ENTRY ecdsa_p256_verify, p256
ENTRY ecdsa_p384_verify, p384
