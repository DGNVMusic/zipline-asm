; An outgoing connection, plain or TLS, behind one read/write/close.
;
; A NET is filled by net_open and released by net_close. Failures return a
; negative errno and leave a sentence for the log in net_error.

%include "macros.inc"
%include "structs.inc"
%include "net.inc"

extern dns_resolve, send_all, tls_open, tls_read, tls_write, tls_close, tls_pending
extern tls_error, tls_error_len

%macro MESSAGE 2+
%1: db %2
%1_len equ $ - %1
%endmacro
section .rodata
MESSAGE e_resolve, "the host name could not be resolved"
MESSAGE e_refused, "the connection was refused"
MESSAGE e_timeout, "the connection timed out"
MESSAGE e_connect, "the host could not be reached"

section .bss align=8
global net_error, net_error_len
net_error:     resq 1
net_error_len: resq 1

section .text

; FAIL message: record why
%macro REASON 1
    lea rcx, [%1]
    mov [net_error], rcx
    mov qword [net_error_len], %1_len
%endmacro

; tcp_connect(address, port, timeout seconds) -> fd | -errno
; The timeout also bounds every later read and write.
FUNC tcp_connect
    push rbx
    push r12
    push r13
    sub rsp, 32                             ; sockaddr_in, then a timeval
    mov r12d, edi
    mov r13d, esi
    mov [rsp + 16], rdx
    mov qword [rsp + 24], 0

    mov edi, AF_INET
    mov esi, SOCK_STREAM | SOCK_CLOEXEC
    xor edx, edx
    SYSCALL SYS_socket
    test rax, rax
    js .unreachable
    mov rbx, rax
    mov rdi, rbx
    mov esi, SOL_SOCKET
    mov edx, SO_RCVTIMEO
    lea r10, [rsp + 16]
    mov r8d, 16
    SYSCALL SYS_setsockopt
    mov rdi, rbx
    mov esi, SOL_SOCKET
    mov edx, SO_SNDTIMEO
    lea r10, [rsp + 16]
    mov r8d, 16
    SYSCALL SYS_setsockopt

    mov word [rsp], AF_INET
    mov eax, r13d
    xchg al, ah
    mov [rsp + 2], ax
    mov [rsp + 4], r12d
    mov qword [rsp + 8], 0
    mov rdi, rbx
    mov rsi, rsp
    mov edx, 16
    SYSCALL SYS_connect
    test rax, rax
    jz .connected
    mov r12, rax
    mov rdi, rbx
    SYSCALL SYS_close
    mov rax, r12
    cmp rax, -EINPROGRESS                   ; what SO_SNDTIMEO expiring looks like
    je .timeout
    cmp rax, -ETIMEDOUT
    je .timeout
    cmp rax, -ECONNREFUSED
    jne .unreachable
    REASON e_refused
    jmp .out
.timeout:
    REASON e_timeout
    mov rax, -ETIMEDOUT
    jmp .out
.unreachable:
    REASON e_connect
    jmp .out
.connected:
    mov rax, rbx
.out:
    add rsp, 32
    pop r13
    pop r12
    pop rbx
    ret

; net_open(NET, port, timeout seconds, TLSOPT or 0 for plain, host, host length)
;   -> 0 | -errno
FUNC net_open
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov rbx, rdi
    mov r12, rsi                            ; port
    mov r13, rdx                            ; timeout
    mov r14, rcx                            ; TLSOPT
    mov qword [rbx + NET.fd], -1
    mov qword [rbx + NET.tls], 0
    mov rdi, r8
    mov rsi, r9
    call dns_resolve
    test rax, rax
    js .unresolved
    mov edi, eax
    mov rsi, r12
    mov rdx, r13
    call tcp_connect
    test rax, rax
    js .out
    mov [rbx + NET.fd], rax
    test r14, r14
    jz .ok
    mov rdi, rax
    mov rsi, r14
    call tls_open
    test rax, rax
    js .refused
    mov [rbx + NET.tls], rax
.ok:
    xor eax, eax
    jmp .out
.unresolved:
    REASON e_resolve
    jmp .out
.refused:
    mov r15, rax
    mov rax, [tls_error]
    mov [net_error], rax
    mov rax, [tls_error_len]
    mov [net_error_len], rax
    mov rdi, rbx
    call net_close
    mov rax, r15
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; tls_failed(rax = result of a TLS call): pass its sentence on
tls_failed:
    mov rcx, [tls_error]
    mov [net_error], rcx
    mov rcx, [tls_error_len]
    mov [net_error_len], rcx
    ret

; net_read(NET, buffer, length > 0) -> count | 0 at the end | -errno
FUNC net_read
    cmp qword [rdi + NET.tls], 0
    je .plain
    sub rsp, 8
    mov rdi, [rdi + NET.tls]
    call tls_read
    add rsp, 8
    test rax, rax
    js tls_failed
    ret
.plain:
    mov rdi, [rdi + NET.fd]
.again:
    SYSCALL SYS_read
    cmp rax, -EINTR
    je .again
    cmp rax, -EAGAIN
    je .timeout
    test rax, rax
    js .broken
    ret
.timeout:
    REASON e_timeout
    mov rax, -ETIMEDOUT
    ret
.broken:
    REASON e_connect
    ret

; net_write(NET, data, length) -> 0 | -errno
FUNC net_write
    sub rsp, 8
    cmp qword [rdi + NET.tls], 0
    je .plain
    mov rdi, [rdi + NET.tls]
    call tls_write
    test rax, rax
    jz .out
    call tls_failed
    jmp .out
.plain:
    mov rdi, [rdi + NET.fd]
    xor ecx, ecx
    call send_all
    test rax, rax
    jz .out
    REASON e_connect
.out:
    add rsp, 8
    ret

; net_pending(NET) -> bytes that can be read without touching the socket
FUNC net_pending
    xor eax, eax
    mov rdi, [rdi + NET.tls]
    test rdi, rdi
    jnz tls_pending
    ret

; net_close(NET): safe to call twice
FUNC net_close
    push rbx
    mov rbx, rdi
    mov rdi, [rbx + NET.tls]
    test rdi, rdi
    jz .socket
    call tls_close
    mov qword [rbx + NET.tls], 0
.socket:
    mov rdi, [rbx + NET.fd]
    cmp rdi, -1
    je .out
    SYSCALL SYS_close
    mov qword [rbx + NET.fd], -1
.out:
    pop rbx
    ret
