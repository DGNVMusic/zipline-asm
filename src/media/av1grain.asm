; AV1 film grain synthesis (specification 7.18.3): noise made from the frame
; header's parameters and added to the finished picture, in g_plane.

%include "macros.inc"
%include "media.inc"
%include "av1.inc"

global av1_film_grain

extern m_alloc, m_fail
extern t_Gaussian_Sequence

%define LUMA_W          82
%define LUMA_H          73
%define GP(field)       (g_grain + grain.%+ field)

section .bss align=16

luma_grain:     resw LUMA_W * LUMA_H
cb_grain:       resw LUMA_W * LUMA_H
cr_grain:       resw LUMA_W * LUMA_H

scaling_lut:    resb 3 * 256
ar_off:         resd 32                 ; byte offsets of the AR neighbours
ar_count:       resd 1

stripe_cur:     resq 3                  ; 34 rows of noise per plane
stripe_prev:    resq 3
noise_row:      resq 1
gr_stride:      resd 1                  ; samples in a stripe row
gr_w:           resd 1
gr_h:           resd 1
gr_num:         resd 1                  ; lumaNum
gr_center:      resd 1
gr_min:         resd 1
gr_max:         resd 1
gr_bdshift:     resd 1
gr_pmax:        resd 1
gr_chroma_w:    resd 1
gr_chroma_h:    resd 1
min_value:      resd 1
max_luma:       resd 1
max_chroma:     resd 1
block_x:        resd 1
offset_x:       resd 1
offset_y:       resd 1

section .text

; get_random(edi = bits) -> eax; r15d is RandomRegister
get_random:
    mov eax, r15d
    mov ecx, r15d
    shr ecx, 1
    xor eax, ecx
    shr ecx, 2                      ; r >> 3
    xor eax, ecx
    mov ecx, r15d
    shr ecx, 12
    xor eax, ecx
    and eax, 1
    shl eax, 15
    shr r15d, 1
    or r15d, eax
    mov ecx, 16
    sub ecx, edi
    mov eax, r15d
    shr eax, cl
    mov ecx, edi
    mov edx, 1
    shl edx, cl
    dec edx
    and eax, edx
    ret

; white_noise(rsi = array, r8d = width, r9d = height, r10d = whether any)
white_noise:
    push rbx
    push r12
    xor r12d, r12d                  ; y
.row:
    xor ebx, ebx                    ; x
.sample:
    xor eax, eax
    test r10d, r10d
    jz .store
    mov edi, 11
    call get_random
    movsx eax, word [t_Gaussian_Sequence + rax * 2]
    ; Round2(g, 12 - BitDepth + grain_scale_shift)
    mov ecx, 12
    sub ecx, [g_bitdepth]
    add ecx, [GP(scale_shift)]
    mov edx, 1
    shl edx, cl
    shr edx, 1
    add eax, edx
    sar eax, cl
.store:
    imul ecx, r12d, LUMA_W
    add ecx, ebx
    mov [rsi + rcx * 2], ax
    inc ebx
    cmp ebx, r8d
    jb .sample
    inc r12d
    cmp r12d, r9d
    jb .row
    pop r12
    pop rbx
    ret

; the neighbours the autoregressive filter reads, in coefficient order
ar_offsets:
    xor ecx, ecx                    ; pos
    mov r8d, [GP(lag)]
    mov r9d, r8d
    neg r9d                         ; deltaRow
.row:
    mov r10d, r8d
    neg r10d                        ; deltaCol
.column:
    mov eax, r9d
    or eax, r10d
    jz .done
    imul eax, r9d, LUMA_W
    add eax, r10d
    add eax, eax
    mov [ar_off + rcx * 4], eax
    inc ecx
    inc r10d
    cmp r10d, r8d
    jle .column
    inc r9d
    cmp r9d, 0
    jle .row
.done:
    mov [ar_count], ecx
    ret

; round2(eax, ecx = shift) then clipped to the grain range, added to esi
%macro GRAIN_ADD 0
    mov ecx, [GP(ar_shift)]
    mov edx, 1
    shl edx, cl
    shr edx, 1
    add eax, edx
    sar eax, cl
    add eax, esi
    cmp eax, [gr_min]
    cmovl eax, [gr_min]
    cmp eax, [gr_max]
    cmovg eax, [gr_max]
%endmacro

generate_grain:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r15d, [GP(seed)]
    lea rsi, [luma_grain]
    mov r8d, LUMA_W
    mov r9d, LUMA_H
    mov r10d, [GP(num_y)]
    call white_noise
    call ar_offsets

    mov r12d, 3                     ; y
.y:
    mov r13d, 3                     ; x
.x:
    imul ebx, r12d, LUMA_W
    add ebx, r13d
    add ebx, ebx                    ; byte offset
    xor eax, eax                    ; s
    xor ecx, ecx
    cmp ecx, [ar_count]
    jae .luma_sum
.tap:
    mov edx, ebx
    add edx, [ar_off + rcx * 4]
    movsx edx, word [luma_grain + rdx]
    movsx edi, byte [GP(ar_y) + rcx]
    imul edx, edi
    add eax, edx
    inc ecx
    cmp ecx, [ar_count]
    jb .tap
.luma_sum:
    movsx esi, word [luma_grain + rbx]
    GRAIN_ADD
    mov [luma_grain + rbx], ax
    inc r13d
    cmp r13d, LUMA_W - 3
    jb .x
    inc r12d
    cmp r12d, LUMA_H
    jb .y

    cmp dword [g_mono], 0
    jne .done
    mov eax, 82
    mov ecx, 73
    cmp dword [g_sub_x], 0
    je .wide
    mov eax, 44
.wide:
    cmp dword [g_sub_y], 0
    je .tall
    mov ecx, 38
.tall:
    mov [gr_chroma_w], eax
    mov [gr_chroma_h], ecx

    mov r15d, [GP(seed)]
    xor r15d, 0xb524
    lea rsi, [cb_grain]
    mov r8d, [gr_chroma_w]
    mov r9d, [gr_chroma_h]
    mov r10d, [GP(num_cb)]
    or r10d, [GP(from_luma)]
    call white_noise
    mov r15d, [GP(seed)]
    xor r15d, 0x49d8
    lea rsi, [cr_grain]
    mov r8d, [gr_chroma_w]
    mov r9d, [gr_chroma_h]
    mov r10d, [GP(num_cr)]
    or r10d, [GP(from_luma)]
    call white_noise

    mov r12d, 3                     ; y
.cy:
    mov r13d, 3                     ; x
.cx:
    imul ebx, r12d, LUMA_W
    add ebx, r13d
    add ebx, ebx
    xor r14d, r14d                  ; the average luma grain here
    cmp dword [GP(num_y)], 0
    je .no_luma
    mov r8d, r13d
    sub r8d, 3
    mov ecx, [g_sub_x]
    shl r8d, cl
    add r8d, 3                      ; lumaX
    mov r9d, r12d
    sub r9d, 3
    mov ecx, [g_sub_y]
    shl r9d, cl
    add r9d, 3                      ; lumaY
    xor r10d, r10d                  ; i
.li:
    xor r11d, r11d                  ; j
.lj:
    lea eax, [r9 + r10]
    imul eax, eax, LUMA_W
    add eax, r8d
    add eax, r11d
    movsx eax, word [luma_grain + rax * 2]
    add r14d, eax
    inc r11d
    cmp r11d, [g_sub_x]
    jbe .lj
    inc r10d
    cmp r10d, [g_sub_y]
    jbe .li
    mov ecx, [g_sub_x]
    add ecx, [g_sub_y]
    mov eax, 1
    shl eax, cl
    shr eax, 1
    add r14d, eax
    sar r14d, cl
.no_luma:
%macro CHROMA_AR 2                  ; array, coefficients
    xor eax, eax
    xor ecx, ecx
    cmp ecx, [ar_count]
    jae %%sum
%%tap:
    mov edx, ebx
    add edx, [ar_off + rcx * 4]
    movsx edx, word [%1 + rdx]
    movsx edi, byte [%2 + rcx]
    imul edx, edi
    add eax, edx
    inc ecx
    cmp ecx, [ar_count]
    jb %%tap
%%sum:
    cmp dword [GP(num_y)], 0
    je %%no_luma
    movsx edi, byte [%2 + rcx]      ; the coefficient of the luma grain
    imul edi, r14d
    add eax, edi
%%no_luma:
    movsx esi, word [%1 + rbx]
    GRAIN_ADD
    mov [%1 + rbx], ax
%endmacro
    CHROMA_AR cb_grain, GP(ar_cb)
    CHROMA_AR cr_grain, GP(ar_cr)
    inc r13d
    mov eax, [gr_chroma_w]
    sub eax, 3
    cmp r13d, eax
    jb .cx
    inc r12d
    cmp r12d, [gr_chroma_h]
    jb .cy
.done:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; scaling_init(ebx = plane): its piecewise linear table
scaling_init:
    push rbx
    push r12
    push r13
    push r14
    push r15
    imul eax, ebx, 256
    lea r12, [scaling_lut + rax]
    ; the points this plane follows
    lea rsi, [GP(y_points)]
    mov r13d, [GP(num_y)]
    test ebx, ebx
    jz .points
    cmp dword [GP(from_luma)], 0
    jne .points
    lea rsi, [GP(cb_points)]
    mov r13d, [GP(num_cb)]
    cmp ebx, 1
    je .points
    lea rsi, [GP(cr_points)]
    mov r13d, [GP(num_cr)]
.points:
    mov rdi, r12
    xor eax, eax
    mov ecx, 256
    rep stosb
    test r13d, r13d
    jz .done
    ; before the first point
    movzx eax, byte [rsi + 1]
    movzx ecx, byte [rsi]
    mov rdi, r12
    rep stosb
    xor r14d, r14d                  ; i
.segment:
    lea eax, [r14 + 1]
    cmp eax, r13d
    jae .last
    movzx r8d, byte [rsi + r14 * 2]         ; x of i
    movzx r9d, byte [rsi + r14 * 2 + 1]     ; y of i
    movzx r10d, byte [rsi + r14 * 2 + 2]
    movzx r11d, byte [rsi + r14 * 2 + 3]
    sub r10d, r8d                           ; deltaX
    jle m_fail                              ; the points must increase
    sub r11d, r9d                           ; deltaY
    mov eax, r10d
    shr eax, 1
    add eax, 65536
    xor edx, edx
    div r10d
    imul r11d, eax                          ; delta
    xor ecx, ecx
    mov r15d, 32768                         ; x * delta + 32768
.fill:
    mov eax, r15d
    sar eax, 16
    add eax, r9d
    lea edx, [r8 + rcx]
    mov [r12 + rdx], al
    add r15d, r11d
    inc ecx
    cmp ecx, r10d
    jb .fill
    inc r14d
    jmp .segment
.last:
    movzx ecx, byte [rsi + r14 * 2]
    movzx eax, byte [rsi + r14 * 2 + 1]
    lea rdi, [r12 + rcx]
    neg ecx
    add ecx, 256
    rep stosb
.done:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; scale(eax = sample, r8 = the plane's table) -> eax. Uses ecx, edx.
scale:
    mov ecx, [gr_bdshift]
    mov edx, eax
    shr edx, cl                     ; x
    cmp ecx, 0
    je .direct
    cmp edx, 255
    je .direct
    push rbx
    mov ebx, 1
    shl ebx, cl
    dec ebx
    and ebx, eax                    ; rem
    movzx eax, byte [r8 + rdx + 1]
    movzx edx, byte [r8 + rdx]
    sub eax, edx
    imul eax, ebx
    mov ebx, 1
    shl ebx, cl
    shr ebx, 1
    add eax, ebx
    sar eax, cl
    add eax, edx
    pop rbx
    ret
.direct:
    movzx eax, byte [r8 + rdx]
    ret

; -- the noise of one stripe ---------------------------------------------------

; stripe_block(ebx = plane): the 32x32 grain block of this plane at block_x
; into stripe_cur, its left edge blended with the block before
stripe_block:
    push rbx
    push r12
    push r13
    push r14
    push r15
    xor r8d, r8d                    ; subX
    xor r9d, r9d                    ; subY
    lea rsi, [luma_grain]
    test ebx, ebx
    jz .source
    mov r8d, [g_sub_x]
    mov r9d, [g_sub_y]
    lea rsi, [cb_grain]
    cmp ebx, 1
    je .source
    lea rsi, [cr_grain]
.source:
    mov eax, [offset_x]
    lea r10d, [rax * 2 + 9]
    test r8d, r8d
    jz .ox
    lea r10d, [rax + 6]
.ox:
    mov eax, [offset_y]
    lea r11d, [rax * 2 + 9]
    test r9d, r9d
    jz .oy
    lea r11d, [rax + 6]
.oy:
    imul eax, r11d, LUMA_W
    add eax, r10d
    lea rsi, [rsi + rax * 2]        ; the block in the grain array
    mov rdi, [stripe_cur + rbx * 8]
    mov eax, [block_x]
    mov ecx, r8d
    mov edx, 2
    shr edx, cl                     ; x * 2 or x
    imul eax, edx
    lea rdi, [rdi + rax * 2]
    mov r12d, 34
    mov ecx, r9d
    shr r12d, cl                    ; rows
    mov r13d, 34
    mov ecx, r8d
    shr r13d, cl                    ; columns
    mov r14d, [gr_stride]
    add r14, r14
    ; columns blended with the block to the left
    xor r15d, r15d
    cmp dword [GP(overlap)], 0
    je .rows
    cmp dword [block_x], 0
    je .rows
    mov r15d, 2
    test r8d, r8d
    jz .rows
    mov r15d, 1
.rows:
    xor ecx, ecx                    ; j
.column:
    movsx eax, word [rsi + rcx * 2]
    cmp ecx, r15d
    jae .store
    movsx edx, word [rdi + rcx * 2]         ; old
    test r8d, r8d
    jnz .half
    mov ebx, 27
    mov r10d, 17
    test ecx, ecx
    jz .blend
    xchg ebx, r10d
    jmp .blend
.half:
    mov ebx, 23
    mov r10d, 22
.blend:
    imul edx, ebx
    imul eax, r10d
    add eax, edx
    add eax, 16
    sar eax, 5
    cmp eax, [gr_min]
    cmovl eax, [gr_min]
    cmp eax, [gr_max]
    cmovg eax, [gr_max]
.store:
    mov [rdi + rcx * 2], ax
    inc ecx
    cmp ecx, r13d
    jb .column
    add rsi, LUMA_W * 2
    add rdi, r14
    dec r12d
    jnz .rows
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; noise_line(ebx = plane, r12d = line within the stripe, r13d = subY,
;            r14d = samples): into noise_row, blended with the stripe above
noise_line:
    mov eax, [gr_stride]
    imul eax, r12d
    mov rsi, [stripe_cur + rbx * 8]
    lea rsi, [rsi + rax * 2]
    mov rdi, [noise_row]
    ; which weights, if any
    xor r8d, r8d                    ; old's
    cmp dword [GP(overlap)], 0
    je .copy
    cmp dword [gr_num], 0
    je .copy
    test r13d, r13d
    jnz .halved
    cmp r12d, 2
    jae .copy
    mov r8d, 27
    mov r9d, 17
    mov r10d, 32
    test r12d, r12d
    jz .blend
    xchg r8d, r9d
    jmp .blend
.halved:
    test r12d, r12d
    jnz .copy
    mov r8d, 23
    mov r9d, 22
    mov r10d, 16
.blend:
    add r10d, r12d                  ; the same line of the stripe above
    imul r10d, [gr_stride]
    mov rdx, [stripe_prev + rbx * 8]
    lea rdx, [rdx + r10 * 2]
    xor ecx, ecx
.mix:
    movsx eax, word [rsi + rcx * 2]
    imul eax, r9d
    movsx r11d, word [rdx + rcx * 2]
    imul r11d, r8d
    add eax, r11d
    add eax, 16
    sar eax, 5
    cmp eax, [gr_min]
    cmovl eax, [gr_min]
    cmp eax, [gr_max]
    cmovg eax, [gr_max]
    mov [rdi + rcx * 2], ax
    inc ecx
    cmp ecx, r14d
    jb .mix
    ret
.copy:
    xor ecx, ecx
.plain:
    mov ax, [rsi + rcx * 2]
    mov [rdi + rcx * 2], ax
    inc ecx
    cmp ecx, r14d
    jb .plain
    ret

; -- adding it ------------------------------------------------------------------

; noisy(edi = orig, esi = the value that selects the strength, r8 = table,
;       ecx = index of the noise, r9d = largest result) -> eax
%macro NOISY 0
    mov eax, esi
    push rcx
    call scale
    pop rcx
    mov rdx, [noise_row]
    movsx edx, word [rdx + rcx * 2]
    imul eax, edx                   ; scale * noise
    push rcx
    mov ecx, [GP(scaling_shift)]
    mov edx, 1
    shl edx, cl
    shr edx, 1
    add eax, edx
    sar eax, cl
    pop rcx
    add eax, edi
    cmp eax, [min_value]
    cmovl eax, [min_value]
    cmp eax, r9d
    cmovg eax, r9d
%endmacro

; chroma_line(ebx = plane, r12d = chroma line of the picture)
chroma_line:
    push r13
    push r14
    push r15
    ; does this plane get noise?
    mov eax, [GP(from_luma)]
    cmp ebx, 1
    jne .cr
    or eax, [GP(num_cb)]
    jmp .any
.cr:
    or eax, [GP(num_cr)]
.any:
    jz .done
    mov r13d, [GP(cb_mult)]
    mov r14d, [GP(cb_luma_mult)]
    mov r15d, [GP(cb_offset)]
    cmp ebx, 1
    je .mults
    mov r13d, [GP(cr_mult)]
    mov r14d, [GP(cr_luma_mult)]
    mov r15d, [GP(cr_offset)]
.mults:
    sub r13d, 128
    sub r14d, 128
    sub r15d, 256
    mov ecx, [gr_bdshift]
    shl r15d, cl
    ; the lines
    mov eax, [g_stride + rbx * 4]
    imul eax, r12d
    mov r10, [g_plane + rbx * 8]
    lea r10, [r10 + rax * 2]        ; this chroma line
    mov eax, r12d
    mov ecx, [g_sub_y]
    shl eax, cl
    mov ecx, [gr_h]
    dec ecx
    cmp eax, ecx
    cmova eax, ecx                  ; lumaY
    imul eax, [g_stride]
    mov r11, [g_plane]
    lea r11, [r11 + rax * 2]        ; the luma line beside it
    imul eax, ebx, 256
    lea r8, [scaling_lut + rax]
    mov r9d, [max_chroma]
    xor ecx, ecx                    ; x
.x:
    mov eax, ecx
    cmp dword [g_sub_x], 0
    je .full
    add eax, eax                    ; lumaX
    lea edx, [rax + 1]
    mov esi, [gr_w]
    dec esi
    cmp edx, esi
    cmova edx, esi
    movzx eax, word [r11 + rax * 2]
    movzx edx, word [r11 + rdx * 2]
    lea esi, [rax + rdx + 1]
    shr esi, 1                      ; averageLuma
    jmp .merged
.full:
    movzx esi, word [r11 + rax * 2]
.merged:
    movzx edi, word [r10 + rcx * 2] ; orig
    cmp dword [GP(from_luma)], 0
    jne .add
    imul esi, r14d
    mov eax, edi
    imul eax, r13d
    add eax, esi
    sar eax, 6
    add eax, r15d
    jns .low
    xor eax, eax
.low:
    cmp eax, [gr_pmax]
    cmovg eax, [gr_pmax]
    mov esi, eax
.add:
    NOISY
    mov [r10 + rcx * 2], ax
    inc ecx
    cmp ecx, [gr_chroma_w]
    jb .x
.done:
    pop r15
    pop r14
    pop r13
    ret

; luma_line(r12d = luma line of the picture)
luma_line:
    mov eax, [g_stride]
    imul eax, r12d
    mov r10, [g_plane]
    lea r10, [r10 + rax * 2]
    lea r8, [scaling_lut]
    mov r9d, [max_luma]
    xor ecx, ecx
.x:
    movzx edi, word [r10 + rcx * 2]
    mov esi, edi
    NOISY
    mov [r10 + rcx * 2], ax
    inc ecx
    cmp ecx, [gr_w]
    jb .x
    ret

; ---------------------------------------------------------------------------
av1_film_grain:
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    mov eax, [g_upscaled_w]
    mov [gr_w], eax
    mov eax, [g_frame_h]
    mov [gr_h], eax
    mov ecx, [g_bitdepth]
    sub ecx, 8
    mov [gr_bdshift], ecx
    mov eax, 128
    shl eax, cl
    mov [gr_center], eax
    mov edx, eax
    neg edx
    mov [gr_min], edx
    mov edx, 256
    shl edx, cl
    lea esi, [rdx - 1]
    mov [gr_pmax], esi
    sub edx, eax
    dec edx
    mov [gr_max], edx
    ; the range of the result
    mov dword [min_value], 0
    mov [max_luma], esi
    mov [max_chroma], esi
    cmp dword [GP(clip)], 0
    je .range
    mov eax, 16
    shl eax, cl
    mov [min_value], eax
    mov eax, 235
    shl eax, cl
    mov [max_luma], eax
    cmp dword [g_matrix], 0         ; MC_IDENTITY
    je .same
    mov eax, 240
    shl eax, cl
.same:
    mov [max_chroma], eax
.range:
    call generate_grain
    xor ebx, ebx
.tables:
    call scaling_init
    inc ebx
    cmp ebx, [g_planes]
    jb .tables

    mov eax, [gr_w]
    add eax, 96
    mov [gr_stride], eax
    xor ebx, ebx
.buffers:
    imul edi, dword [gr_stride], 34 * 2
    call m_alloc
    mov [stripe_cur + rbx * 8], rax
    imul edi, dword [gr_stride], 34 * 2
    call m_alloc
    mov [stripe_prev + rbx * 8], rax
    inc ebx
    cmp ebx, 3
    jb .buffers
    imul edi, dword [gr_stride], 2
    call m_alloc
    mov [noise_row], rax

    mov dword [gr_num], 0
.stripe:
    mov eax, [gr_num]
    mov ecx, eax
    shl ecx, 4                      ; y in half luma lines
    mov edx, [gr_h]
    inc edx
    shr edx, 1
    cmp ecx, edx
    jae .done
    ; the stripe's random sequence
    imul ecx, eax, 37
    add ecx, 178
    and ecx, 255
    shl ecx, 8
    imul eax, eax, 173
    add eax, 105
    and eax, 255
    xor eax, ecx
    xor eax, [GP(seed)]
    mov r15d, eax
    xor r14d, r14d                  ; x in half luma columns
.block:
    mov eax, [gr_w]
    inc eax
    shr eax, 1
    cmp r14d, eax
    jae .blocks_done
    mov edi, 8
    call get_random
    mov ecx, eax
    shr ecx, 4
    mov [offset_x], ecx
    and eax, 15
    mov [offset_y], eax
    mov [block_x], r14d
    xor ebx, ebx
.block_plane:
    call stripe_block
    inc ebx
    cmp ebx, [g_planes]
    jb .block_plane
    add r14d, 16
    jmp .block
.blocks_done:

    ; chroma first: it reads the luma as it was
    cmp dword [g_planes], 1
    je .luma
    mov ebx, 1
.chroma:
    mov r13d, [g_sub_y]
    mov eax, [gr_w]
    add eax, [g_sub_x]
    mov ecx, [g_sub_x]
    shr eax, cl
    mov [gr_chroma_w], eax
    mov r14d, eax                   ; samples
    mov ecx, 5
    sub ecx, r13d
    mov r15d, [gr_num]
    shl r15d, cl                    ; first line of the stripe
    mov eax, 32
    mov ecx, r13d
    shr eax, cl
    mov ebp, eax                    ; lines in a stripe
    xor r12d, r12d
.chroma_row:
    mov eax, [gr_h]
    add eax, [g_sub_y]
    mov ecx, [g_sub_y]
    shr eax, cl
    mov ecx, r15d
    add ecx, r12d
    cmp ecx, eax
    jae .chroma_next
    call noise_line
    push r12
    add r12d, r15d
    call chroma_line
    pop r12
    inc r12d
    cmp r12d, ebp
    jb .chroma_row
.chroma_next:
    inc ebx
    cmp ebx, 3
    jb .chroma

.luma:
    cmp dword [GP(num_y)], 0
    je .swap
    xor ebx, ebx
    xor r13d, r13d
    mov r14d, [gr_w]
    mov r15d, [gr_num]
    shl r15d, 5
    xor r12d, r12d
.luma_row:
    mov eax, r15d
    add eax, r12d
    cmp eax, [gr_h]
    jae .swap
    call noise_line
    push r12
    add r12d, r15d
    call luma_line
    pop r12
    inc r12d
    cmp r12d, 32
    jb .luma_row
.swap:
    xor ebx, ebx
.planes:
    mov rax, [stripe_cur + rbx * 8]
    mov rcx, [stripe_prev + rbx * 8]
    mov [stripe_cur + rbx * 8], rcx
    mov [stripe_prev + rbx * 8], rax
    inc ebx
    cmp ebx, 3
    jb .planes
    inc dword [gr_num]
    jmp .stripe
.done:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret
