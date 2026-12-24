; JSON output. Parsing arrives with the API in a later phase.

%include "macros.inc"
%include "structs.inc"

extern sb_put, sb_putc

section .rodata
hex_digits: db "0123456789abcdef"
LSTR unicode_prefix, "\u00"

section .text

; json_escape(sb, ptr, len): append the contents of a JSON string,
; without the surrounding quotes. Preserves rdi.
FUNC json_escape
    push rbx
    push r12
    push r13
    mov rbx, rsi
    lea r12, [rsi + rdx]
.loop:
    cmp rbx, r12
    jae .done
    movzx r13d, byte [rbx]
    inc rbx
    cmp r13d, '"'
    je .quoted
    cmp r13d, '\'
    je .quoted
    cmp r13d, 32
    jb .control
    mov esi, r13d
    call sb_putc
    jmp .loop
.quoted:
    mov esi, '\'
    call sb_putc
    mov esi, r13d
    call sb_putc
    jmp .loop
.control:
    cmp r13d, 10
    je .newline
    cmp r13d, 13
    je .return
    cmp r13d, 9
    je .tab
    lea rsi, [unicode_prefix]
    mov edx, unicode_prefix_len
    call sb_put
    mov eax, r13d
    shr eax, 4
    lea rcx, [hex_digits]
    movzx esi, byte [rcx + rax]
    call sb_putc
    mov eax, r13d
    and eax, 15
    lea rcx, [hex_digits]
    movzx esi, byte [rcx + rax]
    call sb_putc
    jmp .loop
.newline:
    mov r13d, 'n'
    jmp .quoted
.return:
    mov r13d, 'r'
    jmp .quoted
.tab:
    mov r13d, 't'
    jmp .quoted
.done:
    pop r13
    pop r12
    pop rbx
    ret
