; A strict DER reader: single-byte tags, definite and minimal lengths, nothing
; past the end of the enclosing element.

%include "macros.inc"
%include "asn1.inc"

section .text

; der_init(cursor, ptr, len)
FUNC der_init
    mov [rdi + DER.p], rsi
    add rsi, rdx
    mov [rdi + DER.end], rsi
    ret

; der_next(cursor) -> rax = tag | -EBADMSG, rsi = content, rdx = its length
; rdi is preserved. The element's own start is left in rcx.
FUNC der_next
    mov r8, [rdi + DER.p]
    mov r9, [rdi + DER.end]
    mov rcx, r8
    mov rax, r9
    sub rax, r8
    cmp rax, 2
    jb .bad
    movzx eax, byte [r8]
    mov edx, eax
    and edx, 0x1f
    cmp edx, 0x1f                   ; high tag numbers are not used here
    je .bad
    movzx edx, byte [r8 + 1]
    lea rsi, [r8 + 2]
    cmp edx, 0x80
    jb .have_length
    je .bad                         ; indefinite
    and edx, 0x7f
    cmp edx, 3
    ja .bad
    mov r10, r9
    sub r10, rsi
    cmp r10, rdx
    jb .bad
    cmp byte [rsi], 0               ; no leading zero in the length
    je .bad
    xor r10d, r10d
.length:
    shl r10, 8
    mov r11b, [rsi]
    mov r10b, r11b
    inc rsi
    dec edx
    jnz .length
    cmp r10, 0x80                   ; a short form would have done
    jb .bad
    mov rdx, r10
.have_length:
    mov r10, r9
    sub r10, rsi
    cmp rdx, r10
    ja .bad
    lea r10, [rsi + rdx]
    mov [rdi + DER.p], r10
    ret
.bad:
    mov rax, -EBADMSG
    xor edx, edx
    ret

; der_expect(cursor, tag) -> 0 | -EBADMSG, rsi = content, rdx = its length
FUNC der_expect
    push rbx
    mov rbx, rsi
    call der_next
    cmp rax, rbx
    jne .bad
    xor eax, eax
    pop rbx
    ret
.bad:
    mov rax, -EBADMSG
    xor edx, edx
    pop rbx
    ret

; der_enter(cursor, tag, inner) -> 0 | -EBADMSG: inner reads the content
FUNC der_enter
    push rbx
    mov rbx, rdx
    call der_expect
    test rax, rax
    jnz .out
    mov [rbx + DER.p], rsi
    add rsi, rdx
    mov [rbx + DER.end], rsi
.out:
    pop rbx
    ret

; der_peek(cursor) -> the next tag | -1 at the end
FUNC der_peek
    mov rax, -1
    mov rcx, [rdi + DER.p]
    cmp rcx, [rdi + DER.end]
    jae .done
    movzx eax, byte [rcx]
.done:
    ret

; der_done(cursor) -> 0 at the end | -EBADMSG
FUNC der_done
    xor eax, eax
    mov rcx, [rdi + DER.p]
    cmp rcx, [rdi + DER.end]
    je .done
    mov rax, -EBADMSG
.done:
    ret

; der_uint(cursor) -> 0 | -EBADMSG, rsi = the magnitude, rdx = its length
; A non-negative INTEGER, minimally encoded. Zero has length 0.
FUNC der_uint
    mov esi, DER_INTEGER
    call der_expect
    test rax, rax
    jnz .done
    test rdx, rdx
    jz .bad
    cmp byte [rsi], 0x80            ; negative
    jae .bad
    cmp byte [rsi], 0
    jne .done
    cmp rdx, 1
    je .strip
    cmp byte [rsi + 1], 0x80        ; a needless leading zero
    jb .bad
.strip:
    inc rsi
    dec rdx
.done:
    ret
.bad:
    mov rax, -EBADMSG
    xor edx, edx
    ret
