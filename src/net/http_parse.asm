; Strict HTTP/1.x request-head parser.
;
; Anything ambiguous is rejected rather than guessed at: bare LF, folded
; headers, space before the colon, repeated Host or Content-Length, and any
; Transfer-Encoding (chunked bodies arrive with uploads).
;
; Every scanning loop stops on CR or LF, and the head is known to end in
; CRLF CRLF before parsing starts, so no loop can run past it.

%include "macros.inc"
%include "http.inc"

extern mem_eq_nocase, parse_u64

section .rodata

; 1 for bytes allowed in a method or header name (RFC 9110 "token")
tchar:
%assign i 0
%rep 256
  %if (i >= '0' && i <= '9') || (i >= 'A' && i <= 'Z') || (i >= 'a' && i <= 'z') || i == '!' || i == '#' || i == '$' || i == 37 || i == '&' || i == 39 || i == '*' || i == '+' || i == '-' || i == '.' || i == '^' || i == '_' || i == 96 || i == '|' || i == '~'
    db 1
  %else
    db 0
  %endif
  %assign i i + 1
%endrep

LSTR h_content_length, "content-length"
LSTR h_transfer_encoding, "transfer-encoding"
LSTR h_host, "host"
LSTR h_connection, "connection"
LSTR t_close, "close"
LSTR t_keep_alive, "keep-alive"

%define F_HOST  1
%define F_CLOSE 2
%define F_KEEP  4

section .text

; IS_NAME name_literal: eax = 1 when the current header (rbp) has that name
%macro IS_NAME 1
    mov rdi, [rbp + HDR.name_ptr]
    mov rsi, [rbp + HDR.name_len]
    lea rdx, [%1]
    mov ecx, %1_len
    call mem_eq_nocase
    test eax, eax
%endmacro

; http_parse(buf, len, req)
;   -> > 0      bytes consumed by a complete request head
;      0        incomplete, read more
;      -status  reject with that HTTP status
FUNC http_parse
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    mov r12, rdi                ; buf
    mov r14, rdx                ; req
    mov r8, rsi                 ; len
    xor ebx, ebx                ; offset

    ; Ignore empty lines ahead of the request line.
.skip_blank:
    lea rax, [rbx + 2]
    cmp rax, r8
    ja .find_end
    cmp word [r12 + rbx], 0x0a0d
    jne .find_end
    add rbx, 2
    jmp .skip_blank

    ; Find the CRLF CRLF that ends the head, rejecting bare LF on the way.
.find_end:
    mov rcx, rbx
.scan:
    cmp rcx, r8
    jae .unterminated
    cmp byte [r12 + rcx], 10
    jne .scan_next
    cmp rcx, rbx
    je .bad_request
    cmp byte [r12 + rcx - 1], 13
    jne .bad_request
    mov rax, rcx
    sub rax, rbx
    cmp rax, 3
    jb .scan_next
    cmp byte [r12 + rcx - 2], 10
    je .found_end
.scan_next:
    inc rcx
    jmp .scan
.unterminated:
    cmp r8, HTTP_MAX_HEAD
    jae .too_large
    xor eax, eax
    jmp .out

.found_end:
    lea r13, [rcx + 1]          ; end of head
    cmp r13, HTTP_MAX_HEAD
    ja .too_large

    mov qword [r14 + REQ.content_length], -1
    mov qword [r14 + REQ.header_count], 0
    xor r15d, r15d              ; F_ flags

    ; --- method
    lea rax, [r12 + rbx]
    mov [r14 + REQ.method_ptr], rax
    mov rcx, rbx
    lea rsi, [tchar]
.method:
    movzx eax, byte [r12 + rbx]
    cmp byte [rsi + rax], 0
    je .method_end
    inc rbx
    jmp .method
.method_end:
    mov rax, rbx
    sub rax, rcx
    jz .bad_request
    cmp rax, 16
    ja .bad_request
    mov [r14 + REQ.method_len], rax
    cmp byte [r12 + rbx], ' '
    jne .bad_request
    inc rbx

    ; --- target: visible ASCII, origin form or "*"
    lea rax, [r12 + rbx]
    mov [r14 + REQ.target_ptr], rax
    mov rcx, rbx
    mov rdx, -1                 ; offset of the first '?'
.target:
    movzx eax, byte [r12 + rbx]
    lea esi, [rax - 0x21]
    cmp esi, 0x7e - 0x21
    ja .target_end
    cmp eax, '?'
    jne .target_next
    cmp rdx, -1
    jne .target_next
    mov rdx, rbx
.target_next:
    inc rbx
    jmp .target
.target_end:
    mov rax, rbx
    sub rax, rcx
    jz .bad_request
    mov [r14 + REQ.target_len], rax
    cmp rdx, -1
    je .path_is_target
    mov rax, rdx
    sub rax, rcx
.path_is_target:
    mov [r14 + REQ.path_len], rax
    cmp byte [r12 + rcx], '/'
    je .target_ok
    cmp byte [r12 + rcx], '*'
    jne .bad_request
    cmp qword [r14 + REQ.target_len], 1
    jne .bad_request
.target_ok:
    cmp byte [r12 + rbx], ' '
    jne .bad_request
    inc rbx

    ; --- "HTTP/x.y" CRLF
    mov rax, r13
    sub rax, rbx
    cmp rax, 10
    jb .bad_request
    cmp dword [r12 + rbx], "HTTP"
    jne .bad_request
    cmp byte [r12 + rbx + 4], '/'
    jne .bad_request
    movzx eax, byte [r12 + rbx + 5]
    sub eax, '0'
    cmp eax, 9
    ja .bad_request
    cmp byte [r12 + rbx + 6], '.'
    jne .bad_request
    movzx ecx, byte [r12 + rbx + 7]
    sub ecx, '0'
    cmp ecx, 9
    ja .bad_request
    cmp word [r12 + rbx + 8], 0x0a0d
    jne .bad_request
    cmp eax, 1
    jne .bad_version
    cmp ecx, 1
    ja .bad_version
    mov [r14 + REQ.minor], rcx
    add rbx, 10

    ; --- headers
.header:
    cmp byte [r12 + rbx], 13
    je .headers_done
    cmp qword [r14 + REQ.header_count], HTTP_MAX_HEADERS
    jae .too_large
    imul rbp, [r14 + REQ.header_count], HDR_size
    lea rbp, [r14 + rbp + REQ.headers]

    lea rax, [r12 + rbx]
    mov [rbp + HDR.name_ptr], rax
    mov rcx, rbx
    lea rsi, [tchar]
.name:
    movzx eax, byte [r12 + rbx]
    cmp byte [rsi + rax], 0
    je .name_end
    inc rbx
    jmp .name
.name_end:
    mov rax, rbx
    sub rax, rcx
    jz .bad_request             ; also catches folded lines
    mov [rbp + HDR.name_len], rax
    cmp byte [r12 + rbx], ':'
    jne .bad_request
    inc rbx
.leading_space:
    cmp byte [r12 + rbx], ' '
    je .leading_skip
    cmp byte [r12 + rbx], 9
    jne .value_start
.leading_skip:
    inc rbx
    jmp .leading_space
.value_start:
    mov rcx, rbx
.value:
    movzx eax, byte [r12 + rbx]
    cmp eax, 9
    je .value_next
    cmp eax, 32
    jb .value_end
    cmp eax, 127
    je .value_end
.value_next:
    inc rbx
    jmp .value
.value_end:
    cmp word [r12 + rbx], 0x0a0d
    jne .bad_request
    mov rdx, rbx                ; end of value
    add rbx, 2
.trailing_space:
    cmp rdx, rcx
    jbe .value_trimmed
    cmp byte [r12 + rdx - 1], ' '
    je .trailing_skip
    cmp byte [r12 + rdx - 1], 9
    jne .value_trimmed
.trailing_skip:
    dec rdx
    jmp .trailing_space
.value_trimmed:
    lea rax, [r12 + rcx]
    mov [rbp + HDR.val_ptr], rax
    sub rdx, rcx
    mov [rbp + HDR.val_len], rdx
    inc qword [r14 + REQ.header_count]

    IS_NAME h_content_length
    jz .not_content_length
    cmp qword [r14 + REQ.content_length], -1
    jne .bad_request
    mov rdi, [rbp + HDR.val_ptr]
    mov rsi, [rbp + HDR.val_len]
    call parse_u64
    test rax, rax
    js .bad_request
    mov [r14 + REQ.content_length], rax
    jmp .header
.not_content_length:
    IS_NAME h_transfer_encoding
    jnz .not_implemented
    IS_NAME h_host
    jz .not_host
    test r15d, F_HOST
    jnz .bad_request
    or r15d, F_HOST
    jmp .header
.not_host:
    IS_NAME h_connection
    jz .header

    ; comma-separated connection options
    mov rbp, [rbp + HDR.val_ptr]            ; cursor
    imul rax, [r14 + REQ.header_count], HDR_size
    mov rax, [r14 + rax + REQ.headers - HDR_size + HDR.val_len]
    add rax, rbp
    push rax                                ; end
.option:
    cmp rbp, [rsp]
    jae .options_done
    cmp byte [rbp], ' '
    je .option_skip
    cmp byte [rbp], 9
    je .option_skip
    cmp byte [rbp], ','
    je .option_skip
    mov rcx, rbp
.option_scan:
    cmp rcx, [rsp]
    jae .option_end
    cmp byte [rcx], ','
    je .option_end
    cmp byte [rcx], ' '
    je .option_end
    cmp byte [rcx], 9
    je .option_end
    inc rcx
    jmp .option_scan
.option_end:
    push rcx
    mov rsi, rcx
    sub rsi, rbp
    mov rdi, rbp
    lea rdx, [t_close]
    mov ecx, t_close_len
    call mem_eq_nocase
    test eax, eax
    jz .check_keep
    or r15d, F_CLOSE
.check_keep:
    mov rsi, [rsp]
    sub rsi, rbp
    mov rdi, rbp
    lea rdx, [t_keep_alive]
    mov ecx, t_keep_alive_len
    call mem_eq_nocase
    test eax, eax
    jz .option_next
    or r15d, F_KEEP
.option_next:
    pop rbp
    jmp .option
.option_skip:
    inc rbp
    jmp .option
.options_done:
    add rsp, 8
    jmp .header

.headers_done:
    lea rax, [rbx + 2]
    cmp rax, r13
    jne .bad_request

    cmp qword [r14 + REQ.minor], 1
    jne .http10
    test r15d, F_HOST
    jz .bad_request
    xor eax, eax
    test r15d, F_CLOSE
    setz al
    jmp .store_keep
.http10:
    xor eax, eax
    mov ecx, r15d
    and ecx, F_CLOSE | F_KEEP
    cmp ecx, F_KEEP
    sete al
.store_keep:
    mov [r14 + REQ.keep_alive], rax
    mov rax, r13
    jmp .out

.bad_request:
    mov rax, -400
    jmp .out
.too_large:
    mov rax, -431
    jmp .out
.not_implemented:
    mov rax, -501
    jmp .out
.bad_version:
    mov rax, -505
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret
