; File and socket I/O helpers that cope with short transfers.

%include "macros.inc"

section .text

; write_all(fd, ptr, len) -> 0 | -errno
FUNC write_all
.loop:
    test rdx, rdx
    jz .ok
    SYSCALL SYS_write
    cmp rax, -EINTR
    je .loop
    test rax, rax
    js .done
    jz .stuck
    add rsi, rax
    sub rdx, rax
    jmp .loop
.stuck:
    mov rax, -EIO
    ret
.ok:
    xor eax, eax
.done:
    ret

; send_all(fd, ptr, len, flags) -> 0 | -errno          (sockets; no SIGPIPE)
FUNC send_all
    mov r10, rcx
    or r10, MSG_NOSIGNAL
    xor r8d, r8d
    xor r9d, r9d
.loop:
    test rdx, rdx
    jz .ok
    SYSCALL SYS_sendto
    cmp rax, -EINTR
    je .loop
    test rax, rax
    js .done
    jz .stuck
    add rsi, rax
    sub rdx, rax
    jmp .loop
.stuck:
    mov rax, -EIO
    ret
.ok:
    xor eax, eax
.done:
    ret

; read_file(path_cstr, buf, cap) -> length | -errno
; A file that does not fit in less than cap bytes is -E2BIG.
FUNC read_file
    push rbx
    push r12
    push r13
    push r14
    mov r12, rsi                ; buf
    mov r13, rdx                ; cap
    xor r14d, r14d              ; length
    mov rsi, rdi
    mov rdi, AT_FDCWD
    mov edx, O_RDONLY | O_CLOEXEC
    xor r10d, r10d
    SYSCALL SYS_openat
    test rax, rax
    js .out
    mov rbx, rax
.read:
    mov rdx, r13
    sub rdx, r14
    jz .too_big
    mov rdi, rbx
    lea rsi, [r12 + r14]
    SYSCALL SYS_read
    cmp rax, -EINTR
    je .read
    test rax, rax
    js .close
    jz .eof
    add r14, rax
    jmp .read
.too_big:
    mov rax, -E2BIG
    jmp .close
.eof:
    mov rax, r14
.close:
    mov r12, rax
    mov rdi, rbx
    SYSCALL SYS_close
    mov rax, r12
.out:
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
