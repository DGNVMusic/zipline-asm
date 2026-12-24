; Upstream's secret formats (src/lib/crypto.ts).
;
;   encrypted value  hex(iv) "." hex(ciphertext) "." hex(tag)
;                    AES-256-GCM, key = SHA-256(CORE_SECRET)
;   API token        base64(milliseconds) "." base64(32 random characters)
;   encrypted token  base64(milliseconds) "." base64(encrypted value)
;
; Unlike upstream, a tag shorter than 16 bytes is refused.

%include "macros.inc"
%include "crypto.inc"

extern sha256_desc, hash_oneshot, gcm_init, gcm_seal, gcm_open
extern random_bytes, random_chars, hex_encode, hex_decode, b64_encode, b64_decode
extern find_byte, parse_u64, fmt_u64, time_now_ms

%define TOKEN_MAX 256               ; plaintext token
%define INPUT_MAX 1024              ; encrypted token

section .text

struc SC
    .gcm    resb GCM_size
    .key    resb GCMKEY_size
    .digest resb 32
    .iv     resb 16
    .tag    resb 16
    .pad    resq 1
endstruc

; derive(frame in rdi, secret in rsi, secret_len in rdx): key schedule
derive:
    push rbx
    mov rbx, rdi
    mov rax, rsi
    lea rdi, [sha256_desc]
    mov rsi, rax
    lea rcx, [rbx + SC.digest]
    call hash_oneshot
    lea rdi, [rbx + SC.key]
    lea rsi, [rbx + SC.digest]
    call gcm_init
    lea rax, [rbx + SC.key]
    mov [rbx + SC.gcm + GCM.key], rax
    lea rax, [rbx + SC.iv]
    mov [rbx + SC.gcm + GCM.iv], rax
    lea rax, [rbx + SC.tag]
    mov [rbx + SC.gcm + GCM.tag], rax
    mov qword [rbx + SC.gcm + GCM.aad], 0
    mov qword [rbx + SC.gcm + GCM.aad_len], 0
    pop rbx
    ret

; secret_encrypt(value, len, secret, secret_len, out) -> 2 * len + 58 | -errno
; The ciphertext is built len bytes above its hex form and expanded in place.
FUNC secret_encrypt
    push rbx
    push r12
    push r13
    sub rsp, SC_size
    mov rbx, rdi                    ; value
    mov r12, rsi                    ; len
    mov r13, r8                     ; out
    mov rdi, rsp
    mov rsi, rdx
    mov rdx, rcx
    call derive
    lea rdi, [rsp + SC.iv]
    mov esi, 12
    call random_bytes
    test rax, rax
    js .out

    mov [rsp + SC.gcm + GCM.in], rbx
    mov [rsp + SC.gcm + GCM.len], r12
    lea rax, [r13 + r12 + 25]
    mov [rsp + SC.gcm + GCM.out], rax
    mov rdi, rsp
    call gcm_seal

    mov rdi, r13
    lea rsi, [rsp + SC.iv]
    mov edx, 12
    call hex_encode
    mov byte [rax], '.'
    lea rdi, [rax + 1]
    lea rsi, [r13 + r12 + 25]
    mov rdx, r12
    call hex_encode
    mov byte [rax], '.'
    lea rdi, [rax + 1]
    lea rsi, [rsp + SC.tag]
    mov edx, 16
    call hex_encode
    sub rax, r13
.out:
    add rsp, SC_size
    pop r13
    pop r12
    pop rbx
    ret

; secret_decrypt(str, len, secret, secret_len, out) -> plaintext length | -errno
; out needs len / 2 bytes.
FUNC secret_decrypt
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, SC_size
    mov rbx, rdi                    ; str
    mov r12, rsi                    ; len
    mov r13, r8                     ; out
    mov rdi, rsp
    mov rsi, rdx
    mov rdx, rcx
    call derive

    cmp r12, 25 + 2 + 33            ; iv "." at least one byte "." tag
    jb .invalid
    cmp byte [rbx + 24], '.'
    jne .invalid
    lea r14, [r12 - 25 - 33]        ; ciphertext hex length
    lea rax, [rbx + r12 - 33]
    cmp byte [rax], '.'
    jne .invalid

    lea rdi, [rsp + SC.iv]
    mov rsi, rbx
    mov edx, 24
    call hex_decode
    test rax, rax
    js .out
    lea rdi, [rsp + SC.tag]
    lea rsi, [rbx + r12 - 32]
    mov edx, 32
    call hex_decode
    test rax, rax
    js .out
    mov rdi, r13
    lea rsi, [rbx + 25]
    mov rdx, r14
    call hex_decode                 ; rejects a stray '.' or odd length
    test rax, rax
    js .out
    mov r15, rax

    mov [rsp + SC.gcm + GCM.in], r13
    mov [rsp + SC.gcm + GCM.out], r13
    mov [rsp + SC.gcm + GCM.len], r15
    mov rdi, rsp
    call gcm_open
    test rax, rax
    js .out
    mov rax, r15
.out:
    add rsp, SC_size
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
.invalid:
    mov rax, -EINVAL
    jmp .out

; token_create(out) -> length | -errno                        (out: 80 bytes)
FUNC token_create
    push rbx
    push r12
    sub rsp, 40
    mov rbx, rdi                    ; out
    call time_now_ms
    mov rdi, rsp
    mov rsi, rax
    call fmt_u64
    mov rdx, rax
    sub rdx, rsp
    mov rdi, rbx
    mov rsi, rsp
    xor ecx, ecx
    call b64_encode
    lea r12, [rbx + rax]
    mov byte [r12], '.'
    inc r12
    mov rdi, rsp
    mov esi, 32
    call random_chars
    test rax, rax
    js .out
    mov rdi, r12
    mov rsi, rsp
    mov edx, 32
    xor ecx, ecx
    call b64_encode
    add rax, r12
    sub rax, rbx
.out:
    add rsp, 40
    pop r12
    pop rbx
    ret

struc TE
    .digits resb 32
    .value  resb 2 * TOKEN_MAX + 64
endstruc

; token_encrypt(token, len, secret, secret_len, out) -> length | -errno
; len <= 256; out needs 800 bytes.
FUNC token_encrypt
    cmp rsi, TOKEN_MAX
    ja .too_big
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, TE_size
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    mov r14, rcx
    mov r15, r8                     ; out

    call time_now_ms
    lea rdi, [rsp + TE.digits]
    mov rsi, rax
    call fmt_u64
    lea rsi, [rsp + TE.digits]
    mov rdx, rax
    sub rdx, rsi
    mov rdi, r15
    xor ecx, ecx
    call b64_encode
    mov byte [r15 + rax], '.'
    push rax                        ; date length
    push rax

    mov rdi, rbx
    mov rsi, r12
    mov rdx, r13
    mov rcx, r14
    lea r8, [rsp + 16 + TE.value]
    call secret_encrypt
    pop rbx
    pop rcx
    test rax, rax
    js .out
    lea rdi, [r15 + rbx + 1]
    lea rsi, [rsp + TE.value]
    mov rdx, rax
    xor ecx, ecx
    call b64_encode
    lea rax, [rax + rbx + 1]
.out:
    add rsp, TE_size
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
.too_big:
    mov rax, -EINVAL
    ret

struc TD
    .date  resb 32
    .value resb INPUT_MAX
endstruc

; token_decrypt(str, len, secret, secret_len, out) -> length | -errno
; On success rdx = the token's timestamp. len <= 1024; out needs 384 bytes.
FUNC token_decrypt
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, TD_size
    mov rbx, rdi                    ; str
    mov r12, rsi                    ; len
    mov r13, rdx                    ; secret
    mov r14, rcx                    ; secret length
    mov r15, r8                     ; out
    cmp r12, INPUT_MAX
    ja .invalid

    mov edx, '.'
    call find_byte                  ; (str, len) still in rdi, rsi
    test rax, rax
    js .invalid
    cmp rax, 32
    ja .invalid
    mov rdx, rax                    ; date64 length
    sub r12, rax
    dec r12                         ; value64 length
    lea rax, [rbx + rax + 1]
    push rax                        ; value64
    push rax
    lea rdi, [rsp + 16 + TD.date]
    mov rsi, rbx
    call b64_decode
    pop rbx
    pop rcx
    test rax, rax
    js .out
    lea rdi, [rsp + TD.date]
    mov rsi, rax
    call parse_u64
    test rax, rax
    js .out
    mov [rsp + TD.date], rax

    lea rdi, [rsp + TD.value]
    mov rsi, rbx
    mov rdx, r12
    call b64_decode
    test rax, rax
    js .out
    lea rdi, [rsp + TD.value]
    mov rsi, rax
    mov rdx, r13
    mov rcx, r14
    mov r8, r15
    call secret_decrypt
    mov rdx, [rsp + TD.date]
.out:
    add rsp, TD_size
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
.invalid:
    mov rax, -EINVAL
    jmp .out
