; TLS 1.3 client (RFC 8446), and nothing older. Key exchange is X25519, or
; P-256 for servers that are limited to it (PostgreSQL before 18); both shares
; are offered at once, so no retry is ever needed. The cipher suites are TLS_CHACHA20_POLY1305_SHA256 and TLS_AES_256_GCM_SHA384.
; No session resumption, no client certificates.
;
; One connection is one mapping. Internal functions keep it in rbx.

%include "macros.inc"
%include "structs.inc"
%include "crypto.inc"
%include "asn1.inc"
%include "x509.inc"
%include "net.inc"

extern mem_copy, mem_eq, send_all, parse_ipv4, random_bytes, ct_eq, time_now
extern sha256_desc, sha384_desc, hash_init, hash_update, hash_final, hash_oneshot, hmac
extern hkdf_extract, tls_expand_label, x25519, x25519_base, p256_public, p256_ecdh
extern gcm_init, gcm_seal, gcm_open, chacha_seal, chacha_open
extern x509_parse, x509_verify_chain, x509_verify_scheme, x509_message, store_default

%define HS_MAX      (128 << 10)         ; all handshake messages together
%define RECORD_MAX  16384
%define CIPHER_MAX  (RECORD_MAX + 256)

%define CT_CCS       20
%define CT_ALERT     21
%define CT_HANDSHAKE 22
%define CT_DATA      23

%define HS_CLIENT_HELLO 1
%define HS_SERVER_HELLO 2
%define HS_TICKET       4
%define HS_EXTENSIONS   8
%define HS_CERTIFICATE  11
%define HS_CERT_REQUEST 13
%define HS_CERT_VERIFY  15
%define HS_FINISHED     20
%define HS_KEY_UPDATE   24

%define GROUP_P256      0x0017
%define GROUP_X25519    0x001d

%define SUITE_AES256    0x1302
%define SUITE_CHACHA    0x1303

struc TLS
    .fd        resq 1
    .desc      resq 1                   ; the suite's hash
    .hlen      resq 1
    .aes       resq 1
    .seal      resq 1
    .open      resq 1
    .enc_r     resq 1                   ; records are protected
    .enc_w     resq 1
    .seq_r     resq 1
    .seq_w     resq 1
    .iv_r      resb 16
    .iv_w      resb 16
    .key_r     resb GCMKEY_size
    .key_w     resb GCMKEY_size
    .sec_r     resb 48                  ; the traffic secrets in use
    .sec_w     resb 48
    .eof       resq 1                   ; close_notify seen
    .dead      resq 1                   ; -errno after a failure
    .pt_ptr    resq 1                   ; decrypted data not yet read
    .pt_len    resq 1
    .hs_len    resq 1
    .hs_pos    resq 1
    .established resq 1
    .transcript resb HASHCTX_size
    .early     resb 48                  ; key schedule scratch
    .hs_secret resb 48
    .master    resb 48
    .c_hs      resb 48
    .s_hs      resb 48
    .tmp       resb 64
    .hash      resb 64
    .private   resb 32
    .public    resb 32
    .p256_private resb 32
    .p256_public  resb 72
    .group     resq 1                   ; the one the server chose
    .shared    resb 72                  ; its share
    .session   resb 32
    .aead      resb GCM_size
    .nonce     resb 16
    .leaf      resb CERT_size
    .chain     resb CHAIN_MAX * DERREF_size
    .nchain    resq 1
    .vc        resb VC_size
    .verify    resb 160                 ; what CertificateVerify signs
    .request   resq 1                   ; a certificate was asked for
    .context_len resq 1
    .context   resb 256
    .hello_len resq 1
    .rec       resb 16 + CIPHER_MAX
    .out       resb 16 + CIPHER_MAX
    .hs        resb HS_MAX
endstruc

section .rodata
l_derived:  db 7, "derived"
l_c_hs:     db 12, "c hs traffic"
l_s_hs:     db 12, "s hs traffic"
l_c_ap:     db 12, "c ap traffic"
l_s_ap:     db 12, "s ap traffic"
l_finished: db 8, "finished"
l_key:      db 3, "key"
l_iv:       db 2, "iv"
l_update:   db 11, "traffic upd"
zeros: times 64 db 0
retry_random:                           ; marks a HelloRetryRequest
    db 0xcf,0x21,0xad,0x74,0xe5,0x9a,0x61,0x11,0xbe,0x1d,0x8c,0x02,0x1e,0x65,0xb8,0x91
    db 0xc2,0xa2,0x11,0x16,0x7a,0xbb,0x8c,0x5e,0x07,0x9e,0x09,0xe2,0xc8,0xa8,0x33,0x9c
schemes: db 0,16, 4,3, 5,3, 8,4, 8,5, 8,6, 4,1, 5,1, 6,1
verify_context: db "TLS 1.3, server CertificateVerify", 0
VERIFY_CONTEXT_LEN equ $ - verify_context

%macro MESSAGE 2+
%1: db %2
%1_len equ $ - %1
%endmacro
MESSAGE e_closed,   "the server closed the connection during the TLS handshake"
MESSAGE e_cut,      "the server closed the connection without ending the TLS session"
MESSAGE e_timeout,  "the TLS connection timed out"
MESSAGE e_io,       "the TLS connection failed"
MESSAGE e_protocol, "the server sent something that is not valid TLS 1.3"
MESSAGE e_version,  "the server does not support TLS 1.3"
MESSAGE e_group,    "the server accepts neither an X25519 nor a P-256 key exchange"
MESSAGE e_alert,    "the server refused the TLS connection"
MESSAGE e_record,   "a TLS record could not be decrypted"
MESSAGE e_proof,    "the server did not prove that it holds its certificate's key"
MESSAGE e_finished, "the TLS handshake was tampered with"
MESSAGE e_memory,   "out of memory for a TLS connection"
MESSAGE e_roots,    "no trusted root certificates could be loaded"

section .bss align=8
global tls_error, tls_error_len, tls_alert_code
tls_error:      resq 1                  ; why the last operation failed
tls_error_len:  resq 1
tls_alert_code: resq 1                  ; the alert received, or -1

section .text

; FAILS label, message, errno: record why, mark the connection dead
%macro FAILS 3
%1:
    lea rax, [%2]
    mov rdx, %2_len
    mov rcx, -%3
    jmp failure
%endmacro

failure:                                ; rax = message, rdx = length, rcx = -errno
    mov [tls_error], rax
    mov [tls_error_len], rdx
    mov [rbx + TLS.dead], rcx
    mov rax, rcx
    ret

FAILS err_closed, e_closed, ECONNRESET
FAILS err_cut, e_cut, ECONNRESET
FAILS err_timeout, e_timeout, ETIMEDOUT
FAILS err_io, e_io, EIO
FAILS err_protocol, e_protocol, EPROTO
FAILS err_version, e_version, EPROTO
FAILS err_group, e_group, EPROTO
FAILS err_alert, e_alert, ECONNABORTED
FAILS err_record, e_record, EBADMSG
FAILS err_proof, e_proof, EBADMSG
FAILS err_finished, e_finished, EBADMSG
FAILS err_roots, e_roots, EPERM

; ---------------------------------------------------------------- records ----

; read_exact(rsi = buffer, rdx = length) -> 0 | -errno (recorded)
read_exact:
    push r12
    push r13
    sub rsp, 8
    mov r12, rsi
    mov r13, rdx
.more:
    xor eax, eax
    test r13, r13
    jz .out
    mov rdi, [rbx + TLS.fd]
    mov rsi, r12
    mov rdx, r13
    SYSCALL SYS_read
    cmp rax, -EINTR
    je .more
    cmp rax, -EAGAIN
    je .timeout
    test rax, rax
    js .broken
    jz .closed
    add r12, rax
    sub r13, rax
    jmp .more
.timeout:
    call err_timeout
    jmp .out
.broken:
    cmp rax, -ECONNRESET
    je .closed
    call err_io
    jmp .out
.closed:
    cmp qword [rbx + TLS.established], 0
    jne .cut
    call err_closed
    jmp .out
.cut:
    call err_cut
.out:
    add rsp, 8
    pop r13
    pop r12
    ret

; nonce(rsi = static iv, rdx = sequence number)
make_nonce:
    mov eax, [rsi]
    mov [rbx + TLS.nonce], eax
    mov rax, [rsi + 4]
    bswap rdx
    xor rax, rdx
    mov [rbx + TLS.nonce + 4], rax
    ret

; read_record() -> eax = content type, rsi = content, rdx = length | -errno
; ChangeCipherSpec records of the compatibility mode are passed over.
read_record:
    push r12
    push r13
    push r14
.again:
    lea rsi, [rbx + TLS.rec]
    mov edx, 5
    call read_exact
    test rax, rax
    js .out
    movzx r12d, byte [rbx + TLS.rec]        ; type
    movzx r13d, word [rbx + TLS.rec + 3]
    ror r13w, 8                             ; length
    cmp byte [rbx + TLS.rec + 1], 3
    jne .protocol
    cmp r13d, CIPHER_MAX
    ja .protocol
    lea rsi, [rbx + TLS.rec + 5]
    mov rdx, r13
    call read_exact
    test rax, rax
    js .out
    cmp r12d, CT_CCS
    jne .content
    cmp qword [rbx + TLS.established], 0
    jne .protocol
    cmp r13d, 1
    jne .protocol
    cmp byte [rbx + TLS.rec + 5], 1
    jne .protocol
    jmp .again
.content:
    cmp qword [rbx + TLS.enc_r], 0
    je .plain
    cmp r12d, CT_DATA
    jne .protocol
    cmp r13d, 17
    jb .protocol
    lea rsi, [rbx + TLS.iv_r]
    mov rdx, [rbx + TLS.seq_r]
    call make_nonce
    inc qword [rbx + TLS.seq_r]
    lea r14, [rbx + TLS.aead]
    lea rax, [rbx + TLS.key_r]
    mov [r14 + GCM.key], rax
    lea rax, [rbx + TLS.nonce]
    mov [r14 + GCM.iv], rax
    lea rax, [rbx + TLS.rec]
    mov [r14 + GCM.aad], rax
    mov qword [r14 + GCM.aad_len], 5
    lea rax, [rbx + TLS.rec + 5]
    mov [r14 + GCM.in], rax
    mov [r14 + GCM.out], rax
    lea rcx, [r13 - 16]
    mov [r14 + GCM.len], rcx
    add rax, rcx
    mov [r14 + GCM.tag], rax
    mov rdi, r14
    call [rbx + TLS.open]
    test rax, rax
    jnz .forged
    ; the real type is the last byte that is not padding
    mov r13, [r14 + GCM.len]
.padding:
    test r13, r13
    jz .protocol
    dec r13
    movzx r12d, byte [rbx + TLS.rec + 5 + r13]
    test r12d, r12d
    jz .padding
    cmp r13, RECORD_MAX
    ja .protocol
    jmp .done
.plain:
    cmp r13d, RECORD_MAX
    ja .protocol
    cmp r12d, CT_HANDSHAKE
    je .done
    cmp r12d, CT_ALERT
    jne .protocol
.done:
    mov eax, r12d
    lea rsi, [rbx + TLS.rec + 5]
    mov rdx, r13
    jmp .out
.forged:
    call err_record
    jmp .out
.protocol:
    call err_protocol
.out:
    pop r14
    pop r13
    pop r12
    ret

; write_record(rdi = type, rsi = content, rdx = length <= RECORD_MAX) -> 0 | -errno
write_record:
    push r12
    push r13
    push r14
    mov r12, rdi
    mov r13, rdx
    lea rdi, [rbx + TLS.out + 5]
    call mem_copy
    mov byte [rbx + TLS.out], r12b
    mov word [rbx + TLS.out + 1], 0x0303
    cmp qword [rbx + TLS.enc_w], 0
    jne .protect
    cmp r12, CT_HANDSHAKE
    jne .length
    mov word [rbx + TLS.out + 1], 0x0103    ; the ClientHello says 3.1
    jmp .length
.protect:
    mov byte [rbx + TLS.out], CT_DATA
    mov [rbx + TLS.out + 5 + r13], r12b
    inc r13
    lea eax, [r13 + 16]
    xchg al, ah
    mov [rbx + TLS.out + 3], ax
    lea rsi, [rbx + TLS.iv_w]
    mov rdx, [rbx + TLS.seq_w]
    call make_nonce
    inc qword [rbx + TLS.seq_w]
    lea r14, [rbx + TLS.aead]
    lea rax, [rbx + TLS.key_w]
    mov [r14 + GCM.key], rax
    lea rax, [rbx + TLS.nonce]
    mov [r14 + GCM.iv], rax
    lea rax, [rbx + TLS.out]
    mov [r14 + GCM.aad], rax
    mov qword [r14 + GCM.aad_len], 5
    lea rax, [rbx + TLS.out + 5]
    mov [r14 + GCM.in], rax
    mov [r14 + GCM.out], rax
    mov [r14 + GCM.len], r13
    add rax, r13
    mov [r14 + GCM.tag], rax
    mov rdi, r14
    call [rbx + TLS.seal]
    add r13, 16
    jmp .send
.length:
    mov eax, r13d
    xchg al, ah
    mov [rbx + TLS.out + 3], ax
.send:
    mov rdi, [rbx + TLS.fd]
    lea rsi, [rbx + TLS.out]
    lea rdx, [r13 + 5]
    xor ecx, ecx
    call send_all
    test rax, rax
    jz .out
    call err_io
.out:
    pop r14
    pop r13
    pop r12
    ret

; --------------------------------------------------------------- handshake ----

; hs_next() -> eax = type, rsi = the whole message, rdx = its length | -errno
; The message stays at .hs_pos until hs_take.
hs_next:
    push r12
    push r13
    push r14
.check:
    mov r12, [rbx + TLS.hs_len]
    sub r12, [rbx + TLS.hs_pos]             ; unread
    lea r13, [rbx + TLS.hs]
    add r13, [rbx + TLS.hs_pos]
    cmp r12, 4
    jb .more
    mov eax, [r13]
    bswap eax
    and eax, 0xffffff                       ; body length
    cmp eax, HS_MAX - 4
    ja .protocol
    lea edx, [rax + 4]
    cmp r12, rdx
    jb .more
    movzx eax, byte [r13]
    mov rsi, r13
    jmp .out
.more:
    call read_record
    test rax, rax
    js .out
    cmp eax, CT_ALERT
    je .alert
    cmp eax, CT_HANDSHAKE
    jne .protocol
    test rdx, rdx
    jz .protocol
    mov r14, rdx
    mov rax, [rbx + TLS.hs_len]
    add rax, r14
    cmp rax, HS_MAX
    ja .protocol
    lea rdi, [rbx + TLS.hs]
    add rdi, [rbx + TLS.hs_len]
    mov rdx, r14
    call mem_copy
    add [rbx + TLS.hs_len], r14
    jmp .check
.alert:
    call alert
    jmp .out
.protocol:
    call err_protocol
.out:
    pop r14
    pop r13
    pop r12
    ret

; alert(rsi = the record, rdx = length): the server gave up
alert:
    cmp rdx, 2
    jne err_protocol
    movzx eax, byte [rsi + 1]
    mov [tls_alert_code], rax
    cmp eax, 70                             ; protocol_version
    je err_version
    jmp err_alert

; hs_take(rdx = length from hs_next): into the transcript, and past it
hs_take:
    push r12
    mov r12, rdx
    lea rdi, [rbx + TLS.transcript]
    lea rsi, [rbx + TLS.hs]
    add rsi, [rbx + TLS.hs_pos]
    call hash_update
    add [rbx + TLS.hs_pos], r12
    pop r12
    ret

; transcript_hash(rdi = out): the hash of the messages so far
transcript_hash:
    push r12
    sub rsp, HASHCTX_size + 8
    mov r12, rdi
    mov rdi, rsp
    lea rsi, [rbx + TLS.transcript]
    mov edx, HASHCTX_size
    call mem_copy
    mov rdi, rsp
    mov rsi, r12
    call hash_final
    add rsp, HASHCTX_size + 8
    pop r12
    ret

; expand(rsi = secret, rdx = label, rcx = context, r8 = context length,
;        r9 = out, r10 = out length)
expand:
    mov rdi, [rbx + TLS.desc]
    jmp tls_expand_label

; DERIVE secret, label, context hash, out
%macro DERIVE 4
    lea rsi, [rbx + TLS.%1]
    lea rdx, [%2]
    lea rcx, [rbx + TLS.%3]
    mov r8, [rbx + TLS.hlen]
    lea r9, [rbx + TLS.%4]
    mov r10, r8
    call expand
%endmacro

; extract(rsi = salt, rcx = key material, r8 = its length, r9 = out)
extract:
    mov rdi, [rbx + TLS.desc]
    mov rdx, [rbx + TLS.hlen]
    jmp hkdf_extract

; set_keys(rsi = traffic secret, rdi = 0 for reading, 1 for writing)
set_keys:
    push r12
    push r13
    push r14
    sub rsp, 32
    mov r12, rsi
    mov r13, rdi
    lea rdi, [rbx + TLS.sec_r]
    test r13, r13
    jz .keep
    lea rdi, [rbx + TLS.sec_w]
.keep:
    mov rsi, r12
    mov rdx, [rbx + TLS.hlen]
    call mem_copy
    mov rsi, r12
    lea rdx, [l_key]
    lea rcx, [zeros]
    xor r8d, r8d
    mov r9, rsp
    mov r10d, 32
    call expand
    lea r14, [rbx + TLS.key_r]
    test r13, r13
    jz .slot
    lea r14, [rbx + TLS.key_w]
.slot:
    mov rdi, r14
    mov rsi, rsp
    cmp qword [rbx + TLS.aes], 0
    je .raw
    call gcm_init
    jmp .iv
.raw:
    mov edx, 32
    call mem_copy
.iv:
    lea r14, [rbx + TLS.iv_r]
    test r13, r13
    jz .iv_slot
    lea r14, [rbx + TLS.iv_w]
.iv_slot:
    mov rsi, r12
    lea rdx, [l_iv]
    lea rcx, [zeros]
    xor r8d, r8d
    mov r9, r14
    mov r10d, 12
    call expand
    xor eax, eax
    test r13, r13
    jnz .writing
    mov [rbx + TLS.seq_r], rax
    mov qword [rbx + TLS.enc_r], 1
    jmp .out
.writing:
    mov [rbx + TLS.seq_w], rax
    mov qword [rbx + TLS.enc_w], 1
.out:
    add rsp, 32
    pop r14
    pop r13
    pop r12
    ret

; finished_mac(rsi = traffic secret, rdi = out): over the transcript so far
finished_mac:
    push r12
    push r13
    sub rsp, 120                            ; finished key at 0, hash at 56
    mov r13, rdi
    lea rdx, [l_finished]
    lea rcx, [zeros]
    xor r8d, r8d
    mov r9, rsp
    mov r10, [rbx + TLS.hlen]
    call expand
    lea rdi, [rsp + 56]
    call transcript_hash
    mov rdi, [rbx + TLS.desc]
    mov rsi, rsp
    mov rdx, [rbx + TLS.hlen]
    lea rcx, [rsp + 56]
    mov r8, rdx
    mov r9, r13
    call hmac
    add rsp, 120
    pop r13
    pop r12
    ret

%macro PUT 1-*                       ; bytes at r12, which advances
  %rep %0
    mov byte [r12], %1
    inc r12
    %rotate 1
  %endrep
%endmacro

; put16(ax): big-endian at r12
%macro PUT16 1
    mov eax, %1
    xchg al, ah
    mov [r12], ax
    add r12, 2
%endmacro

; client_hello(r13 = TLSOPT, r14 = 1 when the name is not an address): into .hs
client_hello:
    push r12
    push r15
    sub rsp, 8
    lea r12, [rbx + TLS.hs]
    mov dword [r12], HS_CLIENT_HELLO        ; length filled in at the end
    add r12, 4
    PUT 3, 3
    mov rdi, r12
    mov esi, 32
    call random_bytes
    add r12, 32
    PUT 32
    mov rdi, r12
    lea rsi, [rbx + TLS.session]
    mov edx, 32
    call mem_copy
    mov r12, rax
    PUT 0, 4, 0x13, 0x03, 0x13, 0x02        ; suites
    PUT 1, 0                                ; no compression
    mov r15, r12                            ; extensions length
    add r12, 2

    test r14, r14
    jz .groups
    PUT 0, 0                                ; server_name
    mov rax, [r13 + TLSOPT.name_len]
    add eax, 5
    PUT16 eax
    mov rax, [r13 + TLSOPT.name_len]
    add eax, 3
    PUT16 eax
    PUT 0
    PUT16 dword [r13 + TLSOPT.name_len]
    mov rdi, r12
    mov rsi, [r13 + TLSOPT.name]
    mov rdx, [r13 + TLSOPT.name_len]
    call mem_copy
    mov r12, rax
.groups:
    PUT 0, 10, 0, 6, 0, 4, 0, 0x1d, 0, 0x17 ; supported_groups
    PUT 0, 13, 0, 18                        ; signature_algorithms
    mov rdi, r12
    lea rsi, [schemes]
    mov edx, 18
    call mem_copy
    mov r12, rax
    PUT 0, 43, 0, 3, 2, 3, 4                ; supported_versions: 1.3
    PUT 0, 51, 0, 107, 0, 105               ; key_share
    PUT 0, 0x1d, 0, 32
    mov rdi, r12
    lea rsi, [rbx + TLS.public]
    mov edx, 32
    call mem_copy
    mov r12, rax
    PUT 0, 0x17, 0, 65
    mov rdi, r12
    lea rsi, [rbx + TLS.p256_public]
    mov edx, 65
    call mem_copy
    mov r12, rax
    cmp qword [r13 + TLSOPT.alpn], 0
    je .lengths
    PUT 0, 16
    mov rax, [r13 + TLSOPT.alpn_len]
    add eax, 3
    PUT16 eax
    mov rax, [r13 + TLSOPT.alpn_len]
    inc eax
    PUT16 eax
    mov al, [r13 + TLSOPT.alpn_len]
    mov [r12], al
    inc r12
    mov rdi, r12
    mov rsi, [r13 + TLSOPT.alpn]
    mov rdx, [r13 + TLSOPT.alpn_len]
    call mem_copy
    mov r12, rax
.lengths:
    mov rax, r12
    sub rax, r15
    sub rax, 2
    xchg al, ah
    mov [r15], ax
    mov rax, r12
    lea rcx, [rbx + TLS.hs]
    sub rax, rcx
    mov [rbx + TLS.hello_len], rax
    sub eax, 4
    bswap eax
    or eax, HS_CLIENT_HELLO
    mov [rcx], eax
    add rsp, 8
    pop r15
    pop r12
    ret

; server_hello(rsi = message, rdx = length) -> 0 | -errno
; Chooses the suite and finds the server's share, which is left in .shared.
server_hello:
    push r12
    push r13
    push r14
    push r15
    sub rsp, 8
    lea r12, [rsi + 4]                      ; position
    lea r13, [rsi + rdx]                    ; end
    cmp rdx, 4 + 2 + 32 + 1
    jb .protocol
    cmp word [r12], 0x0303
    jne .version
    add r12, 2
    mov rdi, r12
    mov esi, 32
    lea rdx, [retry_random]
    mov ecx, 32
    call mem_eq
    test eax, eax
    jnz .group                              ; a HelloRetryRequest
    add r12, 32
    movzx r14d, byte [r12]                  ; session id, echoed
    inc r12
    cmp r14d, 32
    jne .protocol
    lea rax, [r12 + r14 + 5]
    cmp rax, r13
    ja .protocol
    mov rdi, r12
    mov esi, 32
    lea rdx, [rbx + TLS.session]
    mov ecx, 32
    call mem_eq
    test eax, eax
    jz .protocol
    add r12, 32
    movzx eax, word [r12]
    xchg al, ah
    cmp eax, SUITE_CHACHA
    je .chacha
    cmp eax, SUITE_AES256
    jne .protocol
    mov qword [rbx + TLS.aes], 1
    lea rax, [sha384_desc]
    mov [rbx + TLS.desc], rax
    mov qword [rbx + TLS.hlen], 48
    lea rax, [gcm_seal]
    mov [rbx + TLS.seal], rax
    lea rax, [gcm_open]
    mov [rbx + TLS.open], rax
    jmp .compression
.chacha:
    mov qword [rbx + TLS.aes], 0
    lea rax, [sha256_desc]
    mov [rbx + TLS.desc], rax
    mov qword [rbx + TLS.hlen], 32
    lea rax, [chacha_seal]
    mov [rbx + TLS.seal], rax
    lea rax, [chacha_open]
    mov [rbx + TLS.open], rax
.compression:
    add r12, 2
    cmp byte [r12], 0
    jne .protocol
    inc r12
    lea rax, [r12 + 2]
    cmp rax, r13
    ja .version                             ; no extensions: an old server
    movzx eax, word [r12]
    xchg al, ah
    add r12, 2
    lea rax, [r12 + rax]
    cmp rax, r13
    jne .protocol
    xor r14d, r14d                          ; 1 version seen, 2 share seen
.extension:
    lea rax, [r12 + 4]
    cmp rax, r13
    ja .extensions_done
    movzx r15d, word [r12]                  ; type
    ror r15w, 8
    movzx eax, word [r12 + 2]
    xchg al, ah
    add r12, 4
    lea rcx, [r12 + rax]
    cmp rcx, r13
    ja .protocol
    cmp r15d, 43
    je .supported
    cmp r15d, 51
    je .share
    jmp .protocol                           ; nothing else was asked for
.supported:
    cmp eax, 2
    jne .protocol
    cmp word [r12], 0x0403
    jne .version
    or r14d, 1
    jmp .next_extension
.share:
    cmp eax, 4
    jb .protocol
    movzx r15d, word [r12]                  ; group
    ror r15w, 8
    mov edx, 32
    cmp r15d, GROUP_X25519
    je .sized
    mov edx, 65
    cmp r15d, GROUP_P256
    jne .group
.sized:
    lea edi, [rdx + 4]
    cmp eax, edi
    jne .protocol
    movzx edi, word [r12 + 2]
    ror di, 8
    cmp edi, edx
    jne .protocol
    mov [rbx + TLS.group], r15
    lea rdi, [rbx + TLS.shared]
    lea rsi, [r12 + 4]
    push rax
    push rcx
    call mem_copy
    pop rcx
    pop rax
    or r14d, 2
.next_extension:
    mov r12, rcx
    jmp .extension
.extensions_done:
    cmp r12, r13
    jne .protocol
    test r14d, 1
    jz .version
    test r14d, 2
    jz .protocol
    xor eax, eax
    jmp .out
.version:
    call err_version
    jmp .out
.group:
    call err_group
    jmp .out
.protocol:
    call err_protocol
.out:
    add rsp, 8
    pop r15
    pop r14
    pop r13
    pop r12
    ret

; certificates(rsi = Certificate message, rdx = length) -> 0 | -errno
certificates:
    push r12
    push r13
    push r14
    lea r12, [rsi + 4]
    lea r13, [rsi + rdx]
    mov qword [rbx + TLS.nchain], 0
    lea rax, [r12 + 4]
    cmp rax, r13
    ja .bad
    cmp byte [r12], 0                       ; no request context from a server
    jne .bad
    mov eax, [r12]
    bswap eax
    and eax, 0xffffff                       ; list length
    add r12, 4
    lea rax, [r12 + rax]
    cmp rax, r13
    jne .bad
.entry:
    cmp r12, r13
    je .done
    lea rax, [r12 + 3]
    cmp rax, r13
    ja .bad
    movzx r14d, byte [r12]
    shl r14d, 8
    mov r14b, [r12 + 1]
    shl r14d, 8
    mov r14b, [r12 + 2]
    add r12, 3
    test r14d, r14d
    jz .bad
    lea rax, [r12 + r14 + 2]
    cmp rax, r13
    ja .bad
    mov rax, [rbx + TLS.nchain]
    cmp rax, CHAIN_MAX
    jae .skip
    inc qword [rbx + TLS.nchain]
    shl rax, 4
    mov [rbx + TLS.chain + rax + DERREF.ptr], r12
    mov [rbx + TLS.chain + rax + DERREF.len], r14
.skip:
    add r12, r14
    movzx eax, word [r12]                   ; extensions of this entry
    xchg al, ah
    lea r12, [r12 + rax + 2]
    cmp r12, r13
    ja .bad
    jmp .entry
.done:
    cmp qword [rbx + TLS.nchain], 0
    je .bad
    xor eax, eax
    jmp .out
.bad:
    call err_protocol
.out:
    pop r14
    pop r13
    pop r12
    ret

; check_chain(r13 = TLSOPT) -> 0 | -errno: parse the leaf and, unless told not
; to, verify the chain
check_chain:
    push r12
    lea rdi, [rbx + TLS.leaf]
    mov rsi, [rbx + TLS.chain + DERREF.ptr]
    mov rdx, [rbx + TLS.chain + DERREF.len]
    call x509_parse
    test rax, rax
    jnz .unparsed
    cmp qword [r13 + TLSOPT.verify], TLS_VERIFY_NONE
    je .ok
    lea r12, [rbx + TLS.vc]
    lea rax, [rbx + TLS.chain]
    mov [r12 + VC.chain], rax
    mov rax, [rbx + TLS.nchain]
    mov [r12 + VC.count], rax
    mov rax, [r13 + TLSOPT.store]
    test rax, rax
    jnz .have_store
    call store_default
    test rax, rax
    js .no_roots
.have_store:
    mov [r12 + VC.store], rax
    mov rax, [r13 + TLSOPT.name]
    mov [r12 + VC.host], rax
    mov rax, [r13 + TLSOPT.name_len]
    mov [r12 + VC.host_len], rax
    ; TLS_VERIFY_CA checks the chain, whatever the certificate is for
    cmp qword [r13 + TLSOPT.verify], TLS_VERIFY_CA
    jne .time
    mov qword [r12 + VC.host_len], VC_ANY_HOST
.time:
    call time_now
    mov [r12 + VC.now], rax
    mov rdi, r12
    call x509_verify_chain
    test rax, rax
    jz .ok
    mov rdi, rax
    call x509_message
    mov rcx, -EPERM
    call failure
    jmp .out
.no_roots:
    call err_roots
    jmp .out
.unparsed:
    mov edi, XE_PARSE
    call x509_message
    mov rcx, -EPERM
    call failure
    jmp .out
.ok:
    xor eax, eax
.out:
    pop r12
    ret

; certificate_verify(rsi = message, rdx = length) -> 0 | -errno
; Before the message itself joins the transcript.
certificate_verify:
    push r12
    push r13
    push r14
    mov r12, rsi
    mov r13, rdx
    cmp r13, 8
    jb .protocol
    movzx r14d, word [r12 + 4]              ; scheme
    ror r14w, 8
    movzx eax, word [r12 + 6]
    xchg al, ah                             ; signature length
    lea rax, [rax + 8]
    cmp rax, r13
    jne .protocol
    ; 64 spaces, the context string, a zero byte, the transcript hash
    lea rdi, [rbx + TLS.verify]
    mov al, ' '
    mov ecx, 64
    rep stosb
    lea rsi, [verify_context]
    mov edx, VERIFY_CONTEXT_LEN
    call mem_copy
    mov rdi, rax
    call transcript_hash
    lea rdi, [rbx + TLS.leaf]
    mov esi, r14d
    lea rdx, [rbx + TLS.verify]
    mov rcx, [rbx + TLS.hlen]
    add rcx, 64 + VERIFY_CONTEXT_LEN
    lea r8, [r12 + 8]
    lea r9, [r13 - 8]
    call x509_verify_scheme
    test rax, rax
    jz .out
    call err_proof
    jmp .out
.protocol:
    call err_protocol
.out:
    pop r14
    pop r13
    pop r12
    ret

; handshake(r13 = TLSOPT) -> 0 | -errno
handshake:
    push r12
    push r14
    push r15
    lea rdi, [rbx + TLS.private]
    mov esi, 32
    call random_bytes
    test rax, rax
    js .io
    lea rdi, [rbx + TLS.session]
    mov esi, 32
    call random_bytes
    test rax, rax
    js .io
    lea rdi, [rbx + TLS.public]
    lea rsi, [rbx + TLS.private]
    call x25519_base
.p256_key:                                  ; redrawn in the rare case it is >= n
    lea rdi, [rbx + TLS.p256_private]
    mov esi, 32
    call random_bytes
    test rax, rax
    js .io
    lea rdi, [rbx + TLS.p256_public]
    lea rsi, [rbx + TLS.p256_private]
    call p256_public
    test rax, rax
    jnz .p256_key

    ; a name that is an address is not sent
    mov rdi, [r13 + TLSOPT.name]
    mov rsi, [r13 + TLSOPT.name_len]
    call parse_ipv4
    xor r14d, r14d
    test rax, rax
    sets r14b
    cmp qword [r13 + TLSOPT.name_len], 0
    je .unnamed
    cmp qword [r13 + TLSOPT.name_len], 253
    ja .protocol
    jmp .hello
.unnamed:
    xor r14d, r14d
.hello:
    call client_hello
    mov edi, CT_HANDSHAKE
    lea rsi, [rbx + TLS.hs]
    mov rdx, [rbx + TLS.hello_len]
    call write_record
    test rax, rax
    js .out

    ; the ClientHello stays in .hs until the hash is known
    mov rax, [rbx + TLS.hello_len]
    mov [rbx + TLS.hs_len], rax
    mov [rbx + TLS.hs_pos], rax
    call hs_next
    test rax, rax
    js .out
    cmp eax, HS_SERVER_HELLO
    jne .protocol
    mov r15, rdx
    call server_hello
    test rax, rax
    js .out
    lea rdi, [rbx + TLS.transcript]
    mov rsi, [rbx + TLS.desc]
    call hash_init
    lea rdi, [rbx + TLS.transcript]
    lea rsi, [rbx + TLS.hs]
    mov rdx, [rbx + TLS.hello_len]
    call hash_update
    mov rdx, r15
    call hs_take
    mov rax, [rbx + TLS.hs_pos]             ; keys change on a record boundary
    cmp rax, [rbx + TLS.hs_len]
    jne .protocol

    lea rdi, [rbx + TLS.tmp]
    lea rdx, [rbx + TLS.shared]
    cmp qword [rbx + TLS.group], GROUP_P256
    je .p256
    lea rsi, [rbx + TLS.private]
    call x25519
    jmp .agreed
.p256:
    lea rsi, [rbx + TLS.p256_private]
    mov ecx, 65
    call p256_ecdh
.agreed:
    test rax, rax
    jnz .protocol

    ; the key schedule (RFC 8446, 7.1)
    lea rsi, [zeros]
    lea rcx, [zeros]
    mov r8, [rbx + TLS.hlen]
    lea r9, [rbx + TLS.early]
    call extract
    mov rdi, [rbx + TLS.desc]
    lea rsi, [zeros]
    xor edx, edx
    lea rcx, [rbx + TLS.hash]               ; the hash of nothing
    call hash_oneshot
    DERIVE early, l_derived, hash, master
    lea rsi, [rbx + TLS.master]
    lea rcx, [rbx + TLS.tmp]
    mov r8d, 32
    lea r9, [rbx + TLS.hs_secret]
    call extract
    lea rdi, [rbx + TLS.hash]
    call transcript_hash
    DERIVE hs_secret, l_c_hs, hash, c_hs
    DERIVE hs_secret, l_s_hs, hash, s_hs
    mov rdi, [rbx + TLS.desc]
    lea rsi, [zeros]
    xor edx, edx
    lea rcx, [rbx + TLS.hash]
    call hash_oneshot
    DERIVE hs_secret, l_derived, hash, tmp
    lea rsi, [rbx + TLS.tmp]
    lea rcx, [zeros]
    mov r8, [rbx + TLS.hlen]
    lea r9, [rbx + TLS.master]
    call extract
    lea rsi, [rbx + TLS.s_hs]
    xor edi, edi
    call set_keys

    call hs_next
    test rax, rax
    js .out
    cmp eax, HS_EXTENSIONS
    jne .protocol
    call hs_take

    mov qword [rbx + TLS.request], 0
    call hs_next
    test rax, rax
    js .out
    cmp eax, HS_CERT_REQUEST
    jne .certificate
    ; its context has to be echoed
    cmp rdx, 5
    jb .protocol
    movzx ecx, byte [rsi + 4]
    lea rax, [rcx + 5]
    cmp rax, rdx
    ja .protocol
    mov qword [rbx + TLS.request], 1
    mov [rbx + TLS.context_len], rcx
    push rdx
    lea rdi, [rbx + TLS.context]
    add rsi, 5
    mov rdx, rcx
    call mem_copy
    pop rdx
    call hs_take
    call hs_next
    test rax, rax
    js .out
.certificate:
    cmp eax, HS_CERTIFICATE
    jne .protocol
    mov r15, rdx
    call certificates
    test rax, rax
    js .out
    mov rdx, r15
    call hs_take
    call check_chain
    test rax, rax
    js .out

    call hs_next
    test rax, rax
    js .out
    cmp eax, HS_CERT_VERIFY
    jne .protocol
    mov r15, rdx
    call certificate_verify
    test rax, rax
    js .out
    mov rdx, r15
    call hs_take

    call hs_next
    test rax, rax
    js .out
    cmp eax, HS_FINISHED
    jne .protocol
    mov r15, rdx
    mov r12, rsi
    lea rax, [rdx - 4]
    cmp rax, [rbx + TLS.hlen]
    jne .protocol
    lea rsi, [rbx + TLS.s_hs]
    lea rdi, [rbx + TLS.hash]
    call finished_mac
    lea rdi, [rbx + TLS.hash]
    lea rsi, [r12 + 4]
    mov rdx, [rbx + TLS.hlen]
    call ct_eq
    test eax, eax
    jz .forged
    mov rdx, r15
    call hs_take
    mov rax, [rbx + TLS.hs_pos]
    cmp rax, [rbx + TLS.hs_len]
    jne .protocol
    ; all of it is read and hashed: our messages are built at the start of .hs
    mov qword [rbx + TLS.hs_len], 0
    mov qword [rbx + TLS.hs_pos], 0

    ; application secrets, from the transcript up to the server's Finished
    lea rdi, [rbx + TLS.hash]
    call transcript_hash
    DERIVE master, l_c_ap, hash, early      ; .early is free again
    DERIVE master, l_s_ap, hash, tmp

    ; our flight: ChangeCipherSpec, an empty Certificate if asked, Finished
    lea rsi, [rbx + TLS.verify]
    mov byte [rsi], 1
    mov edi, CT_CCS
    mov edx, 1
    call write_record
    test rax, rax
    js .out
    lea rsi, [rbx + TLS.c_hs]
    mov edi, 1
    call set_keys
    cmp qword [rbx + TLS.request], 0
    je .finish
    lea r12, [rbx + TLS.hs]
    add r12, [rbx + TLS.hs_len]
    mov r14, [rbx + TLS.context_len]
    lea eax, [r14 + 4]                      ; context length, context, empty list
    bswap eax
    or eax, HS_CERTIFICATE
    mov [r12], eax
    mov [r12 + 4], r14b
    lea rdi, [r12 + 5]
    lea rsi, [rbx + TLS.context]
    mov rdx, r14
    call mem_copy
    mov byte [rax], 0
    mov word [rax + 1], 0
    lea r15, [r14 + 8]                      ; message length
    lea rdi, [rbx + TLS.transcript]
    mov rsi, r12
    mov rdx, r15
    call hash_update
    mov edi, CT_HANDSHAKE
    mov rsi, r12
    mov rdx, r15
    call write_record
    test rax, rax
    js .out
.finish:
    lea r12, [rbx + TLS.hs]
    add r12, [rbx + TLS.hs_len]
    mov rax, [rbx + TLS.hlen]
    shl eax, 24
    or eax, HS_FINISHED
    mov [r12], eax
    lea rsi, [rbx + TLS.c_hs]
    lea rdi, [r12 + 4]
    call finished_mac
    mov edi, CT_HANDSHAKE
    mov rsi, r12
    mov rdx, [rbx + TLS.hlen]
    add rdx, 4
    call write_record
    test rax, rax
    js .out

    lea rsi, [rbx + TLS.early]
    mov edi, 1
    call set_keys
    lea rsi, [rbx + TLS.tmp]
    xor edi, edi
    call set_keys
    mov qword [rbx + TLS.hs_len], 0
    mov qword [rbx + TLS.hs_pos], 0
    mov qword [rbx + TLS.established], 1
    xor eax, eax
    jmp .out
.forged:
    call err_finished
    jmp .out
.io:
    call err_io
    jmp .out
.protocol:
    call err_protocol
.out:
    pop r15
    pop r14
    pop r12
    ret

; ------------------------------------------------------------- after that ----

; next_secret(rsi = current traffic secret, rdi = 0 read / 1 write): KeyUpdate
next_secret:
    push r12
    sub rsp, 64
    mov r12, rdi
    lea rdx, [l_update]
    lea rcx, [zeros]
    xor r8d, r8d
    mov r9, rsp
    mov r10, [rbx + TLS.hlen]
    call expand
    mov rsi, rsp
    mov rdi, r12
    call set_keys
    add rsp, 64
    pop r12
    ret

; post_handshake(rsi = handshake bytes, rdx = length) -> 0 | -errno
; Tickets are dropped; a KeyUpdate changes the keys.
post_handshake:
    push r12
    push r13
    sub rsp, 8
    mov r12, rdx
    mov rax, [rbx + TLS.hs_len]
    add rax, r12
    cmp rax, HS_MAX
    ja .protocol
    lea rdi, [rbx + TLS.hs]
    add rdi, [rbx + TLS.hs_len]
    call mem_copy
    add [rbx + TLS.hs_len], r12
.message:
    mov r12, [rbx + TLS.hs_len]
    sub r12, [rbx + TLS.hs_pos]
    test r12, r12
    jz .reset
    cmp r12, 4
    jb .partial
    lea r13, [rbx + TLS.hs]
    add r13, [rbx + TLS.hs_pos]
    mov eax, [r13]
    bswap eax
    and eax, 0xffffff
    cmp eax, HS_MAX - 4
    ja .protocol
    lea edx, [rax + 4]
    cmp r12, rdx
    jb .partial
    add [rbx + TLS.hs_pos], rdx
    cmp byte [r13], HS_TICKET
    je .message
    cmp byte [r13], HS_KEY_UPDATE
    jne .protocol
    cmp edx, 5
    jne .protocol
    cmp byte [r13 + 4], 1
    ja .protocol
    movzx r12d, byte [r13 + 4]              ; 1: the server wants ours changed
    mov rax, [rbx + TLS.hs_pos]             ; nothing may follow in this record
    cmp rax, [rbx + TLS.hs_len]
    jne .protocol
    lea rsi, [rbx + TLS.sec_r]
    xor edi, edi
    call next_secret
    test r12d, r12d
    jz .message
    mov dword [rbx + TLS.verify], 0x01000018 ; KeyUpdate, length 1
    mov byte [rbx + TLS.verify + 4], 0      ; not asking for another
    mov edi, CT_HANDSHAKE
    lea rsi, [rbx + TLS.verify]
    mov edx, 5
    call write_record
    test rax, rax
    js .out
    lea rsi, [rbx + TLS.sec_w]
    mov edi, 1
    call next_secret
    jmp .message
.reset:
    mov qword [rbx + TLS.hs_len], 0
    mov qword [rbx + TLS.hs_pos], 0
.partial:
    xor eax, eax
    jmp .out
.protocol:
    call err_protocol
.out:
    add rsp, 8
    pop r13
    pop r12
    ret

; ----------------------------------------------------------------- the API ----

; tls_open(fd, TLSOPT) -> the connection | -errno (tls_error says why)
; The fd stays the caller's.
FUNC tls_open
    push rbx
    push r12
    push r13
    mov r12, rdi
    mov r13, rsi
    mov qword [tls_alert_code], -1
    xor edi, edi
    mov esi, TLS_size
    mov edx, PROT_READ | PROT_WRITE
    mov r10d, MAP_PRIVATE | MAP_ANONYMOUS
    mov r8, -1
    xor r9d, r9d
    SYSCALL SYS_mmap
    test rax, rax
    js .no_memory
    mov rbx, rax
    mov [rbx + TLS.fd], r12
    call handshake
    test rax, rax
    js .fail
    mov rax, rbx
    jmp .out
.fail:
    mov r12, rax
    mov rdi, rbx
    mov esi, TLS_size
    SYSCALL SYS_munmap
    mov rax, r12
    jmp .out
.no_memory:
    lea rcx, [e_memory]
    mov [tls_error], rcx
    mov qword [tls_error_len], e_memory_len
.out:
    pop r13
    pop r12
    pop rbx
    ret

; tls_read(tls, buffer, length > 0) -> count | 0 at the end | -errno
; An end of stream without close_notify is -ECONNRESET: it may be truncated.
FUNC tls_read
    push rbx
    push r12
    push r13
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
.again:
    mov rax, [rbx + TLS.pt_len]
    test rax, rax
    jnz .give
    mov rax, [rbx + TLS.dead]
    test rax, rax
    jnz .out
    xor eax, eax
    cmp qword [rbx + TLS.eof], 0
    jne .out
    call read_record
    test rax, rax
    js .out
    cmp eax, CT_DATA
    je .data
    cmp eax, CT_HANDSHAKE
    je .handshake
    cmp eax, CT_ALERT
    jne .protocol
    cmp rdx, 2
    jne .protocol
    cmp byte [rsi + 1], 0                   ; close_notify
    jne .alert
    mov qword [rbx + TLS.eof], 1
    xor eax, eax
    jmp .out
.alert:
    call alert
    jmp .out
.handshake:
    call post_handshake
    test rax, rax
    js .out
    jmp .again
.data:
    mov [rbx + TLS.pt_ptr], rsi
    mov [rbx + TLS.pt_len], rdx
    jmp .again                              ; an empty record is skipped
.give:
    cmp rax, r13
    cmova rax, r13
    mov r13, rax
    mov rdi, r12
    mov rsi, [rbx + TLS.pt_ptr]
    mov rdx, rax
    call mem_copy
    add [rbx + TLS.pt_ptr], r13
    sub [rbx + TLS.pt_len], r13
    mov rax, r13
    jmp .out
.protocol:
    call err_protocol
.out:
    pop r13
    pop r12
    pop rbx
    ret

; tls_write(tls, data, length) -> 0 | -errno
FUNC tls_write
    push rbx
    push r12
    push r13
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
.next:
    mov rax, [rbx + TLS.dead]
    test rax, rax
    jnz .out
    xor eax, eax
    test r13, r13
    jz .out
    mov edx, RECORD_MAX
    cmp r13, rdx
    cmovb rdx, r13
    mov edi, CT_DATA
    mov rsi, r12
    add r12, rdx
    sub r13, rdx
    call write_record
    test rax, rax
    jz .next
.out:
    pop r13
    pop r12
    pop rbx
    ret

; tls_pending(tls) -> bytes already decrypted and not yet read
FUNC tls_pending
    mov rax, [rdi + TLS.pt_len]
    ret

; tls_close(tls): say goodbye and release the connection (not the fd)
FUNC tls_close
    push rbx
    push r12
    sub rsp, 8
    mov rbx, rdi
    cmp qword [rbx + TLS.dead], 0
    jne .unmap
    mov word [rbx + TLS.verify], 0x0001     ; warning, close_notify
    mov edi, CT_ALERT
    lea rsi, [rbx + TLS.verify]
    mov edx, 2
    call write_record
.unmap:
    mov rdi, rbx
    mov esi, TLS_size
    SYSCALL SYS_munmap
    add rsp, 8
    pop r12
    pop rbx
    ret
