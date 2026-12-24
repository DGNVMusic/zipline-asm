; One client connection, from accept to close.

%include "macros.inc"
%include "structs.inc"
%include "http.inc"

extern http_parse, http_send, route, mem_copy, arena_reset, time_mono_ms

%define IDLE_SECONDS      5         ; also bounds each read of a request
%define SEND_SECONDS      30
%define HEAD_DEADLINE_MS  30000     ; whole head, against trickling clients
%define LINGER_MS         2000

section .rodata
LSTR text_plain, "text/plain; charset=utf-8"
LSTR e400, "Bad Request"
LSTR e408, "Request Timeout"
LSTR e431, "Request Header Fields Too Large"
LSTR e501, "Not Implemented"
LSTR e505, "HTTP Version Not Supported"

section .bss align=8
request:  resb REQ_size             ; both sizes are multiples of 8
response: resb RES_size
input:    resb HTTP_MAX_HEAD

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

; send_error(fd, status): plain-text error, then the connection is closed
send_error:
    push rbx
    mov ebx, edi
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

    ; No route reads a body yet, so a request that has one ends the connection.
    xor eax, eax
    cmp qword [request + REQ.content_length], 0
    jg .set_close
    cmp qword [request + REQ.keep_alive], 0
    jne .closing_known
.set_close:
    mov eax, 1
.closing_known:
    mov [response + RES.close], rax

    lea rdi, [request]
    lea rsi, [response]
    mov rdx, r15
    call route

    mov edi, ebx
    lea rsi, [response]
    call http_send
    test rax, rax
    js .out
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
