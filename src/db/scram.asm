; SCRAM-SHA-256 (RFC 5802, RFC 7677), client side, without channel binding.
;
; The password is used as given: SASLprep is not applied, which matches
; PostgreSQL for ASCII and already-normalised passwords.

%include "macros.inc"
%include "crypto.inc"
%include "db.inc"

extern sha256_desc, hash_oneshot, hmac, hmac_init, hmac_update, hmac_final, pbkdf2
extern random_bytes, b64_encode, b64_decode, ct_eq, mem_copy, parse_u64, find_byte

%define ITER_MAX 10000000

section .rodata
LSTR gs2_first, "n,,n="
LSTR nonce_attr, ",r="
LSTR without_proof, "c=biws,r="          ; biws = base64("n,,")
LSTR proof_attr, ",p="
LSTR comma, ","
LSTR n_attr, "n="
LSTR client_key_text, "Client Key"
LSTR server_key_text, "Server Key"

section .text

; scram_init(scram) -> 0 | -errno: a fresh nonce and an empty user name
FUNC scram_init
    push rbx
    sub rsp, 32
    mov rbx, rdi
    mov qword [rbx + SCRAM.user], 0
    mov qword [rbx + SCRAM.user_len], 0
    mov rdi, rsp
    mov esi, 18
    call random_bytes
    test rax, rax
    js .out
    lea rdi, [rbx + SCRAM.buf]
    mov [rbx + SCRAM.nonce], rdi
    mov rsi, rsp
    mov edx, 18                     ; 24 characters, no padding
    xor ecx, ecx
    call b64_encode
    mov [rbx + SCRAM.nonce_len], rax
    xor eax, eax
.out:
    add rsp, 32
    pop rbx
    ret

; APPEND ptr, len   (rdi = output position, advanced)
%macro APPEND 2
    mov rsi, %1
    mov rdx, %2
    call mem_copy
    mov rdi, rax
%endmacro

%macro APPEND_L 1
    lea rsi, [%1]
    mov edx, %1_len
    call mem_copy
    mov rdi, rax
%endmacro

; scram_first(scram, out) -> length              "n,,n=<user>,r=<nonce>"
; out needs user_len + nonce_len + 16 bytes.
FUNC scram_first
    push rbx
    push r12
    mov rbx, rdi
    mov r12, rsi
    mov rdi, rsi
    APPEND_L gs2_first
    APPEND [rbx + SCRAM.user], [rbx + SCRAM.user_len]
    APPEND_L nonce_attr
    APPEND [rbx + SCRAM.nonce], [rbx + SCRAM.nonce_len]
    mov rax, rdi
    sub rax, r12
    pop r12
    pop rbx
    ret

struc SF
    .scram    resq 1
    .first    resq 1                ; server-first
    .first_len resq 1
    .pass     resq 1
    .pass_len resq 1
    .out      resq 1
    .rnonce   resq 1                ; the combined nonce, inside server-first
    .rnonce_len resq 1
    .iter     resq 1
    .salt_len resq 1
    .pbkdf2   resb PBKDF2_size
    .ctx      resb HMACCTX_size
    .salted   resb 32
    .ckey     resb 32
    .stored   resb 32
    .skey     resb 32
    .csig     resb 32
    .salt     resb SCRAM_SERVER_MAX
endstruc

; ATTRIBUTE letter: expects "letter=" at r12 (end r13); leaves the value in
; (r14, r15) and r12 past the following comma.
%macro ATTRIBUTE 1
    lea rax, [r12 + 2]
    cmp rax, r13
    ja .bad
    cmp word [r12], %1 | ('=' << 8)
    jne .bad
    mov r14, rax
    mov rdi, rax
    mov rsi, r13
    sub rsi, rax
    mov edx, ','
    call find_byte
    mov r15, rax
    test rax, rax
    jns %%found
    mov r15, r13
    sub r15, r14
%%found:
    lea r12, [r14 + r15 + 1]
%endmacro

; feed the three parts of the auth message into ctx
%macro MAC_PART 2
    lea rdi, [rsp + SF.ctx]
    mov rsi, %1
    mov rdx, %2
    call hmac_update
%endmacro

; scram_final(scram, server_first, len, password, password_len, out)
;     -> length of client-final | -EPROTO
; out needs SCRAM_CLIENT_MAX bytes. Remembers the expected server signature.
FUNC scram_final
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, SF_size
    mov [rsp + SF.scram], rdi
    mov [rsp + SF.first], rsi
    mov [rsp + SF.first_len], rdx
    mov [rsp + SF.pass], rcx
    mov [rsp + SF.pass_len], r8
    mov [rsp + SF.out], r9
    cmp rdx, SCRAM_SERVER_MAX
    ja .bad
    mov r12, rsi
    lea r13, [rsi + rdx]

    ; r=<client nonce + server nonce>
    ATTRIBUTE 'r'
    mov [rsp + SF.rnonce], r14
    mov [rsp + SF.rnonce_len], r15
    mov rbx, [rsp + SF.scram]
    mov rcx, [rbx + SCRAM.nonce_len]
    cmp r15, rcx
    jbe .bad                        ; the server must add to our nonce
    mov rsi, [rbx + SCRAM.nonce]
    mov rdi, r14
    repe cmpsb
    jne .bad
    ; s=<base64 salt>
    cmp r12, r13
    jae .bad
    ATTRIBUTE 's'
    lea rdi, [rsp + SF.salt]
    mov rsi, r14
    mov rdx, r15
    call b64_decode
    test rax, rax
    jle .bad
    mov [rsp + SF.salt_len], rax
    ; i=<iterations>
    cmp r12, r13
    jae .bad
    ATTRIBUTE 'i'
    mov rdi, r14
    mov rsi, r15
    call parse_u64
    test rax, rax
    jle .bad
    cmp rax, ITER_MAX
    ja .bad
    mov [rsp + SF.iter], rax

    ; SaltedPassword, ClientKey, StoredKey
    lea rax, [sha256_desc]
    mov [rsp + SF.pbkdf2 + PBKDF2.desc], rax
    mov rax, [rsp + SF.pass]
    mov [rsp + SF.pbkdf2 + PBKDF2.pass], rax
    mov rax, [rsp + SF.pass_len]
    mov [rsp + SF.pbkdf2 + PBKDF2.pass_len], rax
    lea rax, [rsp + SF.salt]
    mov [rsp + SF.pbkdf2 + PBKDF2.salt], rax
    mov rax, [rsp + SF.salt_len]
    mov [rsp + SF.pbkdf2 + PBKDF2.salt_len], rax
    mov rax, [rsp + SF.iter]
    mov [rsp + SF.pbkdf2 + PBKDF2.iter], rax
    lea rax, [rsp + SF.salted]
    mov [rsp + SF.pbkdf2 + PBKDF2.out], rax
    mov qword [rsp + SF.pbkdf2 + PBKDF2.out_len], 32
    lea rdi, [rsp + SF.pbkdf2]
    call pbkdf2

    lea rdi, [sha256_desc]
    lea rsi, [rsp + SF.salted]
    mov edx, 32
    lea rcx, [client_key_text]
    mov r8d, client_key_text_len
    lea r9, [rsp + SF.ckey]
    call hmac
    lea rdi, [sha256_desc]
    lea rsi, [rsp + SF.ckey]
    mov edx, 32
    lea rcx, [rsp + SF.stored]
    call hash_oneshot
    lea rdi, [sha256_desc]
    lea rsi, [rsp + SF.salted]
    mov edx, 32
    lea rcx, [server_key_text]
    mov r8d, server_key_text_len
    lea r9, [rsp + SF.skey]
    call hmac

    ; client-final-message-without-proof, built in place in out
    mov rdi, [rsp + SF.out]
    APPEND_L without_proof
    APPEND [rsp + SF.rnonce], [rsp + SF.rnonce_len]
    mov r15, rdi
    sub r15, [rsp + SF.out]         ; its length

    ; ClientSignature = HMAC(StoredKey, AuthMessage), then the server's
    lea r14, [rsp + SF.stored]
    lea r13, [rsp + SF.csig]
    call .sign
    lea r14, [rsp + SF.skey]
    mov r13, [rsp + SF.scram]
    add r13, SCRAM.sig
    call .sign

    xor ecx, ecx
.xor:
    mov al, [rsp + SF.csig + rcx]
    xor [rsp + SF.ckey + rcx], al
    inc ecx
    cmp ecx, 32
    jb .xor

    mov rdi, [rsp + SF.out]
    add rdi, r15
    APPEND_L proof_attr
    mov rbx, rdi
    lea rsi, [rsp + SF.ckey]
    mov edx, 32
    xor ecx, ecx
    call b64_encode
    add rax, rbx
    sub rax, [rsp + SF.out]
    jmp .out
.bad:
    mov rax, -EPROTO
.out:
    add rsp, SF_size
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; .sign: HMAC with key r14 over "n=user,r=nonce" "," server-first ","
; out[0..r15) into r13. Offsets are +8 for the return address.
.sign:
    sub rsp, 8
%define BASE 16
    lea rdi, [rsp + BASE + SF.ctx]
    lea rsi, [sha256_desc]
    mov rdx, r14
    mov ecx, 32
    call hmac_init
%macro SIGN_PART 2
    lea rdi, [rsp + BASE + SF.ctx]
    mov rsi, %1
    mov rdx, %2
    call hmac_update
%endmacro
%macro SIGN_PART_L 1
    lea rdi, [rsp + BASE + SF.ctx]
    lea rsi, [%1]
    mov edx, %1_len
    call hmac_update
%endmacro
    mov rbx, [rsp + BASE + SF.scram]
    SIGN_PART_L n_attr
    SIGN_PART [rbx + SCRAM.user], [rbx + SCRAM.user_len]
    SIGN_PART_L nonce_attr
    SIGN_PART [rbx + SCRAM.nonce], [rbx + SCRAM.nonce_len]
    SIGN_PART_L comma
    SIGN_PART [rsp + BASE + SF.first], [rsp + BASE + SF.first_len]
    SIGN_PART_L comma
    SIGN_PART [rsp + BASE + SF.out], r15
    lea rdi, [rsp + BASE + SF.ctx]
    mov rsi, r13
    call hmac_final
%undef BASE
    add rsp, 8
    ret

; scram_verify(scram, server_final, len) -> 0 | -EACCES
FUNC scram_verify
    push rbx
    sub rsp, 64
    mov rbx, rdi
    cmp rdx, 2 + 44                 ; "v=" and 32 bytes of base64
    jne .no
    cmp word [rsi], 'v='
    jne .no
    add rsi, 2
    mov rdi, rsp
    mov edx, 44
    call b64_decode
    cmp rax, 32
    jne .no
    mov rdi, rsp
    lea rsi, [rbx + SCRAM.sig]
    mov edx, 32
    call ct_eq
    test eax, eax
    jz .no
    xor eax, eax
    jmp .out
.no:
    mov rax, -EACCES
.out:
    add rsp, 64
    pop rbx
    ret
