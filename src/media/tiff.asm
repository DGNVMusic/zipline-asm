; TIFF 6.0: both byte orders, strips and tiles, chunky and planar, gray, RGB,
; palette and CMYK at 1 to 16 bits, stored uncompressed or with PackBits, LZW
; or Deflate. Pages of one size become frames; otherwise the first page is the
; picture. The encoder writes what round trips need.

%include "macros.inc"
%include "media.inc"

extern m_fail, m_alloc, m_mark, m_release
extern out_put, out_byte, out_le16, out_le32, out_pos, out_addr
extern zlib_inflate, zlib_deflate, lzw_decode, lzw_encode
extern pic, pic_alloc
extern jpeg_reset, jpeg_stream, jpeg_size, jpeg_render

%define MAX_PAGES 1024
%define LZW_TIFF  (8 | 0x100 | 0x200)

struc VAL                               ; a field's values
    .type  resd 1
    .count resd 1
    .at    resq 1                       ; offset in the file, 0: absent
endstruc

section .bss align=16
input:      resq 1
input_len:  resq 1
big:        resq 1                      ; 1: big-endian
pages:      resd MAX_PAGES
npages:     resq 1
; the page at hand
p_width:    resq 1
p_height:   resq 1
p_bps:      resq 1
p_compression: resq 1
p_photometric: resq 1
p_fill:     resq 1
p_spp:      resq 1
p_rows:     resq 1
p_planar:   resq 1
p_predictor: resq 1
p_tile_w:   resq 1
p_tile_h:   resq 1
p_orientation: resq 1
depths:     resb VAL_size
strip_at:   resb VAL_size
strip_len:  resb VAL_size
colormap:   resb VAL_size
tile_at:    resb VAL_size
tile_len:   resb VAL_size
extra:      resb VAL_size
format:     resb VAL_size
icc:        resb VAL_size
jtables:    resb VAL_size
fields_end:
; its layout
chunk_w:    resq 1
chunk_h:    resq 1
across:     resq 1
down:       resq 1
planes:     resq 1
spc:        resq 1                      ; samples per pixel in one chunk
row_bytes:  resq 1
samples:    resq 1                      ; width * height * spp words
chunk_buf:  resq 1
palette:    resd 256
exif_block: resb 32

section .rodata
type_sizes: db 0, 1, 1, 2, 4, 8, 1, 1, 2, 4, 8, 4, 8
; tag -> where it goes: a number, or a list of values
scalar_tags:
    dw 256, 257, 259, 262, 266, 277, 278, 284, 317, 322, 323, 274
scalar_count equ ($ - scalar_tags) / 2
value_tags:
    dw 258, 273, 279, 320, 324, 325, 338, 339, 34675, 347
value_count equ ($ - value_tags) / 2

section .data.rel.ro align=8
scalar_places:
    dq p_width, p_height, p_compression, p_photometric, p_fill, p_spp, p_rows, p_planar, p_predictor
    dq p_tile_w, p_tile_h, p_orientation
value_places:
    dq depths, strip_at, strip_len, colormap, tile_at, tile_len, extra, format, icc, jtables

section .text

; rd16(rax = offset) -> eax; rd32 likewise. Other registers are kept.
rd16:
    push rdx
    lea rdx, [rax + 2]
    cmp rdx, [input_len]
    ja m_fail
    mov rdx, [input]
    movzx eax, word [rdx + rax]
    cmp byte [big], 0
    je .out
    rol ax, 8
.out:
    pop rdx
    ret

rd32:
    push rdx
    lea rdx, [rax + 4]
    cmp rdx, [input_len]
    ja m_fail
    mov rdx, [input]
    mov eax, [rdx + rax]
    cmp byte [big], 0
    je .out
    bswap eax
.out:
    pop rdx
    ret

; value(rsi = VAL, rcx = index) -> eax
value:
    mov eax, [rsi + VAL.count]
    cmp rcx, rax
    jae m_fail
    mov eax, [rsi + VAL.type]
    cmp eax, 3
    je .short
    cmp eax, 4
    je .long
    cmp eax, 1
    je .byte
    cmp eax, 7
    jne m_fail
.byte:
    mov rax, [rsi + VAL.at]
    add rax, rcx
    cmp rax, [input_len]
    jae m_fail
    push rdx
    mov rdx, [input]
    movzx eax, byte [rdx + rax]
    pop rdx
    ret
.short:
    mov rax, [rsi + VAL.at]
    lea rax, [rax + rcx * 2]
    jmp rd16
.long:
    mov rax, [rsi + VAL.at]
    lea rax, [rax + rcx * 4]
    jmp rd32

; parse_ifd(rdi = offset) -> rax = the next one's offset (0: none)
parse_ifd:
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    sub rsp, 8
    mov r12, rdi
    lea rdi, [p_width]
    xor eax, eax
    mov ecx, fields_end - p_width
    rep stosb
    mov qword [p_compression], 1
    mov qword [p_fill], 1
    mov qword [p_spp], 1
    mov eax, 0x7fffffff
    mov [p_rows], rax
    mov qword [p_planar], 1
    mov qword [p_predictor], 1
    mov qword [p_orientation], 1
    mov rax, r12
    call rd16
    mov r13d, eax                   ; entries
    lea r14, [r12 + 2]              ; the entry at hand
.entry:
    test r13d, r13d
    jz .end
    mov rax, r14
    call rd16
    mov ebx, eax                    ; tag
    lea rax, [r14 + 2]
    call rd16
    mov ebp, eax                    ; type
    lea rax, [r14 + 4]
    call rd32
    mov r15d, eax                   ; count
    cmp ebp, 1
    jb .next
    cmp ebp, 12
    ja .next
    lea rdx, [type_sizes]
    movzx eax, byte [rdx + rbp]
    imul rax, r15                   ; bytes
    lea r8, [r14 + 8]               ; where they are
    cmp rax, 4
    jbe .placed
    mov r9, rax
    lea rax, [r14 + 8]
    call rd32
    mov r8d, eax
    lea rax, [r8 + r9]
    cmp rax, [input_len]
    ja m_fail
.placed:
    xor ecx, ecx
    lea rdx, [value_tags]
.values:
    cmp [rdx + rcx * 2], bx
    je .list
    inc ecx
    cmp ecx, value_count
    jb .values
    xor ecx, ecx
    lea rdx, [scalar_tags]
.scalars:
    cmp [rdx + rcx * 2], bx
    je .scalar
    inc ecx
    cmp ecx, scalar_count
    jb .scalars
    jmp .next
.list:
    lea rdx, [value_places]
    mov rdx, [rdx + rcx * 8]
    mov [rdx + VAL.type], ebp
    mov [rdx + VAL.count], r15d
    mov [rdx + VAL.at], r8
    jmp .next
.scalar:
    test r15d, r15d
    jz .next
    lea rdx, [scalar_places]
    mov rbx, [rdx + rcx * 8]
    sub rsp, 16
    mov [rsp + VAL.type], ebp
    mov [rsp + VAL.count], r15d
    mov [rsp + VAL.at], r8
    mov rsi, rsp
    xor ecx, ecx
    call value
    add rsp, 16
    mov [rbx], rax
.next:
    add r14, 12
    dec r13d
    jmp .entry
.end:
    mov rax, r14
    call rd32
    add rsp, 8
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

; layout(): check the page and work out its chunks
layout:
    mov rax, [p_width]
    test rax, rax
    jz m_fail
    cmp rax, MEDIA_SIDE_MAX
    ja m_fail
    mov rdx, [p_height]
    test rdx, rdx
    jz m_fail
    cmp rdx, MEDIA_SIDE_MAX
    ja m_fail
    imul rax, rdx
    cmp rax, MEDIA_PIXELS_MAX
    ja m_fail
    mov rax, [p_spp]
    test rax, rax
    jz m_fail
    cmp rax, 8
    ja m_fail

    ; one depth for every sample
    mov eax, 1
    lea rsi, [depths]
    cmp qword [rsi + VAL.at], 0
    je .depth
    xor ecx, ecx
    call value
    mov ebx, eax
    mov r8d, 1
.same_depth:
    mov ecx, r8d
    cmp ecx, [depths + VAL.count]
    jae .depth_found
    cmp rcx, [p_spp]
    jae .depth_found
    call value
    cmp eax, ebx
    jne m_fail
    inc r8d
    jmp .same_depth
.depth_found:
    mov eax, ebx
.depth:
    cmp eax, 1
    je .depth_ok
    cmp eax, 2
    je .depth_ok
    cmp eax, 4
    je .depth_ok
    cmp eax, 8
    je .depth_ok
    cmp eax, 16
    jne m_fail
.depth_ok:
    mov [p_bps], rax

    lea rsi, [format]
    cmp qword [rsi + VAL.at], 0
    je .unsigned
    xor ecx, ecx
    call value
    cmp eax, 1
    je .unsigned
    cmp eax, 4                      ; "undefined": read as unsigned
    jne m_fail
.unsigned:
    cmp qword [p_fill], 1
    jne m_fail
    mov rax, [p_compression]
    cmp rax, 1
    je .compression_ok
    cmp rax, 5
    je .compression_ok
    cmp rax, 8
    je .compression_ok
    cmp rax, 32946
    je .compression_ok
    cmp rax, 32773
    je .compression_ok
    cmp rax, 7                      ; JPEG: 8-bit gray, RGB or YCbCr, chunky
    jne m_fail
    cmp qword [p_bps], 8
    jne m_fail
    cmp qword [p_planar], 1
    jne m_fail
    cmp qword [p_spp], 1
    je .compression_ok
    cmp qword [p_spp], 3
    jne m_fail
.compression_ok:
    mov rax, [p_predictor]
    cmp rax, 1
    je .predictor_ok
    cmp rax, 2
    jne m_fail
    cmp qword [p_bps], 8
    jb m_fail
.predictor_ok:
    ; the samples each photometric needs
    mov rax, [p_photometric]
    mov edx, 1
    cmp rax, 1
    jbe .needs
    mov edx, 3
    cmp rax, 2
    je .needs
    mov edx, 1
    cmp rax, 3
    je .paletted
    mov edx, 3
    cmp rax, 6                      ; YCbCr only as JPEG converts it back
    je .ycbcr
    mov edx, 4
    cmp rax, 5
    jne m_fail
.needs:
    cmp [p_spp], rdx
    jb m_fail
    jmp .chunks
.ycbcr:
    cmp qword [p_compression], 7
    jne m_fail
    jmp .needs
.paletted:
    cmp qword [p_bps], 8
    ja m_fail
    cmp qword [colormap + VAL.at], 0
    je m_fail

.chunks:
    cmp qword [tile_at + VAL.at], 0
    je .strips
    mov rax, [p_tile_w]
    mov rdx, [p_tile_h]
    test rax, rax
    jz m_fail
    test rdx, rdx
    jz m_fail
    cmp rax, 1 << 16
    ja m_fail
    cmp rdx, 1 << 16
    ja m_fail
    jmp .sized
.strips:
    mov rax, [p_width]
    mov rdx, [p_rows]
    test rdx, rdx
    jz m_fail
    cmp rdx, [p_height]
    cmova rdx, [p_height]
.sized:
    mov [chunk_w], rax
    mov [chunk_h], rdx
    mov rax, [p_width]
    add rax, [chunk_w]
    dec rax
    xor edx, edx
    div qword [chunk_w]
    mov [across], rax
    mov rax, [p_height]
    add rax, [chunk_h]
    dec rax
    xor edx, edx
    div qword [chunk_h]
    mov [down], rax
    mov qword [planes], 1
    mov rax, [p_spp]
    mov [spc], rax
    cmp qword [p_planar], 2
    jne .chunky
    mov [planes], rax
    mov qword [spc], 1
.chunky:
    mov rax, [chunk_w]
    imul rax, [spc]
    imul rax, [p_bps]
    add rax, 7
    shr rax, 3
    mov [row_bytes], rax
    imul rax, [chunk_h]
    cmp rax, 1 << 29
    ja m_fail
    ret

; unpack(rsi = compressed, rdx = its length, rcx = bytes wanted) into
; chunk_buf; fails when there are fewer
unpack:
    push rbx
    mov rbx, rcx
    mov rdi, [chunk_buf]
    mov rax, [p_compression]
    cmp rax, 1
    je .stored
    cmp rax, 5
    je .lzw
    cmp rax, 32773
    je .packbits
    mov rdi, rsi
    mov rsi, rdx
    mov rdx, [chunk_buf]
    mov rcx, [row_bytes]
    imul rcx, [chunk_h]
    call zlib_inflate
    jmp .check
.stored:
    cmp rdx, rbx
    jb m_fail
    mov rcx, rbx
    rep movsb
    jmp .out
.lzw:
    mov rdi, rsi
    mov rsi, rdx
    mov rdx, [chunk_buf]
    mov rcx, rbx
    mov r8d, LZW_TIFF
    call lzw_decode
    jmp .check
.packbits:
    lea r8, [rsi + rdx]             ; end of input
    lea r9, [rdi + rbx]             ; end of what is wanted
.run:
    cmp rdi, r9
    jae .out
    cmp rsi, r8
    jae m_fail
    movsx ecx, byte [rsi]
    inc rsi
    cmp ecx, -128
    je .run
    test ecx, ecx
    js .repeat
    inc ecx
    lea rax, [rsi + rcx]
    cmp rax, r8
    ja m_fail
    lea rax, [rdi + rcx]
    cmp rax, r9
    ja m_fail
    rep movsb
    jmp .run
.repeat:
    neg ecx
    inc ecx
    cmp rsi, r8
    jae m_fail
    lea rax, [rdi + rcx]
    cmp rax, r9
    ja m_fail
    mov al, [rsi]
    inc rsi
    rep stosb
    jmp .run
.check:
    cmp rax, rbx
    jb m_fail
.out:
    pop rbx
    ret

; jpeg_chunk(rsi = a strip or tile, rdx = its length): a JPEG datastream, with
; the tables the file may keep apart, into chunk_buf
jpeg_chunk:
    push rbx
    push rbp
    push r12
    push r13
    push r14
    mov r12, rsi
    mov r13, rdx
    call m_mark
    mov rbx, rax
    call jpeg_reset
    cmp qword [jtables + VAL.at], 0
    je .no_tables
    mov rdi, [jtables + VAL.at]
    mov esi, [jtables + VAL.count]
    lea rax, [rdi + rsi]
    cmp rax, [input_len]
    ja m_fail
    add rdi, [input]
    call jpeg_stream
.no_tables:
    mov rdi, r12
    mov rsi, r13
    call jpeg_stream
    call jpeg_size
    mov rbp, rax                    ; its width
    mov r14, rdx
    imul rax, rdx
    mov rcx, [chunk_w]
    imul rcx, [chunk_h]
    lea rcx, [rcx * 4 + 4096]       ; no datastream far larger than its place
    cmp rax, rcx
    ja m_fail
    lea rdi, [rax * 4]
    call m_alloc
    mov r12, rax                    ; its pixels
    mov rdi, rax
    mov esi, 1                      ; stored as RGB
    cmp qword [p_photometric], 6
    jne .render
    mov esi, 2
.render:
    call jpeg_render
    ; what of it falls in the chunk, one byte per sample
    mov rdi, [chunk_buf]
    mov rcx, [row_bytes]
    imul rcx, [chunk_h]
    xor eax, eax
    rep stosb
    xor r8d, r8d                    ; row
.row:
    cmp r8, r14
    jae .done
    cmp r8, [chunk_h]
    jae .done
    mov rdi, r8
    imul rdi, [row_bytes]
    add rdi, [chunk_buf]
    mov rsi, r8
    imul rsi, rbp
    lea rsi, [r12 + rsi * 4]
    mov rcx, [chunk_w]
    cmp rcx, rbp
    cmova rcx, rbp
.pixel:
    mov eax, [rsi]
    cmp qword [spc], 1
    je .gray
    mov [rdi], ax
    shr eax, 16
    mov [rdi + 2], al
    add rdi, 3
    jmp .next
.gray:
    mov [rdi], al
    inc rdi
.next:
    add rsi, 4
    dec rcx
    jnz .pixel
    inc r8
    jmp .row
.done:
    mov rdi, rbx
    call m_release
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

; unpredict(rsi = a row): undo horizontal differencing
unpredict:
    mov rcx, [chunk_w]
    imul rcx, [spc]                 ; samples in the row
    mov rdx, [spc]                  ; the one at hand
    cmp qword [p_bps], 16
    je .words
.byte:
    cmp rdx, rcx
    jae .out
    mov rax, rdx
    sub rax, [spc]
    mov al, [rsi + rax]
    add [rsi + rdx], al
    inc rdx
    jmp .byte
.words:
    cmp rdx, rcx
    jae .out
    mov rax, rdx
    sub rax, [spc]
    movzx eax, word [rsi + rax * 2]
    movzx edi, word [rsi + rdx * 2]
    cmp byte [big], 0
    je .add
    rol ax, 8
    rol di, 8
.add:
    add edi, eax
    cmp byte [big], 0
    je .put
    rol di, 8
.put:
    mov [rsi + rdx * 2], di
    inc rdx
    jmp .words
.out:
    ret

; scatter(rsi = a row of a chunk, rdi = its place in samples, rcx = pixels to
; take, r8 = the plane): the samples, as words
scatter:
    push rbx
    push rbp
    push r12
    push r13
    mov r12, rcx                    ; pixels
    mov r13, [p_bps]
    xor ebx, ebx                    ; pixel
    xor ebp, ebp                    ; sample index in the row
    cmp qword [p_planar], 2
    jne .pixel
    lea rdi, [rdi + r8 * 2]
.pixel:
    cmp rbx, r12
    jae .out
    xor r9d, r9d                    ; channel
.sample:
    cmp r13d, 8
    je .eight
    cmp r13d, 16
    je .sixteen
    mov rax, rbp
    imul rax, r13                   ; bit
    mov rdx, rax
    shr rdx, 3
    movzx edx, byte [rsi + rdx]
    and eax, 7
    add eax, r13d
    mov ecx, 8
    sub ecx, eax
    shr edx, cl
    mov ecx, r13d
    mov eax, 1
    shl eax, cl
    dec eax
    and eax, edx
    jmp .store
.eight:
    movzx eax, byte [rsi + rbp]
    jmp .store
.sixteen:
    movzx eax, word [rsi + rbp * 2]
    cmp byte [big], 0
    je .store
    rol ax, 8
.store:
    mov [rdi + r9 * 2], ax
    inc rbp
    inc r9
    cmp r9, [spc]
    jb .sample
    mov rax, [p_spp]
    lea rdi, [rdi + rax * 2]
    inc rbx
    jmp .pixel
.out:
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

; read_chunks(): every strip or tile of the page into samples
read_chunks:
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    sub rsp, 8
    xor r12d, r12d                  ; plane
    xor r15d, r15d                  ; chunk index
.plane:
    xor r13d, r13d                  ; row of chunks
.down:
    xor r14d, r14d                  ; column
.across:
    ; rows stored: a tile is whole, the last strip is short
    mov rax, r13
    imul rax, [chunk_h]
    mov rbx, [p_height]
    sub rbx, rax                    ; rows of the picture from here
    cmp rbx, [chunk_h]
    cmova rbx, [chunk_h]
    mov rbp, rbx                    ; rows to keep
    cmp qword [tile_at + VAL.at], 0
    je .stored_rows
    mov rbx, [chunk_h]
.stored_rows:
    lea rsi, [strip_at]
    lea rdx, [strip_len]
    cmp qword [tile_at + VAL.at], 0
    je .which
    lea rsi, [tile_at]
    lea rdx, [tile_len]
.which:
    mov rcx, r15
    push rdx
    call value
    pop rsi
    mov r8d, eax                    ; offset
    mov rcx, r15
    call value
    mov edx, eax                    ; length
    lea rax, [r8 + rdx]
    cmp rax, [input_len]
    ja m_fail
    mov rsi, [input]
    add rsi, r8
    cmp qword [p_compression], 7
    jne .unpacked
    call jpeg_chunk
    jmp .filled
.unpacked:
    mov rcx, rbx
    imul rcx, [row_bytes]
    call unpack
.filled:

    xor ebx, ebx                    ; row
.row:
    cmp rbx, rbp
    jae .chunk_done
    mov rsi, rbx
    imul rsi, [row_bytes]
    add rsi, [chunk_buf]
    cmp qword [p_predictor], 2
    jne .predicted
    call unpredict
.predicted:
    ; pixels of this row inside the picture
    mov rax, r14
    imul rax, [chunk_w]
    mov rcx, [p_width]
    sub rcx, rax
    cmp rcx, [chunk_w]
    cmova rcx, [chunk_w]
    mov rdi, r13
    imul rdi, [chunk_h]
    add rdi, rbx
    imul rdi, [p_width]
    add rdi, rax
    imul rdi, [p_spp]
    add rdi, rdi
    add rdi, [samples]
    mov r8, r12
    call scatter
    inc rbx
    jmp .row
.chunk_done:
    inc r15
    inc r14
    cmp r14, [across]
    jb .across
    inc r13
    cmp r13, [down]
    jb .down
    inc r12
    cmp r12, [planes]
    jb .plane
    add rsp, 8
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

; eight(eax = sample) -> eax: its 8 bits
eight:
    mov rdx, [p_bps]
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

; load_palette(): ColorMap into palette. Some writers give 8-bit values.
load_palette:
    push rbx
    push r12
    push r13
    mov rcx, [p_bps]
    mov r12d, 1
    shl r12d, cl                    ; colours
    lea rsi, [colormap]
    lea eax, [r12 + r12 * 2]
    cmp [rsi + VAL.count], eax
    jb m_fail
    xor r13d, r13d                  ; the largest value
    xor ecx, ecx
.largest:
    call value
    cmp eax, r13d
    cmova r13d, eax
    inc ecx
    lea eax, [r12 + r12 * 2]
    cmp ecx, eax
    jb .largest
    xor ebx, ebx
.colour:
    mov ecx, ebx
    call value
    mov r8d, eax
    lea ecx, [rbx + r12]
    call value
    mov r9d, eax
    lea ecx, [rbx + r12 * 2]
    call value
    cmp r13d, 256
    jb .small
    shr r8d, 8
    shr r9d, 8
    shr eax, 8
.small:
    shl eax, 16
    shl r9d, 8
    or eax, r9d
    or eax, r8d
    or eax, 0xff000000
    lea rdx, [palette]
    mov [rdx + rbx * 4], eax
    inc ebx
    cmp ebx, r12d
    jb .colour
    pop r13
    pop r12
    pop rbx
    ret

; to_rgba(rdi = the frame): from samples
to_rgba:
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    sub rsp, 8
    mov r12, [samples]
    mov r13, [p_width]
    imul r13, [p_height]            ; pixels
    mov r14, [p_spp]
    ; which sample is the alpha, and whether colour is already multiplied by it
    xor r15d, r15d                  ; associated
    mov rax, [p_photometric]
    mov ebx, 1                      ; base samples
    cmp rax, 6
    je .is_rgb
    cmp rax, 2
    jne .not_rgb
.is_rgb:
    mov ebx, 3
.not_rgb:
    cmp rax, 5
    jne .based
    mov ebx, 4
.based:
    xor ebp, ebp                    ; 1: there is an alpha sample
    cmp r14, rbx
    jbe .pixel
    mov ebp, 1
    cmp qword [extra + VAL.at], 0
    je .pixel
    lea rsi, [extra]
    xor ecx, ecx
    call value
    cmp eax, 1
    jne .pixel
    mov r15d, 1
.pixel:
    mov rax, [p_photometric]
    cmp eax, 6
    je .rgb                         ; JPEG has converted it
    cmp eax, 2
    je .rgb
    cmp eax, 3
    je .indexed
    cmp eax, 5
    je .cmyk
    movzx eax, word [r12]
    call eight
    cmp qword [p_photometric], 0
    jne .gray
    xor eax, 255
.gray:
    imul r8d, eax, 0x010101
    jmp .alpha
.rgb:
    movzx eax, word [r12]
    call eight
    mov r8d, eax
    movzx eax, word [r12 + 2]
    call eight
    shl eax, 8
    or r8d, eax
    movzx eax, word [r12 + 4]
    call eight
    shl eax, 16
    or r8d, eax
    jmp .alpha
.indexed:
    movzx eax, word [r12]
    lea rdx, [palette]
    mov r8d, [rdx + rax * 4]
    and r8d, 0xffffff
    jmp .alpha
.cmyk:
    movzx eax, word [r12 + 6]
    call eight
    mov r9d, 255
    sub r9d, eax                    ; 255 - k
    xor r8d, r8d
    mov ecx, 2
.ink:
    movzx eax, word [r12 + rcx * 2]
    call eight
    mov edx, 255
    sub edx, eax
    imul edx, r9d
    add edx, 127
    imul edx, edx, 0x8081           ; / 255
    shr edx, 23
    shl r8d, 8
    or r8d, edx
    dec ecx
    jns .ink
.alpha:
    mov r9d, 255
    test ebp, ebp
    jz .put
    movzx eax, word [r12 + rbx * 2]
    call eight
    mov r9d, eax
    test r15d, r15d
    jz .put
    ; undo the multiplication
    test r9d, r9d
    jz .put
    xor r10d, r10d                  ; result
    mov ecx, 16
.channel:
    mov eax, r8d
    shr eax, cl
    movzx eax, al
    imul eax, eax, 255
    mov edx, r9d
    shr edx, 1
    add eax, edx
    xor edx, edx
    div r9d
    mov edx, 255
    cmp eax, edx
    cmova eax, edx
    shl r10d, 8
    or r10d, eax
    sub ecx, 8
    jns .channel
    mov r8d, r10d
.put:
    shl r9d, 24
    or r8d, r9d
    mov [rdi], r8d
    add rdi, 4
    lea r12, [r12 + r14 * 2]
    dec r13
    jnz .pixel
    add rsp, 8
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

; tiff_decode(in, len): fills pic
FUNC tiff_decode
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    sub rsp, 8
    mov [input], rdi
    mov [input_len], rsi
    cmp rsi, 8
    jb m_fail
    mov qword [big], 0
    cmp byte [rdi], 'M'
    jne .ordered
    mov qword [big], 1
.ordered:
    mov eax, 2
    call rd16
    cmp eax, 42
    jne m_fail
    mov eax, 4
    call rd32
    mov ebx, eax                    ; the first directory

    ; the pages, and whether they are all of a size
    mov qword [npages], 0
    xor r14d, r14d                  ; 1: they are not
.walk:
    test ebx, ebx
    jz .walked
    mov rcx, [npages]
    cmp rcx, MAX_PAGES
    jae .walked
    lea rdx, [pages]
    mov [rdx + rcx * 4], ebx
    inc qword [npages]
    mov edi, ebx
    call parse_ifd
    mov ebx, eax
    cmp qword [npages], 1
    jne .compare
    mov r12, [p_width]
    mov r13, [p_height]
    jmp .walk
.compare:
    cmp r12, [p_width]
    jne .differ
    cmp r13, [p_height]
    je .walk
.differ:
    mov r14d, 1
    jmp .walk
.walked:
    cmp qword [npages], 0
    je m_fail
    test r14d, r14d
    jz .count
    mov qword [npages], 1
.count:
    mov eax, [pages]
    mov edi, eax
    call parse_ifd
    call layout
    mov rdi, [p_width]
    mov rsi, [p_height]
    mov rdx, [npages]
    call pic_alloc
    mov r15, rax                    ; the next frame's pixels

    ; what the first page says about the whole
    cmp qword [icc + VAL.at], 0
    je .no_icc
    mov rax, [icc + VAL.at]
    add rax, [input]
    mov [pic + PIC.icc], rax
    mov eax, [icc + VAL.count]
    mov [pic + PIC.icc_len], rax
.no_icc:
    mov rax, [p_orientation]
    cmp rax, 2
    jb .no_exif
    cmp rax, 8
    ja .no_exif
    lea rdi, [exif_block]
    mov dword [rdi], 0x002a4949     ; "II", 42
    mov dword [rdi + 4], 8          ; the directory
    mov word [rdi + 8], 1           ; one entry
    mov word [rdi + 10], 0x0112     ; orientation
    mov word [rdi + 12], 3
    mov dword [rdi + 14], 1
    mov dword [rdi + 18], eax
    mov dword [rdi + 22], 0
    mov [pic + PIC.exif], rdi
    mov qword [pic + PIC.exif_len], 26
.no_exif:

    xor r14d, r14d                  ; page
.page:
    lea rax, [pages]
    mov edi, [rax + r14 * 4]
    call parse_ifd
    call layout
    call m_mark
    mov rbx, rax
    mov rdi, [p_width]
    imul rdi, [p_height]
    imul rdi, [p_spp]
    add rdi, rdi
    call m_alloc
    mov [samples], rax
    mov rdi, [row_bytes]
    imul rdi, [chunk_h]
    add rdi, 8
    call m_alloc
    mov [chunk_buf], rax
    call read_chunks
    cmp qword [p_photometric], 3
    jne .convert
    call load_palette
.convert:
    mov rdi, r15
    call to_rgba
    mov rdi, rbx
    call m_release
    mov rax, [p_width]
    imul rax, [p_height]
    lea r15, [r15 + rax * 4]
    inc r14
    cmp r14, [npages]
    jb .page
    add rsp, 8
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

; -------------------------------------------------------------- encoding ---

; entry(edi = tag, esi = type, edx = count, ecx = value)
entry:
    push rcx
    push rdx
    push rsi
    call out_le16
    pop rdi
    call out_le16
    pop rdi
    call out_le32
    pop rdi
    call out_le32
    ret

; patch(rdi = position, esi = value): a dword written earlier
patch:
    push rsi
    call out_addr
    pop rsi
    mov [rax], esi
    ret

; packbits(rsi = a row, rcx = its length, rdi = out) -> rdi after
packbits:
    lea r8, [rsi + rcx]
.next:
    cmp rsi, r8
    jae .out
    ; a run of equal bytes?
    mov ecx, 1
    mov al, [rsi]
.same:
    lea rdx, [rsi + rcx]
    cmp rdx, r8
    jae .same_done
    cmp ecx, 128
    jae .same_done
    cmp [rdx], al
    jne .same_done
    inc ecx
    jmp .same
.same_done:
    cmp ecx, 3
    jb .literal
    mov edx, 1
    sub edx, ecx
    mov [rdi], dl
    mov [rdi + 1], al
    add rdi, 2
    add rsi, rcx
    jmp .next
.literal:
    ; up to the next run of three
    xor ecx, ecx
.grow:
    inc ecx
    lea rdx, [rsi + rcx]
    cmp rdx, r8
    jae .literal_done
    cmp ecx, 128
    jae .literal_done
    lea rax, [rdx + 2]
    cmp rax, r8
    jae .grow
    mov al, [rdx]
    cmp al, [rdx + 1]
    jne .grow
    cmp al, [rdx + 2]
    jne .grow
.literal_done:
    lea edx, [rcx - 1]
    mov [rdi], dl
    inc rdi
    rep movsb
    jmp .next
.out:
    ret

; tiff_encode(how): write pic; how is 0: Deflate with prediction, 1: stored,
; 2: PackBits, 3: LZW
FUNC tiff_encode
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    sub rsp, 40
    mov rbp, rdi                    ; how
    cmp rbp, 3
    jbe .known
    xor ebp, ebp                    ; anything else is Deflate
.known:
    ; [rsp] link to patch, [rsp + 8] strip start, [rsp + 16] strip length,
    ; [rsp + 24] the depths' offset, [rsp + 32] the profile's
    mov edi, 0x002a4949
    call out_le32
    xor edi, edi
    call out_le32
    mov qword [rsp], 4

    mov r12d, 3                     ; samples per pixel
    cmp qword [pic + PIC.gray], 0
    je .counted
    mov r12d, 1
.counted:
    add r12, [pic + PIC.alpha]
    mov r13, [pic + PIC.width]
    imul r13, r12                   ; bytes per row
    xor r14d, r14d                  ; frame
.frame:
    call m_mark
    mov rbx, rax
    mov rdi, r13
    imul rdi, [pic + PIC.height]
    mov r15, rdi                    ; bytes
    call m_alloc
    ; pack the samples
    mov rdi, rax
    push rax
    mov rsi, [pic + PIC.width]
    imul rsi, [pic + PIC.height]
    mov rcx, rsi
    imul rsi, r14
    shl rsi, 2
    add rsi, [pic + PIC.pixels]
.pack:
    mov eax, [rsi]
    cmp r12d, 3
    je .three
    cmp r12d, 4
    je .four
    mov [rdi], al
    cmp r12d, 1
    je .packed
    shr eax, 24
    mov [rdi + 1], al
    jmp .packed
.three:
    mov [rdi], ax
    shr eax, 16
    mov [rdi + 2], al
    jmp .packed
.four:
    mov [rdi], eax
.packed:
    add rsi, 4
    add rdi, r12
    dec rcx
    jnz .pack
    pop rsi                         ; the samples

    mov rax, [out_pos]
    mov [rsp + 8], rax
    cmp rbp, 1
    je .stored
    cmp rbp, 2
    je .packbits
    cmp rbp, 3
    je .lzw
    ; difference each row from the right
    xor edx, edx                    ; row
.predict:
    mov rax, rdx
    imul rax, r13
    lea rdi, [rsi + rax]
    lea rcx, [r13 - 1]
.difference:
    cmp rcx, r12
    jb .predicted
    mov rax, rcx
    sub rax, r12
    mov al, [rdi + rax]
    sub [rdi + rcx], al
    dec rcx
    jmp .difference
.predicted:
    inc rdx
    cmp rdx, [pic + PIC.height]
    jb .predict
    mov rdi, rsi
    mov rsi, r15
    call zlib_deflate
    jmp .written
.stored:
    mov rdi, rsi
    mov rsi, r15
    call out_put
    jmp .written
.packbits:
    push rsi
    lea rdi, [r15 + r15]
    add rdi, 64
    call m_alloc
    pop rsi
    mov rdi, rax
    push rax
    xor r9d, r9d                    ; row
.row:
    push r9
    push rsi
    mov rcx, r13
    call packbits
    pop rsi
    pop r9
    add rsi, r13
    inc r9
    cmp r9, [pic + PIC.height]
    jb .row
    pop rax
    mov rsi, rdi
    sub rsi, rax
    mov rdi, rax
    call out_put
    jmp .written
.lzw:
    push rsi
    lea rdi, [r15 + r15]
    add rdi, 64
    call m_alloc
    pop rdi
    mov rsi, r15
    mov rdx, rax
    mov ecx, LZW_TIFF
    push rax
    sub rsp, 8
    call lzw_encode
    add rsp, 8
    pop rdi
    mov rsi, rax
    call out_put
.written:
    mov rax, [out_pos]
    sub rax, [rsp + 8]
    mov [rsp + 16], rax
    mov rdi, rbx
    call m_release
    test qword [out_pos], 1
    jz .even
    xor edi, edi
    call out_byte
.even:
    mov rax, [out_pos]
    mov [rsp + 24], rax
    mov ebx, 4
.depths:
    mov edi, 8
    call out_le16
    dec ebx
    jnz .depths
    mov rax, [out_pos]
    mov [rsp + 32], rax
    cmp qword [pic + PIC.icc], 0
    je .no_icc
    mov rdi, [pic + PIC.icc]
    mov rsi, [pic + PIC.icc_len]
    call out_put
    test qword [out_pos], 1
    jz .no_icc
    xor edi, edi
    call out_byte
.no_icc:
    ; the directory, linked from the one before
    mov rdi, [rsp]
    mov rsi, [out_pos]
    call patch
    mov ebx, 10                     ; entries
    cmp rbp, 0
    jne .no_predictor
    inc ebx
.no_predictor:
    add rbx, [pic + PIC.alpha]
    cmp qword [pic + PIC.icc], 0
    je .count
    inc ebx
.count:
    mov edi, ebx
    call out_le16
%macro ENTRY 4
    mov edi, %1
    mov esi, %2
    mov edx, %3
    mov ecx, %4
    call entry
%endmacro
    ENTRY 256, 4, 1, [pic + PIC.width]
    ENTRY 257, 4, 1, [pic + PIC.height]
    mov ecx, 8
    cmp r12d, 2
    ja .depth_list
    je .two_depths
    jmp .one_depth
.two_depths:
    mov ecx, 0x00080008             ; two shorts fit the field
.one_depth:
    ENTRY 258, 3, r12d, ecx
    jmp .compression
.depth_list:
    ENTRY 258, 3, r12d, [rsp + 24]
.compression:
    mov ecx, 8
    cmp rbp, 0
    je .compression_put
    mov ecx, 1
    cmp rbp, 1
    je .compression_put
    mov ecx, 32773
    cmp rbp, 2
    je .compression_put
    mov ecx, 5
.compression_put:
    ENTRY 259, 3, 1, ecx
    mov ecx, 1
    cmp r12d, 3
    jb .photometric
    mov ecx, 2
.photometric:
    ENTRY 262, 3, 1, ecx
    ENTRY 273, 4, 1, [rsp + 8]
    ENTRY 277, 3, 1, r12d
    ENTRY 278, 4, 1, [pic + PIC.height]
    ENTRY 279, 4, 1, [rsp + 16]
    ENTRY 284, 3, 1, 1
    cmp rbp, 0
    jne .alpha_entry
    ENTRY 317, 3, 1, 2
.alpha_entry:
    cmp qword [pic + PIC.alpha], 0
    je .icc_entry
    ENTRY 338, 3, 1, 2
.icc_entry:
    cmp qword [pic + PIC.icc], 0
    je .next_link
    ENTRY 34675, 7, [pic + PIC.icc_len], [rsp + 32]
.next_link:
    mov rax, [out_pos]
    mov [rsp], rax
    xor edi, edi
    call out_le32
    inc r14
    cmp r14, [pic + PIC.frames]
    jb .frame
    add rsp, 40
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret
