; Unsigned integers as arrays of 64-bit limbs, least significant first, and
; Montgomery arithmetic over an odd modulus. Only signature verification uses
; this, so everything here works on public values and none of it needs to run
; in constant time.

%include "macros.inc"
%include "crypto.inc"

section .text

; bn_from_be(limbs, nlimbs, bytes, len) -> 0 | -EINVAL when it does not fit
FUNC bn_from_be
    xor eax, eax
    mov r8, rsi
.clear:
    test r8, r8
    jz .skip
    dec r8
    mov [rdi + 8 * r8], rax
    jmp .clear
.skip:                              ; leading zero bytes
    test rcx, rcx
    jz .done
    cmp byte [rdx], 0
    jne .fill
    inc rdx
    dec rcx
    jmp .skip
.fill:
    mov rax, rsi
    shl rax, 3
    cmp rcx, rax
    ja .big
    xor r8d, r8d                    ; byte position, from the low end
.byte:
    dec rcx
    mov al, [rdx + rcx]
    mov [rdi + r8], al              ; little-endian limbs are one byte string
    inc r8
    test rcx, rcx
    jnz .byte
.done:
    xor eax, eax
    ret
.big:
    mov rax, -EINVAL
    ret

; bn_to_be(bytes, len, limbs, nlimbs): the value, padded to len bytes
FUNC bn_to_be
    shl rcx, 3                      ; limb bytes
    xor r8d, r8d
.byte:
    test rsi, rsi
    jz .done
    dec rsi
    xor eax, eax
    cmp r8, rcx
    jae .store
    mov al, [rdx + r8]
.store:
    mov [rdi + rsi], al
    inc r8
    jmp .byte
.done:
    ret

; bn_is_zero(a, n) -> 1 | 0
FUNC bn_is_zero
    xor eax, eax
.next:
    test rsi, rsi
    jz .test
    dec rsi
    or rax, [rdi + 8 * rsi]
    jmp .next
.test:
    test rax, rax
    sete al
    movzx eax, al
    ret

; bn_cmp(a, b, n) -> -1 | 0 | 1
FUNC bn_cmp
.next:
    test rdx, rdx
    jz .equal
    dec rdx
    mov rax, [rdi + 8 * rdx]
    cmp rax, [rsi + 8 * rdx]
    je .next
    mov rax, -1
    jb .done
    mov eax, 1
.done:
    ret
.equal:
    xor eax, eax
    ret

; bn_add(r, a, b, n) -> carry
FUNC bn_add
    xor r8d, r8d
    clc
.next:
    mov rax, [rsi + 8 * r8]
    adc rax, [rdx + 8 * r8]
    mov [rdi + 8 * r8], rax
    inc r8                          ; inc and dec leave the carry alone
    dec rcx
    jnz .next
    setc al
    movzx eax, al
    ret

; bn_sub(r, a, b, n) -> borrow
FUNC bn_sub
    xor r8d, r8d
    clc
.next:
    mov rax, [rsi + 8 * r8]
    sbb rax, [rdx + 8 * r8]
    mov [rdi + 8 * r8], rax
    inc r8
    dec rcx
    jnz .next
    setc al
    movzx eax, al
    ret

; bn_add_mod(r, a, b, mont): a and b below the modulus
FUNC bn_add_mod
    push rbx
    push r12
    push r13
    mov rbx, rdi
    mov r12, [rcx + MONT.m]
    mov r13, [rcx + MONT.n]
    mov rcx, r13
    call bn_add
    test eax, eax
    jnz .reduce
    mov rdi, rbx
    mov rsi, r12
    mov rdx, r13
    call bn_cmp
    test rax, rax
    js .done
.reduce:
    mov rdi, rbx
    mov rsi, rbx
    mov rdx, r12
    mov rcx, r13
    call bn_sub
.done:
    pop r13
    pop r12
    pop rbx
    ret

; bn_sub_mod(r, a, b, mont)
FUNC bn_sub_mod
    push rbx
    push r12
    push r13
    mov rbx, rdi
    mov r12, [rcx + MONT.m]
    mov r13, [rcx + MONT.n]
    mov rcx, r13
    call bn_sub
    test eax, eax
    jz .done
    mov rdi, rbx
    mov rsi, rbx
    mov rdx, r12
    mov rcx, r13
    call bn_add
.done:
    pop r13
    pop r12
    pop rbx
    ret

; mont_init(mont, modulus, nlimbs, rr): modulus odd, nlimbs at most BN_MAX.
; rr is nlimbs of storage that has to live as long as mont does.
FUNC mont_init
    push rbx
    push r12
    push r13
    mov rbx, rdi
    mov [rbx + MONT.m], rsi
    mov [rbx + MONT.n], rdx
    mov [rbx + MONT.rr], rcx

    mov rcx, [rsi]                  ; -1 / m mod 2^64, by Newton's iteration
    mov rax, rcx                    ; right to 3 bits, for any odd number
%rep 5
    mov rdx, rcx
    imul rdx, rax
    mov r8, 2
    sub r8, rdx
    imul rax, r8
%endrep
    neg rax
    mov [rbx + MONT.n0], rax

    ; rr = 2^(128 n) mod m, by doubling 1
    mov rdi, [rbx + MONT.rr]
    xor eax, eax
    mov rcx, [rbx + MONT.n]
    rep stosq
    mov rdi, [rbx + MONT.rr]
    mov qword [rdi], 1
    mov r12, [rbx + MONT.n]
    shl r12, 7
.double:
    mov rdi, [rbx + MONT.rr]
    mov rsi, rdi
    mov rdx, rdi
    mov rcx, rbx
    call bn_add_mod
    dec r12
    jnz .double
    pop r13
    pop r12
    pop rbx
    ret

; mont_mul(mont, r, a, b): r = a b / 2^(64 n) mod m, for a, b below m.
; r may be a or b.
FUNC mont_mul
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    mov r12, rsi                    ; r
    mov rsi, rdx                    ; a
    mov rbx, rcx                    ; b
    mov r15, [rdi + MONT.n]
    mov r13, [rdi + MONT.m]
    mov r10, [rdi + MONT.n0]
    sub rsp, 8 * (BN_MAX + 3)
    mov r14, rsp                    ; t, n + 2 limbs
    xor eax, eax
    mov rdi, r14
    lea rcx, [r15 + 2]
    rep stosq
    xor ebp, ebp                    ; i
.outer:
    mov r9, [rbx + 8 * rbp]         ; t += a * b[i]
    xor ecx, ecx
    xor r8d, r8d                    ; carry
.first:
    mov rax, [rsi + 8 * rcx]
    mul r9
    add rax, r8
    adc rdx, 0
    add [r14 + 8 * rcx], rax
    adc rdx, 0
    mov r8, rdx
    inc rcx
    cmp rcx, r15
    jb .first
    add [r14 + 8 * r15], r8
    setc al
    movzx eax, al
    mov [r14 + 8 * r15 + 8], rax

    mov r9, [r14]                   ; t = (t + u m) / 2^64
    imul r9, r10
    mov rax, [r13]
    mul r9
    add rax, [r14]
    adc rdx, 0
    mov r8, rdx
    mov ecx, 1
    jmp .test
.second:
    mov rax, [r13 + 8 * rcx]
    mul r9
    add rax, r8
    adc rdx, 0
    add rax, [r14 + 8 * rcx]
    adc rdx, 0
    mov [r14 + 8 * rcx - 8], rax
    mov r8, rdx
    inc rcx
.test:
    cmp rcx, r15
    jb .second
    mov rax, [r14 + 8 * r15]
    add rax, r8
    mov [r14 + 8 * r15 - 8], rax
    mov rax, [r14 + 8 * r15 + 8]
    adc rax, 0
    mov [r14 + 8 * r15], rax

    inc rbp
    cmp rbp, r15
    jb .outer

    ; t is below 2 m: subtract m once if it is not below m
    cmp qword [r14 + 8 * r15], 0
    jne .reduce
    mov rdi, r14
    mov rsi, r13
    mov rdx, r15
    call bn_cmp
    test rax, rax
    js .copy
.reduce:
    mov rdi, r14
    mov rsi, r14
    mov rdx, r13
    mov rcx, r15
    call bn_sub
.copy:
    mov rdi, r12
    mov rsi, r14
    mov rcx, r15
    rep movsq
    add rsp, 8 * (BN_MAX + 3)
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

; mont_to(mont, r, a): into the Montgomery form
FUNC mont_to
    mov rcx, [rdi + MONT.rr]
    jmp mont_mul

; mont_from(mont, r, a): back out of it
FUNC mont_from
    push rbx
    sub rsp, 8 * BN_MAX
    mov rbx, rdi
    mov r8, rsi
    mov r9, rdx
    mov rdi, rsp
    xor eax, eax
    mov rcx, [rbx + MONT.n]
    rep stosq
    mov qword [rsp], 1
    mov rdi, rbx
    mov rsi, r8
    mov rdx, r9
    mov rcx, rsp
    call mont_mul
    add rsp, 8 * BN_MAX
    pop rbx
    ret

; mont_exp(mont, r, base, exponent, len): r = base^e mod m. base and r are in
; ordinary form, base below m; the exponent is len big-endian bytes.
FUNC mont_exp
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    sub rsp, 2 * 8 * BN_MAX + 8
    mov rbx, rdi
    mov rbp, rsi                    ; r
    mov r12, rcx                    ; exponent
    mov r13, r8
    ; rsp: base in Montgomery form; rsp + 8 BN_MAX: the result so far
    mov rsi, rsp
    call mont_to                    ; (mont, rsp, base)
    ; result = 1 in Montgomery form = rr / 2^(64 n)
    lea rsi, [rsp + 8 * BN_MAX]
    mov rdx, [rbx + MONT.rr]
    mov rdi, rbx
    call mont_from
    xor r14d, r14d                  ; byte
.byte:
    cmp r14, r13
    jae .done
    mov r15d, 7                     ; bit
.bit:
    mov rdi, rbx
    lea rsi, [rsp + 8 * BN_MAX]
    mov rdx, rsi
    mov rcx, rsi
    call mont_mul
    movzx eax, byte [r12 + r14]
    bt eax, r15d
    jnc .next
    mov rdi, rbx
    lea rsi, [rsp + 8 * BN_MAX]
    mov rdx, rsi
    mov rcx, rsp
    call mont_mul
.next:
    dec r15d
    jns .bit
    inc r14
    jmp .byte
.done:
    mov rdi, rbx
    mov rsi, rbp
    lea rdx, [rsp + 8 * BN_MAX]
    call mont_from
    add rsp, 2 * 8 * BN_MAX + 8
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret
