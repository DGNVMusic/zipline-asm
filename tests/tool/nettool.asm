; Test-only front end to the outgoing network code.
;
;   nettool tls HOST PORT MODE [CA-FILE]
;       MODE is full, ca or none. Sends stdin over TLS and prints what comes
;       back; on failure prints the reason to stderr and exits 1.
;   nettool http METHOD URL [HEADER-LINE] [REDIRECTS]
;       Sends stdin as the body, if there is any; prints the status, a space
;       and the body length on one line, then the body.
;
;   nettool resolve NAME [HOSTS-FILE RESOLV-FILE PORT]
;       prints the address, or "error <errno>"; exit status 1 on failure

%include "macros.inc"
%include "net.inc"
%include "client.inc"

extern write_all, cstr_len, parse_u64, fmt_u64, env_init, log_init
extern dns_resolve, dns_hosts_path, dns_resolv_path, dns_port
extern tcp_connect, net_open, net_read, net_write, net_close, net_error, net_error_len
extern tls_alert_code, store_new, store_add_file
extern http_fetch, mem_copy

section .rodata
LSTR s_error, "error "
LSTR s_usage, "usage: nettool resolve|tls|http ...", 10
newline: db 10

section .bss align=16
global tool_argc, tool_argv
tool_argc: resq 1
tool_argv: resq 1
line:      resb 256
conn:      resb NET_size
opt:       resb TLSOPT_size
buffer:    resb 65536
fetch:     resb FETCH_size
header:    resb 4096
big:       resb 4 << 20

section .text

; arg(n) -> rax = argument n (0 when there is none), rdx = its length
arg:
    xor eax, eax
    xor edx, edx
    cmp rdi, [tool_argc]
    jae .done
    mov rax, [tool_argv]
    mov rax, [rax + 8 * rdi]
    push rax
    mov rdi, rax
    call cstr_len
    mov rdx, rax
    pop rax
.done:
    ret

; fail(rax = -errno): "error N" and exit status 1
fail:
    neg rax
    mov rbx, rax
    mov edi, 1
    lea rsi, [s_error]
    mov edx, s_error_len
    call write_all
    lea rdi, [line]
    mov rsi, rbx
    call fmt_u64
    mov byte [rax], 10
    lea rdx, [rax + 1]
    lea rsi, [line]
    sub rdx, rsi
    mov edi, 1
    call write_all
    mov edi, 1
    SYSCALL SYS_exit_group

resolve:
    mov edi, 3
    call arg
    test rax, rax
    jz .defaults
    mov [dns_hosts_path], rax
    mov edi, 4
    call arg
    mov [dns_resolv_path], rax
    mov edi, 5
    call arg
    mov rdi, rax
    mov rsi, rdx
    call parse_u64
    mov [dns_port], rax
.defaults:
    mov edi, 2
    call arg
    mov rdi, rax
    mov rsi, rdx
    call dns_resolve
    test rax, rax
    js fail
    mov ebx, eax                    ; network order: the first octet is low
    lea r12, [line]
    mov r13d, 4
.octet:
    mov rdi, r12
    movzx esi, bl
    call fmt_u64
    mov byte [rax], '.'
    lea r12, [rax + 1]
    shr ebx, 8
    dec r13d
    jnz .octet
    mov byte [r12 - 1], 10
    lea rsi, [line]
    mov rdx, r12
    sub rdx, rsi
    mov edi, 1
    call write_all
    xor edi, edi
    SYSCALL SYS_exit_group

; net_fail: the sentence on stderr, exit status 1
net_fail:
    mov edi, 2
    mov rsi, [net_error]
    mov rdx, [net_error_len]
    call write_all
    mov edi, 2
    lea rsi, [newline]
    mov edx, 1
    call write_all
    mov edi, 1
    SYSCALL SYS_exit_group

tls:
    mov edi, 4
    call arg
    test rax, rax
    jz usage
    mov ecx, TLS_VERIFY_FULL
    cmp byte [rax], 'f'
    je .mode
    mov ecx, TLS_VERIFY_CA
    cmp byte [rax], 'c'
    je .mode
    mov ecx, TLS_VERIFY_NONE
.mode:
    mov [opt + TLSOPT.verify], rcx
    mov edi, 5
    call arg
    test rax, rax
    jz .named
    mov r12, rax
    call store_new
    test rax, rax
    js fail
    mov [opt + TLSOPT.store], rax
    mov rdi, rax
    mov rsi, r12
    call store_add_file
    test rax, rax
    js fail
.named:
    mov edi, 3
    call arg
    mov rdi, rax
    mov rsi, rdx
    call parse_u64
    mov r12, rax
    mov edi, 2
    call arg
    mov [opt + TLSOPT.name], rax
    mov [opt + TLSOPT.name_len], rdx
    lea rdi, [conn]
    mov rsi, r12
    mov r8, rax
    mov r9, rdx
    mov edx, 10
    lea rcx, [opt]
    call net_open
    test rax, rax
    js net_fail
.input:
    xor edi, edi
    lea rsi, [buffer]
    mov edx, 65536
    xor eax, eax                    ; SYS_read
    syscall
    test rax, rax
    jle .output
    lea rdi, [conn]
    lea rsi, [buffer]
    mov rdx, rax
    call net_write
    test rax, rax
    js net_fail
    jmp .input
.output:
    lea rdi, [conn]
    lea rsi, [buffer]
    mov edx, 7001                   ; not a multiple of the record size
    call net_read
    test rax, rax
    js net_fail
    jz .done
    mov rdx, rax
    mov edi, 1
    lea rsi, [buffer]
    call write_all
    jmp .output
.done:
    lea rdi, [conn]
    call net_close
    xor edi, edi
    SYSCALL SYS_exit_group

http:
    mov edi, 2
    call arg
    mov [fetch + FETCH.method], rax
    mov [fetch + FETCH.method_len], rdx
    mov edi, 3
    call arg
    test rax, rax
    jz usage
    mov [fetch + FETCH.url], rax
    mov [fetch + FETCH.url_len], rdx
    mov edi, 4
    call arg
    test rdx, rdx
    jz .redirects
    lea rdi, [header]
    mov rsi, rax
    call mem_copy
    mov word [rax], 0x0a0d
    add rax, 2
    lea rcx, [header]
    mov [fetch + FETCH.headers], rcx
    sub rax, rcx
    mov [fetch + FETCH.headers_len], rax
.redirects:
    mov edi, 5
    call arg
    test rax, rax
    jz .body
    mov rdi, rax
    mov rsi, rdx
    call parse_u64
    mov [fetch + FETCH.redirects], rax
.body:
    xor r12d, r12d                  ; bytes of body
.input:
    xor edi, edi
    lea rsi, [big]
    add rsi, r12
    mov edx, 2 << 20
    sub rdx, r12
    xor eax, eax                    ; SYS_read
    syscall
    test rax, rax
    jle .send
    add r12, rax
    jmp .input
.send:
    test r12, r12
    jz .call
    lea rax, [big]
    mov [fetch + FETCH.body], rax
    mov [fetch + FETCH.body_len], r12
.call:
    lea rax, [big + (2 << 20)]
    mov [fetch + FETCH.out], rax
    mov qword [fetch + FETCH.out_cap], 2 << 20
    mov qword [fetch + FETCH.timeout], 10
    lea rdi, [fetch]
    call http_fetch
    test rax, rax
    js net_fail
    mov rsi, rax
    lea rdi, [line]
    call fmt_u64
    mov byte [rax], ' '
    lea rdi, [rax + 1]
    mov rsi, [fetch + FETCH.out_len]
    call fmt_u64
    mov byte [rax], 10
    lea rdx, [rax + 1]
    lea rsi, [line]
    sub rdx, rsi
    mov edi, 1
    call write_all
    mov edi, 1
    mov rsi, [fetch + FETCH.out]
    mov rdx, [fetch + FETCH.out_len]
    call write_all
    xor edi, edi
    SYSCALL SYS_exit_group

usage:
    mov edi, 2
    lea rsi, [s_usage]
    mov edx, s_usage_len
    call write_all
    mov edi, 2
    SYSCALL SYS_exit_group

global _start:function
_start:
    mov rax, [rsp]
    mov [tool_argc], rax
    lea rcx, [rsp + 8]
    mov [tool_argv], rcx
    lea rdi, [rsp + 8 * rax + 16]
    and rsp, -16
    call env_init
    call log_init
    mov edi, 1
    call arg
    test rax, rax
    jz usage
    cmp byte [rax], 'r'
    je resolve
    cmp byte [rax], 't'
    je tls
    cmp byte [rax], 'h'
    je http
    jmp usage
