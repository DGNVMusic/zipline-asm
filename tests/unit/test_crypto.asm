; Published vectors (FIPS 180, RFC 2202/4231/7693/7914/9106, the GCM paper),
; values made by upstream's libraries, and hostile input against a guard page.

%include "macros.inc"
%include "structs.inc"
%include "crypto.inc"
%include "test.inc"

extern sha1_desc, sha256_desc, sha384_desc, sha512_desc
extern hash_init, hash_update, hash_final, hash_oneshot, hmac, pbkdf2
extern hex_encode, hex_decode, b64_encode, b64_decode, ct_eq, random_chars
extern gcm_init, gcm_seal, gcm_open
extern blake2b_init, blake2b_update, blake2b_final, argon2id
extern password_hash, password_verify, secret_encrypt, secret_decrypt
extern token_create, token_decrypt
extern arena_init

section .rodata
msg448:      db "abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq"
msg448_len equ $ - msg448
LSTR hmac_key, "Jefe"
LSTR hmac_msg, "what do ya want for nothing?"
LSTR fx_secret, "unit-test-core-secret-0123456789"
; made with argon2.hash("password", {memoryCost: 32, timeCost: 1, parallelism: 1,
;                                    salt: 16 x 0x07})
LSTR fx_hash, "$argon2id$v=19$m=32,t=1,p=1$BwcHBwcHBwcHBwcHBwcHBw$JV04OR37S+XzkjfdxqwzbqCm0ArjA+4oDAojzE+L/ik"
; made with upstream's encryptToken()
LSTR fx_token, "MTczNTAwMDAwMDAwMA==.MDAwMTAyMDMwNDA1MDYwNzA4MDkwYTBiLmMzMjhhYjMwZGUyNjJiNjhlNTkwYTQyZDQyYzg5NmJmNTgxMjE3MThiOWYzYzRiODNkZDc5NzAyY2RmMDIxM2IxYzJjZGZhMGYzZDQzMDE3ZGVlMTVjMjI4MmVlZDcwNmRmNDUwYTgzNzIwNDQ4NzhmOGU2MWVjZDVjY2UwOWVjNjQuYzc3ZTZmZGY4ZjM5M2YwMzcwNGFhY2VhNjNiN2Q2YmI="
LSTR fx_plain, "MTczNTAwMDAwMDAwMA==.QUJDREVGR0hJSktMTU5PUFFSU1RVVldYWVowMTIzNDU="

; AES-256-GCM test cases 15 and 16 of McGrew and Viega
align 16
tc_key:   db 0xfe,0xff,0xe9,0x92,0x86,0x65,0x73,0x1c,0x6d,0x6a,0x8f,0x94,0x67,0x30,0x83,0x08
          db 0xfe,0xff,0xe9,0x92,0x86,0x65,0x73,0x1c,0x6d,0x6a,0x8f,0x94,0x67,0x30,0x83,0x08
tc_iv:    db 0xca,0xfe,0xba,0xbe,0xfa,0xce,0xdb,0xad,0xde,0xca,0xf8,0x88
tc_aad:   db 0xfe,0xed,0xfa,0xce,0xde,0xad,0xbe,0xef,0xfe,0xed,0xfa,0xce,0xde,0xad,0xbe,0xef
          db 0xab,0xad,0xda,0xd2
LSTR tc_plain_hex, "d9313225f88406e5a55909c5aff5269a86a7a9531534f7da2e4c303d8a318a721c3c0c95956809532fcf0e2449a6b525b16aedf5aa0de657ba637b391aafd255"
LSTR tc_cipher_hex, "522dc1f099567d07f47f37a32a84427d643a8cdcbfe5c0c97598a2bd2555d1aa8cb08e48590dbb3da7b08b1056828838c5f61e6393ba7a0abcc9f662898015ad"

section .bss align=16
ctx:      resb HASHCTX_size
digest:   resb 64
hexbuf:   resb 512
work:     resb 4096
work2:    resb 4096
gcmkey:   resb GCMKEY_size
gcm:      resb GCM_size
tag:      resb 16
b2:       resb BLAKE2B_size
params:   resb ARGON2_size
pb:       resb PBKDF2_size
guard:    resb ARENA_size

section .text

; CHECK_HEX buffer, length, "expected"
%macro CHECK_HEX 3
    lea rdi, [hexbuf]
    lea rsi, [%1]
    mov edx, %2
    call hex_encode
    mov r8, rax
    lea rax, [hexbuf]
    sub r8, rax
    CHECK_BYTES rax, r8, %3
%endmacro

%macro HASH 3                       ; desc, data label, length
    lea rdi, [%1]
    lea rsi, [%2]
    mov edx, %3
    lea rcx, [digest]
    call hash_oneshot
%endmacro

FUNC test_sha
    jmp .start
.abc: db "abc"
.start:
    HASH sha1_desc, .abc, 3
    CHECK_HEX digest, 20, "a9993e364706816aba3e25717850c26c9cd0d89d"
    HASH sha256_desc, .abc, 3
    CHECK_HEX digest, 32, "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
    HASH sha256_desc, .abc, 0
    CHECK_HEX digest, 32, "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
    HASH sha256_desc, msg448, msg448_len
    CHECK_HEX digest, 32, "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1"
    HASH sha384_desc, .abc, 3
    CHECK_HEX digest, 48, "cb00753f45a35e8bb5a03d699ac65007272c32ab0eded1631a8b605a43ff5bed8086072ba1e7cc2358baeca134c825a7"
    HASH sha512_desc, .abc, 3
    CHECK_HEX digest, 64, "ddaf35a193617abacc417349ae20413112e6fa4e89a97ea20a9eeee64b55d39a2192992a274fc1a836ba3c23a3feebbd454d4423643ce80e2a9ac94fa54ca49f"
    ret

; a million times "a", fed in uneven pieces
FUNC test_sha_streaming
    push rbx
    lea rdi, [work]
    mov ecx, 997
    mov al, 'a'
    rep stosb
    lea rdi, [ctx]
    lea rsi, [sha256_desc]
    call hash_init
    mov ebx, 1000000
.feed:
    mov eax, 997
    cmp rax, rbx
    cmova rax, rbx
    sub rbx, rax
    lea rdi, [ctx]
    lea rsi, [work]
    mov rdx, rax
    call hash_update
    test rbx, rbx
    jnz .feed
    lea rdi, [ctx]
    lea rsi, [digest]
    call hash_final
    CHECK_HEX digest, 32, "cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0"
    pop rbx
    ret

%macro HMAC 1
    lea rdi, [%1]
    lea rsi, [hmac_key]
    mov edx, hmac_key_len
    lea rcx, [hmac_msg]
    mov r8d, hmac_msg_len
    lea r9, [digest]
    call hmac
%endmacro

FUNC test_hmac
    HMAC sha1_desc
    CHECK_HEX digest, 20, "effcdf6ae5eb2fa2d27416d5f184df9c259a7c79"
    HMAC sha256_desc
    CHECK_HEX digest, 32, "5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843"
    HMAC sha512_desc
    CHECK_HEX digest, 64, "164b7a7bfcf819e2e395fbe73b56e0a387bd64222e831fd610270cd7ea2505549758bf75c05a994a6d034f65f8f0e6fdcaeab1a34d4a6b4b636e070a38bce737"
    ret

FUNC test_pbkdf2
    jmp .start
.pass: db "passwd"
.salt: db "salt"
.start:
    lea rax, [sha256_desc]
    mov [pb + PBKDF2.desc], rax
    lea rax, [.pass]
    mov [pb + PBKDF2.pass], rax
    mov qword [pb + PBKDF2.pass_len], 6
    lea rax, [.salt]
    mov [pb + PBKDF2.salt], rax
    mov qword [pb + PBKDF2.salt_len], 4
    mov qword [pb + PBKDF2.iter], 1
    lea rax, [digest]
    mov [pb + PBKDF2.out], rax
    mov qword [pb + PBKDF2.out_len], 64
    lea rdi, [pb]
    call pbkdf2
    CHECK_HEX digest, 64, "55ac046e56e3089fec1691c22544b605f94185216dde0465e68b9d57c20dacbc49ca9cccf179b645991664b39d77ef317c71b845b1e30bd509112041d3a19783"
    ret

%macro DECODE 3                     ; b64_decode or hex_decode, "text", expected rax
    jmp %%over
%%text: db %2
%%end:
%%over:
    lea rdi, [work]
    lea rsi, [%%text]
    mov edx, %%end - %%text
    call %1
    CHECK_EQ rax, %3
%endmacro

FUNC test_codecs
    DECODE b64_decode, "Zm9vYmFy", 6
    DECODE b64_decode, "Zm9vYg==", 4
    DECODE b64_decode, "Zm9vYg", 4
    DECODE b64_decode, "", 0
    DECODE b64_decode, "Z", -EINVAL
    DECODE b64_decode, "Zm9vY", -EINVAL
    DECODE b64_decode, "Zm=v", -EINVAL
    DECODE b64_decode, "====", -EINVAL
    DECODE b64_decode, "Zm 9", -EINVAL
    DECODE hex_decode, "00ffAb", 3
    CHECK_HEX work, 3, "00ffab"
    DECODE hex_decode, "0", -EINVAL
    DECODE hex_decode, "0g", -EINVAL
    DECODE hex_decode, "g0", -EINVAL
    ret

; seal tc_plain with `aad_len` bytes of AAD, check ciphertext and tag, reopen
%macro GCM_CASE 4                   ; length, aad_len, cipher hex chars, "tag"
    lea rdi, [work]
    lea rsi, [tc_plain_hex]
    mov edx, tc_plain_hex_len
    call hex_decode
    lea rax, [gcmkey]
    mov [gcm + GCM.key], rax
    lea rax, [tc_iv]
    mov [gcm + GCM.iv], rax
    lea rax, [tc_aad]
    mov [gcm + GCM.aad], rax
    mov qword [gcm + GCM.aad_len], %2
    lea rax, [work]
    mov [gcm + GCM.in], rax
    mov [gcm + GCM.out], rax        ; in place
    mov qword [gcm + GCM.len], %1
    lea rax, [tag]
    mov [gcm + GCM.tag], rax
    lea rdi, [gcm]
    call gcm_seal
    lea rdi, [hexbuf]
    lea rsi, [work]
    mov edx, %1
    call hex_encode
    lea rdi, [hexbuf]
    mov esi, %3
    lea rdx, [tc_cipher_hex]
    mov ecx, %3
    call mem_eq
    CHECK_EQ eax, 1
    CHECK_HEX tag, 16, %4

    xor byte [tag + 15], 1          ; a damaged tag leaves the input alone
    lea rdi, [gcm]
    call gcm_open
    CHECK_EQ rax, -EBADMSG
    lea rdi, [hexbuf]
    lea rsi, [work]
    mov edx, %1
    call hex_encode
    lea rdi, [hexbuf]
    mov esi, %3
    lea rdx, [tc_cipher_hex]
    mov ecx, %3
    call mem_eq
    CHECK_EQ eax, 1
    xor byte [tag + 15], 1
    lea rdi, [gcm]
    call gcm_open
    CHECK_EQ rax, 0
    lea rdi, [hexbuf]
    lea rsi, [work]
    mov edx, %1
    call hex_encode
    lea rdi, [hexbuf]
    mov esi, %3
    lea rdx, [tc_plain_hex]
    mov ecx, %3
    call mem_eq
    CHECK_EQ eax, 1
%endmacro

FUNC test_aes_gcm
    lea rdi, [gcmkey]
    lea rsi, [tc_key]
    call gcm_init
    GCM_CASE 64, 0, 128, "b094dac5d93471bdec1a502270e3cc6c"
    GCM_CASE 60, 20, 120, "76fc6ece0f4e1768cddf8853bb2d551b"
    ret

FUNC test_blake2b
    jmp .start
.abc: db "abc"
.start:
    lea rdi, [b2]
    mov esi, 64
    call blake2b_init
    lea rdi, [b2]
    lea rsi, [.abc]
    mov edx, 3
    call blake2b_update
    lea rdi, [b2]
    lea rsi, [digest]
    call blake2b_final
    CHECK_HEX digest, 64, "ba80a53f981c4d0d6a2797b69f12f6e94c212f14685ac4b74b12bb6fdbffa2d17d87c5392aab792dc252d5de4533cc9518d38aa8dbf1925ab92386edd4009923"
    ret

; RFC 9106 section 5.3
FUNC test_argon2id
    lea rdi, [work]                 ; 32 x 01, 16 x 02, 8 x 03, 12 x 04
    mov al, 1
    mov ecx, 32
    rep stosb
    mov al, 2
    mov ecx, 16
    rep stosb
    mov al, 3
    mov ecx, 8
    rep stosb
    mov al, 4
    mov ecx, 12
    rep stosb
    mov qword [params + ARGON2.t], 3
    mov qword [params + ARGON2.m], 32
    mov qword [params + ARGON2.p], 4
    lea rax, [work]
    mov [params + ARGON2.pass], rax
    mov qword [params + ARGON2.pass_len], 32
    add rax, 32
    mov [params + ARGON2.salt], rax
    mov qword [params + ARGON2.salt_len], 16
    add rax, 16
    mov [params + ARGON2.secret], rax
    mov qword [params + ARGON2.secret_len], 8
    add rax, 8
    mov [params + ARGON2.ad], rax
    mov qword [params + ARGON2.ad_len], 12
    lea rax, [digest]
    mov [params + ARGON2.out], rax
    mov qword [params + ARGON2.out_len], 32
    lea rdi, [params]
    call argon2id
    CHECK_EQ rax, 0
    CHECK_HEX digest, 32, "0d640df58d78766c08c037a34a8b53c9d01ef0452d75b65eb52520e96b01e659"

    mov qword [params + ARGON2.m], 31       ; under 8 blocks per lane
    lea rdi, [params]
    call argon2id
    CHECK_EQ rax, -EINVAL
    mov rax, ARGON2_MAX_M + 1
    mov [params + ARGON2.m], rax
    lea rdi, [params]
    call argon2id
    CHECK_EQ rax, -EINVAL
    ret

%macro VERIFY 3                     ; password literal, hash label, expected
    jmp %%over
%%pass: db %1
%%end:
%%over:
    lea rdi, [%%pass]
    mov esi, %%end - %%pass
    lea rdx, [%2]
    mov ecx, %2_len
    call password_verify
    CHECK_EQ rax, %3
%endmacro

section .rodata
LSTR bad_argon2i, "$argon2i$v=19$m=32,t=1,p=1$BwcHBwcHBwc$JV04OR37"
LSTR bad_version, "$argon2id$v=16$m=32,t=1,p=1$BwcHBwcHBwc$JV04OR37"
LSTR bad_cost,    "$argon2id$v=19$m=99999999,t=1,p=1$BwcHBwcHBwc$JV04OR37"
LSTR bad_short,   "$argon2id$v=19$m=32,t=1,p=1$BwcHBwcHBwc$AAAA"
section .text

FUNC test_password
    push rbx
    VERIFY "password", fx_hash, 1
    VERIFY "Password", fx_hash, 0
    VERIFY "password", bad_argon2i, -EINVAL
    VERIFY "password", bad_version, -EINVAL
    VERIFY "password", bad_cost, -EINVAL
    VERIFY "password", bad_short, -EINVAL

    jmp .start
.pass: db "hunter2"
.start:
    lea rdi, [.pass]                ; default cost, round trip
    mov esi, 7
    lea rdx, [work]
    call password_hash
    CHECK_EQ rax, 97
    mov rbx, rax
    lea rdi, [.pass]
    mov esi, 7
    lea rdx, [work]
    mov rcx, rbx
    call password_verify
    CHECK_EQ rax, 1
    pop rbx
    ret

FUNC test_secrets
    lea rdi, [fx_token]
    mov esi, fx_token_len
    lea rdx, [fx_secret]
    mov ecx, fx_secret_len
    lea r8, [work]
    call token_decrypt
    mov r9, 1735000000000
    CHECK_EQ rdx, r9
    CHECK_EQ rax, fx_plain_len
    lea rdi, [work]
    mov rsi, rax
    lea rdx, [fx_plain]
    mov ecx, fx_plain_len
    call mem_eq
    CHECK_EQ eax, 1

    lea rdi, [fx_plain]             ; encrypt, then decrypt
    mov esi, fx_plain_len
    lea rdx, [fx_secret]
    mov ecx, fx_secret_len
    lea r8, [work]
    call secret_encrypt
    CHECK_EQ rax, 2 * fx_plain_len + 58
    lea rdi, [work]
    mov rsi, rax
    lea rdx, [fx_secret]
    mov ecx, fx_secret_len
    lea r8, [work2]
    call secret_decrypt
    CHECK_EQ rax, fx_plain_len

    lea rdi, [work]
    call token_create
    CHECK_EQ rax, 20 + 1 + 44
    ret

; Every truncation of the upstream hash and token, ending at an inaccessible
; page: an over-read is a crash.
FUNC test_crypto_truncation
    push rbx
    push r12
    push r13
    lea rdi, [guard]
    mov esi, 4096
    call arena_init
    CHECK_EQ rax, 0
    mov r12, [guard + ARENA.end]

    xor ebx, ebx
.hash:
    mov r13, r12
    sub r13, rbx
    mov rdi, r13
    lea rsi, [fx_hash]
    mov rcx, rbx
    rep movsb
    mov rdi, r13
    mov esi, 8
    mov rdx, r13
    mov rcx, rbx
    call password_verify
    cmp rax, 1                      ; a shortened hash never verifies
    setne al
    movzx eax, al
    CHECK_EQ eax, 1
    inc ebx
    cmp ebx, fx_hash_len
    jb .hash

    xor ebx, ebx
.token:
    mov r13, r12
    sub r13, rbx
    mov rdi, r13
    lea rsi, [fx_token]
    mov rcx, rbx
    rep movsb
    mov rdi, r13
    mov rsi, rbx
    lea rdx, [fx_secret]
    mov ecx, fx_secret_len
    lea r8, [work]
    call token_decrypt
    test rax, rax
    sets al
    movzx eax, al
    CHECK_EQ eax, 1
    inc ebx
    cmp ebx, fx_token_len - 1       ; minus only the "=" it is the same value
    jb .token
    pop r13
    pop r12
    pop rbx
    ret
