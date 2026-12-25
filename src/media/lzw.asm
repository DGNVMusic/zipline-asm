; LZW in its two dialects: GIF's (first bit lowest, codes widen when the table
; needs it) and TIFF's (first bit highest, widening one code early).

%include "macros.inc"
%include "media.inc"

extern m_fail

%define LZW_MSB   0x100                 ; flags; the low byte is the root size
%define LZW_EARLY 0x200

%define CODES     4096
%define HASH_SIZE 16384

section .bss align=16
prefix:  resw CODES
suffix:  resb CODES
first:   resb CODES
lengths: resw CODES
keys:    resd HASH_SIZE                 ; (prefix << 8 | byte) + 1
values:  resw HASH_SIZE

section .text

; lzw_decode(src, len, dst, cap, flags) -> rax = bytes written. Stops at the
; end code, a full buffer or the end of the input.
FUNC lzw_decode
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    lea rbp, [rdi + rsi]            ; end of input
    mov rsi, rdi
    mov rdi, rdx                    ; output
    mov r15, rcx                    ; capacity
    mov r14, r8                     ; flags
    movzx ecx, r14b
    cmp ecx, 2
    jb .root_low
    cmp ecx, 8
    ja m_fail
    jmp .root_ok
.root_low:
    cmp ecx, 1
    jne m_fail
    mov ecx, 2                      ; one-bit pictures still use two
.root_ok:
    mov ebx, 1
    shl ebx, cl                     ; the clear code
    xor eax, eax
.root:
    lea rdx, [suffix]
    mov [rdx + rax], al
    lea rdx, [first]
    mov [rdx + rax], al
    lea rdx, [lengths]
    mov word [rdx + rax * 2], 1
    inc eax
    cmp eax, ebx
    jb .root
    lea r12d, [rcx + 1]             ; code size
    lea r13d, [rbx + 2]             ; next free code
    mov r9d, -1                     ; previous code
    xor r10d, r10d                  ; bit buffer
    xor r11d, r11d                  ; bits in it
    xor edx, edx                    ; written

.code:
    cmp rdx, r15
    jae .done
.fill:
    cmp r11d, r12d
    jae .have
    cmp rsi, rbp
    jae .done
    movzx eax, byte [rsi]
    inc rsi
    test r14d, LZW_MSB
    jnz .fill_msb
    mov ecx, r11d
    shl eax, cl
    or r10d, eax
    add r11d, 8
    jmp .fill
.fill_msb:
    shl r10d, 8
    or r10d, eax
    add r11d, 8
    jmp .fill
.have:
    mov ecx, r12d
    mov r8d, 1
    shl r8d, cl
    dec r8d                         ; mask
    test r14d, LZW_MSB
    jnz .take_msb
    mov eax, r10d
    and eax, r8d
    shr r10d, cl
    sub r11d, ecx
    jmp .got
.take_msb:
    sub r11d, ecx
    mov ecx, r11d
    mov eax, r10d
    shr eax, cl
    and eax, r8d
.got:
    cmp eax, ebx
    jne .not_clear
    movzx ecx, r14b
    cmp ecx, 1
    jne .clear_size
    mov ecx, 2
.clear_size:
    lea r12d, [rcx + 1]
    lea r13d, [rbx + 2]
    mov r9d, -1
    jmp .code
.not_clear:
    lea ecx, [rbx + 1]
    cmp eax, ecx
    je .done                        ; the end code
    cmp r9d, -1
    jne .following
    cmp eax, ebx
    jae m_fail
    mov [rdi + rdx], al
    inc rdx
    mov r9d, eax
    jmp .code
.following:
    cmp eax, r13d
    ja m_fail
    cmp r13d, CODES
    jae .full
    ; the new entry: the previous string and the first byte of this one
    lea rcx, [prefix]
    mov [rcx + r13 * 2], r9w
    lea rcx, [first]
    mov r8b, [rcx + r9]
    mov [rcx + r13], r8b
    cmp eax, r13d
    je .own
    mov r8b, [rcx + rax]
.own:
    lea rcx, [suffix]
    mov [rcx + r13], r8b
    lea rcx, [lengths]
    mov r8w, [rcx + r9 * 2]
    inc r8w
    mov [rcx + r13 * 2], r8w
    inc r13d
    ; widen when the next code would not fit
    mov ecx, r12d
    mov r8d, 1
    shl r8d, cl
    test r14d, LZW_EARLY
    jz .late
    dec r8d
.late:
    cmp r13d, r8d
    jb .output
    cmp r12d, 12
    jae .output
    inc r12d
    jmp .output
.full:
    cmp eax, r13d
    jae m_fail
.output:
    mov r9d, eax
    lea rcx, [lengths]
    movzx r8d, word [rcx + rax * 2] ; length
    lea rcx, [rdx + r8]             ; the end of the string in the output
.back:
    dec rcx
    cmp rcx, r15
    jae .skip
    push rdx
    lea rdx, [suffix]
    mov dl, [rdx + rax]
    mov [rdi + rcx], dl
    pop rdx
.skip:
    push rdx
    lea rdx, [prefix]
    movzx eax, word [rdx + rax * 2]
    pop rdx
    dec r8d
    jnz .back
    lea rcx, [lengths]
    movzx eax, word [rcx + r9 * 2]
    add rdx, rax
    jmp .code
.done:
    mov rax, rdx
    cmp rax, r15
    cmova rax, r15
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

; The encoder's state: rdi = output, r10 = bit buffer, r11d = bits in it,
; r12d = code size, r14 = flags.

; put_code(eax): r12d bits
put_code:
    test r14d, LZW_MSB
    jnz .msb
    mov ecx, r11d
    shl rax, cl
    or r10, rax
    add r11d, r12d
.lsb_byte:
    cmp r11d, 8
    jb .out
    mov [rdi], r10b
    inc rdi
    shr r10, 8
    sub r11d, 8
    jmp .lsb_byte
.msb:
    mov ecx, r12d
    shl r10, cl
    or r10, rax
    add r11d, r12d
.msb_byte:
    cmp r11d, 8
    jb .out
    lea ecx, [r11 - 8]
    mov rax, r10
    shr rax, cl
    mov [rdi], al
    inc rdi
    sub r11d, 8
    jmp .msb_byte
.out:
    ret

; lzw_encode(src, len, dst, flags) -> rax = bytes written; dst needs
; len * 3 / 2 + 16
FUNC lzw_encode
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    mov r14, rcx                    ; flags
    lea rbp, [rdi + rsi]            ; end of input
    mov rsi, rdi                    ; input
    mov rdi, rdx                    ; output
    push rdx                        ; its start
    movzx ecx, r14b
    cmp ecx, 2
    jae .root
    mov ecx, 2
.root:
    mov ebx, 1
    shl ebx, cl                     ; clear code
    lea r15d, [rcx + 1]             ; the first code size
    xor r10d, r10d
    xor r11d, r11d
    call .reset_table
    mov r12d, r15d
    mov eax, ebx
    call put_code
    cmp rsi, rbp
    jae .end
    movzx r8d, byte [rsi]           ; the string so far, as a code
    inc rsi
.byte:
    cmp rsi, rbp
    jae .last
    movzx r9d, byte [rsi]
    inc rsi
    mov eax, r8d
    shl eax, 8
    or eax, r9d
    inc eax                         ; the key
    imul edx, eax, 0x9e3779b1
    shr edx, 18                     ; 14 bits
.probe:
    lea rcx, [keys]
    cmp dword [rcx + rdx * 4], eax
    je .known
    cmp dword [rcx + rdx * 4], 0
    je .unknown
    inc edx
    and edx, HASH_SIZE - 1
    jmp .probe
.known:
    lea rcx, [values]
    movzx r8d, word [rcx + rdx * 2]
    jmp .byte
.unknown:
    mov [rcx + rdx * 4], eax
    lea rcx, [values]
    mov [rcx + rdx * 2], r13w
    mov eax, r8d
    call put_code
    mov r8d, r9d
    call .grow
    jmp .byte
.last:
    mov eax, r8d
    call put_code
    call .grow
.end:
    lea eax, [rbx + 1]
    call put_code
    ; what is left of a byte
    test r11d, r11d
    jz .flushed
    mov rax, r10
    test r14d, LZW_MSB
    jz .last_byte
    mov ecx, 8
    sub ecx, r11d
    shl rax, cl
.last_byte:
    mov [rdi], al
    inc rdi
.flushed:
    mov rax, rdi
    pop rdx
    sub rax, rdx
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

; a code was written and the decoder will make an entry for it
.grow:
    inc r13d
    ; widen as the decoder does, which is one entry behind
    mov ecx, r12d
    mov eax, 1
    shl eax, cl
    test r14d, LZW_EARLY
    jz .limit_late
    dec eax
.limit_late:
    cmp r13d, eax
    jbe .room
    cmp r12d, 12
    jae .room
    inc r12d
.room:
    mov eax, CODES
    test r14d, LZW_EARLY
    jz .table
    mov eax, CODES - 2
.table:
    cmp r13d, eax
    jb .grown
    mov eax, ebx                    ; start the table over
    call put_code
    call .reset_table
    mov r12d, r15d
.grown:
    ret
.reset_table:
    push rdi
    push rax
    lea rdi, [keys]
    xor eax, eax
    mov ecx, HASH_SIZE
    rep stosd
    pop rax
    pop rdi
    lea r13d, [rbx + 2]             ; next code
    ret
