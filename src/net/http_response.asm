; Serialise the response to a socket. There is one request at a time per
; process, so the extra header lines and the response itself are globals.

%include "macros.inc"
%include "structs.inc"
%include "http.inc"

extern sb_init, sb_put, sb_put_u64, time_now, time_fmt_http, send_all

%define RESPONSE_HEAD_MAX (RES_EXTRA_MAX + 1024)

section .rodata
LSTR s_version, "HTTP/1.1 "
LSTR s_type, {13, 10, "content-type: "}
LSTR s_length, {13, 10, "content-length: "}
LSTR s_date, {13, 10, "date: "}
LSTR s_close, {13, 10, "connection: close", 13, 10, 13, 10}
LSTR s_keep, {13, 10, "connection: keep-alive", 13, 10, 13, 10}
LSTR s_crlf, {13, 10}
LSTR s_colon, ": "

%macro REASON 2+
LSTR r%1, %2
%endmacro
REASON 200, "200 OK"
REASON 204, "204 No Content"
REASON 206, "206 Partial Content"
REASON 301, "301 Moved Permanently"
REASON 302, "302 Found"
REASON 303, "303 See Other"
REASON 400, "400 Bad Request"
REASON 401, "401 Unauthorized"
REASON 403, "403 Forbidden"
REASON 404, "404 Not Found"
REASON 408, "408 Request Timeout"
REASON 410, "410 Gone"
REASON 413, "413 Payload Too Large"
REASON 415, "415 Unsupported Media Type"
REASON 416, "416 Range Not Satisfiable"
REASON 431, "431 Request Header Fields Too Large"
REASON 429, "429 Too Many Requests"
REASON 500, "500 Internal Server Error"
REASON 501, "501 Not Implemented"
REASON 505, "505 HTTP Version Not Supported"

align 8
status_table:
%macro STATUS 1
    dq %1, r%1, r%1_len
%endmacro
%assign i 0
%rep 19
  %assign code 200
  %if i == 1
    %assign code 204
  %elif i == 2
    %assign code 206
  %elif i == 3
    %assign code 301
  %elif i == 4
    %assign code 302
  %elif i == 5
    %assign code 303
  %elif i == 6
    %assign code 400
  %elif i == 7
    %assign code 401
  %elif i == 8
    %assign code 403
  %elif i == 9
    %assign code 404
  %elif i == 10
    %assign code 408
  %elif i == 11
    %assign code 413
  %elif i == 12
    %assign code 415
  %elif i == 13
    %assign code 416
  %elif i == 14
    %assign code 431
  %elif i == 15
    %assign code 501
  %elif i == 16
    %assign code 505
  %elif i == 17
    %assign code 429
  %elif i == 18
    %assign code 410
  %endif
    STATUS code
  %assign i i + 1
%endrep
    STATUS 500                  ; last: also the fallback for unknown codes
status_table_end:

section .bss
global res_extra, response
response:  resb RES_size
res_extra: resb RES_EXTRA_MAX
head:      resb RESPONSE_HEAD_MAX
head_sb:   resb SB_size
offset:    resq 1

section .text

%macro PUT 1
    lea rsi, [%1]
    mov edx, %1_len
    call sb_put
%endmacro

; res_reset(): an empty 200 response
FUNC res_reset
    lea rdi, [response]
    mov ecx, RES_size / 8
    xor eax, eax
    rep stosq
    mov qword [response + RES.status], 200
    mov qword [response + RES.file_fd], -1
    ret

; res_close_file(): drop a file body that was opened but will not be sent
FUNC res_close_file
    mov rdi, [response + RES.file_fd]
    test rdi, rdi
    js .out
    SYSCALL SYS_close
    mov qword [response + RES.file_fd], -1
.out:
    ret

; res_header(name, name_len, value, value_len)
; A value that could end the line (CR, LF, NUL) is dropped with its header.
FUNC res_header
    push rbx
    push r12
    push r13
    push r14
    sub rsp, SB_size + 8
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    mov r14, rcx
    xor eax, eax
.check:
    cmp rax, r14
    jae .checked
    movzx ecx, byte [r13 + rax]
    inc rax
    cmp ecx, 13
    je .out
    cmp ecx, 10
    je .out
    test ecx, ecx
    jz .out
    jmp .check
.checked:
    mov rax, [response + RES.extra_len]
    lea rcx, [r12 + r14 + 4]
    add rcx, rax
    cmp rcx, RES_EXTRA_MAX
    ja .out
    lea rsi, [res_extra]
    add rsi, rax
    mov rdx, RES_EXTRA_MAX
    sub rdx, rax
    mov rdi, rsp
    call sb_init
    mov rsi, rbx
    mov rdx, r12
    call sb_put
    PUT s_colon
    mov rsi, r13
    mov rdx, r14
    call sb_put
    PUT s_crlf
    mov rax, [rsp + SB.len]
    add [response + RES.extra_len], rax
.out:
    add rsp, SB_size + 8
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; http_send(fd, res) -> 0 | -errno          (a file body is closed afterwards)
FUNC http_send
    push rbx
    push r12
    push r13
    push r14
    push r15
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

    cmp qword [rbx + RES.ctype_len], 0
    je .no_type
    PUT s_type
    mov rsi, [rbx + RES.ctype_ptr]
    mov rdx, [rbx + RES.ctype_len]
    call sb_put
.no_type:
    mov r14, [rbx + RES.body_len]
    cmp qword [rbx + RES.stream], 0
    jne .sliced
    cmp qword [rbx + RES.file_fd], 0
    jl .length_known
.sliced:
    mov r14, [rbx + RES.file_len]
.length_known:
    PUT s_length
    mov rsi, r14
    call sb_put_u64
    PUT s_date
    call time_now
    lea rdi, [head_sb]
    mov rsi, rax
    call time_fmt_http
    PUT s_crlf
    mov rsi, res_extra
    mov rdx, [rbx + RES.extra_len]
    call sb_put
    ; the connection header ends the head; its leading CRLF is already there
    cmp qword [rbx + RES.close], 0
    je .keep
    lea rsi, [s_close + 2]
    mov edx, s_close_len - 2
    jmp .connection
.keep:
    lea rsi, [s_keep + 2]
    mov edx, s_keep_len - 2
.connection:
    call sb_put

    xor ecx, ecx                ; flags for the head
    xor r13d, r13d              ; body bytes to send
    cmp qword [rbx + RES.head_only], 0
    jne .send_head
    mov r13, r14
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
    jz .ok
    cmp qword [rbx + RES.stream], 0
    je .fixed
    mov edi, r12d
    mov rsi, [rbx + RES.stream_arg]
    call [rbx + RES.stream]
    jmp .out
.fixed:
    cmp qword [rbx + RES.file_fd], 0
    jge .file
    mov edi, r12d
    mov rsi, [rbx + RES.body_ptr]
    mov rdx, r13
    xor ecx, ecx
    call send_all
    jmp .out

.file:
    mov rax, [rbx + RES.file_off]
    mov [offset], rax
.chunk:
    mov edi, r12d
    mov rsi, [rbx + RES.file_fd]
    lea rdx, [offset]
    mov r10, r13
    SYSCALL SYS_sendfile
    cmp rax, -EINTR
    je .chunk
    test rax, rax
    js .out
    jz .short                   ; the file is shorter than it was
    sub r13, rax
    jnz .chunk
.ok:
    xor eax, eax
    jmp .out
.short:
    mov rax, -EIO
.out:
    mov r15, rax
    call res_close_file
    mov rax, r15
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
