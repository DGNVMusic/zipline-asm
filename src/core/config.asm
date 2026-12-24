; Settings read from the environment. Names match upstream; ZIPLINE_WORKERS is
; new. As upstream, a value of the wrong type is ignored in favour of the
; default.

%include "macros.inc"

extern env_setting, parse_u64, parse_ipv4, mem_eq
extern log_begin, log_msg, log_kv, log_kv_u64, log_end

section .rodata
LSTR name_port, "CORE_PORT"
LSTR name_hostname, "CORE_HOSTNAME"
LSTR name_workers, "ZIPLINE_WORKERS"
LSTR name_healthcheck, "FEATURES_HEALTHCHECK"
LSTR name_robots, "FEATURES_ROBOTS_TXT"
LSTR default_hostname, "0.0.0.0"
LSTR localhost, "localhost"
LSTR text_true, "true"
LSTR text_false, "false"
LSTR log_name, "config"
LSTR msg_ignored, "ignoring invalid value, using the default"
LSTR msg_bad_port, "CORE_PORT must be between 1 and 65535"
LSTR msg_bad_workers, "ZIPLINE_WORKERS must be between 1 and 256"
LSTR msg_bad_host, "unsupported CORE_HOSTNAME (an IPv4 address or localhost)"
LSTR key_variable, "variable"
LSTR key_value, "value"

section .bss
global cfg_port, cfg_host_ptr, cfg_host_len, cfg_bind_addr
global cfg_workers, cfg_healthcheck, cfg_robots
cfg_port:        resq 1
cfg_host_ptr:    resq 1
cfg_host_len:    resq 1
cfg_bind_addr:   resq 1         ; IPv4 in network byte order
cfg_workers:     resq 1
cfg_healthcheck: resq 1
cfg_robots:      resq 1

section .text

; warn_ignored(name, len)
warn_ignored:
    push rbx
    push r12
    mov rbx, rdi
    mov r12, rsi
    mov edi, 1
    lea rsi, [log_name]
    mov edx, log_name_len
    call log_begin
    lea rdi, [msg_ignored]
    mov esi, msg_ignored_len
    call log_msg
    lea rdi, [key_variable]
    mov esi, key_variable_len
    mov rdx, rbx
    mov rcx, r12
    call log_kv
    call log_end
    pop r12
    pop rbx
    ret

; setting_bool(name, len, default) -> 0 | 1
setting_bool:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx                ; default
    call env_setting
    test rax, rax
    jz .default
    mov r14, rax
    mov r15, rdx

    mov rdi, r14
    mov rsi, r15
    lea rdx, [text_true]
    mov ecx, text_true_len
    call mem_eq
    test eax, eax
    jnz .true
    mov rdi, r14
    mov rsi, r15
    lea rdx, [text_false]
    mov ecx, text_false_len
    call mem_eq
    test eax, eax
    jnz .false
    mov rdi, rbx
    mov rsi, r12
    call warn_ignored
.default:
    mov rax, r13
    jmp .out
.true:
    mov eax, 1
    jmp .out
.false:
    xor eax, eax
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; setting_number(name, len, default) -> value
setting_number:
    push rbx
    push r12
    push r13
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    call env_setting
    test rax, rax
    jz .default
    mov rdi, rax
    mov rsi, rdx
    call parse_u64
    test rax, rax
    jns .out
    mov rdi, rbx
    mov rsi, r12
    call warn_ignored
.default:
    mov rax, r13
.out:
    pop r13
    pop r12
    pop rbx
    ret

; fail(msg, len) -> -EINVAL
fail:
    push rbx
    push r12
    mov rbx, rdi
    mov r12, rsi
    mov edi, 2
    lea rsi, [log_name]
    mov edx, log_name_len
    call log_begin
    mov rdi, rbx
    mov rsi, r12
    call log_msg
    call log_end
    mov rax, -EINVAL
    pop r12
    pop rbx
    ret

; config_load() -> 0 | -EINVAL (already logged)
FUNC config_load
    lea rdi, [name_port]
    mov esi, name_port_len
    mov edx, 3000
    call setting_number
    mov [cfg_port], rax
    dec rax
    cmp rax, 65534
    ja .bad_port

    lea rdi, [name_workers]
    mov esi, name_workers_len
    mov edx, 16
    call setting_number
    mov [cfg_workers], rax
    dec rax
    cmp rax, 255
    ja .bad_workers

    lea rdi, [name_healthcheck]
    mov esi, name_healthcheck_len
    mov edx, 1
    call setting_bool
    mov [cfg_healthcheck], rax

    lea rdi, [name_robots]
    mov esi, name_robots_len
    mov edx, 1                  ; the database column default
    call setting_bool
    mov [cfg_robots], rax

    lea rdi, [name_hostname]
    mov esi, name_hostname_len
    call env_setting
    test rax, rax
    jnz .have_host
    lea rax, [default_hostname]
    mov edx, default_hostname_len
.have_host:
    mov [cfg_host_ptr], rax
    mov [cfg_host_len], rdx

    mov rdi, rax
    mov rsi, rdx
    lea rdx, [localhost]
    mov ecx, localhost_len
    call mem_eq
    test eax, eax
    jz .numeric
    mov qword [cfg_bind_addr], 0x0100007f     ; 127.0.0.1
    jmp .ok
.numeric:
    mov rdi, [cfg_host_ptr]
    mov rsi, [cfg_host_len]
    call parse_ipv4
    test rax, rax
    js .bad_host
    mov [cfg_bind_addr], rax
.ok:
    xor eax, eax
    ret

.bad_port:
    lea rdi, [msg_bad_port]
    mov esi, msg_bad_port_len
    jmp fail
.bad_workers:
    lea rdi, [msg_bad_workers]
    mov esi, msg_bad_workers_len
    jmp fail
.bad_host:
    lea rdi, [msg_bad_host]
    mov esi, msg_bad_host_len
    jmp fail
