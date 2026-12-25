; Test-only front end to the media jobs.
;   mediatool strip IN OUT          takes the metadata out
;   mediatool sniff IN              prints the format number
;   mediatool decode IN OUT         the picture as decode_job writes it
;   mediatool avif IN               exits 1 if ffmpeg would lose some of it
;   mediatool convert IN OUT FORMAT QUALITY   FORMAT as FMT_*
; Prints the job's flags. Exit status: the MEDIA_* of the job.
; IN ends where an unmapped page begins, so reading past it is a crash.

%include "macros.inc"
%include "media.inc"

extern media_run, media_release, media_out, media_out_len, media_flags
extern avif_beyond_ffmpeg, m_sniff, strip_job, decode_job, convert_job, read_file, write_all, fmt_u64

%define IN_MAX (256 << 20)
%define MAP_NORESERVE 0x4000

section .bss align=16
input:    resq 1
in_len:   resq 1
argv:     resq 1
number:   resb 32

section .rodata
cmd_strip: db "strip", 0
cmd_sniff: db "sniff", 0
cmd_avif: db "avif", 0
cmd_decode: db "decode", 0
cmd_convert: db "convert", 0

section .text

; is_command(rdi = argument, rsi = name) -> ZF
is_command:
.next:
    mov al, [rdi]
    cmp al, [rsi]
    jne .out
    test al, al
    jz .out
    inc rdi
    inc rsi
    jmp .next
.out:
    ret

; number_of(rdi = digits) -> rax
number_of:
    xor eax, eax
.digit:
    movzx edx, byte [rdi]
    sub edx, '0'
    cmp edx, 9
    ja .out
    imul rax, rax, 10
    add rax, rdx
    inc rdi
    jmp .digit
.out:
    ret

; load(rdi = path)
load:
    push rbx
    mov rbx, rdi
    xor edi, edi
    mov esi, IN_MAX
    mov edx, PROT_READ | PROT_WRITE
    mov r10d, MAP_PRIVATE | MAP_ANONYMOUS | MAP_NORESERVE
    mov r8, -1
    xor r9d, r9d
    SYSCALL SYS_mmap
    cmp rax, -4096
    ja fail
    mov [input], rax
    mov rdi, rbx
    mov rsi, rax
    mov edx, IN_MAX
    call read_file
    test rax, rax
    js fail
    mov [in_len], rax
    call guard
    pop rbx
    ret

; guard: moves the input so that it ends at a page boundary with nothing after
guard:
    push rbx
    push r12
    mov rbx, [in_len]
    lea r12, [rbx + 4095]
    and r12, -4096                  ; the pages the input needs
    xor edi, edi
    lea rsi, [r12 + 4096]
    mov edx, PROT_READ | PROT_WRITE
    mov r10d, MAP_PRIVATE | MAP_ANONYMOUS
    mov r8, -1
    xor r9d, r9d
    SYSCALL SYS_mmap
    cmp rax, -4096
    ja fail
    lea rdi, [rax + r12]
    mov r12, rdi
    mov esi, 4096
    mov edx, PROT_NONE
    SYSCALL SYS_mprotect
    test rax, rax
    js fail
    mov rdi, r12
    sub rdi, rbx
    mov rsi, [input]
    mov [input], rdi
    mov rcx, rbx
    rep movsb
    pop r12
    pop rbx
    ret

; save(rdi = path): the job's output
save:
    push rbx
    mov rsi, rdi
    mov edi, AT_FDCWD
    mov edx, O_WRONLY | O_CREAT | O_TRUNC
    mov r10d, 0o644
    SYSCALL SYS_openat
    test rax, rax
    js fail
    mov rbx, rax
    mov rdi, rax
    mov rsi, [media_out]
    mov rdx, [media_out_len]
    call write_all
    test rax, rax
    jnz fail
    pop rbx
    ret

print_number:
    mov rsi, rdi
    lea rdi, [number]
    call fmt_u64
    mov byte [rax], 10
    inc rax
    lea rsi, [number]
    mov rdx, rax
    sub rdx, rsi
    mov edi, 1
    jmp write_all

fail:
    mov edi, 9
    SYSCALL SYS_exit_group

global _start:function
_start:
    mov r15, rsp
    and rsp, -16
    cmp qword [r15], 3
    jb fail
    mov r14, [r15 + 16]             ; the command
    mov rdi, [r15 + 24]
    call load
    mov rdi, r14
    lea rsi, [cmd_sniff]
    call is_command
    jne .not_sniff
    mov rdi, [input]
    mov rsi, [in_len]
    call m_sniff
    mov edi, eax
    call print_number
    xor edi, edi
    jmp .exit
.not_sniff:
    mov rdi, r14
    lea rsi, [cmd_avif]
    call is_command
    jne .not_avif
    mov rdi, [input]
    mov rsi, [in_len]
    call avif_beyond_ffmpeg
    mov edi, eax
    jmp .exit
.not_avif:
    cmp qword [r15], 4
    jb fail
    xor ecx, ecx
    xor r8d, r8d
    mov rdi, r14
    lea rsi, [cmd_strip]
    call is_command
    lea rbx, [strip_job]
    je .run
    mov rdi, r14
    lea rsi, [cmd_decode]
    call is_command
    lea rbx, [decode_job]
    je .run
    mov rdi, r14
    lea rsi, [cmd_convert]
    call is_command
    jne fail
    cmp qword [r15], 6
    jb fail
    mov rdi, [r15 + 48]
    call number_of
    mov r12, rax
    mov rdi, [r15 + 40]
    call number_of
    mov rcx, rax                    ; format
    mov r8, r12                     ; quality
    lea rbx, [convert_job]
.run:
    mov rdi, rbx
    mov rsi, [input]
    mov rdx, [in_len]
    call media_run
    test eax, eax
    jnz .failed
    mov rdi, [r15 + 32]
    call save
    mov rdi, [media_flags]
    call print_number
    xor edi, edi
    jmp .exit
.failed:
    mov edi, eax
.exit:
    SYSCALL SYS_exit_group
