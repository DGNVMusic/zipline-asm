; WebP: the RIFF container and its animation, over the VP8 and VP8L codecs.
;
;   webp_decode(data, len)   fills pic; animation frames are composed onto the
;                            canvas as libwebp's animation decoder does it
;   webp_encode(quality)     0: lossless, else lossy with a lossless alpha

%include "macros.inc"
%include "media.inc"

extern m_fail, m_alloc, m_mark, m_release
extern out_put, out_byte, out_le32, out_addr, out_pos
extern pic, pic_alloc
extern vp8_decode, vp8_to_rgba, vp8_encode
extern vp8l_decode, vp8l_stream, vp8l_encode

%define TAG(a, b, c, d) ((d << 24) | (c << 16) | (b << 8) | a)

%define SIDE_MAX 16383

; what a walk over chunks gathers
struc PARTS
    .vp8     resq 1
    .vp8_len resq 1
    .lossless resq 1                    ; 1: .vp8 is a VP8L stream
    .alph    resq 1
    .alph_len resq 1
endstruc

; a frame of an animation
struc FRAME
    .x        resq 1
    .y        resq 1
    .w        resq 1
    .h        resq 1
    .delay    resq 1
    .dispose  resq 1                    ; 1: to transparent afterwards
    .blend    resq 1                    ; 1: over the canvas
    .alpha    resq 1                    ; 1: the frame may be transparent
    .key      resq 1
    .rgba     resq 1
endstruc

section .bss align=16
cur:        resb FRAME_size
prev:       resb FRAME_size
parts:      resb PARTS_size
canvas_w:   resq 1
canvas_h:   resq 1
canvas:     resq 1
disposed:   resq 1
anim:       resq 1                      ; the ANIM chunk, or 0
first_frame: resq 1                     ; where the ANMF chunks begin
frames:     resq 1
file_end:   resq 1

section .text

; the 24-bit number at [%1] into eax
%macro U24 1
    movzx eax, byte [%1 + 2]
    shl eax, 16
    mov ax, [%1]
%endmacro

; next_chunk(rbx = position, r12 = end) -> eax = tag, rsi = data, rdx = size,
; rbx past it; carry set at the end
next_chunk:
    lea rax, [rbx + 8]
    cmp rax, r12
    ja .none
    mov eax, [rbx]
    mov edx, [rbx + 4]
    lea rsi, [rbx + 8]
    mov rcx, r12
    sub rcx, rsi
    cmp rdx, rcx
    ja m_fail                       ; cut short
    mov rbx, rsi
    add rbx, rdx
    mov rcx, rdx
    and rcx, 1
    add rbx, rcx                    ; padding, if it is there
    clc
    ret
.none:
    stc
    ret

; note_part(eax = tag, rsi = data, rdx = size): image chunks into parts
note_part:
    cmp eax, TAG('V', 'P', '8', ' ')
    je .lossy
    cmp eax, TAG('V', 'P', '8', 'L')
    je .lossless
    cmp eax, TAG('A', 'L', 'P', 'H')
    je .alpha
    ret
.lossy:
    mov qword [parts + PARTS.lossless], 0
    jmp .image
.lossless:
    mov qword [parts + PARTS.lossless], 1
.image:
    cmp qword [parts + PARTS.vp8], 0
    jne .out                        ; the first one counts
    mov [parts + PARTS.vp8], rsi
    mov [parts + PARTS.vp8_len], rdx
.out:
    ret
.alpha:
    mov [parts + PARTS.alph], rsi
    mov [parts + PARTS.alph_len], rdx
    ret

clear_parts:
    xor eax, eax
    mov [parts + PARTS.vp8], rax
    mov [parts + PARTS.alph], rax
    ret

; argb_to_rgba(rdi = destination, rsi = source, rcx = pixels)
argb_to_rgba:
.pixel:
    mov eax, [rsi]
    bswap eax                       ; bb gg rr aa
    ror eax, 8                      ; aa bb gg rr
    mov [rdi], eax
    add rsi, 4
    add rdi, 4
    dec rcx
    jnz .pixel
    ret

; alpha_plane(rdi = rgba, rsi = width, rdx = height): the ALPH chunk in parts
; into the alpha bytes
alpha_plane:
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    sub rsp, 8
    mov rbx, rdi
    mov r12, rsi                    ; width
    mov r13, rdx                    ; height
    mov rbp, rsi
    imul rbp, rdx                   ; pixels
    cmp qword [parts + PARTS.alph_len], 1
    jb m_fail
    mov rsi, [parts + PARTS.alph]
    movzx r14d, byte [rsi]          ; method, filter, pre-processing
    test r14d, 0xc0
    jnz m_fail
    mov rdi, rbp
    call m_alloc
    mov r15, rax                    ; the plane
    mov eax, r14d
    and eax, 3
    cmp eax, 1
    je .compressed
    ja m_fail
    mov rax, [parts + PARTS.alph_len]
    dec rax
    cmp rax, rbp
    jb m_fail
    mov rsi, [parts + PARTS.alph]
    inc rsi
    mov rdi, r15
    mov rcx, rbp
    rep movsb
    jmp .unfilter
.compressed:
    mov rdi, [parts + PARTS.alph]
    inc rdi
    mov rsi, [parts + PARTS.alph_len]
    dec rsi
    mov rdx, r12
    mov rcx, r13
    call vp8l_stream
    xor ecx, ecx
.green:
    mov dl, [rax + rcx * 4 + 1]
    mov [r15 + rcx], dl
    inc rcx
    cmp rcx, rbp
    jb .green

.unfilter:
    shr r14d, 2
    and r14d, 3                     ; 0 none, 1 left, 2 above, 3 gradient
    jz .store
    ; the first row always follows the pixel to its left
    mov ecx, 1
.first:
    cmp rcx, r12
    jae .rows
    mov al, [r15 + rcx - 1]
    add [r15 + rcx], al
    inc rcx
    jmp .first
.rows:
    mov rdi, r15                    ; the row above
    mov r8, 1                       ; y
.row:
    cmp r8, r13
    jae .store
    lea rsi, [rdi + r12]            ; this row
    mov al, [rdi]
    add [rsi], al                   ; the first column follows the one above
    mov ecx, 1
.pixel:
    cmp rcx, r12
    jae .next_row
    cmp r14d, 2
    je .above
    cmp r14d, 1
    je .left
    movzx eax, byte [rsi + rcx - 1]
    movzx edx, byte [rdi + rcx]
    add eax, edx
    movzx edx, byte [rdi + rcx - 1]
    sub eax, edx
    xor edx, edx
    test eax, eax
    cmovs eax, edx
    mov edx, 255
    cmp eax, edx
    cmovg eax, edx
    jmp .add
.above:
    mov al, [rdi + rcx]
    jmp .add
.left:
    mov al, [rsi + rcx - 1]
.add:
    add [rsi + rcx], al
    inc rcx
    jmp .pixel
.next_row:
    mov rdi, rsi
    inc r8
    jmp .row

.store:
    xor ecx, ecx
.alpha:
    mov al, [r15 + rcx]
    mov [rbx + rcx * 4 + 3], al
    inc rcx
    cmp rcx, rbp
    jb .alpha
    add rsp, 8
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

; decode_image() -> rax = new RGBA pixels for parts, edx = width, ecx = height
decode_image:
    push rbx
    push r12
    push r13
    cmp qword [parts + PARTS.vp8], 0
    je m_fail
    mov rdi, [parts + PARTS.vp8]
    mov rsi, [parts + PARTS.vp8_len]
    cmp qword [parts + PARTS.lossless], 0
    jne .lossless
    call vp8_decode
    mov r12d, eax
    mov r13d, edx
    mov rdi, rax
    imul rdi, rdx
    shl rdi, 2
    call m_alloc
    mov rbx, rax
    mov rdi, rax
    lea rsi, [r12 * 4]
    call vp8_to_rgba
    cmp qword [parts + PARTS.alph], 0
    je .done
    mov rdi, rbx
    mov rsi, r12
    mov rdx, r13
    call alpha_plane
    jmp .done
.lossless:
    call vp8l_decode
    mov r12d, edx
    mov r13d, ecx
    mov rsi, rax
    mov rdi, r12
    imul rdi, r13
    mov rcx, rdi
    shl rdi, 2
    call m_alloc
    mov rbx, rax
    mov rdi, rax
    call argb_to_rgba
.done:
    mov rax, rbx
    mov edx, r12d
    mov ecx, r13d
    pop r13
    pop r12
    pop rbx
    ret

; blend(eax = the pixel on top, edx = the one below) -> eax, both straight
; alpha, in libwebp's arithmetic
blend:
    mov ecx, eax
    shr ecx, 24                     ; alpha on top
    jnz .some
    mov eax, edx
    ret
.some:
    push rbx
    push rbp
    push rsi
    push rdi
    mov edi, eax                    ; top
    mov esi, edx                    ; below
    mov ebx, 256
    sub ebx, ecx
    mov eax, edx
    shr eax, 24
    imul ebx, eax
    shr ebx, 8                      ; what is left of the one below
    lea ebp, [rcx + rbx]            ; the alpha of the result
    mov eax, 1 << 24
    xor edx, edx
    div ebp
    mov r8d, eax                    ; scale
    mov r9d, ebp
    shl r9d, 24
%macro CHANNEL 1
    mov eax, edi
    shr eax, %1
    and eax, 255
    imul eax, ecx
    mov edx, esi
    shr edx, %1
    and edx, 255
    imul edx, ebx
    add eax, edx
    imul eax, r8d
    shr eax, 24
    shl eax, %1
    or r9d, eax
%endmacro
    CHANNEL 0
    CHANNEL 8
    CHANNEL 16
    mov eax, r9d
    pop rdi
    pop rsi
    pop rbp
    pop rbx
    ret

; compose(rbx = frame number): cur onto the canvas
compose:
    push r12
    push r13
    push r14
    push r15
    sub rsp, 8

    ; does this frame depend on what was there?
    mov qword [cur + FRAME.key], 1
    test rbx, rbx
    jz .clear
    mov rax, [cur + FRAME.w]
    cmp rax, [canvas_w]
    jne .partial
    mov rax, [cur + FRAME.h]
    cmp rax, [canvas_h]
    jne .partial
    cmp qword [cur + FRAME.alpha], 0
    je .clear
    cmp qword [cur + FRAME.blend], 0
    je .clear
.partial:
    cmp qword [prev + FRAME.dispose], 0
    je .dependent
    cmp qword [prev + FRAME.key], 0
    jne .clear
    mov rax, [prev + FRAME.w]
    cmp rax, [canvas_w]
    jne .dependent
    mov rax, [prev + FRAME.h]
    cmp rax, [canvas_h]
    je .clear
.dependent:
    mov qword [cur + FRAME.key], 0
    mov rsi, [disposed]
    jmp .start
.clear:
    xor esi, esi
.start:
    mov rdi, [canvas]
    mov rcx, [canvas_w]
    imul rcx, [canvas_h]
    test rsi, rsi
    jz .zero
    rep movsd
    jmp .draw
.zero:
    xor eax, eax
    rep stosd

.draw:
    xor r12d, r12d                  ; row of the frame
.row:
    mov rax, [cur + FRAME.y]
    add rax, r12                    ; canvas row
    mov r14, rax
    imul rax, [canvas_w]
    add rax, [cur + FRAME.x]
    mov r15, rax                    ; canvas pixel
    mov rsi, r12
    imul rsi, [cur + FRAME.w]
    shl rsi, 2
    add rsi, [cur + FRAME.rgba]
    xor r13d, r13d                  ; column
.pixel:
    mov eax, [rsi + r13 * 4]
    cmp qword [cur + FRAME.key], 0
    jne .put
    cmp qword [cur + FRAME.blend], 0
    je .put
    cmp eax, 0xff000000
    jae .put
    ; where the last frame was wiped, the pixel stands as it is
    cmp qword [prev + FRAME.dispose], 0
    je .over
    mov rdx, r14
    sub rdx, [prev + FRAME.y]
    cmp rdx, [prev + FRAME.h]
    jae .over
    mov rdx, [cur + FRAME.x]
    add rdx, r13
    sub rdx, [prev + FRAME.x]
    cmp rdx, [prev + FRAME.w]
    jb .put
.over:
    mov rdx, [disposed]
    lea rcx, [r15 + r13]
    mov edx, [rdx + rcx * 4]
    call blend
.put:
    mov rdx, [canvas]
    lea rcx, [r15 + r13]
    mov [rdx + rcx * 4], eax
    inc r13
    cmp r13, [cur + FRAME.w]
    jb .pixel
    inc r12
    cmp r12, [cur + FRAME.h]
    jb .row

    ; what the next frame starts from
    mov rsi, [canvas]
    mov rdi, [disposed]
    mov rcx, [canvas_w]
    imul rcx, [canvas_h]
    rep movsd
    cmp qword [cur + FRAME.dispose], 0
    je .out
    xor r12d, r12d
.wipe:
    mov rax, [cur + FRAME.y]
    add rax, r12
    imul rax, [canvas_w]
    add rax, [cur + FRAME.x]
    mov rdi, [disposed]
    lea rdi, [rdi + rax * 4]
    mov rcx, [cur + FRAME.w]
    xor eax, eax
    rep stosd
    inc r12
    cmp r12, [cur + FRAME.h]
    jb .wipe
.out:
    add rsp, 8
    pop r15
    pop r14
    pop r13
    pop r12
    ret

; frame_header(rsi = ANMF data, rdx = size): cur and parts
frame_header:
    push rbx
    push r12
    sub rsp, 8
    cmp rdx, 16
    jb m_fail
    U24 rsi
    add eax, eax
    mov [cur + FRAME.x], rax
    U24 rsi + 3
    add eax, eax
    mov [cur + FRAME.y], rax
    U24 rsi + 6
    inc eax
    mov [cur + FRAME.w], rax
    U24 rsi + 9
    inc eax
    mov [cur + FRAME.h], rax
    U24 rsi + 12
    mov [cur + FRAME.delay], rax
    movzx eax, byte [rsi + 15]
    mov ecx, eax
    and eax, 1
    mov [cur + FRAME.dispose], rax
    shr ecx, 1
    and ecx, 1
    xor ecx, 1
    mov [cur + FRAME.blend], rcx
    mov rax, [cur + FRAME.x]
    add rax, [cur + FRAME.w]
    cmp rax, [canvas_w]
    ja m_fail
    mov rax, [cur + FRAME.y]
    add rax, [cur + FRAME.h]
    cmp rax, [canvas_h]
    ja m_fail
    call clear_parts
    lea rbx, [rsi + 16]
    lea r12, [rsi + rdx]
.chunk:
    call next_chunk
    jc .out
    call note_part
    jmp .chunk
.out:
    add rsp, 8
    pop r12
    pop rbx
    ret

; the animation that starts at first_frame
decode_animation:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov rdi, [canvas_w]
    mov rsi, [canvas_h]
    mov rdx, [frames]
    call pic_alloc
    mov rax, [canvas_w]
    imul rax, [canvas_h]
    lea rdi, [rax * 4]
    call m_alloc
    mov [canvas], rax
    call m_alloc
    mov [disposed], rax

    mov rax, [anim]
    test rax, rax
    jz .loops_done
    movzx eax, word [rax + 4]
    mov [pic + PIC.loops], rax
.loops_done:
    mov rbx, [first_frame]
    mov r12, [file_end]
    xor r13d, r13d                  ; frame
.chunk:
    cmp r13, [frames]
    jae .out
    call next_chunk
    jc .out
    cmp eax, TAG('A', 'N', 'M', 'F')
    jne .chunk
    call m_mark
    mov r14, rax
    push rbx
    push r12
    call frame_header
    mov rax, [parts + PARTS.alph]
    mov [cur + FRAME.alpha], rax
    cmp qword [parts + PARTS.lossless], 0
    je .have_alpha
    mov rax, [parts + PARTS.vp8]
    cmp qword [parts + PARTS.vp8_len], 5
    jb m_fail
    mov eax, [rax + 1]
    shr eax, 28                     ; the alpha hint of the VP8L header
    and eax, 1
    mov [cur + FRAME.alpha], rax
.have_alpha:
    call decode_image
    cmp rdx, [cur + FRAME.w]
    jne m_fail
    cmp rcx, [cur + FRAME.h]
    jne m_fail
    mov [cur + FRAME.rgba], rax
    mov rbx, r13
    call compose
    pop r12
    pop rbx

    mov rcx, [canvas_w]
    imul rcx, [canvas_h]
    mov rdi, rcx
    imul rdi, r13
    shl rdi, 2
    add rdi, [pic + PIC.pixels]
    mov rsi, [canvas]
    rep movsd
    mov rax, [pic + PIC.delays]
    mov ecx, [cur + FRAME.delay]
    mov [rax + r13 * 4], ecx
    lea rsi, [cur]
    lea rdi, [prev]
    mov ecx, FRAME_size / 8
    rep movsq
    mov rdi, r14
    call m_release
    inc r13
    jmp .chunk
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; webp_decode(rdi = data, rsi = length)
FUNC webp_decode
    push rbx
    push r12
    push r13
    push r14
    push r15
    cmp rsi, 20
    jb m_fail
    cmp dword [rdi], TAG('R', 'I', 'F', 'F')
    jne m_fail
    cmp dword [rdi + 8], TAG('W', 'E', 'B', 'P')
    jne m_fail
    mov eax, [rdi + 4]
    add rax, 8
    cmp rax, rsi
    cmova rax, rsi
    lea r12, [rdi + rax]            ; the end
    mov [file_end], r12
    lea rbx, [rdi + 12]
    xor r13d, r13d                  ; VP8X flags
    mov qword [anim], 0
    mov qword [first_frame], 0
    mov qword [frames], 0
    mov qword [canvas_w], 0
    call clear_parts

.chunk:
    mov r15, rbx
    call next_chunk
    jc .walked
    cmp eax, TAG('V', 'P', '8', 'X')
    je .extended
    cmp eax, TAG('I', 'C', 'C', 'P')
    je .profile
    cmp eax, TAG('E', 'X', 'I', 'F')
    je .exif
    cmp eax, TAG('A', 'N', 'I', 'M')
    je .animation
    cmp eax, TAG('A', 'N', 'M', 'F')
    je .frame
    call note_part
    jmp .chunk
.extended:
    cmp rdx, 10
    jb m_fail
    movzx r13d, byte [rsi]
    U24 rsi + 4
    inc eax
    mov [canvas_w], rax
    U24 rsi + 7
    inc eax
    mov [canvas_h], rax
    jmp .chunk
.profile:
    mov [pic + PIC.icc], rsi
    mov [pic + PIC.icc_len], rdx
    jmp .chunk
.exif:
    cmp rdx, 6
    jb .exif_bare
    cmp dword [rsi], TAG('E', 'x', 'i', 'f')
    jne .exif_bare
    add rsi, 6                      ; a JPEG-style prefix some writers leave
    sub rdx, 6
.exif_bare:
    mov [pic + PIC.exif], rsi
    mov [pic + PIC.exif_len], rdx
    jmp .chunk
.animation:
    cmp rdx, 6
    jb m_fail
    mov [anim], rsi
    jmp .chunk
.frame:
    cmp qword [first_frame], 0
    jne .counted
    mov [first_frame], r15
.counted:
    inc qword [frames]
    jmp .chunk

.walked:
    test r13d, 0x02
    jz .still
    cmp qword [canvas_w], 0
    je m_fail
    cmp qword [frames], 0
    je m_fail
    call decode_animation
    jmp .out

.still:
    cmp qword [parts + PARTS.vp8], 0
    je m_fail
    ; check the size before decoding
    call m_mark
    mov r14, rax
    call decode_image
    mov rbx, rax
    mov r12d, edx
    mov r13d, ecx
    cmp qword [canvas_w], 0
    je .size_ok
    cmp r12, [canvas_w]
    jne m_fail
    cmp r13, [canvas_h]
    jne m_fail
.size_ok:
    mov rdi, r12
    mov rsi, r13
    mov edx, 1
    call pic_alloc
    mov rdi, rax
    mov rsi, rbx
    mov rcx, r12
    imul rcx, r13
    rep movsd
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; -------------------------------------------------------------- writing ---

; chunk_begin(edi = tag) -> rax = where its size goes
chunk_begin:
    call out_le32
    mov rax, [out_pos]
    push rax
    xor edi, edi
    call out_le32
    pop rax
    ret

; chunk_end(rdi = where its size goes): the size, and padding to even
chunk_end:
    push rbx
    mov rbx, rdi
    call out_addr
    mov rcx, [out_pos]
    sub rcx, rbx
    sub rcx, 4
    mov [rax], ecx
    test ecx, 1
    jz .out
    xor edi, edi
    call out_byte
.out:
    pop rbx
    ret

; put24(eax)
put24:
    mov edi, eax
    call out_byte
    shr edi, 8
    call out_byte
    shr edi, 8
    call out_byte
    ret

; has_alpha(rsi = pixels, rcx = how many) -> eax
has_alpha:
    xor eax, eax
.pixel:
    cmp byte [rsi + rcx * 4 - 1], 255
    jne .yes
    dec rcx
    jnz .pixel
    ret
.yes:
    mov eax, 1
    ret

; write_frame(rbx = RGBA pixels, r12 = quality): the chunks of one picture
write_frame:
    push r13
    push r14
    push r15
    push rbp
    sub rsp, 8
    mov r13, [pic + PIC.width]
    mov r14, [pic + PIC.height]
    mov rbp, r13
    imul rbp, r14
    mov rsi, rbx
    mov rcx, rbp
    call has_alpha
    mov r15d, eax
    test r12, r12
    jnz .lossy

    ; lossless: ARGB
    call m_mark
    mov [rsp], rax
    lea rdi, [rbp * 4]
    call m_alloc
    mov rdi, rax
    xor ecx, ecx
.swap:
    mov edx, [rbx + rcx * 4]        ; aa bb gg rr
    bswap edx                       ; rr gg bb aa
    ror edx, 8                      ; aa rr gg bb
    mov [rax + rcx * 4], edx
    inc rcx
    cmp rcx, rbp
    jb .swap
    push rdi
    sub rsp, 8
    mov edi, TAG('V', 'P', '8', 'L')
    call chunk_begin
    add rsp, 8
    pop rdi
    push rax
    sub rsp, 8
    mov rsi, r13
    mov rdx, r14
    mov ecx, r15d
    shl ecx, 2
    or ecx, 3                       ; header, subtract green
    call vp8l_encode
    add rsp, 8
    pop rdi
    call chunk_end
    mov rdi, [rsp]
    call m_release
    jmp .out

.lossy:
    test r15d, r15d
    jz .colour
    ; the alpha plane, gradient filtered, as the green of a lossless stream
    call m_mark
    mov [rsp], rax
    lea rdi, [rbp * 4]
    call m_alloc
    mov r8, rax
    xor r9d, r9d                    ; y
.filter_row:
    xor ecx, ecx                    ; x
    mov rdx, r9
    imul rdx, r13                   ; first pixel of the row
.filter:
    lea rax, [rdx + rcx]
    movzx esi, byte [rbx + rax * 4 + 3]
    test r9, r9
    jnz .below
    test rcx, rcx
    jz .predicted_none
    movzx edi, byte [rbx + rax * 4 - 1]
    jmp .predicted
.predicted_none:
    xor edi, edi
    jmp .predicted
.below:
    mov r10, rax
    sub r10, r13                    ; above
    test rcx, rcx
    jnz .gradient
    movzx edi, byte [rbx + r10 * 4 + 3]
    jmp .predicted
.gradient:
    movzx edi, byte [rbx + rax * 4 - 1]
    movzx r11d, byte [rbx + r10 * 4 + 3]
    add edi, r11d
    movzx r11d, byte [rbx + r10 * 4 - 1]
    sub edi, r11d
    xor r11d, r11d
    test edi, edi
    cmovs edi, r11d
    mov r11d, 255
    cmp edi, r11d
    cmovg edi, r11d
.predicted:
    sub esi, edi
    and esi, 255
    shl esi, 8
    or esi, 0xff000000
    mov [r8 + rax * 4], esi
    inc rcx
    cmp rcx, r13
    jb .filter
    inc r9
    cmp r9, r14
    jb .filter_row

    mov edi, TAG('A', 'L', 'P', 'H')
    call chunk_begin
    push rax
    sub rsp, 8
    mov edi, 1 | (3 << 2)           ; compressed, gradient
    call out_byte
    mov rdi, r8
    mov rsi, r13
    mov rdx, r14
    xor ecx, ecx
    call vp8l_encode
    add rsp, 8
    pop rdi
    call chunk_end
    mov rdi, [rsp]
    call m_release

.colour:
    call m_mark
    mov [rsp], rax
    mov edi, TAG('V', 'P', '8', ' ')
    call chunk_begin
    push rax
    sub rsp, 8
    mov rdi, rbx
    mov rsi, r13
    mov rdx, r14
    mov rcx, r12
    call vp8_encode
    add rsp, 8
    pop rdi
    call chunk_end
    mov rdi, [rsp]
    call m_release
.out:
    add rsp, 8
    pop rbp
    pop r15
    pop r14
    pop r13
    ret

; webp_encode(rdi = quality: 0 lossless)
FUNC webp_encode
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12, rdi
    cmp qword [pic + PIC.width], SIDE_MAX
    ja m_fail
    cmp qword [pic + PIC.height], SIDE_MAX
    ja m_fail
    ; a grey profile would not describe the colour pixels WebP holds
    mov rax, [pic + PIC.icc]
    test rax, rax
    jz .profile_ok
    cmp qword [pic + PIC.icc_len], 20
    jb .profile_ok
    cmp dword [rax + 16], TAG('G', 'R', 'A', 'Y')
    jne .profile_ok
    mov qword [pic + PIC.icc], 0
.profile_ok:
    mov edi, TAG('R', 'I', 'F', 'F')
    call chunk_begin
    mov r13, rax
    mov edi, TAG('W', 'E', 'B', 'P')
    call out_le32

    xor r14d, r14d                  ; VP8X flags
    cmp qword [pic + PIC.alpha], 0
    je .no_alpha
    or r14d, 0x10
.no_alpha:
    cmp qword [pic + PIC.icc], 0
    je .no_icc
    or r14d, 0x20
.no_icc:
    cmp qword [pic + PIC.exif], 0
    je .no_exif
    or r14d, 0x08
.no_exif:
    cmp qword [pic + PIC.frames], 1
    je .flags_done
    or r14d, 0x02
.flags_done:
    ; lossless keeps its own alpha, so needs no extended header for it
    test r14d, r14d
    jz .body
    cmp r14d, 0x10
    jne .extended
    test r12, r12
    jz .body
.extended:
    mov edi, TAG('V', 'P', '8', 'X')
    call chunk_begin
    mov rbx, rax
    mov edi, r14d
    call out_le32
    mov eax, [pic + PIC.width]
    dec eax
    call put24
    mov eax, [pic + PIC.height]
    dec eax
    call put24
    mov rdi, rbx
    call chunk_end
    cmp qword [pic + PIC.icc], 0
    je .body
    mov edi, TAG('I', 'C', 'C', 'P')
    call chunk_begin
    mov rbx, rax
    mov rdi, [pic + PIC.icc]
    mov rsi, [pic + PIC.icc_len]
    call out_put
    mov rdi, rbx
    call chunk_end

.body:
    cmp qword [pic + PIC.frames], 1
    je .single
    mov edi, TAG('A', 'N', 'I', 'M')
    call chunk_begin
    mov rbx, rax
    xor edi, edi                    ; background: transparent
    call out_le32
    mov rax, [pic + PIC.loops]
    cmp rax, 65535
    mov edi, 65535
    cmova rax, rdi
    mov edi, eax
    call out_byte
    shr edi, 8
    call out_byte
    mov rdi, rbx
    call chunk_end

    xor r15d, r15d                  ; frame
.frame:
    mov edi, TAG('A', 'N', 'M', 'F')
    call chunk_begin
    mov r14, rax
    xor eax, eax
    call put24                      ; at the corner
    xor eax, eax
    call put24
    mov eax, [pic + PIC.width]
    dec eax
    call put24
    mov eax, [pic + PIC.height]
    dec eax
    call put24
    mov rax, [pic + PIC.delays]
    mov eax, [rax + r15 * 4]
    mov ecx, 0xffffff
    cmp eax, ecx
    cmova eax, ecx
    call put24
    mov edi, 0x02                   ; replace, do not blend
    call out_byte
    mov rbx, [pic + PIC.width]
    imul rbx, [pic + PIC.height]
    imul rbx, r15
    shl rbx, 2
    add rbx, [pic + PIC.pixels]
    call write_frame
    mov rdi, r14
    call chunk_end
    inc r15
    cmp r15, [pic + PIC.frames]
    jb .frame
    jmp .trailer
.single:
    mov rbx, [pic + PIC.pixels]
    call write_frame

.trailer:
    cmp qword [pic + PIC.exif], 0
    je .finish
    mov edi, TAG('E', 'X', 'I', 'F')
    call chunk_begin
    mov rbx, rax
    mov rdi, [pic + PIC.exif]
    mov rsi, [pic + PIC.exif_len]
    call out_put
    mov rdi, rbx
    call chunk_end
.finish:
    mov rdi, r13
    call chunk_end
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
