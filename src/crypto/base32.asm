; Base32 (RFC 4648), for TOTP secrets. They are written without padding, and
; read as strictly as upstream's library reads them.

%include "macros.inc"

section .rodata
alphabet: db "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567"

section .text

; b32_encode(dst, src, len) -> the length, without padding
FUNC b32_encode
    mov r8, rdi                     ; start of the output
    xor eax, eax                    ; bit buffer
    xor ecx, ecx                    ; bits held
    lea r9, [rsi + rdx]
    lea r10, [alphabet]
.byte:
    cmp rsi, r9
    jae .tail
    shl eax, 8
    mov al, [rsi]
    inc rsi
    add ecx, 8
.char:
    sub ecx, 5
    mov edx, eax
    shr edx, cl
    and edx, 31
    mov dl, [r10 + rdx]
    mov [rdi], dl
    inc rdi
    cmp ecx, 5
    jae .char
    jmp .byte
.tail:
    test ecx, ecx
    jz .done
    neg ecx
    add ecx, 5
    shl eax, cl
    and eax, 31
    mov al, [r10 + rax]
    mov [rdi], al
    inc rdi
.done:
    mov rax, rdi
    sub rax, r8
    ret

; b32_decode(dst, src, len, max) -> the number of bytes | -EINVAL. Either case,
; padding optional, leftover bits zero; -EINVAL too when more than max bytes
; would result.
FUNC b32_decode
    mov r8, rcx                     ; max
    mov r9, rdx                     ; characters before the padding
.strip:
    test r9, r9
    jz .stripped
    cmp byte [rsi + r9 - 1], '='
    jne .stripped
    dec r9
    jmp .strip
.stripped:
    ; more padding than rounds the data up to eight is refused
    lea rax, [r9 + 7]
    and rax, -8
    cmp rdx, rax
    ja .bad
    mov eax, r9d
    and eax, 7                      ; 1, 3 and 6 characters cannot end a group
    cmp eax, 1
    je .bad
    cmp eax, 3
    je .bad
    cmp eax, 6
    je .bad
    xor r10d, r10d                  ; input index
    xor r11d, r11d                  ; output length
    xor eax, eax                    ; bit buffer
    xor ecx, ecx                    ; bits held
.char:
    cmp r10, r9
    jae .end
    movzx edx, byte [rsi + r10]
    inc r10
    push rdx
    sub edx, '2'
    cmp edx, 5
    ja .letter
    add edx, 26
    add rsp, 8
    jmp .value
.letter:
    pop rdx
    or edx, 32
    sub edx, 'a'
    cmp edx, 25
    ja .bad
.value:
    shl eax, 5
    or eax, edx
    add ecx, 5
    cmp ecx, 8
    jb .char
    sub ecx, 8
    cmp r11, r8
    jae .bad
    mov edx, eax
    shr edx, cl
    mov [rdi + r11], dl
    inc r11
    jmp .char
.end:
    mov edx, 1
    shl edx, cl
    dec edx
    test eax, edx                   ; what is left over
    jnz .bad
    mov rax, r11
    ret
.bad:
    mov rax, -EINVAL
    ret
