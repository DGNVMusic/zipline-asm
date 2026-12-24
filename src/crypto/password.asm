; Password hashes in the PHC string format the `argon2` npm package writes:
;   $argon2id$v=19$m=65536,t=3,p=4$<salt>$<hash>

%include "macros.inc"
%include "crypto.inc"

extern argon2id, random_bytes, b64_encode, b64_decode, ct_eq
extern mem_copy, mem_eq, find_byte, parse_u64

%define SALT_LEN 16
%define HASH_LEN 32
%define SALT_MAX 64
%define HASH_MAX 128

section .rodata
LSTR default_prefix, "$argon2id$v=19$m=65536,t=3,p=4$"   ; the library defaults
LSTR prefix_m, "$argon2id$v=19$m="
LSTR prefix_t, "t="
LSTR prefix_p, "p="

section .text

; password_hash(password, len, out) -> length | -errno       (out: 128 bytes)
FUNC password_hash
    push rbx
    push r12
    push r13
    sub rsp, ARGON2_size + SALT_LEN + HASH_LEN
%define SALT (rsp + ARGON2_size)
%define HASH (rsp + ARGON2_size + SALT_LEN)
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx

    lea rdi, [SALT]
    mov esi, SALT_LEN
    call random_bytes
    test rax, rax
    js .out

    mov qword [rsp + ARGON2.t], 3
    mov qword [rsp + ARGON2.m], 65536
    mov qword [rsp + ARGON2.p], 4
    mov [rsp + ARGON2.pass], rbx
    mov [rsp + ARGON2.pass_len], r12
    lea rax, [SALT]
    mov [rsp + ARGON2.salt], rax
    mov qword [rsp + ARGON2.salt_len], SALT_LEN
    mov qword [rsp + ARGON2.secret_len], 0
    mov qword [rsp + ARGON2.ad_len], 0
    lea rax, [HASH]
    mov [rsp + ARGON2.out], rax
    mov qword [rsp + ARGON2.out_len], HASH_LEN
    mov rdi, rsp
    call argon2id
    test rax, rax
    js .out

    mov rdi, r13
    lea rsi, [default_prefix]
    mov edx, default_prefix_len
    call mem_copy
    mov rbx, rax
    mov rdi, rax
    lea rsi, [SALT]
    mov edx, SALT_LEN
    mov ecx, B64_NOPAD
    call b64_encode
    add rbx, rax
    mov byte [rbx], '$'
    inc rbx
    mov rdi, rbx
    lea rsi, [HASH]
    mov edx, HASH_LEN
    mov ecx, B64_NOPAD
    call b64_encode
    add rax, rbx
    sub rax, r13
.out:
    add rsp, ARGON2_size + SALT_LEN + HASH_LEN
    pop r13
    pop r12
    pop rbx
    ret
%undef SALT
%undef HASH

; The verifier walks the string with r12 = cursor, r13 = bytes left.
struc PV
    .params   resb ARGON2_size
    .salt     resb SALT_MAX + 4
    .expected resb HASH_MAX + 4
    .actual   resb HASH_MAX
endstruc

; consume a literal prefix
%macro LITERAL 1
    cmp r13, %1_len
    jb .malformed
    mov rdi, r12
    mov esi, %1_len
    lea rdx, [%1]
    mov ecx, %1_len
    call mem_eq
    test eax, eax
    jz .malformed
    add r12, %1_len
    sub r13, %1_len
%endmacro

; consume up to a delimiter: rdi, rsi = the field before it
%macro FIELD 1
    mov rdi, r12
    mov rsi, r13
    mov edx, %1
    call find_byte
    test rax, rax
    js .malformed
    mov rdi, r12
    mov rsi, rax
    lea r12, [r12 + rax + 1]
    sub r13, rax
    dec r13
%endmacro

%macro NUMBER 2
    FIELD %1
    call parse_u64
    test rax, rax
    js .malformed
    mov [rsp + PV.params + %2], rax
%endmacro

; password_verify(password, len, hash, hash_len) -> 1 | 0 | -errno
; -EINVAL: not an argon2id hash we accept.
FUNC password_verify
    push rbx
    push r12
    push r13
    sub rsp, PV_size
    mov [rsp + PV.params + ARGON2.pass], rdi
    mov [rsp + PV.params + ARGON2.pass_len], rsi
    mov r12, rdx
    mov r13, rcx

    LITERAL prefix_m
    NUMBER ',', ARGON2.m
    LITERAL prefix_t
    NUMBER ',', ARGON2.t
    LITERAL prefix_p
    NUMBER '$', ARGON2.p

    FIELD '$'                       ; salt
    cmp rsi, SALT_MAX * 4 / 3
    ja .malformed
    mov rdx, rsi
    mov rsi, rdi
    lea rdi, [rsp + PV.salt]
    call b64_decode
    test rax, rax
    js .malformed
    mov [rsp + PV.params + ARGON2.salt_len], rax
    lea rax, [rsp + PV.salt]
    mov [rsp + PV.params + ARGON2.salt], rax

    cmp r13, HASH_MAX * 4 / 3       ; the rest is the hash
    ja .malformed
    lea rdi, [rsp + PV.expected]
    mov rsi, r12
    mov rdx, r13
    call b64_decode
    test rax, rax
    js .malformed
    mov rbx, rax                    ; hash length (argon2id checks >= 4)

    mov qword [rsp + PV.params + ARGON2.secret_len], 0
    mov qword [rsp + PV.params + ARGON2.ad_len], 0
    lea rax, [rsp + PV.actual]
    mov [rsp + PV.params + ARGON2.out], rax
    mov [rsp + PV.params + ARGON2.out_len], rbx
    lea rdi, [rsp + PV.params]
    call argon2id
    test rax, rax
    js .out
    lea rdi, [rsp + PV.actual]
    lea rsi, [rsp + PV.expected]
    mov rdx, rbx
    call ct_eq
.out:
    add rsp, PV_size
    pop r13
    pop r12
    pop rbx
    ret
.malformed:
    mov rax, -EINVAL
    jmp .out
