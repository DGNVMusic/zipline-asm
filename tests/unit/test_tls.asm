; Primitives behind TLS, against the published vectors (RFC 7748, 8439, 5869,
; 8448, 6979) before anything uses them.

%include "macros.inc"
%include "structs.inc"
%include "crypto.inc"
%include "x509.inc"
%include "test.inc"

extern hex_encode, hex_decode
extern x25519, x25519_base
extern p256_public, p256_ecdh
extern chacha20_xor, poly1305, chacha_seal, chacha_open
extern sha256_desc, hash_oneshot, hkdf_extract, hkdf_expand, tls_expand_label
extern sha384_desc, sha512_desc
extern ecdsa_p256_verify, ecdsa_p384_verify, rsa_pkcs1_verify, rsa_pss_verify
extern store_new, store_free, store_add_pem, x509_verify_chain, x509_parse
extern arena_init, arena_reset, mem_copy


section .rodata
LSTR sunscreen, "Ladies and Gentlemen of the class of '99: If I could offer you only one tip for the future, sunscreen would be it."
LSTR forum, "Cryptographic Forum Research Group"

section .bss align=16
h1:     resb 2048                   ; decoded inputs
h2:     resb 2048
h3:     resb 2048
h4:     resb 2048
guard:  resb ARENA_size
hexbuf: resb 4096
out1:   resb 1024
out2:   resb 1024
key_a:    resb 32
key_b:    resb 32
zero_key: resb 32
point_a:  resb 72
point_b:  resb 72
shared_p: resb 32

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

; RFC 5903, section 8.1
FUNC test_p256_ecdh
    push r12
    sub rsp, 8
    DECODE key_a, "c88f01f510d9ac3f70a292daa2316de544e9aab8afe84049c62a9c57862d1433"
    DECODE key_b, "c6ef9c5d78ae012a011164acb397ce2088685d8f06bf9be0b283ab46476bee53"
    lea rdi, [point_a]
    lea rsi, [key_a]
    call p256_public
    CHECK_EQ rax, 0
    CHECK_HEX point_a, 65, "04dad0b65394221cf9b051e1feca5787d098dfe637fc90b9ef945d0c37725811805271a0461cdb8252d61f1c456fa3e59ab1f45b33accf5f58389e0577b8990bb3"
    lea rdi, [point_b]
    lea rsi, [key_b]
    call p256_public
    CHECK_EQ rax, 0
    CHECK_HEX point_b, 65, "04d12dfb5289c8d4f81208b70270398c342296970a0bccb74c736fc7554494bf6356fbf3ca366cc23e8157854c13c58d6aac23f046ada30f8353e74f33039872ab"
    lea rdi, [shared_p]
    lea rsi, [key_a]
    lea rdx, [point_b]
    mov ecx, 65
    call p256_ecdh
    CHECK_EQ rax, 0
    CHECK_HEX shared_p, 32, "d6840f6b42f6edafd13116e0e12565202fef8e9ece7dce03812464d04b9442de"
    lea rdi, [shared_p]
    lea rsi, [key_b]
    lea rdx, [point_a]
    mov ecx, 65
    call p256_ecdh
    CHECK_EQ rax, 0
    CHECK_HEX shared_p, 32, "d6840f6b42f6edafd13116e0e12565202fef8e9ece7dce03812464d04b9442de"
    ; a point off the curve, and a scalar of zero
    xor byte [point_a + 64], 1
    lea rdi, [shared_p]
    lea rsi, [key_b]
    lea rdx, [point_a]
    mov ecx, 65
    call p256_ecdh
    CHECK_EQ rax, -EBADMSG
    lea rdi, [point_a]
    lea rsi, [zero_key]
    call p256_public
    CHECK_EQ rax, -EBADMSG
    add rsp, 8
    pop r12
    ret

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

section .rodata
l_derived:  db 7, "derived"
l_chs:      db 12, "c hs traffic"
l_shs:      db 12, "s hs traffic"
l_sap:      db 12, "s ap traffic"
l_key:      db 3, "key"
l_iv:       db 2, "iv"

section .bss align=8
zeros32:  resb 32
early:    resb 48
derived:  resb 48
hs:       resb 48
traffic:  resb 48
master:   resb 48
empty:    resb 48

section .text

; EXPAND secret, label, context, context length, out, out length
%macro EXPAND 6
    lea rdi, [sha256_desc]
    lea rsi, [%1]
    lea rdx, [%2]
    lea rcx, [%3]
    mov r8d, %4
    lea r9, [%5]
    mov r10d, %6
    call tls_expand_label
%endmacro

; EXTRACT salt, ikm, out     (all 32 bytes)
%macro EXTRACT 3
    lea rdi, [sha256_desc]
    lea rsi, [%1]
    mov edx, 32
    lea rcx, [%2]
    mov r8d, 32
    lea r9, [%3]
    call hkdf_extract
%endmacro

; EXPAND_RFC prk, info, out length
%macro EXPAND_RFC 3
    lea rdi, [sha256_desc]
    lea rsi, [%1]
    lea rdx, [%2]
    mov rcx, r12
    lea r8, [out1]
    mov r9d, %3
    call hkdf_expand
%endmacro

; RFC 5869, appendix A, and the RFC 8448 "simple 1-RTT" key schedule
FUNC test_hkdf
    push r12
    push r13
    DECODE h1, "0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b"
    mov r13, rax
    DECODE h2, "000102030405060708090a0b0c"
    mov r12, rax
    lea rdi, [sha256_desc]
    lea rsi, [h2]
    mov rdx, r12
    lea rcx, [h1]
    mov r8, r13
    lea r9, [early]
    call hkdf_extract
    CHECK_HEX early, 32, "077709362c2e32df0ddc3f0dc47bba6390b6c73bb50f9c3122ec844ad7c2b3e5"
    DECODE h3, "f0f1f2f3f4f5f6f7f8f9"
    mov r12, rax
    EXPAND_RFC early, h3, 42
    CHECK_HEX out1, 42, "3cb25f25faacd57a90434f64d0362f2a2d2d0a90cf1a5a4c5db02d56ecc4c5bf34007208d5b887185865"

    DECODE h1, "000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f202122232425262728292a2b2c2d2e2f303132333435363738393a3b3c3d3e3f404142434445464748494a4b4c4d4e4f"
    DECODE h2, "606162636465666768696a6b6c6d6e6f707172737475767778797a7b7c7d7e7f808182838485868788898a8b8c8d8e8f909192939495969798999a9b9c9d9e9fa0a1a2a3a4a5a6a7a8a9aaabacadaeaf"
    lea rdi, [sha256_desc]
    lea rsi, [h2]
    mov edx, 80
    lea rcx, [h1]
    mov r8d, 80
    lea r9, [early]
    call hkdf_extract
    CHECK_HEX early, 32, "06a6b88c5853361a06104c9ceb35b45cef760014904671014a193f40c15fc244"
    DECODE h3, "b0b1b2b3b4b5b6b7b8b9babbbcbdbebfc0c1c2c3c4c5c6c7c8c9cacbcccdcecfd0d1d2d3d4d5d6d7d8d9dadbdcdddedfe0e1e2e3e4e5e6e7e8e9eaebecedeeeff0f1f2f3f4f5f6f7f8f9fafbfcfdfeff"
    mov r12, rax
    EXPAND_RFC early, h3, 82
    CHECK_HEX out1, 82, "b11e398dc80327a1c8e7f78c596a49344f012eda2d4efad8a050cc4c19afa97c59045a99cac7827271cb41c65e590e09da3275600c2f09b8367793a9aca3db71cc30c58179ec3e87c14c01d5c1f3434f1d87"

    lea rdi, [sha256_desc]
    lea rsi, [zeros32]
    xor edx, edx
    lea rcx, [empty]
    call hash_oneshot_empty

    EXTRACT zeros32, zeros32, early
    CHECK_HEX early, 32, "33ad0a1c607ec03b09e6cd9893680ce210adf300aa1f2660e1b22e10f170f92a"
    EXPAND early, l_derived, empty, 32, derived, 32
    CHECK_HEX derived, 32, "6f2615a108c702c5678f54fc9dbab69716c076189c48250cebeac3576c3611ba"
    DECODE h1, "8bd4054fb55b9d63fdfbacf9f04b9f0d35e6d63f537563efd46272900f89492d"
    EXTRACT derived, h1, hs
    CHECK_HEX hs, 32, "1dc826e93606aa6fdc0aadc12f741b01046aa6b99f691ed221a9f0ca043fbeac"
    DECODE h2, "860c06edc07858ee8e78f0e7428c58edd6b43f2ca3e6e95f02ed063cf0e1cad8"
    EXPAND hs, l_chs, h2, 32, traffic, 32
    CHECK_HEX traffic, 32, "b3eddb126e067f35a780b3abf45e2d8f3b1a950738f52e9600746a0e27a55a21"
    EXPAND hs, l_shs, h2, 32, traffic, 32
    CHECK_HEX traffic, 32, "b67b7d690cc16c4e75e54213cb2d37b4e9c912bcded9105d42befd59d391ad38"
    EXPAND traffic, l_key, empty, 0, out1, 16
    CHECK_HEX out1, 16, "3fce516009c21727d0f2e4e86ee403bc"
    EXPAND traffic, l_iv, empty, 0, out1, 12
    CHECK_HEX out1, 12, "5d313eb2671276ee13000b30"
    EXPAND hs, l_derived, empty, 32, derived, 32
    CHECK_HEX derived, 32, "43de77e0c77713859a944db9db2590b53190a65b3ee2e4f12dd7a0bb7ce254b4"
    EXTRACT derived, zeros32, master
    CHECK_HEX master, 32, "18df06843d13a08bf2a449844c5f8a478001bc4d4c627984d5a41da8d0402919"
    DECODE h2, "9608102a0f1ccc6db6250b7b7e417b1a000eaada3daae4777a7686c9ff83df13"
    EXPAND master, l_sap, h2, 32, traffic, 32
    CHECK_HEX traffic, 32, "a11af9f05531f856ad47116b45a950328204b4f44bfb6b3a4b4f1f3fcb631643"
    pop r13
    pop r12
    ret

; SHA-256 of nothing into the buffer in rcx
hash_oneshot_empty:
    xor esi, esi
    xor edx, edx
    jmp hash_oneshot

struc SC_CASE
    .function resq 1
    .key      resq 1
    .key_len  resq 1
    .exp      resq 1
    .exp_len  resq 1
    .desc     resq 1
    .msg      resq 1
    .msg_len  resq 1
    .sig      resq 1
    .sig_len  resq 1
    .salt_len resq 1
    .result   resq 1
endstruc

section .rodata
%include "signatures.inc"

section .bss align=8
sigcheck: resb SIGCHECK_size

section .text

; ECDSA and RSA against RFC 6979 and NIST CAVP cases, valid and not
FUNC test_signatures
    push rbx
    push r12
    sub rsp, 8
    lea rbx, [signature_cases]
    mov r12d, SIGNATURE_CASES
.next:
    mov rdi, [rbx + SC_CASE.desc]
    mov rsi, [rbx + SC_CASE.msg]
    mov rdx, [rbx + SC_CASE.msg_len]
    lea rcx, [out1]
    call hash_oneshot
%macro PASS 1
    mov rax, [rbx + SC_CASE.%1]
    mov [sigcheck + SIGCHECK.%1], rax
%endmacro
    PASS key
    PASS key_len
    PASS exp
    PASS exp_len
    PASS desc
    PASS sig
    PASS sig_len
    PASS salt_len
    lea rax, [out1]
    mov [sigcheck + SIGCHECK.hash], rax
    lea rdi, [sigcheck]
    call [rbx + SC_CASE.function]
    CHECK_EQ rax, [rbx + SC_CASE.result]
    add rbx, SC_CASE_size
    dec r12d
    jnz .next
    add rsp, 8
    pop r12
    pop rbx
    ret

struc CH_CASE
    .chain    resq 1
    .count    resq 1
    .store    resq 1
    .host     resq 1
    .host_len resq 1
    .result   resq 1
endstruc

section .rodata
%include "certs.inc"

section .bss align=8
vc:     resb VC_size

section .text

; certificate chains against the hierarchies gen_certs.py made
FUNC test_x509_chains
    push rbx
    push r12
    push r13
    push r14
    sub rsp, 8
    lea rbx, [chain_cases]
    mov r12d, CHAIN_CASES
.next:
    call store_new
    mov r13, rax
    mov r14, [rbx + CH_CASE.store]
.root:
    cmp qword [r14], 0
    je .verify
    mov rdi, r13
    mov rsi, [r14]
    mov rdx, [r14 + 8]
    call store_add_pem
    CHECK_EQ eax, 1
    add r14, 16
    jmp .root
.verify:
    mov rax, [rbx + CH_CASE.chain]
    mov [vc + VC.chain], rax
    mov rax, [rbx + CH_CASE.count]
    mov [vc + VC.count], rax
    mov [vc + VC.store], r13
    mov rax, [rbx + CH_CASE.host]
    mov [vc + VC.host], rax
    mov rax, [rbx + CH_CASE.host_len]
    mov [vc + VC.host_len], rax
    mov rax, CHAIN_NOW
    mov [vc + VC.now], rax
    lea rdi, [vc]
    call x509_verify_chain
    CHECK_EQ rax, [rbx + CH_CASE.result]
    mov rdi, r13
    call store_free
    add rbx, CH_CASE_size
    dec r12d
    jnz .next
    add rsp, 8
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; no prefix of a certificate, and no single changed byte, may crash the parser
FUNC test_x509_fuzz
    push rbx
    push r12
    push r13
    lea rdi, [guard]
    mov esi, 8192
    call arena_init
    CHECK_EQ rax, 0
    ; each case ends exactly where the guard page starts
    mov r12d, crt_leaf_len
.truncate:
    lea rdi, [guard]
    call arena_reset
    mov rbx, [guard + ARENA.end]
    sub rbx, r12
    mov rdi, rbx
    lea rsi, [crt_leaf]
    mov rdx, r12
    call mem_copy
    lea rdi, [parsed]
    mov rsi, rbx
    mov rdx, r12
    call x509_parse
    dec r12d
    jnz .truncate

    mov rbx, [guard + ARENA.end]
    sub rbx, crt_leaf_len
    xor r12d, r12d                  ; position
.mutate:
    mov r13d, 8                     ; a few values each
.value:
    mov rdi, rbx
    lea rsi, [crt_leaf]
    mov edx, crt_leaf_len
    call mem_copy
    mov eax, r13d
    imul eax, eax, 37
    xor [rbx + r12], al
    lea rdi, [parsed]
    mov rsi, rbx
    mov edx, crt_leaf_len
    call x509_parse
    dec r13d
    jnz .value
    inc r12d
    cmp r12d, crt_leaf_len
    jb .mutate
    pop r13
    pop r12
    pop rbx
    ret

section .bss align=8
parsed: resb CERT_size
