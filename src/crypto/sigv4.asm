; AWS Signature Version 4, as S3 and its look-alikes check it.

%include "macros.inc"
%include "crypto.inc"
%include "s3.inc"

extern sha256_desc, hash_init, hash_update, hash_final
extern hmac, hmac_init, hmac_update, hmac_final, hex_encode, mem_copy

section .rodata
LSTR s_aws4, "AWS4"
LSTR s_algorithm, "AWS4-HMAC-SHA256", 10
LSTR s_request, "aws4_request"
LSTR s_newline, 10
LSTR s_slash, "/"

section .text

; FEED update routine, context, pointer, length
%macro FEED 4
    lea rdi, [%2]
    mov rsi, %3
    mov rdx, %4
    call %1
%endmacro
%macro LINE 2                       ; a literal
    lea rsi, [%2]
    mov edx, %2_len
    lea rdi, [%1]
    call hash_update
%endmacro

struc SV
    .ctx     resb HMACCTX_size      ; first for the canonical hash, then the MAC
    .key     resb 32                ; the signing key, as it is derived
    .hash    resb 64                ; hex of the canonical request's hash
    .digest  resb 32
    .secret  resb 4 + SIGV4_SECRET_MAX
    .pad     resb 4
endstruc

; sigv4_sign(SIGV4, out) -> 0 | -1: the signature, 64 hex digits
FUNC sigv4_sign
    push rbx
    push r12
    push r13
    sub rsp, SV_size + 16
    %assign SIZE SV_size + 16
    mov rbx, rdi                    ; the request
    mov r12, rsi                    ; out
    cmp qword [rbx + SIGV4.secret_len], SIGV4_SECRET_MAX
    ja .bad

    ; the canonical request's hash
    lea rdi, [rsp + SV.ctx]
    lea rsi, [sha256_desc]
    call hash_init
%macro PART 1
    FEED hash_update, rsp + SV.ctx, [rbx + SIGV4.%1], [rbx + SIGV4.%1_len]
    LINE rsp + SV.ctx, s_newline
%endmacro
    PART method
    PART path
    PART query
    PART headers                    ; its last line, then an empty one
    PART signed
    FEED hash_update, rsp + SV.ctx, [rbx + SIGV4.payload], [rbx + SIGV4.payload_len]
    lea rdi, [rsp + SV.ctx]
    lea rsi, [rsp + SV.digest]
    call hash_final
    lea rdi, [rsp + SV.hash]
    lea rsi, [rsp + SV.digest]
    mov edx, 32
    call hex_encode

    ; the signing key: date, region, service, "aws4_request"
    mov dword [rsp + SV.secret], 'AWS4'
    lea rdi, [rsp + SV.secret + 4]
    mov rsi, [rbx + SIGV4.secret]
    mov rdx, [rbx + SIGV4.secret_len]
    call mem_copy
%macro DERIVE 4                     ; key, key length, data, data length
    lea rdi, [sha256_desc]
    lea rsi, [%1]
    mov rdx, %2
    mov rcx, %3
    mov r8, %4
    lea r9, [rsp + SV.key]
    call hmac
%endmacro
    mov r13, [rbx + SIGV4.secret_len]
    add r13, 4
    DERIVE rsp + SV.secret, r13, [rbx + SIGV4.date], 8
    DERIVE rsp + SV.key, 32, [rbx + SIGV4.region], [rbx + SIGV4.region_len]
    DERIVE rsp + SV.key, 32, [rbx + SIGV4.service], [rbx + SIGV4.service_len]
    lea rax, [s_request]
    DERIVE rsp + SV.key, 32, rax, s_request_len

    ; the string to sign
    lea rdi, [rsp + SV.ctx]
    lea rsi, [sha256_desc]
    lea rdx, [rsp + SV.key]
    mov ecx, 32
    call hmac_init
%macro MAC 2
    FEED hmac_update, rsp + SV.ctx, %1, %2
%endmacro
%macro MACS 1
    lea rax, [%1]
    MAC rax, %1_len
%endmacro
    MACS s_algorithm
    MAC [rbx + SIGV4.date], 16
    MACS s_newline
    MAC [rbx + SIGV4.date], 8
    MACS s_slash
    MAC [rbx + SIGV4.region], [rbx + SIGV4.region_len]
    MACS s_slash
    MAC [rbx + SIGV4.service], [rbx + SIGV4.service_len]
    MACS s_slash
    MACS s_request
    MACS s_newline
    lea rax, [rsp + SV.hash]
    MAC rax, 64
    lea rdi, [rsp + SV.ctx]
    lea rsi, [rsp + SV.digest]
    call hmac_final
    mov rdi, r12
    lea rsi, [rsp + SV.digest]
    mov edx, 32
    call hex_encode
    xor eax, eax
    jmp .out
.bad:
    mov rax, -1
.out:
    add rsp, SV_size + 16
    pop r13
    pop r12
    pop rbx
    ret
