; Address parsing and the listening socket.

%include "macros.inc"

section .text

; parse_ipv4(ptr, len) -> address in network byte order | -EINVAL
FUNC parse_ipv4
    xor r8d, r8d                ; accumulated address
    xor r9d, r9d                ; octets read
    xor ecx, ecx                ; position
.octet:
    xor eax, eax
    xor r10d, r10d              ; digits in this octet
.digit:
    cmp rcx, rsi
    jae .octet_end
    movzx edx, byte [rdi + rcx]
    sub edx, '0'
    cmp edx, 9
    ja .octet_end
    imul eax, eax, 10
    add eax, edx
    inc rcx
    inc r10d
    cmp r10d, 3
    ja .bad
    jmp .digit
.octet_end:
    test r10d, r10d
    jz .bad
    cmp eax, 255
    ja .bad
    shl r8d, 8
    or r8d, eax
    inc r9d
    cmp r9d, 4
    je .last
    cmp rcx, rsi
    jae .bad
    cmp byte [rdi + rcx], '.'
    jne .bad
    inc rcx
    jmp .octet
.last:
    cmp rcx, rsi
    jne .bad
    bswap r8d
    mov eax, r8d
    ret
.bad:
    mov rax, -EINVAL
    ret

; net_listen(address, port) -> listening fd | -errno
FUNC net_listen
    push rbx
    push r12
    push r13
    sub rsp, 16
    mov r12d, edi
    mov r13d, esi

    mov edi, AF_INET
    mov esi, SOCK_STREAM | SOCK_CLOEXEC
    xor edx, edx
    SYSCALL SYS_socket
    test rax, rax
    js .out
    mov rbx, rax

    mov dword [rsp], 1
    mov rdi, rbx
    mov esi, SOL_SOCKET
    mov edx, SO_REUSEADDR
    mov r10, rsp
    mov r8d, 4
    SYSCALL SYS_setsockopt

    mov word [rsp], AF_INET
    mov eax, r13d
    xchg al, ah                 ; htons
    mov [rsp + 2], ax
    mov [rsp + 4], r12d
    mov qword [rsp + 8], 0
    mov rdi, rbx
    mov rsi, rsp
    mov edx, 16
    SYSCALL SYS_bind
    test rax, rax
    js .fail
    mov rdi, rbx
    mov esi, 512
    SYSCALL SYS_listen
    test rax, rax
    js .fail
    mov rax, rbx
    jmp .out
.fail:
    mov r12, rax
    mov rdi, rbx
    SYSCALL SYS_close
    mov rax, r12
.out:
    add rsp, 16
    pop r13
    pop r12
    pop rbx
    ret
