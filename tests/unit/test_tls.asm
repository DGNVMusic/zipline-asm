; Primitives behind TLS, against the published vectors (RFC 7748, 8439, 5869,
; 8448, 6979) before anything uses them.

%include "macros.inc"
%include "structs.inc"
%include "crypto.inc"
%include "test.inc"

extern hex_encode, hex_decode
extern x25519, x25519_base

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
