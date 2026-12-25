; JPEG decoding (ITU T.81): sequential and progressive DCT, Huffman and
; arithmetic coded, 8-bit, one, three or four components. The inverse DCT,
; the upsampling and the colour conversion follow libjpeg's defaults bit for
; bit, so pictures come out as other programs show them.

%include "macros.inc"
%include "media.inc"

extern m_fail, m_alloc, m_mark, m_release
extern pic, pic_alloc

%define FAST 9

struc HT
    .fast    resw 1 << FAST             ; length << 8 | symbol, or 0
    .maxcode resd 18                    ; by length: one past the last code
    .delta   resd 17                    ; symbol index = code + delta
    .vals    resb 256
    .defined resd 1
    .pad     resd 3
endstruc

struc COMP
    .id    resq 1
    .h     resq 1
    .v     resq 1
    .tq    resq 1
    .td    resq 1                       ; tables of the current scan
    .ta    resq 1
    .pred  resq 1                       ; the last DC value
    .ctx   resq 1                       ; arithmetic: DC conditioning state
    .bx    resq 1                       ; blocks across, to a whole MCU
    .by    resq 1
    .cw    resq 1                       ; samples across and down
    .ch    resq 1
    .coef  resq 1                       ; bx * by blocks of 64 words
    .plane resq 1
    .pad   resq 2
endstruc

section .rodata align=16
natural: db 0, 1, 8, 16, 9, 2, 3, 10, 17, 24, 32, 25, 18, 11, 4, 5, 12, 19, 26, 33, 40, 48, 41, 34, 27, 20, 13, 6
         db 7, 14, 21, 28, 35, 42, 49, 56, 57, 50, 43, 36, 29, 22, 15, 23, 30, 37, 44, 51, 58, 59, 52, 45, 38, 31
         db 39, 46, 53, 60, 61, 54, 47, 55, 62, 63
; a run past the end lands somewhere harmless
         times 16 db 63

; the arithmetic coder's states (table D.2): Qe, next if less probable, next
; if more probable, whether the sense flips
%macro QM 4
    dd (%1 << 16) | (%3 << 8) | (%4 << 7) | %2
%endmacro
align 4
qm_table:
    QM 0x5a1d, 1, 1, 1
    QM 0x2586, 14, 2, 0
    QM 0x1114, 16, 3, 0
    QM 0x080b, 18, 4, 0
    QM 0x03d8, 20, 5, 0
    QM 0x01da, 23, 6, 0
    QM 0x00e5, 25, 7, 0
    QM 0x006f, 28, 8, 0
    QM 0x0036, 30, 9, 0
    QM 0x001a, 33, 10, 0
    QM 0x000d, 35, 11, 0
    QM 0x0006, 9, 12, 0
    QM 0x0003, 10, 13, 0
    QM 0x0001, 12, 13, 0
    QM 0x5a7f, 15, 15, 1
    QM 0x3f25, 36, 16, 0
    QM 0x2cf2, 38, 17, 0
    QM 0x207c, 39, 18, 0
    QM 0x17b9, 40, 19, 0
    QM 0x1182, 42, 20, 0
    QM 0x0cef, 43, 21, 0
    QM 0x09a1, 45, 22, 0
    QM 0x072f, 46, 23, 0
    QM 0x055c, 48, 24, 0
    QM 0x0406, 49, 25, 0
    QM 0x0303, 51, 26, 0
    QM 0x0240, 52, 27, 0
    QM 0x01b1, 54, 28, 0
    QM 0x0144, 56, 29, 0
    QM 0x00f5, 57, 30, 0
    QM 0x00b7, 59, 31, 0
    QM 0x008a, 60, 32, 0
    QM 0x0068, 62, 33, 0
    QM 0x004e, 63, 34, 0
    QM 0x003b, 32, 35, 0
    QM 0x002c, 33, 9, 0
    QM 0x5ae1, 37, 37, 1
    QM 0x484c, 64, 38, 0
    QM 0x3a0d, 65, 39, 0
    QM 0x2ef1, 67, 40, 0
    QM 0x261f, 68, 41, 0
    QM 0x1f33, 69, 42, 0
    QM 0x19a8, 70, 43, 0
    QM 0x1518, 72, 44, 0
    QM 0x1177, 73, 45, 0
    QM 0x0e74, 74, 46, 0
    QM 0x0bfb, 75, 47, 0
    QM 0x09f8, 77, 48, 0
    QM 0x0861, 78, 49, 0
    QM 0x0706, 79, 50, 0
    QM 0x05cd, 48, 51, 0
    QM 0x04de, 50, 52, 0
    QM 0x040f, 50, 53, 0
    QM 0x0363, 51, 54, 0
    QM 0x02d4, 52, 55, 0
    QM 0x025c, 53, 56, 0
    QM 0x01f8, 54, 57, 0
    QM 0x01a4, 55, 58, 0
    QM 0x0160, 56, 59, 0
    QM 0x0125, 57, 60, 0
    QM 0x00f6, 58, 61, 0
    QM 0x00cb, 59, 62, 0
    QM 0x00ab, 61, 63, 0
    QM 0x008f, 61, 32, 0
    QM 0x5b12, 65, 65, 1
    QM 0x4d04, 80, 66, 0
    QM 0x412c, 81, 67, 0
    QM 0x37d8, 82, 68, 0
    QM 0x2fe8, 83, 69, 0
    QM 0x293c, 84, 70, 0
    QM 0x2379, 86, 71, 0
    QM 0x1edf, 87, 72, 0
    QM 0x1aa9, 87, 73, 0
    QM 0x174e, 72, 74, 0
    QM 0x1424, 72, 75, 0
    QM 0x119c, 74, 76, 0
    QM 0x0f6b, 74, 77, 0
    QM 0x0d51, 75, 78, 0
    QM 0x0bb6, 77, 79, 0
    QM 0x0a40, 77, 48, 0
    QM 0x5832, 80, 81, 1
    QM 0x4d1c, 88, 82, 0
    QM 0x438e, 89, 83, 0
    QM 0x3bdd, 90, 84, 0
    QM 0x34ee, 91, 85, 0
    QM 0x2eae, 92, 86, 0
    QM 0x299a, 93, 87, 0
    QM 0x2516, 86, 71, 0
    QM 0x5570, 88, 89, 1
    QM 0x4ca9, 95, 90, 0
    QM 0x44d9, 96, 91, 0
    QM 0x3e22, 97, 92, 0
    QM 0x3824, 99, 93, 0
    QM 0x32b4, 99, 94, 0
    QM 0x2e17, 93, 86, 0
    QM 0x56a8, 95, 96, 1
    QM 0x4f46, 101, 97, 0
    QM 0x47e5, 102, 98, 0
    QM 0x41cf, 103, 99, 0
    QM 0x3c3d, 104, 100, 0
    QM 0x375e, 99, 93, 0
    QM 0x5231, 105, 102, 0
    QM 0x4c0f, 106, 103, 0
    QM 0x4639, 107, 104, 0
    QM 0x415e, 103, 99, 0
    QM 0x5627, 105, 106, 1
    QM 0x50e7, 108, 107, 0
    QM 0x4b85, 109, 103, 0
    QM 0x5597, 110, 109, 0
    QM 0x504f, 111, 107, 0
    QM 0x5a10, 110, 111, 1
    QM 0x5522, 112, 109, 0
    QM 0x59eb, 112, 111, 1
    QM 0x5a1d, 113, 113, 0              ; a fixed even chance

section .bss align=16
comps:     resb COMP_size * 4
dc_tables: resb HT_size * 4
ac_tables: resb HT_size * 4
quant:     resw 64 * 4
quant_set: resd 4
ncomp:     resq 1
width:     resq 1
height:    resq 1
hmax:      resq 1
vmax:      resq 1
mcus_x:    resq 1
mcus_y:    resq 1
progressive: resq 1
arithmetic: resq 1
restart:   resq 1                       ; MCUs between markers, or 0
jfif:      resq 1
adobe:     resq 1                       ; -1: no marker, else its transform
have_frame: resq 1
have_scan: resq 1
input_end: resq 1
; the scan
scan_n:    resq 1
scan_comp: resq 4                       ; pointers
s_first:   resq 1                       ; Ss
s_last:    resq 1                       ; Se
s_high:    resq 1                       ; Ah
s_low:     resq 1                       ; Al
eobrun:    resq 1
block_fn:  resq 1
; arithmetic decoder
ari_c:     resq 1
ari_a:     resq 1
ari_ct:    resq 1
ari_marker: resq 1                      ; a marker was met: feed zeros
dc_stats:  resb 64 * 4
ac_stats:  resb 256 * 4
fixed_bin: resb 1
arith_l:   resb 4
arith_u:   resb 4
arith_k:   resb 4
; metadata
icc_parts: resq 256                     ; pointer by sequence number
icc_sizes: resq 256
icc_count: resq 1
exif_at:   resq 1
exif_len:  resq 1
; the inverse DCT's
idct_work: resd 64
idct_tmp:  resd 4
idct_out:  resq 1
idct_stride: resq 1
idct_quant: resq 1
idct_column: resq 1

section .text

; ------------------------------------------------------------ the bits ---
; While a Huffman scan runs: rsi = next byte, r10 = end of input, r8 = bits
; left aligned, r9d = how many are real.

fill:
    cmp r9d, 56
    ja .out
    cmp rsi, r10
    jae .out
    movzx eax, byte [rsi]
    cmp eax, 0xff
    jne .take
    lea rcx, [rsi + 1]
    cmp rcx, r10
    jae .out
    cmp byte [rcx], 0
    jne .out                        ; a marker: the data ends here
    inc rsi
.take:
    inc rsi
    mov ecx, 56
    sub ecx, r9d
    shl rax, cl
    or r8, rax
    add r9d, 8
    jmp fill
.out:
    ret

; receive(ecx = how many, 0..16) -> eax
receive:
    test ecx, ecx
    jz .none
    cmp r9d, ecx
    jge .have
    push rcx
    call fill
    pop rcx
    cmp r9d, ecx
    jl m_fail
.have:
    mov rax, r8
    shl r8, cl
    sub r9d, ecx
    neg ecx
    shr rax, cl                     ; by 64 - n
    ret
.none:
    xor eax, eax
    ret

; bit() -> eax
%macro BIT 0
    mov ecx, 1
    call receive
%endmacro

; decode(rdi = HT) -> eax = symbol
huff:
    cmp r9d, 16
    jge .filled
    call fill
.filled:
    mov rax, r8
    shr rax, 64 - FAST
    movzx eax, word [rdi + rax * 2 + HT.fast]
    test eax, eax
    jz .slow
    mov ecx, eax
    shr ecx, 8
    cmp r9d, ecx
    jl m_fail
    shl r8, cl
    sub r9d, ecx
    movzx eax, al
    ret
.slow:
    mov rax, r8
    shr rax, 48                     ; the next 16 bits
    mov ecx, FAST + 1
.length:
    mov edx, 16
    sub edx, ecx
    push rcx
    mov ecx, edx
    mov rdx, rax
    shr rdx, cl
    pop rcx
    cmp edx, [rdi + rcx * 4 + HT.maxcode]
    jl .found
    inc ecx
    cmp ecx, 16
    jbe .length
    jmp m_fail
.found:
    add edx, [rdi + rcx * 4 + HT.delta]
    cmp edx, 255
    ja m_fail
    cmp r9d, ecx
    jl m_fail
    shl r8, cl
    sub r9d, ecx
    movzx eax, byte [rdi + rdx + HT.vals]
    ret

; value(ecx = category) -> eax = the signed value of the next that many bits
value:
    test ecx, ecx
    jz .zero
    cmp ecx, 16
    ja m_fail
    push rcx
    call receive
    pop rcx
    mov edx, 1
    shl edx, cl
    shr edx, 1
    cmp eax, edx
    jae .out
    mov edx, -1
    shl edx, cl
    inc edx
    add eax, edx
.out:
    ret
.zero:
    xor eax, eax
    ret

; ------------------------------------------------- the block decoders ---
; rbx = the block (64 words, natural order), rbp = the COMP

; sequential Huffman
block_sequential:
    mov rdi, [rbp + COMP.td]
    call huff
    cmp eax, 15
    ja m_fail
    mov ecx, eax
    call value
    add eax, [rbp + COMP.pred]
    mov [rbp + COMP.pred], rax
    mov [rbx], ax
    mov r11d, 1                     ; k
.ac:
    mov rdi, [rbp + COMP.ta]
    call huff
    mov ecx, eax
    and ecx, 15
    shr eax, 4
    jz .no_run
    test ecx, ecx
    jnz .run
    cmp eax, 15
    jne .out                        ; end of block
    add r11d, 16
    jmp .more
.no_run:
    test ecx, ecx
    jz .out
.run:
    add r11d, eax
    cmp r11d, 63
    ja m_fail
    call value
    lea rdx, [natural]
    movzx edx, byte [rdx + r11]
    mov [rbx + rdx * 2], ax
    inc r11d
.more:
    cmp r11d, 63
    jbe .ac
.out:
    ret

; progressive: the first DC scan
block_dc_first:
    mov rdi, [rbp + COMP.td]
    call huff
    cmp eax, 15
    ja m_fail
    mov ecx, eax
    call value
    add eax, [rbp + COMP.pred]
    mov [rbp + COMP.pred], rax
    mov ecx, [s_low]
    shl eax, cl
    mov [rbx], ax
    ret

block_dc_refine:
    BIT
    mov ecx, [s_low]
    shl eax, cl
    or [rbx], ax
    ret

block_ac_first:
    cmp qword [eobrun], 0
    je .scan
    dec qword [eobrun]
    ret
.scan:
    mov r11, [s_first]
.next:
    mov rdi, [rbp + COMP.ta]
    call huff
    mov ecx, eax
    and ecx, 15
    shr eax, 4
    test ecx, ecx
    jz .no_value
    add r11d, eax
    cmp r11d, 63
    ja m_fail
    call value
    mov ecx, [s_low]
    shl eax, cl
    lea rdx, [natural]
    movzx edx, byte [rdx + r11]
    mov [rbx + rdx * 2], ax
    jmp .step
.no_value:
    cmp eax, 15
    jne .end_of_band
    add r11d, 15
.step:
    inc r11d
    cmp r11, [s_last]
    jbe .next
    ret
.end_of_band:
    mov ecx, eax                    ; 2^r blocks end here, plus r bits more
    mov edx, 1
    shl edx, cl
    push rdx
    call receive
    pop rdx
    lea eax, [rax + rdx - 1]        ; this block is the first
    mov [eobrun], rax
    ret

; refine(rdx = the coefficient's address): a correction bit for one already
; nonzero
correct:
    push rdx
    BIT
    pop rdx
    test eax, eax
    jz .out
    mov ecx, [s_low]
    mov eax, 1
    shl eax, cl                     ; p1
    movsx ecx, word [rdx]
    test ecx, eax
    jnz .out
    test ecx, ecx
    jns .add
    neg eax
.add:
    add [rdx], ax
.out:
    ret

block_ac_refine:
    push r12
    push r13
    push r14
    mov r11, [s_first]                   ; k
    cmp qword [eobrun], 0
    jne .tail
.symbol:
    mov rdi, [rbp + COMP.ta]
    call huff
    mov r12d, eax
    shr r12d, 4                     ; zeros to pass
    and eax, 15
    xor r13d, r13d                  ; the new coefficient, if any
    test eax, eax
    jz .no_new
    cmp eax, 1
    jne m_fail
    BIT
    mov ecx, [s_low]
    mov r13d, 1
    shl r13d, cl
    test eax, eax
    jnz .advance
    neg r13d
    jmp .advance
.no_new:
    cmp r12d, 15
    je .advance
    ; end of band: 2^r blocks, plus r bits more
    mov ecx, r12d
    mov r14d, 1
    shl r14d, cl
    call receive
    add eax, r14d
    mov [eobrun], rax
    jmp .tail
.advance:
    cmp r11, [s_last]
    ja .placed
    lea rdx, [natural]
    movzx edx, byte [rdx + r11]
    lea rdx, [rbx + rdx * 2]
    cmp word [rdx], 0
    je .empty
    call correct
    jmp .passed
.empty:
    dec r12d
    js .placed                      ; this is the place
.passed:
    inc r11
    jmp .advance
.placed:
    test r13d, r13d
    jz .step
    cmp r11, [s_last]
    ja m_fail
    lea rdx, [natural]
    movzx edx, byte [rdx + r11]
    mov [rbx + rdx * 2], r13w
.step:
    inc r11
    cmp r11, [s_last]
    jbe .symbol
    jmp .out
.tail:
    ; only corrections remain in this block
    cmp r11, [s_last]
    ja .done_tail
    lea rdx, [natural]
    movzx edx, byte [rdx + r11]
    lea rdx, [rbx + rdx * 2]
    cmp word [rdx], 0
    je .skip
    call correct
.skip:
    inc r11
    jmp .tail
.done_tail:
    dec qword [eobrun]
.out:
    pop r14
    pop r13
    pop r12
    ret

; ------------------------------------------------------- arithmetic ---
; Here rsi and r10 are as before; the coder's registers live in memory.

; ari_byte() -> eax: the next byte of the segment, zero past its end
ari_byte:
    cmp qword [ari_marker], 0
    jne .zero
    cmp rsi, r10
    jae .zero
    movzx eax, byte [rsi]
    inc rsi
    cmp eax, 0xff
    jne .out
.fill_bytes:
    cmp rsi, r10
    jae .marker
    movzx eax, byte [rsi]
    inc rsi
    cmp eax, 0xff
    je .fill_bytes
    test eax, eax
    jnz .marker
    mov eax, 0xff
.out:
    ret
.marker:
    sub rsi, 2                      ; leave it to be found
    mov qword [ari_marker], 1
.zero:
    xor eax, eax
    ret

; arith(rdi = the bin) -> eax = the decision
arith:
    mov rdx, [ari_a]
.renormalize:
    cmp rdx, 0x8000
    jae .ready
    dec qword [ari_ct]
    jns .shift
    call ari_byte
    mov rcx, [ari_c]
    shl rcx, 8
    or rcx, rax
    mov [ari_c], rcx
    add qword [ari_ct], 8
    jns .shift
    inc qword [ari_ct]
    jnz .shift
    mov edx, 0x8000                 ; two bytes are in: ready after the shift
.shift:
    add rdx, rdx
    jmp .renormalize
.ready:
    movzx eax, byte [rdi]           ; sense << 7 | state
    mov ecx, eax
    and ecx, 0x7f
    push rbx
    lea rbx, [qm_table]
    mov ebx, [rbx + rcx * 4]        ; Qe << 16 | next more << 8 | flip, next less
    mov r11d, ebx
    shr r11d, 16                    ; Qe
    sub rdx, r11                    ; a
    mov [ari_a], rdx
    mov rcx, [ari_ct]
    push rdx
    shl rdx, cl
    mov rcx, [ari_c]
    cmp rcx, rdx
    jb .upper
    ; the lower, less probable, interval
    sub rcx, rdx
    mov [ari_c], rcx
    pop rdx
    mov [ari_a], r11
    cmp rdx, r11
    jb .more_probable               ; exchanged
    jmp .less_probable
.upper:
    pop rdx
    cmp rdx, 0x8000
    jae .out
    cmp rdx, r11
    jb .less_probable               ; exchanged
.more_probable:
    mov ecx, eax
    and ecx, 0x80
    shr ebx, 8
    xor cl, bl
    mov [rdi], cl
    jmp .out
.less_probable:
    mov ecx, eax
    and ecx, 0x80
    xor cl, bl
    mov [rdi], cl
    xor eax, 0x80
.out:
    shr eax, 7
    pop rbx
    ret

; arith_reset(): at a scan's start and after each restart
arith_reset:
    mov qword [ari_c], 0
    mov qword [ari_a], 0
    mov qword [ari_ct], -16
    mov qword [ari_marker], 0
    lea rdi, [dc_stats]
    xor eax, eax
    mov ecx, 64 * 4 + 256 * 4
    rep stosb
    mov byte [fixed_bin], 113
    ret

; arith_dc(): a DC difference into the component's prediction
arith_dc:
    push r12
    push r13
    push r14
    push r15
    mov r14, [rbp + COMP.td]        ; the conditioning table
    mov rax, r14
    shl rax, 6
    lea r12, [dc_stats]
    add r12, rax                    ; its bins
    mov r13, r12
    add r13, [rbp + COMP.ctx]       ; st
    mov rdi, r13
    call arith
    test eax, eax
    jnz .nonzero
    mov qword [rbp + COMP.ctx], 0
    jmp .out
.nonzero:
    lea rdi, [r13 + 1]
    call arith
    mov r15d, eax                   ; sign
    lea r13, [r13 + rax + 2]
    mov rdi, r13
    call arith
    mov r11d, eax                   ; magnitude category
    push r11
    test eax, eax
    jz .categorized
    lea r13, [r12 + 20]             ; X1
.category:
    mov rdi, r13
    call arith
    test eax, eax
    jz .categorized
    shl qword [rsp], 1
    cmp qword [rsp], 0x8000
    jae m_fail
    inc r13
    jmp .category
.categorized:
    ; what conditions the next difference
    lea rdx, [arith_l]
    movzx ecx, byte [rdx + r14]
    mov eax, 1
    shl eax, cl
    shr eax, 1
    cmp [rsp], rax
    jae .not_small
    mov qword [rbp + COMP.ctx], 0
    jmp .magnitude
.not_small:
    lea rdx, [arith_u]
    movzx ecx, byte [rdx + r14]
    mov eax, 1
    shl eax, cl
    shr eax, 1
    mov ecx, r15d
    shl ecx, 2
    cmp [rsp], rax
    jbe .medium
    lea eax, [rcx + 12]
    mov [rbp + COMP.ctx], rax
    jmp .magnitude
.medium:
    lea eax, [rcx + 4]
    mov [rbp + COMP.ctx], rax
.magnitude:
    mov r12, [rsp]                  ; v = m
    add r13, 14
.bits:
    shr qword [rsp], 1
    jz .assembled
    mov rdi, r13
    call arith
    test eax, eax
    jz .bits
    or r12, [rsp]
    jmp .bits
.assembled:
    add rsp, 8
    inc r12
    test r15d, r15d
    jz .add
    neg r12
.add:
    add [rbp + COMP.pred], r12
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    ret

; arith_magnitude(r13 = st at the sign's bin, r12 = the table's bins, r11 = k,
; r14 = table) -> rax = the signed value of a nonzero AC coefficient
arith_magnitude:
    push r15
    lea rdi, [fixed_bin]
    push r11
    call arith
    pop r11
    mov r15d, eax                   ; sign
    add r13, 2
    mov rdi, r13
    push r11
    call arith
    pop r11
    push rax                        ; m
    test eax, eax
    jz .magnitude
    mov rdi, r13
    push r11
    call arith
    pop r11
    test eax, eax
    jz .magnitude
    shl qword [rsp], 1
    lea rdx, [arith_k]
    movzx eax, byte [rdx + r14]
    lea r13, [r12 + 189]
    cmp r11, rax
    jbe .category
    lea r13, [r12 + 217]
.category:
    mov rdi, r13
    push r11
    call arith
    pop r11
    test eax, eax
    jz .magnitude
    shl qword [rsp], 1
    cmp qword [rsp], 0x8000
    jae m_fail
    inc r13
    jmp .category
.magnitude:
    mov r14, [rsp]                  ; v = m
    add r13, 14
.bits:
    shr qword [rsp], 1
    jz .assembled
    mov rdi, r13
    push r11
    call arith
    pop r11
    test eax, eax
    jz .bits
    or r14, [rsp]
    jmp .bits
.assembled:
    add rsp, 8
    lea rax, [r14 + 1]
    test r15d, r15d
    jz .out
    neg rax
.out:
    pop r15
    ret

; arith_ac(rcx = first k, rdx = last k, r8 = shift): the band of one block
arith_ac:
    push r12
    push r13
    push r14
    push r15
    push rcx
    push rdx
    push r8
    ; [rsp] shift, [rsp + 8] last
    mov r11, rcx                    ; k
.coefficient:
    cmp r11, [rsp + 8]
    ja .out
    mov r14, [rbp + COMP.ta]
    mov r12, r14
    shl r12, 8
    lea rax, [ac_stats]
    add r12, rax                    ; the table's bins
    lea r13, [r11 + r11 * 2 - 3]
    add r13, r12                    ; st
    mov rdi, r13
    push r11
    call arith
    pop r11
    test eax, eax
    jnz .out                        ; end of block
.zeros:
    lea rdi, [r13 + 1]
    push r11
    call arith
    pop r11
    test eax, eax
    jnz .nonzero
    add r13, 3
    inc r11
    cmp r11, [rsp + 8]
    ja m_fail
    jmp .zeros
.nonzero:
    push r14
    call arith_magnitude
    pop r14
    mov rcx, [rsp]
    shl rax, cl
    lea rdx, [natural]
    movzx edx, byte [rdx + r11]
    mov [rbx + rdx * 2], ax
    inc r11
    jmp .coefficient
.out:
    add rsp, 24
    pop r15
    pop r14
    pop r13
    pop r12
    ret

block_arith_sequential:
    call arith_dc
    mov rax, [rbp + COMP.pred]
    mov [rbx], ax
    mov ecx, 1
    mov edx, 63
    xor r8d, r8d
    jmp arith_ac

block_arith_dc_first:
    call arith_dc
    mov rax, [rbp + COMP.pred]
    mov rcx, [s_low]
    shl rax, cl
    mov [rbx], ax
    ret

block_arith_dc_refine:
    lea rdi, [fixed_bin]
    call arith
    mov rcx, [s_low]
    shl eax, cl
    or [rbx], ax
    ret

block_arith_ac_first:
    mov rcx, [s_first]
    mov rdx, [s_last]
    mov r8, [s_low]
    jmp arith_ac

block_arith_ac_refine:
    push r12
    push r13
    push r14
    push r15
    mov r14, [rbp + COMP.ta]
    mov r12, r14
    shl r12, 8
    lea rax, [ac_stats]
    add r12, rax
    ; the last coefficient earlier scans made nonzero
    mov r15, [s_last]
    lea rdx, [natural]
.last:
    movzx eax, byte [rdx + r15]
    cmp word [rbx + rax * 2], 0
    jne .found
    dec r15
    jnz .last
.found:
    mov r14, [s_first]                   ; k
.coefficient:
    cmp r14, [s_last]
    ja .out
    lea r13, [r14 + r14 * 2 - 3]
    add r13, r12
    cmp r14, r15
    jbe .walk
    mov rdi, r13
    call arith
    test eax, eax
    jnz .out
.walk:
    lea rdx, [natural]
    movzx eax, byte [rdx + r14]
    cmp word [rbx + rax * 2], 0
    je .zero
    lea rdi, [r13 + 2]
    call arith
    test eax, eax
    jz .next
    lea rdx, [natural]
    movzx edx, byte [rdx + r14]
    mov rcx, [s_low]
    mov eax, 1
    shl eax, cl
    cmp word [rbx + rdx * 2], 0
    jge .grow
    neg eax
.grow:
    add [rbx + rdx * 2], ax
    jmp .next
.zero:
    lea rdi, [r13 + 1]
    call arith
    test eax, eax
    jz .further
    lea rdi, [fixed_bin]
    call arith
    mov rcx, [s_low]
    mov edx, 1
    shl edx, cl
    test eax, eax
    jz .positive                    ; a one here means negative
    neg edx
.positive:
    lea rcx, [natural]
    movzx eax, byte [rcx + r14]
    mov [rbx + rax * 2], dx
    jmp .next
.further:
    add r13, 3
    inc r14
    cmp r14, [s_last]
    ja m_fail
    jmp .walk
.next:
    inc r14
    jmp .coefficient
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    ret

; ------------------------------------------------------------ a scan ---

; restart_marker(): at rsi (after the bits are dropped) there must be one
restart_marker:
.find:
    lea rax, [rsi + 1]
    cmp rax, r10
    jae m_fail
    cmp byte [rsi], 0xff
    jne m_fail
    movzx eax, byte [rsi + 1]
    cmp eax, 0xff
    jne .marker
    inc rsi
    jmp .find
.marker:
    and eax, 0xf8
    cmp eax, 0xd0
    jne m_fail
    add rsi, 2
    ret

reset_predictions:
    xor eax, eax
%assign i 0
%rep 4
    mov [comps + i * COMP_size + COMP.pred], rax
    mov [comps + i * COMP_size + COMP.ctx], rax
%assign i i + 1
%endrep
    mov qword [eobrun], 0
    ret

; decode_scan(rsi = entropy coded data) -> rsi past what was used
decode_scan:
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    sub rsp, 24
    ; [rsp] MCUs to the next restart, [rsp + 8] MCU rows, [rsp + 16] columns
    mov r10, [input_end]
    xor r8d, r8d
    xor r9d, r9d
    call reset_predictions
    cmp qword [arithmetic], 0
    je .coder_ready
    push rsi
    call arith_reset
    pop rsi
.coder_ready:
    mov rax, [restart]
    mov [rsp], rax
    mov rax, [mcus_y]
    mov rdx, [mcus_x]
    cmp qword [scan_n], 1
    jne .sized
    ; a scan of one component goes block by block over its own samples
    mov rbp, [scan_comp]
    mov rax, [rbp + COMP.ch]
    add rax, 7
    shr rax, 3
    mov rdx, [rbp + COMP.cw]
    add rdx, 7
    shr rdx, 3
.sized:
    mov [rsp + 8], rax
    mov [rsp + 16], rdx
    xor r14d, r14d                  ; MCU row
.mcu_row:
    xor r15d, r15d                  ; MCU column
.mcu:
    cmp qword [restart], 0
    je .in_interval
    cmp qword [rsp], 0
    jne .count
    xor r8d, r8d
    xor r9d, r9d
    cmp qword [arithmetic], 0
    je .marker
    ; the coder may not have reached the marker yet
.seek:
    lea rax, [rsi + 1]
    cmp rax, r10
    jae m_fail
    cmp byte [rsi], 0xff
    jne .seek_on
    cmp byte [rsi + 1], 0
    jne .marker
.seek_on:
    inc rsi
    jmp .seek
.marker:
    call restart_marker
    call reset_predictions
    cmp qword [arithmetic], 0
    je .restarted
    push rsi
    call arith_reset
    pop rsi
.restarted:
    mov rax, [restart]
    mov [rsp], rax
.count:
    dec qword [rsp]
.in_interval:
    cmp qword [scan_n], 1
    jne .interleaved
    mov rbp, [scan_comp]
    mov rbx, r14
    imul rbx, [rbp + COMP.bx]
    add rbx, r15
    shl rbx, 7
    add rbx, [rbp + COMP.coef]
    call [block_fn]
    jmp .mcu_done
.interleaved:
    xor r13d, r13d                  ; component of the scan
.component:
    lea rax, [scan_comp]
    mov rbp, [rax + r13 * 8]
    xor r12d, r12d                  ; block within the MCU
.block:
    mov rax, r12
    xor edx, edx
    div qword [rbp + COMP.h]        ; rax = down, rdx = across
    mov rbx, r14
    imul rbx, [rbp + COMP.v]
    add rbx, rax
    imul rbx, [rbp + COMP.bx]
    mov rax, r15
    imul rax, [rbp + COMP.h]
    add rbx, rax
    add rbx, rdx
    shl rbx, 7
    add rbx, [rbp + COMP.coef]
    push r12
    push r13
    call [block_fn]
    pop r13
    pop r12
    inc r12
    mov rax, [rbp + COMP.h]
    imul rax, [rbp + COMP.v]
    cmp r12, rax
    jb .block
    inc r13
    cmp r13, [scan_n]
    jb .component
.mcu_done:
    inc r15
    cmp r15, [rsp + 16]
    jb .mcu
    inc r14
    cmp r14, [rsp + 8]
    jb .mcu_row
    add rsp, 24
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

; ----------------------------------------------------------- markers ---
; Segment readers: rsi = the segment's data, rcx = its length

be16:                               ; eax = the word at rsi, rsi += 2
    movzx eax, word [rsi]
    rol ax, 8
    add rsi, 2
    ret

read_dqt:
    lea r8, [rsi + rcx]
.table:
    cmp rsi, r8
    jae .out
    movzx eax, byte [rsi]
    inc rsi
    mov edx, eax
    shr edx, 4                      ; precision
    and eax, 15
    cmp eax, 3
    ja m_fail
    cmp edx, 1
    ja m_fail
    lea r9, [quant_set]
    mov dword [r9 + rax * 4], 1
    shl eax, 7
    lea rdi, [quant]
    add rdi, rax
    lea r9, [rdx + 1]
    shl r9, 6
    add r9, rsi
    cmp r9, r8
    ja m_fail
    xor ecx, ecx
.value:
    test edx, edx
    jnz .word
    movzx eax, byte [rsi]
    inc rsi
    jmp .put
.word:
    call be16
.put:
    lea r9, [natural]
    movzx r9d, byte [r9 + rcx]
    mov [rdi + r9 * 2], ax
    inc ecx
    cmp ecx, 64
    jb .value
    jmp .table
.out:
    ret

read_dht:
    push rbx
    lea r8, [rsi + rcx]
.table:
    cmp rsi, r8
    jae .out
    lea rax, [rsi + 17]
    cmp rax, r8
    ja m_fail
    movzx eax, byte [rsi]
    inc rsi
    mov edx, eax
    and edx, 15
    cmp edx, 3
    ja m_fail
    shr eax, 4
    cmp eax, 1
    ja m_fail
    imul edx, edx, HT_size
    lea rbx, [dc_tables]
    test eax, eax
    jz .chosen
    lea rbx, [ac_tables]
.chosen:
    add rbx, rdx
    mov rdi, rbx
    xor eax, eax
    mov ecx, HT_size
    rep stosb
    mov dword [rbx + HT.defined], 1
    ; canonical codes, shortest first
    xor r9d, r9d                    ; code
    xor r10d, r10d                  ; symbol index
    mov ecx, 1
    lea r11, [rsi + 16]             ; the symbols
.length:
    movzx edx, byte [rsi + rcx - 1] ; codes of this length
    mov eax, r10d
    sub eax, r9d
    mov [rbx + rcx * 4 + HT.delta], eax
.code:
    test edx, edx
    jz .next_length
    cmp r10d, 256
    jae m_fail
    cmp r11, r8
    jae m_fail
    mov al, [r11]
    mov [rbx + r10 + HT.vals], al
    mov eax, 1
    shl eax, cl
    cmp r9d, eax
    jae m_fail                      ; too many codes
    cmp ecx, FAST
    ja .long
    ; every continuation of the code
    push rcx
    push rdx
    movzx edx, byte [r11]
    mov eax, ecx
    shl eax, 8
    or edx, eax                     ; entry
    mov eax, FAST
    sub eax, ecx
    mov ecx, eax
    mov eax, r9d
    shl eax, cl                     ; first
    mov edi, 1
    shl edi, cl                     ; how many
.fill:
    mov [rbx + rax * 2 + HT.fast], dx
    inc eax
    dec edi
    jnz .fill
    pop rdx
    pop rcx
.long:
    inc r9d
    inc r10d
    inc r11
    dec edx
    jmp .code
.next_length:
    mov [rbx + rcx * 4 + HT.maxcode], r9d
    add r9d, r9d
    inc ecx
    cmp ecx, 16
    jbe .length
    mov rsi, r11
    jmp .table
.out:
    pop rbx
    ret

read_dac:
    lea r8, [rsi + rcx]
.entry:
    lea rax, [rsi + 2]
    cmp rax, r8
    ja .out
    movzx eax, byte [rsi]
    movzx edx, byte [rsi + 1]
    add rsi, 2
    mov ecx, eax
    and ecx, 3
    test eax, 0x10
    jnz .ac
    mov r9d, edx
    and r9d, 15
    shr edx, 4
    cmp r9d, edx
    ja m_fail
    lea rax, [arith_l]
    mov [rax + rcx], r9b
    lea rax, [arith_u]
    mov [rax + rcx], dl
    jmp .entry
.ac:
    lea rax, [arith_k]
    mov [rax + rcx], dl
    jmp .entry
.out:
    ret

; read_sof(rsi, rcx): the frame: sizes and the coefficient store
read_sof:
    push rbx
    push r12
    push r13
    cmp qword [have_frame], 0
    jne m_fail
    cmp rcx, 9
    jb m_fail
    cmp byte [rsi], 8               ; sample precision
    jne m_fail
    mov r12, rcx
    inc rsi
    call be16
    mov [height], rax
    test eax, eax
    jz m_fail
    call be16
    mov [width], rax
    test eax, eax
    jz m_fail
    imul rax, [height]
    cmp rax, MEDIA_PIXELS_MAX
    ja m_fail
    movzx eax, byte [rsi]
    inc rsi
    cmp eax, 1
    je .counted
    cmp eax, 3
    je .counted
    cmp eax, 4
    jne m_fail
.counted:
    mov [ncomp], rax
    lea rax, [rax + rax * 2 + 6]
    cmp rax, r12
    ja m_fail
    mov qword [hmax], 1
    mov qword [vmax], 1
    xor ebx, ebx
.component:
    imul r13, rbx, COMP_size
    lea rax, [comps]
    add r13, rax
    movzx eax, byte [rsi]
    mov [r13 + COMP.id], rax
    movzx eax, byte [rsi + 1]
    mov edx, eax
    shr eax, 4
    and edx, 15
    test eax, eax
    jz m_fail
    cmp eax, 4
    ja m_fail
    test edx, edx
    jz m_fail
    cmp edx, 4
    ja m_fail
    mov [r13 + COMP.h], rax
    mov [r13 + COMP.v], rdx
    cmp rax, [hmax]
    jbe .h_kept
    mov [hmax], rax
.h_kept:
    cmp rdx, [vmax]
    jbe .v_kept
    mov [vmax], rdx
.v_kept:
    movzx eax, byte [rsi + 2]
    cmp eax, 3
    ja m_fail
    mov [r13 + COMP.tq], rax
    add rsi, 3
    inc rbx
    cmp rbx, [ncomp]
    jb .component

    mov rax, [hmax]
    shl rax, 3
    mov rcx, rax
    add rax, [width]
    dec rax
    xor edx, edx
    div rcx
    mov [mcus_x], rax
    mov rax, [vmax]
    shl rax, 3
    mov rcx, rax
    add rax, [height]
    dec rax
    xor edx, edx
    div rcx
    mov [mcus_y], rax

    xor ebx, ebx
.store:
    imul r13, rbx, COMP_size
    lea rax, [comps]
    add r13, rax
    ; the upsampling has to be by whole numbers
    mov rax, [hmax]
    xor edx, edx
    div qword [r13 + COMP.h]
    test edx, edx
    jnz m_fail
    mov rax, [vmax]
    xor edx, edx
    div qword [r13 + COMP.v]
    test edx, edx
    jnz m_fail
    mov rax, [width]
    imul rax, [r13 + COMP.h]
    add rax, [hmax]
    dec rax
    xor edx, edx
    div qword [hmax]
    mov [r13 + COMP.cw], rax
    mov rax, [height]
    imul rax, [r13 + COMP.v]
    add rax, [vmax]
    dec rax
    xor edx, edx
    div qword [vmax]
    mov [r13 + COMP.ch], rax
    mov rax, [mcus_x]
    imul rax, [r13 + COMP.h]
    mov [r13 + COMP.bx], rax
    mov rax, [mcus_y]
    imul rax, [r13 + COMP.v]
    mov [r13 + COMP.by], rax
    mov rdi, [r13 + COMP.bx]
    imul rdi, rax
    shl rdi, 7                      ; 64 words each
    call m_alloc
    mov [r13 + COMP.coef], rax
    inc rbx
    cmp rbx, [ncomp]
    jb .store
    mov qword [have_frame], 1
    pop r13
    pop r12
    pop rbx
    ret

; read_sos(rsi, rcx): what the next scan holds -> rsi = its data
read_sos:
    push rbx
    push r12
    push r13
    cmp qword [have_frame], 0
    je m_fail
    mov r12, rcx
    movzx eax, byte [rsi]
    inc rsi
    test eax, eax
    jz m_fail
    cmp rax, [ncomp]
    ja m_fail
    mov [scan_n], rax
    lea rdx, [rax + rax + 4]
    cmp rdx, r12
    jne m_fail
    xor ebx, ebx
.component:
    movzx eax, byte [rsi]           ; which
    xor ecx, ecx
.find:
    imul r13, rcx, COMP_size
    lea rdx, [comps]
    add r13, rdx
    cmp [r13 + COMP.id], rax
    je .found
    inc ecx
    cmp rcx, [ncomp]
    jb .find
    jmp m_fail
.found:
    lea rdx, [scan_comp]
    mov [rdx + rbx * 8], r13
    movzx eax, byte [rsi + 1]
    mov edx, eax
    shr eax, 4                      ; DC table
    and edx, 15                     ; AC table
    cmp eax, 3
    ja m_fail
    cmp edx, 3
    ja m_fail
    cmp qword [arithmetic], 0
    je .huffman
    mov [r13 + COMP.td], rax
    mov [r13 + COMP.ta], rdx
    jmp .chosen
.huffman:
    imul rax, rax, HT_size
    lea rcx, [dc_tables]
    add rax, rcx
    mov [r13 + COMP.td], rax
    imul rdx, rdx, HT_size
    lea rcx, [ac_tables]
    add rdx, rcx
    mov [r13 + COMP.ta], rdx
.chosen:
    add rsi, 2
    inc rbx
    cmp rbx, [scan_n]
    jb .component

    movzx eax, byte [rsi]
    mov [s_first], rax
    movzx edx, byte [rsi + 1]
    mov [s_last], rdx
    movzx ecx, byte [rsi + 2]
    add rsi, 3
    mov ebx, ecx
    shr ebx, 4
    mov [s_high], rbx
    and ecx, 15
    mov [s_low], rcx
    cmp qword [progressive], 0
    je .sequential
    cmp edx, 63
    ja m_fail
    cmp eax, edx
    ja m_fail
    cmp ecx, 13
    ja m_fail
    test eax, eax
    jnz .ac
    test edx, edx
    jnz m_fail                      ; DC and AC do not share a scan
    lea rax, [block_dc_first]
    lea rdx, [block_arith_dc_first]
    test ebx, ebx
    jz .pick
    lea rax, [block_dc_refine]
    lea rdx, [block_arith_dc_refine]
    jmp .pick
.ac:
    cmp qword [scan_n], 1
    jne m_fail
    lea rax, [block_ac_first]
    lea rdx, [block_arith_ac_first]
    test ebx, ebx
    jz .pick
    lea rax, [block_ac_refine]
    lea rdx, [block_arith_ac_refine]
    jmp .pick
.sequential:
    mov qword [s_low], 0
    lea rax, [block_sequential]
    lea rdx, [block_arith_sequential]
.pick:
    cmp qword [arithmetic], 0
    cmovne rax, rdx
    mov [block_fn], rax
    ; the Huffman tables it needs have to be there
    cmp qword [arithmetic], 0
    jne .ready
    xor ebx, ebx
.check:
    lea rdx, [scan_comp]
    mov r13, [rdx + rbx * 8]
    cmp qword [s_first], 0
    jne .check_ac
    mov rax, [r13 + COMP.td]
    cmp qword [s_high], 0
    jne .check_ac                   ; a DC refinement reads plain bits
    cmp dword [rax + HT.defined], 1
    jne m_fail
.check_ac:
    cmp qword [s_last], 0
    je .checked
    cmp qword [progressive], 0
    je .needs_ac
    cmp qword [s_first], 0
    je .checked
.needs_ac:
    mov rax, [r13 + COMP.ta]
    cmp dword [rax + HT.defined], 1
    jne m_fail
.checked:
    inc rbx
    cmp rbx, [scan_n]
    jb .check
.ready:
    pop r13
    pop r12
    pop rbx
    ret

; read_app(eax = marker, rsi, rcx)
read_app:
    cmp eax, 0xe0
    jne .not_jfif
    cmp rcx, 5
    jb .out
    cmp dword [rsi], 'JFIF'
    jne .out
    mov qword [jfif], 1
    ret
.not_jfif:
    cmp eax, 0xe1
    jne .not_exif
    cmp rcx, 6
    jbe .out
    cmp dword [rsi], 'Exif'
    jne .out
    cmp word [rsi + 4], 0
    jne .out
    cmp qword [exif_at], 0
    jne .out
    lea rax, [rsi + 6]
    mov [exif_at], rax
    lea rax, [rcx - 6]
    mov [exif_len], rax
    ret
.not_exif:
    cmp eax, 0xe2
    jne .not_icc
    cmp rcx, 14
    jbe .out
    mov rax, "ICC_PROF"
    cmp [rsi], rax
    jne .out
    cmp dword [rsi + 8], 'ILE'
    jne .out
    movzx eax, byte [rsi + 12]      ; sequence number, from 1
    movzx edx, byte [rsi + 13]      ; of how many
    test eax, eax
    jz .out
    mov [icc_count], rdx
    lea rdx, [icc_parts]
    lea r8, [rsi + 14]
    mov [rdx + rax * 8 - 8], r8
    lea rdx, [icc_sizes]
    lea r8, [rcx - 14]
    mov [rdx + rax * 8 - 8], r8
    ret
.not_icc:
    cmp eax, 0xee
    jne .out
    cmp rcx, 12
    jb .out
    cmp dword [rsi], 'Adob'
    jne .out
    cmp byte [rsi + 4], 'e'
    jne .out
    movzx eax, byte [rsi + 11]
    mov [adobe], rax
.out:
    ret

; jpeg_reset(): forget tables and everything else
FUNC jpeg_reset
    lea rdi, [comps]
    mov rcx, exif_len + 8 - comps
    xor eax, eax
    rep stosb
    mov qword [adobe], -1
    mov dword [arith_u], 0x01010101
    mov dword [arith_k], 0x05050505
    ret

; jpeg_stream(data, len): the markers of one datastream. A stream of tables
; alone (as a TIFF keeps) leaves them for the next.
FUNC jpeg_stream
    push rbx
    push rbp
    push r12
    cmp rsi, 4
    jb m_fail
    cmp word [rdi], 0xd8ff
    jne m_fail
    lea rax, [rdi + rsi]
    mov [input_end], rax
    lea rbx, [rdi + 2]              ; the cursor
    mov qword [have_frame], 0
    mov qword [have_scan], 0
    mov qword [restart], 0
.marker:
    ; to the next 0xff that begins one
    lea rax, [rbx + 1]
    cmp rax, [input_end]
    jae m_fail                      ; no end of image
    cmp byte [rbx], 0xff
    jne .skip
    movzx eax, byte [rbx + 1]
    cmp eax, 0xff
    je .skip
    test eax, eax
    jz .skip
    add rbx, 2
    cmp eax, 0xd9
    je .end
    cmp eax, 0x01
    je .marker
    cmp eax, 0xd0
    jb .segment
    cmp eax, 0xd8
    jbe .marker                     ; restart markers out of place, another SOI
.segment:
    lea rcx, [rbx + 2]
    cmp rcx, [input_end]
    ja m_fail
    movzx ecx, word [rbx]
    rol cx, 8
    cmp ecx, 2
    jb m_fail
    lea rbp, [rbx + rcx]            ; past the segment
    cmp rbp, [input_end]
    ja m_fail
    lea rsi, [rbx + 2]
    sub ecx, 2
    mov rbx, rbp
    cmp eax, 0xdb
    je .dqt
    cmp eax, 0xc4
    je .dht
    cmp eax, 0xcc
    je .dac
    cmp eax, 0xdd
    je .dri
    cmp eax, 0xda
    je .sos
    cmp eax, 0xc0
    je .sof_sequential
    cmp eax, 0xc1
    je .sof_sequential
    cmp eax, 0xc2
    je .sof_progressive
    cmp eax, 0xc9
    je .sof_arith_sequential
    cmp eax, 0xca
    je .sof_arith_progressive
    ; lossless, differential and 12-bit processes are not read
    cmp eax, 0xc0
    jb .app
    cmp eax, 0xcf
    jbe m_fail
.app:
    call read_app
    jmp .marker
.dqt:
    call read_dqt
    jmp .marker
.dht:
    call read_dht
    jmp .marker
.dac:
    call read_dac
    jmp .marker
.dri:
    cmp ecx, 2
    jne m_fail
    call be16
    mov [restart], rax
    jmp .marker
.sof_sequential:
    xor eax, eax
    xor edx, edx
    jmp .sof
.sof_progressive:
    mov eax, 1
    xor edx, edx
    jmp .sof
.sof_arith_sequential:
    xor eax, eax
    mov edx, 1
    jmp .sof
.sof_arith_progressive:
    mov eax, 1
    mov edx, 1
.sof:
    mov [progressive], rax
    mov [arithmetic], rdx
    call read_sof
    jmp .marker
.sos:
    call read_sos
    inc qword [have_scan]
    cmp qword [have_scan], 1000
    ja m_fail
    call decode_scan
    mov rbx, rsi
    jmp .marker
.skip:
    inc rbx
    jmp .marker
.end:
    pop r12
    pop rbp
    pop rbx
    ret

; ------------------------------------------------------- the samples ---

; one pass of the inverse DCT: in r8d..r15d = the eight inputs, out in the
; same registers, still scaled by 2^13
%macro IDCT_1D 0
    ; even part
    mov eax, r10d
    add eax, r14d
    imul eax, eax, 4433             ; z1
    mov ecx, r14d
    imul ecx, ecx, -15137
    add ecx, eax                    ; tmp2
    mov edx, r10d
    imul edx, edx, 6270
    add edx, eax                    ; tmp3
    mov eax, r8d
    add eax, r12d
    shl eax, 13                     ; tmp0
    mov ebx, r8d
    sub ebx, r12d
    shl ebx, 13                     ; tmp1
    lea r8d, [rax + rdx]            ; tmp10
    mov r12d, eax
    sub r12d, edx                   ; tmp13
    lea r10d, [rbx + rcx]           ; tmp11
    mov r14d, ebx
    sub r14d, ecx                   ; tmp12
    mov [idct_tmp], r8d
    mov [idct_tmp + 4], r10d
    mov [idct_tmp + 8], r14d
    mov [idct_tmp + 12], r12d
    ; odd part: r15 = in7, r13 = in5, r11 = in3, r9 = in1
    mov eax, r15d
    add eax, r9d                    ; z1
    mov ebx, r13d
    add ebx, r11d                   ; z2
    mov ecx, r15d
    add ecx, r11d                   ; z3
    mov edx, r13d
    add edx, r9d                    ; z4
    lea ebp, [rcx + rdx]
    imul ebp, ebp, 9633             ; z5
    imul r15d, r15d, 2446
    imul r13d, r13d, 16819
    imul r11d, r11d, 25172
    imul r9d, r9d, 12299
    imul eax, eax, -7373
    imul ebx, ebx, -20995
    imul ecx, ecx, -16069
    imul edx, edx, -3196
    add ecx, ebp
    add edx, ebp
    add r15d, eax
    add r15d, ecx                   ; tmp0
    add r13d, ebx
    add r13d, edx                   ; tmp1
    add r11d, ebx
    add r11d, ecx                   ; tmp2
    add r9d, eax
    add r9d, edx                    ; tmp3
    ; combine
    mov eax, [idct_tmp]                  ; tmp10
    mov r8d, eax
    add r8d, r9d                    ; 0
    sub eax, r9d
    mov r9d, [idct_tmp + 4]              ; tmp11
    mov ebx, r9d
    add r9d, r11d                   ; 1
    sub ebx, r11d
    mov r10d, [idct_tmp + 8]             ; tmp12
    mov ecx, r10d
    add r10d, r13d                  ; 2
    sub ecx, r13d
    mov r11d, [idct_tmp + 12]            ; tmp13
    mov edx, r11d
    add r11d, r15d                  ; 3
    sub edx, r15d
    mov r12d, edx                   ; 4
    mov r13d, ecx                   ; 5
    mov r14d, ebx                   ; 6
    mov r15d, eax                   ; 7
%endmacro

; level shift, round and clamp one output of the second pass into [rdi + %2]
%macro DESCALE_SAMPLE 2
    add %1, (128 << 18) + (1 << 17)
    sar %1, 18
    mov eax, 255
    cmp %1, eax
    cmovg %1, eax
    xor eax, eax
    test %1, %1
    cmovs %1, eax
    mov eax, %1
    mov [rdi + %2], al
%endmacro

; idct(rsi = coefficients, rdx = quantizers, rdi = samples, rcx = stride)
FUNC jpeg_idct
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    mov [idct_out], rdi
    mov [idct_stride], rcx
    mov [idct_quant], rdx
    xor ebp, ebp                    ; column
.column:
    mov rdx, [idct_quant]
    movsx r8d, word [rsi + rbp * 2 + 0]
    movzx eax, word [rdx + rbp * 2 + 0]
    imul r8d, eax
    movsx r9d, word [rsi + rbp * 2 + 16]
    movzx eax, word [rdx + rbp * 2 + 16]
    imul r9d, eax
    movsx r10d, word [rsi + rbp * 2 + 32]
    movzx eax, word [rdx + rbp * 2 + 32]
    imul r10d, eax
    movsx r11d, word [rsi + rbp * 2 + 48]
    movzx eax, word [rdx + rbp * 2 + 48]
    imul r11d, eax
    movsx r12d, word [rsi + rbp * 2 + 64]
    movzx eax, word [rdx + rbp * 2 + 64]
    imul r12d, eax
    movsx r13d, word [rsi + rbp * 2 + 80]
    movzx eax, word [rdx + rbp * 2 + 80]
    imul r13d, eax
    movsx r14d, word [rsi + rbp * 2 + 96]
    movzx eax, word [rdx + rbp * 2 + 96]
    imul r14d, eax
    movsx r15d, word [rsi + rbp * 2 + 112]
    movzx eax, word [rdx + rbp * 2 + 112]
    imul r15d, eax
    mov [idct_column], rbp
    IDCT_1D
    mov rbp, [idct_column]
    lea rbx, [idct_work]
    mov rax, rbp
    add r8d, 1 << 10                ; round
    sar r8d, 11
    mov [rbx + rax * 4 + 0], r8d
    add r9d, 1 << 10                ; round
    sar r9d, 11
    mov [rbx + rax * 4 + 32], r9d
    add r10d, 1 << 10                ; round
    sar r10d, 11
    mov [rbx + rax * 4 + 64], r10d
    add r11d, 1 << 10                ; round
    sar r11d, 11
    mov [rbx + rax * 4 + 96], r11d
    add r12d, 1 << 10                ; round
    sar r12d, 11
    mov [rbx + rax * 4 + 128], r12d
    add r13d, 1 << 10                ; round
    sar r13d, 11
    mov [rbx + rax * 4 + 160], r13d
    add r14d, 1 << 10                ; round
    sar r14d, 11
    mov [rbx + rax * 4 + 192], r14d
    add r15d, 1 << 10                ; round
    sar r15d, 11
    mov [rbx + rax * 4 + 224], r15d
    inc ebp
    cmp ebp, 8
    jb .column

    mov qword [idct_column], 0      ; now the row
.row:
    mov rax, [idct_column]
    shl rax, 5
    lea rbx, [idct_work]
    mov r8d, [rbx + rax + 0]
    mov r9d, [rbx + rax + 4]
    mov r10d, [rbx + rax + 8]
    mov r11d, [rbx + rax + 12]
    mov r12d, [rbx + rax + 16]
    mov r13d, [rbx + rax + 20]
    mov r14d, [rbx + rax + 24]
    mov r15d, [rbx + rax + 28]
    IDCT_1D
    mov rdi, [idct_column]
    imul rdi, [idct_stride]
    add rdi, [idct_out]
    DESCALE_SAMPLE r8d, 0
    DESCALE_SAMPLE r9d, 1
    DESCALE_SAMPLE r10d, 2
    DESCALE_SAMPLE r11d, 3
    DESCALE_SAMPLE r12d, 4
    DESCALE_SAMPLE r13d, 5
    DESCALE_SAMPLE r14d, 6
    DESCALE_SAMPLE r15d, 7
    inc qword [idct_column]
    cmp qword [idct_column], 8
    jb .row
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

; reconstruct(rbx = COMP): its blocks into a plane
reconstruct:
    push r12
    push r13
    push r14
    mov rdi, [rbx + COMP.bx]
    imul rdi, [rbx + COMP.by]
    shl rdi, 6
    call m_alloc
    mov [rbx + COMP.plane], rax
    mov rax, [rbx + COMP.tq]
    lea rdx, [quant_set]
    cmp dword [rdx + rax * 4], 1
    jne m_fail
    shl rax, 7
    lea r14, [quant]
    add r14, rax
    xor r12d, r12d                  ; block row
.row:
    xor r13d, r13d                  ; column
.block:
    mov rax, r12
    imul rax, [rbx + COMP.bx]
    add rax, r13
    shl rax, 7
    mov rsi, [rbx + COMP.coef]
    add rsi, rax
    mov rdx, r14
    mov rcx, [rbx + COMP.bx]
    shl rcx, 3                      ; stride
    mov rdi, r12
    imul rdi, rcx
    shl rdi, 3
    lea rdi, [rdi + r13 * 8]
    add rdi, [rbx + COMP.plane]
    call jpeg_idct
    inc r13
    cmp r13, [rbx + COMP.bx]
    jb .block
    inc r12
    cmp r12, [rbx + COMP.by]
    jb .row
    pop r14
    pop r13
    pop r12
    ret

; upsample(rbx = COMP) -> rax = a plane of width by height, as libjpeg's
; "fancy" upsampling makes it
upsample:
    push rbp
    push r12
    push r13
    push r14
    push r15
    mov rax, [hmax]
    xor edx, edx
    div qword [rbx + COMP.h]
    mov r14, rax                    ; horizontal ratio
    mov rax, [vmax]
    xor edx, edx
    div qword [rbx + COMP.v]
    mov r15, rax                    ; vertical ratio
    mov rdi, [width]
    imul rdi, [height]
    call m_alloc
    mov r12, rax                    ; the result
    mov rdi, [rbx + COMP.cw]
    imul rdi, r14
    add rdi, 16
    call m_alloc
    mov r13, rax                    ; a row before cropping
    xor ebp, ebp                    ; output row
.row:
    mov rax, rbp
    xor edx, edx
    div r15
    mov r8, rax                     ; source row
    mov r9, rax                     ; its neighbour, for vertical smoothing
    cmp r15, 2
    jne .neighbour_done
    test edx, edx
    jnz .below
    test r8, r8
    jz .neighbour_done
    dec r9
    jmp .neighbour_done
.below:
    lea rax, [r8 + 1]
    cmp rax, [rbx + COMP.ch]
    jae .neighbour_done
    mov r9, rax
.neighbour_done:
    mov rax, [rbx + COMP.bx]
    shl rax, 3
    imul r8, rax
    imul r9, rax
    add r8, [rbx + COMP.plane]      ; the row
    add r9, [rbx + COMP.plane]      ; the other
    mov rcx, [rbx + COMP.cw]
    mov rdi, r13
    cmp r14, 2
    jne .not_double
    cmp rcx, 2
    jbe .box
    cmp r15, 1
    je .h2v1
    cmp r15, 2
    je .h2v2
    jmp .box
.not_double:
    cmp r14, 1
    jne .box
    cmp r15, 2
    je .h1v2
.box:
    xor edx, edx                    ; source column
.box_column:
    mov al, [r8 + rdx]
    mov rsi, r14
.box_repeat:
    stosb
    dec rsi
    jnz .box_repeat
    inc rdx
    cmp rdx, rcx
    jb .box_column
    jmp .crop
.h1v2:
    ; three parts this row, one part the neighbour; the rounding alternates
    mov r10d, 1
    test rbp, 1
    jz .h1v2_bias
    mov r10d, 2
.h1v2_bias:
    xor edx, edx
.h1v2_column:
    movzx eax, byte [r8 + rdx]
    lea eax, [rax + rax * 2]
    movzx esi, byte [r9 + rdx]
    add eax, esi
    add eax, r10d
    shr eax, 2
    stosb
    inc rdx
    cmp rdx, rcx
    jb .h1v2_column
    jmp .crop
.h2v1:
    movzx eax, byte [r8]
    stosb
    movzx eax, byte [r8]
    lea eax, [rax + rax * 2 + 2]
    movzx esi, byte [r8 + 1]
    add eax, esi
    shr eax, 2
    stosb
    mov edx, 1
.h2v1_column:
    lea rax, [rdx + 1]
    cmp rax, rcx
    jae .h2v1_last
    movzx eax, byte [r8 + rdx]
    lea r10d, [rax + rax * 2]
    movzx eax, byte [r8 + rdx - 1]
    lea eax, [rax + r10 + 1]
    shr eax, 2
    stosb
    movzx eax, byte [r8 + rdx + 1]
    lea eax, [rax + r10 + 2]
    shr eax, 2
    stosb
    inc rdx
    jmp .h2v1_column
.h2v1_last:
    movzx eax, byte [r8 + rdx]
    lea eax, [rax + rax * 2 + 1]
    movzx esi, byte [r8 + rdx - 1]
    add eax, esi
    shr eax, 2
    stosb
    movzx eax, byte [r8 + rdx]
    stosb
    jmp .crop
.h2v2:
    ; column sums: three parts this row, one part the neighbour
%macro COLSUM 2                 ; register, column offset
    movzx %1, byte [r8 + rdx + %2]
    lea %1, [%1 + %1 * 2]
    movzx eax, byte [r9 + rdx + %2]
    add %1, eax
%endmacro
    xor edx, edx
    COLSUM r10d, 0                  ; this
    COLSUM r11d, 1                  ; next
    lea eax, [r10 * 4 + 8]
    shr eax, 4
    stosb
    lea eax, [r10 + r10 * 2 + 7]
    add eax, r11d
    shr eax, 4
    stosb
    mov edx, 1
.h2v2_column:
    mov esi, r10d                   ; last
    mov r10d, r11d                  ; this
    lea rax, [rdx + 1]
    cmp rax, rcx
    jae .h2v2_last
    COLSUM r11d, 1
    lea eax, [r10 + r10 * 2 + 8]
    add eax, esi
    shr eax, 4
    stosb
    lea eax, [r10 + r10 * 2 + 7]
    add eax, r11d
    shr eax, 4
    stosb
    inc rdx
    jmp .h2v2_column
.h2v2_last:
    lea eax, [r10 + r10 * 2 + 8]
    add eax, esi
    shr eax, 4
    stosb
    lea eax, [r10 * 4 + 7]
    shr eax, 4
    stosb
.crop:
    mov rdi, rbp
    imul rdi, [width]
    add rdi, r12
    mov rsi, r13
    mov rcx, [width]
    rep movsb
    inc rbp
    cmp rbp, [height]
    jb .row
    mov rax, r12
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    ret

; clamp(eax) -> eax in 0..255
%macro CLAMP 0
    mov edx, 255
    cmp eax, edx
    cmovg eax, edx
    xor edx, edx
    test eax, eax
    cmovs eax, edx
%endmacro

; x * y / 255, rounded, for bytes; eax = x, edx = y -> eax
%macro SCALE255 0
    imul eax, edx
    add eax, 128
    mov edx, eax
    shr edx, 8
    add eax, edx
    shr eax, 8
%endmacro

; jpeg_render(rdi = RGBA out, esi = colour: 0 as the markers say, 1 the
; components are RGB, 2 they are YCbCr)
FUNC jpeg_render
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    sub rsp, 40
    ; [rsp + k * 8] the planes, [rsp + 32] the transform: 0 none, 1 YCbCr,
    ; 2 CMYK as Adobe writes it, 3 YCCK, 4 plain CMYK
    mov r12, rdi
    mov r13d, esi
    cmp qword [have_frame], 0
    je m_fail
    cmp qword [have_scan], 0
    je m_fail
    xor r14d, r14d
.plane:
    imul rbx, r14, COMP_size
    lea rax, [comps]
    add rbx, rax
    call reconstruct
    call upsample
    mov [rsp + r14 * 8], rax
    inc r14
    cmp r14, [ncomp]
    jb .plane

    xor eax, eax
    cmp qword [ncomp], 1
    je .known
    cmp qword [ncomp], 4
    je .four
    cmp r13d, 1
    je .known
    mov eax, 1
    cmp r13d, 2
    je .known
    cmp qword [jfif], 0
    jne .known
    cmp qword [adobe], -1
    je .by_ids
    cmp qword [adobe], 0
    jne .known
    xor eax, eax
    jmp .known
.by_ids:
    cmp qword [comps + COMP.id], 'R'
    jne .known
    cmp qword [comps + COMP_size + COMP.id], 'G'
    jne .known
    cmp qword [comps + 2 * COMP_size + COMP.id], 'B'
    jne .known
    xor eax, eax
    jmp .known
.four:
    mov eax, 4
    cmp qword [adobe], -1
    je .known
    mov eax, 2
    cmp qword [adobe], 2
    jne .known
    mov eax, 3
.known:
    mov [rsp + 32], rax

    mov rbp, [width]
    imul rbp, [height]
    xor ebx, ebx                    ; pixel
.pixel:
    mov rax, [rsp]
    movzx r8d, byte [rax + rbx]
    cmp qword [ncomp], 1
    jne .colour
    imul eax, r8d, 0x010101
    jmp .store
.colour:
    mov rax, [rsp + 8]
    movzx r9d, byte [rax + rbx]
    mov rax, [rsp + 16]
    movzx r10d, byte [rax + rbx]
    mov rax, [rsp + 32]
    test eax, eax
    jz .rgb
    cmp eax, 2
    je .adobe_cmyk
    cmp eax, 4
    je .plain_cmyk
    ; YCbCr to RGB: r8 = y, r9 = cb, r10 = cr
    sub r9d, 128
    sub r10d, 128
    imul r11d, r10d, 91881          ; 1.40200 cr
    add r11d, 32768
    sar r11d, 16
    add r11d, r8d                   ; r
    imul r14d, r9d, 116130          ; 1.77200 cb
    add r14d, 32768
    sar r14d, 16
    add r14d, r8d                   ; b
    imul r9d, r9d, -22554           ; 0.34414 cb
    imul r10d, r10d, -46802         ; 0.71414 cr
    add r9d, r10d
    add r9d, 32768
    sar r9d, 16
    add r9d, r8d                    ; g
    mov eax, r11d
    CLAMP
    mov r8d, eax
    mov eax, r9d
    CLAMP
    mov r9d, eax
    mov eax, r14d
    CLAMP
    mov r10d, eax
    cmp qword [rsp + 32], 3
    jne .rgb
    ; YCCK: that was 255 minus the stored CMY, and K follows
    xor r8d, 255
    xor r9d, 255
    xor r10d, 255
    mov rax, [rsp + 24]
    movzx r11d, byte [rax + rbx]
    jmp .keyed
.plain_cmyk:
    xor r8d, 255
    xor r9d, 255
    xor r10d, 255
    mov rax, [rsp + 24]
    movzx r11d, byte [rax + rbx]
    xor r11d, 255
    jmp .keyed
.adobe_cmyk:
    ; stored inverted, which is what is wanted
    mov rax, [rsp + 24]
    movzx r11d, byte [rax + rbx]
.keyed:
    mov eax, r8d
    mov edx, r11d
    SCALE255
    mov r8d, eax
    mov eax, r9d
    mov edx, r11d
    SCALE255
    mov r9d, eax
    mov eax, r10d
    mov edx, r11d
    SCALE255
    mov r10d, eax
.rgb:
    mov eax, r10d
    shl eax, 8
    or eax, r9d
    shl eax, 8
    or eax, r8d
.store:
    or eax, 0xff000000
    mov [r12 + rbx * 4], eax
    inc rbx
    cmp rbx, rbp
    jb .pixel
    add rsp, 40
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

; jpeg_size() -> rax = width, rdx = height of the frame read
FUNC jpeg_size
    cmp qword [have_frame], 0
    je m_fail
    mov rax, [width]
    mov rdx, [height]
    ret

; jpeg_decode(in, len): fills pic
FUNC jpeg_decode
    push rbx
    push r12
    push r13
    mov r12, rdi
    mov r13, rsi
    call jpeg_reset
    mov rdi, r12
    mov rsi, r13
    call jpeg_stream
    call jpeg_size
    mov rdi, rax
    mov rsi, rdx
    mov edx, 1
    call pic_alloc
    mov rdi, rax
    xor esi, esi
    call jpeg_render

    ; the profile, from its numbered parts
    mov rbx, [icc_count]
    test rbx, rbx
    jz .no_icc
    xor r12d, r12d                  ; total
    xor ecx, ecx
.measure:
    lea rax, [icc_parts]
    cmp qword [rax + rcx * 8], 0
    je .no_icc                      ; a part is missing
    lea rax, [icc_sizes]
    add r12, [rax + rcx * 8]
    inc ecx
    cmp rcx, rbx
    jb .measure
    mov rdi, r12
    call m_alloc
    mov [pic + PIC.icc], rax
    mov [pic + PIC.icc_len], r12
    mov rdi, rax
    xor r13d, r13d
.join:
    lea rax, [icc_parts]
    mov rsi, [rax + r13 * 8]
    lea rax, [icc_sizes]
    mov rcx, [rax + r13 * 8]
    rep movsb
    inc r13
    cmp r13, rbx
    jb .join
.no_icc:
    mov rax, [exif_at]
    mov [pic + PIC.exif], rax
    mov rax, [exif_len]
    mov [pic + PIC.exif_len], rax
    pop r13
    pop r12
    pop rbx
    ret
