; Checking WebAuthn registrations and sign-ins, in the order and with the
; outcomes of @simplewebauthn/server 14 as upstream calls it: user presence and
; user verification are required. Attestation formats: none, packed and
; fido-u2f; no trust anchors are configured, so certificate chains are not
; walked, as upstream does not either. Android, TPM and Apple attestations are
; refused (browsers strip them when none is asked for).

%include "macros.inc"
%include "structs.inc"
%include "crypto.inc"
%include "asn1.inc"
%include "x509.inc"
%include "cbor.inc"
%include "webauthn.inc"

extern arena_alloc, json_parse, json_get, mem_eq, mem_copy, b64_decode, b64_encode
extern hash_oneshot, sha1_desc, sha256_desc, sha384_desc, sha512_desc
extern cbor_decode, cbor_int_key, cbor_text_key
extern ecdsa_p256_verify, ecdsa_p384_verify, rsa_pkcs1_verify, rsa_pss_verify
extern ed25519_verify, x509_parse, time_now
extern der_init, der_next, der_expect, der_enter, der_peek, der_done

%define CB_ITEMS    256
%define RESPONSE_MAX 65536          ; any one base64url member, decoded

; authData flags
%define F_UP 0x01
%define F_UV 0x04
%define F_BE 0x08
%define F_BS 0x10
%define F_AT 0x40
%define F_ED 0x80

; a COSE key, taken apart
struc COSE
    .kty    resq 1
    .alg    resq 1
    .crv    resq 1
    .x      resq 2              ; EC and OKP; RSA: n
    .y      resq 2              ; EC; RSA: e
    .has    resq 1              ; bit 0 alg, 1 crv, 2 x/n, 3 y/e
endstruc
%define HAS_ALG 1
%define HAS_CRV 2
%define HAS_X   4
%define HAS_Y   8

section .rodata
LSTR k_id, "id"
LSTR k_raw_id, "rawId"
LSTR k_type, "type"
LSTR k_response, "response"
LSTR k_client, "clientDataJSON"
LSTR k_attestation, "attestationObject"
LSTR k_auth_data, "authenticatorData"
LSTR k_signature, "signature"
LSTR k_user_handle, "userHandle"
LSTR k_transports, "transports"
LSTR k_challenge, "challenge"
LSTR k_origin, "origin"
LSTR k_cross, "crossOrigin"
LSTR k_top, "topOrigin"
LSTR k_binding, "tokenBinding"
LSTR k_status, "status"
LSTR v_public_key, "public-key"
LSTR v_create, "webauthn.create"
LSTR v_get, "webauthn.get"
LSTR v_present, "present"
LSTR v_supported, "supported"
LSTR v_not_reg, "not-supported"
LSTR v_not_auth, "notSupported"
LSTR k_fmt, "fmt"
LSTR k_auth, "authData"
LSTR k_stmt, "attStmt"
LSTR k_sig, "sig"
LSTR k_alg, "alg"
LSTR k_x5c, "x5c"
LSTR f_none, "none"
LSTR f_packed, "packed"
LSTR f_u2f, "fido-u2f"
LSTR v_ou, "Authenticator Attestation"
oid_aaguid: db 0x2b,0x06,0x01,0x04,0x01,0x82,0xe5,0x1c,0x01,0x01,0x04
oid_aaguid_len equ $ - oid_aaguid

section .bss align=16
wa:         resq 1              ; the WA being checked
items:      resb CB_ITEMS * CB_size
key_items:  resb CB_ITEMS * CB_size
ext_items:  resb CB_ITEMS * CB_size
cert:       resb CERT_size
sigcheck:   resb SIGCHECK_size
cose:       resb COSE_size
att_cose:   resb COSE_size
digest:     resb 64
client_hash: resb 32
rp_hash:    resb 32
point:      resb 1 + 2 * 66
der:        resb DER_size * 4
client_raw: resq 2              ; clientDataJSON, decoded
client:     resq 1              ; its JSON
ad:         resq 2              ; authData
flags:      resq 1
counter:    resq 1
aaguid:     resq 1
cred_id:    resq 2
cred_key:   resq 2
base:       resq 2              ; a signature base being built

section .text

; alloc(rdi = size) -> pointer | 0
alloc:
    mov rax, [wa]
    mov rsi, rdi
    mov rdi, [rax + WA.arena]
    sub rsp, 8
    call arena_alloc
    add rsp, 8
    test rax, rax
    jns .out
    xor eax, eax
.out:
    ret

; member(rdi = object, rsi = name, rdx = len) -> rax = a string member's bytes
; | 0 when absent or not a string, rdx = length
string_member:
    sub rsp, 8
    call json_get
    add rsp, 8
    test rax, rax
    jz .none
    cmp qword [rax + JSON.type], J_STRING
    jne .none
    mov rdx, [rax + JSON.len]
    mov rax, [rax + JSON.ptr]
    ret
.none:
    xor eax, eax
    xor edx, edx
    ret

%macro STRING_OF 2                  ; object register or memory, key
    mov rdi, %1
    lea rsi, [%2]
    mov edx, %2_len
    call string_member
%endmacro

; same(rax = ptr | 0, rdx = len) against a literal or memory -> ZF clear if equal
%macro IS 2                         ; ptr, len
    mov rdi, rax
    mov rsi, rdx
    mov rdx, %1
    mov rcx, %2
    call equal
    test eax, eax
%endmacro

equal:
    xor eax, eax
    test rdi, rdi
    jz .out
    jmp mem_eq
.out:
    ret

; truthy(rdi = node | 0) -> 1 | 0, as JavaScript decides
truthy:
    xor eax, eax
    test rdi, rdi
    jz .out
    mov rcx, [rdi + JSON.type]
    cmp rcx, J_NULL
    je .out
    cmp rcx, J_FALSE
    je .out
    cmp rcx, J_STRING
    jne .number
    cmp qword [rdi + JSON.len], 0
    je .out
.yes:
    mov eax, 1
    ret
.number:
    cmp rcx, J_NUMBER
    jne .yes
    mov rcx, [rdi + JSON.ptr]       ; zero, however written
    mov rdx, [rdi + JSON.len]
.digit:
    test rdx, rdx
    jz .out
    movzx eax, byte [rcx]
    cmp al, 'e'
    je .zero
    cmp al, 'E'
    je .zero
    sub eax, '1'
    cmp eax, 8
    jbe .yes
    inc rcx
    dec rdx
    jmp .digit
.zero:
    xor eax, eax
.out:
    ret

; decode(rax = base64url | 0, rdx = len) -> rax = the bytes | 0, rdx = length
decode:
    push rbx
    push r12
    push r13
    test rax, rax
    jz .bad
    cmp rdx, RESPONSE_MAX
    ja .bad
    mov rbx, rax
    mov r12, rdx
    lea rdi, [rdx + 4]
    call alloc
    test rax, rax
    jz .bad
    mov r13, rax
    mov rdi, rax
    mov rsi, rbx
    mov rdx, r12
    call b64_decode
    test rax, rax
    js .bad
    mov rdx, rax
    mov rax, r13
    jmp .out
.bad:
    xor eax, eax
    xor edx, edx
.out:
    pop r13
    pop r12
    pop rbx
    ret

; is_base64(rax = ptr | 0, rdx = len) -> CF clear when a base64url string (or
; base64, as the library also takes)
is_base64:
    test rax, rax
    jz .bad
    xor ecx, ecx
    xor esi, esi                    ; padding seen
.char:
    cmp rcx, rdx
    jae .ok
    movzx edi, byte [rax + rcx]
    inc rcx
    cmp edi, '='
    jne .not_pad
    inc esi
    cmp esi, 2
    ja .bad
    jmp .char
.not_pad:
    test esi, esi
    jnz .bad
    cmp edi, '-'
    je .char
    cmp edi, '_'
    je .char
    cmp edi, '+'
    je .char
    cmp edi, '/'
    je .char
    mov r8d, edi
    sub r8d, '0'
    cmp r8d, 9
    jbe .char
    or edi, 32
    sub edi, 'a'
    cmp edi, 25
    jbe .char
.bad:
    stc
    ret
.ok:
    clc
    ret

; ------------------------------------------------------ the common checks ----

; check_credential() -> rax = response.response | 0: id, rawId and type
check_credential:
    push rbx
    push r12
    push r13
    mov rax, [wa]
    mov rbx, [rax + WA.response]
    STRING_OF rbx, k_id
    test rax, rax
    jz .bad
    test rdx, rdx
    jz .bad
    mov r12, rax
    mov r13, rdx
    STRING_OF rbx, k_raw_id
    IS r12, r13
    jz .bad
    STRING_OF rbx, k_type
    lea r8, [v_public_key]
    IS r8, v_public_key_len
    jz .bad
    mov rdi, rbx
    lea rsi, [k_response]
    mov edx, k_response_len
    call json_get
    test rax, rax
    jz .bad
    cmp qword [rax + JSON.type], J_OBJECT
    je .out
.bad:
    xor eax, eax
.out:
    pop r13
    pop r12
    pop rbx
    ret

; check_client(rdi = response.response, rsi = expected type, rdx = its length,
; rcx = the last tokenBinding status, r8 = its length) -> 1 | 0
check_client:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    mov r14, rcx
    mov r15, r8
    STRING_OF rbx, k_client
    call decode
    test rax, rax
    jz .bad
    mov [client_raw], rax
    mov [client_raw + 8], rdx
    mov rsi, rax
    mov rax, [wa]
    mov rdi, [rax + WA.arena]
    call json_parse
    test rax, rax
    js .bad
    mov [client], rax
    mov rbx, rax
    cmp qword [rbx + JSON.type], J_OBJECT
    jne .bad
    STRING_OF rbx, k_type
    IS r12, r13
    jz .bad
    STRING_OF rbx, k_challenge
    mov r8, [wa]
    IS [r8 + WA.challenge], [r8 + WA.challenge + 8]
    jz .bad
    ; a top origin is never expected, whether crossOrigin says so or not
    mov rdi, rbx
    lea rsi, [k_top]
    mov edx, k_top_len
    call json_get
    mov rdi, rax
    call truthy
    test eax, eax
    jnz .bad
    STRING_OF rbx, k_origin
    mov r8, [wa]
    IS [r8 + WA.origin], [r8 + WA.origin + 8]
    jz .bad
    mov rdi, rbx
    lea rsi, [k_binding]
    mov edx, k_binding_len
    call json_get
    mov r12, rax
    mov rdi, rax
    call truthy
    test eax, eax
    jz .good
    cmp qword [r12 + JSON.type], J_OBJECT
    jne .bad
    STRING_OF r12, k_status
    test rax, rax
    jz .bad
    mov r12, rax
    mov r13, rdx
    lea r8, [v_present]
    IS r8, v_present_len
    jnz .good
    mov rax, r12
    mov rdx, r13
    lea r8, [v_supported]
    IS r8, v_supported_len
    jnz .good
    mov rax, r12
    mov rdx, r13
    IS r14, r15
    jz .bad
.good:
    lea rdi, [sha256_desc]
    mov rsi, [client_raw]
    mov rdx, [client_raw + 8]
    lea rcx, [client_hash]
    call hash_oneshot
    mov eax, 1
    jmp .out
.bad:
    xor eax, eax
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; parse_auth_data(rdi = data, rsi = len) -> 1 | 0: flags, counter and, when
; present, the credential, and the RP id checked
parse_auth_data:
    push rbx
    push r12
    push r13
    mov [ad], rdi
    mov [ad + 8], rsi
    xor eax, eax
    mov [aaguid], rax
    mov [cred_id], rax
    mov [cred_id + 8], rax
    mov [cred_key], rax
    mov [cred_key + 8], rax
    cmp rsi, 37
    jb .bad
    mov rbx, rdi
    lea r12, [rdi + rsi]            ; the end
    movzx eax, byte [rbx + 32]
    mov [flags], rax
    mov eax, [rbx + 33]
    bswap eax
    mov [counter], rax
    add rbx, 37
    test qword [flags], F_AT
    jz .extensions
    mov rax, r12
    sub rax, rbx
    cmp rax, 18
    jb .bad
    mov [aaguid], rbx
    movzx eax, word [rbx + 16]
    rol ax, 8
    add rbx, 18
    mov rcx, r12
    sub rcx, rbx
    cmp rax, rcx
    ja .bad
    mov [cred_id], rbx
    mov [cred_id + 8], rax
    add rbx, rax
    mov rdi, rbx
    mov rsi, r12
    sub rsi, rbx
    lea rdx, [key_items]
    mov ecx, CB_ITEMS
    call cbor_decode
    test rax, rax
    jz .bad
    mov [cred_key], rbx
    mov [cred_key + 8], rdx
    add rbx, rdx
.extensions:
    test qword [flags], F_ED
    jz .end
    mov rdi, rbx
    mov rsi, r12
    sub rsi, rbx
    lea rdx, [ext_items]
    mov ecx, CB_ITEMS
    call cbor_decode
    test rax, rax
    jz .bad
    add rbx, rdx
.end:
    cmp rbx, r12
    jne .bad
    mov r13, [wa]
    cmp qword [r13 + WA.rpid + 8], 0
    je .good
    lea rdi, [sha256_desc]
    mov rsi, [r13 + WA.rpid]
    mov rdx, [r13 + WA.rpid + 8]
    lea rcx, [rp_hash]
    call hash_oneshot
    mov rdi, [ad]
    mov esi, 32
    lea rdx, [rp_hash]
    mov ecx, 32
    call mem_eq
    test eax, eax
    jz .bad
.good:
    test qword [flags], F_UP
    jz .bad
    test qword [flags], F_UV
    jz .bad
    mov eax, 1
    jmp .out
.bad:
    xor eax, eax
.out:
    pop r13
    pop r12
    pop rbx
    ret

; backup_flags() -> 1 | 0: backed up without being able to is impossible
backup_flags:
    mov rax, [wa]
    xor ecx, ecx
    xor edx, edx
    test qword [flags], F_BE
    setnz cl
    test qword [flags], F_BS
    setnz dl
    mov [rax + WA.multi], rcx
    mov [rax + WA.backed], rdx
    mov eax, 1
    cmp ecx, edx
    jae .out
    xor eax, eax
.out:
    ret

; ------------------------------------------------------------------- keys ----

; key_bytes(rdi = map, rsi = label) -> rax = the bytes | 0, rdx = length
key_bytes:
    sub rsp, 8
    call cbor_int_key
    add rsp, 8
    test rax, rax
    jz .none
    cmp qword [rax + CB.type], CB_BYTES
    jne .none
    mov rdx, [rax + CB.val]
    mov rax, [rax + CB.ptr]
    ret
.none:
    xor eax, eax
    xor edx, edx
    ret

; load_cose(rdi = map item, rsi = COSE) -> 1 | 0 when it is not a map
load_cose:
    push rbx
    push r12
    push r13
    mov rbx, rdi
    mov r12, rsi
    mov rdi, rsi
    mov ecx, COSE_size / 8
    xor eax, eax
    rep stosq
    test rbx, rbx
    jz .bad
    cmp qword [rbx + CB.type], CB_MAP
    jne .bad
%macro NUMBER 3                     ; label, field, has-bit
    mov rdi, rbx
    mov rsi, %1
    call cbor_int_key
    test rax, rax
    jz %%none
    cmp qword [rax + CB.type], CB_INT
    jne %%none
    mov rax, [rax + CB.val]
    mov [r12 + %2], rax
    or qword [r12 + COSE.has], %3
%%none:
%endmacro
    NUMBER 1, COSE.kty, 0
    NUMBER 3, COSE.alg, HAS_ALG
    cmp qword [r12 + COSE.kty], 3
    je .rsa
    NUMBER -1, COSE.crv, HAS_CRV
    mov r13, -2
    jmp .x
.rsa:
    mov r13, -1
.x:
    mov rdi, rbx
    mov rsi, r13
    call key_bytes
    test rax, rax
    jz .second
    mov [r12 + COSE.x], rax
    mov [r12 + COSE.x + 8], rdx
    or qword [r12 + COSE.has], HAS_X
.second:
    mov rsi, -3
    cmp qword [r12 + COSE.kty], 3
    jne .y
    mov rsi, -2
.y:
    mov rdi, rbx
    call key_bytes
    test rax, rax
    jz .good
    mov [r12 + COSE.y], rax
    mov [r12 + COSE.y + 8], rdx
    or qword [r12 + COSE.has], HAS_Y
.good:
    mov eax, 1
    jmp .out
.bad:
    xor eax, eax
.out:
    pop r13
    pop r12
    pop rbx
    ret

; hash_of(rdi = COSE algorithm) -> rax = its hash | 0
hash_of:
    lea rax, [sha256_desc]
    cmp rdi, -7
    je .out
    cmp rdi, -37
    je .out
    cmp rdi, -257
    je .out
    cmp rdi, -47
    je .out
    lea rax, [sha384_desc]
    cmp rdi, -35
    je .out
    cmp rdi, -38
    je .out
    cmp rdi, -258
    je .out
    lea rax, [sha512_desc]
    cmp rdi, -36
    je .out
    cmp rdi, -39
    je .out
    cmp rdi, -259
    je .out
    cmp rdi, -8
    je .out
    lea rax, [sha1_desc]
    cmp rdi, -65535
    je .out
    xor eax, eax
.out:
    ret

; integer(rsi = bytes, rdx = len, rdi = component length) -> CF set unless the
; INTEGER's bytes fit a component as the library normalises them
integer:
    cmp rdx, rdi
    jbe .ok
    lea rax, [rdi + 1]
    cmp rdx, rax
    jne .bad
    cmp byte [rsi], 0
    jne .bad
    test byte [rsi + 1], 0x80
    jz .bad
.ok:
    clc
    ret
.bad:
    stc
    ret

; ec_signature(rdi = bytes, rsi = len, rdx = component length) -> 1 | 0: a
; SEQUENCE of two INTEGERs of fitting lengths
ec_signature:
    push rbx
    push r12
    push r13
    mov r13, rdx
    mov rbx, rdi
    mov r12, rsi
    lea rdi, [der]
    mov rsi, rbx
    mov rdx, r12
    call der_init
    lea rdi, [der]
    mov esi, DER_SEQUENCE
    lea rdx, [der + DER_size]
    call der_enter
    test rax, rax
    jnz .bad
    mov r12d, 2
.one:
    lea rdi, [der + DER_size]
    mov esi, DER_INTEGER
    call der_expect
    test rax, rax
    jnz .bad
    mov rdi, r13
    call integer
    jc .bad
    dec r12d
    jnz .one
    mov eax, 1
    jmp .out
.bad:
    xor eax, eax
.out:
    pop r13
    pop r12
    pop rbx
    ret

; verify_signature(rdi = COSE, rsi = algorithm to hash with, rdx = data,
; rcx = its length, r8 = signature, r9 = its length) -> WA_*
verify_signature:
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    sub rsp, 8
    mov rbx, rdi                    ; the key
    mov rbp, rsi                    ; hash algorithm
    mov r12, rdx                    ; data
    mov r13, rcx
    mov r14, r8                     ; signature
    mov r15, r9
    mov rax, [rbx + COSE.kty]
    cmp rax, 1
    je .okp
    cmp rax, 2
    je .ec
    cmp rax, 3
    je .rsa
    jmp .error

.ec:
    test qword [rbx + COSE.has], HAS_CRV
    jz .error
    mov rax, [rbx + COSE.crv]
    mov edx, 32
    cmp rax, 1
    je .known
    mov edx, 48
    cmp rax, 2
    je .known
    jmp .error                      ; P-521 and the others are not supported
.known:
    push rdx
    push rdx
    mov rdi, r14
    mov rsi, r15
    call ec_signature
    pop rdx
    pop rdx
    test eax, eax
    jz .error
    mov rax, [rbx + COSE.has]
    and eax, HAS_ALG | HAS_X | HAS_Y
    cmp eax, HAS_ALG | HAS_X | HAS_Y
    jne .error
    cmp [rbx + COSE.x + 8], rdx
    jne .error
    cmp [rbx + COSE.y + 8], rdx
    jne .error
    mov byte [point], 4
    push rdx
    push rdx
    lea rdi, [point + 1]
    mov rsi, [rbx + COSE.x]
    call mem_copy
    mov rdi, rax
    mov rsi, [rbx + COSE.y]
    mov rdx, [rbx + COSE.y + 8]
    call mem_copy
    pop rdx
    pop rdx
    lea rax, [point]
    mov [sigcheck + SIGCHECK.key], rax
    lea rax, [2 * rdx + 1]
    mov [sigcheck + SIGCHECK.key_len], rax
    mov rbx, rdx                    ; the component length
    call .digest
    jc .error
    lea rdi, [sigcheck]
    cmp rbx, 48
    je .p384
    call ecdsa_p256_verify
    jmp .result
.p384:
    call ecdsa_p384_verify
    jmp .result

.rsa:
    mov rax, [rbx + COSE.has]
    and eax, HAS_ALG | HAS_X | HAS_Y
    cmp eax, HAS_ALG | HAS_X | HAS_Y
    jne .error
    mov rax, [rbx + COSE.alg]
    cmp rax, -257                   ; which padding: the key's algorithm
    je .padded
    cmp rax, -258
    je .padded
    cmp rax, -259
    je .padded
    cmp rax, -65535
    je .padded
    cmp rax, -37
    je .padded
    cmp rax, -38
    je .padded
    cmp rax, -39
    jne .error
.padded:
    mov rax, [rbx + COSE.x]
    mov [sigcheck + SIGCHECK.key], rax
    mov rax, [rbx + COSE.x + 8]
    mov [sigcheck + SIGCHECK.key_len], rax
    mov rax, [rbx + COSE.y]
    mov [sigcheck + SIGCHECK.exp], rax
    mov rax, [rbx + COSE.y + 8]
    mov [sigcheck + SIGCHECK.exp_len], rax
    mov rbx, [rbx + COSE.alg]
    call .digest
    jc .error
    mov rax, [sigcheck + SIGCHECK.desc]
    mov rax, [rax + HASHDESC.digest]
    mov [sigcheck + SIGCHECK.salt_len], rax
    lea rdi, [sigcheck]
    cmp rbx, -39
    jl .pkcs1                       ; -257 and below
    call rsa_pss_verify
    jmp .result
.pkcs1:
    call rsa_pkcs1_verify
    jmp .result

.okp:
    mov rax, [rbx + COSE.has]
    and eax, HAS_ALG | HAS_CRV | HAS_X
    cmp eax, HAS_ALG | HAS_CRV | HAS_X
    jne .error
    mov rdi, [rbx + COSE.alg]
    call hash_of                    ; only to know the algorithm at all
    test rax, rax
    jz .error
    cmp qword [rbx + COSE.crv], 6
    jne .error
    cmp qword [rbx + COSE.x + 8], 32
    jne .error
    cmp r15, 64
    jne .refused
    mov rdi, [rbx + COSE.x]
    mov rsi, r14
    mov rdx, r12
    mov rcx, r13
    call ed25519_verify
    jmp .result

; .digest: hash the data with rbp's hash into `sigcheck`; CF on an unknown one
.digest:
    mov rdi, rbp
    call hash_of
    test rax, rax
    jz .unknown
    mov [sigcheck + SIGCHECK.desc], rax
    lea rcx, [digest]
    mov [sigcheck + SIGCHECK.hash], rcx
    mov [sigcheck + SIGCHECK.sig], r14
    mov [sigcheck + SIGCHECK.sig_len], r15
    mov rdi, rax
    mov rsi, r12
    mov rdx, r13
    sub rsp, 8
    call hash_oneshot
    add rsp, 8
    clc
    ret
.unknown:
    stc
    ret

.result:
    test rax, rax
    jnz .refused
    mov eax, WA_OK
    jmp .out
.refused:
    mov eax, WA_REFUSED
    jmp .out
.error:
    mov rax, WA_ERROR
.out:
    add rsp, 8
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

; ------------------------------------------------------------ certificates ----

; cert_key() -> 1 | 0: the certificate's key as a COSE key in att_cose
cert_key:
    lea rdi, [att_cose]
    mov ecx, COSE_size / 8
    xor eax, eax
    rep stosq
    mov rax, [cert + CERT.key_type]
    cmp rax, KEY_RSA
    je .rsa
    mov ecx, 32
    mov rdx, -7
    mov r8d, 1
    cmp rax, KEY_P256
    je .ec
    mov ecx, 48
    mov rdx, -35
    mov r8d, 2
    cmp rax, KEY_P384
    jne .bad
.ec:
    lea rax, [2 * rcx + 1]
    cmp [cert + CERT.key_len], rax
    jne .bad
    mov rax, [cert + CERT.key]
    cmp byte [rax], 4
    jne .bad
    inc rax
    mov qword [att_cose + COSE.kty], 2
    mov [att_cose + COSE.alg], rdx
    mov [att_cose + COSE.crv], r8
    mov [att_cose + COSE.x], rax
    mov [att_cose + COSE.x + 8], rcx
    add rax, rcx
    mov [att_cose + COSE.y], rax
    mov [att_cose + COSE.y + 8], rcx
    mov qword [att_cose + COSE.has], HAS_ALG | HAS_CRV | HAS_X | HAS_Y
    mov eax, 1
    ret
.rsa:
    mov qword [att_cose + COSE.kty], 3
    mov qword [att_cose + COSE.alg], -257
    mov rax, [cert + CERT.key]
    mov [att_cose + COSE.x], rax
    mov rax, [cert + CERT.key_len]
    mov [att_cose + COSE.x + 8], rax
    mov rax, [cert + CERT.exp]
    mov [att_cose + COSE.y], rax
    mov rax, [cert + CERT.exp_len]
    mov [att_cose + COSE.y + 8], rax
    mov qword [att_cose + COSE.has], HAS_ALG | HAS_X | HAS_Y
    mov eax, 1
    ret
.bad:
    xor eax, eax
    ret

; name_walk(rdi = a Name's content, rsi = its length) -> rax = which of C, O,
; OU and CN (bits 0 to 3) are as a packed attestation certificate must have
; them | -1 when it is not a sequence of sets of (type, value)
name_walk:
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 3 * DER_size           ; the name, one RDN, one attribute
    xor r12d, r12d
    mov rdx, rsi
    mov rsi, rdi
    mov rdi, rsp
    call der_init
.rdn:
    mov rdi, rsp
    call der_peek
    cmp rax, -1
    je .done
    mov rdi, rsp
    mov esi, DER_SET
    lea rdx, [rsp + DER_size]
    call der_enter
    test rax, rax
    jnz .bad
.attribute:
    lea rdi, [rsp + DER_size]
    call der_peek
    cmp rax, -1
    je .rdn
    lea rdi, [rsp + DER_size]
    mov esi, DER_SEQUENCE
    lea rdx, [rsp + 2 * DER_size]
    call der_enter
    test rax, rax
    jnz .bad
    lea rdi, [rsp + 2 * DER_size]
    mov esi, DER_OID
    call der_expect
    test rax, rax
    jnz .bad
    xor ebx, ebx
    cmp rdx, 3
    jne .value
    cmp word [rsi], 0x0455          ; 2.5.4.x
    jne .value
    movzx ebx, byte [rsi + 2]
.value:
    lea rdi, [rsp + 2 * DER_size]
    call der_next
    test rax, rax
    jle .bad                        ; tag 0 is reserved
    test rax, 0x20                  ; a string is not constructed
    jnz .bad
    mov r13, rsi                    ; the value
    mov r14, rdx
    lea rdi, [rsp + 2 * DER_size]
    call der_done
    test rax, rax
    jnz .bad
    cmp ebx, 6
    je .c
    cmp ebx, 10
    je .o
    cmp ebx, 11
    je .ou
    cmp ebx, 3
    jne .attribute
    and r12d, ~8
    test r14, r14
    jz .attribute
    or r12d, 8
    jmp .attribute
.c:
    and r12d, ~1
    cmp r14, 2
    jne .attribute
    or r12d, 1
    jmp .attribute
.o:
    and r12d, ~2
    test r14, r14
    jz .attribute
    or r12d, 2
    jmp .attribute
.ou:
    and r12d, ~4
    mov rdi, r13
    mov rsi, r14
    lea rdx, [v_ou]
    mov ecx, v_ou_len
    call mem_eq
    test eax, eax
    jz .attribute
    or r12d, 4
    jmp .attribute
.done:
    mov rax, r12
    jmp .out
.bad:
    mov rax, -1
.out:
    add rsp, 3 * DER_size
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; subject_ok() -> 1 | 0: C, O, OU and CN as a packed attestation certificate
; must have them
subject_ok:
    sub rsp, 8
    mov rdi, [cert + CERT.subject]
    mov rsi, [cert + CERT.subject_len]
    call name_walk
    add rsp, 8
    cmp rax, 15
    sete al
    movzx eax, al
    ret

; version_and_aaguid() -> 1 | 0: a version 3 certificate whose AAGUID
; extension, when there is one, names this authenticator
version_and_aaguid:
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 6 * DER_size
%define D(n) rsp + (n) * DER_size
    mov rdi, rsp
    mov rsi, [cert + CERT.tbs]
    mov rdx, [cert + CERT.tbs_len]
    call der_init
%macro INTO 3                       ; from, tag, into
    lea rdi, [D(%1)]
    mov esi, %2
    lea rdx, [D(%3)]
    call der_enter
    test rax, rax
    jnz .bad
%endmacro
    INTO 0, DER_SEQUENCE, 1
    INTO 1, 0xa0, 2                 ; [0] version
    lea rdi, [D(2)]
    mov esi, DER_INTEGER
    call der_expect
    test rax, rax
    jnz .bad
    cmp rdx, 1
    jne .bad
    cmp byte [rsi], 2
    jne .bad
.field:
    lea rdi, [D(1)]
    call der_peek
    cmp rax, -1
    je .good                        ; no extensions at all
    cmp rax, 0xa3
    je .extensions
    lea rdi, [D(1)]
    call der_next
    test rax, rax
    js .bad
    jmp .field
.extensions:
    INTO 1, 0xa3, 2
    INTO 2, DER_SEQUENCE, 3
.extension:
    lea rdi, [D(3)]
    call der_peek
    cmp rax, -1
    je .good
    INTO 3, DER_SEQUENCE, 4
    lea rdi, [D(4)]
    mov esi, DER_OID
    call der_expect
    test rax, rax
    jnz .bad
    mov rdi, rsi
    mov rsi, rdx
    lea rdx, [oid_aaguid]
    mov ecx, oid_aaguid_len
    call mem_eq
    test eax, eax
    jz .extension
    lea rdi, [D(4)]
    call der_peek
    cmp rax, DER_BOOLEAN
    jne .value
    lea rdi, [D(4)]
    call der_next
    test rax, rax
    js .bad
.value:
    INTO 4, DER_OCTETSTRING, 5
    lea rdi, [D(5)]
    mov esi, DER_OCTETSTRING
    call der_expect
    test rax, rax
    jnz .bad
    cmp rdx, 16
    jne .bad
    mov rdi, rsi
    mov esi, 16
    mov rdx, [aaguid]
    mov ecx, 16
    call mem_eq
    test eax, eax
    jz .bad
    jmp .extension
.good:
    mov eax, 1
    jmp .out
.bad:
    xor eax, eax
.out:
    add rsp, 6 * DER_size
%undef D
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; first_cert(rdi = x5c item) -> 1 with `cert` parsed and att_cose filled | 0
first_cert:
    test rdi, rdi
    jz .bad
    cmp qword [rdi + CB.type], CB_ARRAY
    jne .bad
    mov rdi, [rdi + CB.child]
    test rdi, rdi
    jz .bad
    cmp qword [rdi + CB.type], CB_BYTES
    jne .bad
    mov rsi, [rdi + CB.ptr]
    mov rdx, [rdi + CB.val]
    lea rdi, [cert]
    sub rsp, 8
    call x509_parse
    add rsp, 8
    test rax, rax
    jnz .bad
    sub rsp, 8
    mov rdi, [cert + CERT.issuer]
    mov rsi, [cert + CERT.issuer_len]
    call name_walk
    test rax, rax
    js .bad_name
    mov rdi, [cert + CERT.subject]
    mov rsi, [cert + CERT.subject_len]
    call name_walk
    test rax, rax
    js .bad_name
    add rsp, 8
    jmp cert_key
.bad_name:
    add rsp, 8
.bad:
    xor eax, eax
    ret

; ------------------------------------------------------------ attestation ----

; concatenate(rdi.. ) helpers for signature bases
; append(rsi = bytes, rdx = len): to `base`, which has room
append:
    mov rdi, [base]
    add rdi, [base + 8]
    add [base + 8], rdx
    jmp mem_copy

; attest_packed(rdi = attStmt) -> WA_*
attest_packed:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov rbx, rdi
    lea rsi, [k_sig]
    mov edx, k_sig_len
    call cbor_text_key
    test rax, rax
    jz .error
    cmp qword [rax + CB.type], CB_BYTES
    jne .error
    mov r12, [rax + CB.ptr]         ; the signature
    mov r13, [rax + CB.val]
    mov rdi, rbx
    lea rsi, [k_alg]
    mov edx, k_alg_len
    call cbor_text_key
    test rax, rax
    jz .error
    cmp qword [rax + CB.type], CB_INT
    jne .error
    mov r14, [rax + CB.val]
    mov rdi, r14
    call hash_of                    ; an algorithm COSE knows
    test rax, rax
    jz .error

    ; authData || SHA-256(clientDataJSON)
    mov rdi, [ad + 8]
    add rdi, 32
    call alloc
    test rax, rax
    jz .error
    mov [base], rax
    mov qword [base + 8], 0
    mov rsi, [ad]
    mov rdx, [ad + 8]
    call append
    lea rsi, [client_hash]
    mov edx, 32
    call append

    mov rdi, rbx
    lea rsi, [k_x5c]
    mov edx, k_x5c_len
    call cbor_text_key
    test rax, rax
    jz .self
    mov r15, rax
    mov rdi, rax
    call first_cert
    test eax, eax
    jz .error
    call subject_ok
    test eax, eax
    jz .error
    test qword [cert + CERT.flags], CF_CA
    jnz .error
    call version_and_aaguid
    test eax, eax
    jz .error
    call time_now
    cmp rax, [cert + CERT.not_before]
    jl .error
    cmp rax, [cert + CERT.not_after]
    jg .error
    lea rdi, [att_cose]
    jmp .verify
.self:
    cmp r14, [cose + COSE.alg]
    jne .error
    lea rdi, [cose]
.verify:
    mov rsi, r14
    mov rdx, [base]
    mov rcx, [base + 8]
    mov r8, r12
    mov r9, r13
    call verify_signature
    jmp .out
.error:
    mov rax, WA_ERROR
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; attest_u2f(rdi = attStmt) -> WA_*
attest_u2f:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov rbx, rdi
    lea rsi, [k_x5c]
    mov edx, k_x5c_len
    call cbor_text_key
    test rax, rax
    jz .error
    mov r15, rax
    mov rdi, rbx
    lea rsi, [k_sig]
    mov edx, k_sig_len
    call cbor_text_key
    test rax, rax
    jz .error
    cmp qword [rax + CB.type], CB_BYTES
    jne .error
    mov r12, [rax + CB.ptr]
    mov r13, [rax + CB.val]
    mov rax, [aaguid]
    mov rcx, [rax]
    or rcx, [rax + 8]
    jnz .error
    ; 00 || rpIdHash || clientDataHash || credential id || 04 x y
    test qword [cose + COSE.has], HAS_X
    jz .error
    mov rax, [cose + COSE.x + 8]
    add rax, [cose + COSE.y + 8]
    add rax, [cred_id + 8]
    lea rdi, [rax + 72]
    call alloc
    test rax, rax
    jz .error
    mov [base], rax
    mov byte [rax], 0
    mov qword [base + 8], 1
    mov rsi, [ad]
    mov edx, 32
    call append
    lea rsi, [client_hash]
    mov edx, 32
    call append
    mov rsi, [cred_id]
    mov rdx, [cred_id + 8]
    call append
    mov rdi, [base]
    add rdi, [base + 8]
    mov byte [rdi], 4
    inc qword [base + 8]
    mov rsi, [cose + COSE.x]
    mov rdx, [cose + COSE.x + 8]
    call append
    test qword [cose + COSE.has], HAS_Y
    jz .built
    mov rsi, [cose + COSE.y]
    mov rdx, [cose + COSE.y + 8]
    call append
.built:
    mov rdi, r15
    call first_cert
    test eax, eax
    jz .error
    lea rdi, [att_cose]
    mov rsi, -7
    mov rdx, [base]
    mov rcx, [base + 8]
    mov r8, r12
    mov r9, r13
    call verify_signature
    jmp .out
.error:
    mov rax, WA_ERROR
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; ------------------------------------------------------------- ceremonies ----

; wa_register(wa) -> WA_*
FUNC wa_register
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov [wa], rdi
    call check_credential
    test rax, rax
    jz .error
    mov rbx, rax                    ; response.response
    mov rdi, rax
    lea rsi, [v_create]
    mov edx, v_create_len
    lea rcx, [v_not_reg]
    mov r8d, v_not_reg_len
    call check_client
    test eax, eax
    jz .error

    STRING_OF rbx, k_attestation
    call decode
    test rax, rax
    jz .error
    mov rdi, rax
    mov rsi, rdx
    lea rdx, [items]
    mov ecx, CB_ITEMS
    call cbor_decode
    test rax, rax
    jz .error
    cmp qword [rax + CB.type], CB_MAP
    jne .error
    mov r12, rax                    ; the attestation object
    mov rdi, rax
    lea rsi, [k_auth]
    mov edx, k_auth_len
    call cbor_text_key
    test rax, rax
    jz .error
    cmp qword [rax + CB.type], CB_BYTES
    jne .error
    mov rdi, [rax + CB.ptr]
    mov rsi, [rax + CB.val]
    call parse_auth_data
    test eax, eax
    jz .error
    cmp qword [cred_id + 8], 0
    je .error
    cmp qword [cred_key], 0
    je .error
    lea rdi, [key_items]
    lea rsi, [cose]
    call load_cose
    test eax, eax
    jz .error
    test qword [cose + COSE.has], HAS_ALG
    jz .error
    mov rax, [cose + COSE.alg]
    cmp rax, -7
    je .supported
    cmp rax, -8
    je .supported
    cmp rax, -35
    je .supported
    cmp rax, -257
    jne .error
.supported:
    mov rdi, r12
    lea rsi, [k_stmt]
    mov edx, k_stmt_len
    call cbor_text_key
    test rax, rax
    jz .error
    cmp qword [rax + CB.type], CB_MAP
    jne .error
    mov r13, rax                    ; attStmt
    mov rdi, r12
    lea rsi, [k_fmt]
    mov edx, k_fmt_len
    call cbor_text_key
    test rax, rax
    jz .error
    cmp qword [rax + CB.type], CB_TEXT
    jne .error
    mov r14, [rax + CB.ptr]
    mov r15, [rax + CB.val]
%macro FORMAT 2
    mov rdi, r14
    mov rsi, r15
    lea rdx, [%1]
    mov ecx, %1_len
    call mem_eq
    test eax, eax
    jnz %2
%endmacro
    FORMAT f_none, .none
    FORMAT f_packed, .packed
    FORMAT f_u2f, .u2f
    jmp .error
.none:
    cmp qword [r13 + CB.val], 0
    jne .error
    jmp .attested
.packed:
    mov rdi, r13
    call attest_packed
    jmp .checked
.u2f:
    mov rdi, r13
    call attest_u2f
.checked:
    cmp rax, WA_OK
    jne .out
.attested:
    call backup_flags
    test eax, eax
    jz .error

    ; what is stored
    mov r12, [wa]
    mov rax, [cred_key]
    mov [r12 + WA.pubkey], rax
    mov rax, [cred_key + 8]
    mov [r12 + WA.pubkey + 8], rax
    mov rax, [counter]
    mov [r12 + WA.new_counter], rax
    mov rax, [cred_id + 8]
    lea rdi, [rax + rax + 8]
    call alloc
    test rax, rax
    jz .error
    mov [r12 + WA.id], rax
    mov rdi, rax
    mov rsi, [cred_id]
    mov rdx, [cred_id + 8]
    mov ecx, B64_URL | B64_NOPAD
    call b64_encode
    mov [r12 + WA.id + 8], rax
    mov rdi, rbx
    lea rsi, [k_transports]
    mov edx, k_transports_len
    call json_get
    mov [r12 + WA.transports], rax
    mov eax, WA_OK
    jmp .out
.error:
    mov rax, WA_ERROR
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; wa_authenticate(wa) -> WA_*
FUNC wa_authenticate
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov [wa], rdi
    call check_credential
    test rax, rax
    jz .error
    mov rbx, rax
    mov rdi, rax
    lea rsi, [v_get]
    mov edx, v_get_len
    lea rcx, [v_not_auth]
    mov r8d, v_not_auth_len
    call check_client
    test eax, eax
    jz .error
    STRING_OF rbx, k_auth_data
    call is_base64
    jc .error
    call decode
    test rax, rax
    jz .error
    mov r12, rax                    ; authData
    mov r13, rdx
    STRING_OF rbx, k_signature
    call is_base64
    jc .error
    call decode
    test rax, rax
    jz .error
    mov r14, rax                    ; signature
    mov r15, rdx
    mov rdi, rbx
    lea rsi, [k_user_handle]
    mov edx, k_user_handle_len
    call json_get
    mov rbx, rax
    mov rdi, rax
    call truthy
    test eax, eax
    jz .handled
    cmp qword [rbx + JSON.type], J_STRING
    jne .error
.handled:
    mov rdi, r12
    mov rsi, r13
    call parse_auth_data
    test eax, eax
    jz .error
    mov rbx, [wa]
    mov rax, [counter]
    mov [rbx + WA.new_counter], rax
    mov rcx, rax
    or rcx, [rbx + WA.counter]
    jz .counted
    cmp rax, [rbx + WA.counter]
    jbe .error                      ; a replay, or a clone
.counted:
    mov rdi, [rbx + WA.key]
    mov rsi, [rbx + WA.key + 8]
    lea rdx, [key_items]
    mov ecx, CB_ITEMS
    call cbor_decode
    test rax, rax
    jz .error
    mov rdi, rax
    lea rsi, [cose]
    call load_cose
    test eax, eax
    jz .error
    test qword [cose + COSE.has], HAS_ALG
    jz .error
    call backup_flags
    test eax, eax
    jz .error
    lea rdi, [r13 + 32]
    call alloc
    test rax, rax
    jz .error
    mov [base], rax
    mov qword [base + 8], 0
    mov rsi, r12
    mov rdx, r13
    call append
    lea rsi, [client_hash]
    mov edx, 32
    call append
    lea rdi, [cose]
    mov rsi, [cose + COSE.alg]
    mov rdx, [base]
    mov rcx, [base + 8]
    mov r8, r14
    mov r9, r15
    call verify_signature
    jmp .out
.error:
    mov rax, WA_ERROR
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
