; Environment variables, including upstream's NAME_FILE indirection.

%include "macros.inc"

extern cstr_len, mem_copy, read_file
extern log_begin, log_msg, log_kv, log_end

%define NAME_MAX    128
%define VALUES_SIZE 16384

section .rodata
LSTR file_suffix, "_FILE"
LSTR log_name, "config"
LSTR msg_unreadable, "failed to read env value from file, skipping"
LSTR key_variable, "variable"

section .bss
env_table:   resq 1
name_buf:    resb NAME_MAX + 8
values:      resb VALUES_SIZE       ; contents of *_FILE settings
values_used: resq 1

section .text

; env_init(envp)
FUNC env_init
    mov [env_table], rdi
    mov qword [values_used], 0
    ret

; env_all() -> the NULL-terminated array of "NAME=value" the process started with
FUNC env_all
    mov rax, [env_table]
    ret

; env_get(name, len) -> rax = value | 0 when unset, rdx = length
FUNC env_get
    mov r8, [env_table]
    test r8, r8
    jz .none
.next:
    mov r9, [r8]
    test r9, r9
    jz .none
    xor ecx, ecx
.compare:
    cmp rcx, rsi
    je .name_matched
    mov al, [rdi + rcx]
    cmp al, [r9 + rcx]          ; the NUL of a shorter entry never matches
    jne .skip
    inc rcx
    jmp .compare
.name_matched:
    cmp byte [r9 + rcx], '='
    jne .skip
    lea rdi, [r9 + rcx + 1]
    call cstr_len
    mov rdx, rax
    mov rax, rdi
    ret
.skip:
    add r8, 8
    jmp .next
.none:
    xor eax, eax
    xor edx, edx
    ret

; env_mark() -> where the values read from files end, and env_release(mark) to
; drop the ones read since: settings are read again after a change.
FUNC env_mark
    mov rax, [values_used]
    ret

FUNC env_release
    mov [values_used], rdi
    ret

; env_setting(name, len) -> as env_get
; NAME_FILE wins over NAME; its file is read and trimmed. An unreadable file
; counts as unset. len must not exceed NAME_MAX.
FUNC env_setting
    push rbx
    push r12
    push r13
    mov rbx, rdi
    mov r12, rsi
    cmp rsi, NAME_MAX
    ja .direct

    lea rdi, [name_buf]
    mov rsi, rbx
    mov rdx, r12
    call mem_copy
    mov rdi, rax
    lea rsi, [file_suffix]
    mov edx, file_suffix_len
    call mem_copy

    lea rdi, [name_buf]
    lea rsi, [r12 + file_suffix_len]
    call env_get
    test rax, rax
    jz .direct
    test rdx, rdx
    jz .direct

    mov rdi, rax                ; path, NUL-terminated by the kernel
    lea rsi, [values]
    add rsi, [values_used]
    mov r13, rsi
    mov edx, VALUES_SIZE
    sub rdx, [values_used]
    call read_file
    test rax, rax
    js .unreadable
    add [values_used], rax

    ; trim ASCII whitespace from both ends
    lea rcx, [r13 + rax]        ; end
.trim_end:
    cmp rcx, r13
    jbe .trimmed
    cmp byte [rcx - 1], ' '
    ja .trim_start
    dec rcx
    jmp .trim_end
.trim_start:
    cmp byte [r13], ' '
    ja .trimmed
    inc r13
    jmp .trim_start
.trimmed:
    mov rax, r13
    mov rdx, rcx
    sub rdx, r13
    jmp .out

.unreadable:
    mov edi, 2                  ; error
    lea rsi, [log_name]
    mov edx, log_name_len
    call log_begin
    lea rdi, [msg_unreadable]
    mov esi, msg_unreadable_len
    call log_msg
    lea rdi, [key_variable]
    mov esi, key_variable_len
    mov rdx, rbx
    mov rcx, r12
    call log_kv
    call log_end
    xor eax, eax
    xor edx, edx
    jmp .out

.direct:
    mov rdi, rbx
    mov rsi, r12
    call env_get
.out:
    pop r13
    pop r12
    pop rbx
    ret
