; Test-only front end to the crypto units, for differential testing.
; stdin: one operation byte, then fields, each a 32-bit length and its bytes.
; stdout: the raw result. Exit status 1 if the operation reported an error.

%include "macros.inc"
%include "crypto.inc"

extern write_all
extern sha1_desc, sha256_desc, sha384_desc, sha512_desc, hash_oneshot, hmac, pbkdf2
extern secret_encrypt, secret_decrypt, token_create, token_encrypt, token_decrypt
extern password_hash, password_verify, argon2id, b64_encode, b64_decode, fmt_u64
extern x25519, chacha_seal, chacha_open
extern p256_public, p256_ecdh
extern ecdsa_p256_verify, ecdsa_p384_verify, rsa_pkcs1_verify, rsa_pss_verify

%define IN_MAX  (1 << 20)
%define OUT_MAX (1 << 21)
%define FIELDS  8

section .bss align=16
input:  resb IN_MAX
output: resb OUT_MAX
fptr:   resq FIELDS
flen:   resq FIELDS
params: resb ARGON2_size
sigcheck: resb SIGCHECK_size

section .text

; descriptor for the algorithm named by the first byte of field 0
algorithm:
    mov rax, [fptr]
    movzx eax, byte [rax]
    lea rdi, [sha1_desc]
    cmp al, '1'
    je .done
    lea rdi, [sha256_desc]
    cmp al, '2'
    je .done
    lea rdi, [sha384_desc]
    cmp al, '3'
    je .done
    lea rdi, [sha512_desc]
.done:
    ret

; a field holding a 32-bit integer
%macro INT 2
    mov rax, [fptr + 8 * %2]
    mov %1, [rax]
%endmacro

global _start:function
_start:
    xor ebx, ebx                    ; bytes read
.read:
    xor edi, edi
    lea rsi, [input + rbx]
    mov edx, IN_MAX
    sub rdx, rbx
    SYSCALL SYS_read
    test rax, rax
    js .fail
    jz .split
    add rbx, rax
    jmp .read
.split:
    xor ecx, ecx                    ; field number
    mov r8d, 1                      ; offset
.field:
    lea rax, [r8 + 4]
    cmp rax, rbx
    ja .dispatch
    cmp ecx, FIELDS
    jae .fail
    lea rax, [input]
    mov edx, [rax + r8]
    add r8, 4
    lea rsi, [rax + r8]
    lea rdi, [fptr]
    mov [rdi + 8 * rcx], rsi
    lea rdi, [flen]
    mov [rdi + 8 * rcx], rdx
    add r8, rdx
    inc ecx
    jmp .field

.dispatch:
    mov al, [input]
%macro OP 2
    cmp al, %1
    je %2
%endmacro
    OP 'H', .hash
    OP 'M', .hmac
    OP 'P', .pbkdf2
    OP 'E', .encrypt
    OP 'D', .decrypt
    OP 'h', .password_hash
    OP 'v', .password_verify
    OP 'T', .token_create
    OP 'e', .token_encrypt
    OP 'd', .token_decrypt
    OP 'A', .argon2
    OP '6', .b64_encode
    OP '7', .b64_decode
    OP 'X', .x25519
    OP 'S', .seal
    OP 'O', .open
    OP 'V', .ecdsa
    OP 'R', .rsa
    OP 'K', .p256_public
    OP 'k', .p256_ecdh
    jmp .fail

.hash:
    call algorithm
    mov r15, [rdi + HASHDESC.digest]
    mov rsi, [fptr + 8]
    mov rdx, [flen + 8]
    lea rcx, [output]
    call hash_oneshot
    jmp .emit_r15
.hmac:
    call algorithm
    mov r15, [rdi + HASHDESC.digest]
    mov rsi, [fptr + 8]
    mov rdx, [flen + 8]
    mov rcx, [fptr + 16]
    mov r8, [flen + 16]
    lea r9, [output]
    call hmac
    jmp .emit_r15
.pbkdf2:
    call algorithm
    sub rsp, PBKDF2_size
    mov [rsp + PBKDF2.desc], rdi
    mov rax, [fptr + 8]
    mov [rsp + PBKDF2.pass], rax
    mov rax, [flen + 8]
    mov [rsp + PBKDF2.pass_len], rax
    mov rax, [fptr + 16]
    mov [rsp + PBKDF2.salt], rax
    mov rax, [flen + 16]
    mov [rsp + PBKDF2.salt_len], rax
    INT ecx, 3
    mov [rsp + PBKDF2.iter], rcx
    INT r15d, 4
    mov [rsp + PBKDF2.out_len], r15
    lea rax, [output]
    mov [rsp + PBKDF2.out], rax
    mov rdi, rsp
    call pbkdf2
    jmp .emit_r15
.encrypt:
    mov rdi, [fptr + 8]
    mov rsi, [flen + 8]
    mov rdx, [fptr]
    mov rcx, [flen]
    lea r8, [output]
    call secret_encrypt
    jmp .emit_rax
.decrypt:
    mov rdi, [fptr + 8]
    mov rsi, [flen + 8]
    mov rdx, [fptr]
    mov rcx, [flen]
    lea r8, [output]
    call secret_decrypt
    jmp .emit_rax
.password_hash:
    mov rdi, [fptr]
    mov rsi, [flen]
    lea rdx, [output]
    call password_hash
    jmp .emit_rax
.password_verify:
    mov rdi, [fptr]
    mov rsi, [flen]
    mov rdx, [fptr + 8]
    mov rcx, [flen + 8]
    call password_verify
    test rax, rax
    js .fail
    add al, '0'
    mov [output], al
    mov eax, 1
    jmp .emit_rax
.token_create:
    lea rdi, [output]
    call token_create
    jmp .emit_rax
.token_encrypt:
    mov rdi, [fptr + 8]
    mov rsi, [flen + 8]
    mov rdx, [fptr]
    mov rcx, [flen]
    lea r8, [output]
    call token_encrypt
    jmp .emit_rax
.token_decrypt:                     ; "<milliseconds>\n<token>"
    mov rdi, [fptr + 8]
    mov rsi, [flen + 8]
    mov rdx, [fptr]
    mov rcx, [flen]
    lea r8, [output + 32]
    call token_decrypt
    test rax, rax
    js .fail
    mov r15, rax
    lea rdi, [output]
    mov rsi, rdx
    call fmt_u64
    mov byte [rax], 10
    lea rdi, [rax + 1]
    lea rsi, [output + 32]
    mov rcx, r15
    rep movsb
    lea rax, [output]
    sub rdi, rax
    mov r15, rdi
    jmp .emit_r15
.argon2:                            ; t, m, p, password, salt, out_len, [secret, ad]
    INT eax, 0
    mov [params + ARGON2.t], rax
    INT ecx, 1
    mov [params + ARGON2.m], rcx
    INT ecx, 2
    mov [params + ARGON2.p], rcx
%macro PAIR 3
    mov rax, [fptr + 8 * %3]
    mov [params + %1], rax
    mov rax, [flen + 8 * %3]
    mov [params + %2], rax
%endmacro
    PAIR ARGON2.pass, ARGON2.pass_len, 3
    PAIR ARGON2.salt, ARGON2.salt_len, 4
    INT r15d, 5
    mov [params + ARGON2.out_len], r15
    PAIR ARGON2.secret, ARGON2.secret_len, 6
    PAIR ARGON2.ad, ARGON2.ad_len, 7
    lea rax, [output]
    mov [params + ARGON2.out], rax
    lea rdi, [params]
    call argon2id
    test rax, rax
    js .fail
    jmp .emit_r15
.p256_public:                       ; scalar
    lea rdi, [output]
    mov rsi, [fptr]
    call p256_public
    mov r15d, 65
    test rax, rax
    jz .emit_r15
    jmp .fail
.p256_ecdh:                         ; scalar, point
    lea rdi, [output]
    mov rsi, [fptr]
    mov rdx, [fptr + 8]
    mov rcx, [flen + 8]
    call p256_ecdh
    mov r15d, 32
    test rax, rax
    jz .emit_r15
    jmp .fail
.x25519:                            ; scalar, point
    lea rdi, [output]
    mov rsi, [fptr]
    mov rdx, [fptr + 8]
    call x25519
    mov r15d, 32
    test rax, rax
    jz .emit_r15
    jmp .fail
.seal:                              ; key, nonce, aad, message -> ciphertext, tag
    call .aead_params
    mov rax, [flen + 24]
    mov [params + GCM.len], rax
    lea rcx, [output]
    add rcx, rax
    mov [params + GCM.tag], rcx
    lea rdi, [params]
    call chacha_seal
    mov r15, [flen + 24]
    add r15, 16
    jmp .emit_r15
.open:                              ; key, nonce, aad, ciphertext and tag
    call .aead_params
    mov rax, [flen + 24]
    sub rax, 16
    jb .fail
    mov [params + GCM.len], rax
    mov rcx, [fptr + 24]
    add rcx, rax
    mov [params + GCM.tag], rcx
    lea rdi, [params]
    call chacha_open
    test rax, rax
    jnz .fail
    mov r15, [params + GCM.len]
    jmp .emit_r15
.aead_params:
    mov rax, [fptr]
    mov [params + GCM.key], rax
    mov rax, [fptr + 8]
    mov [params + GCM.iv], rax
    mov rax, [fptr + 16]
    mov [params + GCM.aad], rax
    mov rax, [flen + 16]
    mov [params + GCM.aad_len], rax
    mov rax, [fptr + 24]
    mov [params + GCM.in], rax
    lea rax, [output]
    mov [params + GCM.out], rax
    ret
.ecdsa:                             ; hash id, curve, key, message, signature
    call algorithm
    call .digest
    mov rax, [fptr + 16]
    mov [sigcheck + SIGCHECK.key], rax
    mov rax, [flen + 16]
    mov [sigcheck + SIGCHECK.key_len], rax
    mov rax, [fptr + 32]
    mov [sigcheck + SIGCHECK.sig], rax
    mov rax, [flen + 32]
    mov [sigcheck + SIGCHECK.sig_len], rax
    lea rdi, [sigcheck]
    lea rax, [ecdsa_p256_verify]
    mov rcx, [fptr + 8]
    cmp byte [rcx], '2'
    je .check
    lea rax, [ecdsa_p384_verify]
    jmp .check
.rsa:                               ; hash id, scheme, n, e, message, signature, salt length
    call algorithm
    mov [sigcheck + SIGCHECK.desc], rdi
    mov rsi, [fptr + 32]
    mov rdx, [flen + 32]
    lea rcx, [output]
    call hash_oneshot
    lea rax, [output]
    mov [sigcheck + SIGCHECK.hash], rax
    mov rax, [fptr + 16]
    mov [sigcheck + SIGCHECK.key], rax
    mov rax, [flen + 16]
    mov [sigcheck + SIGCHECK.key_len], rax
    mov rax, [fptr + 24]
    mov [sigcheck + SIGCHECK.exp], rax
    mov rax, [flen + 24]
    mov [sigcheck + SIGCHECK.exp_len], rax
    mov rax, [fptr + 40]
    mov [sigcheck + SIGCHECK.sig], rax
    mov rax, [flen + 40]
    mov [sigcheck + SIGCHECK.sig_len], rax
    INT eax, 6
    mov [sigcheck + SIGCHECK.salt_len], rax
    lea rdi, [sigcheck]
    lea rax, [rsa_pkcs1_verify]
    mov rcx, [fptr + 8]
    cmp byte [rcx], '1'
    je .check
    lea rax, [rsa_pss_verify]
.check:
    call rax
    xor r15d, r15d
    test rax, rax
    jz .emit_r15
    jmp .fail
.digest:                            ; rdi = descriptor; hashes field 3
    mov [sigcheck + SIGCHECK.desc], rdi
    mov rsi, [fptr + 24]
    mov rdx, [flen + 24]
    lea rcx, [output]
    lea rax, [output]
    mov [sigcheck + SIGCHECK.hash], rax
    jmp hash_oneshot
.b64_encode:
    lea rdi, [output]
    mov rsi, [fptr + 8]
    mov rdx, [flen + 8]
    INT ecx, 0
    call b64_encode
    jmp .emit_rax
.b64_decode:
    lea rdi, [output]
    mov rsi, [fptr]
    mov rdx, [flen]
    call b64_decode

.emit_rax:
    test rax, rax
    js .fail
    mov r15, rax
.emit_r15:
    mov edi, 1
    lea rsi, [output]
    mov rdx, r15
    call write_all
    xor edi, edi
    SYSCALL SYS_exit_group
.fail:
    mov edi, 1
    SYSCALL SYS_exit_group
