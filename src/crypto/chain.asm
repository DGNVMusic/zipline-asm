; Whether a server's certificates lead to a trusted root and name the host that
; was asked for, and the store of trusted roots.

%include "macros.inc"
%include "crypto.inc"
%include "asn1.inc"
%include "x509.inc"

extern x509_parse, x509_check_issued, der_init, der_next, der_peek
extern mem_eq, mem_eq_nocase, mem_copy, find_byte, parse_ipv4, b64_decode, read_file, env_get

%define DEPTH_MAX  8
%define BUDGET     64                   ; signatures checked for one chain
%define PEM_MAX    (2 << 20)

section .rodata
LSTR pem_begin, "-----BEGIN CERTIFICATE-----"
LSTR pem_end, "-----END CERTIFICATE-----"
LSTR env_cert_file, "SSL_CERT_FILE"
LSTR env_extra, "NODE_EXTRA_CA_CERTS"
path1: db "/etc/ssl/certs/ca-certificates.crt", 0
path2: db "/etc/pki/tls/certs/ca-bundle.crt", 0
path3: db "/etc/ssl/ca-bundle.pem", 0
path4: db "/etc/ssl/cert.pem", 0
align 8
paths: dq path1, path2, path3, path4, 0

m0: db "certificate accepted"
m1: db "certificate is not signed by a trusted authority"
m2: db "certificate signature is invalid"
m3: db "certificate was issued by one that may not issue certificates"
m4: db "certificate cannot be used for a server"
m5: db "certificate has an unsupported critical extension"
m6: db "certificate breaks its issuer's name constraints"
m7: db "certificate is not yet valid"
m8: db "certificate has expired"
m9: db "certificate does not match the host name"
m10: db "certificate could not be parsed"
m_end:
align 8
messages: dq m0, m1 - m0, m1, m2 - m1, m2, m3 - m2, m3, m4 - m3, m4, m5 - m4
          dq m5, m6 - m5, m6, m7 - m6, m7, m8 - m7, m8, m9 - m8, m9, m10 - m9
          dq m10, m_end - m10

section .bss align=16
default_store: resq 1
certs:    resb CHAIN_MAX * CERT_size    ; what the server sent, parsed
usable:   resq CHAIN_MAX
count:    resq 1
store:    resq 1
now:      resq 1
budget:   resq 1

section .text

; x509_message(code) -> rax = text, rdx = length
FUNC x509_message
    shl rdi, 4
    lea rax, [messages]
    mov rdx, [rax + rdi + 8]
    mov rax, [rax + rdi]
    ret

; ------------------------------------------------------------------ store -----

; store_new() -> the empty store | -errno
FUNC store_new
    xor edi, edi
    mov esi, STORE_BYTES
    mov edx, PROT_READ | PROT_WRITE
    mov r10d, MAP_PRIVATE | MAP_ANONYMOUS
    mov r8, -1
    xor r9d, r9d
    SYSCALL SYS_mmap                    ; zeroed: no entries
    ret

; store_free(store)
FUNC store_free
    mov esi, STORE_BYTES
    SYSCALL SYS_munmap
    ret

; find(rsi = bytes, rdx = length, rcx = what, r8 = its length) -> rax = offset
; of the first occurrence, or -1
find:
    xor r9d, r9d
.at:
    lea rax, [r9 + r8]
    cmp rax, rdx
    ja .none
    xor eax, eax
.same:
    cmp rax, r8
    jae .found
    lea r10, [rsi + r9]
    mov r11b, [r10 + rax]
    cmp r11b, [rcx + rax]
    jne .next
    inc rax
    jmp .same
.next:
    inc r9
    jmp .at
.found:
    mov rax, r9
    ret
.none:
    mov rax, -1
    ret

; store_add_der(store, der, len) -> 1 added | 0 (unreadable, or no room)
; der already lies in the store's own data area.
store_keep:
    push rbx
    push r12
    push r13
    sub rsp, CERT_size
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    cmp qword [rbx + STORE.count], STORE_MAX
    jae .skip
    mov rdi, rsp
    mov rsi, r12
    mov rdx, r13
    call x509_parse
    test rax, rax
    jnz .skip
    mov rax, [rbx + STORE.count]
    shl rax, 5
    lea rax, [rbx + STORE.entries + rax]
    mov [rax], r12
    mov [rax + 8], r13
    mov rcx, [rsp + CERT.subject]
    mov [rax + 16], rcx
    mov rcx, [rsp + CERT.subject_len]
    mov [rax + 24], rcx
    inc qword [rbx + STORE.count]
    mov eax, 1
    jmp .out
.skip:
    xor eax, eax
.out:
    add rsp, CERT_size
    pop r13
    pop r12
    pop rbx
    ret

; store_add_pem(store, text, len) -> certificates added
; Anything that is not a certificate block, or does not parse, is passed over.
FUNC store_add_pem
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    sub rsp, 8
    mov rbx, rdi
    mov r12, rsi                        ; rest of the text
    mov r13, rdx
    xor ebp, ebp                        ; added
.block:
    mov rsi, r12
    mov rdx, r13
    lea rcx, [pem_begin]
    mov r8d, pem_begin_len
    call find
    test rax, rax
    js .done
    add rax, pem_begin_len
    add r12, rax
    sub r13, rax
    mov rsi, r12
    mov rdx, r13
    lea rcx, [pem_end]
    mov r8d, pem_end_len
    call find
    test rax, rax
    js .done
    mov r14, rax                        ; base64 length, with line breaks

    ; squeeze the white space out at the end of the data area, decode in place
    mov r15, [rbx + STORE.used]
    lea rax, [r15 + r14 + 8]
    cmp rax, STORE_BYTES - STORE.data
    jae .done
    lea rdi, [rbx + STORE.data + r15]
    xor ecx, ecx                        ; read
    xor edx, edx                        ; kept
.strip:
    cmp rcx, r14
    jae .stripped
    mov al, [r12 + rcx]
    inc rcx
    cmp al, ' '
    jbe .strip
    mov [rdi + rdx], al
    inc rdx
    jmp .strip
.stripped:
    mov rsi, rdi
    call b64_decode                     ; output never passes the input
    test rax, rax
    jle .after
    mov r8, rax
    mov rdi, rbx
    lea rsi, [rbx + STORE.data + r15]
    mov rdx, r8
    mov [rsp], r8
    call store_keep
    test eax, eax
    jz .after
    mov rax, [rsp]
    add [rbx + STORE.used], rax
    inc ebp
.after:
    add r12, r14
    sub r13, r14
    jmp .block
.done:
    mov eax, ebp
    add rsp, 8
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

; store_add_file(store, path) -> certificates added | -errno
FUNC store_add_file
    push rbx
    push r12
    push r13
    mov rbx, rdi
    mov r12, rsi
    xor edi, edi
    mov esi, PEM_MAX
    mov edx, PROT_READ | PROT_WRITE
    mov r10d, MAP_PRIVATE | MAP_ANONYMOUS
    mov r8, -1
    xor r9d, r9d
    SYSCALL SYS_mmap
    test rax, rax
    js .out
    mov r13, rax
    mov rdi, r12
    mov rsi, r13
    mov edx, PEM_MAX
    call read_file
    test rax, rax
    js .unmap
    mov rdi, rbx
    mov rsi, r13
    mov rdx, rax
    call store_add_pem
.unmap:
    mov r12, rax
    mov rdi, r13
    mov esi, PEM_MAX
    SYSCALL SYS_munmap
    mov rax, r12
.out:
    pop r13
    pop r12
    pop rbx
    ret

; store_default() -> the system's roots | -errno, loaded once
; SSL_CERT_FILE replaces the system's file and NODE_EXTRA_CA_CERTS adds to it.
FUNC store_default
    mov rax, [default_store]
    test rax, rax
    jnz .ready
    push rbx
    push r12
    push r13
    call store_new
    test rax, rax
    js .out
    mov rbx, rax
    lea rdi, [env_cert_file]
    mov esi, env_cert_file_len
    call env_get
    test rax, rax
    jz .system
    mov rdi, rbx
    mov rsi, rax
    call store_add_file
    jmp .extra
.system:
    lea r12, [paths]
.path:
    mov rsi, [r12]
    test rsi, rsi
    jz .extra
    mov rdi, rbx
    call store_add_file
    add r12, 8
    test rax, rax
    jle .path
.extra:
    lea rdi, [env_extra]
    mov esi, env_extra_len
    call env_get
    test rax, rax
    jz .loaded
    mov rdi, rbx
    mov rsi, rax
    call store_add_file
.loaded:
    mov [default_store], rbx
    mov rax, rbx
.out:
    pop r13
    pop r12
    pop rbx
.ready:
    ret

; ------------------------------------------------------------------- names ----

; dns_matches(rsi = pattern, rdx = length, rcx = host, r8 = length) -> 1 | 0
; "*." stands for exactly one label, and only above a registered name.
dns_matches:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov rbx, rsi
    mov r12, rdx
    mov r13, rcx
    mov r14, r8
    cmp r12, 2
    jb .exact
    cmp word [rbx], "*."
    jne .exact
    lea rdi, [rbx + 2]                  ; needs another dot: not "*.com"
    lea rsi, [r12 - 2]
    mov edx, '.'
    call find_byte
    test rax, rax
    jle .no
    mov rdi, r13
    mov rsi, r14
    mov edx, '.'
    call find_byte
    test rax, rax
    jle .no                             ; no label for the star
    lea rdi, [r13 + rax]
    mov rsi, r14
    sub rsi, rax
    lea rdx, [rbx + 1]
    lea rcx, [r12 - 1]
    call mem_eq_nocase
    jmp .out
.exact:
    mov rdi, rbx
    mov rsi, r12
    mov rdx, r13
    mov rcx, r14
    call mem_eq_nocase
    jmp .out
.no:
    xor eax, eax
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; x509_host_matches(cert, host, len) -> 1 | 0
; Only subjectAltName counts. An IPv4 address has to appear as an address.
FUNC x509_host_matches
    push rbx
    push r12
    push r13
    push r14
    sub rsp, DER_size + 8
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    test r13, r13
    jz .no
    cmp byte [r12 + r13 - 1], '.'
    jne .trimmed
    dec r13
    jz .no
.trimmed:
    mov rdi, r12
    mov rsi, r13
    call parse_ipv4
    mov r14, rax                        ; the address, or negative
    mov rdi, rsp
    mov rsi, [rbx + CERT.san]
    mov rdx, [rbx + CERT.san_len]
    call der_init
.name:
    mov rdi, rsp
    call der_peek
    cmp rax, -1
    je .no
    mov rdi, rsp
    call der_next
    test rax, rax
    js .no
    test r14, r14
    js .dns
    cmp rax, 0x87
    jne .name
    cmp rdx, 4
    jne .name
    cmp [rsi], r14d
    jne .name
    jmp .yes
.dns:
    cmp rax, 0x82
    jne .name
    mov rcx, r12
    mov r8, r13
    call dns_matches
    test eax, eax
    jz .name
.yes:
    mov eax, 1
    jmp .out
.no:
    xor eax, eax
.out:
    add rsp, DER_size + 8
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; within(rax = name type, rsi = name, rdx = length, rcx = constraint,
;        r8 = its length) -> 1 | 0
within:
    push rbx
    push r12
    push r13
    push r14
    sub rsp, DER_size + 8
    mov rbx, rsi
    mov r12, rdx
    mov r13, rcx
    mov r14, r8
    cmp rax, 0x82
    je .dns
    cmp rax, 0x87
    je .ip
    ; directoryName: the constraint's RDNs begin the name's
    mov rdi, rsp
    mov rsi, r13
    mov rdx, r14
    call der_init
    mov rdi, rsp
    call der_next
    cmp rax, DER_SEQUENCE
    jne .no
    cmp rdx, r12
    ja .no
    mov rdi, rsi
    mov rsi, rdx
    mov rcx, rdx
    mov rdx, rbx
    call mem_eq
    jmp .out
.ip:
    cmp r12, 4
    jne .no
    cmp r14, 8
    jne .no
    mov eax, [rbx]
    xor eax, [r13]
    and eax, [r13 + 4]
    setz al
    movzx eax, al
    jmp .out
.dns:
    test r14, r14
    jz .yes
    cmp r14, r12
    ja .no
    mov rax, r12
    sub rax, r14                        ; where the suffix would start
    jz .suffix
    cmp byte [r13], '.'
    je .suffix
    cmp byte [rbx + rax - 1], '.'
    jne .no
.suffix:
    lea rdi, [rbx + rax]
    mov rsi, r14
    mov rdx, r13
    mov rcx, r14
    call mem_eq_nocase
    jmp .out
.yes:
    mov eax, 1
    jmp .out
.no:
    xor eax, eax
.out:
    add rsp, DER_size + 8
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

struc NC
    .lists  resb DER_size
    .list   resb DER_size
    .tree   resb DER_size
    .any    resq 1
    .match  resq 1
endstruc

; name_allowed(rbx = issuer CERT, r12 = type, r13 = name, r14 = length)
; -> 1 | 0 against the issuer's name constraints
name_allowed:
    sub rsp, NC_size + 8
    mov qword [rsp + NC.any], 0
    mov qword [rsp + NC.match], 0
    lea rdi, [rsp + NC.lists]
    mov rsi, [rbx + CERT.nc]
    mov rdx, [rbx + CERT.nc_len]
    call der_init
.list:
    lea rdi, [rsp + NC.lists]
    call der_peek
    cmp rax, -1
    je .end
    lea rdi, [rsp + NC.lists]
    call der_next
    cmp rax, 0xa0                       ; permitted
    je .entries
    cmp rax, 0xa1                       ; excluded
    jne .no
.entries:
    mov r15, rax
    lea rdi, [rsp + NC.list]
    call der_init
.entry:
    lea rdi, [rsp + NC.list]
    call der_peek
    cmp rax, -1
    je .list
    lea rdi, [rsp + NC.list]
    call der_next
    cmp rax, DER_SEQUENCE
    jne .no
    lea rdi, [rsp + NC.tree]
    call der_init
    lea rdi, [rsp + NC.tree]
    call der_next                       ; the base name
    test rax, rax
    js .no
    cmp rax, r12
    jne .entry
    mov rcx, rsi
    mov r8, rdx
    mov rsi, r13
    mov rdx, r14
    call within
    cmp r15, 0xa1
    je .excluded
    mov qword [rsp + NC.any], 1
    test eax, eax
    jz .entry
    mov qword [rsp + NC.match], 1
    jmp .entry
.excluded:
    test eax, eax
    jnz .no
    jmp .entry
.end:
    mov eax, 1
    cmp qword [rsp + NC.any], 0
    je .out
    cmp qword [rsp + NC.match], 0
    jne .out
.no:
    xor eax, eax
.out:
    add rsp, NC_size + 8
    ret

; constraints_met(rbx = issuer) -> 1 | 0: every name of the server certificate
; is allowed
constraints_met:
    push r12
    push r13
    push r14
    push r15
    sub rsp, DER_size + 8
    cmp qword [rbx + CERT.nc_len], 0
    je .yes
    cmp qword [certs + CERT.subject_len], 0
    je .alternatives
    mov r12d, 0xa4
    mov r13, [certs + CERT.subject]
    mov r14, [certs + CERT.subject_len]
    call name_allowed
    test eax, eax
    jz .out
.alternatives:
    mov rdi, rsp
    mov rsi, [certs + CERT.san]
    mov rdx, [certs + CERT.san_len]
    call der_init
.name:
    mov rdi, rsp
    call der_peek
    cmp rax, -1
    je .yes
    mov rdi, rsp
    call der_next
    test rax, rax
    js .no
    cmp rax, 0x82
    je .check
    cmp rax, 0x87
    jne .name
.check:
    mov r12, rax
    mov r13, rsi
    mov r14, rdx
    call name_allowed
    test eax, eax
    jz .out
    jmp .name
.yes:
    mov eax, 1
    jmp .out
.no:
    xor eax, eax
.out:
    add rsp, DER_size + 8
    pop r15
    pop r14
    pop r13
    pop r12
    ret

; ------------------------------------------------------------------- chain ----

; validity(rbx = CERT) -> XE_OK | XE_EARLY | XE_EXPIRED
validity:
    mov rax, [now]
    cmp rax, [rbx + CERT.not_before]
    jl .early
    cmp rax, [rbx + CERT.not_after]
    jg .expired
    xor eax, eax
    ret
.early:
    mov eax, XE_EARLY
    ret
.expired:
    mov eax, XE_EXPIRED
    ret

; check_issuer(rdi = child, rbx = issuer, r12 = intermediates below the issuer,
;              r13 = 1 for a trusted root) -> XE_*
check_issuer:
    sub rsp, 8
    dec qword [budget]
    js .signature
    mov rsi, rbx
    call x509_check_issued
    test rax, rax
    jnz .signature
    call validity
    test eax, eax
    jnz .out
    mov rax, [rbx + CERT.flags]
    test eax, CF_BC
    jz .no_basic
    test eax, CF_CA
    jz .not_ca
    jmp .usage
.no_basic:
    test r13, r13                       ; an old root may have no extensions
    jz .not_ca
.usage:
    test eax, CF_KU
    jz .length
    test byte [rbx + CERT.key_usage], KU_CERTSIGN
    jz .not_ca
.length:
    cmp qword [rbx + CERT.path_len], -1
    je .purpose
    cmp r12, [rbx + CERT.path_len]
    jg .not_ca
.purpose:
    test r13, r13
    jnz .names
    test eax, CF_EKU
    jz .critical
    test eax, CF_SERVER
    jz .wrong_purpose
.critical:
    test eax, CF_CRITICAL
    jnz .unknown
.names:
    call constraints_met
    test eax, eax
    jz .constrained
    xor eax, eax
    jmp .out
.signature:
    mov eax, XE_SIGNATURE
    jmp .out
.not_ca:
    mov eax, XE_NOT_CA
    jmp .out
.wrong_purpose:
    mov eax, XE_PURPOSE
    jmp .out
.unknown:
    mov eax, XE_CRITICAL
    jmp .out
.constrained:
    mov eax, XE_NAMES
.out:
    add rsp, 8
    ret

; search(rdi = CERT, rsi = depth, rdx = used certificates) -> XE_*
; Looks for an issuer among the trusted roots, then among the other
; certificates sent.
search:
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    sub rsp, CERT_size + 8              ; a parsed root
    mov rbp, rdi                        ; child
    mov r12, rsi                        ; depth
    mov r14, rdx                        ; used
    mov r15d, XE_UNTRUSTED              ; the most telling failure so far

    mov rbx, [store]
    xor r13d, r13d
.root:
    cmp r13, [rbx + STORE.count]
    jae .intermediates
    mov rax, r13
    shl rax, 5
    lea rax, [rbx + STORE.entries + rax]
    inc r13
    mov rdi, [rax + 16]
    mov rsi, [rax + 24]
    mov rdx, [rbp + CERT.issuer]
    mov rcx, [rbp + CERT.issuer_len]
    push rax
    push rax
    call mem_eq
    test eax, eax
    pop rax
    pop rax
    jz .root
    mov rdi, rsp
    mov rsi, [rax]
    mov rdx, [rax + 8]
    call x509_parse
    test rax, rax
    jnz .root
    push r13
    push rbx
    mov rbx, rsp
    add rbx, 16
    mov r13d, 1
    mov rdi, rbp
    call check_issuer
    pop rbx
    pop r13
    test eax, eax
    jz .out
    cmp eax, r15d
    cmova r15d, eax
    jmp .root

.intermediates:
    cmp r12, DEPTH_MAX
    jae .fail
    mov r13d, 1                         ; 0 is the server certificate
.intermediate:
    cmp r13, [count]
    jae .fail
    mov rcx, r13
    inc r13
    bt r14, rcx
    jc .intermediate
    lea rax, [usable]
    cmp qword [rax + 8 * rcx], 0
    je .intermediate
    imul rbx, rcx, CERT_size
    lea rax, [certs]
    add rbx, rax
    mov rdi, [rbx + CERT.subject]
    mov rsi, [rbx + CERT.subject_len]
    mov rdx, [rbp + CERT.issuer]
    mov rcx, [rbp + CERT.issuer_len]
    call mem_eq
    test eax, eax
    jz .intermediate
    push r13
    push rbx
    mov rdi, rbp
    xor r13d, r13d
    call check_issuer
    pop rbx
    pop r13
    test eax, eax
    jnz .worse
    mov rdi, rbx
    lea rsi, [r12 + 1]
    mov rdx, r14
    lea rcx, [r13 - 1]
    bts rdx, rcx
    call search
    test eax, eax
    jz .out
.worse:
    cmp eax, r15d
    cmova r15d, eax
    jmp .intermediate
.fail:
    mov eax, r15d
.out:
    add rsp, CERT_size + 8
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret


; x509_verify_chain(VC) -> XE_OK | XE_*
FUNC x509_verify_chain
    push rbx
    push r12
    push r13
    push r14
    sub rsp, 8
    mov r14, rdi
    mov rax, [r14 + VC.store]
    mov [store], rax
    mov rax, [r14 + VC.now]
    mov [now], rax
    mov qword [budget], BUDGET
    mov rax, [r14 + VC.count]
    test rax, rax
    jz .unreadable
    mov ecx, CHAIN_MAX
    cmp rax, rcx
    cmova rax, rcx
    mov [count], rax

    xor r12d, r12d
.parse:
    cmp r12, [count]
    jae .parsed
    imul rdi, r12, CERT_size
    lea rax, [certs]
    add rdi, rax
    mov rbx, [r14 + VC.chain]
    mov rax, r12
    shl rax, 4
    mov rsi, [rbx + rax + DERREF.ptr]
    mov rdx, [rbx + rax + DERREF.len]
    call x509_parse
    xor ecx, ecx
    test rax, rax
    sete cl
    lea rax, [usable]
    mov [rax + 8 * r12], rcx
    inc r12
    jmp .parse
.parsed:
    cmp qword [usable], 0
    je .unreadable

    lea rbx, [certs]
    mov rdi, rbx
    cmp qword [r14 + VC.host_len], VC_ANY_HOST
    je .named
    mov rsi, [r14 + VC.host]
    mov rdx, [r14 + VC.host_len]
    call x509_host_matches
    test eax, eax
    jz .wrong_host
.named:
    call validity
    test eax, eax
    jnz .out
    mov rax, [rbx + CERT.flags]
    test eax, CF_CRITICAL
    jnz .critical
    test eax, CF_EKU
    jz .usage
    test eax, CF_SERVER
    jz .purpose
.usage:
    test eax, CF_KU
    jz .trusted_itself
    test byte [rbx + CERT.key_usage], KU_SIGN
    jz .purpose
.trusted_itself:                        ; the very certificate is in the store
    mov r12, [store]
    xor r13d, r13d
.same:
    cmp r13, [r12 + STORE.count]
    jae .search
    mov rax, r13
    shl rax, 5
    lea rax, [r12 + STORE.entries + rax]
    inc r13
    mov rdi, [rax]
    mov rsi, [rax + 8]
    mov rdx, [rbx + CERT.der]
    mov rcx, [rbx + CERT.der_len]
    call mem_eq
    test eax, eax
    jz .same
    xor eax, eax
    jmp .out
.search:
    mov rdi, rbx
    xor esi, esi
    mov edx, 1
    call search
    jmp .out
.unreadable:
    mov eax, XE_PARSE
    jmp .out
.wrong_host:
    mov eax, XE_HOST
    jmp .out
.critical:
    mov eax, XE_CRITICAL
    jmp .out
.purpose:
    mov eax, XE_PURPOSE
.out:
    add rsp, 8
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
