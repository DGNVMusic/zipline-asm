; JPEG encoding as sharp has libjpeg do it: baseline, YCbCr with 4:2:0
; chroma (gray stays gray), the standard quantizers scaled by quality and
; Huffman tables made for the picture.

%include "macros.inc"
%include "media.inc"

extern m_fail, m_alloc, m_mark, m_release
extern out_put, out_byte, out_be16
extern pic

section .rodata align=16
natural: db 0, 1, 8, 16, 9, 2, 3, 10, 17, 24, 32, 25, 18, 11, 4, 5, 12, 19, 26, 33, 40, 48, 41, 34, 27, 20, 13, 6
         db 7, 14, 21, 28, 35, 42, 49, 56, 57, 50, 43, 36, 29, 22, 15, 23, 30, 37, 44, 51, 58, 59, 52, 45, 38, 31
         db 39, 46, 53, 60, 61, 54, 47, 55, 62, 63
; the tables of annex K, in natural order
std_luma:
    db 16, 11, 10, 16, 24, 40, 51, 61,      12, 12, 14, 19, 26, 58, 60, 55
    db 14, 13, 16, 24, 40, 57, 69, 56,      14, 17, 22, 29, 51, 87, 80, 62
    db 18, 22, 37, 56, 68, 109, 103, 77,    24, 35, 55, 64, 81, 104, 113, 92
    db 49, 64, 78, 87, 103, 121, 120, 101,  72, 92, 95, 98, 112, 100, 103, 99
std_chroma:
    db 17, 18, 24, 47, 99, 99, 99, 99,      18, 21, 26, 66, 99, 99, 99, 99
    db 24, 26, 56, 99, 99, 99, 99, 99,      47, 66, 99, 99, 99, 99, 99, 99
    times 32 db 99
jfif:    db 0xff, 0xd8, 0xff, 0xe0, 0, 16, "JFIF", 0, 1, 1, 0, 0, 1, 0, 1, 0, 0
jfif_len equ $ - jfif
exif_id: db "Exif", 0, 0
icc_id:  db "ICC_PROFILE", 0

struc PLANE
    .h       resq 1                     ; sampling factor, both ways
    .table   resq 1                     ; 0: luminance, 1: chrominance
    .samples resq 1
    .stride  resq 1
    .coef    resq 1                     ; bx * by blocks of 64 words
    .bx      resq 1
    .by      resq 1
    .pred    resq 1
endstruc

section .bss align=16
width:    resq 1
height:   resq 1
nplanes:  resq 1
mcus_x:   resq 1
mcus_y:   resq 1
planes:   resb PLANE_size * 3
quant:    resw 64 * 2
; [class * 2 + table]: DC luma, DC chroma, AC luma, AC chroma
freq:     resd 257 * 4
code_len: resb 257 * 4
codes:    resw 257 * 4
code_counts: resb 33 * 4                   ; how many codes of each length
symbols:  resb 256 * 4                  ; in code order
nsymbols: resq 4
; huffman making
tree_freq: resq 257
others:    resw 257
code_size: resb 257
block:     resd 64
fdct_in:   resd 64
bit_buf:   resq 1
bit_count: resq 1
gathering: resq 1                       ; 1: count symbols, 0: write them

section .text

; make_quant(rdi = standard table, rsi = out words, rdx = quality)
make_quant:
    ; libjpeg's scaling of quality into percent
    mov rax, rdx
    test rax, rax
    jnz .nonzero
    mov eax, 1
.nonzero:
    mov rcx, 100
    cmp rax, rcx
    cmova rax, rcx
    cmp rax, 50
    jae .high
    mov rcx, rax
    mov eax, 5000
    xor edx, edx
    div rcx
    jmp .scale
.high:
    add rax, rax
    mov rcx, 200
    sub rcx, rax
    mov rax, rcx
.scale:
    mov r8, rax
    xor ecx, ecx
.entry:
    movzx eax, byte [rdi + rcx]
    imul rax, r8
    add rax, 50
    xor edx, edx
    mov r9d, 100
    div r9
    test rax, rax
    jnz .low
    mov eax, 1
.low:
    mov r9d, 255
    cmp rax, r9
    cmova rax, r9
    mov [rsi + rcx * 2], ax
    inc ecx
    cmp ecx, 64
    jb .entry
    ret

; ------------------------------------------------------------- samples ---

; make_planes(): Y (and Cb, Cr) from the picture, transparency over black, each
; padded to whole MCUs by repeating the edge
make_planes:
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    sub rsp, 24
    ; [rsp] full Cb, [rsp + 8] full Cr
    mov rbx, [planes + PLANE.stride]
    mov rbp, [planes + PLANE.by]
    shl rbp, 3                      ; luma rows, padded
    mov rdi, rbx
    imul rdi, rbp
    mov r15, rdi
    cmp qword [nplanes], 1
    je .luma_only
    call m_alloc
    mov [rsp], rax
    call m_alloc
    mov [rsp + 8], rax
.luma_only:
    xor r12d, r12d                  ; y
.row:
    mov rax, r12
    mov rcx, [height]
    dec rcx
    cmp rax, rcx
    cmova rax, rcx                  ; the last row again
    imul rax, [width]
    mov r14, [pic + PIC.pixels]
    lea r14, [r14 + rax * 4]        ; source row
    mov rdi, r12
    imul rdi, rbx                   ; offset in the planes
    xor r13d, r13d                  ; x
.pixel:
    mov rax, r13
    mov rcx, [width]
    dec rcx
    cmp rax, rcx
    cmova rax, rcx
    mov eax, [r14 + rax * 4]
    mov r8d, eax
    and r8d, 0xff                   ; r
    mov r9d, eax
    shr r9d, 8
    and r9d, 0xff                   ; g
    mov r10d, eax
    shr r10d, 16
    and r10d, 0xff                  ; b
    shr eax, 24
    cmp eax, 255
    je .opaque
%macro OVER_BLACK 1
    imul %1, eax
    add %1, 127
    imul %1, %1, 0x8081
    shr %1, 23
%endmacro
    OVER_BLACK r8d
    OVER_BLACK r9d
    OVER_BLACK r10d
.opaque:
    mov rsi, [planes + PLANE.samples]
    cmp qword [nplanes], 1
    jne .colour
    mov [rsi + rdi], r8b
    jmp .next
.colour:
    ; jccolor.c's fixed point
    imul eax, r8d, 19595
    imul ecx, r9d, 38470
    add eax, ecx
    imul ecx, r10d, 7471
    add eax, ecx
    add eax, 32768
    shr eax, 16
    mov [rsi + rdi], al
    imul eax, r8d, -11059
    imul ecx, r9d, -21709
    add eax, ecx
    imul ecx, r10d, 32768
    add eax, ecx
    add eax, (128 << 16) + 32767
    shr eax, 16
    mov rsi, [rsp]
    mov [rsi + rdi], al
    imul eax, r8d, 32768
    imul ecx, r9d, -27439
    add eax, ecx
    imul ecx, r10d, -5329
    add eax, ecx
    add eax, (128 << 16) + 32767
    shr eax, 16
    mov rsi, [rsp + 8]
    mov [rsi + rdi], al
.next:
    inc rdi
    inc r13
    cmp r13, rbx
    jb .pixel
    inc r12
    cmp r12, rbp
    jb .row

    cmp qword [nplanes], 1
    je .out
    ; halve the chroma each way, as jcsample.c does
    mov r12d, 1                     ; plane
.plane:
    imul rax, r12, PLANE_size
    lea rdx, [planes]
    mov r14, [rdx + rax + PLANE.samples]
    mov r15, [rdx + rax + PLANE.stride]
    mov rsi, [rsp + r12 * 8 - 8]    ; full size
    mov r13, [height]
    inc r13
    shr r13, 1                      ; rows the picture reaches
.half_row:
    xor ecx, ecx
    mov r8d, 1                      ; the rounding alternates 1, 2
.half:
    movzx eax, byte [rsi + rcx * 2]
    movzx edx, byte [rsi + rcx * 2 + 1]
    add eax, edx
    lea r9, [rsi + rbx]
    movzx edx, byte [r9 + rcx * 2]
    add eax, edx
    movzx edx, byte [r9 + rcx * 2 + 1]
    add eax, edx
    add eax, r8d
    shr eax, 2
    mov [r14 + rcx], al
    xor r8d, 3
    inc rcx
    cmp rcx, r15
    jb .half
    add r14, r15
    lea rsi, [rsi + rbx * 2]
    dec r13
    jnz .half_row
    ; the padding below repeats the last halved row
    mov r13, [height]
    inc r13
    shr r13, 1
    neg r13
    mov rax, rbp
    shr rax, 1
    add r13, rax
.pad_row:
    test r13, r13
    jz .padded
    mov rdi, r14
    mov rsi, r14
    sub rsi, r15
    mov rcx, r15
    rep movsb
    add r14, r15
    dec r13
    jmp .pad_row
.padded:
    inc r12d
    cmp r12d, 3
    jb .plane
.out:
    add rsp, 24
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

; one pass of jfdctint.c on the dwords at rsi, %1 bytes apart. %2: 0 for the
; rows, 1 for the columns.
%macro FDCT_1D 2
    mov r8d, [rsi + 0 * %1]
    mov eax, [rsi + 7 * %1]
    mov r12d, r8d
    sub r12d, eax                   ; tmp7
    add r8d, eax                    ; tmp0
    mov r9d, [rsi + 1 * %1]
    mov eax, [rsi + 6 * %1]
    mov r13d, r9d
    sub r13d, eax                   ; tmp6
    add r9d, eax                    ; tmp1
    mov r10d, [rsi + 2 * %1]
    mov eax, [rsi + 5 * %1]
    mov r14d, r10d
    sub r14d, eax                   ; tmp5
    add r10d, eax                   ; tmp2
    mov r11d, [rsi + 3 * %1]
    mov eax, [rsi + 4 * %1]
    mov r15d, r11d
    sub r15d, eax                   ; tmp4
    add r11d, eax                   ; tmp3

    mov eax, r8d                    ; tmp10 = tmp0 + tmp3
    add eax, r11d
    sub r8d, r11d                   ; tmp13
    mov ebx, r9d                    ; tmp11 = tmp1 + tmp2
    add ebx, r10d
    sub r9d, r10d                   ; tmp12
    lea ecx, [rax + rbx]
    sub eax, ebx
%if %2 = 0
    shl ecx, 2
    shl eax, 2
%else
    add ecx, 2
    sar ecx, 2
    add eax, 2
    sar eax, 2
%endif
    mov [rsi + 0 * %1], ecx
    mov [rsi + 4 * %1], eax
%if %2 = 0
  %assign %%shift 11
%else
  %assign %%shift 15
%endif
    mov eax, r9d                    ; z1
    add eax, r8d
    imul eax, eax, 4433
    add eax, 1 << (%%shift - 1)
    imul r8d, r8d, 6270
    add r8d, eax
    sar r8d, %%shift
    mov [rsi + 2 * %1], r8d
    imul r9d, r9d, -15137
    add r9d, eax
    sar r9d, %%shift
    mov [rsi + 6 * %1], r9d

    ; the odd part: r15 = tmp4, r14 = tmp5, r13 = tmp6, r12 = tmp7
    mov eax, r15d                   ; z1 = tmp4 + tmp7
    add eax, r12d
    mov ebx, r14d                   ; z2 = tmp5 + tmp6
    add ebx, r13d
    mov ecx, r15d                   ; z3 = tmp4 + tmp6
    add ecx, r13d
    mov edx, r14d                   ; z4 = tmp5 + tmp7
    add edx, r12d
    lea r8d, [rcx + rdx]
    imul r8d, r8d, 9633             ; z5
    imul r15d, r15d, 2446
    imul r14d, r14d, 16819
    imul r13d, r13d, 25172
    imul r12d, r12d, 12299
    imul eax, eax, -7373
    imul ebx, ebx, -20995
    imul ecx, ecx, -16069
    imul edx, edx, -3196
    add ecx, r8d
    add edx, r8d
    add r15d, eax
    add r15d, ecx
    add r15d, 1 << (%%shift - 1)
    sar r15d, %%shift
    mov [rsi + 7 * %1], r15d
    add r14d, ebx
    add r14d, edx
    add r14d, 1 << (%%shift - 1)
    sar r14d, %%shift
    mov [rsi + 5 * %1], r14d
    add r13d, ebx
    add r13d, ecx
    add r13d, 1 << (%%shift - 1)
    sar r13d, %%shift
    mov [rsi + 3 * %1], r13d
    add r12d, eax
    add r12d, edx
    add r12d, 1 << (%%shift - 1)
    sar r12d, %%shift
    mov [rsi + 1 * %1], r12d
%endmacro

; forward(rdi = samples, rsi = stride, rdx = quantizers, rcx = 64 words out)
forward:
    push rbx
    push r12
    push r13
    push r14
    push r15
    push rdx
    push rcx
    lea r8, [fdct_in]
    mov r9d, 8
.load:
%assign i 0
%rep 8
    movzx eax, byte [rdi + i]
    sub eax, 128
    mov [r8 + i * 4], eax
%assign i i + 1
%endrep
    add rdi, rsi
    add r8, 32
    dec r9d
    jnz .load
    lea rsi, [fdct_in]
    mov ebp, 8
.rows:
    FDCT_1D 4, 0
    add rsi, 32
    dec ebp
    jnz .rows
    lea rsi, [fdct_in]
    mov ebp, 8
.columns:
    FDCT_1D 32, 1
    add rsi, 4
    dec ebp
    jnz .columns
    ; divide by the quantizer times 8, rounding halves away from zero
    pop rdi                         ; out
    pop r8                          ; quantizers
    lea rsi, [fdct_in]
    xor ecx, ecx
.quantize:
    movzx ebx, word [r8 + rcx * 2]
    shl ebx, 3
    mov eax, [rsi + rcx * 4]
    mov r9d, eax
    sar r9d, 31                     ; sign
    xor eax, r9d
    sub eax, r9d
    mov edx, ebx
    shr edx, 1
    add eax, edx
    xor edx, edx
    div ebx
    xor eax, r9d
    sub eax, r9d
    mov [rdi + rcx * 2], ax
    inc ecx
    cmp ecx, 64
    jb .quantize
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; transform(): the coefficients of every plane
transform:
    push rbx
    push rbp
    push r12
    push r13
    xor r12d, r12d                  ; plane
.plane:
    imul rbx, r12, PLANE_size
    lea rax, [planes]
    add rbx, rax
    mov rdi, [rbx + PLANE.bx]
    imul rdi, [rbx + PLANE.by]
    shl rdi, 7
    call m_alloc
    mov [rbx + PLANE.coef], rax
    xor r13d, r13d                  ; block
.block:
    mov rax, r13
    xor edx, edx
    div qword [rbx + PLANE.bx]      ; rax = row, rdx = column
    imul rax, [rbx + PLANE.stride]
    add rax, rdx
    lea rdi, [rax * 8]
    add rdi, [rbx + PLANE.samples]
    mov rsi, [rbx + PLANE.stride]
    mov rdx, [rbx + PLANE.table]
    shl rdx, 7
    lea rax, [quant]
    add rdx, rax
    mov rcx, r13
    shl rcx, 7
    add rcx, [rbx + PLANE.coef]
    push rbp
    call forward
    pop rbp
    inc r13
    mov rax, [rbx + PLANE.bx]
    imul rax, [rbx + PLANE.by]
    cmp r13, rax
    jb .block
    inc r12
    cmp r12, [nplanes]
    jb .plane
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

; --------------------------------------------------------------- coding ---

; put_bits(eax = value, ecx = how many <= 24): first bit highest, with the
; zero stuffed after each 0xff
put_bits:
    mov edx, 1
    shl edx, cl
    dec edx
    and eax, edx
    mov rdx, [bit_buf]
    shl rdx, cl
    or rdx, rax
    add rcx, [bit_count]
.byte:
    cmp rcx, 8
    jb .out
    sub rcx, 8
    mov rax, rdx
    shr rax, cl
    push rdi
    movzx edi, al
    call out_byte
    cmp edi, 0xff
    jne .stuffed
    xor edi, edi
    call out_byte
.stuffed:
    pop rdi
    jmp .byte
.out:
    mov [bit_buf], rdx
    mov [bit_count], rcx
    ret

; symbol(edi = table, eax = symbol): count it, or write its code
symbol:
    imul edi, edi, 257
    add edi, eax
    cmp qword [gathering], 0
    je .write
    lea rdx, [freq]
    inc dword [rdx + rdi * 4]
    ret
.write:
    lea rdx, [code_len]
    movzx ecx, byte [rdx + rdi]
    lea rdx, [codes]
    movzx eax, word [rdx + rdi * 2]
    jmp put_bits

; magnitude(eax = value) -> ecx = its category, eax = the bits that follow
magnitude:
    mov edx, eax
    test eax, eax
    jns .positive
    neg eax
    dec edx                         ; one's complement, for a negative one
.positive:
    xor ecx, ecx
    test eax, eax
    jz .out
    bsr ecx, eax
    inc ecx
.out:
    mov eax, edx
    ret

; code_block(rsi = 64 words, rbx = PLANE)
code_block:
    push r12
    push r13
    push r14
    mov r14, rsi
    movsx eax, word [r14]
    mov rdx, rax
    sub eax, [rbx + PLANE.pred]
    mov [rbx + PLANE.pred], rdx
    call magnitude
    mov r12d, eax                   ; bits
    mov r13d, ecx                   ; category
    mov edi, [rbx + PLANE.table]
    mov eax, ecx
    call symbol
    cmp qword [gathering], 0
    jne .ac
    mov eax, r12d
    mov ecx, r13d
    call put_bits
.ac:
    mov r12d, 1                     ; k
    xor r13d, r13d                  ; zeros
.coefficient:
    lea rdx, [natural]
    movzx edx, byte [rdx + r12]
    movsx eax, word [r14 + rdx * 2]
    test eax, eax
    jnz .nonzero
    inc r13d
    jmp .next
.nonzero:
    push rax
    sub rsp, 8
.long_run:
    cmp r13d, 16
    jb .short_run
    mov edi, [rbx + PLANE.table]
    add edi, 2
    mov eax, 0xf0
    call symbol
    sub r13d, 16
    jmp .long_run
.short_run:
    add rsp, 8
    pop rax
    call magnitude
    push rax
    push rcx
    mov eax, r13d
    shl eax, 4
    or eax, ecx
    mov edi, [rbx + PLANE.table]
    add edi, 2
    call symbol
    pop rcx
    pop rax
    cmp qword [gathering], 0
    jne .counted
    call put_bits
.counted:
    xor r13d, r13d
.next:
    inc r12d
    cmp r12d, 64
    jb .coefficient
    test r13d, r13d
    jz .out
    mov edi, [rbx + PLANE.table]
    add edi, 2
    xor eax, eax                    ; end of block
    call symbol
.out:
    pop r14
    pop r13
    pop r12
    ret

; code_scan(): every MCU, the components interleaved
code_scan:
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    mov qword [planes + PLANE.pred], 0
    mov qword [planes + PLANE_size + PLANE.pred], 0
    mov qword [planes + 2 * PLANE_size + PLANE.pred], 0
    xor r14d, r14d                  ; MCU row
.row:
    xor r15d, r15d                  ; column
.mcu:
    xor r12d, r12d                  ; plane
.plane:
    imul rbx, r12, PLANE_size
    lea rax, [planes]
    add rbx, rax
    xor r13d, r13d                  ; block of the MCU
.block:
    mov rax, r13
    xor edx, edx
    div qword [rbx + PLANE.h]       ; rax = down, rdx = across
    mov rsi, r14
    imul rsi, [rbx + PLANE.h]
    add rsi, rax
    imul rsi, [rbx + PLANE.bx]
    mov rax, r15
    imul rax, [rbx + PLANE.h]
    add rsi, rax
    add rsi, rdx
    shl rsi, 7
    add rsi, [rbx + PLANE.coef]
    call code_block
    inc r13
    mov rax, [rbx + PLANE.h]
    imul rax, rax
    cmp r13, rax
    jb .block
    inc r12
    cmp r12, [nplanes]
    jb .plane
    inc r15
    cmp r15, [mcus_x]
    jb .mcu
    inc r14
    cmp r14, [mcus_y]
    jb .row
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

; make_table(rdi = table): an optimal code of at most 16 bits from the counts
; (T.81 K.2, as jpeg_gen_optimal_table does it)
make_table:
    push rbx
    push rbp
    push r12
    mov r12, rdi
    imul rbx, rdi, 257 * 4
    lea rax, [freq]
    add rbx, rax                    ; its counts
    lea rsi, [tree_freq]
    lea rdi, [others]
    xor ecx, ecx
.init:
    mov eax, [rbx + rcx * 4]
    mov [rsi + rcx * 8], rax
    mov word [rdi + rcx * 2], -1
    lea rax, [code_size]
    mov byte [rax + rcx], 0
    inc ecx
    cmp ecx, 256
    jb .init
    mov qword [rsi + 256 * 8], 1    ; so that no code is all ones
    mov word [rdi + 256 * 2], -1
    lea rax, [code_size]
    mov byte [rax + 256], 0
.merge:
    ; the two rarest, the higher symbol winning ties
    mov r8d, -1                     ; c1
    mov r9, 0x7fffffffffffffff
    xor ecx, ecx
.first:
    mov rax, [rsi + rcx * 8]
    test rax, rax
    jz .first_next
    cmp rax, r9
    ja .first_next
    mov r9, rax
    mov r8d, ecx
.first_next:
    inc ecx
    cmp ecx, 257
    jb .first
    mov r10d, -1                    ; c2
    mov r9, 0x7fffffffffffffff
    xor ecx, ecx
.second:
    mov rax, [rsi + rcx * 8]
    test rax, rax
    jz .second_next
    cmp ecx, r8d
    je .second_next
    cmp rax, r9
    ja .second_next
    mov r9, rax
    mov r10d, ecx
.second_next:
    inc ecx
    cmp ecx, 257
    jb .second
    cmp r10d, -1
    je .merged
    mov rax, [rsi + r10 * 8]
    add [rsi + r8 * 8], rax
    mov qword [rsi + r10 * 8], 0
    ; every symbol under either gets a bit longer, and c2's join c1's
    lea rbp, [code_size]
    mov ecx, r8d
.grow1:
    inc byte [rbp + rcx]
    movsx eax, word [rdi + rcx * 2]
    cmp eax, -1
    je .joined
    mov ecx, eax
    jmp .grow1
.joined:
    mov [rdi + rcx * 2], r10w
    mov ecx, r10d
.grow2:
    inc byte [rbp + rcx]
    movsx eax, word [rdi + rcx * 2]
    cmp eax, -1
    je .merge
    mov ecx, eax
    jmp .grow2
.merged:
    imul rbx, r12, 33
    lea rax, [code_counts]
    add rbx, rax                    ; counts by length
    xor eax, eax
    mov [rbx], rax
    mov [rbx + 8], rax
    mov [rbx + 16], rax
    mov [rbx + 24], rax
    mov [rbx + 32], al
    lea rbp, [code_size]
    xor ecx, ecx
.lengths:
    movzx eax, byte [rbp + rcx]
    test eax, eax
    jz .length_next
    cmp eax, 32
    ja m_fail
    inc byte [rbx + rax]
.length_next:
    inc ecx
    cmp ecx, 257
    jb .lengths
    ; shorten what is longer than 16 bits
    mov ecx, 32
.limit:
.again:
    cmp byte [rbx + rcx], 0
    je .shorter
    lea edx, [rcx - 2]
.find:
    cmp byte [rbx + rdx], 0
    jne .move
    dec edx
    jmp .find
.move:
    sub byte [rbx + rcx], 2
    inc byte [rbx + rcx - 1]
    add byte [rbx + rdx + 1], 2
    dec byte [rbx + rdx]
    jmp .again
.shorter:
    dec ecx
    cmp ecx, 16
    ja .limit
    ; the reserved symbol's code goes from the longest
.last:
    cmp byte [rbx + rcx], 0
    jne .drop
    dec ecx
    jmp .last
.drop:
    dec byte [rbx + rcx]
    ; symbols by code length, then value
    imul rdi, r12, 256
    lea rax, [symbols]
    add rdi, rax
    xor r8d, r8d                    ; how many
    mov edx, 1
.by_length:
    xor ecx, ecx
.by_symbol:
    cmp [rbp + rcx], dl
    jne .not_this
    mov [rdi + r8], cl
    inc r8d
.not_this:
    inc ecx
    cmp ecx, 256
    jb .by_symbol
    inc edx
    cmp edx, 32
    jbe .by_length
    lea rax, [nsymbols]
    mov [rax + r12 * 8], r8

    ; canonical codes over the adjusted lengths
    imul rsi, r12, 257
    xor r9d, r9d                    ; symbol index
    xor r10d, r10d                  ; code
    mov edx, 1                      ; length
.assign_length:
    movzx r11d, byte [rbx + rdx]
.assign:
    test r11d, r11d
    jz .assigned
    movzx eax, byte [rdi + r9]
    add rax, rsi
    lea rcx, [code_len]
    mov [rcx + rax], dl
    lea rcx, [codes]
    mov [rcx + rax * 2], r10w
    inc r9d
    inc r10d
    dec r11d
    jmp .assign
.assigned:
    add r10d, r10d
    inc edx
    cmp edx, 16
    jbe .assign_length
    pop r12
    pop rbp
    pop rbx
    ret

; marker(edi = the second byte, esi = bytes of data)
marker:
    push rsi
    push rdi
    mov edi, 0xff
    call out_byte
    pop rdi
    call out_byte
    pop rdi
    add edi, 2
    jmp out_be16

; write_dht(edi = table): class << 4 | id and the code
write_dht:
    push rbx
    push r12
    mov r12, rdi
    mov edi, 0xc4
    lea rax, [nsymbols]
    mov rsi, [rax + r12 * 8]
    add esi, 17
    call marker
    mov rdi, r12                    ; 0 1 2 3 -> 00 01 10 11
    mov eax, edi
    and eax, 1
    shr edi, 1
    shl edi, 4
    or edi, eax
    call out_byte
    imul rbx, r12, 33
    lea rax, [code_counts]
    add rbx, rax
    lea rdi, [rbx + 1]
    mov esi, 16
    call out_put
    imul rdi, r12, 256
    lea rax, [symbols]
    add rdi, rax
    lea rax, [nsymbols]
    mov rsi, [rax + r12 * 8]
    call out_put
    pop r12
    pop rbx
    ret

; jpeg_encode(quality)
FUNC jpeg_encode
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    sub rsp, 8
    mov r15, rdi                    ; quality
    mov rax, [pic + PIC.width]
    mov [width], rax
    mov rdx, [pic + PIC.height]
    mov [height], rdx
    cmp rax, 65535
    ja m_fail
    cmp rdx, 65535
    ja m_fail

    mov qword [nplanes], 3
    mov r12d, 2                     ; luma samples two ways per chroma one
    cmp qword [pic + PIC.gray], 0
    je .sampled
    mov qword [nplanes], 1
    mov r12d, 1
.sampled:
    lea r13, [r12 * 8]              ; MCU size
    mov rax, [width]
    add rax, r13
    dec rax
    xor edx, edx
    div r13
    mov [mcus_x], rax
    mov rax, [height]
    add rax, r13
    dec rax
    xor edx, edx
    div r13
    mov [mcus_y], rax
    xor ebx, ebx                    ; plane
.plane:
    imul r13, rbx, PLANE_size
    lea rax, [planes]
    add r13, rax
    mov eax, 1
    test ebx, ebx
    cmovz rax, r12
    mov [r13 + PLANE.h], rax
    mov rdx, [mcus_x]
    imul rdx, rax
    mov [r13 + PLANE.bx], rdx
    mov rcx, [mcus_y]
    imul rcx, rax
    mov [r13 + PLANE.by], rcx
    shl rdx, 3
    mov [r13 + PLANE.stride], rdx
    mov rdi, rcx
    shl rdi, 3
    imul rdi, rdx
    add rdi, 16
    call m_alloc
    mov [r13 + PLANE.samples], rax
    xor eax, eax
    test ebx, ebx
    setnz al
    mov [r13 + PLANE.table], rax
    inc ebx
    cmp rbx, [nplanes]
    jb .plane

    lea rdi, [std_luma]
    lea rsi, [quant]
    mov rdx, r15
    call make_quant
    lea rdi, [std_chroma]
    lea rsi, [quant + 128]
    mov rdx, r15
    call make_quant
    call make_planes
    call transform

    ; count the symbols, then make the codes
    lea rdi, [freq]
    xor eax, eax
    mov ecx, 257 * 4
    rep stosd
    mov qword [gathering], 1
    call code_scan
    xor ebx, ebx
.tables:
    ; gray pictures have no chroma tables
    cmp qword [nplanes], 1
    jne .make
    test ebx, 1
    jnz .made
.make:
    mov rdi, rbx
    call make_table
.made:
    inc ebx
    cmp ebx, 4
    jb .tables

    lea rdi, [jfif]
    mov esi, jfif_len
    call out_put
    mov rsi, [pic + PIC.exif_len]
    cmp qword [pic + PIC.exif], 0
    je .no_exif
    cmp rsi, 65527
    ja .no_exif
    add esi, 6
    mov edi, 0xe1
    call marker
    lea rdi, [exif_id]
    mov esi, 6
    call out_put
    mov rdi, [pic + PIC.exif]
    mov rsi, [pic + PIC.exif_len]
    call out_put
.no_exif:
    ; the profile, in as many segments as it takes
    cmp qword [pic + PIC.icc], 0
    je .no_icc
    mov rax, [pic + PIC.icc_len]
    add rax, 65519 - 1
    xor edx, edx
    mov ecx, 65519
    div rcx
    cmp rax, 255
    ja .no_icc
    mov r12, rax                    ; segments
    mov r13, [pic + PIC.icc]
    mov r14, [pic + PIC.icc_len]
    mov ebx, 1
.segment:
    mov ebp, 65519
    cmp r14, rbp
    cmovb rbp, r14
    lea esi, [rbp + 14]
    mov edi, 0xe2
    call marker
    lea rdi, [icc_id]
    mov esi, 12
    call out_put
    mov edi, ebx
    call out_byte
    mov edi, r12d
    call out_byte
    mov rdi, r13
    mov rsi, rbp
    call out_put
    add r13, rbp
    sub r14, rbp
    inc ebx
    cmp rbx, r12
    jbe .segment
.no_icc:
    xor ebx, ebx                    ; quantization table
.dqt:
    mov edi, 0xdb
    mov esi, 65
    call marker
    mov edi, ebx
    call out_byte
    xor r12d, r12d
.entry:
    lea rax, [natural]
    movzx eax, byte [rax + r12]
    mov rdx, rbx
    shl rdx, 6
    add rdx, rax
    lea rax, [quant]
    movzx edi, byte [rax + rdx * 2]
    call out_byte
    inc r12d
    cmp r12d, 64
    jb .entry
    inc ebx
    cmp qword [nplanes], 1
    je .frame
    cmp ebx, 2
    jb .dqt
.frame:
    mov rsi, [nplanes]
    lea rsi, [rsi + rsi * 2 + 6]
    mov edi, 0xc0
    call marker
    mov edi, 8
    call out_byte
    mov rdi, [height]
    call out_be16
    mov rdi, [width]
    call out_be16
    mov rdi, [nplanes]
    call out_byte
    xor ebx, ebx
.component:
    lea edi, [rbx + 1]
    call out_byte
    mov edi, 0x11
    test ebx, ebx
    jnz .factors
    cmp qword [nplanes], 1
    je .factors
    mov edi, 0x22
.factors:
    call out_byte
    xor edi, edi
    test ebx, ebx
    setnz dil
    call out_byte
    inc ebx
    cmp rbx, [nplanes]
    jb .component
    ; DC then AC, for each table in use
    xor edi, edi
    call write_dht
    mov edi, 2
    call write_dht
    cmp qword [nplanes], 1
    je .scan
    mov edi, 1
    call write_dht
    mov edi, 3
    call write_dht
.scan:
    mov rsi, [nplanes]
    lea rsi, [rsi + rsi + 4]
    mov edi, 0xda
    call marker
    mov rdi, [nplanes]
    call out_byte
    xor ebx, ebx
.scan_component:
    lea edi, [rbx + 1]
    call out_byte
    xor edi, edi
    test ebx, ebx
    jz .selected
    mov edi, 0x11
.selected:
    call out_byte
    inc ebx
    cmp rbx, [nplanes]
    jb .scan_component
    xor edi, edi
    call out_byte                   ; Ss
    mov edi, 63
    call out_byte
    xor edi, edi
    call out_byte
    mov qword [gathering], 0
    mov qword [bit_buf], 0
    mov qword [bit_count], 0
    call code_scan
    ; pad the last byte with ones
    mov eax, 0x7f
    mov ecx, 7
    call put_bits
    mov edi, 0xff
    call out_byte
    mov edi, 0xd9
    call out_byte
    add rsp, 8
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret
