; JSON: string escaping, a parser and a writer.
;
; The parser accepts exactly RFC 8259 in valid UTF-8, to a fixed depth. It
; builds a tree in an arena; strings without escapes point into the input, so
; the input has to live as long as the tree. A lone surrogate escape becomes
; U+FFFD.

%include "macros.inc"
%include "structs.inc"

extern sb_put, sb_putc, mem_eq, arena_alloc

%define DEPTH_MAX 64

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

; ------------------------------------------------------------------ parser --
; Internal: r12 = position, r13 = end, rbx = arena, r14 = depth.

skip_space:
    cmp r12, r13
    jae .done
    mov al, [r12]
    cmp al, ' '
    je .skip
    cmp al, 9
    je .skip
    cmp al, 10
    je .skip
    cmp al, 13
    jne .done
.skip:
    inc r12
    jmp skip_space
.done:
    ret

new_node:                           ; -> rax = zeroed node | -ENOMEM
    mov rdi, rbx
    mov esi, JSON_size
    call arena_alloc
    test rax, rax
    js .done
    xor ecx, ecx
    mov [rax + JSON.type], rcx
    mov [rax + JSON.ptr], rcx
    mov [rax + JSON.len], rcx
    mov [rax + JSON.key], rcx
    mov [rax + JSON.key_len], rcx
    mov [rax + JSON.child], rcx
    mov [rax + JSON.next], rcx
.done:
    ret

; value() -> rax = node | -errno
value:
    push r15
    call skip_space
    cmp r12, r13
    jae .bad
    call new_node
    test rax, rax
    js .out
    mov r15, rax
    mov al, [r12]
    cmp al, '"'
    je .string
    cmp al, '{'
    je .object
    cmp al, '['
    je .array
    cmp al, 't'
    je .true
    cmp al, 'f'
    je .false
    cmp al, 'n'
    je .null

    ; number: -?(0|[1-9][0-9]*)(\.[0-9]+)?([eE][+-]?[0-9]+)?
    mov qword [r15 + JSON.type], J_NUMBER
    mov [r15 + JSON.ptr], r12
    cmp al, '-'
    jne .integer
    inc r12
.integer:
    cmp r12, r13
    jae .bad
    cmp byte [r12], '0'
    jne .nonzero
    inc r12
    jmp .fraction
.nonzero:
    call digits
    jz .bad
.fraction:
    cmp r12, r13
    jae .number_end
    cmp byte [r12], '.'
    jne .exponent
    inc r12
    call digits
    jz .bad
.exponent:
    cmp r12, r13
    jae .number_end
    mov al, [r12]
    or al, 32
    cmp al, 'e'
    jne .number_end
    inc r12
    cmp r12, r13
    jae .bad
    cmp byte [r12], '+'
    je .sign
    cmp byte [r12], '-'
    jne .exponent_digits
.sign:
    inc r12
.exponent_digits:
    call digits
    jz .bad
.number_end:
    mov rax, r12
    sub rax, [r15 + JSON.ptr]
    mov [r15 + JSON.len], rax
    jmp .ok

%macro WORD_VALUE 3                 ; label, word, type
%1:
    lea rax, [r12 + %%len]
    cmp rax, r13
    ja .bad
    mov rdi, r12
    mov esi, %%len
    lea rdx, [%%text]
    mov ecx, %%len
    jmp %%compare
%%text: db %2
%%len equ $ - %%text
%%compare:
    call mem_eq
    test eax, eax
    jz .bad
    add r12, %%len
    mov qword [r15 + JSON.type], %3
    jmp .ok
%endmacro
    WORD_VALUE .true, "true", J_TRUE
    WORD_VALUE .false, "false", J_FALSE
    WORD_VALUE .null, "null", J_NULL

.string:
    mov qword [r15 + JSON.type], J_STRING
    call string
    test rax, rax
    js .out
    mov [r15 + JSON.ptr], rax
    mov [r15 + JSON.len], rdx
    jmp .ok

.object:
    mov qword [r15 + JSON.type], J_OBJECT
    jmp .container
.array:
    mov qword [r15 + JSON.type], J_ARRAY
.container:
    inc r12
    inc r14
    cmp r14, DEPTH_MAX
    ja .bad
    push r15                        ; the container
    lea r15, [r15 + JSON.child]     ; where the next element is linked
    call skip_space
    mov rax, [rsp]
    mov cl, ']'
    cmp qword [rax + JSON.type], J_ARRAY
    je .first
    mov cl, '}'
.first:
    cmp r12, r13
    jae .bad_container
    cmp [r12], cl
    je .close

.element:
    mov rax, [rsp]
    cmp qword [rax + JSON.type], J_OBJECT
    jne .element_value
    call skip_space
    cmp r12, r13
    jae .bad_container
    cmp byte [r12], '"'
    jne .bad_container
    call string
    test rax, rax
    js .fail_container
    push rdx
    push rax
    call skip_space
    cmp r12, r13
    jae .bad_key
    cmp byte [r12], ':'
    jne .bad_key
    inc r12
    call value
    pop rcx                         ; key
    pop rdx                         ; key length
    test rax, rax
    js .fail_container
    mov [rax + JSON.key], rcx
    mov [rax + JSON.key_len], rdx
    jmp .link
.element_value:
    call value
    test rax, rax
    js .fail_container
.link:
    mov [r15], rax
    lea r15, [rax + JSON.next]
    mov rax, [rsp]
    inc qword [rax + JSON.len]
    call skip_space
    cmp r12, r13
    jae .bad_container
    cmp byte [r12], ','
    jne .expect_close
    inc r12
    jmp .element
.expect_close:
    mov rax, [rsp]
    mov cl, ']'
    cmp qword [rax + JSON.type], J_ARRAY
    je .check_close
    mov cl, '}'
.check_close:
    cmp [r12], cl
    jne .bad_container
.close:
    inc r12
    dec r14
    pop r15
.ok:
    mov rax, r15
    jmp .out
.bad_key:
    add rsp, 16
.bad_container:
    mov rax, -EINVAL
.fail_container:
    add rsp, 8
    jmp .out
.bad:
    mov rax, -EINVAL
.out:
    pop r15
    ret

; digits(): consume [0-9]*; ZF set when there were none
digits:
    mov rcx, r12
.next:
    cmp r12, r13
    jae .done
    movzx eax, byte [r12]
    sub eax, '0'
    cmp eax, 9
    ja .done
    inc r12
    jmp .next
.done:
    cmp r12, rcx
    ret

; hex4() -> eax = the value of four hex digits at r12 | -1
hex4:
    lea rax, [r12 + 4]
    cmp rax, r13
    ja .bad
    xor edx, edx
    mov ecx, 4
.next:
    movzx eax, byte [r12]
    inc r12
    sub eax, '0'
    cmp eax, 9
    jbe .add
    add eax, '0'
    or eax, 32
    sub eax, 'a'
    cmp eax, 5
    ja .bad
    add eax, 10
.add:
    shl edx, 4
    or edx, eax
    dec ecx
    jnz .next
    mov eax, edx
    ret
.bad:
    mov eax, -1
    ret

; utf8_length() -> eax = bytes in the sequence at r12 | 0 if malformed
; Rejects overlong forms, surrogates and values above U+10FFFF.
utf8_length:
    movzx eax, byte [r12]
    mov ecx, 2
    mov edx, 0x80                   ; range of the second byte
    mov esi, 0xbf
    cmp al, 0xc2
    jb .bad
    cmp al, 0xdf
    jbe .check
    mov ecx, 3
    cmp al, 0xe0
    jne .not_e0
    mov edx, 0xa0
.not_e0:
    cmp al, 0xed
    jne .not_ed
    mov esi, 0x9f
.not_ed:
    cmp al, 0xef
    jbe .check
    mov ecx, 4
    cmp al, 0xf0
    jne .not_f0
    mov edx, 0x90
.not_f0:
    cmp al, 0xf4
    jne .not_f4
    mov esi, 0x8f
.not_f4:
    ja .bad
.check:
    lea rax, [r12 + rcx]
    cmp rax, r13
    ja .bad
    movzx eax, byte [r12 + 1]
    cmp eax, edx
    jb .bad
    cmp eax, esi
    ja .bad
    mov edx, 2
.tail:
    cmp edx, ecx
    jae .good
    movzx eax, byte [r12 + rdx]
    and eax, 0xc0
    cmp eax, 0x80
    jne .bad
    inc edx
    jmp .tail
.good:
    mov eax, ecx
    ret
.bad:
    xor eax, eax
    ret

; string() -> rax = bytes, rdx = length | rax = -errno    (r12 at the quote)
string:
    push r15
    push rbp
    inc r12
    mov r15, r12                    ; content start
    xor ebp, ebp                    ; set when there is an escape
.scan:                              ; validate and find the closing quote
    cmp r12, r13
    jae .bad
    mov al, [r12]
    cmp al, '"'
    je .scanned
    cmp al, 0x20
    jb .bad                         ; raw control characters
    cmp al, '\'
    je .escape
    inc r12
    jmp .scan
.escape:
    mov ebp, 1
    add r12, 2                      ; the escape itself is checked below
    jmp .scan
.scanned:
    test ebp, ebp
    jnz .unescape
    mov rax, r15
    mov rdx, r12
    sub rdx, r15
    inc r12
    jmp .out

.unescape:                          ; the result is never longer than this
    mov rsi, r12
    sub rsi, r15
    mov rdi, rbx
    call arena_alloc
    test rax, rax
    js .out
    mov rbp, rax                    ; output start
    mov rdi, rax
    push r13
    mov r13, r12                    ; escapes may not run past the quote
    mov r12, r15
.copy:
    cmp r12, r13
    jae .copied
    mov al, [r12]
    inc r12
    cmp al, '\'
    je .escaped
.put:
    mov [rdi], al
    inc rdi
    jmp .copy
.escaped:
    cmp r12, r13
    jae .bad_copy
    mov al, [r12]
    inc r12
    cmp al, '"'
    je .put
    cmp al, '\'
    je .put
    cmp al, '/'
    je .put
%macro ESCAPE 2
    cmp al, %1
    jne %%next
    mov al, %2
    jmp .put
%%next:
%endmacro
    ESCAPE 'b', 8
    ESCAPE 'f', 12
    ESCAPE 'n', 10
    ESCAPE 'r', 13
    ESCAPE 't', 9
    cmp al, 'u'
    jne .bad_copy
    push rdi
    call hex4
    pop rdi
    cmp eax, -1
    je .bad_copy
    mov r8d, eax                    ; code point
    mov ecx, eax
    and ecx, 0xf800
    cmp ecx, 0xd800
    jne .encode
    cmp r8d, 0xdc00
    jae .lone                       ; a low surrogate on its own
    lea rax, [r12 + 6]
    cmp rax, r13
    ja .lone
    cmp word [r12], '\u'
    jne .lone
    mov r9, r12
    add r12, 2
    push rdi
    call hex4
    pop rdi
    cmp eax, -1
    je .bad_copy
    mov ecx, eax
    sub ecx, 0xdc00
    cmp ecx, 0x3ff
    ja .unpaired
    sub r8d, 0xd800
    shl r8d, 10
    lea r8d, [r8 + rcx + 0x10000]
    jmp .encode
.unpaired:
    mov r12, r9                     ; leave the second escape for the loop
.lone:
    mov r8d, 0xfffd
.encode:
    cmp r8d, 0x80
    jae .two
    mov eax, r8d
    jmp .put
.two:
%macro CONTINUATION 1               ; shift
    mov eax, r8d
    shr eax, %1
    and eax, 0x3f
    or eax, 0x80
    mov [rdi], al
    inc rdi
%endmacro
    mov eax, r8d
    cmp r8d, 0x800
    jae .three
    shr eax, 6
    or eax, 0xc0
    mov [rdi], al
    inc rdi
    CONTINUATION 0
    jmp .copy
.three:
    cmp r8d, 0x10000
    jae .four
    shr eax, 12
    or eax, 0xe0
    mov [rdi], al
    inc rdi
    CONTINUATION 6
    CONTINUATION 0
    jmp .copy
.four:
    shr eax, 18
    or eax, 0xf0
    mov [rdi], al
    inc rdi
    CONTINUATION 12
    CONTINUATION 6
    CONTINUATION 0
    jmp .copy
.bad_copy:
    pop r13
    jmp .bad
.copied:
    pop r13
    inc r12                         ; the closing quote
    mov rax, rbp
    mov rdx, rdi
    sub rdx, rbp
    jmp .out
.bad:
    mov rax, -EINVAL
.out:
    pop rbp
    pop r15
    ret

; utf8_valid(ptr, len) -> eax = 1 | 0
FUNC utf8_valid
    push r12
    push r13
    mov r12, rdi
    lea r13, [rdi + rsi]
.next:
    cmp r12, r13
    jae .yes
    cmp byte [r12], 0x80
    jae .multi
    inc r12
    jmp .next
.multi:
    call utf8_length
    test eax, eax
    jz .out
    add r12, rax
    jmp .next
.yes:
    mov eax, 1
.out:
    pop r13
    pop r12
    ret

; json_parse(arena, text, len) -> root node | -EINVAL | -ENOMEM
FUNC json_parse
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov rbx, rdi
    mov r12, rsi
    lea r13, [rsi + rdx]
    xor r14d, r14d
    mov rdi, rsi
    mov rsi, rdx
    call utf8_valid
    test eax, eax
    jz .bad
    call value
    test rax, rax
    js .out
    mov r15, rax
    call skip_space
    mov rax, r15
    cmp r12, r13
    je .out
.bad:
    mov rax, -EINVAL
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; json_get(node, name, len) -> member node | 0
; As JavaScript, the last of several members with one name wins.
FUNC json_get
    push rbx
    push r12
    push r13
    push r14
    xor r14d, r14d                  ; found
    test rdi, rdi
    jz .out
    cmp qword [rdi + JSON.type], J_OBJECT
    jne .out
    mov r12, rsi
    mov r13, rdx
    mov rbx, [rdi + JSON.child]
.next:
    test rbx, rbx
    jz .out
    mov rdi, [rbx + JSON.key]
    mov rsi, [rbx + JSON.key_len]
    mov rdx, r12
    mov rcx, r13
    call mem_eq
    test eax, eax
    cmovnz r14, rbx
    mov rbx, [rbx + JSON.next]
    jmp .next
.out:
    mov rax, r14
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; json_write(sb, node): compact JSON. Recursion is bounded by the parser.
FUNC json_write
    push rbx
    push r12
    push r13
    mov rbx, rdi
    mov r12, rsi
    mov rax, [r12 + JSON.type]
    cmp rax, J_NUMBER
    je .number
    cmp rax, J_STRING
    je .string
    cmp rax, J_ARRAY
    je .array
    cmp rax, J_OBJECT
    je .object
%macro LITERAL 2
    lea rsi, [%%text]
    mov edx, %%len
    jmp %%put
%%text: db %1
%%len equ $ - %%text
%%put:
    call sb_put
    jmp %2
%endmacro
    cmp rax, J_TRUE
    je .true
    cmp rax, J_FALSE
    je .false
    LITERAL "null", .out
.true:
    LITERAL "true", .out
.false:
    LITERAL "false", .out
.number:
    mov rsi, [r12 + JSON.ptr]
    mov rdx, [r12 + JSON.len]
    call sb_put
    jmp .out
.string:
    mov esi, '"'
    call sb_putc
    mov rsi, [r12 + JSON.ptr]
    mov rdx, [r12 + JSON.len]
    call json_escape
    mov esi, '"'
    call sb_putc
    jmp .out
.array:
    mov esi, '['
    call sb_putc
    jmp .elements
.object:
    mov esi, '{'
    call sb_putc
.elements:
    mov r13, [r12 + JSON.child]
.element:
    test r13, r13
    jz .close
    cmp qword [r12 + JSON.type], J_OBJECT
    jne .element_value
    mov rdi, rbx
    mov esi, '"'
    call sb_putc
    mov rsi, [r13 + JSON.key]
    mov rdx, [r13 + JSON.key_len]
    call json_escape
    mov esi, '"'
    call sb_putc
    mov esi, ':'
    call sb_putc
.element_value:
    mov rdi, rbx
    mov rsi, r13
    call json_write
    mov r13, [r13 + JSON.next]
    test r13, r13
    jz .close
    mov rdi, rbx
    mov esi, ','
    call sb_putc
    jmp .element
.close:
    mov rdi, rbx
    mov esi, ']'
    cmp qword [r12 + JSON.type], J_ARRAY
    je .put_close
    mov esi, '}'
.put_close:
    call sb_putc
.out:
    mov rdi, rbx
    pop r13
    pop r12
    pop rbx
    ret
