; PNG (ISO 15948): every colour type, depth, filter and interlace, to and from
; the 8-bit RGBA of a PIC. Animation (APNG) is not read: the still picture is,
; as libvips does.

%include "macros.inc"
%include "media.inc"

extern m_fail, m_alloc, m_mark, m_release
extern out_put, out_byte, out_be32, out_pos, out_addr
extern zlib_inflate, zlib_deflate, crc32_update
extern pic, pic_alloc, quantize

%define ICC_MAX (4 << 20)

section .rodata align=8
signature: db 0x89, "PNG", 13, 10, 26, 10
; channels by colour type
channels_of: db 1, 0, 3, 1, 2, 0, 4
; Adam7: x start, y start, x step, y step
adam7:  db 0, 0, 8, 8,  4, 0, 8, 8,  0, 4, 4, 8,  2, 0, 4, 4
        db 0, 2, 2, 4,  1, 0, 2, 2,  0, 1, 1, 2
whole:  db 0, 0, 1, 1
icc_name: db "icc", 0, 0

section .bss align=16
width:     resq 1
height:    resq 1
bit_depth: resq 1
color:     resq 1
interlace: resq 1
channels:  resq 1
idat:      resq 1
idat_len:  resq 1
palette:   resd 256                     ; RGBA
pal_count: resq 1
key:       resw 3                       ; the transparent colour of tRNS
has_key:   resq 1
raw:       resq 1
raw_len:   resq 1
; a pass
pass_w:    resq 1
pass_h:    resq 1
x0:        resq 1
y0:        resq 1
step_x:    resq 1
step_y:    resq 1
row_bytes: resq 1
bpp:       resq 1                       ; bytes per whole pixel, at least 1
; the encoder's
out_type:  resq 1
chunk_at:  resq 1
index_map: resq 1
enc_palette: resd 256
enc_colors: resq 1
filtered:  resq 1
row_now:   resq 1
row_prior: resq 1
trial:     resq 5
score:     resq 5

section .text

; -------------------------------------------------------------- decoding ---

; row_size(rax = pixels) -> rax = bytes of such a row
row_size:
    imul rax, [channels]
    imul rax, [bit_depth]
    add rax, 7
    shr rax, 3
    ret

; pass_setup(rsi = x0, y0, dx, dy bytes) -> pass_w, pass_h
pass_setup:
    movzx eax, byte [rsi]
    mov [x0], rax
    movzx eax, byte [rsi + 1]
    mov [y0], rax
    movzx ecx, byte [rsi + 2]
    mov [step_x], rcx
    movzx eax, byte [rsi + 3]
    mov [step_y], rax
    ; w = (width - x0 + dx - 1) / dx
    mov rax, [width]
    sub rax, [x0]
    add rax, rcx
    dec rax
    xor edx, edx
    div rcx
    mov [pass_w], rax
    mov rax, [height]
    sub rax, [y0]
    add rax, [step_y]
    dec rax
    xor edx, edx
    div qword [step_y]
    mov [pass_h], rax
    mov rax, [pass_w]
    call row_size
    mov [row_bytes], rax
    ret

; unfilter(rsi = filter byte of a row, rdi = the row above or 0)
; in place, over row_bytes bytes after the filter byte
unfilter:
    movzx eax, byte [rsi]
    inc rsi
    mov rcx, [row_bytes]
    mov r8, [bpp]
    xor edx, edx                    ; index
    cmp eax, 1
    je .sub
    cmp eax, 2
    je .up
    cmp eax, 3
    je .average
    cmp eax, 4
    je .paeth
    test eax, eax
    jnz m_fail
    ret
.sub:
    mov rdx, r8
.sub_next:
    cmp rdx, rcx
    jae .done
    mov r9, rdx
    sub r9, r8
    mov al, [rsi + r9]
    add [rsi + rdx], al
    inc rdx
    jmp .sub_next
.up:
    test rdi, rdi
    jz .done
.up_next:
    mov al, [rdi + rdx]
    add [rsi + rdx], al
    inc rdx
    cmp rdx, rcx
    jb .up_next
    ret
.average:
    xor eax, eax
    cmp rdx, r8
    jb .average_left_done
    mov r9, rdx
    sub r9, r8
    movzx eax, byte [rsi + r9]
.average_left_done:
    test rdi, rdi
    jz .average_up_done
    movzx r10d, byte [rdi + rdx]
    add eax, r10d
.average_up_done:
    shr eax, 1
    add [rsi + rdx], al
    inc rdx
    cmp rdx, rcx
    jb .average
    ret
.paeth:
    xor r9d, r9d                    ; a: left
    xor r10d, r10d                  ; b: above
    xor r11d, r11d                  ; c: above left
    test rdi, rdi
    jz .above_done
    movzx r10d, byte [rdi + rdx]
.above_done:
    cmp rdx, r8
    jb .left_done
    mov rax, rdx
    sub rax, r8
    movzx r9d, byte [rsi + rax]
    test rdi, rdi
    jz .left_done
    movzx r11d, byte [rdi + rax]
.left_done:
    call paeth
    add [rsi + rdx], al
    inc rdx
    cmp rdx, rcx
    jb .paeth
.done:
    ret

; paeth(r9d = a, r10d = b, r11d = c) -> eax = the predictor
paeth:
    push rbx
    push rbp
    ; pa = |b - c|, pb = |a - c|, pc = |a + b - 2c|
    mov eax, r10d
    sub eax, r11d
    mov ebx, eax
    neg eax
    cmovs eax, ebx                  ; pa
    mov ebp, r9d
    sub ebp, r11d
    add ebx, ebp                    ; a + b - 2c
    push rax
    mov eax, ebp
    neg ebp
    cmovs ebp, eax                  ; pb
    mov eax, ebx
    neg ebx
    cmovs ebx, eax                  ; pc
    pop rax
    cmp eax, ebp
    ja .not_a
    cmp eax, ebx
    ja .not_a
    mov eax, r9d
    jmp .out
.not_a:
    cmp ebp, ebx
    ja .c
    mov eax, r10d
    jmp .out
.c:
    mov eax, r11d
.out:
    pop rbp
    pop rbx
    ret

; sample(rsi = row, rcx = sample index) -> eax, at its full depth
sample:
    mov rax, [bit_depth]
    cmp eax, 8
    je .eight
    cmp eax, 16
    je .sixteen
    ; sub-byte: the leftmost pixel in the high bits
    mov rdx, rcx
    imul rdx, rax                   ; the bit
    mov r8, rdx
    shr r8, 3
    movzx r8d, byte [rsi + r8]
    and edx, 7
    add edx, eax
    mov ecx, 8
    sub ecx, edx
    shr r8d, cl
    mov ecx, eax
    mov eax, 1
    shl eax, cl
    dec eax
    and eax, r8d
    ret
.eight:
    movzx eax, byte [rsi + rcx]
    ret
.sixteen:
    movzx eax, word [rsi + rcx * 2]
    rol ax, 8
    ret

; scale(eax = sample) -> eax = its 8 bits
scale:
    mov rdx, [bit_depth]
    cmp edx, 8
    je .out
    cmp edx, 16
    jne .low
    shr eax, 8
.out:
    ret
.low:
    cmp edx, 1
    jne .not1
    imul eax, eax, 255
    ret
.not1:
    cmp edx, 2
    jne .not2
    imul eax, eax, 85
    ret
.not2:
    imul eax, eax, 17
    ret

; expand(rsi = unfiltered row, rdi = first pixel of it in the picture)
; writes pass_w pixels, dx apart
expand:
    push rbx
    push rbp
    push r12
    mov rbp, [step_x]
    shl rbp, 2                      ; bytes between pixels
    xor ebx, ebx                    ; x
    ; the usual depth goes directly
    cmp qword [bit_depth], 8
    jne .general
    cmp qword [color], 6
    je .rgba8
    cmp qword [color], 2
    jne .general
    cmp qword [has_key], 0
    jne .general
.rgb8:
    cmp rbx, [pass_w]
    jae .out
    movzx eax, word [rsi]
    movzx edx, byte [rsi + 2]
    shl edx, 16
    or eax, edx
    or eax, 0xff000000
    mov [rdi], eax
    add rsi, 3
    add rdi, rbp
    inc rbx
    jmp .rgb8
.rgba8:
    cmp rbx, [pass_w]
    jae .out
    mov eax, [rsi]
    mov [rdi], eax
    add rsi, 4
    add rdi, rbp
    inc rbx
    jmp .rgba8

.general:
    cmp rbx, [pass_w]
    jae .out
    mov rax, [color]
    cmp eax, 3
    je .indexed
    cmp eax, 0
    je .gray
    cmp eax, 4
    je .gray_alpha
    ; colour, with or without alpha
    mov rcx, rbx
    imul rcx, [channels]
    mov r12, rcx
    call sample
    mov r9d, eax                    ; r
    lea rcx, [r12 + 1]
    call sample
    mov r10d, eax                   ; g
    lea rcx, [r12 + 2]
    call sample
    mov r11d, eax                   ; b
    mov r8d, 255
    cmp qword [color], 6
    jne .keyed
    lea rcx, [r12 + 3]
    push r9
    push r10
    push r11
    call sample
    call scale
    mov r8d, eax
    pop r11
    pop r10
    pop r9
    jmp .colour
.keyed:
    cmp qword [has_key], 0
    je .colour
    cmp r9w, [key]
    jne .colour
    cmp r10w, [key + 2]
    jne .colour
    cmp r11w, [key + 4]
    jne .colour
    xor r8d, r8d
.colour:
    mov eax, r9d
    call scale
    mov [rdi], al
    mov eax, r10d
    call scale
    mov [rdi + 1], al
    mov eax, r11d
    call scale
    mov [rdi + 2], al
    mov [rdi + 3], r8b
    jmp .next
.gray:
    mov rcx, rbx
    call sample
    mov r9d, 255
    cmp qword [has_key], 0
    je .gray_put
    cmp ax, [key]
    jne .gray_put
    xor r9d, r9d
.gray_put:
    call scale
    imul eax, eax, 0x010101
    shl r9d, 24
    or eax, r9d
    mov [rdi], eax
    jmp .next
.gray_alpha:
    lea rcx, [rbx + rbx]
    call sample
    call scale
    mov r9d, eax
    lea rcx, [rbx + rbx + 1]
    call sample
    call scale
    shl eax, 24
    imul r9d, r9d, 0x010101
    or eax, r9d
    mov [rdi], eax
    jmp .next
.indexed:
    mov rcx, rbx
    call sample
    cmp rax, [pal_count]
    jae m_fail
    lea rdx, [palette]
    mov eax, [rdx + rax * 4]
    mov [rdi], eax
.next:
    add rdi, rbp
    inc rbx
    jmp .general
.out:
    pop r12
    pop rbp
    pop rbx
    ret

; png_decode(in, len): fills pic
FUNC png_decode
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    sub rsp, 8
    mov r12, rdi                    ; input
    mov r13, rsi                    ; length
    cmp r13, 8 + 25
    jb m_fail
    mov rax, [signature]
    cmp [r12], rax
    jne m_fail
    mov rdi, r13
    call m_alloc
    mov [idat], rax
    mov qword [idat_len], 0
    mov qword [pal_count], 0
    mov qword [has_key], 0
    mov qword [width], 0
    mov r14d, 8                     ; offset

.chunk:
    mov rax, r13
    sub rax, r14
    cmp rax, 12
    jb m_fail                       ; no IEND
    mov r15d, [r12 + r14]
    bswap r15d                      ; data length
    sub rax, 12
    cmp r15, rax
    ja m_fail
    mov ebp, [r12 + r14 + 4]        ; type
    lea rbx, [r12 + r14 + 8]        ; data
    xor edi, edi
    lea rsi, [rbx - 4]
    lea rdx, [r15 + 4]
    call crc32_update
    mov ecx, [rbx + r15]
    bswap ecx
    lea r14, [r14 + r15 + 12]
    cmp eax, ecx
    je .known
    test ebp, 0x20                  ; a damaged ancillary chunk is passed over
    jz m_fail
    jmp .chunk
.known:
    cmp qword [width], 0
    jne .has_header
    cmp ebp, 'IHDR'
    jne m_fail
    cmp r15, 13
    jne m_fail
    mov eax, [rbx]
    bswap eax
    mov [width], rax
    test rax, rax
    jz m_fail
    mov eax, [rbx + 4]
    bswap eax
    mov [height], rax
    test rax, rax
    jz m_fail
    cmp qword [width], MEDIA_SIDE_MAX
    ja m_fail
    cmp qword [height], MEDIA_SIDE_MAX
    ja m_fail
    movzx eax, byte [rbx + 8]
    mov [bit_depth], rax
    movzx ecx, byte [rbx + 9]
    mov [color], rcx
    cmp word [rbx + 10], 0          ; compression and filter method
    jne m_fail
    movzx edx, byte [rbx + 12]
    cmp edx, 1
    ja m_fail
    mov [interlace], rdx
    cmp ecx, 6
    ja m_fail
    lea rdx, [channels_of]
    movzx edx, byte [rdx + rcx]
    test edx, edx
    jz m_fail
    mov [channels], rdx
    ; the depths each type allows, as a mask of 1 << depth
    mov edx, (1 << 8) | (1 << 16)
    cmp ecx, 0
    jne .not_gray_type
    mov edx, (1 << 1) | (1 << 2) | (1 << 4) | (1 << 8) | (1 << 16)
.not_gray_type:
    cmp ecx, 3
    jne .not_indexed_type
    mov edx, (1 << 1) | (1 << 2) | (1 << 4) | (1 << 8)
.not_indexed_type:
    cmp eax, 16
    ja m_fail
    bt edx, eax
    jnc m_fail
    jmp .chunk
.has_header:
    cmp ebp, 'IEND'
    je .end
    cmp ebp, 'IDAT'
    je .idat
    cmp ebp, 'PLTE'
    je .plte
    cmp ebp, 'tRNS'
    je .trns
    cmp ebp, 'iCCP'
    je .iccp
    cmp ebp, 'eXIf'
    je .exif
    test ebp, 0x20
    jz m_fail                       ; an unknown critical chunk
    jmp .chunk
.idat:
    mov rdi, [idat]
    add rdi, [idat_len]
    mov rsi, rbx
    mov rcx, r15
    rep movsb
    add [idat_len], r15
    jmp .chunk
.plte:
    mov rax, r15
    xor edx, edx
    mov ecx, 3
    div rcx
    test edx, edx
    jnz m_fail
    test rax, rax
    jz m_fail
    cmp rax, 256
    ja m_fail
    mov [pal_count], rax
    xor ecx, ecx
    lea rdi, [palette]
.entry:
    movzx edx, word [rbx]
    movzx esi, byte [rbx + 2]
    shl esi, 16
    or edx, esi
    or edx, 0xff000000
    mov [rdi + rcx * 4], edx
    add rbx, 3
    inc rcx
    cmp rcx, rax
    jb .entry
    jmp .chunk
.trns:
    mov rax, [color]
    cmp eax, 3
    je .trns_palette
    cmp eax, 0
    je .trns_gray
    cmp eax, 2
    jne .chunk                      ; meaningless beside an alpha channel
    cmp r15, 6
    jne m_fail
    mov ax, [rbx]
    rol ax, 8
    mov [key], ax
    mov ax, [rbx + 2]
    rol ax, 8
    mov [key + 2], ax
    mov ax, [rbx + 4]
    rol ax, 8
    mov [key + 4], ax
    mov qword [has_key], 1
    jmp .chunk
.trns_gray:
    cmp r15, 2
    jne m_fail
    mov ax, [rbx]
    rol ax, 8
    mov [key], ax
    mov qword [has_key], 1
    jmp .chunk
.trns_palette:
    cmp r15, [pal_count]
    ja m_fail
    lea rdi, [palette]
    xor ecx, ecx
.alpha:
    cmp rcx, r15
    jae .chunk
    mov al, [rbx + rcx]
    mov [rdi + rcx * 4 + 3], al
    inc rcx
    jmp .alpha
.iccp:
    ; a name, a zero, a method byte, the compressed profile
    xor ecx, ecx
.name:
    cmp rcx, r15
    jae .chunk
    cmp byte [rbx + rcx], 0
    je .named
    inc rcx
    cmp rcx, 80
    jb .name
    jmp .chunk
.named:
    lea rax, [rcx + 2]
    cmp rax, r15
    jae .chunk
    cmp byte [rbx + rcx + 1], 0
    jne .chunk
    add rbx, rax
    sub r15, rax
    mov edi, ICC_MAX
    call m_alloc
    mov rdi, rbx
    mov rsi, r15
    mov rbx, rax
    mov rdx, rax
    mov ecx, ICC_MAX
    call zlib_inflate
    mov [pic + PIC.icc], rbx
    mov [pic + PIC.icc_len], rax
    jmp .chunk
.exif:
    mov [pic + PIC.exif], rbx
    mov [pic + PIC.exif_len], r15
    jmp .chunk

.end:
    cmp qword [idat_len], 0
    je m_fail
    cmp qword [color], 3
    jne .sized
    cmp qword [pal_count], 0
    je m_fail
.sized:
    mov rdi, [width]
    mov rsi, [height]
    mov edx, 1
    call pic_alloc
    ; bytes per pixel for the filters
    mov rax, [channels]
    imul rax, [bit_depth]
    shr rax, 3
    mov ecx, 1
    test rax, rax
    cmovz rax, rcx
    mov [bpp], rax

    ; how much the data has to inflate to
    xor ebx, ebx                    ; bytes
    cmp qword [interlace], 0
    jne .size_passes
    lea rsi, [whole]
    call pass_setup
    mov rbx, [row_bytes]
    inc rbx
    imul rbx, [pass_h]
    jmp .inflate
.size_passes:
    xor r15d, r15d
.size_pass:
    lea rsi, [adam7]
    lea rsi, [rsi + r15 * 4]
    call pass_setup
    cmp qword [pass_w], 0
    je .size_next
    mov rax, [row_bytes]
    inc rax
    imul rax, [pass_h]
    add rbx, rax
.size_next:
    inc r15d
    cmp r15d, 7
    jb .size_pass
.inflate:
    mov [raw_len], rbx
    mov rdi, rbx
    call m_alloc
    mov [raw], rax
    mov rdi, [idat]
    mov rsi, [idat_len]
    mov rdx, rax
    mov rcx, rbx
    call zlib_inflate
    cmp rax, rbx
    jne m_fail

    mov r14, [raw]                  ; the next row
    xor r15d, r15d                  ; pass
.pass:
    cmp qword [interlace], 0
    jne .interlaced
    lea rsi, [whole]
    jmp .setup
.interlaced:
    lea rsi, [adam7]
    lea rsi, [rsi + r15 * 4]
.setup:
    call pass_setup
    cmp qword [pass_w], 0
    je .pass_done
    xor ebp, ebp                    ; row
    xor r12d, r12d                  ; the row above
.row:
    cmp rbp, [pass_h]
    jae .pass_done
    mov rsi, r14
    mov rdi, r12
    call unfilter
    lea rsi, [r14 + 1]
    mov r12, rsi
    ; where the row's first pixel goes
    mov rax, rbp
    imul rax, [step_y]
    add rax, [y0]
    imul rax, [width]
    add rax, [x0]
    mov rdi, [pic + PIC.pixels]
    lea rdi, [rdi + rax * 4]
    call expand
    mov rax, [row_bytes]
    lea r14, [r14 + rax + 1]
    inc rbp
    jmp .row
.pass_done:
    cmp qword [interlace], 0
    je .decoded
    inc r15d
    cmp r15d, 7
    jb .pass
.decoded:
    add rsp, 8
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

; -------------------------------------------------------------- encoding ---

; chunk_begin(edi = type as the bytes read): a length to be filled in
chunk_begin:
    push rdi
    mov rax, [out_pos]
    mov [chunk_at], rax
    xor edi, edi
    call out_be32
    mov rdi, rsp
    mov esi, 4
    call out_put
    pop rdi
    ret

; chunk_end(): fill in the length, append the CRC
chunk_end:
    mov rdi, [chunk_at]
    call out_addr
    mov rcx, [out_pos]
    sub rcx, [chunk_at]
    sub rcx, 8                      ; the data
    mov edx, ecx
    bswap edx
    mov [rax], edx
    lea rsi, [rax + 4]
    lea rdx, [rcx + 4]
    xor edi, edi
    call crc32_update
    mov edi, eax
    jmp out_be32

; rows_put(rsi = RGBA pixels, rdi = destination, rcx = pixels) by out_type
pack_row:
    mov rax, [out_type]
    cmp eax, 6
    je .rgba
    cmp eax, 2
    je .rgb
    cmp eax, 4
    je .gray_alpha
.gray:
    mov al, [rsi]
    mov [rdi], al
    add rsi, 4
    inc rdi
    dec rcx
    jnz .gray
    ret
.gray_alpha:
    mov al, [rsi]
    mov ah, [rsi + 3]
    mov [rdi], ax
    add rsi, 4
    add rdi, 2
    dec rcx
    jnz .gray_alpha
    ret
.rgb:
    mov eax, [rsi]
    mov [rdi], ax
    shr eax, 16
    mov [rdi + 2], al
    add rsi, 4
    add rdi, 3
    dec rcx
    jnz .rgb
    ret
.rgba:
    rep movsd
    ret

; apply_filter(eax = type): row_now over row_prior into trial[eax], and its
; score (the sum of the bytes taken as signed magnitudes)
apply_filter:
    push rbx
    push rbp
    push r12
    lea rdx, [trial]
    mov rdi, [rdx + rax * 8]
    mov rbp, rax
    mov rsi, [row_now]
    mov r12, [row_prior]
    xor edx, edx                    ; index
    xor ebx, ebx                    ; score
.byte:
    xor r9d, r9d                    ; a
    xor r11d, r11d                  ; c
    movzx r10d, byte [r12 + rdx]    ; b
    mov rax, rdx
    sub rax, [bpp]
    js .left_done
    movzx r9d, byte [rsi + rax]
    movzx r11d, byte [r12 + rax]
.left_done:
    xor eax, eax
    cmp ebp, 1
    jne .not_sub
    mov eax, r9d
.not_sub:
    cmp ebp, 2
    jne .not_up
    mov eax, r10d
.not_up:
    cmp ebp, 3
    jne .not_average
    lea eax, [r9 + r10]
    shr eax, 1
.not_average:
    cmp ebp, 4
    jne .subtract
    call paeth
.subtract:
    mov ecx, eax
    movzx eax, byte [rsi + rdx]
    sub eax, ecx
    mov [rdi + rdx], al
    movsx eax, al
    mov ecx, eax
    neg eax
    cmovs eax, ecx
    add rbx, rax
    inc rdx
    cmp rdx, [row_bytes]
    jb .byte
    lea rdx, [score]
    mov [rdx + rbp * 8], rbx
    pop r12
    pop rbp
    pop rbx
    ret

; png_encode(quality): write pic. Quality 0 keeps every colour; anything else
; reduces to a palette of 16 to 256, as the original's library does.
FUNC png_encode
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    sub rsp, 8
    mov r12, rdi                    ; quality
    mov rax, [pic + PIC.width]
    mov [width], rax
    mov rax, [pic + PIC.height]
    mov [height], rax
    mov qword [bit_depth], 8
    mov qword [bpp], 1

    test r12, r12
    jz .truecolor
    mov rdi, [width]
    imul rdi, [height]
    call m_alloc
    mov [index_map], rax
    ; colours = 16 + quality * 240 / 100
    imul rax, r12, 240
    xor edx, edx
    mov ecx, 100
    div rcx
    lea rcx, [rax + 16]
    mov eax, 256
    cmp rcx, rax
    cmova rcx, rax
    mov rdi, [pic + PIC.pixels]
    mov rsi, [width]
    mov rdx, [height]
    lea r8, [enc_palette]
    mov r9, [index_map]
    call quantize
    mov [enc_colors], rax
    mov qword [out_type], 3
    mov rax, [width]
    mov [row_bytes], rax
    jmp .header
.truecolor:
    xor eax, eax                    ; gray 0, +alpha 4; colour 2, +alpha 6
    cmp qword [pic + PIC.gray], 1
    je .gray_type
    mov eax, 2
.gray_type:
    cmp qword [pic + PIC.alpha], 0
    je .typed
    add eax, 4
    cmp eax, 6
    jbe .typed
    mov eax, 6
.typed:
    mov [out_type], rax
    lea rdx, [channels_of]
    movzx eax, byte [rdx + rax]
    mov [bpp], rax
    imul rax, [width]
    mov [row_bytes], rax

.header:
    lea rdi, [signature]
    mov esi, 8
    call out_put
    mov edi, 'IHDR'
    call chunk_begin
    mov rdi, [width]
    call out_be32
    mov rdi, [height]
    call out_be32
    mov edi, 8
    call out_byte
    mov rdi, [out_type]
    call out_byte
    xor edi, edi
    call out_byte
    call out_byte
    call out_byte
    call chunk_end

    cmp qword [pic + PIC.icc], 0
    je .no_icc
    mov edi, 'iCCP'
    call chunk_begin
    lea rdi, [icc_name]
    mov esi, 5                      ; "icc", its end, and method 0
    call out_put
    mov rdi, [pic + PIC.icc]
    mov rsi, [pic + PIC.icc_len]
    call zlib_deflate
    call chunk_end
.no_icc:
    cmp qword [pic + PIC.exif], 0
    je .no_exif
    mov edi, 'eXIf'
    call chunk_begin
    mov rdi, [pic + PIC.exif]
    mov rsi, [pic + PIC.exif_len]
    call out_put
    call chunk_end
.no_exif:
    cmp qword [out_type], 3
    jne .data
    mov edi, 'PLTE'
    call chunk_begin
    xor ebx, ebx
    lea r13, [enc_palette]
.plte:
    lea rdi, [r13 + rbx * 4]
    mov esi, 3
    call out_put
    inc rbx
    cmp rbx, [enc_colors]
    jb .plte
    call chunk_end
    ; alphas up to the last that is not opaque
    mov rbx, [enc_colors]
.last_alpha:
    test rbx, rbx
    jz .data
    cmp byte [r13 + rbx * 4 - 1], 255
    jne .trns
    dec rbx
    jmp .last_alpha
.trns:
    mov edi, 'tRNS'
    call chunk_begin
    xor ebp, ebp
.trns_entry:
    movzx edi, byte [r13 + rbp * 4 + 3]
    call out_byte
    inc rbp
    cmp rbp, rbx
    jb .trns_entry
    call chunk_end

.data:
    ; the filtered rows
    mov rdi, [row_bytes]
    inc rdi
    imul rdi, [height]
    mov r15, rdi                    ; their size
    call m_alloc
    mov [filtered], rax
    mov r14, rax                    ; the next row
    mov rdi, [row_bytes]
    call m_alloc
    mov [row_now], rax
    mov rdi, [row_bytes]
    call m_alloc
    mov [row_prior], rax
    xor ebx, ebx
.trials:
    mov rdi, [row_bytes]
    call m_alloc
    lea rdx, [trial]
    mov [rdx + rbx * 8], rax
    inc ebx
    cmp ebx, 5
    jb .trials

    xor ebp, ebp                    ; row
.row:
    cmp rbp, [height]
    jae .compress
    cmp qword [out_type], 3
    jne .filtering
    ; palette indices go as they are
    mov byte [r14], 0
    lea rdi, [r14 + 1]
    mov rsi, rbp
    imul rsi, [width]
    add rsi, [index_map]
    mov rcx, [width]
    rep movsb
    jmp .row_done
.filtering:
    mov rsi, rbp
    imul rsi, [width]
    shl rsi, 2
    add rsi, [pic + PIC.pixels]
    mov rdi, [row_now]
    mov rcx, [width]
    call pack_row
    xor ebx, ebx
.try:
    mov eax, ebx
    call apply_filter
    inc ebx
    cmp ebx, 5
    jb .try
    lea rdx, [score]
    xor eax, eax                    ; the best
    mov ecx, 1
.best:
    mov r8, [rdx + rcx * 8]
    cmp r8, [rdx + rax * 8]
    cmovb eax, ecx
    inc ecx
    cmp ecx, 5
    jb .best
    mov [r14], al
    lea rdx, [trial]
    mov rsi, [rdx + rax * 8]
    lea rdi, [r14 + 1]
    mov rcx, [row_bytes]
    rep movsb
    ; this row is the next one's prior
    mov rax, [row_now]
    mov rdx, [row_prior]
    mov [row_prior], rax
    mov [row_now], rdx
.row_done:
    mov rax, [row_bytes]
    lea r14, [r14 + rax + 1]
    inc rbp
    jmp .row
.compress:
    mov edi, 'IDAT'
    call chunk_begin
    mov rdi, [filtered]
    mov rsi, r15
    call zlib_deflate
    call chunk_end
    mov edi, 'IEND'
    call chunk_begin
    call chunk_end
    add rsp, 8
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret
