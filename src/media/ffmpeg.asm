; Running ffmpeg (src/lib/ffmpeg.ts): for video thumbnails, and for the picture
; formats that have no codec of their own here yet. It gets a gigabyte of
; address space and a minute, as upstream gives it.

%include "macros.inc"

extern env_setting, env_get, env_all, ralloc, mem_copy, time_mono_ms

%define SIGNAL_CHILD  SIGCHLD
%define RLIMIT_AS     9
%define POLLIN        1
%define TIMEOUT_MS    60000
%define ERRORS_MAX    4096
%define PATH_MAX_     4096
%define X_OK          1

section .rodata
LSTR n_override, "FFMPEG_PATH"
LSTR n_path, "PATH"
LSTR ffmpeg_name, "/ffmpeg"
dev_null:       db "/dev/null", 0
keep_path:      db "PATH=", 0
keep_home:      db "HOME=", 0
keep_libs:      db "LD_LIBRARY_PATH=", 0
keep_tmp:       db "TMPDIR=", 0
keep_names:     dq keep_path, keep_home, keep_libs, keep_tmp, 0
limit_as:       dq 1 << 30, 1 << 30
chld_default:   dq 0, 0, 0, 0       ; SIG_DFL, no flags
chld_ignore:    dq SIG_IGN, 0, 0, 0

section .bss align=16
found:          resq 1              ; 0: not looked for yet, -1: not there
found_path:     resb PATH_MAX_
global ff_error, ff_error_len
ff_error:       resq 1              ; the last line ffmpeg wrote
ff_error_len:   resq 1
errors:         resb ERRORS_MAX
errors_len:     resq 1
envp:           resq 8
old_chld:       resq 4
pipes:          resd 2
pollfd:         resd 2
status:         resd 1

section .text

; executable(rdi = C path) -> ZF set when it may be run
executable:
    mov esi, X_OK
    SYSCALL SYS_access
    test rax, rax
    ret

; ffmpeg_find() -> rax = the C path of ffmpeg | 0
FUNC ffmpeg_find
    push rbx
    push r12
    push r13
    cmp qword [found], 0
    jne .known
    lea rdi, [n_override]
    mov esi, n_override_len
    call env_setting
    test rax, rax
    jz .search
    test rdx, rdx
    jz .search
    cmp rdx, PATH_MAX_ - 1
    jae .search
    lea rdi, [found_path]
    mov rsi, rax
    call mem_copy
    mov byte [rax], 0
    lea rdi, [found_path]
    call executable
    jz .found
.search:
    lea rdi, [n_path]
    mov esi, n_path_len
    call env_get
    test rax, rax
    jz .none
    mov rbx, rax                    ; the list
    lea r12, [rax + rdx]            ; its end
.directory:
    cmp rbx, r12
    jae .none
    mov r13, rbx
.colon:
    cmp r13, r12
    jae .ended
    cmp byte [r13], ':'
    je .ended
    inc r13
    jmp .colon
.ended:
    mov rdx, r13
    sub rdx, rbx
    jz .next
    cmp rdx, PATH_MAX_ - 16
    jae .next
    lea rdi, [found_path]
    mov rsi, rbx
    call mem_copy
    mov rdi, rax
    lea rsi, [ffmpeg_name]
    mov edx, ffmpeg_name_len
    call mem_copy
    mov byte [rax], 0
    lea rdi, [found_path]
    call executable
    jz .found
.next:
    lea rbx, [r13 + 1]
    jmp .directory
.none:
    mov qword [found], -1
    jmp .known
.found:
    mov qword [found], 1
.known:
    xor eax, eax
    cmp qword [found], 1
    jne .out
    lea rax, [found_path]
.out:
    pop r13
    pop r12
    pop rbx
    ret

; build_env(): the few variables ffmpeg is given; the server's secrets are not
; among them
build_env:
    push rbx
    push r12
    push r13
    lea r12, [envp]
    call env_all
    mov rbx, rax
    test rbx, rbx
    jz .done
.variable:
    mov rdi, [rbx]
    test rdi, rdi
    jz .done
    lea r13, [keep_names]
.name:
    mov rsi, [r13]
    test rsi, rsi
    jz .next
    xor ecx, ecx
.compare:
    mov al, [rsi + rcx]
    test al, al
    jz .keep
    cmp al, [rdi + rcx]
    jne .other
    inc ecx
    jmp .compare
.other:
    add r13, 8
    jmp .name
.keep:
    lea rax, [envp + 6 * 8]
    cmp r12, rax
    jae .done
    mov [r12], rdi
    add r12, 8
.next:
    add rbx, 8
    jmp .variable
.done:
    mov qword [r12], 0
    pop r13
    pop r12
    pop rbx
    ret

; ffmpeg_run(argv) -> eax = 1 it exited with success | 0. argv is NULL ended;
; argv[0] is replaced by the program's path. On failure ff_error has the last
; line of what it said, which is empty when there is no ffmpeg at all.
FUNC ffmpeg_run
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov rbx, rdi
    mov qword [ff_error_len], 0
    mov qword [errors_len], 0
    call ffmpeg_find
    test rax, rax
    jz .fail
    mov [rbx], rax
    call build_env

    ; the status of this child is wanted, so it may not be reaped for us
    mov edi, SIGNAL_CHILD
    lea rsi, [chld_default]
    lea rdx, [old_chld]
    mov r10d, SIGSET_SIZE
    SYSCALL SYS_rt_sigaction

    lea rdi, [pipes]
    mov esi, O_CLOEXEC
    SYSCALL SYS_pipe2
    test rax, rax
    js .restore_fail
    SYSCALL SYS_fork
    test rax, rax
    js .close_fail
    jz .child
    mov r12, rax                    ; pid

    mov edi, [pipes + 4]
    SYSCALL SYS_close
    call time_mono_ms
    lea r13, [rax + TIMEOUT_MS]     ; the deadline
    mov eax, [pipes]
    mov [pollfd], eax
    mov dword [pollfd + 4], POLLIN
.wait:
    call time_mono_ms
    mov rdx, r13
    sub rdx, rax
    jle .expired
    lea rdi, [pollfd]
    mov esi, 1
    SYSCALL SYS_poll
    cmp rax, -EINTR
    je .wait
    test rax, rax
    jz .expired
    js .expired
    ; keep the tail of what it says
    cmp qword [errors_len], ERRORS_MAX - 512
    jbe .read
    lea rdi, [errors]
    mov rsi, [errors_len]
    lea rsi, [rdi + rsi - 512]
    mov edx, 512
    call mem_copy
    mov qword [errors_len], 512
.read:
    mov edi, [pipes]
    lea rsi, [errors]
    add rsi, [errors_len]
    mov edx, 512
    SYSCALL SYS_read
    cmp rax, -EINTR
    je .wait
    test rax, rax
    jle .ended
    add [errors_len], rax
    jmp .wait
.expired:
    mov rdi, r12
    mov esi, SIGKILL
    SYSCALL SYS_kill
.ended:
    mov edi, [pipes]
    SYSCALL SYS_close
    mov dword [status], 1
.reap:
    mov rdi, r12
    lea rsi, [status]
    xor edx, edx
    xor r10d, r10d
    SYSCALL SYS_wait4
    cmp rax, -EINTR
    je .reap
    call restore_chld

    ; the last line that is not empty
    lea r14, [errors]
    mov r15, [errors_len]
.trim:
    test r15, r15
    jz .said
    cmp byte [r14 + r15 - 1], ' '
    ja .line
    dec r15
    jmp .trim
.line:
    mov rcx, r15
.back:
    test rcx, rcx
    jz .said
    cmp byte [r14 + rcx - 1], 10
    je .said
    dec rcx
    jmp .back
.said:
    test r15, r15
    jz .status
    lea rax, [r14 + rcx]
    mov [ff_error], rax
    sub r15, rcx
    mov [ff_error_len], r15
.status:
    xor eax, eax
    cmp dword [status], 0
    sete al
    jmp .out

.child:
    mov edi, AT_FDCWD
    lea rsi, [dev_null]
    mov edx, 2                      ; read and write
    xor r10d, r10d
    SYSCALL SYS_openat
    mov r12, rax
    mov rdi, r12
    xor esi, esi
    xor edx, edx
    SYSCALL SYS_dup3
    mov rdi, r12
    mov esi, 1
    xor edx, edx
    SYSCALL SYS_dup3
    mov edi, [pipes + 4]
    mov esi, 2
    xor edx, edx
    SYSCALL SYS_dup3
    mov edi, 3
    mov esi, -1
    xor edx, edx
    SYSCALL SYS_close_range
    mov edi, RLIMIT_AS
    lea rsi, [limit_as]
    SYSCALL SYS_setrlimit
    mov rdi, [rbx]
    mov rsi, rbx
    lea rdx, [envp]
    SYSCALL SYS_execve
    mov edi, 127
    SYSCALL SYS_exit_group

.close_fail:
    mov edi, [pipes]
    SYSCALL SYS_close
    mov edi, [pipes + 4]
    SYSCALL SYS_close
.restore_fail:
    call restore_chld
.fail:
    xor eax, eax
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; put SIGCHLD back, and collect whoever ended while it was not ignored
restore_chld:
    mov edi, SIGNAL_CHILD
    lea rsi, [old_chld]
    xor edx, edx
    mov r10d, SIGSET_SIZE
    SYSCALL SYS_rt_sigaction
.reap:
    mov rdi, -1
    xor esi, esi
    mov edx, 1                      ; WNOHANG
    xor r10d, r10d
    SYSCALL SYS_wait4
    test rax, rax
    jg .reap
    ret
