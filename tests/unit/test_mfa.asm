; Two-factor sign-in: HOTP (RFC 4226), base32 (RFC 4648), Ed25519 (RFC 8032),
; CBOR (RFC 8949), QR codes against upstream's library, and the WebAuthn test
; vectors of the specification, whole and cut short.

%include "macros.inc"
%include "structs.inc"
%include "crypto.inc"
%include "cbor.inc"
%include "webauthn.inc"
%include "test.inc"

extern totp_value, b32_encode, b32_decode, ed25519_verify, cbor_decode, cbor_int_key, cbor_text_key
extern qr_encode, qr_modules, qr_mask, hash_oneshot, sha256_desc, hex_encode, hex_decode
extern wa_register, wa_authenticate, json_parse, arena_init, arena_reset, mem_copy

%include "webauthn_vectors.inc"

section .rodata
LSTR hotp_key, "12345678901234567890"
LSTR rp_id, "example.org"
LSTR rp_origin, "https://example.org"
LSTR k_ietf, "a"
LSTR qr_text, "otpauth://totp/Zipline:admin?secret=JBSWY3DPEHPK3PXPJBSWY3DPEA&issuer=Zipline"

section .bss align=16
out:    resb 256
hexbuf: resb 512
pubkey: resb 32
sig:    resb 64
msg:    resb 256
data:   resb 256
items:  resb 64 * CB_size
arena:  resb ARENA_size
wa:     resb WA_size

section .text

; HOTP counter, expected
%macro HOTP 2
    lea rdi, [hotp_key]
    mov esi, hotp_key_len
    mov rdx, %1
    call totp_value
    CHECK_EQ eax, %2
%endmacro

FUNC test_hotp
    sub rsp, 8
    HOTP 0, 755224                  ; RFC 4226, appendix D
    HOTP 1, 287082
    HOTP 2, 359152
    HOTP 3, 969429
    HOTP 4, 338314
    HOTP 5, 254676
    HOTP 6, 287922
    HOTP 7, 162583
    HOTP 8, 399871
    HOTP 9, 520489
    HOTP 37037036, 81804            ; RFC 6238, appendix B, SHA-1
    HOTP 41152263, 5924
    HOTP 666666666, 353130
    add rsp, 8
    ret

; BASE32 "bytes", "text", "text with padding"
%macro BASE32 3
    jmp %%after
%%bytes: db %1
%%bytes_len equ $ - %%bytes
%%text: db %2
%%text_len equ $ - %%text
%%padded: db %3
%%padded_len equ $ - %%padded
%%after:
    lea rdi, [out]
    lea rsi, [%%bytes]
    mov edx, %%bytes_len
    call b32_encode
    mov r12, rax
    lea r13, [out]
    CHECK_BYTES r13, r12, %2
    lea rdi, [out]
    lea rsi, [%%padded]
    mov edx, %%padded_len
    mov ecx, 64
    call b32_decode
    mov r12, rax
    CHECK_BYTES r13, r12, %1
%endmacro

; NOT_BASE32 "text"
%macro NOT_BASE32 1
    jmp %%after
%%text: db %1
%%text_len equ $ - %%text
%%after:
    lea rdi, [out]
    lea rsi, [%%text]
    mov edx, %%text_len
    mov ecx, 64
    call b32_decode
    CHECK_EQ rax, -EINVAL
%endmacro

FUNC test_base32
    push r12
    push r13
    sub rsp, 8
    BASE32 "f", "MY", "MY======"
    BASE32 "fo", "MZXQ", "MZXQ===="
    BASE32 "foo", "MZXW6", "MZXW6==="
    BASE32 "foob", "MZXW6YQ", "MZXW6YQ="
    BASE32 "fooba", "MZXW6YTB", "MZXW6YTB"
    BASE32 "foobar", "MZXW6YTBOI", "MZXW6YTBOI======"
    NOT_BASE32 "M"
    NOT_BASE32 "MZ"                 ; bits left over that are not zero
    NOT_BASE32 "MY======="
    NOT_BASE32 "MY=A"
    NOT_BASE32 "M1"
    add rsp, 8
    pop r13
    pop r12
    ret

; DECODE buffer, "hex" -> the bytes in buffer, their number in rax
%macro DECODE 2
    jmp %%after
%%text: db %2
%%after:
    lea rdi, [%1]
    lea rsi, [%%text]
    mov edx, %%after - %%text
    call hex_decode
%endmacro

; ED25519 key, message, signature: verifies, and not with a bit changed
%macro ED25519 3
    DECODE pubkey, %1
    DECODE msg, %2
    mov r12, rax
    DECODE sig, %3
    call ed_check
%endmacro

; r12 = the message's length
ed_check:
    push r13
    lea rdi, [pubkey]
    lea rsi, [sig]
    lea rdx, [msg]
    mov rcx, r12
    call ed25519_verify
    CHECK_EQ rax, 0
    xor byte [sig + 40], 1
    lea rdi, [pubkey]
    lea rsi, [sig]
    lea rdx, [msg]
    mov rcx, r12
    call ed25519_verify
    CHECK_EQ rax, -EBADMSG
    xor byte [sig + 40], 1
    xor byte [sig + 3], 16
    lea rdi, [pubkey]
    lea rsi, [sig]
    lea rdx, [msg]
    mov rcx, r12
    call ed25519_verify
    CHECK_EQ rax, -EBADMSG
    pop r13
    ret

; RFC 8032, section 7.1
FUNC test_ed25519
    push r12
    ED25519 "d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a", "", \
        "e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e065224901555fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b"
    ED25519 "3d4017c3e843895a92b70aa74d1b7ebc9c982ccf2ec4968cc0cd55f12af4660c", "72", \
        "92a009a9f0d4cab8720e820b5f642540a2b27b5416503f8fb3762223ebdb69da085ac1e43e15996e458f3613d0f11d8c387b2eaeb4302aeeb00d291612bb0c00"
    ED25519 "fc51cd8e6218a1a38da47ed00230f0580816ed13ba3303ac5deb911548908025", "af82", \
        "6291d657deec24024827e69c3abe01a30ce548a284743a445e3680d7db5ac3ac18ff9b538d16f290ae67f760984dc6594a7c15e9716ed28dc027beceea1ec40a"
    ED25519 "ec172b93ad5e563bf4932c70e1245034c35467ef2efd4d64ebf819683467e2bf", \
        "ddaf35a193617abacc417349ae20413112e6fa4e89a97ea20a9eeee64b55d39a2192992a274fc1a836ba3c23a3feebbd454d4423643ce80e2a9ac94fa54ca49f", \
        "dc2a4459e7369633a52b1bf277839a00201009a3efbf3ecb69bea2186c26b58909351fc9ac90b3ecfdfbc7c66431e0303dca179c138ac17ad9bef1177331a704"
    pop r12
    ret

; decode "hex" into data -> rax = the item, rdx = bytes used, r12 = its length
%macro CBOR 1
    DECODE data, %1
    mov r12, rax
    lea rdi, [data]
    mov rsi, rax
    lea rdx, [items]
    mov ecx, 64
    call cbor_decode
%endmacro

; a whole item of the given type and value (RFC 8949, appendix A)
%macro ITEM 3
    CBOR %1
    CHECK_EQ rdx, r12
    CHECK_EQ qword [rax + CB.type], %2
    mov rcx, %3
    CHECK_EQ [rax + CB.val], rcx
%endmacro

%macro BAD_CBOR 1
    CBOR %1
    CHECK_EQ rax, 0
%endmacro

FUNC test_cbor
    push r12
    push r13
    sub rsp, 8
    ITEM "00", CB_INT, 0
    ITEM "17", CB_INT, 23
    ITEM "1864", CB_INT, 100
    ITEM "1903e8", CB_INT, 1000
    ITEM "1b000000e8d4a51000", CB_INT, 1000000000000
    ITEM "20", CB_INT, -1
    ITEM "3863", CB_INT, -100
    ITEM "f5", CB_TRUE, 0
    ITEM "f6", CB_NULL, 0
    ITEM "6449455446", CB_TEXT, 4
    ITEM "4401020304", CB_BYTES, 4
    ITEM "83010203", CB_ARRAY, 3
    ITEM "8301820203820405", CB_ARRAY, 3
    ITEM "a201020304", CB_MAP, 2
    ITEM "a26161016162820203", CB_MAP, 2
    lea rsi, [k_ietf]
    mov rdi, rax
    mov edx, k_ietf_len
    call cbor_text_key
    CHECK_EQ qword [rax + CB.val], 1
    CBOR "a3010203262001"
    mov r13, rax
    mov rdi, rax
    mov esi, 3
    call cbor_int_key
    CHECK_EQ qword [rax + CB.val], -7
    mov rdi, r13
    mov rsi, -1
    call cbor_int_key
    CHECK_EQ qword [rax + CB.val], 1
    BAD_CBOR ""
    BAD_CBOR "18"
    BAD_CBOR "62c3"
    BAD_CBOR "8201"
    BAD_CBOR "9f0102ff"             ; indefinite lengths
    BAD_CBOR "c074323031332d30332d32315432303a30343a30305a"     ; tags
    BAD_CBOR "a201020103"           ; a key twice
    BAD_CBOR "a1800100"             ; a key that is an array
    BAD_CBOR "9bffffffffffffffff"
    BAD_CBOR "818181818181818181818181818181818181818100"      ; too deep
    add rsp, 8
    pop r13
    pop r12
    ret

; QR text, len, side, mask, "SHA-256 of the modules"
%macro QR 5
    lea rdi, [%1]
    mov rsi, %2
    call qr_encode
    CHECK_EQ rax, %3
    CHECK_EQ qword [qr_mask], %4
    lea rdi, [sha256_desc]
    lea rsi, [qr_modules]
    mov edx, %3 * %3
    lea rcx, [out]
    call hash_oneshot
    lea rdi, [hexbuf]
    lea rsi, [out]
    mov edx, 32
    call hex_encode
    lea r12, [hexbuf]
    mov r13d, 64
    CHECK_BYTES r12, r13, %5
%endmacro

; against upstream's `qrcode` library
FUNC test_qr
    push r12
    push r13
    sub rsp, 8
    QR qr_text, qr_text_len, 37, 4, "35c56b493f62df12818117a0ca052843ad954da50b28856d58a223fadfde88a8"
    mov byte [data], 'A'
    QR data, 1, 21, 3, "f5c1d2ce63a03b40b0cd134c86a84c77b36022a5dea44063a691a98595e1ce6a"
    lea rdi, [data]                 ; too long for the largest symbol
    mov esi, 2332
    call qr_encode
    CHECK_EQ rax, 0
    add rsp, 8
    pop r13
    pop r12
    ret

; prepare(rdi = JSON, rsi = len, rdx = challenge, rcx = len): `wa` for one
; ceremony at example.org
prepare:
    push rbx
    push r12
    push r13
    push r14
    sub rsp, 8
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    mov r14, rcx
    lea rdi, [arena]
    call arena_reset
    lea rdi, [wa]
    mov ecx, WA_size / 8
    xor eax, eax
    rep stosq
    lea rdi, [arena]
    mov rsi, rbx
    mov rdx, r12
    call json_parse
    mov [wa + WA.response], rax
    lea rax, [arena]
    mov [wa + WA.arena], rax
    mov [wa + WA.challenge], r13
    mov [wa + WA.challenge + 8], r14
    lea rax, [rp_id]
    mov [wa + WA.rpid], rax
    mov qword [wa + WA.rpid + 8], rp_id_len
    lea rax, [rp_origin]
    mov [wa + WA.origin], rax
    mov qword [wa + WA.origin + 8], rp_origin_len
    add rsp, 8
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

FUNC test_webauthn
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 32                     ; [0] the key and counter of a registration
    lea rdi, [arena]
    mov esi, 1 << 20
    call arena_init
    CHECK_EQ rax, 0
    lea rbx, [vectors]
    mov r15d, VECTORS
.vector:
    mov rdi, [rbx]
    mov rsi, [rbx + 8]
    mov rdx, [rbx + 16]
    mov rcx, [rbx + 24]
    call prepare
    lea rdi, [wa]
    call wa_register
    CHECK_EQ rax, [rbx + 32]
    cmp qword [rbx + 72], -2
    je .next
    mov r12, [wa + WA.pubkey]       ; in the arena, below what is reset
    mov r13, [wa + WA.pubkey + 8]
    mov r14, [wa + WA.new_counter]
    lea rdi, [msg]
    mov rsi, r12
    mov rdx, r13
    call mem_copy
    mov rdi, [rbx + 40]
    mov rsi, [rbx + 48]
    mov rdx, [rbx + 56]
    mov rcx, [rbx + 64]
    call prepare
    lea rax, [msg]
    mov [wa + WA.key], rax
    mov [wa + WA.key + 8], r13
    mov [wa + WA.counter], r14
    lea rdi, [wa]
    call wa_authenticate
    CHECK_EQ rax, [rbx + 72]
.next:
    add rbx, 80
    dec r15d
    jnz .vector

    ; every registration again with its text cut short: errors, never a crash
    lea rbx, [vectors]
    mov r15d, VECTORS
.cut:
    mov r12, [rbx + 8]
.shorter:
    sub r12, 7
    jle .cut_next
    mov rdi, [rbx]
    mov rsi, r12
    mov rdx, [rbx + 16]
    mov rcx, [rbx + 24]
    call prepare
    cmp qword [wa + WA.response], -4095
    jae .shorter
    lea rdi, [wa]
    call wa_register
    CHECK_EQ rax, WA_ERROR
    jmp .shorter
.cut_next:
    add rbx, 80
    dec r15d
    jnz .cut
    add rsp, 32
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
