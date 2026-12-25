; ECDH on P-256 (secp256r1), for TLS servers that do not take X25519. Unlike
; the verification in ecdsa.asm this handles a secret scalar, so it runs in
; constant time: the field operations select with cmov, one complete addition
; formula (Renes, Costello and Batina 2015, algorithm 4) serves for every pair
; of points, and the ladder adds at every bit.
;
; Field elements are four limbs in Montgomery form (R = 2^256). Points are
; projective (X : Y : Z); the identity is (0 : 1 : 0). The working storage is
; static: a process does one exchange at a time.

%include "macros.inc"

%define FE     32
%define POINT  (3 * FE)
%define PX     0
%define PY     FE
%define PZ     (2 * FE)

section .rodata align=32
prime:    dq 0xffffffffffffffff, 0x00000000ffffffff, 0, 0xffffffff00000001
order:    dq 0xf3b9cac2fc632551, 0xbce6faada7179e84, 0xffffffffffffffff, 0xffffffff00000000
r_squared: dq 3, 0xfffffffbffffffff, 0xfffffffffffffffe, 0x00000004fffffffd
one_mont: dq 1, 0xffffffff00000000, 0xffffffffffffffff, 0x00000000fffffffe
one:      dq 1, 0, 0, 0
curve_b:  dq 0x3bce3c3e27d2604b, 0x651d06b0cc53b0f6, 0xb3ebbd55769886bc, 0x5ac635d8aa3a93e7
base_x:   dq 0xf4a13945d898c296, 0x77037d812deb33a0, 0xf8bce6e563a440f2, 0x6b17d1f2e12c4247
base_y:   dq 0xcbb6406837bf51f5, 0x2bce33576b315ece, 0x8ee7eb4a7c0f9e16, 0x4fe342e2fe1a7f9b
minus_2:  dq 0xfffffffffffffffd, 0x00000000ffffffff, 0, 0xffffffff00000001

section .bss align=32
b_mont:   resb FE
scalar:   resb FE
acc:      resb POINT               ; the ladder's running total
sum:      resb POINT               ; .. plus the point
base:     resb POINT
t0:       resb FE
t1:       resb FE
t2:       resb FE
t3:       resb FE
t4:       resb FE
x3:       resb FE
y3:       resb FE
z3:       resb FE
zinv:     resb FE

section .text

; ------------------------------------------------------------------- field ----

; one limb of the multiplier: t += a * b[%1], then t = (t + t0 p) / 2^64
%macro ROUND 1
    mov rbp, [rcx + 8 * %1]
    xor r15d, r15d                 ; carry
%assign %%j 0
%rep 4
    mov rax, [rsi + 8 * %%j]
    mul rbp
%if %%j == 0
    add r8, rax
    adc rdx, 0
    mov r15, rdx
%elif %%j == 1
    add rax, r15
    adc rdx, 0
    add r9, rax
    adc rdx, 0
    mov r15, rdx
%elif %%j == 2
    add rax, r15
    adc rdx, 0
    add r10, rax
    adc rdx, 0
    mov r15, rdx
%else
    add rax, r15
    adc rdx, 0
    add r11, rax
    adc rdx, 0
    mov r15, rdx
%endif
%assign %%j %%j + 1
%endrep
    add r12, r15
    mov r13d, 0
    adc r13, 0
    ; -1 / p mod 2^64 is 1, so the multiple of p to add is t0 itself
    mov r14, r8
    mov rax, [prime]
    mul r14
    add rax, r8                    ; comes to zero
    adc rdx, 0
    mov r15, rdx
    mov rax, [prime + 8]
    mul r14
    add rax, r15
    adc rdx, 0
    add rax, r9
    adc rdx, 0
    mov r8, rax
    mov r15, rdx
    mov rax, [prime + 16]
    mul r14
    add rax, r15
    adc rdx, 0
    add rax, r10
    adc rdx, 0
    mov r9, rax
    mov r15, rdx
    mov rax, [prime + 24]
    mul r14
    add rax, r15
    adc rdx, 0
    add rax, r11
    adc rdx, 0
    mov r10, rax
    add r12, rdx
    adc r13, 0
    mov r11, r12
    mov r12, r13
%endmacro

; take t - p unless that borrows: t is r8..r11 with its carry in r12
%macro REDUCE 0
    mov r14, r8
    mov r15, r9
    mov rax, r10
    mov rdx, r11
    sub r14, [prime]
    sbb r15, [prime + 8]
    sbb rax, [prime + 16]
    sbb rdx, [prime + 24]
    sbb r12, 0
    cmovnc r8, r14
    cmovnc r9, r15
    cmovnc r10, rax
    cmovnc r11, rdx
    mov [rdi], r8
    mov [rdi + 8], r9
    mov [rdi + 16], r10
    mov [rdi + 24], r11
%endmacro

%macro SAVE 0
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
%endmacro
%macro RESTORE 0
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
%endmacro

; fmul(rdi = r, rsi = a, rdx = b): a b / R mod p
fmul:
    SAVE
    mov rcx, rdx
    xor r8d, r8d
    xor r9d, r9d
    xor r10d, r10d
    xor r11d, r11d
    xor r12d, r12d
    ROUND 0
    ROUND 1
    ROUND 2
    ROUND 3
    REDUCE
    RESTORE
    ret

; fadd(rdi = r, rsi = a, rdx = b)
fadd:
    SAVE
    mov r8, [rsi]
    mov r9, [rsi + 8]
    mov r10, [rsi + 16]
    mov r11, [rsi + 24]
    add r8, [rdx]
    adc r9, [rdx + 8]
    adc r10, [rdx + 16]
    adc r11, [rdx + 24]
    mov r12d, 0
    adc r12, 0
    REDUCE
    RESTORE
    ret

; fsub(rdi = r, rsi = a, rdx = b)
fsub:
    mov r8, [rsi]
    mov r9, [rsi + 8]
    mov r10, [rsi + 16]
    mov r11, [rsi + 24]
    sub r8, [rdx]
    sbb r9, [rdx + 8]
    sbb r10, [rdx + 16]
    sbb r11, [rdx + 24]
    sbb rax, rax                   ; all ones after a borrow: add p back
    mov ecx, eax                   ; p's second limb, under the mask
    mov rdx, [prime + 24]
    and rdx, rax
    add r8, rax
    adc r9, rcx
    adc r10, 0
    adc r11, rdx
    mov [rdi], r8
    mov [rdi + 8], r9
    mov [rdi + 16], r10
    mov [rdi + 24], r11
    ret

%macro F 4                          ; operation, result, a, b
    lea rdi, [%2]
    lea rsi, [%3]
    lea rdx, [%4]
    call %1
%endmacro

; ------------------------------------------------------------------ points ----

; padd(rbx = result, r12 = P, r13 = Q); the result may be either of them
%macro G 4                          ; operation, result, pointer+offset, pointer+offset
    lea rdi, [%2]
    lea rsi, %3
    lea rdx, %4
    call %1
%endmacro

padd:
    sub rsp, 8
    G fmul, t0, [r12 + PX], [r13 + PX]
    G fmul, t1, [r12 + PY], [r13 + PY]
    G fmul, t2, [r12 + PZ], [r13 + PZ]
    G fadd, t3, [r12 + PX], [r12 + PY]
    G fadd, t4, [r13 + PX], [r13 + PY]
    F fmul, t3, t3, t4
    F fadd, t4, t0, t1
    F fsub, t3, t3, t4
    G fadd, t4, [r12 + PY], [r12 + PZ]
    G fadd, x3, [r13 + PY], [r13 + PZ]
    F fmul, t4, t4, x3
    F fadd, x3, t1, t2
    F fsub, t4, t4, x3
    G fadd, x3, [r12 + PX], [r12 + PZ]
    G fadd, y3, [r13 + PX], [r13 + PZ]
    F fmul, x3, x3, y3
    F fadd, y3, t0, t2
    F fsub, y3, x3, y3
    F fmul, z3, b_mont, t2
    F fsub, x3, y3, z3
    F fadd, z3, x3, x3
    F fadd, x3, x3, z3
    F fsub, z3, t1, x3
    F fadd, x3, t1, x3
    F fmul, y3, b_mont, y3
    F fadd, t1, t2, t2
    F fadd, t2, t1, t2
    F fsub, y3, y3, t2
    F fsub, y3, y3, t0
    F fadd, t1, y3, y3
    F fadd, y3, t1, y3
    F fadd, t1, t0, t0
    F fadd, t0, t1, t0
    F fsub, t0, t0, t2
    F fmul, t1, t4, y3
    F fmul, t2, t0, y3
    F fmul, y3, x3, z3
    F fadd, y3, y3, t2
    F fmul, x3, t3, x3
    F fsub, x3, x3, t1
    F fmul, z3, t4, z3
    F fmul, t1, t3, t0
    F fadd, z3, z3, t1
    lea rsi, [x3]
    mov rdi, rbx
    mov ecx, POINT / 8             ; x3, y3, z3 are adjacent
    rep movsq
    add rsp, 8
    ret

; multiply(): acc = scalar (32 big-endian bytes in .scalar) times .base
multiply:
    push rbx
    push r12
    push r13
    push r14
    push r15
    lea rdi, [acc]
    xor eax, eax
    mov ecx, POINT / 8
    rep stosq
    lea rsi, [one_mont]
    lea rdi, [acc + PY]
    mov ecx, FE / 8
    rep movsq
    mov r14d, 255                  ; bit
.bit:
    lea rbx, [acc]
    lea r12, [acc]
    lea r13, [acc]
    call padd
    lea rbx, [sum]
    lea r13, [base]
    call padd
    mov eax, r14d
    shr eax, 3
    mov ecx, 31
    sub ecx, eax                   ; the byte that holds the bit
    lea rdx, [scalar]
    movzx eax, byte [rdx + rcx]
    mov ecx, r14d
    and ecx, 7
    shr eax, cl
    and eax, 1
    neg rax                        ; all ones to take the sum
    lea rsi, [sum]
    lea rdi, [acc]
    xor ecx, ecx
.select:
    mov rdx, [rsi + 8 * rcx]
    xor rdx, [rdi + 8 * rcx]
    and rdx, rax
    xor [rdi + 8 * rcx], rdx
    inc ecx
    cmp ecx, POINT / 8
    jb .select
    dec r14d
    jns .bit
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; load(rdi = limbs, rsi = 32 big-endian bytes)
load:
    mov rax, [rsi + 24]
    bswap rax
    mov [rdi], rax
    mov rax, [rsi + 16]
    bswap rax
    mov [rdi + 8], rax
    mov rax, [rsi + 8]
    bswap rax
    mov [rdi + 16], rax
    mov rax, [rsi]
    bswap rax
    mov [rdi + 24], rax
    ret

; store(rdi = 32 big-endian bytes, rsi = limbs)
store:
    mov rax, [rsi]
    bswap rax
    mov [rdi + 24], rax
    mov rax, [rsi + 8]
    bswap rax
    mov [rdi + 16], rax
    mov rax, [rsi + 16]
    bswap rax
    mov [rdi + 8], rax
    mov rax, [rsi + 24]
    bswap rax
    mov [rdi], rax
    ret

; below(rsi = limbs, rdx = limbs) -> CF set when the first is smaller
below:
    mov rax, [rsi]
    cmp rax, [rdx]
    mov rax, [rsi + 8]
    sbb rax, [rdx + 8]
    mov rax, [rsi + 16]
    sbb rax, [rdx + 16]
    mov rax, [rsi + 24]
    sbb rax, [rdx + 24]
    ret

; set_scalar(rsi = 32 bytes) -> 0 | -EBADMSG unless 0 < value < group order
; Also prepares b.
set_scalar:
    push r12
    mov r12, rsi
    lea rdi, [scalar]
    mov ecx, FE
    rep movsb
    lea rdi, [t0]
    mov rsi, r12
    call load
    mov rax, [t0]
    or rax, [t0 + 8]
    or rax, [t0 + 16]
    or rax, [t0 + 24]
    jz .bad
    lea rsi, [t0]
    lea rdx, [order]
    call below
    jnc .bad
    F fmul, b_mont, curve_b, r_squared
    xor eax, eax
    pop r12
    ret
.bad:
    mov rax, -EBADMSG
    pop r12
    ret

; affine(rbx = 32 bytes for x, r12 = 32 bytes for y or 0) -> 0 | -EBADMSG when
; the total is the identity
affine:
    push r13
    lea rsi, [acc + PZ]
    mov rax, [rsi]
    or rax, [rsi + 8]
    or rax, [rsi + 16]
    or rax, [rsi + 24]
    jz .bad
    ; 1 / Z = Z^(p - 2); the exponent is public
    lea rdi, [zinv]
    lea rsi, [one_mont]
    mov ecx, FE / 8
    rep movsq
    mov r13d, 255
.bit:
    F fmul, zinv, zinv, zinv
    lea rax, [minus_2]
    bt [rax], r13
    jnc .next
    F fmul, zinv, zinv, acc + PZ
.next:
    dec r13d
    jns .bit
    F fmul, t0, acc + PX, zinv
    F fmul, t0, t0, one             ; out of the Montgomery form
    mov rdi, rbx
    lea rsi, [t0]
    call store
    test r12, r12
    jz .done
    F fmul, t0, acc + PY, zinv
    F fmul, t0, t0, one
    mov rdi, r12
    lea rsi, [t0]
    call store
.done:
    xor eax, eax
    pop r13
    ret
.bad:
    mov rax, -EBADMSG
    pop r13
    ret

; p256_public(out65, scalar32) -> 0 | -EBADMSG: the point 04 X Y
; A scalar outside [1, n - 1] is refused, so the caller draws another.
FUNC p256_public
    push rbx
    push r12
    sub rsp, 8
    mov rbx, rdi
    call set_scalar
    test rax, rax
    jnz .out
    F fmul, base + PX, base_x, r_squared
    F fmul, base + PY, base_y, r_squared
    lea rsi, [one_mont]
    lea rdi, [base + PZ]
    mov ecx, FE / 8
    rep movsq
    call multiply
    mov byte [rbx], 4
    inc rbx
    lea r12, [rbx + FE]
    call affine
.out:
    add rsp, 8
    pop r12
    pop rbx
    ret

; p256_ecdh(out32, scalar32, point, length) -> 0 | -EBADMSG
; The peer's point has to be an uncompressed one on the curve. The result is
; the shared point's x coordinate.
FUNC p256_ecdh
    push rbx
    push r12
    push r13
    mov rbx, rdi
    mov r12, rdx                    ; point
    mov r13, rcx
    call set_scalar
    test rax, rax
    jnz .out
    cmp r13, 65
    jne .bad
    cmp byte [r12], 4
    jne .bad
    lea rdi, [t1]                   ; x
    lea rsi, [r12 + 1]
    call load
    lea rdi, [t2]                   ; y
    lea rsi, [r12 + 33]
    call load
    lea rsi, [t1]
    lea rdx, [prime]
    call below
    jnc .bad
    lea rsi, [t2]
    lea rdx, [prime]
    call below
    jnc .bad
    F fmul, base + PX, t1, r_squared
    F fmul, base + PY, t2, r_squared
    lea rsi, [one_mont]
    lea rdi, [base + PZ]
    mov ecx, FE / 8
    rep movsq
    ; y^2 = x^3 - 3 x + b
    F fmul, t0, base + PY, base + PY
    F fmul, t1, base + PX, base + PX
    F fmul, t1, t1, base + PX
    F fsub, t1, t1, base + PX
    F fsub, t1, t1, base + PX
    F fsub, t1, t1, base + PX
    F fadd, t1, t1, b_mont
    mov rax, [t0]
    xor rax, [t1]
    mov rdx, [t0 + 8]
    xor rdx, [t1 + 8]
    or rax, rdx
    mov rdx, [t0 + 16]
    xor rdx, [t1 + 16]
    or rax, rdx
    mov rdx, [t0 + 24]
    xor rdx, [t1 + 24]
    or rax, rdx
    jnz .bad
    call multiply
    xor r12d, r12d
    call affine
    jmp .out
.bad:
    mov rax, -EBADMSG
.out:
    pop r13
    pop r12
    pop rbx
    ret
