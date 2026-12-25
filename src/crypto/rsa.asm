; RSA signature verification (RFC 8017): PKCS #1 v1.5 and PSS, with moduli of
; 2048 to 8192 bits and SHA-256, SHA-384 or SHA-512. The working storage is
; static: a process verifies one signature at a time.

%include "macros.inc"
%include "crypto.inc"

extern bn_from_be, bn_to_be, bn_cmp, mont_init, mont_exp, mem_eq, mem_copy
extern hash_init, hash_update, hash_final

%define RSA_MIN_BITS 2048
%define RSA_BYTES    (8 * BN_MAX)

section .rodata
; DigestInfo up to the digest itself
prefix256: db 0x30,0x31,0x30,0x0d,0x06,0x09,0x60,0x86,0x48,0x01,0x65,0x03,0x04,0x02,0x01,0x05,0x00,0x04,0x20
prefix384: db 0x30,0x41,0x30,0x0d,0x06,0x09,0x60,0x86,0x48,0x01,0x65,0x03,0x04,0x02,0x02,0x05,0x00,0x04,0x30
prefix512: db 0x30,0x51,0x30,0x0d,0x06,0x09,0x60,0x86,0x48,0x01,0x65,0x03,0x04,0x02,0x03,0x05,0x00,0x04,0x40
PREFIX_LEN equ 19
zeros8: dq 0

section .bss align=16
mont:     resb MONT_size
modulus:  resq BN_MAX
rr:       resq BN_MAX
value:    resq BN_MAX
em:       resb RSA_BYTES
expected: resb RSA_BYTES
digest:   resb HASH_MAX_DIGEST
counter:  resd 1
hashctx:  resb HASHCTX_size

section .text

; public(r12 = SIGCHECK) -> rax = modulus length k | -EBADMSG, rdx = its bits.
; em receives sig^e mod n in k bytes.
public:
    push rbx
    push r13
    push r14
    mov rbx, [r12 + SIGCHECK.key]
    mov r13, [r12 + SIGCHECK.key_len]
.strip:
    test r13, r13
    jz .bad
    cmp byte [rbx], 0
    jne .stripped
    inc rbx
    dec r13
    jmp .strip
.stripped:
    cmp r13, RSA_BYTES
    ja .bad
    movzx eax, byte [rbx]
    bsr eax, eax
    lea r14, [8 * r13 - 7]
    add r14, rax                    ; bits
    cmp r14, RSA_MIN_BITS
    jb .bad
    test byte [rbx + r13 - 1], 1    ; an RSA modulus is odd
    jz .bad
    cmp [r12 + SIGCHECK.sig_len], r13
    jne .bad

    ; the exponent: odd, at least 3, at most 8 bytes
    mov rsi, [r12 + SIGCHECK.exp]
    mov rcx, [r12 + SIGCHECK.exp_len]
.strip_e:
    test rcx, rcx
    jz .bad
    cmp byte [rsi], 0
    jne .stripped_e
    inc rsi
    dec rcx
    jmp .strip_e
.stripped_e:
    cmp rcx, 8
    ja .bad
    test byte [rsi + rcx - 1], 1
    jz .bad
    cmp rcx, 1
    ja .exponent_ok
    cmp byte [rsi], 3
    jb .bad
.exponent_ok:
    push rsi
    push rcx

    lea rdi, [modulus]
    lea rsi, [r13 + 7]
    shr rsi, 3                      ; limbs
    mov rdx, rbx
    mov rcx, r13
    call bn_from_be
    lea rdi, [value]
    lea rsi, [r13 + 7]
    shr rsi, 3
    mov rdx, [r12 + SIGCHECK.sig]
    mov rcx, r13
    call bn_from_be
    lea rdi, [value]
    lea rsi, [modulus]
    lea rdx, [r13 + 7]
    shr rdx, 3
    call bn_cmp
    test rax, rax
    jns .bad_pop                    ; the signature has to be below n
    lea rdi, [mont]
    lea rsi, [modulus]
    lea rdx, [r13 + 7]
    shr rdx, 3
    lea rcx, [rr]
    call mont_init
    pop r8
    pop rcx
    lea rdi, [mont]
    lea rsi, [value]
    lea rdx, [value]
    call mont_exp
    lea rdi, [em]
    mov rsi, r13
    lea rdx, [value]
    lea rcx, [r13 + 7]
    shr rcx, 3
    call bn_to_be
    mov rax, r13
    mov rdx, r14
    jmp .out
.bad_pop:
    add rsp, 16
.bad:
    mov rax, -EBADMSG
.out:
    pop r14
    pop r13
    pop rbx
    ret

; rsa_pkcs1_verify(sigcheck) -> 0 | -EBADMSG
; The encoded message is built and compared whole, so nothing is parsed.
FUNC rsa_pkcs1_verify
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12, rdi
    mov rax, [r12 + SIGCHECK.desc]
    mov r13, [rax + HASHDESC.digest]
    lea r14, [prefix256]
    cmp r13, 32
    je .known
    lea r14, [prefix384]
    cmp r13, 48
    je .known
    lea r14, [prefix512]
    cmp r13, 64
    jne .bad
.known:
    call public
    test rax, rax
    js .bad
    mov rbx, rax                    ; k
    lea r15, [rbx - PREFIX_LEN - 3]
    sub r15, r13                    ; the length of the FF run
    cmp r15, 8
    jl .bad
    mov word [expected], 0x0100
    lea rdi, [expected + 2]
    mov al, 0xff
    mov rcx, r15
    rep stosb
    mov byte [rdi], 0
    inc rdi
    mov rsi, r14
    mov edx, PREFIX_LEN
    call mem_copy
    mov rdi, rax
    mov rsi, [r12 + SIGCHECK.hash]
    mov rdx, r13
    call mem_copy
    lea rdi, [em]
    mov rsi, rbx
    lea rdx, [expected]
    mov rcx, rbx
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

; mgf1_xor(rbx = HASHDESC, rsi = seed (one digest), rdi = data, rdx = length)
mgf1_xor:
    push r12
    push r13
    push r14
    push r15
    sub rsp, 8
    mov r12, rsi
    mov r13, rdi
    mov r14, rdx
    mov dword [counter], 0          ; big-endian
    xor r15d, r15d                  ; block number
.block:
    test r14, r14
    jz .done
    mov eax, r15d
    bswap eax
    mov [counter], eax
    lea rdi, [hashctx]
    mov rsi, rbx
    call hash_init
    lea rdi, [hashctx]
    mov rsi, r12
    mov rdx, [rbx + HASHDESC.digest]
    call hash_update
    lea rdi, [hashctx]
    lea rsi, [counter]
    mov edx, 4
    call hash_update
    lea rdi, [hashctx]
    lea rsi, [digest]
    call hash_final
    mov rcx, [rbx + HASHDESC.digest]
    cmp rcx, r14
    cmova rcx, r14
    sub r14, rcx
    xor eax, eax
    lea r8, [digest]
.xor:
    mov dl, [r8 + rax]
    xor [r13], dl
    inc r13
    inc rax
    cmp rax, rcx
    jb .xor
    inc r15d
    jmp .block
.done:
    add rsp, 8
    pop r15
    pop r14
    pop r13
    pop r12
    ret

; rsa_pss_verify(sigcheck) -> 0 | -EBADMSG          (RFC 8017, 9.1.2)
; The same hash serves for the message and for MGF1.
FUNC rsa_pss_verify
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    sub rsp, 8
    mov r12, rdi
    mov rbx, [r12 + SIGCHECK.desc]
    call public
    test rax, rax
    js .bad
    lea r13, [em]                   ; EM
    dec rdx                         ; emBits
    lea r14, [rdx + 7]
    shr r14, 3                      ; emLen
    cmp r14, rax
    je .whole
    cmp byte [r13], 0               ; EM is one byte shorter than the modulus
    jne .bad
    inc r13
.whole:
    lea r15, [8 * r14]
    sub r15, rdx                    ; unused top bits of EM, 0..7
    mov rbp, [rbx + HASHDESC.digest]
    mov rax, [r12 + SIGCHECK.salt_len]
    cmp rax, RSA_BYTES
    ja .bad
    lea rax, [rax + rbp + 2]
    cmp r14, rax
    jb .bad
    cmp byte [r13 + r14 - 1], 0xbc
    jne .bad
    mov ecx, r15d
    mov eax, 0xff00
    shr eax, cl                     ; al = the bits that must be clear
    test [r13], al
    jnz .bad

    mov rdx, r14
    sub rdx, rbp
    dec rdx                         ; DB length
    lea rsi, [r13 + rdx]            ; H
    mov rdi, r13
    mov [rsp], rdx
    call mgf1_xor
    mov rdx, [rsp]
    mov ecx, r15d
    mov eax, 0xff
    shr eax, cl
    and [r13], al
    ; DB = zeros, 01, salt
    mov rcx, rdx
    sub rcx, [r12 + SIGCHECK.salt_len]
    dec rcx
    xor eax, eax
.zero:
    cmp rax, rcx
    jae .zeros_done
    cmp byte [r13 + rax], 0
    jne .bad
    inc rax
    jmp .zero
.zeros_done:
    cmp byte [r13 + rcx], 1
    jne .bad

    ; H' = Hash(8 zero bytes, the message digest, salt)
    lea rdi, [hashctx]
    mov rsi, rbx
    call hash_init
    lea rdi, [hashctx]
    lea rsi, [zeros8]
    mov edx, 8
    call hash_update
    lea rdi, [hashctx]
    mov rsi, [r12 + SIGCHECK.hash]
    mov rdx, rbp
    call hash_update
    lea rdi, [hashctx]
    mov rax, [rsp]
    sub rax, [r12 + SIGCHECK.salt_len]
    lea rsi, [r13 + rax]
    mov rdx, [r12 + SIGCHECK.salt_len]
    call hash_update
    lea rdi, [hashctx]
    lea rsi, [digest]
    call hash_final
    mov rax, [rsp]
    lea rdx, [r13 + rax]
    lea rdi, [digest]
    mov rsi, rbp
    mov rcx, rbp
    call mem_eq
    test eax, eax
    jz .bad
    xor eax, eax
    jmp .out
.bad:
    mov rax, -EBADMSG
.out:
    add rsp, 8
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret
