; Master process: owns the listening socket, keeps a pool of forked workers
; alive and shuts them down on SIGINT or SIGTERM.
;
; The master takes signals synchronously with rt_sigtimedwait, so no handlers
; (and no sigreturn trampoline) are needed.

%include "macros.inc"
%include "structs.inc"

extern net_listen, conn_serve, arena_init, time_mono_ms
extern log_begin, log_msg, log_kv, log_kv_u64, log_end
extern cfg_port, cfg_host_ptr, cfg_host_len, cfg_bind_addr, cfg_workers

%define MAX_WORKERS    256
%define ARENA_BYTES    (32 << 20)      ; per request; touched only as used
%define RESPAWN_GAP_MS 1000         ; for a worker that died this young
%define WATCHED ((1 << (SIGINT - 1)) | (1 << (SIGTERM - 1)) | (1 << (SIGCHLD - 1)))

struc SLOT
    .pid        resq 1              ; 0 when empty
    .started    resq 1
    .not_before resq 1
endstruc

section .rodata
LSTR log_name, "server"
LSTR msg_started, "server started"
LSTR msg_listen_failed, "could not listen"
LSTR msg_exited, "worker exited, replacing it"
LSTR msg_fork_failed, "could not start a worker"
LSTR msg_accept_failed, "accept failed"
LSTR msg_arena_failed, "worker could not allocate memory"
LSTR msg_stopping, "shutting down"
LSTR k_hostname, "hostname"
LSTR k_port, "port"
LSTR k_workers, "workers"
LSTR k_errno, "errno"
LSTR k_pid, "pid"
LSTR k_signal, "signal"
LSTR k_status, "status"

align 8
watched:       dq WATCHED
tick:          dq 1, 0              ; timespec: 1 s
accept_pause:  dq 0, 100000000      ; timespec: 100 ms
act_ignore:    dq SIG_IGN, 0, 0, 0  ; struct kernel_sigaction
act_default:   dq SIG_DFL, 0, 0, 0

section .bss
global peer_addr
peer_addr:    resb 16               ; struct sockaddr_in of the current client
peer_len:     resq 1
listen_fd:    resq 1
master_pid:   resq 1
slots:        resb (MAX_WORKERS + 1) * SLOT_size   ; and the tasks
global task_entry
task_entry:   resq 1                ; what the extra process runs, or 0
worker_arena: resb ARENA_size

section .text

; LOG level, message
%macro LOG 2
    mov edi, %1
    lea rsi, [log_name]
    mov edx, log_name_len
    call log_begin
    lea rdi, [%2]
    mov esi, %2_len
    call log_msg
%endmacro

%macro LOG_NUM 2
    lea rdi, [%1]
    mov esi, %1_len
    mov rdx, %2
    call log_kv_u64
%endmacro

; set_action(signal, act)
%macro SET_ACTION 2
    mov edi, %1
    lea rsi, [%2]
    xor edx, edx
    mov r10d, SIGSET_SIZE
    SYSCALL SYS_rt_sigaction
%endmacro

; change_mask(how)
%macro CHANGE_MASK 1
    mov edi, %1
    lea rsi, [watched]
    xor edx, edx
    mov r10d, SIGSET_SIZE
    SYSCALL SYS_rt_sigprocmask
%endmacro

; worker_main(): never returns
worker_main:
    mov edi, PR_SET_PDEATHSIG
    mov esi, SIGKILL
    xor edx, edx
    xor r10d, r10d
    xor r8d, r8d
    SYSCALL SYS_prctl
    SYSCALL SYS_getppid
    cmp rax, [master_pid]
    jne .quit                       ; the master died before prctl took effect

    SET_ACTION SIGINT, act_default
    SET_ACTION SIGTERM, act_default
    SET_ACTION SIGCHLD, act_ignore   ; webhook senders are not waited for
    CHANGE_MASK SIG_UNBLOCK

    lea rdi, [worker_arena]
    mov esi, ARENA_BYTES
    call arena_init
    test rax, rax
    js .no_memory

.accept:
    mov rdi, [listen_fd]
    lea rsi, [peer_addr]
    mov qword [peer_len], 16
    lea rdx, [peer_len]
    mov r10d, SOCK_CLOEXEC
    SYSCALL SYS_accept4
    test rax, rax
    js .accept_error
    mov rbx, rax
    mov rdi, rax
    lea rsi, [worker_arena]
    call conn_serve
    mov rdi, rbx
    SYSCALL SYS_close
    jmp .accept

.accept_error:
    cmp rax, -EINTR
    je .accept
    cmp rax, -ECONNABORTED
    je .accept
    mov rbx, rax
    neg rbx
    LOG 2, msg_accept_failed
    LOG_NUM k_errno, rbx
    call log_end
    lea rdi, [accept_pause]         ; out of descriptors or memory: back off
    xor esi, esi
    SYSCALL SYS_nanosleep
    jmp .accept

.no_memory:
    LOG 2, msg_arena_failed
    call log_end
.quit:
    mov edi, 1
    SYSCALL SYS_exit_group

; task_main(): never returns
task_main:
    mov edi, PR_SET_PDEATHSIG
    mov esi, SIGKILL
    xor edx, edx
    xor r10d, r10d
    xor r8d, r8d
    SYSCALL SYS_prctl
    SYSCALL SYS_getppid
    cmp rax, [master_pid]
    jne .quit
    SET_ACTION SIGINT, act_default
    SET_ACTION SIGTERM, act_default
    CHANGE_MASK SIG_UNBLOCK
    mov rdi, [listen_fd]
    SYSCALL SYS_close
    jmp [task_entry]
.quit:
    mov edi, 1
    SYSCALL SYS_exit_group

; slot_count() -> the workers, and one more when there are tasks
slot_count:
    mov rax, [cfg_workers]
    cmp qword [task_entry], 0
    je .out
    inc rax
.out:
    ret

; spawn(slot_ptr)
spawn:
    push rbx
    mov rbx, rdi
    SYSCALL SYS_fork
    test rax, rax
    js .failed
    jnz .parent
    mov rax, [cfg_workers]
    imul rax, rax, SLOT_size
    lea rcx, [slots]
    add rax, rcx
    cmp rbx, rax
    jne worker_main
    jmp task_main
.parent:
    mov [rbx + SLOT.pid], rax
    call time_mono_ms
    mov [rbx + SLOT.started], rax
    pop rbx
    ret
.failed:
    push rax
    LOG 2, msg_fork_failed
    pop rdx
    neg rdx
    LOG_NUM k_errno, rdx
    call log_end
    call time_mono_ms
    add rax, RESPAWN_GAP_MS
    mov [rbx + SLOT.not_before], rax
    pop rbx
    ret

; fill_slots(): start a worker in every empty slot that is due
fill_slots:
    push rbx
    push r12
    lea rbx, [slots]
    call slot_count
    mov r12, rax
.slot:
    cmp qword [rbx + SLOT.pid], 0
    jne .next
    call time_mono_ms
    cmp rax, [rbx + SLOT.not_before]
    jb .next
    mov rdi, rbx
    call spawn
.next:
    add rbx, SLOT_size
    dec r12
    jnz .slot
    pop r12
    pop rbx
    ret

; reap(): collect dead workers and free their slots
reap:
    push rbx
    push r12
    push r13
    sub rsp, 16                     ; wait status
.wait:
    mov rdi, -1
    mov rsi, rsp
    mov edx, WNOHANG
    xor r10d, r10d
    SYSCALL SYS_wait4
    test rax, rax
    jle .done
    mov r12, rax                    ; pid

    lea rbx, [slots]
    call slot_count
    mov r13, rax
.find:
    cmp [rbx + SLOT.pid], r12
    je .found
    add rbx, SLOT_size
    dec r13
    jnz .find
    jmp .wait
.found:
    mov qword [rbx + SLOT.pid], 0
    call time_mono_ms
    mov rcx, rax
    sub rcx, [rbx + SLOT.started]
    cmp rcx, RESPAWN_GAP_MS
    jae .report
    add rax, RESPAWN_GAP_MS
    mov [rbx + SLOT.not_before], rax
.report:
    LOG 1, msg_exited
    LOG_NUM k_pid, r12
    mov eax, [rsp]
    mov r13d, eax
    and r13d, 0x7f                  ; terminating signal
    jz .exited
    LOG_NUM k_signal, r13
    jmp .logged
.exited:
    shr eax, 8
    and eax, 0xff
    mov r13d, eax
    LOG_NUM k_status, r13
.logged:
    call log_end
    jmp .wait
.done:
    add rsp, 16
    pop r13
    pop r12
    pop rbx
    ret

; stop_workers(): SIGTERM them all and wait until none are left
stop_workers:
    push rbx
    push r12
    lea rbx, [slots]
    call slot_count
    mov r12, rax
.signal:
    mov rdi, [rbx + SLOT.pid]
    test rdi, rdi
    jz .next
    mov esi, SIGTERM
    SYSCALL SYS_kill
.next:
    add rbx, SLOT_size
    dec r12
    jnz .signal
.wait:
    mov rdi, -1
    xor esi, esi
    xor edx, edx
    xor r10d, r10d
    SYSCALL SYS_wait4
    cmp rax, -EINTR
    je .wait
    test rax, rax
    jg .wait
    pop r12
    pop rbx
    ret

; server_run() -> process exit status
FUNC server_run
    push rbx
    mov rdi, [cfg_bind_addr]
    mov rsi, [cfg_port]
    call net_listen
    test rax, rax
    js .listen_failed
    mov [listen_fd], rax

    ; Block before announcing, so a signal sent once we say we are up is kept.
    CHANGE_MASK SIG_BLOCK
    SET_ACTION SIGPIPE, act_ignore
    SET_ACTION SIGCHLD, act_default ; an inherited SIG_IGN would auto-reap
    SYSCALL SYS_getpid
    mov [master_pid], rax

    LOG 0, msg_started
    lea rdi, [k_hostname]
    mov esi, k_hostname_len
    mov rdx, [cfg_host_ptr]
    mov rcx, [cfg_host_len]
    call log_kv
    LOG_NUM k_port, [cfg_port]
    LOG_NUM k_workers, [cfg_workers]
    call log_end

.supervise:
    call fill_slots
    lea rdi, [watched]
    xor esi, esi
    lea rdx, [tick]                 ; retries slots that were held back
    mov r10d, SIGSET_SIZE
    SYSCALL SYS_rt_sigtimedwait
    cmp rax, SIGINT
    je .stop
    cmp rax, SIGTERM
    je .stop
    call reap
    jmp .supervise

.stop:
    LOG 0, msg_stopping
    call log_end
    call stop_workers
    xor eax, eax
    pop rbx
    ret

.listen_failed:
    mov rbx, rax
    neg rbx
    LOG 2, msg_listen_failed
    LOG_NUM k_port, [cfg_port]
    LOG_NUM k_errno, rbx
    call log_end
    mov eax, 1
    pop rbx
    ret
