; X.509 certificates (RFC 5280): parsing, and the signatures on them and made
; with their keys.

%include "macros.inc"
%include "crypto.inc"
%include "asn1.inc"
%include "x509.inc"

extern der_init, der_next, der_expect, der_enter, der_peek, der_done, der_uint
extern mem_eq, hash_oneshot, sha256_desc, sha384_desc, sha512_desc
extern ecdsa_p256_verify, ecdsa_p384_verify, rsa_pkcs1_verify, rsa_pss_verify

section .rodata
; object identifiers, each with its length in front
%macro OID 2+
%1: db %%end - $ - 1
    db %2
%%end:
%endmacro
OID oid_rsa,        0x2a,0x86,0x48,0x86,0xf7,0x0d,0x01,0x01,0x01
OID oid_rsa_sha256, 0x2a,0x86,0x48,0x86,0xf7,0x0d,0x01,0x01,0x0b
OID oid_rsa_sha384, 0x2a,0x86,0x48,0x86,0xf7,0x0d,0x01,0x01,0x0c
OID oid_rsa_sha512, 0x2a,0x86,0x48,0x86,0xf7,0x0d,0x01,0x01,0x0d
OID oid_rsa_pss,    0x2a,0x86,0x48,0x86,0xf7,0x0d,0x01,0x01,0x0a
OID oid_mgf1,       0x2a,0x86,0x48,0x86,0xf7,0x0d,0x01,0x01,0x08
OID oid_ecdsa256,   0x2a,0x86,0x48,0xce,0x3d,0x04,0x03,0x02
OID oid_ecdsa384,   0x2a,0x86,0x48,0xce,0x3d,0x04,0x03,0x03
OID oid_ecdsa512,   0x2a,0x86,0x48,0xce,0x3d,0x04,0x03,0x04
OID oid_ec,         0x2a,0x86,0x48,0xce,0x3d,0x02,0x01
OID oid_p256,       0x2a,0x86,0x48,0xce,0x3d,0x03,0x01,0x07
OID oid_p384,       0x2b,0x81,0x04,0x00,0x22
OID oid_sha256,     0x60,0x86,0x48,0x01,0x65,0x03,0x04,0x02,0x01
OID oid_sha384,     0x60,0x86,0x48,0x01,0x65,0x03,0x04,0x02,0x02
OID oid_sha512,     0x60,0x86,0x48,0x01,0x65,0x03,0x04,0x02,0x03
OID oid_key_usage,  0x55,0x1d,0x0f
OID oid_san,        0x55,0x1d,0x11
OID oid_basic,      0x55,0x1d,0x13
OID oid_constraints,0x55,0x1d,0x1e
OID oid_eku,        0x55,0x1d,0x25
OID oid_any_eku,    0x55,0x1d,0x25,0x00
OID oid_server,     0x2b,0x06,0x01,0x05,0x05,0x07,0x03,0x01
; extensions that may be critical and need nothing done here
OID oid_subject_key,0x55,0x1d,0x0e
OID oid_issuer_alt, 0x55,0x1d,0x12
OID oid_crl_points, 0x55,0x1d,0x1f
OID oid_policies,   0x55,0x1d,0x20
OID oid_mappings,   0x55,0x1d,0x21
OID oid_authority,  0x55,0x1d,0x23
OID oid_pol_const,  0x55,0x1d,0x24
OID oid_inhibit,    0x55,0x1d,0x36
align 8
harmless: dq oid_subject_key, oid_issuer_alt, oid_crl_points, oid_policies
          dq oid_mappings, oid_authority, oid_pol_const, oid_inhibit, 0

section .text

; is_oid(rsi = content, rdx = length, rdi = OID) -> ZF set when they match
; preserves rsi and rdx
is_oid:
    movzx ecx, byte [rdi]
    cmp rdx, rcx
    jne .done                       ; ZF clear
    push rsi
    push rdi
    inc rdi
    repe cmpsb
    pop rdi
    pop rsi
.done:
    ret

%macro IF_OID 2                     ; oid, label
    lea rdi, [%1]
    call is_oid
    je %2
%endmacro

struc P
    .c0 resb DER_size
    .c1 resb DER_size
    .c2 resb DER_size
    .c3 resb DER_size
    .c4 resb DER_size
    .c5 resb DER_size
    .alg     resq 1                 ; the outer signature algorithm, whole
    .alg_len resq 1
    .critical resq 1
    .oid     resq 1
    .oid_len resq 1
endstruc

; CUR reg, n
%macro CUR 2
    lea %1, [rsp + P.c%2]
%endmacro

; ENTER from, tag, into  (fails the parse)
%macro ENTER 3
    CUR rdi, %1
    mov esi, %2
    CUR rdx, %3
    call der_enter
    test rax, rax
    jnz .bad
%endmacro

%macro EXPECT 2
    CUR rdi, %1
    mov esi, %2
    call der_expect
    test rax, rax
    jnz .bad
%endmacro

%macro DONE 1
    CUR rdi, %1
    call der_done
    test rax, rax
    jnz .bad
%endmacro

; -------------------------------------------------------------------- time ----

; two_digits(rsi) -> eax, CF on anything else; advances rsi
two_digits:
    movzx eax, byte [rsi]
    movzx ecx, byte [rsi + 1]
    sub eax, '0'
    sub ecx, '0'
    cmp eax, 9
    ja .bad
    cmp ecx, 9
    ja .bad
    imul eax, eax, 10
    add eax, ecx
    add rsi, 2
    clc
    ret
.bad:
    stc
    ret

; parse_time(al = tag, rsi = content, rdx = length) -> rax = seconds, CF set
; when it is not a UTCTime or GeneralizedTime ending in Z
parse_time:
    push rbx
    push r12
    push r13
    push r14
    push r15
    cmp al, DER_UTCTIME
    je .utc
    cmp al, DER_GENTIME
    jne .bad
    cmp rdx, 15
    jne .bad
    call two_digits
    jc .bad
    imul ebx, eax, 100
    call two_digits
    jc .bad
    add ebx, eax
    jmp .rest
.utc:
    cmp rdx, 13
    jne .bad
    call two_digits
    jc .bad
    lea ebx, [rax + 1900]
    cmp eax, 50
    jae .rest
    add ebx, 100
.rest:
    call two_digits
    jc .bad
    mov r12d, eax                   ; month
    call two_digits
    jc .bad
    mov r13d, eax                   ; day
    call two_digits
    jc .bad
    mov r14d, eax                   ; hour
    call two_digits
    jc .bad
    mov r15d, eax                   ; minute
    call two_digits
    jc .bad
    cmp byte [rsi], 'Z'
    jne .bad
    lea ecx, [r12 - 1]
    cmp ecx, 11
    ja .bad
    lea ecx, [r13 - 1]
    cmp ecx, 30
    ja .bad
    cmp r14d, 23
    ja .bad
    cmp r15d, 59
    ja .bad
    cmp eax, 60
    ja .bad
    push rax                        ; seconds
    ; days since 1970 (Howard Hinnant's days_from_civil), with years >= 1
    mov eax, ebx
    cmp r12d, 2
    ja .after_february
    dec eax
.after_february:
    xor edx, edx
    mov ecx, 400
    div ecx                         ; eax = era, edx = year of the era
    imul r8, rax, 146097
    imul r9d, edx, 365
    mov eax, edx
    shr eax, 2
    add r9d, eax
    mov eax, edx
    xor edx, edx
    mov ecx, 100
    div ecx
    sub r9d, eax                    ; yoe*365 + yoe/4 - yoe/100
    lea eax, [r12 - 3]
    cmp r12d, 2
    ja .march_based
    lea eax, [r12 + 9]
.march_based:
    imul eax, eax, 153
    add eax, 2
    xor edx, edx
    mov ecx, 5
    div ecx
    add eax, r13d
    dec eax
    add r9d, eax
    add r8, r9
    sub r8, 719468
    imul rax, r8, 86400
    imul rcx, r14, 3600
    add rax, rcx
    imul rcx, r15, 60
    add rax, rcx
    pop rcx
    add rax, rcx
    clc
    jmp .out
.bad:
    stc
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; ------------------------------------------------------- algorithm and key ----

; hash_oid(rsi = content, rdx = length) -> rax = descriptor | 0
hash_oid:
    IF_OID oid_sha256, .sha256
    IF_OID oid_sha384, .sha384
    IF_OID oid_sha512, .sha512
    xor eax, eax
    ret
.sha256:
    lea rax, [sha256_desc]
    ret
.sha384:
    lea rax, [sha384_desc]
    ret
.sha512:
    lea rax, [sha512_desc]
    ret

; signature_algorithm(rbx = CERT, rsp frame: P.alg). Sets .sig_alg, .sig_desc
; and .salt_len. An unknown algorithm is not an error: such a certificate can
; still be a trust anchor.
signature_algorithm:
    push r12
    sub rsp, 5 * DER_size + 8
    mov r12, rbx
    mov rdi, rsp
    mov rsi, [r12 + CERT.sig]       ; borrowed: the algorithm, see the caller
    mov rdx, [r12 + CERT.sig_len]
    call der_init
    mov qword [r12 + CERT.sig_alg], SA_UNKNOWN
    mov rdi, rsp
    mov esi, DER_SEQUENCE
    lea rdx, [rsp + DER_size]
    call der_enter
    test rax, rax
    jnz .out
    lea rdi, [rsp + DER_size]
    mov esi, DER_OID
    call der_expect
    test rax, rax
    jnz .out
%macro SIG_OID 3                    ; oid, kind, hash
    lea rdi, [%1]
    call is_oid
    jne %%next
    mov qword [r12 + CERT.sig_alg], %2
    lea rax, [%3]
    mov [r12 + CERT.sig_desc], rax
    jmp .out
%%next:
%endmacro
    SIG_OID oid_rsa_sha256, SA_PKCS1, sha256_desc
    SIG_OID oid_rsa_sha384, SA_PKCS1, sha384_desc
    SIG_OID oid_rsa_sha512, SA_PKCS1, sha512_desc
    SIG_OID oid_ecdsa256, SA_ECDSA, sha256_desc
    SIG_OID oid_ecdsa384, SA_ECDSA, sha384_desc
    SIG_OID oid_ecdsa512, SA_ECDSA, sha512_desc
    lea rdi, [oid_rsa_pss]
    call is_oid
    jne .out
    ; RSASSA-PSS-params: [0] hash, [1] MGF1 with a hash, [2] salt length. The
    ; defaults mean SHA-1, which is not accepted.
    lea rdi, [rsp + DER_size]
    mov esi, DER_SEQUENCE
    lea rdx, [rsp + 2 * DER_size]
    call der_enter
    test rax, rax
    jnz .out
    lea rdi, [rsp + 2 * DER_size]
    mov esi, 0xa0
    lea rdx, [rsp + 3 * DER_size]
    call der_enter
    test rax, rax
    jnz .out
    lea rdi, [rsp + 3 * DER_size]
    mov esi, DER_SEQUENCE
    lea rdx, [rsp + 4 * DER_size]
    call der_enter
    test rax, rax
    jnz .out
    lea rdi, [rsp + 4 * DER_size]
    mov esi, DER_OID
    call der_expect
    test rax, rax
    jnz .out
    call hash_oid
    test rax, rax
    jz .out
    mov [r12 + CERT.sig_desc], rax
    lea rdi, [rsp + 2 * DER_size]
    mov esi, 0xa1
    lea rdx, [rsp + 3 * DER_size]
    call der_enter
    test rax, rax
    jnz .out
    lea rdi, [rsp + 3 * DER_size]
    mov esi, DER_SEQUENCE
    lea rdx, [rsp + 4 * DER_size]
    call der_enter
    test rax, rax
    jnz .out
    lea rdi, [rsp + 4 * DER_size]
    mov esi, DER_OID
    call der_expect
    test rax, rax
    jnz .out
    lea rdi, [oid_mgf1]
    call is_oid
    jne .out
    lea rdi, [rsp + 4 * DER_size]
    mov esi, DER_SEQUENCE
    lea rdx, [rsp + 3 * DER_size]
    call der_enter
    test rax, rax
    jnz .out
    lea rdi, [rsp + 3 * DER_size]
    mov esi, DER_OID
    call der_expect
    test rax, rax
    jnz .out
    call hash_oid
    cmp rax, [r12 + CERT.sig_desc]  ; one hash for both
    jne .out
    lea rdi, [rsp + 2 * DER_size]
    mov esi, 0xa2
    lea rdx, [rsp + 3 * DER_size]
    call der_enter
    test rax, rax
    jnz .out
    lea rdi, [rsp + 3 * DER_size]
    call der_uint
    test rax, rax
    jnz .out
    cmp rdx, 2
    ja .out
    xor eax, eax
.salt:
    test rdx, rdx
    jz .salted
    shl eax, 8
    mov al, [rsi]
    inc rsi
    dec rdx
    jmp .salt
.salted:
    mov [r12 + CERT.salt_len], rax
    mov qword [r12 + CERT.sig_alg], SA_PSS
.out:
    add rsp, 5 * DER_size + 8
    pop r12
    ret

; public_key(rbx = CERT, rsi = SubjectPublicKeyInfo content, rdx = length)
; -> 0 | -EBADMSG
public_key:
    sub rsp, 4 * DER_size + 8
    mov qword [rbx + CERT.key_type], KEY_OTHER
    mov rdi, rsp
    call der_init
    mov rdi, rsp
    mov esi, DER_SEQUENCE
    lea rdx, [rsp + DER_size]       ; the algorithm
    call der_enter
    test rax, rax
    jnz .bad
    mov rdi, rsp
    mov esi, DER_BITSTRING
    call der_expect
    test rax, rax
    jnz .bad
    cmp rdx, 2
    jb .bad
    cmp byte [rsi], 0
    jne .bad
    inc rsi
    dec rdx
    mov [rbx + CERT.key], rsi
    mov [rbx + CERT.key_len], rdx
    mov rdi, rsp
    call der_done
    test rax, rax
    jnz .bad
    lea rdi, [rsp + DER_size]
    mov esi, DER_OID
    call der_expect
    test rax, rax
    jnz .bad
    IF_OID oid_rsa, .rsa
    lea rdi, [oid_ec]
    call is_oid
    jne .ok
    lea rdi, [rsp + DER_size]
    mov esi, DER_OID
    call der_expect
    test rax, rax
    jnz .ok                         ; explicit curve parameters
    lea rdi, [oid_p256]
    call is_oid
    jne .not_p256
    mov qword [rbx + CERT.key_type], KEY_P256
    jmp .ok
.not_p256:
    lea rdi, [oid_p384]
    call is_oid
    jne .ok
    mov qword [rbx + CERT.key_type], KEY_P384
    jmp .ok
.rsa:                               ; SEQUENCE { n, e }
    mov rdi, rsp
    mov rsi, [rbx + CERT.key]
    mov rdx, [rbx + CERT.key_len]
    call der_init
    mov rdi, rsp
    mov esi, DER_SEQUENCE
    lea rdx, [rsp + DER_size]
    call der_enter
    test rax, rax
    jnz .bad
    lea rdi, [rsp + DER_size]
    call der_uint
    test rax, rax
    jnz .bad
    mov [rbx + CERT.key], rsi
    mov [rbx + CERT.key_len], rdx
    lea rdi, [rsp + DER_size]
    call der_uint
    test rax, rax
    jnz .bad
    mov [rbx + CERT.exp], rsi
    mov [rbx + CERT.exp_len], rdx
    lea rdi, [rsp + DER_size]
    call der_done
    test rax, rax
    jnz .bad
    mov qword [rbx + CERT.key_type], KEY_RSA
.ok:
    xor eax, eax
    jmp .out
.bad:
    mov rax, -EBADMSG
.out:
    add rsp, 4 * DER_size + 8
    ret

; -------------------------------------------------------------- extensions ----

; extension(rbx = CERT, rsi = value, rdx = length, rdi = OID content,
;           rcx = OID length, r8 = critical) -> 0 | -EBADMSG
extension:
    push r12
    push r13
    push r14
    push r15
    sub rsp, 3 * DER_size + 8
    mov r12, rsi                    ; value
    mov r13, rdx
    mov r14, rdi                    ; OID
    mov r15, rcx
    mov [rsp + 3 * DER_size], r8
    mov rdi, rsp
    call der_init

%macro EXT 2                        ; oid, label
    mov rsi, r14
    mov rdx, r15
    lea rdi, [%1]
    call is_oid
    je %2
%endmacro
    EXT oid_basic, .basic
    EXT oid_key_usage, .key_usage
    EXT oid_san, .san
    EXT oid_eku, .eku
    EXT oid_constraints, .constraints
    cmp qword [rsp + 3 * DER_size], 0
    je .ok
    lea r12, [harmless]
.harmless:
    mov rdi, [r12]
    test rdi, rdi
    jz .unknown
    mov rsi, r14
    mov rdx, r15
    call is_oid
    je .ok
    add r12, 8
    jmp .harmless
.unknown:
    or qword [rbx + CERT.flags], CF_CRITICAL
    jmp .ok

.basic:                             ; SEQUENCE { cA DEFAULT FALSE, pathLen? }
    mov rdi, rsp
    mov esi, DER_SEQUENCE
    lea rdx, [rsp + DER_size]
    call der_enter
    test rax, rax
    jnz .bad
    or qword [rbx + CERT.flags], CF_BC
    lea rdi, [rsp + DER_size]
    call der_peek
    cmp rax, DER_BOOLEAN
    jne .path_length
    lea rdi, [rsp + DER_size]
    mov esi, DER_BOOLEAN
    call der_expect
    test rax, rax
    jnz .bad
    cmp rdx, 1
    jne .bad
    cmp byte [rsi], 0
    je .path_length
    or qword [rbx + CERT.flags], CF_CA
.path_length:
    lea rdi, [rsp + DER_size]
    call der_peek
    cmp rax, DER_INTEGER
    jne .basic_end
    lea rdi, [rsp + DER_size]
    call der_uint
    test rax, rax
    jnz .bad
    xor eax, eax
    test rdx, rdx
    jz .set_length
    mov eax, CHAIN_MAX
    cmp rdx, 1
    jne .set_length
    movzx eax, byte [rsi]
.set_length:
    mov [rbx + CERT.path_len], rax
.basic_end:
    lea rdi, [rsp + DER_size]
    call der_done
    test rax, rax
    jnz .bad
    jmp .ok

.key_usage:
    mov rdi, rsp
    mov esi, DER_BITSTRING
    call der_expect
    test rax, rax
    jnz .bad
    cmp rdx, 2
    jb .bad
    movzx eax, byte [rsi + 1]
    mov [rbx + CERT.key_usage], rax
    or qword [rbx + CERT.flags], CF_KU
    jmp .ok

.san:
    mov rdi, rsp
    mov esi, DER_SEQUENCE
    call der_expect
    test rax, rax
    jnz .bad
    mov [rbx + CERT.san], rsi
    mov [rbx + CERT.san_len], rdx
    or qword [rbx + CERT.flags], CF_SAN
    ; every name has to be well formed
    lea rdi, [rsp + DER_size]
    call der_init
.san_next:
    lea rdi, [rsp + DER_size]
    call der_peek
    cmp rax, -1
    je .ok
    lea rdi, [rsp + DER_size]
    call der_next
    test rax, rax
    js .bad
    jmp .san_next

.eku:
    mov rdi, rsp
    mov esi, DER_SEQUENCE
    lea rdx, [rsp + DER_size]
    call der_enter
    test rax, rax
    jnz .bad
    or qword [rbx + CERT.flags], CF_EKU
.purpose:
    lea rdi, [rsp + DER_size]
    call der_peek
    cmp rax, -1
    je .ok
    lea rdi, [rsp + DER_size]
    mov esi, DER_OID
    call der_expect
    test rax, rax
    jnz .bad
    lea rdi, [oid_server]
    call is_oid
    je .server
    lea rdi, [oid_any_eku]
    call is_oid
    jne .purpose
.server:
    or qword [rbx + CERT.flags], CF_SERVER
    jmp .purpose

.constraints:
    mov rdi, rsp
    mov esi, DER_SEQUENCE
    call der_expect
    test rax, rax
    jnz .bad
    mov [rbx + CERT.nc], rsi
    mov [rbx + CERT.nc_len], rdx
.ok:
    xor eax, eax
    jmp .out
.bad:
    mov rax, -EBADMSG
.out:
    add rsp, 3 * DER_size + 8
    pop r15
    pop r14
    pop r13
    pop r12
    ret

; ------------------------------------------------------------- certificate ----

; x509_parse(cert, der, len) -> 0 | -EBADMSG
FUNC x509_parse
    push rbx
    push r12
    sub rsp, P_size + 8
    mov rbx, rdi
    mov [rsp + P.alg], rsi          ; scratch
    mov [rsp + P.alg_len], rdx
    xor eax, eax
    mov ecx, CERT_size / 8
    rep stosq
    mov rsi, [rsp + P.alg]
    mov rdx, [rsp + P.alg_len]
    mov [rbx + CERT.der], rsi
    mov [rbx + CERT.der_len], rdx
    mov qword [rbx + CERT.path_len], -1

    CUR rdi, 0
    call der_init
    ENTER 0, DER_SEQUENCE, 1        ; Certificate
    DONE 0

    ; tbsCertificate, signatureAlgorithm, signatureValue
    CUR rdi, 1
    CUR rdx, 2
    mov esi, DER_SEQUENCE
    call der_next
    cmp rax, DER_SEQUENCE
    jne .bad
    mov [rbx + CERT.tbs], rcx
    lea rax, [rsi + rdx]
    sub rax, rcx
    mov [rbx + CERT.tbs_len], rax
    mov [rsp + P.c2 + DER.p], rsi
    add rsi, rdx
    mov [rsp + P.c2 + DER.end], rsi

    CUR rdi, 1
    call der_next
    cmp rax, DER_SEQUENCE
    jne .bad
    mov [rsp + P.alg], rcx
    add rdx, rsi
    sub rdx, rcx
    mov [rsp + P.alg_len], rdx
    mov [rbx + CERT.sig], rcx       ; for signature_algorithm
    mov [rbx + CERT.sig_len], rdx
    call signature_algorithm

    EXPECT 1, DER_BITSTRING
    cmp rdx, 1
    jb .bad
    cmp byte [rsi], 0
    jne .bad
    inc rsi
    dec rdx
    mov [rbx + CERT.sig], rsi
    mov [rbx + CERT.sig_len], rdx
    DONE 1

    ; version [0], serialNumber, signature
    CUR rdi, 2
    call der_peek
    xor r12d, r12d                  ; version 1
    cmp rax, 0xa0
    jne .serial
    ENTER 2, 0xa0, 3
    CUR rdi, 3
    call der_uint
    test rax, rax
    jnz .bad
    test rdx, rdx
    jz .serial
    cmp rdx, 1
    jne .bad
    movzx r12d, byte [rsi]
    cmp r12d, 2
    ja .bad
.serial:
    EXPECT 2, DER_INTEGER
    CUR rdi, 2
    call der_next
    cmp rax, DER_SEQUENCE
    jne .bad
    lea rax, [rsi + rdx]
    sub rax, rcx
    mov rdi, rcx
    mov rsi, rax
    mov rdx, [rsp + P.alg]
    mov rcx, [rsp + P.alg_len]
    call mem_eq                     ; the two algorithm fields must agree
    test eax, eax
    jz .bad

    EXPECT 2, DER_SEQUENCE          ; issuer
    mov [rbx + CERT.issuer], rsi
    mov [rbx + CERT.issuer_len], rdx

    ENTER 2, DER_SEQUENCE, 3        ; validity
    CUR rdi, 3
    call der_next
    test rax, rax
    js .bad
    call parse_time
    jc .bad
    mov [rbx + CERT.not_before], rax
    CUR rdi, 3
    call der_next
    test rax, rax
    js .bad
    call parse_time
    jc .bad
    mov [rbx + CERT.not_after], rax
    DONE 3

    EXPECT 2, DER_SEQUENCE          ; subject
    mov [rbx + CERT.subject], rsi
    mov [rbx + CERT.subject_len], rdx

    EXPECT 2, DER_SEQUENCE          ; subjectPublicKeyInfo
    call public_key
    test rax, rax
    jnz .bad

.optional:                          ; [1] and [2] unique ids, [3] extensions
    CUR rdi, 2
    call der_peek
    cmp rax, -1
    je .done
    cmp rax, 0x81
    je .skip
    cmp rax, 0x82
    je .skip
    cmp rax, 0xa3
    jne .bad
    cmp r12d, 2                     ; only version 3 has extensions
    jne .bad
    ENTER 2, 0xa3, 3
    DONE 2
    ENTER 3, DER_SEQUENCE, 4
    DONE 3
.extension:
    CUR rdi, 4
    call der_peek
    cmp rax, -1
    je .done
    ENTER 4, DER_SEQUENCE, 5
    EXPECT 5, DER_OID
    mov [rsp + P.oid], rsi
    mov [rsp + P.oid_len], rdx
    mov qword [rsp + P.critical], 0
    CUR rdi, 5
    call der_peek
    cmp rax, DER_BOOLEAN
    jne .value
    EXPECT 5, DER_BOOLEAN
    cmp rdx, 1
    jne .bad
    movzx eax, byte [rsi]
    mov [rsp + P.critical], rax
.value:
    EXPECT 5, DER_OCTETSTRING
    mov rdi, [rsp + P.oid]
    mov rcx, [rsp + P.oid_len]
    mov r8, [rsp + P.critical]
    call extension
    test rax, rax
    jnz .bad
    DONE 5
    jmp .extension
.skip:
    CUR rdi, 2
    call der_next
    test rax, rax
    js .bad
    jmp .optional
.done:
    xor eax, eax
    jmp .out
.bad:
    mov rax, -EBADMSG
.out:
    add rsp, P_size + 8
    pop r12
    pop rbx
    ret

; -------------------------------------------------------------- signatures ----

struc V
    .sc     resb SIGCHECK_size
    .digest resb HASH_MAX_DIGEST
endstruc

; verify_with(rbx = signer CERT, r12 = descriptor, r13 = data, r14 = length,
;             r15 = SA_*, rsp + 8 = V with .sig, .sig_len and .salt_len set)
; -> 0 | -EBADMSG
verify_with:
    mov rdi, r12
    mov rsi, r13
    mov rdx, r14
    lea rcx, [rsp + 8 + V.digest]
    call hash_oneshot
    lea rax, [rsp + 8 + V.digest]
    mov [rsp + 8 + V.sc + SIGCHECK.hash], rax
    mov [rsp + 8 + V.sc + SIGCHECK.desc], r12
    mov rax, [rbx + CERT.key]
    mov [rsp + 8 + V.sc + SIGCHECK.key], rax
    mov rax, [rbx + CERT.key_len]
    mov [rsp + 8 + V.sc + SIGCHECK.key_len], rax
    mov rax, [rbx + CERT.exp]
    mov [rsp + 8 + V.sc + SIGCHECK.exp], rax
    mov rax, [rbx + CERT.exp_len]
    mov [rsp + 8 + V.sc + SIGCHECK.exp_len], rax
    mov rax, [rbx + CERT.key_type]
    cmp r15, SA_ECDSA
    je .ecdsa
    cmp rax, KEY_RSA
    jne .bad
    lea rdi, [rsp + 8 + V.sc]
    cmp r15, SA_PKCS1
    je rsa_pkcs1_verify
    cmp r15, SA_PSS
    je rsa_pss_verify
    jmp .bad
.ecdsa:
    lea rdi, [rsp + 8 + V.sc]
    cmp rax, KEY_P256
    je ecdsa_p256_verify
    cmp rax, KEY_P384
    je ecdsa_p384_verify
.bad:
    mov rax, -EBADMSG
    ret

; x509_check_issued(cert, issuer) -> 0 | -EBADMSG: the issuer's key signed cert
FUNC x509_check_issued
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, V_size
    mov rax, rdi                    ; the signed certificate
    mov rbx, rsi
    mov rcx, [rax + CERT.sig]
    mov [rsp + V.sc + SIGCHECK.sig], rcx
    mov rcx, [rax + CERT.sig_len]
    mov [rsp + V.sc + SIGCHECK.sig_len], rcx
    mov rcx, [rax + CERT.salt_len]
    mov [rsp + V.sc + SIGCHECK.salt_len], rcx
    mov r12, [rax + CERT.sig_desc]
    mov r13, [rax + CERT.tbs]
    mov r14, [rax + CERT.tbs_len]
    mov r15, [rax + CERT.sig_alg]
    cmp r15, SA_UNKNOWN
    je .bad
    call verify_with
    jmp .out
.bad:
    mov rax, -EBADMSG
.out:
    add rsp, V_size
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; x509_verify_scheme(cert, scheme, data, len, sig, sig_len) -> 0 | -EBADMSG
; A TLS 1.3 signature scheme, made with the certificate's key.
FUNC x509_verify_scheme
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, V_size
    mov rbx, rdi
    mov r13, rdx
    mov r14, rcx
    mov [rsp + V.sc + SIGCHECK.sig], r8
    mov [rsp + V.sc + SIGCHECK.sig_len], r9
    mov rax, [rbx + CERT.key_type]
%macro SCHEME 4                     ; code, kind, hash, key type (0 = RSA)
    cmp esi, %1
    jne %%next
    mov r15d, %2
    lea r12, [%3]
    mov ecx, [r12 + HASHDESC.digest]
    mov [rsp + V.sc + SIGCHECK.salt_len], rcx
%if %4 != 0
    cmp rax, %4                     ; TLS 1.3 ties each ECDSA code to a curve
    jne .bad
%endif
    jmp .check
%%next:
%endmacro
    SCHEME 0x0403, SA_ECDSA, sha256_desc, KEY_P256
    SCHEME 0x0503, SA_ECDSA, sha384_desc, KEY_P384
    SCHEME 0x0804, SA_PSS, sha256_desc, 0
    SCHEME 0x0805, SA_PSS, sha384_desc, 0
    SCHEME 0x0806, SA_PSS, sha512_desc, 0
    jmp .bad
.check:
    call verify_with
    jmp .out
.bad:
    mov rax, -EBADMSG
.out:
    add rsp, V_size
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
