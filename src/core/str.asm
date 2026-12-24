; Byte-string primitives and the string builder.

%include "macros.inc"
%include "structs.inc"

section .text

; mem_copy(dst, src, len) -> dst + len
; Copies forwards, so it is safe for overlapping moves towards lower addresses.
FUNC mem_copy
    mov rcx, rdx
    rep movsb
    mov rax, rdi
    ret

; mem_eq(a, a_len, b, b_len) -> 1 | 0
FUNC mem_eq
    cmp rsi, rcx
    jne .no
    test rcx, rcx
    jz .yes
    mov rsi, rdx
    repe cmpsb
    jne .no
.yes:
    mov eax, 1
    ret
.no:
    xor eax, eax
    ret

; mem_eq_nocase(a, a_len, b, b_len) -> 1 | 0      (ASCII case folding)
FUNC mem_eq_nocase
    cmp rsi, rcx
    jne .no
    xor r8d, r8d
.loop:
    cmp r8, rsi
    je .yes
    movzx eax, byte [rdi + r8]
    movzx r9d, byte [rdx + r8]
    lea r10d, [rax - 'A']
    cmp r10d, 25
    ja .a_folded
    or eax, 32
.a_folded:
    lea r10d, [r9 - 'A']
    cmp r10d, 25
    ja .b_folded
    or r9d, 32
.b_folded:
    cmp eax, r9d
    jne .no
    inc r8
    jmp .loop
.yes:
    mov eax, 1
    ret
.no:
    xor eax, eax
    ret

; cstr_len(s) -> length
FUNC cstr_len
    xor eax, eax
.loop:
    cmp byte [rdi + rax], 0
    je .done
    inc rax
    jmp .loop
.done:
    ret

; find_byte(ptr, len, byte) -> index | -1
FUNC find_byte
    xor eax, eax
.loop:
    cmp rax, rsi
    jae .none
    cmp [rdi + rax], dl
    je .done
    inc rax
    jmp .loop
.none:
    mov rax, -1
.done:
    ret

; parse_u64(ptr, len) -> value | -EINVAL
; Plain decimal digits only, limited to the signed 64-bit range.
FUNC parse_u64
    xor eax, eax
    xor ecx, ecx
    test rsi, rsi
    jz .bad
.loop:
    movzx edx, byte [rdi + rcx]
    sub edx, '0'
    cmp edx, 9
    ja .bad
    imul rax, rax, 10
    jo .bad
    add rax, rdx
    jo .bad
    inc rcx
    cmp rcx, rsi
    jb .loop
    ret
.bad:
    mov rax, -EINVAL
    ret

; fmt_u64(dst, value) -> end of output          (dst needs 20 bytes)
FUNC fmt_u64
    sub rsp, 32
    mov rax, rsi
    mov r8d, 10
    mov ecx, 32
.digit:
    xor edx, edx
    div r8
    add dl, '0'
    dec rcx
    mov [rsp + rcx], dl
    test rax, rax
    jnz .digit
    lea rsi, [rsp + rcx]
    neg rcx
    add rcx, 32
    rep movsb
    mov rax, rdi
    add rsp, 32
    ret

; ---------------------------------------------------------------------------
; String builder. Every sb_ function preserves rdi, so calls can be chained.
; ---------------------------------------------------------------------------

; sb_init(sb, buf, cap)
FUNC sb_init
    mov [rdi + SB.ptr], rsi
    mov qword [rdi + SB.len], 0
    mov [rdi + SB.cap], rdx
    mov qword [rdi + SB.overflow], 0
    ret

; sb_put(sb, ptr, len)
FUNC sb_put
    mov rax, [rdi + SB.len]
    mov rcx, [rdi + SB.cap]
    sub rcx, rax
    cmp rdx, rcx
    ja .overflow
    mov r8, rdi
    mov rdi, [r8 + SB.ptr]
    add rdi, rax
    add [r8 + SB.len], rdx
    mov rcx, rdx
    rep movsb
    mov rdi, r8
    ret
.overflow:
    mov qword [rdi + SB.overflow], 1
    ret

; sb_putc(sb, char)
FUNC sb_putc
    mov rax, [rdi + SB.len]
    cmp rax, [rdi + SB.cap]
    jae .overflow
    mov rcx, [rdi + SB.ptr]
    mov [rcx + rax], sil
    inc qword [rdi + SB.len]
    ret
.overflow:
    mov qword [rdi + SB.overflow], 1
    ret

; sb_put_u64(sb, value)
FUNC sb_put_u64
    push rbx
    sub rsp, 32
    mov rbx, rdi
    mov rdi, rsp
    call fmt_u64
    mov rdx, rax
    sub rdx, rsp
    mov rsi, rsp
    mov rdi, rbx
    call sb_put
    add rsp, 32
    pop rbx
    ret

; sb_put_pad(sb, value, width): decimal, left-padded with zeros
FUNC sb_put_pad
    push rbx
    push r12
    push r13
    sub rsp, 32
    mov rbx, rdi
    mov r12, rdx
    mov rdi, rsp
    call fmt_u64
    mov r13, rax
    sub r13, rsp                ; digit count
.pad:
    cmp r12, r13
    jbe .digits
    mov rdi, rbx
    mov esi, '0'
    call sb_putc
    dec r12
    jmp .pad
.digits:
    mov rdi, rbx
    mov rsi, rsp
    mov rdx, r13
    call sb_put
    add rsp, 32
    pop r13
    pop r12
    pop rbx
    ret
