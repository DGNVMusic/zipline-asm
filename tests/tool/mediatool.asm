; Test-only front end to the media jobs.
;   mediatool strip IN OUT          takes the metadata out
;   mediatool sniff IN              prints the format number
; Prints the job's flags. Exit status: the MEDIA_* of the job.

%include "macros.inc"
%include "media.inc"

extern media_run, media_release, media_out, media_out_len, media_flags
extern m_sniff, strip_job, read_file, write_all, fmt_u64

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
    cmp qword [r15], 4
    jb fail
    mov rdi, r14
    lea rsi, [cmd_strip]
    call is_command
    jne fail
    lea rdi, [strip_job]
    mov rsi, [input]
    mov rdx, [in_len]
    xor ecx, ecx
    xor r8d, r8d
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
