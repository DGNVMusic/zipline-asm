; A CBOR reader (RFC 8949) for WebAuthn: definite lengths only, as CTAP2's
; canonical form requires, no tags, and integers that fit in 63 bits. Map keys
; are integers or text, and none comes twice. Strings point into the input; the
; items live in the caller's array.

%include "macros.inc"
%include "cbor.inc"

extern mem_eq

section .bss align=8
c_start: resq 1             ; the input
c_p:     resq 1
c_end:   resq 1
c_free:  resq 1             ; the next unused item
c_last:  resq 1             ; past the array

section .text

; argument(cl = additional information) -> rax, CF on a bad or cut argument
argument:
    cmp cl, 24
    jb .direct
    cmp cl, 27
    ja .bad                         ; reserved, or indefinite
    sub cl, 24
    mov eax, 1
    shl eax, cl                     ; 1, 2, 4 or 8 bytes
    mov rdx, [c_end]
    sub rdx, [c_p]
    cmp rdx, rax
    jb .bad
    mov rsi, [c_p]
    mov rdx, rax
    xor eax, eax
.byte:
    shl rax, 8
    mov al, [rsi]
    inc rsi
    dec rdx
    jnz .byte
    mov [c_p], rsi
    clc
    ret
.direct:
    movzx eax, cl
    clc
    ret
.bad:
    stc
    ret

; item(rdi = depth) -> rax = the item | 0
item:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12, rdi
    cmp r12, CB_DEPTH_MAX
    ja .bad
    mov rsi, [c_p]
    cmp rsi, [c_end]
    jae .bad
    mov rbx, [c_free]
    cmp rbx, [c_last]
    jae .bad
    add qword [c_free], CB_size
    xor eax, eax
    mov [rbx + CB.type], rax
    mov [rbx + CB.val], rax
    mov [rbx + CB.ptr], rax
    mov [rbx + CB.child], rax
    mov [rbx + CB.next], rax

    movzx r13d, byte [rsi]
    inc qword [c_p]
    mov ecx, r13d
    and ecx, 31
    shr r13d, 5                     ; the major type
    cmp r13d, 7
    je .simple
    cmp r13d, 6
    je .bad
    call argument
    jc .bad
    test rax, rax
    js .bad
    mov [rbx + CB.val], rax
    cmp r13d, 1
    ja .sized
    mov qword [rbx + CB.type], CB_INT
    jne .done                       ; unsigned
    not rax                         ; -1 - n
    mov [rbx + CB.val], rax
    jmp .done
.sized:
    mov [rbx + CB.type], r13
    mov rdx, [c_end]
    sub rdx, [c_p]
    cmp rax, rdx                    ; every byte or element needs one at least
    ja .bad
    cmp r13d, CB_ARRAY
    jae .container
    mov rsi, [c_p]
    mov [rbx + CB.ptr], rsi
    add [c_p], rax
    jmp .done
.container:
    mov r14, rax                    ; items left
    cmp r13d, CB_MAP
    jne .counted
    add r14, r14
.counted:
    lea r15, [rbx + CB.child]       ; where the next one is linked
.child:
    test r14, r14
    jz .children
    lea rdi, [r12 + 1]
    call item
    test rax, rax
    jz .bad
    mov [r15], rax
    lea r15, [rax + CB.next]
    dec r14
    jmp .child
.children:
    cmp r13d, CB_MAP
    jne .done
    mov rdi, rbx
    call keys_ok
    test eax, eax
    jz .bad
    jmp .done
.simple:
    mov r13d, ecx
    cmp ecx, 31
    je .bad                         ; a break with nothing to end
    call argument                   ; simple values and floats
    jc .bad
    mov qword [rbx + CB.type], CB_OTHER
    cmp r13d, 20
    jb .done
    cmp r13d, 22
    ja .done
    lea rax, [r13 - 20 + CB_FALSE]
    mov [rbx + CB.type], rax
.done:
    mov rax, rbx
    jmp .out
.bad:
    xor eax, eax
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; keys_ok(rdi = map) -> 1 | 0: every key an integer or text, each once
keys_ok:
    push rbx
    push r12
    push r13
    mov rbx, [rdi + CB.child]       ; the key looked at
    mov r12, rbx                    ; the first one
.key:
    test rbx, rbx
    jz .good
    mov rax, [rbx + CB.type]
    cmp rax, CB_INT
    je .kind
    cmp rax, CB_TEXT
    jne .bad
.kind:
    mov r13, r12                    ; the ones before it
.earlier:
    cmp r13, rbx
    je .next
    mov rax, [rbx + CB.type]
    cmp rax, [r13 + CB.type]
    jne .step
    cmp rax, CB_INT
    jne .text
    mov rax, [rbx + CB.val]
    cmp rax, [r13 + CB.val]
    je .bad
    jmp .step
.text:
    mov rdi, [rbx + CB.ptr]
    mov rsi, [rbx + CB.val]
    mov rdx, [r13 + CB.ptr]
    mov rcx, [r13 + CB.val]
    call mem_eq
    test eax, eax
    jnz .bad
.step:
    mov rax, [r13 + CB.next]        ; its value
    mov r13, [rax + CB.next]
    jmp .earlier
.next:
    mov rax, [rbx + CB.next]
    mov rbx, [rax + CB.next]
    jmp .key
.good:
    mov eax, 1
    jmp .out
.bad:
    xor eax, eax
.out:
    pop r13
    pop r12
    pop rbx
    ret

; cbor_decode(data, len, items, count) -> rax = the first item | 0,
; rdx = the bytes it took. More may follow it.
FUNC cbor_decode
    mov [c_start], rdi
    mov [c_p], rdi
    add rsi, rdi
    mov [c_end], rsi
    mov [c_free], rdx
    imul rcx, rcx, CB_size
    add rcx, rdx
    mov [c_last], rcx
    sub rsp, 8
    xor edi, edi
    call item
    add rsp, 8
    mov rdx, [c_p]
    sub rdx, [c_start]
    ret

; cbor_int_key(map, key) -> the value of that integer key | 0
FUNC cbor_int_key
    xor eax, eax
    test rdi, rdi
    jz .out
    cmp qword [rdi + CB.type], CB_MAP
    jne .out
    mov rdi, [rdi + CB.child]
.pair:
    test rdi, rdi
    jz .out
    mov rdx, [rdi + CB.next]        ; the value
    test rdx, rdx
    jz .out
    cmp qword [rdi + CB.type], CB_INT
    jne .next
    cmp [rdi + CB.val], rsi
    cmove rax, rdx
.next:
    mov rdi, [rdx + CB.next]
    jmp .pair
.out:
    ret

; cbor_text_key(map, name, len) -> the value of that text key | 0
FUNC cbor_text_key
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12, rsi
    mov r13, rdx
    xor r14d, r14d
    xor ebx, ebx
    test rdi, rdi
    jz .out
    cmp qword [rdi + CB.type], CB_MAP
    jne .out
    mov rbx, [rdi + CB.child]
.pair:
    test rbx, rbx
    jz .out
    mov r15, [rbx + CB.next]
    test r15, r15
    jz .out
    cmp qword [rbx + CB.type], CB_TEXT
    jne .next
    mov rdi, [rbx + CB.ptr]
    mov rsi, [rbx + CB.val]
    mov rdx, r12
    mov rcx, r13
    call mem_eq
    test eax, eax
    cmovnz r14, r15
.next:
    mov rbx, [r15 + CB.next]
    jmp .pair
.out:
    mov rax, r14
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
