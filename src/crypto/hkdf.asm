; HKDF (RFC 5869) and the labelled form TLS 1.3 uses (RFC 8446, section 7.1).

%include "macros.inc"
%include "crypto.inc"

extern hmac, hmac_init, hmac_update, hmac_final, mem_copy

struc HX
    .mac    resb HMACCTX_size
    .t      resb HASH_MAX_DIGEST
    .count  resq 1
    .pad    resq 1
endstruc

section .text

; hkdf_extract(desc, salt, salt_len, ikm, ikm_len, out): out is one digest
FUNC hkdf_extract
    jmp hmac

; hkdf_expand(desc, prk, info, info_len, out, out_len)
; The key is one digest long; out_len is at most 255 digests.
FUNC hkdf_expand
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    sub rsp, HX_size + 8
    mov rbx, rdi                    ; descriptor
    mov rbp, rsi                    ; key
    mov r12, rdx                    ; info
    mov r13, rcx
    mov r14, r8                     ; out
    mov r15, r9                     ; still wanted
    mov qword [rsp + HX.count], 0
.block:
    test r15, r15
    jz .done
    lea rdi, [rsp + HX.mac]
    mov rsi, rbx
    mov rdx, rbp
    mov rcx, [rbx + HASHDESC.digest]
    call hmac_init
    cmp qword [rsp + HX.count], 0
    je .info
    lea rdi, [rsp + HX.mac]
    lea rsi, [rsp + HX.t]
    mov rdx, [rbx + HASHDESC.digest]
    call hmac_update
.info:
    lea rdi, [rsp + HX.mac]
    mov rsi, r12
    mov rdx, r13
    call hmac_update
    inc qword [rsp + HX.count]
    lea rdi, [rsp + HX.mac]
    lea rsi, [rsp + HX.count]       ; its low byte
    mov edx, 1
    call hmac_update
    lea rdi, [rsp + HX.mac]
    lea rsi, [rsp + HX.t]
    call hmac_final
    mov rdx, [rbx + HASHDESC.digest]
    cmp rdx, r15
    cmova rdx, r15
    sub r15, rdx
    mov rdi, r14
    add r14, rdx
    lea rsi, [rsp + HX.t]
    call mem_copy
    jmp .block
.done:
    add rsp, HX_size + 8
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

; tls_expand_label(rdi = desc, rsi = secret, rdx = label, rcx = context,
;                  r8 = context length, r9 = out, r10 = out length)
; The label is a counted string without the "tls13 " prefix; it and the context
; are at most 64 bytes each.
FUNC tls_expand_label
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 160                    ; HkdfLabel
    mov rbx, rdi
    mov r12, rsi
    mov r13, rcx                    ; context
    mov r14, r8
    mov r15, r9                     ; out

    mov eax, r10d
    xchg al, ah
    mov [rsp], ax
    movzx ecx, byte [rdx]           ; label length
    lea eax, [rcx + 6]
    mov [rsp + 2], al
    mov dword [rsp + 3], "tls1"
    mov word [rsp + 7], "3 "
    lea rdi, [rsp + 9]
    lea rsi, [rdx + 1]
    mov rdx, rcx
    mov [rsp + 152], r10
    call mem_copy
    mov [rax], r14b
    lea rdi, [rax + 1]
    mov rsi, r13
    mov rdx, r14
    call mem_copy

    mov rcx, rax
    sub rcx, rsp                    ; info length
    mov rdi, rbx
    mov rsi, r12
    mov rdx, rsp
    mov r8, r15
    mov r9, [rsp + 152]
    call hkdf_expand
    add rsp, 160
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
