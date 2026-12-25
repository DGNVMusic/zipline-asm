; The sandbox the media jobs run in, their memory and their output.

%include "macros.inc"
%include "media.inc"

%define PR_SET_SECCOMP     22
%define PR_SET_NO_NEW_PRIVS 38
%define RLIMIT_CPU         0
%define MAP_NORESERVE      0x4000
%define POLLIN             1
%define EINTR              4

section .bss align=16
; set by media_run for its caller
global media_out, media_out_len, media_flags
media_out:     resq 1
media_out_len: resq 1
media_flags:   resq 1
shared:        resq 1
; the child's
arena_base:    resq 1
arena_next:    resq 1
arena_high:    resq 1
arena_end:     resq 1
global out_pos, out_flags
out_base:      resq 1
out_pos:       resq 1
out_cap:       resq 1
out_flags:     resq 1
job_fn:        resq 1
job_args:      resq 4
pipe_fds:      resd 2
pollfd:        resd 2
wait_status:   resd 1
rlimit:        resq 2

section .text

; media_run(fn, in, in_len, p1, p2) -> eax = MEDIA_*; on MEDIA_OK the output is
; at [media_out], [media_out_len] with [media_flags], until media_release.
; fn(in, in_len, p1, p2) runs in the child and writes with the out_ functions.
FUNC media_run
    push rbx
    push r12
    push r13
    mov [job_fn], rdi
    mov [job_args], rsi
    mov [job_args + 8], rdx
    mov [job_args + 16], rcx
    mov [job_args + 24], r8

    xor edi, edi
    mov esi, MEDIA_OUT_MAX + MRES_size
    mov edx, PROT_READ | PROT_WRITE
    mov r10d, MAP_SHARED | MAP_ANONYMOUS | MAP_NORESERVE
    mov r8, -1
    xor r9d, r9d
    SYSCALL SYS_mmap
    cmp rax, -4096
    ja .no_memory
    mov [shared], rax

    lea rdi, [pipe_fds]
    mov esi, O_CLOEXEC
    SYSCALL SYS_pipe2
    test rax, rax
    js .no_pipe
    SYSCALL SYS_fork
    test rax, rax
    js .no_fork
    jz child
    mov r12, rax                    ; the child

    mov edi, [pipe_fds + 4]
    SYSCALL SYS_close
    ; wait for the child to close its end, which its exit does
    mov eax, [pipe_fds]
    mov [pollfd], eax
    mov dword [pollfd + 4], POLLIN
.poll:
    lea rdi, [pollfd]
    mov esi, 1
    mov edx, (MEDIA_SECONDS + 5) * 1000
    SYSCALL SYS_poll
    cmp rax, -EINTR
    je .poll
    test rax, rax
    jg .ended
    mov rdi, r12                    ; too long
    mov esi, SIGKILL
    SYSCALL SYS_kill
.ended:
    mov edi, [pipe_fds]
    SYSCALL SYS_close
    mov dword [wait_status], 0
.wait:
    mov rdi, r12
    lea rsi, [wait_status]
    xor edx, edx
    xor r10d, r10d
    SYSCALL SYS_wait4
    cmp rax, -EINTR
    je .wait
    ; where SIGCHLD is ignored the kernel keeps no status: ECHILD
    mov rbx, [shared]
    cmp qword [rbx + MRES.status], 1
    je .done
    mov r13d, MEDIA_REJECTED
    cmp rax, r12
    jne .failed                     ; no status: assume the input was at fault
    test dword [wait_status], 0x7f
    jz .failed
    mov r13d, MEDIA_CRASHED
.failed:
    call media_release
    mov eax, r13d
    jmp .out
.done:
    lea rax, [rbx + MRES_size]
    mov [media_out], rax
    mov rax, [rbx + MRES.len]
    mov [media_out_len], rax
    mov rax, [rbx + MRES.flags]
    mov [media_flags], rax
    mov eax, MEDIA_OK
    jmp .out
.no_fork:
    mov edi, [pipe_fds]
    SYSCALL SYS_close
    mov edi, [pipe_fds + 4]
    SYSCALL SYS_close
.no_pipe:
    call media_release
.no_memory:
    mov eax, MEDIA_NOJOB
.out:
    pop r13
    pop r12
    pop rbx
    ret

; media_release(): give back the output of the last job
FUNC media_release
    mov rdi, [shared]
    test rdi, rdi
    jz .out
    mov esi, MEDIA_OUT_MAX + MRES_size
    SYSCALL SYS_munmap
    mov qword [shared], 0
.out:
    ret

child:
    ; nothing but the pipe whose closing says the job is over
    mov ebx, [pipe_fds + 4]
    test ebx, ebx
    jz .above
    xor edi, edi
    lea esi, [rbx - 1]
    xor edx, edx
    SYSCALL SYS_close_range
.above:
    lea edi, [rbx + 1]
    mov esi, -1
    xor edx, edx
    SYSCALL SYS_close_range

    ; the job's memory, mapped now since it cannot be asked for later
    mov r12, MEDIA_ARENA_MAX
.map:
    xor edi, edi
    mov rsi, r12
    mov edx, PROT_READ | PROT_WRITE
    mov r10d, MAP_PRIVATE | MAP_ANONYMOUS | MAP_NORESERVE
    mov r8, -1
    xor r9d, r9d
    SYSCALL SYS_mmap
    cmp rax, -4096
    jbe .mapped
    shr r12, 1
    cmp r12, 64 << 20
    jae .map
    jmp m_fail
.mapped:
    mov [arena_base], rax
    mov [arena_next], rax
    mov [arena_high], rax
    add rax, r12
    mov [arena_end], rax

    mov rax, [shared]
    add rax, MRES_size
    mov [out_base], rax
    mov qword [out_pos], 0
    mov qword [out_cap], MEDIA_OUT_MAX
    mov qword [out_flags], 0

    mov qword [rlimit], MEDIA_SECONDS
    mov qword [rlimit + 8], MEDIA_SECONDS
    mov edi, RLIMIT_CPU
    lea rsi, [rlimit]
    SYSCALL SYS_setrlimit
    mov edi, PR_SET_NO_NEW_PRIVS
    mov esi, 1
    xor edx, edx
    xor r10d, r10d
    xor r8d, r8d
    SYSCALL SYS_prctl
    mov edi, PR_SET_SECCOMP
    mov esi, 1                      ; SECCOMP_MODE_STRICT
    xor edx, edx
    xor r10d, r10d
    xor r8d, r8d
    SYSCALL SYS_prctl

    mov rdi, [job_args]
    mov rsi, [job_args + 8]
    mov rdx, [job_args + 16]
    mov rcx, [job_args + 24]
    mov rax, rsp
    and rsp, -16
    call [job_fn]

    mov rbx, [shared]
    mov rax, [out_pos]
    mov [rbx + MRES.len], rax
    mov rax, [out_flags]
    mov [rbx + MRES.flags], rax
    mov qword [rbx + MRES.status], 1
    xor edi, edi
    SYSCALL SYS_exit                ; strict mode has no exit_group

; m_fail: the input cannot be worked on. Only in a job.
FUNC m_fail
    mov edi, 1
    SYSCALL SYS_exit

; m_alloc(size) -> rax = that many zero bytes, aligned to 64. All registers but
; rax are kept.
FUNC m_alloc
    push rcx
    push rdx
    push rdi
    mov rax, [arena_end]
    sub rax, [arena_next]
    cmp rdi, rax
    ja m_fail
    add rdi, 63
    and rdi, -64
    mov rax, [arena_next]
    lea rdx, [rax + rdi]
    cmp rdx, [arena_end]
    ja m_fail
    mov [arena_next], rdx
    ; memory used before has to be cleared again
    mov rcx, [arena_high]
    cmp rax, rcx
    jae .fresh
    push rax
    cmp rcx, rdx
    cmova rcx, rdx
    sub rcx, rax
    mov rdi, rax
    xor eax, eax
    rep stosb
    pop rax
.fresh:
    cmp rdx, [arena_high]
    jbe .out
    mov [arena_high], rdx
.out:
    pop rdi
    pop rdx
    pop rcx
    ret

; m_mark() -> rax; m_release(mark): free what was allocated since
FUNC m_mark
    mov rax, [arena_next]
    ret
FUNC m_release
    mov [arena_next], rdi
    ret

; ----------------------------------------------------------------- output ---
; All of these keep every register they are not documented to change.

; out_reserve(len) -> rax = where to write len bytes
FUNC out_reserve
    push rdx
    mov rax, [out_pos]
    mov rdx, [out_cap]
    sub rdx, rax
    cmp rdi, rdx
    ja m_fail
    lea rdx, [rax + rdi]
    mov [out_pos], rdx
    add rax, [out_base]
    pop rdx
    ret

; out_put(ptr, len)
FUNC out_put
    push rax
    push rcx
    push rsi
    push rdi
    mov rax, [out_cap]
    sub rax, [out_pos]
    cmp rsi, rax
    ja m_fail
    mov rcx, rsi
    mov rsi, rdi
    mov rdi, [out_base]
    add rdi, [out_pos]
    add [out_pos], rcx
    rep movsb
    pop rdi
    pop rsi
    pop rcx
    pop rax
    ret

; out_byte(dil)
FUNC out_byte
    push rax
    push rdx
    mov rax, [out_pos]
    cmp rax, [out_cap]
    jae m_fail
    mov rdx, [out_base]
    mov [rdx + rax], dil
    inc qword [out_pos]
    pop rdx
    pop rax
    ret

%macro OUT_WORD 3               ; name, size, swap
FUNC %1
    push rax
    push rdi
    mov edi, %2
    call out_reserve
    mov rdi, [rsp]
%if %3
%if %2 = 2
    rol di, 8
%else
    bswap edi
%endif
%endif
%if %2 = 2
    mov [rax], di
%else
    mov [rax], edi
%endif
    pop rdi
    pop rax
    ret
%endmacro

OUT_WORD out_le16, 2, 0
OUT_WORD out_be16, 2, 1
OUT_WORD out_le32, 4, 0
OUT_WORD out_be32, 4, 1

; out_addr(pos) -> rax = the byte of the output at pos
FUNC out_addr
    mov rax, [out_base]
    add rax, rdi
    ret

; --------------------------------------------------------------- sniffing ---

; m_sniff(ptr, len) -> eax = FMT_*
FUNC m_sniff
    xor eax, eax
    cmp rsi, 12
    jb .out
    mov edx, [rdi]
    mov ecx, edx
    and ecx, 0xffffff
    cmp ecx, 0x00ffd8ff
    je .jpeg
    cmp edx, 0x474e5089
    je .png
    cmp edx, 'RIFF'
    je .riff
    cmp edx, 'GIF8'
    je .gif
    cmp edx, 0x002a4949             ; II 42
    je .tiff
    cmp edx, 0x2a004d4d             ; MM 42
    je .tiff
    cmp cx, 0x0aff
    je .jxl
    cmp edx, 0x0c000000             ; the JPEG XL container's signature box
    jne .ftyp
    cmp dword [rdi + 4], 'JXL '
    je .jxl
.ftyp:
    cmp dword [rdi + 4], 'ftyp'
    jne .out
    ; the major brand, then the compatible ones
    mov ecx, [rdi]
    bswap ecx
    cmp rcx, rsi
    cmova rcx, rsi
    mov edx, 8
.brand:
    lea r8, [rdx + 4]
    cmp r8, rcx
    ja .out
    mov r9d, [rdi + rdx]
    cmp r9d, 'avif'
    je .avif
    cmp r9d, 'avis'
    je .avif
    cmp r9d, 'heic'
    je .heic
    cmp r9d, 'heix'
    je .heic
    cmp r9d, 'hevc'
    je .heic
    cmp r9d, 'hevx'
    je .heic
    cmp r9d, 'mif1'
    je .mif
.next_brand:
    add rdx, 4
    cmp rdx, 12
    jne .brand
    add rdx, 4                      ; the minor version
    jmp .brand
.mif:                               ; says nothing by itself: keep looking
    jmp .next_brand
.jpeg:
    mov eax, FMT_JPEG
    ret
.png:
    cmp dword [rdi + 4], 0x0a1a0a0d
    jne .none
    mov eax, FMT_PNG
    ret
.riff:
    cmp dword [rdi + 8], 'WEBP'
    jne .none
    mov eax, FMT_WEBP
    ret
.gif:
    mov eax, FMT_GIF
    ret
.tiff:
    mov eax, FMT_TIFF
    ret
.jxl:
    mov eax, FMT_JXL
    ret
.avif:
    mov eax, FMT_AVIF
    ret
.heic:
    mov eax, FMT_HEIC
    ret
.none:
    xor eax, eax
.out:
    ret
