; Rate limits (src/lib/ratelimits.ts): some routes take only so many requests in
; a window from one user, or from one address when nobody is signed in. The
; counts live in memory the workers share.

%define RATELIMIT_SOURCE
%include "macros.inc"
%include "structs.inc"
%include "http.inc"
%include "app.inc"

extern user, peer_addr, response, res_header, plain_error, http_header
extern st_ratelimit_enabled, st_ratelimit_max, st_core_trust_proxy, st_core_trusted_proxies
extern st_ratelimit_window, st_ratelimit_admin_bypass, st_ratelimit_allow_list, mem_eq
extern time_mono_ms, sb_new, sb_put, sb_putc, sb_put_u64

%define SLOTS 4096
%define PROBES 8
struc SLOT
    .key    resq 1          ; 0: never used
    .start  resq 1          ; milliseconds, monotonic
    .count  resq 1
    .window resq 1
endstruc
%define MAPPING (8 + SLOTS * SLOT_size)
%define DEFAULT_WINDOW 60000        ; milliseconds (@fastify/rate-limit's own)

section .rodata
LSTR h_limit, "x-ratelimit-limit"
LSTR h_remaining, "x-ratelimit-remaining"
LSTR h_reset, "x-ratelimit-reset"
LSTR h_retry, "retry-after"
LSTR h_forwarded, "x-forwarded-for"
LSTR s_day, " day"
LSTR s_hour, " hour"
LSTR s_minute, " minute"
LSTR s_second, " second"
align 8
spans:
    dq 86400000, s_day, s_day_len
    dq 3600000, s_hour, s_hour_len
    dq 60000, s_minute, s_minute_len
    dq 1000, s_second, s_second_len
    dq 0

section .bss align=8
table:   resq 1             ; the mapping (a lock word, then the slots), or 0

section .text

; ratelimit_init() -> 0 | -errno: before the workers are forked
FUNC ratelimit_init
    xor edi, edi
    mov esi, MAPPING
    mov edx, PROT_READ | PROT_WRITE
    mov r10d, MAP_SHARED | MAP_ANONYMOUS
    mov r8, -1
    xor r9d, r9d
    SYSCALL SYS_mmap
    cmp rax, -4095
    jae .out
    mov [table], rax
    xor eax, eax
.out:
    ret

; ipv4(ptr, len) -> rax = the address as a number, or -1; rdx = bytes used
ipv4:
    xor eax, eax
    xor edx, edx
    mov r8d, 4
.part:
    xor r9d, r9d                    ; the part
    xor r10d, r10d                  ; its digits
.digit:
    cmp rdx, rsi
    jae .done
    movzx ecx, byte [rdi + rdx]
    sub ecx, '0'
    cmp ecx, 9
    ja .done
    imul r9d, r9d, 10
    add r9d, ecx
    inc rdx
    inc r10d
    cmp r10d, 3
    jbe .digit
    jmp .bad
.done:
    test r10d, r10d
    jz .bad
    cmp r9d, 255
    ja .bad
    shl rax, 8
    or rax, r9
    dec r8d
    jz .out
    cmp rdx, rsi
    jae .bad
    cmp byte [rdi + rdx], '.'
    jne .bad
    inc rdx
    jmp .part
.bad:
    mov rax, -1
.out:
    ret

; trusted(address) -> 1 when a configured proxy covers it
trusted:
    push rbx
    push r12
    push r13
    mov r12, rdi
    xor ebx, ebx
.next:
    cmp rbx, [st_core_trusted_proxies + 8]
    jae .no
    mov rax, rbx
    shl rax, 4
    add rax, [st_core_trusted_proxies]
    inc rbx
    mov rdi, [rax]
    mov rsi, [rax + 8]
    mov r13, rsi
    push rdi
    call ipv4
    pop rdi
    cmp rax, -1
    je .next
    mov ecx, 32
    cmp rdx, r13
    je .compare
    cmp byte [rdi + rdx], '/'
    jne .next
    xor ecx, ecx
    inc rdx
.prefix:
    cmp rdx, r13
    jae .compare
    movzx r8d, byte [rdi + rdx]
    sub r8d, '0'
    cmp r8d, 9
    ja .next
    imul ecx, ecx, 10
    add ecx, r8d
    inc rdx
    cmp ecx, 32
    jbe .prefix
    jmp .next
.compare:
    xor rax, r12
    neg ecx
    add ecx, 32                     ; bits that may differ
    shr rax, cl
    test rax, rax
    jnz .next
    mov eax, 1
    jmp .out
.no:
    xor eax, eax
.out:
    pop r13
    pop r12
    pop rbx
    ret

; client_address(sb): the address the request came from, looking past trusted
; proxies as far as x-forwarded-for reaches
FUNC client_address
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov rbx, rdi
    mov eax, [peer_addr + 4]
    bswap eax
    mov r12d, eax                   ; the address, as a number
    xor r13d, r13d                  ; its text in the header, once from there
    xor r14d, r14d
    cmp qword [st_core_trust_proxy], 0
    je .write
    lea rdi, [h_forwarded]
    mov esi, h_forwarded_len
    call http_header
    test rax, rax
    jz .write
    mov r15, rax
    mov r14, rdx                    ; what is left of the list
.hop:
    mov rdi, r12
    call trusted
    test eax, eax
    jz .chosen
    test r14, r14
    jz .chosen
    ; the last entry that is left
    mov rcx, r14
.comma:
    test rcx, rcx
    jz .entry
    cmp byte [r15 + rcx - 1], ','
    je .entry
    dec rcx
    jmp .comma
.entry:
    lea r13, [r15 + rcx]
    mov rdx, r14
    sub rdx, rcx
    mov r14, rcx
    test r14, r14
    jz .trim
    dec r14                         ; the comma
.trim:
    test rdx, rdx
    jz .hop
    cmp byte [r13], ' '
    jne .parse
    inc r13
    dec rdx
    jmp .trim
.parse:
    push rdx
    push rdx
    mov rdi, r13
    mov rsi, rdx
    call ipv4
    pop rsi
    pop rsi
    cmp rax, -1
    je .text                        ; not IPv4: it is the client, as written
    mov r12, rax
    jmp .hop
.text:
    mov rdi, rbx
    mov rdx, rsi
    mov rsi, r13
    call sb_put
    jmp .out
.chosen:
.write:
    mov r13d, 24
.octet:
    mov rdi, rbx
    mov rax, r12
    mov ecx, r13d
    shr rax, cl
    movzx esi, al
    call sb_put_u64
    sub r13d, 8
    js .out
    mov rdi, rbx
    mov esi, '.'
    call sb_putc
    jmp .octet
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; put_span(sb, milliseconds): "1 minute", "10 seconds", "60 ms", as
; @lukeed/ms writes a length of time
put_span:
    push rbx
    push r12
    push r13
    mov rbx, rdi
    mov r12, rsi
    lea r13, [spans]
.unit:
    cmp qword [r13], 0
    je .milliseconds
    cmp r12, [r13]
    jae .found
    add r13, 24
    jmp .unit
.found:
    mov rax, [r13]
    shr rax, 1
    add rax, r12
    xor edx, edx
    div qword [r13]                 ; rounded
    mov r12, rax
    mov rdi, rbx
    mov rsi, rax
    call sb_put_u64
    mov rsi, [r13 + 8]
    mov rdx, [r13 + 16]
    call sb_put
    cmp r12, 1
    je .out
    mov rdi, rbx
    mov esi, 's'
    call sb_putc
    jmp .out
.milliseconds:
    mov rdi, rbx
    mov rsi, r12
    call sb_put_u64
    SBL " ms"
.out:
    pop r13
    pop r12
    pop rbx
    ret

; header(name, len, value): a response header with a number in it
header:
    push rbx
    push r12
    push r13
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    mov edi, 32
    call sb_new
    mov rdi, rax
    mov rsi, r13
    mov r13, rax
    call sb_put_u64
    mov rdi, rbx
    mov rsi, r12
    mov rdx, [r13 + SB.ptr]
    mov rcx, [r13 + SB.len]
    call res_header
    pop r13
    pop r12
    pop rbx
    ret

; rate_global(tag, route, len) -> 1 to go on | 0 with 429 replied
; upstream's `server.rateLimit()`: ratelimitMax requests in ratelimitWindow
; (which it takes as milliseconds), unless the caller is excused.
FUNC rate_global
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12, rdi                    ; tag
    mov r13, rsi                    ; route
    mov r14, rdx
    cmp qword [st_ratelimit_enabled], 0
    je .yes
    cmp qword [st_ratelimit_max], 0
    je .yes
    cmp qword [st_ratelimit_admin_bypass], 0
    je .listed
    cmp qword [user + USER.id_len], 0
    je .listed
    cmp qword [user + USER.role], ROLE_ADMIN
    jae .yes
.listed:
    cmp qword [st_ratelimit_allow_list + 8], 0
    je .count
    ; the key upstream would look up: "<user or address>-<route>-POST"
    lea rdi, [r14 + 256]
    call sb_new
    mov rbx, rax
    mov rdi, rax
    cmp qword [user + USER.id_len], 0
    je .address
    SBM [user + USER.id], [user + USER.id_len]
    jmp .route
.address:
    call client_address
    mov rdi, rbx
.route:
    SBL "-"
    SBM r13, r14
    SBL "-POST"
    xor r15d, r15d
.entry:
    cmp r15, [st_ratelimit_allow_list + 8]
    jae .count
    mov rax, r15
    shl rax, 4
    add rax, [st_ratelimit_allow_list]
    mov rdi, [rax]
    mov rsi, [rax + 8]
    mov rdx, [rbx + SB.ptr]
    mov rcx, [rbx + SB.len]
    call mem_eq
    test eax, eax
    jnz .yes
    inc r15
    jmp .entry
.count:
    mov rdi, r12
    mov rsi, [st_ratelimit_window]
    test rsi, rsi
    jnz .window
    mov esi, DEFAULT_WINDOW
.window:
    mov rdx, [st_ratelimit_max]
    mov ecx, 1
    call rate_window
    jmp .out
.yes:
    mov eax, 1
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; rate_check(tag, seconds, max, by_user) -> 1 to go on | 0 with 429 replied
FUNC rate_check
    imul rsi, rsi, 1000
FUNC rate_window                    ; the same, with the window in milliseconds
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 32
    cmp qword [st_ratelimit_enabled], 0
    je .yes
    cmp qword [st_ratelimit_max], 0
    je .yes
    cmp qword [table], 0
    je .yes
    mov r12, rdi                    ; tag
    mov r13, rsi                    ; window in milliseconds
    mov r14, rdx                    ; max
    mov r15, rcx

    ; the key: who, and which route (FNV-1a)
    mov edi, 256
    call sb_new
    mov rbx, rax
    test r15, r15
    jz .address
    cmp qword [user + USER.id_len], 0
    je .address
    mov rdi, rbx
    mov rsi, [user + USER.id]
    mov rdx, [user + USER.id_len]
    call sb_put
    jmp .hash
.address:
    mov rdi, rbx
    call client_address
.hash:
    mov rax, 0xcbf29ce484222325
    mov r8, 0x100000001b3
    xor ecx, ecx
    mov rsi, [rbx + SB.ptr]
.byte:
    cmp rcx, [rbx + SB.len]
    jae .hashed
    movzx edx, byte [rsi + rcx]
    xor rax, rdx
    imul rax, r8
    inc rcx
    jmp .byte
.hashed:
    xor rax, r12
    imul rax, r8
    or rax, 1                       ; never the mark of a free slot
    mov rbx, rax

    call time_mono_ms
    mov r15, rax                    ; now
    mov r8, [table]
.lock:
    mov eax, 1
    xchg eax, [r8]
    test eax, eax
    jz .locked
    pause
    jmp .lock
.locked:
    ; the key's slot, or a free or finished one, or else the oldest
    xor r9d, r9d                    ; choice
    xor r10d, r10d                  ; probes
.probe:
    lea rax, [rbx + r10]
    and rax, SLOTS - 1
    imul rax, rax, SLOT_size
    lea rax, [r8 + rax + 8]
    cmp [rax + SLOT.key], rbx
    je .found
    mov rcx, [rax + SLOT.start]
    add rcx, [rax + SLOT.window]
    cmp rcx, r15
    jbe .free
    test r9, r9
    jz .take
    mov rcx, [rax + SLOT.start]
    cmp rcx, [r9 + SLOT.start]
    jae .further
.take:
    mov r9, rax
    jmp .further
.free:
    mov r9, rax
.further:
    inc r10
    cmp r10, PROBES
    jb .probe
    mov rax, r9
    jmp .fresh
.found:
    mov rcx, [rax + SLOT.start]
    add rcx, [rax + SLOT.window]
    cmp rcx, r15
    jbe .fresh
    inc qword [rax + SLOT.count]
    jmp .counted
.fresh:
    mov [rax + SLOT.key], rbx
    mov [rax + SLOT.start], r15
    mov [rax + SLOT.window], r13
    mov qword [rax + SLOT.count], 1
.counted:
    mov r12, [rax + SLOT.count]
    mov rbx, [rax + SLOT.start]
    mov dword [r8], 0

    ; what is left of the window, then in seconds, rounded up
    mov rax, rbx
    add rax, r13
    sub rax, r15
    add rax, 999
    xor edx, edx
    mov ecx, 1000
    div rcx
    mov rbx, rax                    ; reset

    lea rdi, [h_limit]
    mov esi, h_limit_len
    mov rdx, r14
    call header
    xor edx, edx
    mov rax, r14
    sub rax, r12
    cmovns rdx, rax
    lea rdi, [h_remaining]
    mov esi, h_remaining_len
    call header
    lea rdi, [h_reset]
    mov esi, h_reset_len
    mov rdx, rbx
    call header
    cmp r12, r14
    jbe .yes
    lea rdi, [h_retry]
    mov esi, h_retry_len
    mov rdx, rbx
    call header
    mov edi, 128
    call sb_new
    mov r13, rax
    mov rdi, rax
    SBL "Rate limit exceeded, retry in "
    imul rsi, rbx, 1000             ; upstream words the whole seconds, in the largest unit
    call put_span
    mov edi, 429
    mov rsi, [r13 + SB.ptr]
    mov rdx, [r13 + SB.len]
    call plain_error
    xor eax, eax
    jmp .out
.yes:
    mov eax, 1
.out:
    add rsp, 32
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
