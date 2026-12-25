; VP8 key frames (RFC 6386), which are all the lossy pictures WebP holds, with
; the output libwebp gives: its loop filter order, its smooth chroma upsampling
; and its BT.601 conversion.
;
;   vp8_decode(data, len) -> eax = width, edx = height
;   vp8_to_rgba(dst, stride)      the decoded picture as opaque RGBA
;
; Planes carry a border: 127 above the picture, 129 to its left, and room to
; the right for the pixels a 4x4 prediction looks at.

%include "macros.inc"
%include "media.inc"

extern m_fail, m_alloc
extern vp8_pred4, vp8_pred_block, vp8_idct_add, vp8_iwht
extern vp8_coeffs_default, vp8_coeffs_update, vp8_bmodes_proba
extern vp8_dc_table, vp8_ac_table

struc BOOL
    .ptr    resq 1
    .end    resq 1
    .value  resq 1
    .range  resq 1
    .count  resq 1
endstruc

%define PROBS_SIZE (4 * 8 * 3 * 11)

section .bss align=16
br_header:      resb BOOL_size
br_parts:       resb BOOL_size * 8
part_mask:      resq 1

width:          resd 1
height:         resd 1
mb_w:           resd 1
mb_h:           resd 1

seg_on:         resd 1
seg_map:        resd 1
seg_absolute:   resd 1
seg_quant:      resd 4
seg_filter:     resd 4
seg_probs:      resb 4

filter_simple:  resd 1
filter_level:   resd 1
sharpness:      resd 1
delta_on:       resd 1
ref_delta:      resd 4
mode_delta:     resd 4

; per segment: y1 dc, y1 ac, y2 dc, y2 ac, uv dc, uv ac
matrices:       resw 6 * 4

probs:          resb PROBS_SIZE
skip_on:        resd 1
skip_prob:      resd 1

; planes, each pointing at its pixel (0, 0)
y_plane:        resq 1
u_plane:        resq 1
v_plane:        resq 1
y_stride:       resq 1
uv_stride:      resq 1

top_modes:      resq 1                  ; 4 per macroblock column
top_nz:         resq 1                  ; 9 per column: 4 y, 2 u, 2 v, 1 y2
left_modes:     resb 4
left_nz:        resb 9
filter_info:    resq 1                  ; 4 bytes per macroblock

mb_x:           resd 1
mb_y:           resd 1
seg_id:         resd 1
skip:           resd 1
is_4x4:         resd 1
y_mode:         resd 1
uv_mode:        resd 1
non_zero:       resd 1
sub_modes:      resb 16
coefs:          resw 384                ; 16 y, 4 u, 4 v blocks
y2_coefs:       resw 16

f_ilevel:       resd 1
f_hev:          resd 1

section .rodata
bands:  db 0, 1, 2, 3, 6, 4, 5, 6, 6, 6, 6, 6, 6, 6, 6, 7, 0
zigzag: db 0, 1, 4, 8, 5, 2, 3, 6, 9, 12, 13, 10, 7, 11, 14, 15
cat3:   db 173, 148, 140, 0
cat4:   db 176, 155, 140, 135, 0
cat5:   db 180, 157, 141, 134, 130, 0
cat6:   db 254, 254, 243, 230, 196, 177, 153, 140, 133, 130, 129, 0

section .data.rel.ro align=8
categories: dq cat3, cat4, cat5, cat6

section .text

; bool_init(rdi = decoder, rsi = data, rdx = length)
bool_init:
    add rdx, rsi
    mov [rdi + BOOL.end], rdx
    xor eax, eax
    xor ecx, ecx
.load:
    shl eax, 8
    cmp rsi, rdx
    jae .past
    mov al, [rsi]
    inc rsi
.past:
    inc ecx
    cmp ecx, 2
    jb .load
    mov [rdi + BOOL.value], rax
    mov [rdi + BOOL.ptr], rsi
    mov qword [rdi + BOOL.range], 255
    mov qword [rdi + BOOL.count], 0
    ret

; bool_get(r15 = decoder, esi = probability) -> eax = bit
; clobbers rcx, rdx, r8
bool_get:
    mov eax, [r15 + BOOL.range]
    dec eax
    imul eax, esi
    shr eax, 8
    inc eax                         ; where the zeros end
    mov edx, eax
    shl edx, 8
    mov r8d, [r15 + BOOL.value]
    cmp r8d, edx
    jb .zero
    sub r8d, edx
    mov edx, [r15 + BOOL.range]
    sub edx, eax
    mov eax, 1
    jmp .normalize
.zero:
    mov edx, eax
    xor eax, eax
.normalize:
    ; edx = range, r8d = value
    bsr ecx, edx
    xor ecx, 7                      ; 7 - the top bit
    shl edx, cl
    shl r8d, cl
    mov [r15 + BOOL.range], rdx
    add ecx, [r15 + BOOL.count]
    cmp ecx, 8
    jb .kept
    sub ecx, 8
    mov rdx, [r15 + BOOL.ptr]
    cmp rdx, [r15 + BOOL.end]
    jae .kept
    movzx edx, byte [rdx]
    inc qword [r15 + BOOL.ptr]
    shl edx, cl
    or r8d, edx
.kept:
    mov [r15 + BOOL.count], rcx
    mov [r15 + BOOL.value], r8
    ret

; literal(edi = bits) -> eax, most significant first. Keeps rsi.
literal:
    push rsi
    xor r9d, r9d
    mov r10d, edi
    mov esi, 128
.bit:
    call bool_get
    lea r9d, [r9 * 2 + rax]
    dec r10d
    jnz .bit
    mov eax, r9d
    pop rsi
    ret

flag:
    mov edi, 1
    jmp literal

; signed_value(edi = bits) -> eax: a magnitude, then a sign
signed_value:
    call literal
    push rax
    call flag
    test eax, eax
    pop rax
    jz .out
    neg eax
.out:
    ret

; optional_signed(edi = bits) -> eax: a flag, then a signed value if set
optional_signed:
    push rdi
    call flag
    pop rdi
    test eax, eax
    jz .out
    call signed_value
.out:
    ret

parse_segments:
    push rbx
    mov dword [seg_map], 0
    mov dword [seg_absolute], 1
    call flag
    mov [seg_on], eax
    test eax, eax
    jz .out
    call flag
    mov [seg_map], eax
    call flag
    test eax, eax
    jz .map
    call flag
    mov [seg_absolute], eax
    xor ebx, ebx
.quant:
    mov edi, 7
    call optional_signed
    mov [seg_quant + rbx * 4], eax
    inc ebx
    cmp ebx, 4
    jb .quant
    xor ebx, ebx
.strength:
    mov edi, 6
    call optional_signed
    mov [seg_filter + rbx * 4], eax
    inc ebx
    cmp ebx, 4
    jb .strength
.map:
    cmp dword [seg_map], 0
    je .out
    xor ebx, ebx
.prob:
    call flag
    test eax, eax
    mov eax, 255
    jz .store
    mov edi, 8
    call literal
.store:
    mov [seg_probs + rbx], al
    inc ebx
    cmp ebx, 3
    jb .prob
.out:
    pop rbx
    ret

parse_filter:
    push rbx
    call flag
    mov [filter_simple], eax
    mov edi, 6
    call literal
    mov [filter_level], eax
    mov edi, 3
    call literal
    mov [sharpness], eax
    call flag
    mov [delta_on], eax
    test eax, eax
    jz .out
    call flag
    test eax, eax
    jz .out
    xor ebx, ebx
.ref:
    call flag
    test eax, eax
    jz .ref_kept
    mov edi, 6
    call signed_value
    mov [ref_delta + rbx * 4], eax
.ref_kept:
    inc ebx
    cmp ebx, 4
    jb .ref
    xor ebx, ebx
.mode:
    call flag
    test eax, eax
    jz .mode_kept
    mov edi, 6
    call signed_value
    mov [mode_delta + rbx * 4], eax
.mode_kept:
    inc ebx
    cmp ebx, 4
    jb .mode
.out:
    pop rbx
    ret

; table_at(eax = index, ecx = highest) -> eax clamped to 0..ecx
%macro CLAMP 1
    xor edx, edx
    test eax, eax
    cmovs eax, edx
    mov edx, %1
    cmp eax, edx
    cmovg eax, edx
%endmacro

; the quantizers of the four segments
parse_quant:
    push rbx
    push r12
    push r13
    push r14
    push rbp
    sub rsp, 32
    mov edi, 7
    call literal
    mov ebp, eax                    ; the base index
    xor ebx, ebx
.delta:
    mov edi, 4
    call optional_signed
    mov [rsp + rbx * 4], eax        ; y1 dc, y2 dc, y2 ac, uv dc, uv ac
    inc ebx
    cmp ebx, 5
    jb .delta

    xor r12d, r12d                  ; segment
.segment:
    mov r13d, ebp
    cmp dword [seg_on], 0
    je .have_q
    mov r13d, [seg_quant + r12 * 4]
    cmp dword [seg_absolute], 0
    jne .have_q
    add r13d, ebp
.have_q:
    lea r14, [r12 + r12 * 2]
    lea r14, [matrices + r14 * 4]
    lea r8, [vp8_dc_table]
    lea r9, [vp8_ac_table]

    mov eax, r13d
    add eax, [rsp]
    CLAMP 127
    mov ax, [r8 + rax * 2]
    mov [r14], ax
    mov eax, r13d
    CLAMP 127
    mov ax, [r9 + rax * 2]
    mov [r14 + 2], ax

    mov eax, r13d
    add eax, [rsp + 4]
    CLAMP 127
    movzx eax, word [r8 + rax * 2]
    add eax, eax
    mov [r14 + 4], ax
    mov eax, r13d
    add eax, [rsp + 8]
    CLAMP 127
    movzx eax, word [r9 + rax * 2]
    imul eax, eax, 101581           ; 155/100
    shr eax, 16
    cmp eax, 8
    jae .y2_ac
    mov eax, 8
.y2_ac:
    mov [r14 + 6], ax

    mov eax, r13d
    add eax, [rsp + 12]
    CLAMP 117
    mov ax, [r8 + rax * 2]
    mov [r14 + 8], ax
    mov eax, r13d
    add eax, [rsp + 16]
    CLAMP 127
    mov ax, [r9 + rax * 2]
    mov [r14 + 10], ax

    inc r12d
    cmp r12d, 4
    jb .segment
    add rsp, 32
    pop rbp
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

parse_probs:
    push rbx
    lea rsi, [vp8_coeffs_default]
    lea rdi, [probs]
    mov ecx, PROBS_SIZE
    rep movsb
    xor ebx, ebx
.prob:
    lea rax, [vp8_coeffs_update]
    movzx esi, byte [rax + rbx]
    call bool_get
    test eax, eax
    jz .kept
    mov edi, 8
    call literal
    mov [probs + rbx], al
.kept:
    inc ebx
    cmp ebx, PROBS_SIZE
    jb .prob
    call flag
    mov [skip_on], eax
    test eax, eax
    jz .out
    mov edi, 8
    call literal
    mov [skip_prob], eax
.out:
    pop rbx
    ret

; plane(edi = block size) -> rax = the pixel (0, 0) of a new bordered plane,
; rdx = its stride
plane:
    push rbx
    push r12
    push r13
    mov r12d, edi
    mov ebx, [mb_w]
    imul ebx, r12d
    add ebx, 32                     ; stride
    mov r13d, [mb_h]
    imul r13d, r12d                 ; rows
    mov edi, r13d
    inc edi
    imul rdi, rbx
    add rdi, 32
    call m_alloc
    mov rdi, rax
    push rax
    mov al, 127
    mov ecx, ebx
    rep stosb
    pop rax
    lea rax, [rax + rbx + 1]
    ; the column to the left
    lea rdi, [rax - 1]
    mov ecx, r13d
.left:
    mov byte [rdi], 129
    add rdi, rbx
    dec ecx
    jnz .left
    mov rdx, rbx
    pop r13
    pop r12
    pop rbx
    ret

; large_value(r13 = probabilities) -> edi, a coefficient of 2 or more
%macro GET 1
    movzx esi, byte %1
    call bool_get
    test eax, eax
%endmacro

large_value:
    GET [r13 + 3]
    jnz .high
    GET [r13 + 4]
    mov edi, 2
    jz .out
    GET [r13 + 5]
    lea edi, [rax + 3]
    ret
.high:
    GET [r13 + 6]
    jnz .categories
    GET [r13 + 7]
    jnz .seven
    mov esi, 159
    call bool_get
    lea edi, [rax + 5]
    ret
.seven:
    mov esi, 165
    call bool_get
    lea edi, [rax * 2 + 7]
    mov esi, 145
    call bool_get
    add edi, eax
    ret
.categories:
    GET [r13 + 8]
    mov edi, eax                    ; bit 1
    movzx esi, byte [r13 + rax + 9]
    call bool_get
    lea edi, [rdi * 2 + rax]        ; the category
    push rbx
    push r12
    mov r12d, edi
    lea rax, [categories]
    mov rbx, [rax + rdi * 8]
    xor edi, edi
.extra:
    movzx esi, byte [rbx]
    test esi, esi
    jz .done
    call bool_get
    lea edi, [rdi * 2 + rax]
    inc rbx
    jmp .extra
.done:
    mov ecx, r12d
    mov eax, 8
    shl eax, cl
    lea edi, [rdi + rax + 3]
    pop r12
    pop rbx
.out:
    ret

; residual(rdi = 16 coefficients, esi = block type, edx = context, ecx = first
; position, r8 = dc and ac steps) -> eax = one past the last position read
residual:
    push rbx
    push rbp
    push r12
    push r13
    push r14
    mov r14, rdi
    mov rbp, r8
    mov r12d, ecx                   ; position
    imul eax, esi, 8 * 3 * 11
    lea rbx, [probs]
    add rbx, rax
    lea rax, [bands]
    movzx eax, byte [rax + r12]
    imul eax, eax, 33
    imul edx, edx, 11
    add eax, edx
    lea r13, [rbx + rax]
.next:
    cmp r12d, 16
    jae .full
    GET [r13]
    jz .done
.zeros:
    GET [r13 + 1]
    jnz .nonzero
    inc r12d
    cmp r12d, 16
    je .full
    lea rax, [bands]
    movzx eax, byte [rax + r12]
    imul eax, eax, 33
    lea r13, [rbx + rax]
    jmp .zeros
.nonzero:
    GET [r13 + 2]
    jnz .large
    mov edi, 1
    mov ecx, 11                     ; context 1
    jmp .have
.large:
    call large_value
    mov ecx, 22                     ; context 2
.have:
    lea rax, [bands]
    movzx eax, byte [rax + r12 + 1]
    imul eax, eax, 33
    add eax, ecx
    lea r13, [rbx + rax]
    mov esi, 128
    call bool_get
    test eax, eax
    jz .positive
    neg edi
.positive:
    xor eax, eax
    test r12d, r12d
    setnz al
    movsx eax, word [rbp + rax * 2]
    imul edi, eax
    lea rax, [zigzag]
    movzx eax, byte [rax + r12]
    mov [r14 + rax * 2], di
    inc r12d
    jmp .next
.full:
    mov eax, 16
    jmp .out
.done:
    mov eax, r12d
.out:
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

; the modes of the macroblock at mb_x, from the header partition
parse_modes:
    push rbx
    push r12
    push r13
    push r14
    push r15
    lea r15, [br_header]
    mov dword [seg_id], 0
    cmp dword [seg_map], 0
    je .no_map
    GET [seg_probs]
    jnz .upper
    GET [seg_probs + 1]
    mov [seg_id], eax
    jmp .no_map
.upper:
    GET [seg_probs + 2]
    add eax, 2
    mov [seg_id], eax
.no_map:
    mov dword [skip], 0
    cmp dword [skip_on], 0
    je .no_skip
    mov esi, [skip_prob]
    call bool_get
    mov [skip], eax
.no_skip:
    mov r12d, [mb_x]
    shl r12d, 2
    add r12, [top_modes]            ; the four modes above
    mov esi, 145
    call bool_get
    xor eax, 1
    mov [is_4x4], eax
    jnz .sub

    mov esi, 156
    call bool_get
    test eax, eax
    jz .dc_or_v
    mov esi, 128
    call bool_get
    test eax, eax
    mov ebx, 3                      ; H
    mov eax, 1                      ; TM
    cmovnz ebx, eax
    jmp .whole
.dc_or_v:
    mov esi, 163
    call bool_get
    test eax, eax
    mov ebx, 0                      ; DC
    mov eax, 2                      ; V
    cmovnz ebx, eax
.whole:
    mov [y_mode], ebx
    imul eax, ebx, 0x01010101
    mov [r12], eax
    mov [left_modes], eax
    jmp .chroma

.sub:
    xor r13d, r13d                  ; row
.sub_row:
    movzx ebx, byte [left_modes + r13]
    xor r14d, r14d                  ; column
.sub_column:
    ; 9 probabilities for this pair of neighbours
    movzx eax, byte [r12 + r14]
    imul eax, eax, 90
    lea edx, [rbx + rbx * 8]
    add eax, edx
    lea rdi, [vp8_bmodes_proba]
    add rdi, rax
    push rdi
    sub rsp, 8
%macro BMODE 2
    mov rdi, [rsp + 8]
    GET [rdi + %1]
    mov ebx, %2
%endmacro
    BMODE 0, 0
    jz .got
    BMODE 1, 1
    jz .got
    BMODE 2, 2
    jz .got
    BMODE 3, 3
    jnz .right
    BMODE 4, 3
    jz .got
    BMODE 5, 4
    jz .got
    mov ebx, 5
    jmp .got
.right:
    BMODE 6, 6
    jz .got
    BMODE 7, 7
    jz .got
    BMODE 8, 8
    jz .got
    mov ebx, 9
.got:
    add rsp, 16
    mov [r12 + r14], bl
    lea eax, [r13 * 4 + r14]
    mov [sub_modes + rax], bl
    inc r14d
    cmp r14d, 4
    jb .sub_column
    mov [left_modes + r13], bl
    inc r13d
    cmp r13d, 4
    jb .sub_row

.chroma:
    mov dword [uv_mode], 0
    mov esi, 142
    call bool_get
    test eax, eax
    jz .out
    mov dword [uv_mode], 2
    mov esi, 114
    call bool_get
    test eax, eax
    jz .out
    mov esi, 183
    call bool_get
    test eax, eax
    mov ecx, 3
    mov edx, 1
    cmovnz ecx, edx
    mov [uv_mode], ecx
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; the coefficients of the macroblock, from the token partition r15
parse_residuals:
    push rbx
    push r12
    push r13
    push r14
    push rbp
    lea rdi, [coefs]
    xor eax, eax
    mov ecx, (384 + 16) / 4
    rep stosq
    mov dword [non_zero], 0
    mov ebp, [mb_x]
    lea ebp, [rbp + rbp * 8]
    add rbp, [top_nz]               ; the nine flags above

    cmp dword [skip], 0
    jne .skipped

    mov eax, [seg_id]
    lea eax, [rax + rax * 2]
    lea r14, [matrices + rax * 4]
    xor r13d, r13d                  ; where luma coefficients start
    mov r12d, 3                     ; block type
    cmp dword [is_4x4], 0
    jne .luma
    lea rdi, [y2_coefs]
    mov esi, 1
    movzx edx, byte [rbp + 8]
    movzx eax, byte [left_nz + 8]
    add edx, eax
    xor ecx, ecx
    lea r8, [r14 + 4]
    call residual
    test eax, eax
    setnz al
    mov [rbp + 8], al
    mov [left_nz + 8], al
    lea rdi, [y2_coefs]
    lea rsi, [coefs]
    call vp8_iwht
    mov r13d, 1
    xor r12d, r12d

.luma:
    xor ebx, ebx                    ; block 0..15
.luma_block:
    mov eax, ebx
    shr eax, 2
    movzx edx, byte [left_nz + rax]
    mov eax, ebx
    and eax, 3
    movzx eax, byte [rbp + rax]
    add edx, eax
    mov edi, ebx
    shl edi, 5
    lea rdi, [coefs + rdi]
    push rdi
    sub rsp, 8
    mov esi, r12d
    mov ecx, r13d
    mov r8, r14
    call residual
    add rsp, 8
    pop rdi
    cmp eax, 1
    jle .luma_few
    mov dword [non_zero], 1
.luma_few:
    cmp word [rdi], 0
    je .luma_flag
    mov dword [non_zero], 1
.luma_flag:
    cmp eax, r13d
    seta al
    mov edx, ebx
    shr edx, 2
    mov [left_nz + rdx], al
    mov edx, ebx
    and edx, 3
    mov [rbp + rdx], al
    inc ebx
    cmp ebx, 16
    jb .luma_block

    xor ebx, ebx                    ; chroma block 0..7: u then v, 2x2 each
.chroma_block:
    ; flags 4..7: the plane, then the row or column within it
    mov eax, ebx
    shr eax, 1
    mov r12d, eax                   ; 0, 1 for u rows, 2, 3 for v rows
    and eax, 2
    mov r13d, ebx
    and r13d, 1
    add r13d, eax                   ; column flag
    add r13d, 4
    add r12d, 4                     ; row flag
    movzx edx, byte [left_nz + r12]
    movzx eax, byte [rbp + r13]
    add edx, eax
    lea edi, [rbx + 16]
    shl edi, 5
    lea rdi, [coefs + rdi]
    push rdi
    sub rsp, 8
    mov esi, 2
    xor ecx, ecx
    lea r8, [r14 + 8]
    call residual
    add rsp, 8
    pop rdi
    cmp eax, 1
    jle .chroma_few
    mov dword [non_zero], 1
.chroma_few:
    cmp word [rdi], 0
    je .chroma_flag
    mov dword [non_zero], 1
.chroma_flag:
    test eax, eax
    setnz al
    mov [left_nz + r12], al
    mov [rbp + r13], al
    inc ebx
    cmp ebx, 8
    jb .chroma_block
    jmp .out

.skipped:
    xor eax, eax
    mov [rbp], rax
    mov [left_nz], rax
    cmp dword [is_4x4], 0
    jne .out
    mov [rbp + 8], al
    mov [left_nz + 8], al
.out:
    pop rbp
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; idct_if_any(rdi = dst, rsi = stride, rdx = coefficients)
idct_if_any:
    mov rax, [rdx]
    or rax, [rdx + 8]
    or rax, [rdx + 16]
    or rax, [rdx + 24]
    jz .out
    call vp8_idct_add
.out:
    ret

; predict the macroblock and add its residual
reconstruct:
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 16

    mov rsi, [y_stride]
    mov eax, [mb_y]
    shl eax, 4
    imul rax, rsi
    mov r12, [y_plane]
    add r12, rax
    mov eax, [mb_x]
    shl eax, 4
    add r12, rax                    ; the macroblock

    cmp dword [is_4x4], 0
    je .whole
    ; above and to the right of the macroblock, for the rightmost blocks
    mov r14, r12
    sub r14, rsi
    add r14, 16
    xor ebx, ebx
.sub_block:
    mov eax, ebx
    shr eax, 2
    shl eax, 2
    mov rsi, [y_stride]
    imul rax, rsi
    mov r13, r12
    add r13, rax
    mov eax, ebx
    and eax, 3
    lea r13, [r13 + rax * 4]        ; the block
    mov rcx, r14
    cmp eax, 3
    je .edge_block
    mov rcx, r13
    sub rcx, rsi
    add rcx, 4
.edge_block:
    mov rdi, r13
    movzx edx, byte [sub_modes + rbx]
    call vp8_pred4
    mov rdi, r13
    mov rsi, [y_stride]
    mov edx, ebx
    shl edx, 5
    lea rdx, [coefs + rdx]
    call idct_if_any
    inc ebx
    cmp ebx, 16
    jb .sub_block
    jmp .chroma

.whole:
    xor r8d, r8d
    cmp dword [mb_x], 0
    setne r8b
    cmp dword [mb_y], 0
    je .whole_avail
    or r8d, 2
.whole_avail:
    mov rdi, r12
    mov edx, [y_mode]
    mov ecx, 16
    call vp8_pred_block
    xor ebx, ebx
.whole_block:
    mov eax, ebx
    shr eax, 2
    shl eax, 2
    mov rsi, [y_stride]
    imul rax, rsi
    mov rdi, r12
    add rdi, rax
    mov eax, ebx
    and eax, 3
    lea rdi, [rdi + rax * 4]
    mov edx, ebx
    shl edx, 5
    lea rdx, [coefs + rdx]
    call idct_if_any
    inc ebx
    cmp ebx, 16
    jb .whole_block

.chroma:
    xor r15d, r15d                  ; plane
.plane:
    mov rsi, [uv_stride]
    mov eax, [mb_y]
    shl eax, 3
    imul rax, rsi
    mov r12, [u_plane]
    test r15d, r15d
    jz .have_plane
    mov r12, [v_plane]
.have_plane:
    add r12, rax
    mov eax, [mb_x]
    shl eax, 3
    add r12, rax
    xor r8d, r8d
    cmp dword [mb_x], 0
    setne r8b
    cmp dword [mb_y], 0
    je .uv_avail
    or r8d, 2
.uv_avail:
    mov rdi, r12
    mov edx, [uv_mode]
    mov ecx, 8
    call vp8_pred_block
    xor ebx, ebx
.uv_block:
    mov rsi, [uv_stride]
    mov eax, ebx
    shr eax, 1
    shl eax, 2
    imul rax, rsi
    mov rdi, r12
    add rdi, rax
    mov eax, ebx
    and eax, 1
    lea rdi, [rdi + rax * 4]
    mov eax, r15d
    shl eax, 2
    lea edx, [rax + rbx + 16]
    shl edx, 5
    lea rdx, [coefs + rdx]
    call idct_if_any
    inc ebx
    cmp ebx, 4
    jb .uv_block
    inc r15d
    cmp r15d, 2
    jb .plane

    add rsp, 16
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; how strongly the edges of this macroblock are to be smoothed
note_filter:
    mov eax, [mb_y]
    imul eax, [mb_w]
    add eax, [mb_x]
    mov r8, [filter_info]
    lea r8, [r8 + rax * 4]          ; limit, inner limit, hev threshold, inner
    cmp dword [filter_level], 0
    je .none
    mov eax, [filter_level]
    cmp dword [seg_on], 0
    je .base
    mov ecx, [seg_id]
    mov eax, [seg_filter + rcx * 4]
    cmp dword [seg_absolute], 0
    jne .base
    add eax, [filter_level]
.base:
    cmp dword [delta_on], 0
    je .level
    add eax, [ref_delta]
    cmp dword [is_4x4], 0
    je .level
    add eax, [mode_delta]
.level:
    CLAMP 63
    test eax, eax
    jz .none
    mov ecx, eax                    ; level
    mov edx, eax                    ; inner limit
    mov esi, [sharpness]
    test esi, esi
    jz .sharp_done
    shr edx, 1
    cmp esi, 4
    jbe .halved
    shr edx, 1
.halved:
    mov eax, 9
    sub eax, esi
    cmp edx, eax
    cmovg edx, eax
.sharp_done:
    cmp edx, 1
    jge .inner_ok
    mov edx, 1
.inner_ok:
    lea eax, [rcx * 2 + rdx]
    mov [r8], al
    mov [r8 + 1], dl
    xor eax, eax
    cmp ecx, 15
    setae al
    cmp ecx, 40
    jb .hev
    inc eax
.hev:
    mov [r8 + 2], al
    mov eax, [is_4x4]
    or eax, [non_zero]
    mov [r8 + 3], al
    ret
.none:
    mov dword [r8], 0
    ret

; |a - b| into eax, using edx
%macro ABSDIFF 2
    mov eax, %1
    sub eax, %2
    cdq
    xor eax, edx
    sub eax, edx
%endmacro

; eax clamped to -%1-1 .. %1
%macro SCLIP 1
    mov edx, %1
    cmp eax, edx
    cmovg eax, edx
    not edx
    cmp eax, edx
    cmovl eax, edx
%endmacro

%macro TO_PIXEL 2
    mov eax, %2
    xor edx, edx
    test eax, eax
    cmovs eax, edx
    mov edx, 255
    cmp eax, edx
    cmovg eax, edx
    mov %1, al
%endmacro

; filter_edge(rdi = first pixel past the edge, rsi = step across it, rdx =
; step along it, ecx = pixels, r8d = threshold, r9d = 0 simple, 1 macroblock
; edge, 2 inner edge), with f_ilevel and f_hev
filter_edge:
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    sub rsp, 48
    mov [rsp], rdx                  ; along
    mov [rsp + 8], ecx              ; left to do
    lea eax, [r8 * 2 + 1]
    mov [rsp + 12], eax
    mov [rsp + 16], r9d
    lea rbp, [rsi + rsi * 2]        ; three steps
    mov r11, rsi
    shl r11, 2
    neg r11                         ; four steps back
.pixel:
    lea rbx, [rdi + r11]
    movzx r12d, byte [rbx + rsi * 2] ; p1
    movzx r13d, byte [rbx + rbp]    ; p0
    movzx r14d, byte [rdi]          ; q0
    movzx r15d, byte [rdi + rsi]    ; q1

    ABSDIFF r13d, r14d
    lea ecx, [rax * 4]
    ABSDIFF r12d, r15d
    add ecx, eax
    cmp ecx, [rsp + 12]
    jg .next
    cmp dword [rsp + 16], 0
    je .two

    movzx r8d, byte [rbx + rsi]     ; p2
    movzx r9d, byte [rbx]           ; p3
    movzx r10d, byte [rdi + rsi * 2] ; q2
    mov ecx, [f_ilevel]
    ABSDIFF r9d, r8d
    cmp eax, ecx
    jg .next
    ABSDIFF r8d, r12d
    cmp eax, ecx
    jg .next
    ABSDIFF r10d, r15d
    cmp eax, ecx
    jg .next
    movzx r9d, byte [rdi + rbp]     ; q3
    ABSDIFF r9d, r10d
    cmp eax, ecx
    jg .next
    ; high edge variance?
    ABSDIFF r12d, r13d
    mov [rsp + 20], eax
    cmp eax, ecx
    jg .next
    ABSDIFF r15d, r14d
    cmp eax, ecx
    jg .next
    cmp eax, [f_hev]
    jg .two
    mov eax, [rsp + 20]
    cmp eax, [f_hev]
    jg .two
    cmp dword [rsp + 16], 2
    je .four

    ; six pixels: a macroblock edge
    mov eax, r12d
    sub eax, r15d
    SCLIP 127
    mov ecx, r14d
    sub ecx, r13d
    lea ecx, [rcx + rcx * 2]
    add eax, ecx
    SCLIP 127
    imul ecx, eax, 27
    add ecx, 63
    sar ecx, 7                      ; a1
    imul r9d, eax, 18
    add r9d, 63
    sar r9d, 7                      ; a2
    imul eax, eax, 9
    add eax, 63
    sar eax, 7                      ; a3
    add r8d, eax                    ; p2
    sub r10d, eax                   ; q2
    add r12d, r9d                   ; p1
    sub r15d, r9d                   ; q1
    add r13d, ecx                   ; p0
    sub r14d, ecx                   ; q0
    TO_PIXEL [rbx + rsi], r8d
    TO_PIXEL [rbx + rsi * 2], r12d
    TO_PIXEL [rbx + rbp], r13d
    TO_PIXEL [rdi], r14d
    TO_PIXEL [rdi + rsi], r15d
    TO_PIXEL [rdi + rsi * 2], r10d
    jmp .next

.four:
    mov eax, r14d
    sub eax, r13d
    lea eax, [rax + rax * 2]        ; a
    lea ecx, [rax + 4]
    add eax, 3
    sar eax, 3
    SCLIP 15
    add r13d, eax                   ; p0 + a2
    mov eax, ecx
    sar eax, 3
    SCLIP 15
    sub r14d, eax                   ; q0 - a1
    inc eax
    sar eax, 1                      ; a3
    add r12d, eax
    sub r15d, eax
    TO_PIXEL [rbx + rsi * 2], r12d
    TO_PIXEL [rbx + rbp], r13d
    TO_PIXEL [rdi], r14d
    TO_PIXEL [rdi + rsi], r15d
    jmp .next

.two:
    mov eax, r12d
    sub eax, r15d
    SCLIP 127
    mov ecx, r14d
    sub ecx, r13d
    lea ecx, [rcx + rcx * 2]
    add eax, ecx                    ; a
    lea ecx, [rax + 4]
    add eax, 3
    sar eax, 3
    SCLIP 15
    add r13d, eax
    mov eax, ecx
    sar eax, 3
    SCLIP 15
    sub r14d, eax
    TO_PIXEL [rbx + rbp], r13d
    TO_PIXEL [rdi], r14d
.next:
    add rdi, [rsp]
    dec dword [rsp + 8]
    jnz .pixel
    add rsp, 48
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

; macroblock at mb_x, mb_y: its left edge, inner vertical edges, top edge and
; inner horizontal edges, luma then chroma, as libwebp orders them
%macro EDGE 8                       ; plane, stride, offset, across, along, count, kind, extra
    mov rdi, %1
    add rdi, %3
    mov rsi, %4
    mov rdx, %5
    mov ecx, %6
    mov r9d, %7
    lea r8d, [rbx + %8]             ; a macroblock edge takes the larger one
    call filter_edge
%endmacro

filter_macroblock:
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    sub rsp, 8
    mov eax, [mb_y]
    imul eax, [mb_w]
    add eax, [mb_x]
    mov rcx, [filter_info]
    lea rcx, [rcx + rax * 4]
    movzx ebx, byte [rcx]           ; limit
    test ebx, ebx
    jz .out
    movzx eax, byte [rcx + 1]
    mov [f_ilevel], eax
    movzx eax, byte [rcx + 2]
    mov [f_hev], eax
    movzx ebp, byte [rcx + 3]       ; inner edges too

    mov r14, [y_stride]
    mov eax, [mb_y]
    shl eax, 4
    imul rax, r14
    mov r12d, [mb_x]
    shl r12d, 4
    add rax, r12
    mov r12, [y_plane]
    add r12, rax
    mov r15, [uv_stride]
    mov eax, [mb_y]
    shl eax, 3
    imul rax, r15
    mov r13d, [mb_x]
    shl r13d, 3
    add rax, r13
    mov r13, [u_plane]
    add r13, rax
    add rax, [v_plane]
    mov [rsp], rax                  ; v

    cmp dword [filter_simple], 0
    jne .simple

    cmp dword [mb_x], 0
    je .no_left
    EDGE r12, r14, 0, 1, r14, 16, 1, 4
    EDGE r13, r15, 0, 1, r15, 8, 1, 4
    mov r10, [rsp]
    EDGE r10, r15, 0, 1, r15, 8, 1, 4
.no_left:
    test ebp, ebp
    jz .no_inner_v
    EDGE r12, r14, 4, 1, r14, 16, 2, 0
    EDGE r12, r14, 8, 1, r14, 16, 2, 0
    EDGE r12, r14, 12, 1, r14, 16, 2, 0
    EDGE r13, r15, 4, 1, r15, 8, 2, 0
    mov r10, [rsp]
    EDGE r10, r15, 4, 1, r15, 8, 2, 0
.no_inner_v:
    cmp dword [mb_y], 0
    je .no_top
    EDGE r12, r14, 0, r14, 1, 16, 1, 4
    EDGE r13, r15, 0, r15, 1, 8, 1, 4
    mov r10, [rsp]
    EDGE r10, r15, 0, r15, 1, 8, 1, 4
.no_top:
    test ebp, ebp
    jz .out
    lea rax, [r14 * 4]
    EDGE r12, r14, rax, r14, 1, 16, 2, 0
    mov rax, r14
    shl rax, 3
    EDGE r12, r14, rax, r14, 1, 16, 2, 0
    lea rax, [r14 + r14 * 2]
    shl rax, 2
    EDGE r12, r14, rax, r14, 1, 16, 2, 0
    lea rax, [r15 * 4]
    EDGE r13, r15, rax, r15, 1, 8, 2, 0
    mov r10, [rsp]
    lea rax, [r15 * 4]
    EDGE r10, r15, rax, r15, 1, 8, 2, 0
    jmp .out

.simple:
    cmp dword [mb_x], 0
    je .simple_no_left
    EDGE r12, r14, 0, 1, r14, 16, 0, 4
.simple_no_left:
    test ebp, ebp
    jz .simple_no_inner_v
    EDGE r12, r14, 4, 1, r14, 16, 0, 0
    EDGE r12, r14, 8, 1, r14, 16, 0, 0
    EDGE r12, r14, 12, 1, r14, 16, 0, 0
.simple_no_inner_v:
    cmp dword [mb_y], 0
    je .simple_no_top
    EDGE r12, r14, 0, r14, 1, 16, 0, 4
.simple_no_top:
    test ebp, ebp
    jz .out
    lea rax, [r14 * 4]
    EDGE r12, r14, rax, r14, 1, 16, 0, 0
    mov rax, r14
    shl rax, 3
    EDGE r12, r14, rax, r14, 1, 16, 0, 0
    lea rax, [r14 + r14 * 2]
    shl rax, 2
    EDGE r12, r14, rax, r14, 1, 16, 0, 0
.out:
    add rsp, 8
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

; vp8_decode(rdi = data, rsi = length) -> eax = width, edx = height
FUNC vp8_decode
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    sub rsp, 8
    mov rbx, rdi
    mov r12, rsi                    ; length
    cmp r12, 10
    jb m_fail
    movzx eax, byte [rbx + 2]
    shl eax, 16
    mov ax, [rbx]
    test eax, 1                     ; key frames only
    jnz m_fail
    mov ecx, eax
    shr ecx, 1
    and ecx, 7
    cmp ecx, 3
    ja m_fail
    shr eax, 5
    mov r13d, eax                   ; the first partition's length
    cmp word [rbx + 3], 0x019d
    jne m_fail
    cmp byte [rbx + 5], 0x2a
    jne m_fail
    movzx eax, word [rbx + 6]
    and eax, 0x3fff
    jz m_fail
    mov [width], eax
    add eax, 15
    shr eax, 4
    mov [mb_w], eax
    movzx eax, word [rbx + 8]
    and eax, 0x3fff
    jz m_fail
    mov [height], eax
    add eax, 15
    shr eax, 4
    mov [mb_h], eax
    ; refuse before the planes are asked for
    mov eax, [width]
    mov ecx, [height]
    imul rax, rcx
    cmp rax, MEDIA_PIXELS_MAX
    ja m_fail

    sub r12, 10
    cmp r13, r12
    ja m_fail
    lea rdi, [br_header]
    lea rsi, [rbx + 10]
    mov rdx, r13
    call bool_init

    lea r15, [br_header]
    call flag                       ; colour space
    call flag                       ; clamping type
    xor eax, eax
    mov [seg_quant], rax
    mov [seg_quant + 8], rax
    mov [seg_filter], rax
    mov [seg_filter + 8], rax
    mov [ref_delta], rax
    mov [ref_delta + 8], rax
    mov [mode_delta], rax
    mov [mode_delta + 8], rax
    call parse_segments
    call parse_filter

    ; the token partitions
    mov edi, 2
    call literal
    mov ecx, eax
    mov eax, 1
    shl eax, cl
    dec eax
    mov [part_mask], rax
    lea r14, [rbx + 10]
    add r14, r13                    ; the table of sizes
    sub r12, r13                    ; bytes from there on
    lea rbp, [rax + rax * 2]        ; its length
    cmp r12, rbp
    jb m_fail
    sub r12, rbp
    add rbp, r14                    ; the first partition's bytes
    xor ebx, ebx
.partition:
    mov rdx, r12
    cmp rbx, [part_mask]
    je .last_part
    movzx edx, byte [r14 + 2]
    shl edx, 16
    mov dx, [r14]
    add r14, 3
    cmp rdx, r12
    cmova rdx, r12
.last_part:
    imul rdi, rbx, BOOL_size
    lea rdi, [br_parts + rdi]
    mov rsi, rbp
    add rbp, rdx
    sub r12, rdx
    call bool_init
    inc rbx
    cmp rbx, [part_mask]
    jbe .partition

    call parse_quant
    call flag                       ; keep the probabilities: one frame only
    call parse_probs

    mov edi, 16
    call plane
    mov [y_plane], rax
    mov [y_stride], rdx
    mov edi, 8
    call plane
    mov [u_plane], rax
    mov [uv_stride], rdx
    mov edi, 8
    call plane
    mov [v_plane], rax
    mov edi, [mb_w]
    shl edi, 2
    call m_alloc
    mov [top_modes], rax
    mov edi, [mb_w]
    imul edi, edi, 9
    call m_alloc
    mov [top_nz], rax
    mov edi, [mb_w]
    imul edi, [mb_h]
    shl rdi, 2
    call m_alloc
    mov [filter_info], rax

    mov dword [mb_y], 0
.row:
    mov dword [left_modes], 0
    xor eax, eax
    mov [left_nz], rax
    mov [left_nz + 8], al
    mov dword [mb_x], 0
.macroblock:
    call parse_modes
    mov eax, [mb_y]
    and eax, [part_mask]
    imul eax, eax, BOOL_size
    lea r15, [br_parts + rax]
    call parse_residuals
    call reconstruct
    call note_filter
    inc dword [mb_x]
    mov eax, [mb_x]
    cmp eax, [mb_w]
    jb .macroblock

    ; past the right edge, for the next row's 4x4 predictions
    mov rdx, [y_stride]
    mov eax, [mb_y]
    shl eax, 4
    add eax, 15
    imul rax, rdx
    add rax, [y_plane]
    mov ecx, [mb_w]
    shl ecx, 4
    movzx edx, byte [rax + rcx - 1]
    imul edx, edx, 0x01010101
    mov [rax + rcx], edx
    inc dword [mb_y]
    mov eax, [mb_y]
    cmp eax, [mb_h]
    jb .row

    mov dword [mb_y], 0
.filter_row:
    mov dword [mb_x], 0
.filter_block:
    call filter_macroblock
    inc dword [mb_x]
    mov eax, [mb_x]
    cmp eax, [mb_w]
    jb .filter_block
    inc dword [mb_y]
    mov eax, [mb_y]
    cmp eax, [mb_h]
    jb .filter_row

    mov eax, [width]
    mov edx, [height]
    add rsp, 8
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

; one channel of the chroma sample at this pixel: the four around it weighted
; 9 3 3 1 toward the nearest, in libwebp's rounding
%macro UPSAMPLE 3                   ; dst, near row, far row
    movzx %1, byte [%3 + r8]        ; far row, near column
    movzx eax, byte [%2 + r9]       ; near row, other column
    add %1, eax
    add %1, %1                      ; 2 (H + V)
    movzx eax, byte [%2 + r9]
    add %1, eax
    movzx eax, byte [%3 + r8]
    add %1, eax
    movzx eax, byte [%3 + r9]
    add %1, eax
    movzx eax, byte [%2 + r8]       ; nearest
    add %1, eax
    add %1, 8
    shr %1, 3
    add %1, eax
    shr %1, 1
%endmacro

%macro STORE_CHANNEL 1
    test eax, ~16383
    jz %%in
    sar eax, 31
    not eax
    and eax, 16383
%%in:
    shr eax, 6
    mov [rdi + %1], al
%endmacro

; vp8_to_rgba(rdi = destination, rsi = its stride in bytes)
FUNC vp8_to_rgba
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    sub rsp, 56
    mov [rsp], rdi
    mov [rsp + 8], rsi
    mov dword [rsp + 16], 0         ; y
.row:
    mov eax, [rsp + 16]
    mov ecx, eax
    shr ecx, 1                      ; near chroma row
    lea edx, [rcx + 1]
    test eax, 1
    jnz .far
    lea edx, [rcx - 1]
.far:
    test edx, edx
    cmovs edx, ecx
    mov eax, [height]
    inc eax
    shr eax, 1
    cmp edx, eax
    cmovae edx, ecx
    mov rax, [uv_stride]
    imul rcx, rax
    movsxd rdx, edx
    imul rdx, rax
    mov r12, [u_plane]
    lea r13, [r12 + rdx]            ; u far
    add r12, rcx                    ; u near
    mov r14, [v_plane]
    lea r15, [r14 + rdx]            ; v far
    add r14, rcx                    ; v near
    mov eax, [rsp + 16]
    imul rax, [y_stride]
    add rax, [y_plane]
    mov rbp, rax                    ; luma row
    mov rdi, [rsp]
    xor ebx, ebx                    ; x
.pixel:
    mov r8d, ebx
    shr r8d, 1                      ; near chroma column
    lea r9d, [r8 + 1]
    test ebx, 1
    jnz .other
    lea r9d, [r8 - 1]
.other:
    test r9d, r9d
    cmovs r9d, r8d
    mov eax, [width]
    inc eax
    shr eax, 1
    cmp r9d, eax
    cmovae r9d, r8d
    UPSAMPLE r10d, r12, r13         ; u
    UPSAMPLE r11d, r14, r15         ; v
    movzx ecx, byte [rbp + rbx]
    imul ecx, ecx, 19077
    shr ecx, 8                      ; the luma term

    imul eax, r11d, 26149
    shr eax, 8
    lea eax, [rax + rcx - 14234]
    STORE_CHANNEL 0
    imul eax, r10d, 6419
    shr eax, 8
    imul edx, r11d, 13320
    shr edx, 8
    add eax, edx
    mov edx, ecx
    sub edx, eax
    lea eax, [rdx + 8708]
    STORE_CHANNEL 1
    imul eax, r10d, 33050
    shr eax, 8
    lea eax, [rax + rcx - 17685]
    STORE_CHANNEL 2
    mov byte [rdi + 3], 255
    add rdi, 4
    inc ebx
    cmp ebx, [width]
    jb .pixel
    mov rax, [rsp + 8]
    add [rsp], rax
    inc dword [rsp + 16]
    mov eax, [rsp + 16]
    cmp eax, [height]
    jb .row
    add rsp, 56
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret
