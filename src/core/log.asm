; One log line per write(), so lines from different workers do not interleave.
;   [2026-12-24T12:00:00 INFO   server] message key="value"
; Timestamps are UTC (upstream uses local time; zoneinfo is not parsed yet).

%include "macros.inc"
%include "structs.inc"

extern env_get, sb_init, sb_put, sb_putc, sb_put_u64
extern json_escape, time_now, time_fmt_iso, write_all

%define LINE_MAX 4096

section .rodata
level_text:   db "INFO ", "WARN ", "ERROR"
level_color:  db "32", "33", "31"
LSTR color_on, 27, "["
LSTR color_off, 27, "[0m"
LSTR name_no_color, "ZIPLINE_NO_COLOR"

section .bss
line:      resb LINE_MAX
line_sb:   resb SB_size
use_color: resb 1

section .text

; log_init(): colour only on a terminal and when ZIPLINE_NO_COLOR is unset
FUNC log_init
    mov byte [use_color], 0
    sub rsp, 64                 ; struct termios
    mov edi, 1
    mov esi, TCGETS
    mov rdx, rsp
    SYSCALL SYS_ioctl
    add rsp, 64
    test rax, rax
    js .done
    lea rdi, [name_no_color]
    mov esi, name_no_color_len
    call env_get
    test rax, rax
    jz .enable
    test rdx, rdx
    jnz .done
.enable:
    mov byte [use_color], 1
.done:
    ret

; log_begin(level 0=info 1=warn 2=error, name, name_len)
FUNC log_begin
    push rbx
    push r12
    push r13
    mov ebx, edi
    mov r12, rsi
    mov r13, rdx

    lea rdi, [line_sb]
    lea rsi, [line]
    mov edx, LINE_MAX - 1       ; keep room for the newline
    call sb_init
    mov esi, '['
    call sb_putc
    call time_now
    lea rdi, [line_sb]
    mov rsi, rax
    call time_fmt_iso
    mov esi, ' '
    call sb_putc

    cmp byte [use_color], 0
    je .level
    lea rsi, [color_on]
    mov edx, color_on_len
    call sb_put
    lea rsi, [level_color]
    lea rsi, [rsi + rbx * 2]
    mov edx, 2
    call sb_put
    mov esi, 'm'
    call sb_putc
.level:
    imul eax, ebx, 5
    lea rsi, [level_text]
    add rsi, rax
    mov edx, 5
    call sb_put
    cmp byte [use_color], 0
    je .name
    lea rsi, [color_off]
    mov edx, color_off_len
    call sb_put
.name:
    mov esi, ' '
    call sb_putc
    mov esi, ' '
    call sb_putc
    mov rsi, r12
    mov rdx, r13
    call sb_put
    mov esi, ']'
    call sb_putc
    mov esi, ' '
    call sb_putc
    pop r13
    pop r12
    pop rbx
    ret

; log_msg(ptr, len): trusted text only; untrusted data goes through log_kv
FUNC log_msg
    mov rdx, rsi
    mov rsi, rdi
    lea rdi, [line_sb]
    jmp sb_put

; log_kv(key, key_len, value, value_len): value is quoted and escaped
FUNC log_kv
    push rbx
    push r12
    mov rbx, rdx
    mov r12, rcx
    mov rdx, rsi
    mov rsi, rdi
    lea rdi, [line_sb]
    push rsi
    push rdx
    mov esi, ' '
    call sb_putc
    pop rdx
    pop rsi
    call sb_put
    mov esi, '='
    call sb_putc
    mov esi, '"'
    call sb_putc
    mov rsi, rbx
    mov rdx, r12
    call json_escape
    mov esi, '"'
    call sb_putc
    pop r12
    pop rbx
    ret

; log_kv_u64(key, key_len, value)
FUNC log_kv_u64
    push rbx
    mov rbx, rdx
    mov rdx, rsi
    mov rsi, rdi
    lea rdi, [line_sb]
    push rsi
    push rdx
    mov esi, ' '
    call sb_putc
    pop rdx
    pop rsi
    call sb_put
    mov esi, '='
    call sb_putc
    mov rsi, rbx
    call sb_put_u64
    pop rbx
    ret

; log_end(): terminate and write the line
FUNC log_end
    mov rax, [line_sb + SB.len]
    lea rsi, [line]
    mov byte [rsi + rax], 10
    lea rdx, [rax + 1]
    mov edi, 1
    jmp write_all
