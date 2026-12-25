; Ed25519 signature verification (RFC 8032), for passkeys. Field elements are
; those of x25519.asm; points are in extended coordinates (X, Y, Z, T) with
; x = X/Z, y = Y/Z and T = XY/Z. Verification handles no secrets, so nothing
; here runs in constant time. The working storage is static: a process verifies
; one signature at a time.

%include "macros.inc"
%include "crypto.inc"

extern fe_mul, fe_add, fe_sub, fe_reduce
extern sha512_desc, hash_init, hash_update, hash_final, mem_copy, mem_eq

%define FE    32
%define PT    128
%define PT_X  0
%define PT_Y  32
%define PT_Z  64
%define PT_T  96

section .rodata
align 8
ed_d:     dq 0x75eb4dca135978a3, 0x00700a4d4141d8ab, 0x8cc740797779e898, 0x52036cee2b6ffe73
ed_2d:    dq 0xebd69b9426b2f159, 0x00e0149a8283b156, 0x198e80f2eef3d130, 0x2406d9dc56dffce7
ed_sqrtm1: dq 0xc4ee1b274a0ea0b0, 0x2f431806ad2fe478, 0x2b4d00993dfbd7a7, 0x2b8324804fc1df0b
ed_l:     dq 0x5812631a5cf5d3ed, 0x14def9dea2f79cd6, 0x0000000000000000, 0x1000000000000000
ed_p:     dq 0xffffffffffffffed, 0xffffffffffffffff, 0xffffffffffffffff, 0x7fffffffffffffff
; the base point
base:     dq 0xc9562d608f25d51a, 0x692cc7609525a7b2, 0xc0a4e231fdd6dc5c, 0x216936d3cd6e53fe
          dq 0x6666666666666658, 0x6666666666666666, 0x6666666666666666, 0x6666666666666666
          dq 1, 0, 0, 0
          dq 0x6dde8ab3a5b7dda3, 0x20f09f80775152f5, 0x66ea4e8e64abe37d, 0x67875f0fd78b7665
identity: dq 0, 0, 0, 0,  1, 0, 0, 0,  1, 0, 0, 0,  0, 0, 0, 0
one:      dq 1, 0, 0, 0
zero:     dq 0, 0, 0, 0
; exponents, little-endian
e_invert: dq 0xffffffffffffffeb, 0xffffffffffffffff, 0xffffffffffffffff, 0x7fffffffffffffff
e_root:   dq 0xfffffffffffffffd, 0xffffffffffffffff, 0xffffffffffffffff, 0x0fffffffffffffff

section .bss align=16
a_point:  resb PT                   ; -A
ab_point: resb PT                   ; B - A
r_point:  resb PT
t_a:      resb FE
t_b:      resb FE
t_c:      resb FE
t_d:      resb FE
t_e:      resb FE
t_f:      resb FE
t_g:      resb FE
t_h:      resb FE
u:        resb FE
v:        resb FE
v3:       resb FE
x:        resb FE
y:        resb FE
chk:      resb FE
pow_base: resb FE
s_scalar: resb FE
h_scalar: resb FE
digest:   resb 64
encoded:  resb FE
ctx:      resb HASHCTX_size

section .text

%macro OP3 4                        ; function, r, a, b
    lea rdi, [%2]
    lea rsi, [%3]
    lea rdx, [%4]
    call %1
%endmacro
%define MUL(r, a, b) OP3 fe_mul, r, a, b
%define ADD_(r, a, b) OP3 fe_add, r, a, b
%define SUB_(r, a, b) OP3 fe_sub, r, a, b

; point_add(rdi = r, rsi = p, rdx = q): the complete formulas for a = -1, which
; also double. r may be p or q.
point_add:
    push rbx
    push r12
    push r13
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx

    lea rdi, [t_e]                  ; y1 - x1
    lea rsi, [r12 + PT_Y]
    lea rdx, [r12 + PT_X]
    call fe_sub
    lea rdi, [t_f]                  ; y2 - x2
    lea rsi, [r13 + PT_Y]
    lea rdx, [r13 + PT_X]
    call fe_sub
    MUL(t_a, t_e, t_f)
    lea rdi, [t_e]                  ; y1 + x1
    lea rsi, [r12 + PT_Y]
    lea rdx, [r12 + PT_X]
    call fe_add
    lea rdi, [t_f]
    lea rsi, [r13 + PT_Y]
    lea rdx, [r13 + PT_X]
    call fe_add
    MUL(t_b, t_e, t_f)
    lea rdi, [t_c]                  ; t1 t2 2d
    lea rsi, [r12 + PT_T]
    lea rdx, [r13 + PT_T]
    call fe_mul
    lea rdi, [t_c]
    mov rsi, rdi
    lea rdx, [ed_2d]
    call fe_mul
    lea rdi, [t_d]                  ; 2 z1 z2
    lea rsi, [r12 + PT_Z]
    lea rdx, [r13 + PT_Z]
    call fe_mul
    ADD_(t_d, t_d, t_d)
    SUB_(t_e, t_b, t_a)
    SUB_(t_f, t_d, t_c)
    ADD_(t_g, t_d, t_c)
    ADD_(t_h, t_b, t_a)
    lea rdi, [rbx + PT_X]
    lea rsi, [t_e]
    lea rdx, [t_f]
    call fe_mul
    lea rdi, [rbx + PT_Y]
    lea rsi, [t_g]
    lea rdx, [t_h]
    call fe_mul
    lea rdi, [rbx + PT_T]
    lea rsi, [t_e]
    lea rdx, [t_h]
    call fe_mul
    lea rdi, [rbx + PT_Z]
    lea rsi, [t_f]
    lea rdx, [t_g]
    call fe_mul
    pop r13
    pop r12
    pop rbx
    ret

; power(rdi = r, rsi = base, rdx = 32-byte exponent)
power:
    push rbx
    push r12
    push r13
    mov rbx, rdi
    mov r12, rdx
    lea rdi, [pow_base]
    mov edx, FE
    call mem_copy
    mov rdi, rbx
    lea rsi, [one]
    mov edx, FE
    call mem_copy
    mov r13d, 254
.bit:
    mov rdi, rbx
    mov rsi, rbx
    mov rdx, rbx
    call fe_mul
    mov rax, r13
    shr rax, 6
    mov rax, [r12 + 8 * rax]
    bt rax, r13
    jnc .next
    mov rdi, rbx
    mov rsi, rbx
    lea rdx, [pow_base]
    call fe_mul
.next:
    dec r13
    jns .bit
    pop r13
    pop r12
    pop rbx
    ret

; less(rdi = a, rsi = b) -> CF set when a < b, as 256-bit numbers
less:
    mov rax, [rdi]
    sub rax, [rsi]
    mov rax, [rdi + 8]
    sbb rax, [rsi + 8]
    mov rax, [rdi + 16]
    sbb rax, [rsi + 16]
    mov rax, [rdi + 24]
    sbb rax, [rsi + 24]
    ret

; same(rdi = a, rsi = b) -> 1 when they are the same field element
same:
    push rbx
    sub rsp, 2 * FE
    mov rbx, rsi
    mov rsi, rdi
    mov rdi, rsp
    call fe_reduce
    lea rdi, [rsp + FE]
    mov rsi, rbx
    call fe_reduce
    mov rdi, rsp
    mov esi, FE
    lea rdx, [rsp + FE]
    mov ecx, FE
    call mem_eq
    add rsp, 2 * FE
    pop rbx
    ret

; decode_negated(rsi = 32 bytes) -> 0 | -EBADMSG: a_point = minus the point
decode_negated:
    push rbx
    lea rdi, [y]
    mov edx, FE
    call mem_copy
    movzx ebx, byte [y + 31]
    shr ebx, 7                      ; the sign of x
    and byte [y + 31], 0x7f
    lea rdi, [y]
    lea rsi, [ed_p]
    call less
    jnc .bad
    MUL(u, y, y)
    MUL(v, u, ed_d)
    SUB_(u, u, one)                 ; y^2 - 1
    ADD_(v, v, one)                 ; d y^2 + 1
    MUL(v3, v, v)
    MUL(v3, v3, v)
    MUL(x, v3, v3)
    MUL(x, x, v)                    ; v^7
    MUL(x, x, u)
    lea rdi, [x]
    mov rsi, rdi
    lea rdx, [e_root]
    call power
    MUL(x, x, v3)
    MUL(x, x, u)                    ; u v^3 (u v^7)^((p-5)/8)
    MUL(chk, x, x)
    MUL(chk, chk, v)
    lea rdi, [chk]
    lea rsi, [u]
    call same
    test eax, eax
    jnz .root
    SUB_(u, zero, u)
    lea rdi, [chk]
    lea rsi, [u]
    call same
    test eax, eax
    jz .bad
    MUL(x, x, ed_sqrtm1)
.root:
    lea rdi, [x]
    mov rsi, rdi
    call fe_reduce
    mov rax, [x]
    or rax, [x + 8]
    or rax, [x + 16]
    or rax, [x + 24]
    jnz .signed
    test ebx, ebx
    jnz .bad                        ; there is no -0
.signed:
    ; -A wants the x whose sign is the other one
    mov eax, [x]
    and eax, 1
    cmp eax, ebx
    jne .placed
    SUB_(x, zero, x)
.placed:
    lea rdi, [a_point + PT_X]
    lea rsi, [x]
    mov edx, FE
    call mem_copy
    lea rdi, [a_point + PT_Y]
    lea rsi, [y]
    mov edx, FE
    call mem_copy
    lea rdi, [a_point + PT_Z]
    lea rsi, [one]
    mov edx, FE
    call mem_copy
    lea rdi, [a_point + PT_T]
    lea rsi, [x]
    lea rdx, [y]
    call fe_mul
    xor eax, eax
    pop rbx
    ret
.bad:
    mov rax, -EBADMSG
    pop rbx
    ret

; reduce_l(rsi = 64 bytes, little-endian): h_scalar = that number mod L
reduce_l:
    xor r8d, r8d
    xor r9d, r9d
    xor r10d, r10d
    xor r11d, r11d
    mov ecx, 511
.bit:
    mov rax, rcx
    shr rax, 6
    mov rax, [rsi + 8 * rax]
    bt rax, rcx                     ; CF = the next bit
    adc r8, r8
    adc r9, r9
    adc r10, r10
    adc r11, r11                    ; below 2 L < 2^254
    mov rax, r8
    mov rdx, r9
    mov rdi, r10
    push r11
    sub rax, [ed_l]
    sbb rdx, [ed_l + 8]
    sbb rdi, [ed_l + 16]
    sbb r11, [ed_l + 24]
    jc .keep
    mov r8, rax
    mov r9, rdx
    mov r10, rdi
    add rsp, 8
    jmp .next
.keep:
    pop r11
.next:
    dec ecx
    jns .bit
    mov [h_scalar], r8
    mov [h_scalar + 8], r9
    mov [h_scalar + 16], r10
    mov [h_scalar + 24], r11
    ret

; ed25519_verify(public32, signature64, message, len) -> 0 | -EBADMSG
FUNC ed25519_verify
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov rbx, rdi                    ; the key
    mov r12, rsi                    ; R || S
    mov r13, rdx
    mov r14, rcx

    lea rdi, [s_scalar]
    lea rsi, [r12 + 32]
    mov edx, FE
    call mem_copy
    lea rdi, [s_scalar]
    lea rsi, [ed_l]
    call less
    jnc .bad
    mov rsi, rbx
    call decode_negated
    test rax, rax
    jnz .bad

    ; h = SHA-512(R || A || message) mod L
    lea rdi, [ctx]
    lea rsi, [sha512_desc]
    call hash_init
    lea rdi, [ctx]
    mov rsi, r12
    mov edx, 32
    call hash_update
    lea rdi, [ctx]
    mov rsi, rbx
    mov edx, 32
    call hash_update
    lea rdi, [ctx]
    mov rsi, r13
    mov rdx, r14
    call hash_update
    lea rdi, [ctx]
    lea rsi, [digest]
    call hash_final
    lea rsi, [digest]
    call reduce_l

    ; [S]B + [h](-A), both scalars at once
    lea rdi, [ab_point]
    lea rsi, [base]
    lea rdx, [a_point]
    call point_add
    lea rdi, [r_point]
    lea rsi, [identity]
    mov edx, PT
    call mem_copy
    mov r15d, 252                   ; both scalars are below L < 2^253
.bit:
    lea rdi, [r_point]
    mov rsi, rdi
    mov rdx, rdi
    call point_add
    mov rax, r15
    shr rax, 6
    lea rdx, [s_scalar]
    mov rcx, [rdx + 8 * rax]
    lea rdx, [h_scalar]
    mov rax, [rdx + 8 * rax]
    xor ebx, ebx
    bt rcx, r15
    adc ebx, 0
    bt rax, r15
    jnc .chosen
    add ebx, 2
.chosen:
    test ebx, ebx
    jz .next
    lea rdx, [base]
    cmp ebx, 1
    je .add
    lea rdx, [a_point]
    cmp ebx, 2
    je .add
    lea rdx, [ab_point]
.add:
    lea rdi, [r_point]
    mov rsi, rdi
    call point_add
.next:
    dec r15
    jns .bit

    ; encode the sum and compare it with R
    lea rdi, [t_a]
    lea rsi, [r_point + PT_Z]
    lea rdx, [e_invert]
    call power
    MUL(x, r_point + PT_X, t_a)
    MUL(y, r_point + PT_Y, t_a)
    lea rdi, [x]
    mov rsi, rdi
    call fe_reduce
    lea rdi, [encoded]
    lea rsi, [y]
    call fe_reduce
    mov al, [x]
    shl al, 7
    or [encoded + 31], al
    lea rdi, [encoded]
    mov esi, FE
    mov rdx, r12
    mov ecx, FE
    call mem_eq
    test eax, eax
    jz .bad
    xor eax, eax
    jmp .out
.bad:
    mov rax, -EBADMSG
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
