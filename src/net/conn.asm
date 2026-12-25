; One client connection, from accept to close.

%include "macros.inc"
%include "structs.inc"
%include "http.inc"

extern http_parse, http_send, route, mem_copy, arena_reset, time_mono_ms
extern response, res_reset, send_all, mem_eq_nocase
extern ds_reset

%define IDLE_SECONDS      5         ; also bounds each read of a request
%define SEND_SECONDS      30
%define HEAD_DEADLINE_MS  30000     ; whole head, against trickling clients
%define LINGER_MS         2000
%define BODY_SECONDS      30        ; longest silence inside a request body
%define BODY_GRACE_MS     60000     ; then at least 1 KB/s on average

section .rodata
LSTR text_plain, "text/plain; charset=utf-8"
LSTR h_expect, "expect"
LSTR v_continue, "100-continue"
LSTR s_continue, {"HTTP/1.1 100 Continue", 13, 10, 13, 10}
LSTR e400, "Bad Request"
LSTR e408, "Request Timeout"
LSTR e431, "Request Header Fields Too Large"
LSTR e501, "Not Implemented"
LSTR e505, "HTTP Version Not Supported"

section .bss align=8
global request
request:  resb REQ_size             ; a multiple of 8
input:    resb HTTP_MAX_HEAD

; the body of the current request
global body_left
sock:          resq 1
body_left:     resq 1               ; bytes of it not yet read
body_buffered: resq 1               ; of those, already in input: address
body_avail:    resq 1               ;                           and length
body_expect:   resq 1               ; 100 Continue still owed
body_start:    resq 1               ; time of the first read
body_seen:     resq 1

section .text

; set_timeout(fd, option, seconds)
set_timeout:
    sub rsp, 16                 ; struct timeval
    mov [rsp], rdx
    mov qword [rsp + 8], 0
    mov edx, esi
    mov esi, SOL_SOCKET
    mov r10, rsp
    mov r8d, 16
    SYSCALL SYS_setsockopt
    add rsp, 16
    ret

; linger_close(fd): half-close and discard what the client is still sending.
; Closing with unread input would reset the connection and could destroy the
; response before the client reads it. The caller closes the fd.
linger_close:
    push rbx
    push r12
    mov ebx, edi
    mov esi, SHUT_WR
    SYSCALL SYS_shutdown
    mov edi, ebx
    mov esi, SO_RCVTIMEO
    mov edx, 1
    call set_timeout
    call time_mono_ms
    lea r12, [rax + LINGER_MS]
.drain:
    mov edi, ebx
    lea rsi, [input]
    mov edx, HTTP_MAX_HEAD
    SYSCALL SYS_read
    test rax, rax
    jle .done
    call time_mono_ms
    cmp rax, r12
    jb .drain
.done:
    pop r12
    pop rbx
    ret

; body_read(dst, max) -> bytes read | 0 at the end of the body | -errno
FUNC body_read
    push rbx
    push r12
    push r13
    mov r12, rdi                ; dst
    mov r13, rsi                ; max
    mov rax, [body_left]
    test rax, rax
    jz .out
    cmp r13, rax
    cmova r13, rax

    cmp qword [body_start], 0
    jne .started
    call time_mono_ms
    mov [body_start], rax
    mov edi, [sock]
    mov esi, SO_RCVTIMEO
    mov edx, BODY_SECONDS
    call set_timeout
    cmp qword [body_expect], 0
    je .started
    mov qword [body_expect], 0
    mov edi, [sock]
    lea rsi, [s_continue]
    mov edx, s_continue_len
    xor ecx, ecx
    call send_all
    test rax, rax
    js .out
.started:
    cmp qword [body_avail], 0
    je .socket
    cmp r13, [body_avail]
    cmova r13, [body_avail]
    mov rdi, r12
    mov rsi, [body_buffered]
    mov rdx, r13
    call mem_copy
    add [body_buffered], r13
    sub [body_avail], r13
    jmp .got
.socket:
    mov rdi, [sock]
    mov rsi, r12
    mov rdx, r13
    SYSCALL SYS_read
    cmp rax, -EINTR
    je .socket
    cmp rax, -EAGAIN
    je .timeout
    test rax, rax
    js .out
    jz .closed
    mov r13, rax
    call time_mono_ms
    sub rax, [body_start]
    sub rax, BODY_GRACE_MS
    cmp rax, [body_seen]        ; a millisecond per byte received
    jg .timeout
.got:
    add [body_seen], r13
    sub [body_left], r13
    mov rax, r13
.out:
    pop r13
    pop r12
    pop rbx
    ret
.timeout:
    mov rax, -ETIMEDOUT
    jmp .out
.closed:
    mov rax, -ECONNRESET
    jmp .out

; expects_continue() -> 1 when the current request sent Expect: 100-continue
expects_continue:
    push rbx
    push r12
    xor r12d, r12d
.next:
    cmp r12, [request + REQ.header_count]
    jae .no
    imul rbx, r12, HDR_size
    lea rax, [request + REQ.headers]
    add rbx, rax
    mov rdi, [rbx + HDR.name_ptr]
    mov rsi, [rbx + HDR.name_len]
    lea rdx, [h_expect]
    mov ecx, h_expect_len
    call mem_eq_nocase
    test eax, eax
    jz .skip
    mov rdi, [rbx + HDR.val_ptr]
    mov rsi, [rbx + HDR.val_len]
    lea rdx, [v_continue]
    mov ecx, v_continue_len
    call mem_eq_nocase
    test eax, eax
    jnz .out
.skip:
    inc r12
    jmp .next
.no:
    xor eax, eax
.out:
    pop r12
    pop rbx
    ret

; send_error(fd, status): plain-text error, then the connection is closed
send_error:
    push rbx
    push r12
    mov ebx, edi
    mov r12, rsi
    call res_reset
    mov rsi, r12
    lea rax, [response]
    mov [rax + RES.status], rsi
    lea rcx, [text_plain]
    mov [rax + RES.ctype_ptr], rcx
    mov qword [rax + RES.ctype_len], text_plain_len
    mov qword [rax + RES.head_only], 0
    mov qword [rax + RES.close], 1
%macro ERROR_BODY 1
    cmp rsi, %1
    jne %%next
    lea rcx, [e%1]
    mov edx, e%1_len
    jmp .body
%%next:
%endmacro
    ERROR_BODY 408
    ERROR_BODY 431
    ERROR_BODY 501
    ERROR_BODY 505
    lea rcx, [e400]
    mov edx, e400_len
.body:
    mov [rax + RES.body_ptr], rcx
    mov [rax + RES.body_len], rdx
    mov edi, ebx
    mov rsi, rax
    call http_send
    mov edi, ebx
    call linger_close
    pop r12
    pop rbx
    ret

; conn_serve(fd, arena): handle requests until the connection ends.
; The caller closes the fd.
FUNC conn_serve
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov ebx, edi                ; fd
    mov r15, rsi                ; arena
    xor r12d, r12d              ; buffered bytes

    mov esi, SO_RCVTIMEO
    mov edx, IDLE_SECONDS
    call set_timeout
    mov edi, ebx
    mov esi, SO_SNDTIMEO
    mov edx, SEND_SECONDS
    call set_timeout

.next_request:
    xor r13d, r13d              ; head deadline, 0 until bytes arrive
    test r12, r12
    jz .read
    call time_mono_ms
    lea r13, [rax + HEAD_DEADLINE_MS]

.parse:
    lea rdi, [input]
    mov rsi, r12
    lea rdx, [request]
    call http_parse
    test rax, rax
    jg .handle
    js .reject
    call time_mono_ms
    cmp rax, r13
    jae .timeout

.read:
    mov edi, ebx
    lea rsi, [input]
    add rsi, r12
    mov edx, HTTP_MAX_HEAD
    sub rdx, r12                ; never 0: a full buffer is rejected above
    SYSCALL SYS_read
    cmp rax, -EINTR
    je .read
    test rax, rax
    jle .read_failed
    add r12, rax
    test r13, r13
    jnz .parse
    call time_mono_ms
    lea r13, [rax + HEAD_DEADLINE_MS]
    jmp .parse

.read_failed:
    cmp rax, -EAGAIN
    jne .out                    ; closed or broken
    test r12, r12
    jz .out                     ; idle keep-alive connection
.timeout:
    mov edi, ebx
    mov esi, 408
    call send_error
    jmp .out

.reject:
    neg rax
    mov rsi, rax
    mov edi, ebx
    call send_error
    jmp .out

.handle:
    mov r14, rax                ; consumed
    mov rdi, r15
    call arena_reset

    mov [sock], rbx
    mov rax, [request + REQ.content_length]
    xor ecx, ecx
    test rax, rax
    cmovs rax, rcx              ; absent: no body
    mov [body_left], rax
    mov qword [body_start], 0
    mov qword [body_seen], 0
    mov qword [body_expect], 0
    lea rcx, [input]
    add rcx, r14
    mov [body_buffered], rcx
    mov rcx, r12
    sub rcx, r14                ; bytes that arrived after the head
    cmp rcx, rax
    cmova rcx, rax
    mov [body_avail], rcx
    add r14, rcx                ; where a pipelined request would begin
    cmp qword [body_left], 0
    je .no_expect
    cmp qword [request + REQ.minor], 0
    je .no_expect
    call expects_continue
    mov [body_expect], rax
.no_expect:
    call res_reset

    mov rdi, r15
    call route

    ; An unread body would be taken for the next request: close instead.
    xor eax, eax
    cmp qword [body_left], 0
    jne .set_close
    cmp qword [request + REQ.keep_alive], 0
    jne .closing_known
.set_close:
    mov eax, 1
.closing_known:
    mov [response + RES.close], rax

    ; a body read from the socket leaves nothing buffered behind it
    mov edi, ebx
    mov esi, SO_RCVTIMEO
    mov edx, IDLE_SECONDS
    call set_timeout

    mov edi, ebx
    lea rsi, [response]
    call http_send
    test rax, rax
    js .out
    call ds_reset
    cmp qword [response + RES.close], 0
    jne .linger

    ; keep pipelined bytes
    lea rdi, [input]
    lea rsi, [input]
    add rsi, r14
    sub r12, r14
    mov rdx, r12
    call mem_copy
    jmp .next_request

.linger:
    mov edi, ebx
    call linger_close
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
