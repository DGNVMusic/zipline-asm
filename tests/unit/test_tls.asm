; Primitives behind TLS, against the published vectors (RFC 7748, 8439, 5869,
; 8448, 6979) before anything uses them.

%include "macros.inc"
%include "structs.inc"
%include "crypto.inc"
%include "test.inc"

extern hex_encode, hex_decode
extern x25519, x25519_base
extern chacha20_xor, poly1305, chacha_seal, chacha_open

section .rodata
LSTR sunscreen, "Ladies and Gentlemen of the class of '99: If I could offer you only one tip for the future, sunscreen would be it."
LSTR forum, "Cryptographic Forum Research Group"

section .bss align=16
h1:     resb 2048                   ; decoded inputs
h2:     resb 2048
h3:     resb 2048
h4:     resb 2048
hexbuf: resb 4096
out1:   resb 1024
out2:   resb 1024

section .text

; DECODE buffer, "hex"  ->  the bytes in buffer, their number in rax
%macro DECODE 2
    jmp %%after
%%text: db %2
%%after:
    lea rdi, [%1]
    lea rsi, [%%text]
    mov edx, %%after - %%text
    call hex_decode
%endmacro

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

; X scalar, point, expected output
%macro X 3
    DECODE h1, %1
    DECODE h2, %2
    lea rdi, [out1]
    lea rsi, [h1]
    lea rdx, [h2]
    call x25519
    CHECK_EQ rax, 0
    CHECK_HEX out1, 32, %3
%endmacro

FUNC test_x25519
    push r12
    push r13
    X "a546e36bf0527c9d3b16154b82465edd62144c0ac1fc5a18506a2244ba449ac4", \
      "e6db6867583030db3594c1a424b15f7c726624ec26b3353b10a903a6d0ab1c4c", \
      "c3da55379de9c6908e94ea4df28d084f32eccf03491c71f754b4075577a28552"
    ; the point has its top bit set, which has to be ignored
    X "4b66e9d4d1b4673c5ad22691957d6af5c11b6421e0ea01d42ca4169e7918ba0d", \
      "e5210f12786811d3f4b7959d0538ae2c31dbe7106fc03c3efc4cd549c715a493", \
      "95cbde9476e8907d7aade45cb4b873f88b595a68799fa152e6f8f7647aac7957"

    ; section 6.1: Alice and Bob
    DECODE h1, "77076d0a7318a57d3c16c17251b26645df4c2f87ebc0992ab177fba51db92c2a"
    lea rdi, [out1]
    lea rsi, [h1]
    call x25519_base
    CHECK_HEX out1, 32, "8520f0098930a754748b7ddcb43ef75a0dbf3a0d26381af4eba4a98eaa9b4e6a"
    DECODE h2, "5dab087e624a8a4b79e17f8b83800ee66f3bb1292618b6fd1c2f8b27ff88e0eb"
    lea rdi, [out2]
    lea rsi, [h2]
    call x25519_base
    CHECK_HEX out2, 32, "de9edb7d7b7dc1b4d35b61c2ece435373f8343c85b78674dadfc7e146f882b4f"
    lea rdi, [h3]
    lea rsi, [h1]
    lea rdx, [out2]
    call x25519
    CHECK_HEX h3, 32, "4a5d9d5ba4ce2de1728e3bf480350f25e07e21c947d19e3376f09b3c1e161742"
    lea rdi, [h3]
    lea rsi, [h2]
    lea rdx, [out1]
    call x25519
    CHECK_HEX h3, 32, "4a5d9d5ba4ce2de1728e3bf480350f25e07e21c947d19e3376f09b3c1e161742"

    ; section 5.2: k and u start as the base point; k becomes the result and
    ; u the old k, 1000 times over
    mov qword [h1], 9               ; k
    mov qword [h1 + 8], 0
    mov qword [h1 + 16], 0
    mov qword [h1 + 24], 0
    mov qword [h2], 9               ; u
    mov qword [h2 + 8], 0
    mov qword [h2 + 16], 0
    mov qword [h2 + 24], 0
    xor r12d, r12d
.iterate:
    lea rdi, [out1]
    lea rsi, [h1]
    lea rdx, [h2]
    call x25519
%assign i 0
%rep 4
    mov rax, [h1 + 8 * i]
    mov [h2 + 8 * i], rax
    mov rax, [out1 + 8 * i]
    mov [h1 + 8 * i], rax
%assign i i + 1
%endrep
    inc r12d
    cmp r12d, 1
    jne .not_first
    CHECK_HEX h1, 32, "422c8e7a6227d7bca1350b3e2bb7279f7897b87bb6854b783c60e80311ae3079"
.not_first:
    cmp r12d, 1000
    jne .iterate
    CHECK_HEX h1, 32, "684cf59ba83309552800ef566f2f4d3c1c3887c49360e3875f2eb94d99532c51"

    ; a point of small order gives zero, which is reported
    DECODE h1, "a546e36bf0527c9d3b16154b82465edd62144c0ac1fc5a18506a2244ba449ac4"
    DECODE h2, "0000000000000000000000000000000000000000000000000000000000000000"
    lea rdi, [out1]
    lea rsi, [h1]
    lea rdx, [h2]
    call x25519
    CHECK_EQ rax, -EBADMSG
    ; p itself is not reduced on input: it means zero too
    DECODE h2, "edffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f"
    lea rdi, [out1]
    lea rsi, [h1]
    lea rdx, [h2]
    call x25519
    CHECK_EQ rax, -EBADMSG
    pop r13
    pop r12
    ret

section .bss align=8
aead:   resb GCM_size
tag:    resb 16

section .text

; RFC 8439, sections 2.4.2 and 2.5.2
FUNC test_chacha20_poly1305
    DECODE h1, "000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f"
    DECODE h2, "000000000000004a00000000"
    lea rdi, [h1]
    mov esi, 1
    lea rdx, [h2]
    lea rcx, [sunscreen]
    mov r8d, sunscreen_len
    lea r9, [out1]
    call chacha20_xor
    CHECK_HEX out1, sunscreen_len, "6e2e359a2568f98041ba0728dd0d6981e97e7aec1d4360c20a27afccfd9fae0bf91b65c5524733ab8f593dabcd62b3571639d624e65152ab8f530c359f0861d807ca0dbf500d6a6156a38e088a22b65e52bc514d16ccf806818ce91ab77937365af90bbf74a35be6b40b8eedf2785e42874d"

    DECODE h1, "85d6be7857556d337f4452fe42d506a80103808afb0db2fd4abff6af4149f51b"
    lea rdi, [out1]
    lea rsi, [h1]
    lea rdx, [forum]
    mov ecx, forum_len
    call poly1305
    CHECK_HEX out1, 16, "a8061dc1305136c6c22b8baf0c0127a9"

    ; section 2.8.2
    DECODE h1, "808182838485868788898a8b8c8d8e8f909192939495969798999a9b9c9d9e9f"
    DECODE h2, "070000004041424344454647"
    DECODE h3, "50515253c0c1c2c3c4c5c6c7"
    lea rax, [h1]
    mov [aead + GCM.key], rax
    lea rax, [h2]
    mov [aead + GCM.iv], rax
    lea rax, [h3]
    mov [aead + GCM.aad], rax
    mov qword [aead + GCM.aad_len], 12
    lea rax, [sunscreen]
    mov [aead + GCM.in], rax
    mov qword [aead + GCM.len], sunscreen_len
    lea rax, [out1]
    mov [aead + GCM.out], rax
    lea rax, [tag]
    mov [aead + GCM.tag], rax
    lea rdi, [aead]
    call chacha_seal
    CHECK_HEX out1, sunscreen_len, "d31a8d34648e60db7b86afbc53ef7ec2a4aded51296e08fea9e2b5a736ee62d63dbea45e8ca9671282fafb69da92728b1a71de0a9e060b2905d6a5b67ecd3b3692ddbd7f2d778b8c9803aee328091b58fab324e4fad675945585808b4831d7bc3ff4def08e4b7a9de576d26586cec64b6116"
    CHECK_HEX tag, 16, "1ae10b594f09e26a7e902ecbd0600691"

    ; open it again, in place
    lea rax, [out1]
    mov [aead + GCM.in], rax
    lea rdi, [aead]
    call chacha_open
    CHECK_EQ rax, 0
    lea rdi, [out1]
    mov esi, sunscreen_len
    lea rdx, [sunscreen]
    mov ecx, sunscreen_len
    call mem_eq
    CHECK_EQ eax, 1

    ; one changed bit is refused, and nothing is written
    lea rdi, [aead]
    lea rax, [sunscreen]
    mov [aead + GCM.in], rax
    call chacha_seal
    lea rax, [out1]
    mov [aead + GCM.in], rax
    lea rax, [out2]
    mov [aead + GCM.out], rax
    mov byte [out2], 0x5a
    xor byte [tag + 15], 1
    lea rdi, [aead]
    call chacha_open
    CHECK_EQ rax, -EBADMSG
    CHECK_EQ byte [out2], 0x5a
    ret
