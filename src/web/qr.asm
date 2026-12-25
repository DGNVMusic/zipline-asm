; QR codes (ISO/IEC 18004) for the TOTP enrolment: byte mode, error correction
; level M, the smallest version that fits, and the mask chosen by the same
; scores as the library upstream uses, so the modules match its. The working
; storage is static: one code at a time.

%include "macros.inc"
%include "structs.inc"
%include "app.inc"

extern mem_copy, sb_put, sb_putc, sb_put_u64

%define SIZE_MAX   177              ; version 40
%define CELLS      (SIZE_MAX * SIZE_MAX)
%define CODEWORDS  3706
%define ECC_MAX    30
%define QUIET      4

section .rodata
; per version, level M: error correction codewords in each block, and blocks
ecc_per_block:
    db 10, 16, 26, 18, 24, 16, 18, 22, 22, 26, 30, 22, 22, 24, 24, 28, 28, 26, 26, 26
    db 26, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28
block_count:
    db 1, 1, 1, 2, 2, 4, 4, 4, 5, 5, 5, 8, 9, 9, 10, 10, 11, 13, 14, 16
    db 17, 17, 18, 20, 21, 23, 25, 26, 28, 29, 31, 33, 35, 37, 38, 40, 43, 45, 47, 49

section .bss align=16
global qr_modules, qr_size, qr_mask, qr_version
qr_modules:  resb CELLS             ; 1: dark
reserved:    resb CELLS             ; 1: a function pattern, never masked
qr_size:     resq 1
qr_mask:     resq 1
qr_version:  resq 1
data:        resb CODEWORDS         ; the data codewords, then nothing
stream:      resb CODEWORDS         ; interleaved with error correction
ecc:         resb CODEWORDS         ; block after block
n_total:     resq 1
n_data:      resq 1
n_ecc:       resq 1                 ; in each block
n_blocks:    resq 1
gf_exp:      resb 512
gf_log:      resb 256
generator:   resb ECC_MAX + 1
align_pos:   resq 8
align_count: resq 1

section .text

; -------------------------------------------------------------- the field ----

gf_init:
    mov eax, 1
    xor ecx, ecx
    lea rsi, [gf_exp]
    lea rdi, [gf_log]
.power:
    mov [rsi + rcx], al
    mov [rsi + rcx + 255], al
    mov [rdi + rax], cl
    add eax, eax
    test eax, 0x100
    jz .next
    xor eax, 0x11d
.next:
    inc ecx
    cmp ecx, 255
    jb .power
    ret

; gf_mul(dil = a, sil = b) -> al
gf_mul:
    xor eax, eax
    movzx edi, dil
    movzx esi, sil
    test edi, edi
    jz .out
    test esi, esi
    jz .out
    lea rdx, [gf_log]
    movzx edi, byte [rdx + rdi]
    movzx esi, byte [rdx + rsi]
    add edi, esi
    lea rdx, [gf_exp]
    movzx eax, byte [rdx + rdi]
.out:
    ret

; make_generator(): the product of (x - a^i) for i below n_ecc, highest first,
; without its leading 1
make_generator:
    push rbx
    push r12
    push r13
    lea rbx, [generator]
    mov ecx, ECC_MAX + 1
    mov rdi, rbx
    xor eax, eax
    rep stosb
    mov r13, [n_ecc]
    mov byte [rbx + r13 - 1], 1     ; the polynomial 1
    xor r12d, r12d                  ; i
.root:
    cmp r12, r13
    jae .out
    xor ecx, ecx                    ; j
.coefficient:
    movzx edi, byte [rbx + rcx]
    lea rax, [gf_exp]
    movzx esi, byte [rax + r12]
    push rcx
    call gf_mul
    pop rcx
    lea rdx, [rcx + 1]
    cmp rdx, r13
    jae .last
    xor al, [rbx + rcx + 1]
.last:
    mov [rbx + rcx], al
    inc rcx
    cmp rcx, r13
    jb .coefficient
    inc r12
    jmp .root
.out:
    pop r13
    pop r12
    pop rbx
    ret

; remainder(rdi = out (n_ecc bytes), rsi = block, rdx = length)
remainder:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    mov r14, [n_ecc]
    mov rcx, r14
    xor eax, eax
    rep stosb
.byte:
    test r13, r13
    jz .out
    mov r15b, [r12]
    xor r15b, [rbx]                 ; the factor
    inc r12
    dec r13
    xor ecx, ecx
.shift:
    lea rdx, [rcx + 1]
    xor eax, eax
    cmp rdx, r14
    jae .top
    mov al, [rbx + rdx]
.top:
    mov [rbx + rcx], al
    lea rdx, [generator]
    movzx edi, byte [rdx + rcx]
    movzx esi, r15b
    push rcx
    call gf_mul
    pop rcx
    xor [rbx + rcx], al
    inc rcx
    cmp rcx, r14
    jb .shift
    jmp .byte
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; ------------------------------------------------------------- codewords ----

; capacity(rdi = version): set n_total, n_ecc, n_blocks, n_data
capacity:
    imul rax, rdi, 16
    add rax, 128
    imul rax, rdi
    add rax, 64                     ; raw modules
    cmp rdi, 2
    jb .counted
    mov rcx, rax
    mov rax, rdi
    xor edx, edx
    mov r8d, 7
    div r8
    add rax, 2                      ; alignment patterns a side
    imul rdx, rax, 25
    sub rdx, 10
    imul rdx, rax
    sub rdx, 55
    sub rcx, rdx
    mov rax, rcx
    cmp rdi, 7
    jb .counted
    sub rax, 36
.counted:
    shr rax, 3
    mov [n_total], rax
    lea rdx, [ecc_per_block]
    movzx ecx, byte [rdx + rdi - 1]
    mov [n_ecc], rcx
    lea rdx, [block_count]
    movzx edx, byte [rdx + rdi - 1]
    mov [n_blocks], rdx
    imul rcx, rdx
    sub rax, rcx
    mov [n_data], rax
    ret

; put_bits(eax = value, ecx = count), r8 = bit position in `data`
put_bits:
    test ecx, ecx
    jz .out
    dec ecx
    bt eax, ecx
    jnc .zero
    mov rdx, r8
    shr rdx, 3
    lea r9, [data]
    mov r10d, r8d
    and r10d, 7
    mov r11d, 0x80
    push rcx
    mov ecx, r10d
    shr r11d, cl
    pop rcx
    or [r9 + rdx], r11b
.zero:
    inc r8
    jmp put_bits
.out:
    ret

; ------------------------------------------------------------- the matrix ----

; set(rdi = row, rsi = column, dl = dark): a function module
set:
    imul rax, rdi, 1
    imul rax, [qr_size]
    add rax, rsi
    lea rcx, [qr_modules]
    mov [rcx + rax], dl
    lea rcx, [reserved]
    mov byte [rcx + rax], 1
    ret

; finder(rdi = row, rsi = column) with its separator
finder:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r14, rdi
    mov r15, rsi
    mov r12, -1                     ; r
.row:
    mov r13, -1                     ; c
.column:
    mov rbx, r14
    add rbx, r12
    cmp rbx, [qr_size]
    jae .next                       ; also negative
    mov rax, r15
    add rax, r13
    cmp rax, [qr_size]
    jae .next
    xor edx, edx
    cmp r12, 6                      ; unsigned: -1 is above
    ja .not_side
    cmp r13, 0
    je .dark
    cmp r13, 6
    je .dark
.not_side:
    cmp r13, 6
    ja .not_edge
    cmp r12, 0
    je .dark
    cmp r12, 6
    je .dark
.not_edge:
    lea rax, [r12 - 2]
    cmp rax, 2
    ja .put
    lea rax, [r13 - 2]
    cmp rax, 2
    ja .put
.dark:
    mov edx, 1
.put:
    mov rdi, rbx
    lea rsi, [r15 + r13]
    call set
.next:
    inc r13
    cmp r13, 7
    jle .column
    inc r12
    cmp r12, 7
    jle .row
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

timing:
    push rbx
    mov rbx, 8
.next:
    mov rax, [qr_size]
    sub rax, 8
    cmp rbx, rax
    jae .out
    mov rdx, rbx
    not rdx
    and edx, 1                      ; dark on even positions
    push rdx
    mov rdi, rbx
    mov esi, 6
    call set
    pop rdx
    mov edi, 6
    mov rsi, rbx
    call set
    inc rbx
    jmp .next
.out:
    pop rbx
    ret

; alignment(): the 5x5 patterns, everywhere but on the finders
alignment:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov rax, [qr_version]
    cmp rax, 1
    je .out
    xor edx, edx
    mov ecx, 7
    div rcx
    add rax, 2
    mov rbx, rax                    ; positions a side
    mov [align_count], rax
    ; the step between them
    mov r12d, 26
    cmp qword [qr_size], 145
    je .stepped
    mov rax, [qr_size]
    sub rax, 13
    lea rcx, [rbx + rbx - 2]
    add rax, rcx
    dec rax
    xor edx, edx
    div rcx                         ; rounded up
    lea r12, [rax + rax]
.stepped:
    lea r13, [align_pos]
    mov qword [r13], 6
    mov rax, [qr_size]
    sub rax, 7
    lea rcx, [rbx - 1]
.position:
    test rcx, rcx
    jz .placed
    mov [r13 + 8 * rcx], rax
    sub rax, r12
    dec rcx
    jmp .position
.placed:
    xor r14d, r14d                  ; i
.i:
    xor r15d, r15d                  ; j
.j:
    lea rax, [rbx - 1]
    test r14, r14
    jnz .not_first
    test r15, r15
    jz .skip
    cmp r15, rax
    je .skip
.not_first:
    cmp r14, rax
    jne .draw
    test r15, r15
    jz .skip
.draw:
    mov r12, -2                     ; r
.r:
    push r13
    mov r13, -2                     ; c
.c:
    mov rdx, 1
    cmp r12, -2
    je .put
    cmp r12, 2
    je .put
    cmp r13, -2
    je .put
    cmp r13, 2
    je .put
    mov rax, r12
    or rax, r13
    jz .put
    xor edx, edx
.put:
    lea rax, [align_pos]
    mov rdi, [rax + 8 * r14]
    add rdi, r12
    mov rsi, [rax + 8 * r15]
    add rsi, r13
    call set
    inc r13
    cmp r13, 2
    jle .c
    pop r13
    inc r12
    cmp r12, 2
    jle .r
.skip:
    inc r15
    cmp r15, rbx
    jb .j
    inc r14
    cmp r14, rbx
    jb .i
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; bch(eax = data, ecx = data shifted up by the degree r8d, edx = polynomial)
; -> eax = the remainder
bch:
    xor r9d, r9d
    mov eax, ecx
.next:
    bsr r10d, eax
    jz .done
    bsr r11d, edx
    sub r10d, r11d
    js .done
    mov ecx, r10d
    mov r9d, edx
    shl r9d, cl
    xor eax, r9d
    jmp .next
.done:
    ret

; format_info(rdi = mask)
format_info:
    push rbx
    push r12
    push r13
    mov r12, rdi                    ; level M is 00
    mov ecx, edi
    shl ecx, 10
    mov edx, 0x537
    call bch
    mov rbx, r12
    shl rbx, 10
    or rbx, rax
    xor rbx, 0x5412
    xor r13d, r13d                  ; i
.bit:
    mov rdx, rbx
    mov rcx, r13
    shr rdx, cl
    and edx, 1
    mov r12, rdx
    mov rdi, r13                    ; the column of 8, downwards
    cmp r13, 6
    jb .down
    inc rdi
    cmp r13, 8
    jb .down
    mov rdi, [qr_size]
    sub rdi, 15
    add rdi, r13
.down:
    mov esi, 8
    call set
    mov rdx, r12
    mov rsi, [qr_size]              ; the row of 8, leftwards
    sub rsi, r13
    dec rsi
    cmp r13, 8
    jb .across
    mov esi, 7
    je .across
    mov esi, 14
    sub rsi, r13
.across:
    mov edi, 8
    call set
    inc r13
    cmp r13, 15
    jb .bit
    mov rdi, [qr_size]
    sub rdi, 8
    mov esi, 8
    mov edx, 1
    call set
    pop r13
    pop r12
    pop rbx
    ret

version_info:
    push rbx
    push r12
    push r13
    mov r12, [qr_version]
    cmp r12, 7
    jb .out
    mov rcx, r12
    shl rcx, 12
    mov edx, 0x1f25
    call bch
    mov rbx, r12
    shl rbx, 12
    or rbx, rax
    xor r13d, r13d
.bit:
    mov r12, rbx
    mov rcx, r13
    shr r12, cl
    and r12d, 1
    mov rax, r13
    xor edx, edx
    mov ecx, 3
    div rcx                         ; rax = row, rdx = column offset
    mov rsi, [qr_size]
    sub rsi, 11
    add rsi, rdx
    mov rdi, rax
    push rdi
    push rsi
    mov rdx, r12
    call set
    pop rdi                         ; and the transposed one
    pop rsi
    mov rdx, r12
    call set
    inc r13
    cmp r13, 18
    jb .bit
.out:
    pop r13
    pop r12
    pop rbx
    ret

; place(): the codewords, in two-column strips, up and down from the right
place:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12, [qr_size]
    dec r12                         ; row
    mov r13, -1                     ; direction
    xor r14d, r14d                  ; bit of the stream
    mov r15, [qr_size]
    dec r15                         ; column
.strip:
    cmp r15, 0
    jle .out
    cmp r15, 6
    jne .down
    dec r15
.down:
    xor ebx, ebx                    ; 0, then 1 to the left
.cell:
    mov rax, r12
    imul rax, [qr_size]
    add rax, r15
    sub rax, rbx
    lea rcx, [reserved]
    cmp byte [rcx + rax], 0
    jne .taken
    xor edx, edx
    mov rcx, r14
    shr rcx, 3
    cmp rcx, [n_total]
    jae .put
    lea rsi, [stream]
    movzx edx, byte [rsi + rcx]
    mov rcx, r14
    not ecx
    and ecx, 7
    shr edx, cl
    and edx, 1
.put:
    lea rcx, [qr_modules]
    mov [rcx + rax], dl
    inc r14
.taken:
    inc ebx
    cmp ebx, 2
    jb .cell
    add r12, r13
    cmp r12, [qr_size]
    jb .down                        ; unsigned: -1 is past the end
    sub r12, r13
    neg r13
    sub r15, 2
    jmp .strip
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; apply_mask(rdi = mask): flip the data modules it selects; twice undoes it
apply_mask:
    push rbx
    push r12
    push r13
    mov r12, rdi
    xor ebx, ebx                    ; row (i)
.row:
    xor r13d, r13d                  ; column (j)
.column:
    mov rax, rbx
    imul rax, [qr_size]
    add rax, r13
    mov r8, rax
    lea rcx, [reserved]
    cmp byte [rcx + rax], 0
    jne .next
    mov r9, rbx
    imul r9, r13                    ; i j
    lea rax, [rbx + r13]
    cmp r12, 1
    jb .sum                         ; 0: (i + j) % 2
    je .rows
    cmp r12, 3
    jb .columns
    je .diagonal
    cmp r12, 5
    jb .blocks
    je .five
    mov rax, r9
    xor edx, edx
    mov ecx, 3
    div rcx
    cmp r12, 6
    jne .seven
    mov rax, r9                     ; ((i j) % 2 + (i j) % 3) % 2
    and eax, 1
    add rax, rdx
    and eax, 1
    jmp .test
.seven:                             ; ((i j) % 3 + (i + j) % 2) % 2
    lea rax, [rbx + r13]
    and eax, 1
    add rax, rdx
    and eax, 1
    jmp .test
.sum:
    and eax, 1
    jmp .test
.rows:
    mov rax, rbx
    and eax, 1
    jmp .test
.columns:
    mov rax, r13
    jmp .third
.diagonal:
.third:
    xor edx, edx
    mov ecx, 3
    div rcx
    mov rax, rdx
    jmp .test
.blocks:                            ; (i / 2 + j / 3) % 2
    mov rax, r13
    xor edx, edx
    mov ecx, 3
    div rcx
    mov rdx, rbx
    shr rdx, 1
    add rax, rdx
    and eax, 1
    jmp .test
.five:                              ; (i j) % 2 + (i j) % 3 == 0
    mov rax, r9
    xor edx, edx
    mov ecx, 3
    div rcx
    mov rax, r9
    and eax, 1
    add rax, rdx
.test:
    test rax, rax
    jnz .next
    lea rcx, [qr_modules]
    xor byte [rcx + r8], 1
.next:
    inc r13
    cmp r13, [qr_size]
    jb .column
    inc rbx
    cmp rbx, [qr_size]
    jb .row
    pop r13
    pop r12
    pop rbx
    ret

; lines(rsi = step along a line, rdx = step to the next line) -> rax = the run
; (N1) and finder-like (N3) penalties of the lines in that direction
lines:
    push rbx
    push r12
    push r13
    push r14
    push r15
    push rbp
    mov rbp, rsi
    mov r15, rdx
    xor r12d, r12d                  ; points
    lea r13, [qr_modules]           ; the line
    mov r14, [qr_size]              ; lines left
.line:
    mov r8, r13
    mov r9d, 2                      ; the colour of the run: none yet
    xor r10d, r10d                  ; its length
    xor r11d, r11d                  ; the last 11 modules
    xor ebx, ebx                    ; position
.module:
    movzx eax, byte [r8]
    cmp eax, r9d
    jne .new
    inc r10d
    jmp .counted
.new:
    cmp r10d, 5
    jb .short
    lea r12, [r12 + r10 - 2]        ; 3 + (length - 5)
.short:
    mov r9d, eax
    mov r10d, 1
.counted:
    add r11d, r11d
    and r11d, 0x7ff
    or r11d, eax
    cmp ebx, 10
    jb .next
    cmp r11d, 0x5d0
    je .finder
    cmp r11d, 0x05d
    jne .next
.finder:
    add r12, 40
.next:
    add r8, rbp
    inc ebx
    cmp rbx, [qr_size]
    jb .module
    cmp r10d, 5
    jb .ended
    lea r12, [r12 + r10 - 2]
.ended:
    add r13, r15
    dec r14
    jnz .line
    mov rax, r12
    pop rbp
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; penalty() -> rax
penalty:
    push rbx
    push r12
    push r13
    mov esi, 1
    mov rdx, [qr_size]
    call lines
    mov rbx, rax
    mov rsi, [qr_size]
    mov edx, 1
    call lines
    add rbx, rax

    ; 2x2 blocks of one colour, and the dark modules
    mov r8, [qr_size]
    lea r9, [qr_modules]
    xor r10d, r10d                  ; row
    xor r12d, r12d                  ; dark
.row:
    xor r11d, r11d                  ; column
.column:
    movzx eax, byte [r9]
    add r12, rax
    lea rcx, [r8 - 1]
    cmp r11, rcx
    jae .next
    cmp r10, rcx
    jae .next
    movzx ecx, byte [r9 + 1]
    add eax, ecx
    movzx ecx, byte [r9 + r8]
    add eax, ecx
    movzx ecx, byte [r9 + r8 + 1]
    add eax, ecx
    test eax, eax
    jz .block
    cmp eax, 4
    jne .next
.block:
    add rbx, 3
.next:
    inc r9
    inc r11
    cmp r11, r8
    jb .column
    inc r10
    cmp r10, r8
    jb .row

    ; |ceil(100 dark / total / 5) - 10| * 10
    imul rax, r12, 20
    mov rcx, r8
    imul rcx, r8
    add rax, rcx
    dec rax
    xor edx, edx
    div rcx
    sub rax, 10
    jns .positive
    neg rax
.positive:
    imul rax, rax, 10
    add rax, rbx
    pop r13
    pop r12
    pop rbx
    ret

; qr_encode(text, len) -> the modules a side | 0 when it does not fit. The
; modules are in qr_modules, row by row.
FUNC qr_encode
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12, rdi
    mov r13, rsi
    call gf_init

    mov rbx, 1                      ; version
.version:
    mov rdi, rbx
    call capacity
    mov rax, r13
    cmp rax, CODEWORDS
    ja .too_long
    shl rax, 3
    add rax, 12                     ; mode and an 8-bit count
    cmp rbx, 10
    jb .sized
    add rax, 8
.sized:
    mov rcx, [n_data]
    shl rcx, 3
    cmp rax, rcx
    jbe .fits
    inc rbx
    cmp rbx, 40
    jbe .version
.too_long:
    xor eax, eax
    jmp .out
.fits:
    mov [qr_version], rbx
    lea rax, [rbx * 4 + 17]
    mov [qr_size], rax

    ; the data codewords
    lea rdi, [data]
    mov ecx, CODEWORDS
    xor eax, eax
    rep stosb
    xor r8d, r8d                    ; bits written
    mov eax, 4                      ; byte mode
    mov ecx, 4
    call put_bits
    mov rax, r13
    mov ecx, 8
    cmp rbx, 10
    jb .count
    mov ecx, 16
.count:
    call put_bits
    xor r14d, r14d
.byte:
    cmp r14, r13
    jae .bytes_done
    movzx eax, byte [r12 + r14]
    mov ecx, 8
    call put_bits
    inc r14
    jmp .byte
.bytes_done:
    mov rcx, [n_data]
    shl rcx, 3
    lea rax, [r8 + 4]
    cmp rax, rcx
    ja .terminated
    mov r8, rax                     ; four zero bits
.terminated:
    add r8, 7
    shr r8, 3
    lea rdi, [data]
    mov eax, 0xec
.pad:
    cmp r8, [n_data]
    jae .padded
    mov [rdi + r8], al
    xor al, 0xec ^ 0x11
    inc r8
    jmp .pad
.padded:

    ; error correction: the first blocks are one codeword shorter
    call make_generator
    mov rax, [n_total]
    xor edx, edx
    div qword [n_blocks]
    mov r14, [n_blocks]
    sub r14, rdx                    ; short blocks
    mov r15, rax
    sub r15, [n_ecc]                ; data codewords in a short block
    xor ebx, ebx                    ; block
    lea r12, [data]
.block:
    mov rax, rbx
    imul rax, [n_ecc]
    lea rdi, [ecc]
    add rdi, rax
    mov rsi, r12
    mov rdx, r15
    cmp rbx, r14
    jb .length
    inc rdx
.length:
    add r12, rdx
    call remainder
    inc rbx
    cmp rbx, [n_blocks]
    jb .block

    ; interleave: the data codewords of every block in turn, then the others
    lea rdi, [stream]
    xor ecx, ecx                    ; index in a block
.i:
    cmp rcx, r15
    ja .data_done
    xor ebx, ebx
.r:
    cmp rcx, r15
    jb .have
    cmp rbx, r14
    jb .short                       ; past a short block's end
.have:
    ; where block rbx starts: rbx * r15 + max(0, rbx - short)
    mov rax, rbx
    imul rax, r15
    mov rdx, rbx
    sub rdx, r14
    jbe .start
    add rax, rdx
.start:
    add rax, rcx
    lea rdx, [data]
    mov al, [rdx + rax]
    mov [rdi], al
    inc rdi
.short:
    inc rbx
    cmp rbx, [n_blocks]
    jb .r
    inc rcx
    jmp .i
.data_done:
    xor ecx, ecx
.e:
    xor ebx, ebx
.eb:
    mov rax, rbx
    imul rax, [n_ecc]
    add rax, rcx
    lea rdx, [ecc]
    mov al, [rdx + rax]
    mov [rdi], al
    inc rdi
    inc rbx
    cmp rbx, [n_blocks]
    jb .eb
    inc rcx
    cmp rcx, [n_ecc]
    jb .e

    lea rdi, [qr_modules]
    mov ecx, CELLS
    xor eax, eax
    rep stosb
    lea rdi, [reserved]
    mov ecx, CELLS
    rep stosb
    xor edi, edi
    xor esi, esi
    call finder
    xor edi, edi
    mov rsi, [qr_size]
    sub rsi, 7
    call finder
    mov rdi, [qr_size]
    sub rdi, 7
    xor esi, esi
    call finder
    call timing
    call alignment
    xor edi, edi
    call format_info                ; reserves its modules
    call version_info
    call place

    xor ebx, ebx                    ; mask
    mov r12, -1                     ; the lowest penalty
    xor r13d, r13d                  ; its mask
.mask:
    mov rdi, rbx
    call format_info
    mov rdi, rbx
    call apply_mask
    call penalty
    cmp rax, r12
    jae .worse
    mov r12, rax
    mov r13, rbx
.worse:
    mov rdi, rbx
    call apply_mask
    inc rbx
    cmp rbx, 8
    jb .mask
    mov [qr_mask], r13
    mov rdi, r13
    call apply_mask
    mov rdi, r13
    call format_info
    mov rax, [qr_size]
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; qr_svg(sb): the last code as an SVG picture with its quiet zone, four pixels
; a module. sb needs qr_size^2 * 12 + 512 bytes.
FUNC qr_svg
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov rbx, rdi
    mov r12, [qr_size]
    add r12, 2 * QUIET              ; the side
    SBL `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 `
    mov rsi, r12
    call sb_put_u64
    mov rdi, rbx
    SBL " "
    mov rsi, r12
    call sb_put_u64
    mov rdi, rbx
    SBL `" width="`
    lea rsi, [r12 * 4]
    call sb_put_u64
    mov rdi, rbx
    SBL `" height="`
    lea rsi, [r12 * 4]
    call sb_put_u64
    mov rdi, rbx
    SBL `" shape-rendering="crispEdges"><path fill="#fff" d="M0 0H`
    mov rsi, r12
    call sb_put_u64
    mov rdi, rbx
    SBL "V"
    mov rsi, r12
    call sb_put_u64
    mov rdi, rbx
    SBL `H0z"/><path fill="#000" d="`
    xor r13d, r13d                  ; row
.row:
    xor r14d, r14d                  ; column
.column:
    cmp r14, [qr_size]
    jae .row_done
    mov rax, r13
    imul rax, [qr_size]
    add rax, r14
    lea rcx, [qr_modules]
    add rcx, rax                    ; the row from here on
    cmp byte [rcx], 0
    je .light
    xor r15d, r15d                  ; the run
.run:
    inc r15
    lea rdx, [r14 + r15]
    cmp rdx, [qr_size]
    jae .emit
    cmp byte [rcx + r15], 0
    jne .run
.emit:
    mov rdi, rbx
    SBL "M"
    lea rsi, [r14 + QUIET]
    call sb_put_u64
    mov rdi, rbx
    SBL " "
    lea rsi, [r13 + QUIET]
    call sb_put_u64
    mov rdi, rbx
    SBL "h"
    mov rsi, r15
    call sb_put_u64
    mov rdi, rbx
    SBL "v1h-"
    mov rsi, r15
    call sb_put_u64
    mov rdi, rbx
    SBL "z"
    add r14, r15
    jmp .column
.light:
    inc r14
    jmp .column
.row_done:
    inc r13
    cmp r13, [qr_size]
    jb .row
    mov rdi, rbx
    SBL `"/></svg>`
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
