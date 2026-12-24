; Serialise a RES to a socket.

%include "macros.inc"
%include "structs.inc"
%include "http.inc"

extern sb_init, sb_put, sb_put_u64, time_now, time_fmt_http, send_all

%define RESPONSE_HEAD_MAX 1024

section .rodata
LSTR s_version, "HTTP/1.1 "
LSTR s_type, {13, 10, "content-type: "}
LSTR s_length, {13, 10, "content-length: "}
LSTR s_date, {13, 10, "date: "}
LSTR s_close, {13, 10, "connection: close", 13, 10, 13, 10}
LSTR s_keep, {13, 10, "connection: keep-alive", 13, 10, 13, 10}

LSTR r200, "200 OK"
LSTR r204, "204 No Content"
LSTR r400, "400 Bad Request"
LSTR r404, "404 Not Found"
LSTR r408, "408 Request Timeout"
LSTR r431, "431 Request Header Fields Too Large"
LSTR r500, "500 Internal Server Error"
LSTR r501, "501 Not Implemented"
LSTR r505, "505 HTTP Version Not Supported"

align 8
status_table:
%macro STATUS 1
    dq %1, r%1, r%1_len
%endmacro
    STATUS 200
    STATUS 204
    STATUS 400
    STATUS 404
    STATUS 408
    STATUS 431
    STATUS 501
    STATUS 505
    STATUS 500                  ; last: also the fallback for unknown codes
status_table_end:

section .bss
head:    resb RESPONSE_HEAD_MAX
head_sb: resb SB_size

section .text

%macro PUT 1
    lea rsi, [%1]
    mov edx, %1_len
    call sb_put
%endmacro

; http_send(fd, res) -> 0 | -errno
FUNC http_send
    push rbx
    push r12
    push r13
    mov r12d, edi               ; fd
    mov rbx, rsi                ; res

    lea rdi, [head_sb]
    lea rsi, [head]
    mov edx, RESPONSE_HEAD_MAX
    call sb_init
    PUT s_version

    mov rax, [rbx + RES.status]
    lea rcx, [status_table]
.find:
    cmp rax, [rcx]
    je .found
    add rcx, 24
    lea rdx, [status_table_end - 24]
    cmp rcx, rdx
    jb .find
.found:
    mov rsi, [rcx + 8]
    mov rdx, [rcx + 16]
    call sb_put

    PUT s_type
    mov rsi, [rbx + RES.ctype_ptr]
    mov rdx, [rbx + RES.ctype_len]
    call sb_put
    PUT s_length
    mov rsi, [rbx + RES.body_len]
    call sb_put_u64
    PUT s_date
    call time_now
    lea rdi, [head_sb]
    mov rsi, rax
    call time_fmt_http
    cmp qword [rbx + RES.close], 0
    je .keep
    PUT s_close
    jmp .send
.keep:
    PUT s_keep

.send:
    xor ecx, ecx                ; flags for the head
    xor r13d, r13d              ; body bytes to send
    cmp qword [rbx + RES.head_only], 0
    jne .send_head
    mov r13, [rbx + RES.body_len]
    test r13, r13
    jz .send_head
    mov ecx, MSG_MORE           ; let the body share the first segment
.send_head:
    mov edi, r12d
    lea rsi, [head]
    mov rdx, [head_sb + SB.len]
    call send_all
    test rax, rax
    js .out
    test r13, r13
    jz .out
    mov edi, r12d
    mov rsi, [rbx + RES.body_ptr]
    mov rdx, r13
    xor ecx, ecx
    call send_all
.out:
    pop r13
    pop r12
    pop rbx
    ret
