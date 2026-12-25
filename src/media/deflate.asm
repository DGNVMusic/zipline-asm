; DEFLATE (RFC 1951) in the zlib wrapper (RFC 1950), both ways. For media jobs:
; bad input ends the job.

%include "macros.inc"
%include "media.inc"

extern m_fail, m_alloc, m_mark, m_release, out_byte, out_put

%define FAST_BITS 9

struc HUFF
    .count resw 16                      ; codes of each length
    .sym   resw 288                     ; symbols in code order
    .fast  resw 1 << FAST_BITS          ; symbol << 4 | length, or 0
endstruc

%define WINDOW     32768
%define HASH_SIZE  32768
%define MAX_MATCH  258
%define CHAIN      48
%define BLOCK_SYMS 65536

section .rodata align=16
len_base:  dw 3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258
len_extra: db 0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0
dist_base: dw 1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577
dist_extra: db 0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13
clen_order: db 16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15

section .bss align=16
lit_huff:  resb HUFF_size
dist_huff: resb HUFF_size
lengths:   resb 320
; the encoder's
lit_freq:  resd 288
dist_freq: resd 32
cl_freq:   resd 19
lit_len:   resb 288
dist_len:  resb 32
cl_len:    resb 19
lit_code:  resw 288
dist_code: resw 32
cl_code:   resw 19
all_len:   resb 320
rle:       resw 320                     ; code | extra << 8
nodes:     resq 288                     ; freq << 32 | symbol, sorted
node_freq: resq 576
parent:    resw 576
depth:     resb 576
global bit_buf, bit_count
bit_buf:   resq 1
bit_count: resq 1
head:      resq 1
prev:      resq 1
syms:      resq 1                       ; dist << 16 | length or literal
nsyms:     resq 1

section .text

; adler32(ptr, len) -> eax
adler32:
    mov r8d, 1                      ; a
    xor r9d, r9d                    ; b
    mov ecx, 65521
.chunk:
    test rsi, rsi
    jz .out
    mov r10d, 5552
    cmp rsi, r10
    cmovb r10, rsi
    sub rsi, r10
.byte:
    movzx eax, byte [rdi]
    add r8d, eax
    add r9d, r8d
    inc rdi
    dec r10d
    jnz .byte
    mov eax, r8d
    xor edx, edx
    div ecx
    mov r8d, edx
    mov eax, r9d
    xor edx, edx
    div ecx
    mov r9d, edx
    jmp .chunk
.out:
    mov eax, r9d
    shl eax, 16
    or eax, r8d
    ret

; --------------------------------------------------------------- inflate ---
; While inflating: rsi/rbp = input and its end, rdi = output, r14 = output
; start, r15 = output end, r8 = bit buffer, r9d = bits in it.

%macro REFILL 0
%%more:
    cmp r9d, 56
    ja %%done
    cmp rsi, rbp
    jae %%done
    movzx eax, byte [rsi]
    inc rsi
    mov ecx, r9d
    shl rax, cl
    or r8, rax
    add r9d, 8
    jmp %%more
%%done:
%endmacro

; take(ecx = n <= 32) -> eax
take:
    push rcx
    REFILL
    pop rcx
    cmp r9d, ecx
    jl m_fail
    mov rax, r8
    mov edx, 1
    shl rdx, cl
    dec rdx
    and rax, rdx
    shr r8, cl
    sub r9d, ecx
    ret

; build(rbx = HUFF, rdx = code lengths, ecx = how many)
build:
    push rsi
    push rdi
    push r8
    push r9
    push r10
    push r11
    mov r10d, ecx                   ; n
    mov rdi, rbx
    xor eax, eax
    mov ecx, HUFF_size / 2
    rep stosw
    xor ecx, ecx
.count:
    movzx eax, byte [rdx + rcx]
    inc word [rbx + rax * 2 + HUFF.count]
    inc ecx
    cmp ecx, r10d
    jb .count
    mov word [rbx + HUFF.count], 0
    ; no more codes of a length than there is room for
    mov eax, 1
    mov ecx, 1
.room:
    add eax, eax
    movzx r8d, word [rbx + rcx * 2 + HUFF.count]
    sub eax, r8d
    js m_fail
    inc ecx
    cmp ecx, 16
    jb .room

    ; where each length's symbols and codes start
    sub rsp, 64                     ; [rsp + len * 2]: offset, [rsp + 32 + len * 2]: next code
    xor eax, eax                    ; offset
    xor r8d, r8d                    ; code
    mov ecx, 1
.starts:
    mov [rsp + rcx * 2], ax
    movzx r9d, word [rbx + rcx * 2 + HUFF.count - 2]
    add r8d, r9d
    add r8d, r8d
    mov [rsp + 32 + rcx * 2], r8w
    movzx r9d, word [rbx + rcx * 2 + HUFF.count]
    add eax, r9d
    inc ecx
    cmp ecx, 16
    jb .starts

    xor ecx, ecx                    ; symbol
.symbol:
    movzx eax, byte [rdx + rcx]
    test eax, eax
    jz .next
    movzx r8d, word [rsp + rax * 2]
    inc word [rsp + rax * 2]
    mov [rbx + r8 * 2 + HUFF.sym], cx
    movzx r8d, word [rsp + 32 + rax * 2]
    inc word [rsp + 32 + rax * 2]
    cmp eax, FAST_BITS
    ja .next
    ; the code as it arrives, first bit lowest
    xor r9d, r9d
    mov r11d, eax
.reverse:
    shr r8d, 1
    adc r9d, r9d
    dec r11d
    jnz .reverse
    mov r11d, ecx
    shl r11d, 4
    or r11d, eax                    ; entry
    mov edi, 1
    mov r8d, ecx
    mov ecx, eax
    shl edi, cl                     ; step
    mov ecx, r8d
.fill:
    mov [rbx + r9 * 2 + HUFF.fast], r11w
    add r9d, edi
    cmp r9d, 1 << FAST_BITS
    jb .fill
.next:
    inc ecx
    cmp ecx, r10d
    jb .symbol
    add rsp, 64
    pop r11
    pop r10
    pop r9
    pop r8
    pop rdi
    pop rsi
    ret

; decode(rbx = HUFF) -> eax = the next symbol
decode_sym:
    REFILL
    mov eax, r8d
    and eax, (1 << FAST_BITS) - 1
    movzx eax, word [rbx + rax * 2 + HUFF.fast]
    test eax, eax
    jz .slow
    mov ecx, eax
    and ecx, 15
    cmp r9d, ecx
    jl m_fail
    shr r8, cl
    sub r9d, ecx
    shr eax, 4
    ret
.slow:
    ; longer than the table: walk the canonical code bit by bit
    push r10
    push r11
    push r12
    push r13
    mov r10, r8                     ; bits not yet looked at
    xor eax, eax                    ; code
    xor edx, edx                    ; first code of this length
    xor r11d, r11d                  ; its index
    mov ecx, 1
.bit:
    mov r12d, r10d
    and r12d, 1
    shr r10, 1
    or eax, r12d
    movzx r12d, word [rbx + rcx * 2 + HUFF.count]
    mov r13d, eax
    sub r13d, edx
    cmp r13d, r12d
    jb .found                       ; unsigned: eax >= first holds too
    add r11d, r12d
    add edx, r12d
    add edx, edx
    add eax, eax
    inc ecx
    cmp ecx, 16
    jb .bit
    jmp m_fail
.found:
    add r11d, r13d
    movzx eax, word [rbx + r11 * 2 + HUFF.sym]
    pop r13
    pop r12
    pop r11
    pop r10
    cmp r9d, ecx
    jl m_fail
    shr r8, cl
    sub r9d, ecx
    ret

; dynamic_tables(): read the code descriptions of a type 2 block
dynamic_tables:
    push rbx
    push r10
    push r11
    push r12
    push r13
    mov ecx, 5
    call take
    lea r10d, [rax + 257]           ; literal/length codes
    mov ecx, 5
    call take
    lea r11d, [rax + 1]             ; distance codes
    mov ecx, 4
    call take
    lea r12d, [rax + 4]             ; code length codes
    cmp r10d, 286
    ja m_fail
    cmp r11d, 30
    ja m_fail
    push rdi
    lea rdi, [cl_len]
    xor eax, eax
    mov ecx, 19
    rep stosb
    pop rdi
    xor r13d, r13d
.cl:
    mov ecx, 3
    call take
    lea rdx, [clen_order]
    movzx edx, byte [rdx + r13]
    lea rcx, [cl_len]
    mov [rcx + rdx], al
    inc r13d
    cmp r13d, r12d
    jb .cl
    lea rbx, [dist_huff]
    lea rdx, [cl_len]
    mov ecx, 19
    call build

    lea r12d, [r10 + r11]           ; all lengths
    xor r13d, r13d
.length:
    lea rbx, [dist_huff]
    push r12
    push r13
    call decode_sym
    pop r13
    pop r12
    cmp eax, 16
    jae .repeat
    lea rdx, [lengths]
    mov [rdx + r13], al
    inc r13d
    jmp .more
.repeat:
    je .previous
    cmp eax, 17
    mov ecx, 3
    mov ebx, 3
    je .zeros
    mov ecx, 7
    mov ebx, 11
.zeros:
    call take
    add ebx, eax                    ; how many
    xor eax, eax
    jmp .run
.previous:
    test r13d, r13d
    jz m_fail
    mov ecx, 2
    call take
    lea ebx, [rax + 3]
    lea rdx, [lengths]
    movzx eax, byte [rdx + r13 - 1]
.run:
    lea edx, [r13 + rbx]
    cmp edx, r12d
    ja m_fail
    lea rdx, [lengths]
.put:
    mov [rdx + r13], al
    inc r13d
    dec ebx
    jnz .put
.more:
    cmp r13d, r12d
    jb .length

    lea rdx, [lengths]
    cmp byte [rdx + 256], 0         ; a block has to be able to end
    je m_fail
    lea rbx, [lit_huff]
    mov ecx, r10d
    call build
    lea rbx, [dist_huff]
    lea rdx, [lengths]
    add rdx, r10
    mov ecx, r11d
    call build
    pop r13
    pop r12
    pop r11
    pop r10
    pop rbx
    ret

; zlib_inflate(src, len, dst, cap) -> rax = bytes written
FUNC zlib_inflate
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    cmp rsi, 6
    jb m_fail
    movzx eax, word [rdi]
    mov r8d, eax
    and r8d, 0x0f
    cmp r8d, 8                      ; deflate
    jne m_fail
    test ah, 0x20                   ; a preset dictionary
    jnz m_fail
    rol ax, 8
    movzx eax, ax
    push rdx
    xor edx, edx
    mov r8d, 31
    div r8d
    test edx, edx
    jnz m_fail
    pop rdx
    lea rbp, [rdi + rsi]
    lea rsi, [rdi + 2]
    mov rdi, rdx
    mov r14, rdx
    lea r15, [rdx + rcx]
    xor r8d, r8d
    xor r9d, r9d

.block:
    mov ecx, 1
    call take
    push rax                        ; the last block?
    mov ecx, 2
    call take
    cmp eax, 0
    je .stored
    cmp eax, 1
    je .fixed
    cmp eax, 2
    jne m_fail
    call dynamic_tables
    jmp .symbols
.fixed:
    lea rdx, [lengths]
    push rdi
    mov rdi, rdx
    mov al, 8
    mov ecx, 144
    rep stosb
    mov al, 9
    mov ecx, 112
    rep stosb
    mov al, 7
    mov ecx, 24
    rep stosb
    mov al, 8
    mov ecx, 8
    rep stosb
    mov al, 5
    mov ecx, 32
    rep stosb
    pop rdi
    lea rbx, [lit_huff]
    mov ecx, 288
    call build
    lea rbx, [dist_huff]
    lea rdx, [lengths]
    add rdx, 288
    mov ecx, 32
    call build

.symbols:
    lea rbx, [lit_huff]
    call decode_sym
    cmp eax, 256
    jae .match
    cmp rdi, r15
    jae m_fail
    stosb
    jmp .symbols
.match:
    je .end_block
    sub eax, 257
    cmp eax, 29
    jae m_fail
    lea rdx, [len_base]
    movzx r10d, word [rdx + rax * 2]
    lea rdx, [len_extra]
    movzx ecx, byte [rdx + rax]
    call take
    add r10d, eax                   ; length
    lea rbx, [dist_huff]
    call decode_sym
    cmp eax, 30
    jae m_fail
    lea rdx, [dist_base]
    movzx r11d, word [rdx + rax * 2]
    lea rdx, [dist_extra]
    movzx ecx, byte [rdx + rax]
    call take
    add r11d, eax                   ; distance
    mov rax, rdi
    sub rax, r14
    cmp r11, rax
    ja m_fail
    mov rax, r15
    sub rax, rdi
    cmp r10, rax
    ja m_fail
    mov rcx, r10
    mov r12, rsi
    mov rsi, rdi
    sub rsi, r11
    rep movsb                       ; byte by byte, as an overlap needs
    mov rsi, r12
    jmp .symbols

.stored:
    ; drop to a byte boundary, then give back the whole bytes still buffered
    mov ecx, r9d
    and ecx, 7
    shr r8, cl
    sub r9d, ecx
    mov eax, r9d
    shr eax, 3
    sub rsi, rax
    xor r8d, r8d
    xor r9d, r9d
    lea rax, [rsi + 4]
    cmp rax, rbp
    ja m_fail
    movzx ecx, word [rsi]
    movzx eax, word [rsi + 2]
    xor eax, 0xffff
    cmp eax, ecx
    jne m_fail
    add rsi, 4
    lea rax, [rsi + rcx]
    cmp rax, rbp
    ja m_fail
    mov rax, r15
    sub rax, rdi
    cmp rcx, rax
    ja m_fail
    rep movsb

.end_block:
    pop rax
    test eax, eax
    jz .block

    ; the checksum of what came out
    mov ecx, r9d
    and ecx, 7
    shr r8, cl
    sub r9d, ecx
    mov eax, r9d
    shr eax, 3
    sub rsi, rax
    lea rax, [rsi + 4]
    cmp rax, rbp
    ja m_fail
    mov ebx, [rsi]
    bswap ebx
    mov r12, rdi
    sub r12, r14                    ; the length
    mov rdi, r14
    mov rsi, r12
    call adler32
    cmp eax, ebx
    jne m_fail
    mov rax, r12
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

; --------------------------------------------------------------- deflate ---

; put_bits(eax = value, ecx = how many), least significant first
FUNC put_bits
    mov r11, [bit_count]
    mov edx, ecx
    mov ecx, r11d
    shl rax, cl
    or rax, [bit_buf]
    add r11d, edx
.byte:
    cmp r11d, 8
    jb .out
    push rdi
    mov edi, eax
    call out_byte
    pop rdi
    shr rax, 8
    sub r11d, 8
    jmp .byte
.out:
    mov [bit_buf], rax
    mov [bit_count], r11
    ret

; build_lengths(freq, n, lengths, limit): Huffman code lengths of at most limit
FUNC build_lengths
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    mov r12, rdi                    ; freq
    mov r13, rsi                    ; n
    mov r14, rdx                    ; lengths
    mov r15, rcx                    ; limit
.again:
    mov rdi, r14
    mov rcx, r13
    xor eax, eax
    rep stosb
    ; the symbols in use, sorted by frequency (insertion sort)
    xor ebx, ebx                    ; how many
    xor ecx, ecx
    lea r8, [nodes]
.collect:
    mov eax, [r12 + rcx * 4]
    test eax, eax
    jz .skip
    shl rax, 32
    or rax, rcx
    mov rdx, rbx
.sift:
    test rdx, rdx
    jz .place
    mov r9, [r8 + rdx * 8 - 8]
    cmp r9, rax
    jbe .place
    mov [r8 + rdx * 8], r9
    dec rdx
    jmp .sift
.place:
    mov [r8 + rdx * 8], rax
    inc ebx
.skip:
    inc ecx
    cmp rcx, r13
    jb .collect
    ; a code needs two symbols
    cmp ebx, 2
    jae .tree
    mov eax, [r12]
    test eax, eax
    mov ecx, 0
    jz .dummy
    mov ecx, 1
.dummy:
    mov dword [r12 + rcx * 4], 1
    jmp .again

.tree:
    ; leaves are 0 .. ebx-1; the nodes made of them follow, in rising order
    lea r9, [node_freq]
    xor ecx, ecx
.leaf:
    mov rax, [r8 + rcx * 8]
    shr rax, 32
    mov [r9 + rcx * 8], rax
    inc ecx
    cmp ecx, ebx
    jb .leaf
    xor esi, esi                    ; next leaf
    mov edi, ebx                    ; next made node
    mov ebp, ebx                    ; node being made
    lea r10d, [rbx + rbx - 1]       ; all nodes
.join:
    cmp ebp, r10d
    jae .depths
    xor eax, eax                    ; its frequency
    mov r11d, 2
.pick:
    cmp esi, ebx
    jae .made
    cmp edi, ebp
    jae .take_leaf
    mov rdx, [r9 + rsi * 8]
    cmp rdx, [r9 + rdi * 8]
    ja .made
.take_leaf:
    mov ecx, esi
    inc esi
    jmp .chosen
.made:
    mov ecx, edi
    inc edi
.chosen:
    add rax, [r9 + rcx * 8]
    lea rdx, [parent]
    mov [rdx + rcx * 2], bp
    dec r11d
    jnz .pick
    mov [r9 + rbp * 8], rax
    inc ebp
    jmp .join

.depths:
    lea r9, [depth]
    lea rsi, [parent]
    lea ecx, [r10 - 1]              ; the root
    mov byte [r9 + rcx], 0
.depth:
    test ecx, ecx
    jz .assign
    dec ecx
    movzx eax, word [rsi + rcx * 2]
    movzx eax, byte [r9 + rax]
    inc eax
    mov [r9 + rcx], al
    jmp .depth
.assign:
    xor ecx, ecx
.one:
    movzx eax, byte [r9 + rcx]
    cmp rax, r15
    ja .too_deep
    mov edx, [r8 + rcx * 8]         ; the symbol
    mov [r14 + rdx], al
    inc ecx
    cmp ecx, ebx
    jb .one
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret
.too_deep:
    ; flatten the frequencies and build again
    xor ecx, ecx
.flatten:
    mov eax, [r12 + rcx * 4]
    test eax, eax
    jz .zero
    shr eax, 1
    or eax, 1
    mov [r12 + rcx * 4], eax
.zero:
    inc ecx
    cmp rcx, r13
    jb .flatten
    jmp .again

; make_codes(lengths, n, codes): canonical codes, already bit reversed
FUNC make_codes
    push rbx
    sub rsp, 64
    xor eax, eax
    mov [rsp], rax
    mov [rsp + 8], rax
    mov [rsp + 16], rax
    mov [rsp + 24], rax
    mov [rsp + 32], rax
    mov [rsp + 40], rax
    mov [rsp + 48], rax
    mov [rsp + 56], rax
    xor ecx, ecx
.count:
    movzx eax, byte [rdi + rcx]
    inc word [rsp + rax * 2]
    inc ecx
    cmp rcx, rsi
    jb .count
    mov word [rsp], 0
    xor eax, eax
    mov ecx, 1
.first:
    movzx ebx, word [rsp + rcx * 2 - 2]
    add eax, ebx
    add eax, eax
    mov [rsp + 32 + rcx * 2], ax
    inc ecx
    cmp ecx, 16
    jb .first
    xor ecx, ecx
.code:
    movzx eax, byte [rdi + rcx]
    xor r8d, r8d
    test eax, eax
    jz .store
    movzx ebx, word [rsp + 32 + rax * 2]
    inc word [rsp + 32 + rax * 2]
.reverse:
    shr ebx, 1
    adc r8d, r8d
    dec eax
    jnz .reverse
.store:
    mov [rdx + rcx * 2], r8w
    inc ecx
    cmp rcx, rsi
    jb .code
    add rsp, 64
    pop rbx
    ret

; length_code(eax = length 3..258) -> ecx = 0..28
%macro LENGTH_CODE 0
    lea ecx, [rax - 3]
    cmp ecx, 8
    jb %%done
    mov ecx, 28
    cmp eax, 258
    je %%done
    lea edx, [rax - 3]
    bsr ecx, edx
    sub ecx, 2
    mov r10d, edx
    shr r10d, cl
    and r10d, 3
    lea ecx, [rcx * 4 + r10 + 4]
%%done:
%endmacro

; dist_code_of(eax = distance 1..32768) -> ecx = 0..29
%macro DIST_CODE 0
    lea ecx, [rax - 1]
    cmp ecx, 4
    jb %%done
    lea edx, [rax - 1]
    bsr ecx, edx
    dec ecx
    mov r10d, edx
    shr r10d, cl
    and r10d, 1
    lea ecx, [rcx * 2 + r10 + 2]
%%done:
%endmacro

; write_block(edi = 1 for the last): the symbols gathered, as a dynamic block
write_block:
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    sub rsp, 8
    mov ebp, edi

    lea rdi, [lit_freq]
    xor eax, eax
    mov ecx, 288 + 32
    rep stosd
    mov r12, [syms]
    xor ebx, ebx
.count:
    cmp rbx, [nsyms]
    jae .counted
    mov eax, [r12 + rbx * 4]
    mov r8d, eax
    shr r8d, 16                     ; distance
    and eax, 0xffff
    lea r9, [lit_freq]
    test r8d, r8d
    jnz .count_match
    inc dword [r9 + rax * 4]
    jmp .counted_one
.count_match:
    LENGTH_CODE
    inc dword [r9 + rcx * 4 + 257 * 4]
    mov eax, r8d
    DIST_CODE
    lea r9, [dist_freq]
    inc dword [r9 + rcx * 4]
.counted_one:
    inc rbx
    jmp .count
.counted:
    lea rax, [lit_freq]
    inc dword [rax + 256 * 4]       ; the end of the block

    lea rdi, [lit_freq]
    mov esi, 286
    lea rdx, [lit_len]
    mov ecx, 15
    call build_lengths
    lea rdi, [dist_freq]
    mov esi, 30
    lea rdx, [dist_len]
    mov ecx, 15
    call build_lengths
    lea rdi, [lit_len]
    mov esi, 286
    lea rdx, [lit_code]
    call make_codes
    lea rdi, [dist_len]
    mov esi, 30
    lea rdx, [dist_code]
    call make_codes

    ; the lengths to send: trailing zeros left out
    mov r12d, 286
    lea rax, [lit_len]
.hlit:
    cmp r12d, 257
    jbe .hlit_done
    cmp byte [rax + r12 - 1], 0
    jne .hlit_done
    dec r12d
    jmp .hlit
.hlit_done:
    mov r13d, 30
    lea rax, [dist_len]
.hdist:
    cmp r13d, 1
    jbe .hdist_done
    cmp byte [rax + r13 - 1], 0
    jne .hdist_done
    dec r13d
    jmp .hdist
.hdist_done:
    lea rdi, [all_len]
    lea rsi, [lit_len]
    mov ecx, r12d
    rep movsb
    lea rsi, [dist_len]
    mov ecx, r13d
    rep movsb
    lea r14d, [r12 + r13]           ; how many lengths

    ; run length code them with the symbols 16, 17 and 18
    lea rsi, [all_len]
    lea rdi, [rle]
    xor ebx, ebx                    ; at
    xor r15d, r15d                  ; entries
.rle:
    cmp ebx, r14d
    jae .rle_done
    movzx eax, byte [rsi + rbx]
    mov ecx, 1                      ; the run
.run:
    lea edx, [rbx + rcx]
    cmp edx, r14d
    jae .run_end
    cmp [rsi + rdx], al
    jne .run_end
    inc ecx
    jmp .run
.run_end:
    test eax, eax
    jnz .nonzero
    cmp ecx, 3
    jb .single
    cmp ecx, 138
    jbe .zeros_fit
    mov ecx, 138
.zeros_fit:
    cmp ecx, 11
    jae .long_zeros
    lea eax, [rcx - 3]
    shl eax, 8
    or eax, 17
    jmp .emit
.long_zeros:
    lea eax, [rcx - 11]
    shl eax, 8
    or eax, 18
    jmp .emit
.nonzero:
    ; the first of a run stands alone, the rest repeat it
    test ebx, ebx
    jz .single
    cmp [rsi + rbx - 1], al
    jne .single
    cmp ecx, 3
    jb .single
    cmp ecx, 6
    jbe .repeat_fit
    mov ecx, 6
.repeat_fit:
    lea eax, [rcx - 3]
    shl eax, 8
    or eax, 16
    jmp .emit
.single:
    mov ecx, 1
.emit:
    mov [rdi + r15 * 2], ax
    inc r15d
    add ebx, ecx
    jmp .rle
.rle_done:
    push rdi
    lea rdi, [cl_freq]
    xor eax, eax
    mov ecx, 19
    rep stosd
    pop rdi
    xor ecx, ecx
    lea rdx, [cl_freq]
.cl_count:
    movzx eax, byte [rdi + rcx * 2]
    inc dword [rdx + rax * 4]
    inc ecx
    cmp ecx, r15d
    jb .cl_count
    lea rdi, [cl_freq]
    mov esi, 19
    lea rdx, [cl_len]
    mov ecx, 7
    call build_lengths
    lea rdi, [cl_len]
    mov esi, 19
    lea rdx, [cl_code]
    call make_codes

    mov r14d, 19
    lea rax, [clen_order]
    lea rdx, [cl_len]
.hclen:
    cmp r14d, 4
    jbe .header
    movzx ecx, byte [rax + r14 - 1]
    cmp byte [rdx + rcx], 0
    jne .header
    dec r14d
    jmp .hclen
.header:
    mov eax, ebp
    mov ecx, 1
    call put_bits
    mov eax, 2                      ; dynamic codes
    mov ecx, 2
    call put_bits
    lea eax, [r12 - 257]
    mov ecx, 5
    call put_bits
    lea eax, [r13 - 1]
    mov ecx, 5
    call put_bits
    lea eax, [r14 - 4]
    mov ecx, 4
    call put_bits
    xor ebx, ebx
.send_cl:
    lea rax, [clen_order]
    movzx edx, byte [rax + rbx]
    lea rax, [cl_len]
    movzx eax, byte [rax + rdx]
    mov ecx, 3
    call put_bits
    inc ebx
    cmp ebx, r14d
    jb .send_cl
    xor ebx, ebx
.send_rle:
    lea rax, [rle]
    movzx r12d, word [rax + rbx * 2]
    movzx r13d, r12b                ; the symbol
    lea rax, [cl_len]
    movzx ecx, byte [rax + r13]
    lea rax, [cl_code]
    movzx eax, word [rax + r13 * 2]
    call put_bits
    cmp r13d, 16
    jb .sent
    mov ecx, 2
    je .extra
    mov ecx, 3
    cmp r13d, 17
    je .extra
    mov ecx, 7
.extra:
    mov eax, r12d
    shr eax, 8
    call put_bits
.sent:
    inc ebx
    cmp ebx, r15d
    jb .send_rle

    ; and the symbols themselves
    mov r12, [syms]
    xor ebx, ebx
.symbol:
    cmp rbx, [nsyms]
    jae .end
    mov eax, [r12 + rbx * 4]
    mov r13d, eax
    shr r13d, 16                    ; distance
    and eax, 0xffff
    test r13d, r13d
    jnz .send_match
    mov r8d, eax
    lea rdx, [lit_len]
    movzx ecx, byte [rdx + r8]
    lea rdx, [lit_code]
    movzx eax, word [rdx + r8 * 2]
    call put_bits
    jmp .sent_symbol
.send_match:
    mov r14d, eax                   ; length
    LENGTH_CODE
    mov r15d, ecx
    lea rdx, [lit_len]
    movzx ecx, byte [rdx + r15 + 257]
    lea rdx, [lit_code]
    movzx eax, word [rdx + r15 * 2 + 257 * 2]
    call put_bits
    lea rdx, [len_base]
    mov eax, r14d
    movzx ecx, word [rdx + r15 * 2]
    sub eax, ecx
    lea rdx, [len_extra]
    movzx ecx, byte [rdx + r15]
    call put_bits
    mov eax, r13d
    DIST_CODE
    mov r15d, ecx
    lea rdx, [dist_len]
    movzx ecx, byte [rdx + r15]
    lea rdx, [dist_code]
    movzx eax, word [rdx + r15 * 2]
    call put_bits
    lea rdx, [dist_base]
    mov eax, r13d
    movzx ecx, word [rdx + r15 * 2]
    sub eax, ecx
    lea rdx, [dist_extra]
    movzx ecx, byte [rdx + r15]
    call put_bits
.sent_symbol:
    inc rbx
    jmp .symbol
.end:
    lea rdx, [lit_len]
    movzx ecx, byte [rdx + 256]
    lea rdx, [lit_code]
    movzx eax, word [rdx + 256 * 2]
    call put_bits
    mov qword [nsyms], 0
    add rsp, 8
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

; While compressing: rbx = input, r12 = its length.

; insert(rcx = position): put it into the hash chains -> eax = the previous
; position + 1 with the same hash, or 0
insert:
    mov eax, [rbx + rcx]
    and eax, 0xffffff
    imul eax, eax, 0x9e3779b1
    shr eax, 17                     ; 15 bits
    mov r8, [head]
    mov edx, [r8 + rax * 4]
    lea r9d, [rcx + 1]
    mov [r8 + rax * 4], r9d
    mov r8, [prev]
    mov r9d, ecx
    and r9d, WINDOW - 1
    mov [r8 + r9 * 4], edx
    mov eax, edx
    ret

; longest(rcx = position, eax = first candidate + 1) -> eax = length (>= 3, else
; 0), edx = distance
longest:
    push rbp
    push r13
    push r14
    push r15
    mov r13d, 2                     ; the best so far
    xor r14d, r14d                  ; its distance
    mov r15, r12
    sub r15, rcx
    cmp r15, MAX_MATCH
    jbe .limit
    mov r15d, MAX_MATCH
.limit:
    mov ebp, CHAIN
    lea rsi, [rbx + rcx]
.candidate:
    test eax, eax
    jz .done
    dec eax
    mov rdx, rcx
    sub rdx, rax                    ; the distance
    jbe .done
    cmp rdx, WINDOW
    ja .done
    cmp r13, r15
    jae .done
    lea rdi, [rbx + rax]
    mov r8b, [rsi + r13]
    cmp [rdi + r13], r8b
    jne .next
    xor r9d, r9d
.compare:
    cmp r9, r15
    jae .measured
    mov r8b, [rsi + r9]
    cmp [rdi + r9], r8b
    jne .measured
    inc r9
    jmp .compare
.measured:
    cmp r9, r13
    jbe .next
    mov r13, r9
    mov r14, rdx
.next:
    mov r8, [prev]
    and eax, WINDOW - 1
    mov eax, [r8 + rax * 4]
    dec ebp
    jnz .candidate
.done:
    xor eax, eax
    cmp r13d, 3
    jb .out
    mov eax, r13d
    mov edx, r14d
.out:
    pop r15
    pop r14
    pop r13
    pop rbp
    ret

; emit_symbol(eax = dist << 16 | value)
emit_symbol:
    mov rdx, [syms]
    mov rcx, [nsyms]
    mov [rdx + rcx * 4], eax
    inc rcx
    mov [nsyms], rcx
    cmp rcx, BLOCK_SYMS
    jb .out
    xor edi, edi
    call write_block
.out:
    ret

; zlib_deflate(src, len): the compressed stream goes to the output
FUNC zlib_deflate
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    sub rsp, 8
    mov rbx, rdi
    mov r12, rsi
    mov eax, 0xf0000000
    cmp r12, rax
    jae m_fail
    call m_mark
    mov r15, rax
    mov edi, HASH_SIZE * 4
    call m_alloc
    mov [head], rax
    mov edi, WINDOW * 4
    call m_alloc
    mov [prev], rax
    mov edi, BLOCK_SYMS * 4
    call m_alloc
    mov [syms], rax
    mov qword [nsyms], 0
    mov qword [bit_buf], 0
    mov qword [bit_count], 0
    mov edi, 0x78
    call out_byte
    mov edi, 0x9c
    call out_byte

    ; lazy matching: a match is taken only if the next position has no longer one
    xor r13d, r13d                  ; position
    xor r14d, r14d                  ; length of the match at the previous one
    xor ebp, ebp                    ; its distance
    ; [rsp]: whether the previous byte is still to be written
    mov qword [rsp], 0
.position:
    cmp r13, r12
    jae .tail
    xor eax, eax
    xor edx, edx
    lea rcx, [r13 + 3]
    cmp rcx, r12
    ja .no_match
    mov rcx, r13
    call insert
    ; a long enough match before this one is not worth improving on
    cmp r14d, 64
    jae .skip_search
    mov rcx, r13
    call longest
    jmp .no_match
.skip_search:
    xor eax, eax
.no_match:
    cmp r14d, 3
    jb .defer
    cmp eax, r14d
    ja .defer
    ; the previous match stands: it began at position - 1
    push rax
    push rdx
    mov eax, ebp
    shl eax, 16
    or eax, r14d
    call emit_symbol
    pop rdx
    pop rax
    lea r14, [r13 + r14 - 1]        ; its end
    inc r13
.cover:
    cmp r13, r14
    jae .covered
    lea rcx, [r13 + 3]
    cmp rcx, r12
    ja .no_insert
    mov rcx, r13
    call insert
.no_insert:
    inc r13
    jmp .cover
.covered:
    xor r14d, r14d
    mov qword [rsp], 0
    jmp .position
.defer:
    mov r14d, eax
    mov ebp, edx
    cmp qword [rsp], 0
    je .first
    movzx eax, byte [rbx + r13 - 1]
    call emit_symbol
.first:
    mov qword [rsp], 1
    inc r13
    jmp .position
.tail:
    cmp qword [rsp], 0
    je .flush
    movzx eax, byte [rbx + r13 - 1]
    call emit_symbol
.flush:
    mov edi, 1
    call write_block
    ; to a whole byte
    xor eax, eax
    mov ecx, 7
    call put_bits
    mov rdi, rbx
    mov rsi, r12
    call adler32
    bswap eax
    mov [rsp], eax
    mov rdi, rsp
    mov esi, 4
    call out_put
    mov rdi, r15
    call m_release
    add rsp, 8
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret
