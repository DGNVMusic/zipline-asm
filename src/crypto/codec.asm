; Hex, base64 and constant-time comparison.

%include "macros.inc"
%include "crypto.inc"

section .rodata
hex_digits: db "0123456789abcdef"
b64_std:    db "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
b64_url:    db "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_"

section .text

; ct_eq(a, b, len) -> 1 | 0         (time depends only on len)
FUNC ct_eq
    xor eax, eax
    xor ecx, ecx
.loop:
    cmp rcx, rdx
    jae .done
    mov r8b, [rdi + rcx]
    xor r8b, [rsi + rcx]
    or al, r8b
    inc rcx
    jmp .loop
.done:
    test al, al
    sete al
    movzx eax, al
    ret

; hex_encode(dst, src, len) -> dst + 2 * len
; Reads each byte before writing its two digits, so src may sit len bytes
; above dst (in-place expansion).
FUNC hex_encode
    lea r8, [hex_digits]
    xor ecx, ecx
.loop:
    cmp rcx, rdx
    jae .done
    movzx eax, byte [rsi + rcx]
    mov r9d, eax
    shr eax, 4
    and r9d, 15
    movzx eax, byte [r8 + rax]
    movzx r9d, byte [r8 + r9]
    mov [rdi], al
    mov [rdi + 1], r9b
    add rdi, 2
    inc rcx
    jmp .loop
.done:
    mov rax, rdi
    ret

; hex_value: al = character -> al = 0..15, CF set if not a hex digit
hex_value:
    sub al, '0'
    cmp al, 9
    jbe .ok
    add al, '0'
    or al, 32
    sub al, 'a'
    cmp al, 5
    ja .bad
    add al, 10
.ok:
    clc
    ret
.bad:
    stc
    ret

; hex_decode(dst, src, len) -> len / 2 | -EINVAL
FUNC hex_decode
    test rdx, 1
    jnz .bad
    xor ecx, ecx
    xor r8d, r8d
.loop:
    cmp rcx, rdx
    jae .done
    mov al, [rsi + rcx]
    call hex_value
    jc .bad
    mov r9b, al
    shl r9b, 4
    mov al, [rsi + rcx + 1]
    call hex_value
    jc .bad
    or al, r9b
    mov [rdi + r8], al
    inc r8
    add rcx, 2
    jmp .loop
.done:
    mov rax, r8
    ret
.bad:
    mov rax, -EINVAL
    ret

; b64_encode(dst, src, len, flags) -> output length
FUNC b64_encode
    lea r8, [b64_std]
    lea rax, [b64_url]
    test ecx, B64_URL
    cmovnz r8, rax
    mov r9, rdi                     ; start of output
    mov r10, rdx                    ; remaining
    mov r11d, ecx                   ; flags
.triple:
    cmp r10, 3
    jb .tail
    movzx eax, byte [rsi]
    shl eax, 8
    mov al, [rsi + 1]
    shl eax, 8
    mov al, [rsi + 2]
    mov ecx, 4
    call .emit
    add rsi, 3
    sub r10, 3
    jmp .triple
.tail:
    test r10, r10
    jz .done
    movzx eax, byte [rsi]
    shl eax, 8
    cmp r10, 2
    jb .one
    mov al, [rsi + 1]
.one:
    shl eax, 8
    lea ecx, [r10 + 1]              ; characters that carry data
    call .emit
    test r11d, B64_NOPAD
    jnz .done
    mov ecx, 3
    sub rcx, r10
.pad:
    mov byte [rdi], '='
    inc rdi
    dec rcx
    jnz .pad
.done:
    mov rax, rdi
    sub rax, r9
    ret

.emit:                              ; eax = 24 bits, ecx = characters
    shl eax, 8
.next:
    rol eax, 6
    mov edx, eax
    and edx, 63
    mov dl, [r8 + rdx]
    mov [rdi], dl
    inc rdi
    dec ecx
    jnz .next
    ret

; b64_decode(dst, src, len) -> output length | -EINVAL
; Takes either alphabet, padded or not. dst needs len * 3 / 4 bytes.
FUNC b64_decode
    test rdx, rdx
    jz .empty
    cmp byte [rsi + rdx - 1], '='
    jne .unpadded
    test rdx, 3
    jnz .bad
    dec rdx
    cmp byte [rsi + rdx - 1], '='
    jne .unpadded
    dec rdx
.unpadded:
    mov rax, rdx
    and eax, 3
    cmp eax, 1
    je .bad
    xor ecx, ecx                    ; input index
    xor r8d, r8d                    ; output length
    xor r9d, r9d                    ; bit buffer
    xor r10d, r10d                  ; bits held
.loop:
    cmp rcx, rdx
    jae .done
    movzx eax, byte [rsi + rcx]
    inc rcx
    lea r11d, [rax - 'A']
    cmp r11d, 25
    jbe .have
    lea r11d, [rax - 'a']
    cmp r11d, 25
    ja .not_lower
    add r11d, 26
    jmp .have
.not_lower:
    lea r11d, [rax - '0']
    cmp r11d, 9
    ja .not_digit
    add r11d, 52
    jmp .have
.not_digit:
    mov r11d, 62
    cmp al, '+'
    je .have
    cmp al, '-'
    je .have
    mov r11d, 63
    cmp al, '/'
    je .have
    cmp al, '_'
    jne .bad
.have:
    shl r9d, 6
    or r9d, r11d
    add r10d, 6
    cmp r10d, 8
    jb .loop
    sub r10d, 8
    mov eax, r9d
    xchg ecx, r10d                  ; shift count must be in cl
    shr eax, cl
    xchg ecx, r10d
    mov [rdi + r8], al
    inc r8
    jmp .loop
.done:
    mov rax, r8
    ret
.empty:
    xor eax, eax
    ret
.bad:
    mov rax, -EINVAL
    ret
