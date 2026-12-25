; A VP8 key frame encoder (RFC 6386) for lossy WebP.
;
;   vp8_encode(rgba, width, height, quality 1..100)   the frame, to the output
;
; Per macroblock the prediction with the least squared error is taken, whole or
; 4x4, and the picture is rebuilt with the decoder's own transforms so that
; both predict from the same pixels. A first pass over the coefficients counts
; the decisions taken, and the probabilities are fitted to them.

%include "macros.inc"
%include "media.inc"

extern m_fail, m_alloc, out_byte, out_put
extern vp8_pred4, vp8_pred_block, vp8_idct_add, vp8_iwht
extern vp8_coeffs_default, vp8_coeffs_update, vp8_bmodes_proba
extern vp8_dc_table, vp8_ac_table, vp8_quality_q, vp8_cost

%define PROBS_SIZE (4 * 8 * 3 * 11)
%define PART0_MAX  524287               ; its length has 19 bits
%define BLOCKS     25                   ; 16 y, 4 u, 4 v, then the y2
%define LEVELS_SIZE (BLOCKS * 16 * 2)

struc MB
    .is4x4  resb 1
    .ymode  resb 1
    .uvmode resb 1
    .skip   resb 1
    .modes  resb 16
endstruc

; an arithmetic coder writing to memory
struc ENC
    .ptr    resq 1
    .start  resq 1
    .end    resq 1
    .bottom resq 1
    .range  resq 1
    .count  resq 1
endstruc

section .bss align=16
width:      resq 1
height:     resq 1
mbw:        resq 1
mbh:        resq 1
mbs:        resq 1
src:        resq 3                      ; y, u, v: whole macroblocks
rec:        resq 3                      ; each at its pixel (0, 0)
rec_stride: resq 3
src_stride: resq 3
q_index:    resd 1
; dc and ac steps: y1, y2, uv
steps:      resw 6
allow_4x4:  resd 1
info:       resq 1
levels:     resq 1

mb_x:       resq 1
mb_y:       resq 1
cur_info:   resq 1
cur_levels: resq 1

coefs:      resw 16 * 16
dcs:        resw 16
y2:         resw 16
y2_out:     resw 256                    ; the blocks the WHT fills
block:      resw 16

probs:      resb PROBS_SIZE
updated:    resb PROBS_SIZE
stats:      resd PROBS_SIZE * 2
counting:   resd 1
skip_prob:  resd 1

enc:        resb ENC_size

top_modes:  resq 1
top_nz:     resq 1
left_modes: resb 4
left_nz:    resb 9

section .rodata
bands:  db 0, 1, 2, 3, 6, 4, 5, 6, 6, 6, 6, 6, 6, 6, 6, 7, 0
zigzag: db 0, 1, 4, 8, 5, 2, 3, 6, 9, 12, 13, 10, 7, 11, 14, 15
cat3:   db 173, 148, 140, 0
cat4:   db 176, 155, 140, 135, 0
cat5:   db 180, 157, 141, 134, 130, 0
cat6:   db 254, 254, 243, 230, 196, 177, 153, 140, 133, 130, 129, 0
; the path to each 4x4 mode in its tree: probability index, plus 16 for a one
path_dc: db 0, 255
path_tm: db 16, 1, 255
path_ve: db 16, 17, 2, 255
path_he: db 16, 17, 18, 3, 4, 255
path_rd: db 16, 17, 18, 3, 20, 5, 255
path_vr: db 16, 17, 18, 3, 20, 21, 255
path_ld: db 16, 17, 18, 19, 6, 255
path_vl: db 16, 17, 18, 19, 22, 7, 255
path_hd: db 16, 17, 18, 19, 22, 23, 8, 255
path_hu: db 16, 17, 18, 19, 22, 23, 24, 255

section .data.rel.ro align=8
paths:  dq path_dc, path_tm, path_ve, path_he, path_rd
        dq path_vr, path_ld, path_vl, path_hd, path_hu
categories: dq cat3, cat4, cat5, cat6

section .text

; ------------------------------------------------------------- planes ------

; bordered(edi = macroblock size) -> rax = pixel (0, 0), rdx = stride
bordered:
    push rbx
    push r12
    push r13
    mov r12d, edi
    mov rbx, [mbw]
    imul rbx, r12
    add rbx, 32
    mov r13, [mbh]
    imul r13, r12
    lea rdi, [r13 + 1]
    imul rdi, rbx
    add rdi, 32
    call m_alloc
    mov rdi, rax
    push rax
    mov al, 127
    mov rcx, rbx
    rep stosb
    pop rax
    lea rax, [rax + rbx + 1]
    lea rdi, [rax - 1]
.left:
    mov byte [rdi], 129
    add rdi, rbx
    dec r13
    jnz .left
    mov rdx, rbx
    pop r13
    pop r12
    pop rbx
    ret

; make_planes(r15 = rgba): the source as Y'CbCr over whole macroblocks, its
; last row and column repeated
make_planes:
    push rbx
    push rbp
    push r12
    push r13
    push r14
    mov r12, [mbw]
    shl r12, 4                      ; luma width
    mov r13, [mbh]
    shl r13, 4
    mov [src_stride], r12
    mov rax, r12
    shr rax, 1
    mov [src_stride + 8], rax
    mov [src_stride + 16], rax
    mov rdi, r12
    imul rdi, r13
    call m_alloc
    mov [src], rax
    mov rdi, r12
    imul rdi, r13
    shr rdi, 2
    call m_alloc
    mov [src + 8], rax
    call m_alloc
    mov [src + 16], rax

    mov rdi, [src]
    xor ebp, ebp                    ; y
.luma_row:
    mov rax, rbp
    mov rcx, [height]
    dec rcx
    cmp rax, rcx
    cmova rax, rcx
    imul rax, [width]
    lea r14, [r15 + rax * 4]        ; the source row
    xor ebx, ebx
.luma:
    mov rax, rbx
    mov rcx, [width]
    dec rcx
    cmp rax, rcx
    cmova rax, rcx
    movzx ecx, byte [r14 + rax * 4]
    imul ecx, ecx, 16839
    movzx edx, byte [r14 + rax * 4 + 1]
    imul edx, edx, 33059
    add ecx, edx
    movzx edx, byte [r14 + rax * 4 + 2]
    imul edx, edx, 6420
    lea ecx, [rcx + rdx + (1 << 15) + (16 << 16)]
    shr ecx, 16
    mov [rdi], cl
    inc rdi
    inc rbx
    cmp rbx, r12
    jb .luma
    inc rbp
    cmp rbp, r13
    jb .luma_row

    shr r12, 1
    shr r13, 1
    xor ebp, ebp                    ; chroma y
.chroma_row:
    xor ebx, ebx
.chroma:
    xor r8d, r8d                    ; sums of r, g, b over the 2x2
    xor r9d, r9d
    xor r10d, r10d
    xor r11d, r11d                  ; which of the four
.four:
    mov rax, rbp
    add rax, rax
    mov ecx, r11d
    shr ecx, 1
    add rax, rcx
    mov rcx, [height]
    dec rcx
    cmp rax, rcx
    cmova rax, rcx
    imul rax, [width]
    lea rdx, [rbx + rbx]
    mov ecx, r11d
    and ecx, 1
    add rdx, rcx
    mov rcx, [width]
    dec rcx
    cmp rdx, rcx
    cmova rdx, rcx
    add rax, rdx
    movzx ecx, byte [r15 + rax * 4]
    add r8d, ecx
    movzx ecx, byte [r15 + rax * 4 + 1]
    add r9d, ecx
    movzx ecx, byte [r15 + rax * 4 + 2]
    add r10d, ecx
    inc r11d
    cmp r11d, 4
    jb .four
    mov rax, rbp
    imul rax, r12
    add rax, rbx
%macro CHROMA 4                     ; plane, r, g, b factors
    imul ecx, r8d, %2
    imul edx, r9d, %3
    add ecx, edx
    imul edx, r10d, %4
    add ecx, edx
    add ecx, (1 << 17) + (128 << 18)
    sar ecx, 18
    xor edx, edx
    test ecx, ecx
    cmovs ecx, edx
    mov edx, 255
    cmp ecx, edx
    cmovg ecx, edx
    mov rdx, [src + %1 * 8]
    mov [rdx + rax], cl
%endmacro
    CHROMA 1, -9719, -19081, 28800
    CHROMA 2, 28800, -24116, -4684
    inc rbx
    cmp rbx, r12
    jb .chroma
    inc rbp
    cmp rbp, r13
    jb .chroma_row
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

; ------------------------------------------------------------ measures -----

; sse(rsi = a, rdx = its stride, rdi = b, rcx = its stride, r8d = size 4, 8 or
; 16) -> rax = the sum of squared differences
sse:
    pxor xmm0, xmm0                 ; sums
    pxor xmm3, xmm3
    mov r9d, r8d                    ; rows
.row:
    xor eax, eax
.part:
    cmp r8d, 4
    jne .eight
    movd xmm1, [rsi]
    movd xmm2, [rdi]
    jmp .add
.eight:
    movq xmm1, [rsi + rax]
    movq xmm2, [rdi + rax]
.add:
    punpcklbw xmm1, xmm3
    punpcklbw xmm2, xmm3
    psubw xmm1, xmm2
    pmaddwd xmm1, xmm1
    paddd xmm0, xmm1
    add eax, 8
    cmp eax, r8d
    jb .part
    add rsi, rdx
    add rdi, rcx
    dec r9d
    jnz .row
    pshufd xmm1, xmm0, 0x4e
    paddd xmm0, xmm1
    pshufd xmm1, xmm0, 0xb1
    paddd xmm0, xmm1
    movd eax, xmm0
    ret

; fdct(rsi = source, rdx = its stride, rdi = prediction, rcx = its stride,
; r8 = 16 coefficients out): libwebp's forward transform of the difference
fdct:
    push rbx
    push rbp
    push r12
    sub rsp, 64
    xor r12d, r12d                  ; row
.rows:
    movzx eax, byte [rsi]
    movzx ebx, byte [rdi]
    sub eax, ebx                    ; d0
    movzx ebx, byte [rsi + 3]
    movzx ebp, byte [rdi + 3]
    sub ebx, ebp                    ; d3
    movzx r9d, byte [rsi + 1]
    movzx ebp, byte [rdi + 1]
    sub r9d, ebp                    ; d1
    movzx r10d, byte [rsi + 2]
    movzx ebp, byte [rdi + 2]
    sub r10d, ebp                   ; d2
    lea r11d, [rax + rbx]           ; a0
    sub eax, ebx                    ; a3
    lea ebx, [r9 + r10]             ; a1
    sub r9d, r10d                   ; a2
    mov r10d, r12d
    shl r10d, 4
    lea ebp, [r11 + rbx]
    shl ebp, 3
    mov [rsp + r10], ebp
    sub r11d, ebx
    shl r11d, 3
    mov [rsp + r10 + 8], r11d
    imul ebp, r9d, 2217
    imul ebx, eax, 5352
    lea ebp, [rbp + rbx + 1812]
    sar ebp, 9
    mov [rsp + r10 + 4], ebp
    imul ebp, eax, 2217
    imul ebx, r9d, 5352
    sub ebp, ebx
    add ebp, 937
    sar ebp, 9
    mov [rsp + r10 + 12], ebp
    add rsi, rdx
    add rdi, rcx
    inc r12d
    cmp r12d, 4
    jb .rows

    xor r12d, r12d                  ; column
.columns:
    mov eax, [rsp + r12 * 4]
    mov ebx, [rsp + r12 * 4 + 48]
    lea r11d, [rax + rbx]           ; a0
    sub eax, ebx                    ; a3
    mov r9d, [rsp + r12 * 4 + 16]
    mov ebx, [rsp + r12 * 4 + 32]
    lea ebp, [r9 + rbx]             ; a1
    sub r9d, ebx                    ; a2
    lea ebx, [r11 + rbp + 7]
    sar ebx, 4
    mov [r8 + r12 * 2], bx
    mov ebx, r11d
    sub ebx, ebp
    add ebx, 7
    sar ebx, 4
    mov [r8 + r12 * 2 + 16], bx
    imul ebx, r9d, 2217
    imul ebp, eax, 5352
    lea ebx, [rbx + rbp + 12000]
    sar ebx, 16
    test eax, eax
    jz .no_bias
    inc ebx
.no_bias:
    mov [r8 + r12 * 2 + 8], bx
    imul ebx, eax, 2217
    imul ebp, r9d, 5352
    sub ebx, ebp
    add ebx, 51000
    sar ebx, 16
    mov [r8 + r12 * 2 + 24], bx
    inc r12d
    cmp r12d, 4
    jb .columns
    add rsp, 64
    pop r12
    pop rbp
    pop rbx
    ret

; fwht(rsi = 16 first coefficients, rdi = 16 out)
fwht:
    push rbx
    sub rsp, 64
    xor ecx, ecx
.rows:                              ; over rows of four blocks
    mov eax, ecx
    shl eax, 3
    movsx r8d, word [rsi + rax]
    movsx r9d, word [rsi + rax + 4]
    lea r10d, [r8 + r9]             ; a0
    sub r8d, r9d                    ; a3
    movsx r9d, word [rsi + rax + 2]
    movsx r11d, word [rsi + rax + 6]
    lea ebx, [r9 + r11]             ; a1
    sub r9d, r11d                   ; a2
    add eax, eax
    lea edx, [r10 + rbx]
    mov [rsp + rax], edx
    lea edx, [r8 + r9]
    mov [rsp + rax + 4], edx
    mov edx, r8d
    sub edx, r9d
    mov [rsp + rax + 8], edx
    sub r10d, ebx
    mov [rsp + rax + 12], r10d
    inc ecx
    cmp ecx, 4
    jb .rows
    xor ecx, ecx
.columns:
    mov r8d, [rsp + rcx * 4]
    mov r9d, [rsp + rcx * 4 + 32]
    lea r10d, [r8 + r9]             ; a0
    sub r8d, r9d                    ; a3
    mov r9d, [rsp + rcx * 4 + 16]
    mov r11d, [rsp + rcx * 4 + 48]
    lea ebx, [r9 + r11]             ; a1
    sub r9d, r11d                   ; a2
    lea edx, [r10 + rbx]
    sar edx, 1
    mov [rdi + rcx * 2], dx
    lea edx, [r8 + r9]
    sar edx, 1
    mov [rdi + rcx * 2 + 8], dx
    mov edx, r8d
    sub edx, r9d
    sar edx, 1
    mov [rdi + rcx * 2 + 16], dx
    sub r10d, ebx
    sar r10d, 1
    mov [rdi + rcx * 2 + 24], r10w
    inc ecx
    cmp ecx, 4
    jb .columns
    add rsp, 64
    pop rbx
    ret

; quantize(rsi = coefficients, rdi = levels out, r8 = the dc and ac steps,
; ecx = first position) -> eax = 1 if any level is not zero. The coefficients
; become what the decoder will have.
quantize:
    push rbx
    push r12
    xor r12d, r12d                  ; any
    xor ebx, ebx
.coefficient:
    cmp ebx, ecx
    jb .dropped
    xor edx, edx
    test ebx, ebx
    setnz dl
    movzx r9d, word [r8 + rdx * 2]  ; step
    movsx eax, word [rsi + rbx * 2]
    mov r10d, eax
    neg eax
    cmovs eax, r10d                 ; magnitude
    ; round a little toward zero
    imul edx, r9d, 110
    test ebx, ebx
    jnz .bias
    imul edx, r9d, 128
.bias:
    shr edx, 8
    add eax, edx
    xor edx, edx
    div r9d
    cmp eax, 2047
    jbe .fits
    mov eax, 2047
.fits:
    test eax, eax
    jz .zero
    mov r12d, 1
.zero:
    test r10d, r10d
    jns .positive
    neg eax
.positive:
    mov [rdi + rbx * 2], ax
    imul eax, r9d
    mov [rsi + rbx * 2], ax
    jmp .next
.dropped:
    mov word [rdi + rbx * 2], 0
.next:
    inc ebx
    cmp ebx, 16
    jb .coefficient
    mov eax, r12d
    pop r12
    pop rbx
    ret

; ------------------------------------------------------------- analysis ----

; where the current macroblock is in a plane: rax = offset for stride %2 and
; macroblock size %1
%macro MB_OFFSET 2
    mov rax, [mb_y]
    imul rax, %1
    imul rax, %2
    mov rdx, [mb_x]
    imul rdx, %1
    add rax, rdx
%endmacro

; the flags saying which neighbours a whole-block prediction has
%macro AVAILABLE 0
    xor r8d, r8d
    cmp qword [mb_x], 0
    setne r8b
    cmp qword [mb_y], 0
    je %%top
    or r8d, 2
%%top:
%endmacro

; try the 4x4 modes of every block; rax = the squared error left by the best
; predictions, after rebuilding the macroblock with them
analyze_4x4:
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    sub rsp, 56
    mov qword [rsp], 0              ; total error
    MB_OFFSET 16, [rec_stride]
    mov r12, [rec]
    add r12, rax                    ; the macroblock, rebuilt
    MB_OFFSET 16, [src_stride]
    mov r13, [src]
    add r13, rax
    mov rax, r12
    sub rax, [rec_stride]
    add rax, 16
    mov [rsp + 8], rax              ; above and right of the macroblock
    xor ebx, ebx                    ; block
.block:
    mov eax, ebx
    shr eax, 2
    shl eax, 2
    mov ecx, ebx
    and ecx, 3
    shl ecx, 2
    mov rdx, rax
    imul rax, [rec_stride]
    add rax, rcx
    lea r14, [r12 + rax]            ; the block, rebuilt
    imul rdx, [src_stride]
    add rdx, rcx
    lea r15, [r13 + rdx]            ; and as it should be
    mov rax, [rsp + 8]
    mov ecx, ebx
    and ecx, 3
    cmp ecx, 3
    je .edge
    mov rax, r14
    sub rax, [rec_stride]
    add rax, 4
.edge:
    mov [rsp + 16], rax
    mov dword [rsp + 24], 0x7fffffff ; best
    xor ebp, ebp                    ; mode
.mode:
    mov rdi, r14
    mov rsi, [rec_stride]
    mov edx, ebp
    mov rcx, [rsp + 16]
    call vp8_pred4
    mov rsi, r15
    mov rdx, [src_stride]
    mov rdi, r14
    mov rcx, [rec_stride]
    mov r8d, 4
    call sse
    cmp eax, [rsp + 24]
    jge .worse
    mov [rsp + 24], eax
    mov [rsp + 28], ebp
.worse:
    inc ebp
    cmp ebp, 10
    jb .mode

    mov eax, [rsp + 24]
    add [rsp], rax
    mov rdi, r14
    mov rsi, [rec_stride]
    mov edx, [rsp + 28]
    mov rcx, [rsp + 16]
    call vp8_pred4
    mov rax, [cur_info]
    mov ecx, [rsp + 28]
    mov [rax + MB.modes + rbx], cl
    mov rsi, r15
    mov rdx, [src_stride]
    mov rdi, r14
    mov rcx, [rec_stride]
    lea r8, [block]
    call fdct
    lea rsi, [block]
    mov rdi, rbx
    shl rdi, 5
    add rdi, [cur_levels]
    lea r8, [steps]
    xor ecx, ecx
    call quantize
    mov rdi, r14
    mov rsi, [rec_stride]
    lea rdx, [block]
    call vp8_idct_add
    inc ebx
    cmp ebx, 16
    jb .block
    mov rax, [rsp]
    add rsp, 56
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

; pick the whole-block luma mode: eax = mode, rdx = its error
best_16x16:
    push rbx
    push r12
    push r13
    push r14
    push r15
    MB_OFFSET 16, [rec_stride]
    mov r12, [rec]
    add r12, rax
    MB_OFFSET 16, [src_stride]
    mov r13, [src]
    add r13, rax
    mov r14d, 0x7fffffff
    xor ebx, ebx
.mode:
    AVAILABLE
    mov rdi, r12
    mov rsi, [rec_stride]
    mov edx, ebx
    mov ecx, 16
    call vp8_pred_block
    mov rsi, r13
    mov rdx, [src_stride]
    mov rdi, r12
    mov rcx, [rec_stride]
    mov r8d, 16
    call sse
    cmp eax, r14d
    jge .worse
    mov r14d, eax
    mov r15d, ebx
.worse:
    inc ebx
    cmp ebx, 4
    jb .mode
    mov eax, r15d
    mov edx, r14d
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; the macroblock as one 16x16 prediction, edx = its mode
code_16x16:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r15d, edx
    MB_OFFSET 16, [rec_stride]
    mov r12, [rec]
    add r12, rax
    MB_OFFSET 16, [src_stride]
    mov r13, [src]
    add r13, rax
    AVAILABLE
    mov rdi, r12
    mov rsi, [rec_stride]
    mov edx, r15d
    mov ecx, 16
    call vp8_pred_block

    xor ebx, ebx                    ; transform every block
.forward:
    mov eax, ebx
    shr eax, 2
    shl eax, 2
    mov ecx, ebx
    and ecx, 3
    shl ecx, 2
    mov rdx, rax
    imul rax, [rec_stride]
    add rax, rcx
    lea rdi, [r12 + rax]
    imul rdx, [src_stride]
    add rdx, rcx
    lea rsi, [r13 + rdx]
    mov rdx, [src_stride]
    mov rcx, [rec_stride]
    mov r8d, ebx
    shl r8d, 5
    lea r8, [coefs + r8]
    call fdct
    mov r8d, ebx
    shl r8d, 5
    mov ax, [coefs + r8]
    mov [dcs + rbx * 2], ax
    inc ebx
    cmp ebx, 16
    jb .forward

    ; their first coefficients, transformed again
    lea rsi, [dcs]
    lea rdi, [y2]
    call fwht
    lea rsi, [y2]
    mov rdi, [cur_levels]
    add rdi, 24 * 32
    lea r8, [steps + 4]
    xor ecx, ecx
    call quantize
    lea rdi, [y2_out]
    xor eax, eax
    mov ecx, 64
    rep stosq
    lea rdi, [y2]
    lea rsi, [y2_out]
    call vp8_iwht

    xor ebx, ebx
.backward:
    mov r14d, ebx
    shl r14d, 5
    lea rsi, [coefs + r14]
    mov rdi, rbx
    shl rdi, 5
    add rdi, [cur_levels]
    lea r8, [steps]
    mov ecx, 1
    call quantize
    mov ax, [y2_out + r14]
    mov [coefs + r14], ax
    mov eax, ebx
    shr eax, 2
    shl eax, 2
    imul rax, [rec_stride]
    mov ecx, ebx
    and ecx, 3
    lea rax, [rax + rcx * 4]
    lea rdi, [r12 + rax]
    mov rsi, [rec_stride]
    lea rdx, [coefs + r14]
    call vp8_idct_add
    inc ebx
    cmp ebx, 16
    jb .backward
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; choose and code both chroma planes
code_chroma:
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 8
    MB_OFFSET 8, [rec_stride + 8]
    mov r12, rax                    ; offset in the rebuilt planes
    MB_OFFSET 8, [src_stride + 8]
    mov r13, rax
    mov r14d, 0x7fffffff
    xor ebx, ebx                    ; mode
.mode:
    mov dword [rsp], 0
    xor r15d, r15d                  ; plane
.try:
    AVAILABLE
    mov rdi, [rec + 8 + r15 * 8]
    add rdi, r12
    mov rsi, [rec_stride + 8]
    mov edx, ebx
    mov ecx, 8
    call vp8_pred_block
    mov rsi, [src + 8 + r15 * 8]
    add rsi, r13
    mov rdx, [src_stride + 8]
    mov rdi, [rec + 8 + r15 * 8]
    add rdi, r12
    mov rcx, [rec_stride + 8]
    mov r8d, 8
    call sse
    add [rsp], eax
    inc r15d
    cmp r15d, 2
    jb .try
    cmp [rsp], r14d
    jge .worse
    mov r14d, [rsp]
    mov rax, [cur_info]
    mov [rax + MB.uvmode], bl
.worse:
    inc ebx
    cmp ebx, 4
    jb .mode

    xor r15d, r15d
.plane:
    AVAILABLE
    mov rdi, [rec + 8 + r15 * 8]
    add rdi, r12
    mov rsi, [rec_stride + 8]
    mov rax, [cur_info]
    movzx edx, byte [rax + MB.uvmode]
    mov ecx, 8
    call vp8_pred_block
    xor ebx, ebx                    ; block
.block:
    mov eax, ebx
    shr eax, 1
    shl eax, 2
    mov ecx, ebx
    and ecx, 1
    shl ecx, 2
    mov rdx, rax
    imul rax, [rec_stride + 8]
    add rax, rcx
    add rax, r12
    mov r14, [rec + 8 + r15 * 8]
    add r14, rax                    ; rebuilt
    imul rdx, [src_stride + 8]
    add rdx, rcx
    add rdx, r13
    mov rsi, [src + 8 + r15 * 8]
    add rsi, rdx
    mov rdx, [src_stride + 8]
    mov rdi, r14
    mov rcx, [rec_stride + 8]
    lea r8, [block]
    call fdct
    lea rsi, [block]
    lea eax, [r15 * 4 + rbx + 16]
    shl eax, 5
    mov rdi, [cur_levels]
    add rdi, rax
    lea r8, [steps + 8]
    xor ecx, ecx
    call quantize
    mov rdi, r14
    mov rsi, [rec_stride + 8]
    lea rdx, [block]
    call vp8_idct_add
    inc ebx
    cmp ebx, 4
    jb .block
    inc r15d
    cmp r15d, 2
    jb .plane
    add rsp, 8
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; code every macroblock: modes and levels
analyze:
    push rbx
    push r12
    push r13
    mov qword [mb_y], 0
.row:
    mov qword [mb_x], 0
.macroblock:
    mov rax, [mb_y]
    imul rax, [mbw]
    add rax, [mb_x]
    imul rcx, rax, MB_size
    add rcx, [info]
    mov [cur_info], rcx
    imul rax, rax, LEVELS_SIZE
    add rax, [levels]
    mov [cur_levels], rax
    mov rdi, rax
    xor eax, eax
    mov ecx, LEVELS_SIZE / 8
    rep stosq

    call best_16x16
    mov r12d, eax                   ; mode
    mov r13d, edx                   ; error
    mov rax, [cur_info]
    mov [rax + MB.ymode], r12b
    mov byte [rax + MB.is4x4], 0
    cmp dword [allow_4x4], 0
    je .whole
    call analyze_4x4
    ; the modes cost bits: more where steps are coarse
    movzx ecx, word [steps + 2]
    imul ecx, ecx
    imul ecx, ecx, 7
    add rax, rcx
    mov ecx, r13d
    cmp rax, rcx
    jae .whole
    mov rax, [cur_info]
    mov byte [rax + MB.is4x4], 1
    jmp .chroma
.whole:
    ; the 4x4 trial left its levels behind
    mov rdi, [cur_levels]
    xor eax, eax
    mov ecx, LEVELS_SIZE / 8
    rep stosq
    mov edx, r12d
    call code_16x16
.chroma:
    call code_chroma
    ; nothing to write at all?
    mov rsi, [cur_levels]
    xor eax, eax
    mov ecx, LEVELS_SIZE / 8
.any:
    or rax, [rsi]
    add rsi, 8
    dec ecx
    jnz .any
    mov rcx, [cur_info]
    test rax, rax
    setz byte [rcx + MB.skip]
    inc qword [mb_x]
    mov rax, [mb_x]
    cmp rax, [mbw]
    jb .macroblock

    ; past the right edge, for the next row's 4x4 predictions
    mov rdx, [rec_stride]
    mov rax, [mb_y]
    shl rax, 4
    add rax, 15
    imul rax, rdx
    add rax, [rec]
    mov rcx, [mbw]
    shl rcx, 4
    movzx edx, byte [rax + rcx - 1]
    imul edx, edx, 0x01010101
    mov [rax + rcx], edx
    inc qword [mb_y]
    mov rax, [mb_y]
    cmp rax, [mbh]
    jb .row
    pop r13
    pop r12
    pop rbx
    ret

; ------------------------------------------------------------- the coder ---

; enc_init(rdi = buffer, rsi = its size)
enc_init:
    mov [enc + ENC.ptr], rdi
    mov [enc + ENC.start], rdi
    add rsi, rdi
    mov [enc + ENC.end], rsi
    mov qword [enc + ENC.bottom], 0
    mov qword [enc + ENC.range], 255
    mov qword [enc + ENC.count], 24
    ret

; write_bool(esi = probability of zero, edx = bit). Keeps every register but
; rax and rcx.
write_bool:
    push r8
    push r9
    mov eax, [enc + ENC.range]
    dec eax
    imul eax, esi
    shr eax, 8
    inc eax                         ; split
    mov r8d, [enc + ENC.bottom]
    mov ecx, [enc + ENC.range]
    test edx, edx
    jz .zero
    add r8d, eax
    sub ecx, eax
    jmp .normalize
.zero:
    mov ecx, eax
.normalize:
    cmp ecx, 128
    jae .done
    add ecx, ecx
    test r8d, 0x80000000
    jz .no_carry
    mov rax, [enc + ENC.ptr]
.carry:
    dec rax
    cmp rax, [enc + ENC.start]
    jb m_fail
    cmp byte [rax], 255
    jne .bump
    mov byte [rax], 0
    jmp .carry
.bump:
    inc byte [rax]
.no_carry:
    add r8d, r8d
    dec qword [enc + ENC.count]
    jnz .normalize
    mov rax, [enc + ENC.ptr]
    cmp rax, [enc + ENC.end]
    jae m_fail
    mov r9d, r8d
    shr r9d, 24
    mov [rax], r9b
    inc qword [enc + ENC.ptr]
    and r8d, 0xffffff
    mov qword [enc + ENC.count], 8
    jmp .normalize
.done:
    mov [enc + ENC.range], rcx
    mov [enc + ENC.bottom], r8
    pop r9
    pop r8
    ret

; enc_finish() -> rax = bytes written
enc_finish:
    push rbx
    mov ebx, 32
    mov esi, 128
    xor edx, edx
.pad:
    call write_bool
    dec ebx
    jnz .pad
    mov rax, [enc + ENC.ptr]
    sub rax, [enc + ENC.start]
    pop rbx
    ret

; literal(eax = value, ecx = bits), most significant first
write_literal:
    push rbx
    push r12
    mov ebx, eax
    mov r12d, ecx
.bit:
    test r12d, r12d
    jz .out
    dec r12d
    mov edx, ebx
    mov ecx, r12d
    shr edx, cl
    and edx, 1
    mov esi, 128
    call write_bool
    jmp .bit
.out:
    pop r12
    pop rbx
    ret

%macro LITERAL 2
    mov eax, %1
    mov ecx, %2
    call write_literal
%endmacro

%macro BOOL 2                       ; probability, bit
    mov esi, %1
    mov edx, %2
    call write_bool
%endmacro

; ------------------------------------------------------------- tokens ------

; token(ecx = probability index, edx = bit): counted, or written. Keeps r8-r11.
token:
    cmp dword [counting], 0
    je .write
    lea eax, [rcx * 2 + rdx]
    inc dword [stats + rax * 4]
    ret
.write:
    movzx esi, byte [probs + rcx]
    jmp write_bool

; a fixed probability: written, never counted
fixed:
    cmp dword [counting], 0
    jne .out
    jmp write_bool
.out:
    ret

%macro TOKEN 2                      ; probability index, bit
    lea ecx, [%1]
    mov edx, %2
    call token
%endmacro

; large(r13d = probability index base, edi = magnitude >= 2)
large:
    cmp edi, 4
    ja .high
    TOKEN r13 + 3, 0
    cmp edi, 2
    jne .three
    TOKEN r13 + 4, 0
    ret
.three:
    TOKEN r13 + 4, 1
    lea edx, [rdi - 3]
    lea ecx, [r13 + 5]
    jmp token
.high:
    TOKEN r13 + 3, 1
    cmp edi, 10
    ja .categories
    TOKEN r13 + 6, 0
    cmp edi, 6
    ja .seven
    TOKEN r13 + 7, 0
    mov esi, 159
    lea edx, [rdi - 5]
    jmp fixed
.seven:
    TOKEN r13 + 7, 1
    lea edx, [rdi - 7]
    shr edx, 1
    mov esi, 165
    call fixed
    lea edx, [rdi - 7]
    and edx, 1
    mov esi, 145
    jmp fixed
.categories:
    TOKEN r13 + 6, 1
    xor ebx, ebx                    ; category: 11.., 19.., 35.., 67..
    cmp edi, 19
    jb .have
    inc ebx
    cmp edi, 35
    jb .have
    inc ebx
    cmp edi, 67
    jb .have
    inc ebx
.have:
    mov edx, ebx
    shr edx, 1
    lea ecx, [r13 + 8]
    call token
    mov edx, ebx
    shr edx, 1
    lea ecx, [r13 + rdx + 9]
    mov edx, ebx
    and edx, 1
    call token
    mov ecx, ebx
    mov eax, 8
    shl eax, cl
    add eax, 3
    mov r12d, edi
    sub r12d, eax                   ; the extra value
    lea rax, [categories]
    mov rbx, [rax + rbx * 8]
    xor ecx, ecx
.length:
    cmp byte [rbx + rcx], 0
    je .sized
    inc ecx
    jmp .length
.sized:
    mov ebp, ecx                    ; its bits, most significant first
.extra:
    movzx esi, byte [rbx]
    test esi, esi
    jz .out
    dec ebp
    mov edx, r12d
    mov ecx, ebp
    shr edx, cl
    and edx, 1
    call fixed
    inc rbx
    jmp .extra
.out:
    ret

; index of the probabilities for type r8d, position %1, context %2 into r13d
%macro PROBS_AT 2
    lea rax, [bands]
    movzx eax, byte [rax + %1]
    imul eax, eax, 33
    imul r13d, r8d, 8 * 3 * 11
    add r13d, eax
    imul eax, %2, 11
    add r13d, eax
%endmacro

; block_tokens(rdi = 16 levels, r8d = type, r9d = context, r10d = first
; position) -> eax = 1 if it had a level
block_tokens:
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    mov r14, rdi
    ; where the last level stands
    mov r15d, -1
    mov ecx, r10d
.find:
    lea rax, [zigzag]
    movzx eax, byte [rax + rcx]
    cmp word [r14 + rax * 2], 0
    je .none_here
    mov r15d, ecx
.none_here:
    inc ecx
    cmp ecx, 16
    jb .find

    mov r11d, r10d                  ; position
    PROBS_AT r11, r9d
    cmp r15d, 0
    jge .some
    TOKEN r13, 0                    ; nothing at all
    xor eax, eax
    jmp .out
.some:
    TOKEN r13, 1
.coefficient:
    lea rax, [zigzag]
    movzx eax, byte [rax + r11]
    movsx edi, word [r14 + rax * 2]
    inc r11d
    test edi, edi
    jnz .nonzero
    TOKEN r13 + 1, 0
    mov r9d, 0
    PROBS_AT r11, r9d
    jmp .coefficient
.nonzero:
    TOKEN r13 + 1, 1
    mov ebp, edi                    ; keep the sign
    mov eax, edi
    neg edi
    cmovs edi, eax                  ; magnitude
    cmp edi, 1
    jne .big
    TOKEN r13 + 2, 0
    mov r9d, 1
    jmp .sign
.big:
    TOKEN r13 + 2, 1
    push rbp
    push r11
    call large
    pop r11
    pop rbp
    mov r9d, 2
.sign:
    PROBS_AT r11, r9d
    mov edx, ebp
    shr edx, 31
    mov esi, 128
    call fixed
    cmp r11d, 16
    je .done
    cmp r11d, r15d
    jle .more
    TOKEN r13, 0                    ; that was the last
    jmp .done
.more:
    TOKEN r13, 1
    jmp .coefficient
.done:
    mov eax, 1
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

; the tokens of the macroblock cur_info / cur_levels at mb_x
macroblock_tokens:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r14, [mb_x]
    imul r14, r14, 9
    add r14, [top_nz]
    mov r15, [cur_info]
    cmp byte [r15 + MB.skip], 0
    je .coded
    xor eax, eax
    mov [r14], rax
    mov [left_nz], rax
    cmp byte [r15 + MB.is4x4], 0
    jne .out
    mov [r14 + 8], al
    mov [left_nz + 8], al
    jmp .out
.coded:
    mov r12d, 3                     ; luma block type
    xor r13d, r13d                  ; and first position
    cmp byte [r15 + MB.is4x4], 0
    jne .luma
    mov rdi, [cur_levels]
    add rdi, 24 * 32
    mov r8d, 1
    movzx r9d, byte [r14 + 8]
    movzx eax, byte [left_nz + 8]
    add r9d, eax
    xor r10d, r10d
    call block_tokens
    mov [r14 + 8], al
    mov [left_nz + 8], al
    xor r12d, r12d
    mov r13d, 1
.luma:
    xor ebx, ebx
.luma_block:
    mov rdi, rbx
    shl rdi, 5
    add rdi, [cur_levels]
    mov r8d, r12d
    mov eax, ebx
    shr eax, 2
    movzx r9d, byte [left_nz + rax]
    mov eax, ebx
    and eax, 3
    movzx eax, byte [r14 + rax]
    add r9d, eax
    mov r10d, r13d
    call block_tokens
    mov ecx, ebx
    shr ecx, 2
    mov [left_nz + rcx], al
    mov ecx, ebx
    and ecx, 3
    mov [r14 + rcx], al
    inc ebx
    cmp ebx, 16
    jb .luma_block

    xor ebx, ebx                    ; chroma: u then v, 2x2 each
.chroma_block:
    mov eax, ebx
    shr eax, 1
    mov r12d, eax
    and eax, 2
    mov r13d, ebx
    and r13d, 1
    add r13d, eax
    add r13d, 4                     ; column flag
    add r12d, 4                     ; row flag
    lea edi, [rbx + 16]
    shl edi, 5
    add rdi, [cur_levels]
    mov r8d, 2
    movzx r9d, byte [left_nz + r12]
    movzx eax, byte [r14 + r13]
    add r9d, eax
    xor r10d, r10d
    call block_tokens
    mov [left_nz + r12], al
    mov [r14 + r13], al
    inc ebx
    cmp ebx, 8
    jb .chroma_block
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; go over every macroblock's tokens
all_tokens:
    push rbx
    mov rdi, [top_nz]
    mov rcx, [mbw]
    imul rcx, rcx, 9
    xor eax, eax
    rep stosb
    mov qword [mb_y], 0
.row:
    mov [left_nz], rax
    mov [left_nz + 8], al
    mov qword [mb_x], 0
.macroblock:
    mov rax, [mb_y]
    imul rax, [mbw]
    add rax, [mb_x]
    imul rcx, rax, MB_size
    add rcx, [info]
    mov [cur_info], rcx
    imul rax, rax, LEVELS_SIZE
    add rax, [levels]
    mov [cur_levels], rax
    call macroblock_tokens
    inc qword [mb_x]
    mov rax, [mb_x]
    cmp rax, [mbw]
    jb .macroblock
    xor eax, eax
    inc qword [mb_y]
    mov rcx, [mb_y]
    cmp rcx, [mbh]
    jb .row
    pop rbx
    ret

; cost(eax = zeros, ecx = ones, edx = probability) -> rax = bits * 256
cost:
    lea r8, [vp8_cost]
    movzx r9d, word [r8 + rdx * 2]
    imul rax, r9
    mov r10d, 256
    sub r10d, edx
    cmp r10d, 255
    jbe .in_table
    mov r10d, 255
.in_table:
    movzx r9d, word [r8 + r10 * 2]
    imul rcx, r9
    add rax, rcx
    ret

; the probabilities that suit the counts, where telling them pays
fit_probs:
    push rbx
    push r12
    push r13
    push r14
    push r15
    xor ebx, ebx
.prob:
    mov r12d, [stats + rbx * 8]     ; zeros
    mov r13d, [stats + rbx * 8 + 4] ; ones
    mov byte [updated + rbx], 0
    lea eax, [r12 + r13]
    test eax, eax
    jz .next
    mov ecx, eax
    imul rax, r13, 255
    xor edx, edx
    div rcx
    mov r14d, 255
    sub r14d, eax                   ; the fitted probability
    jnz .nonzero
    mov r14d, 1
.nonzero:
    mov rax, r12
    mov rcx, r13
    movzx edx, byte [probs + rbx]
    call cost
    mov r15, rax                    ; as it is
    mov rax, r12
    mov rcx, r13
    mov edx, r14d
    call cost
    lea rcx, [vp8_coeffs_update]
    movzx edx, byte [rcx + rbx]
    push rax
    mov eax, 0
    mov ecx, 1                      ; the cost of saying so
    call cost
    pop rcx
    lea r12, [rax + rcx + 8 * 256]
    lea rcx, [vp8_coeffs_update]
    movzx edx, byte [rcx + rbx]
    mov eax, 1
    xor ecx, ecx                    ; and of saying nothing
    call cost
    add r15, rax
    cmp r12, r15
    jae .next
    mov byte [updated + rbx], 1
    mov [probs + rbx], r14b
.next:
    inc ebx
    cmp ebx, PROBS_SIZE
    jb .prob
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; -------------------------------------------------------- the first part ---

; write_bmode(rbx = probabilities, ebp = mode)
write_bmode:
    push r12
    lea rax, [paths]
    mov r12, [rax + rbp * 8]
.step:
    movzx eax, byte [r12]
    cmp eax, 255
    je .out
    mov ecx, eax
    and ecx, 15
    movzx esi, byte [rbx + rcx]
    mov edx, eax
    shr edx, 4
    call write_bool
    inc r12
    jmp .step
.out:
    pop r12
    ret

write_modes:
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    mov rdi, [top_modes]
    mov rcx, [mbw]
    shl rcx, 2
    xor eax, eax
    rep stosb
    xor r13d, r13d                  ; row
.row:
    mov dword [left_modes], 0
    xor r14d, r14d                  ; column
.macroblock:
    mov rax, r13
    imul rax, [mbw]
    add rax, r14
    imul r15, rax, MB_size
    add r15, [info]
    movzx edx, byte [r15 + MB.skip]
    mov esi, [skip_prob]
    call write_bool
    mov r12, [top_modes]
    lea r12, [r12 + r14 * 4]
    cmp byte [r15 + MB.is4x4], 0
    jne .sub
    BOOL 145, 1
    movzx ebx, byte [r15 + MB.ymode]
    cmp ebx, 1
    je .tm_or_h
    cmp ebx, 3
    je .tm_or_h
    BOOL 156, 0
    xor edx, edx
    cmp ebx, 2
    sete dl
    mov esi, 163
    call write_bool
    jmp .whole_done
.tm_or_h:
    BOOL 156, 1
    xor edx, edx
    cmp ebx, 1
    sete dl
    mov esi, 128
    call write_bool
.whole_done:
    imul eax, ebx, 0x01010101
    mov [r12], eax
    mov [left_modes], eax
    jmp .chroma
.sub:
    BOOL 145, 0
    xor ecx, ecx
.sub_block:
    push rcx
    mov eax, ecx
    shr eax, 2
    movzx edx, byte [left_modes + rax]
    mov eax, ecx
    and eax, 3
    movzx eax, byte [r12 + rax]
    imul eax, eax, 90
    lea edx, [rdx + rdx * 8]
    add eax, edx
    lea rbx, [vp8_bmodes_proba]
    add rbx, rax
    movzx ebp, byte [r15 + MB.modes + rcx]
    call write_bmode
    pop rcx
    mov eax, ecx
    and eax, 3
    mov dl, [r15 + MB.modes + rcx]
    mov [r12 + rax], dl
    mov eax, ecx
    shr eax, 2
    mov [left_modes + rax], dl
    inc ecx
    cmp ecx, 16
    jb .sub_block
.chroma:
    movzx ebx, byte [r15 + MB.uvmode]
    xor edx, edx
    test ebx, ebx
    setnz dl
    mov esi, 142
    call write_bool
    test ebx, ebx
    jz .next
    xor edx, edx
    cmp ebx, 2
    setne dl
    mov esi, 114
    call write_bool
    cmp ebx, 2
    je .next
    xor edx, edx
    cmp ebx, 1
    sete dl
    mov esi, 183
    call write_bool
.next:
    inc r14
    cmp r14, [mbw]
    jb .macroblock
    inc r13
    cmp r13, [mbh]
    jb .row
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

write_header:
    push rbx
    LITERAL 0, 2                    ; colour space, clamping
    LITERAL 0, 1                    ; no segments
    LITERAL 0, 1                    ; the normal loop filter
    ; its strength, by the step
    movzx eax, word [steps + 2]
    imul eax, eax, 5
    shr eax, 4
    cmp eax, 63
    jbe .level
    mov eax, 63
.level:
    cmp dword [q_index], 0
    jne .filtered
    xor eax, eax
.filtered:
    mov ecx, 6
    call write_literal
    LITERAL 0, 3                    ; sharpness
    LITERAL 0, 1                    ; no filter adjustments
    LITERAL 0, 2                    ; one token partition
    LITERAL [q_index], 7
    LITERAL 0, 5                    ; no quantizer differences
    LITERAL 0, 1                    ; refresh_entropy_probs
    xor ebx, ebx
.prob:
    lea rax, [vp8_coeffs_update]
    movzx esi, byte [rax + rbx]
    movzx edx, byte [updated + rbx]
    call write_bool
    cmp byte [updated + rbx], 0
    je .kept
    movzx eax, byte [probs + rbx]
    mov ecx, 8
    call write_literal
.kept:
    inc ebx
    cmp ebx, PROBS_SIZE
    jb .prob
    LITERAL 1, 1                    ; skip flags follow
    LITERAL [skip_prob], 8
    pop rbx
    ret

; vp8_encode(rdi = rgba, rsi = width, rdx = height, rcx = quality)
FUNC vp8_encode
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    sub rsp, 8
    mov r15, rdi
    mov [width], rsi
    mov [height], rdx
    mov rax, rcx
    cmp rax, 1
    jge .low_ok
    mov eax, 1
.low_ok:
    cmp rax, 100
    jle .high_ok
    mov eax, 100
.high_ok:
    lea rcx, [vp8_quality_q]
    movzx eax, byte [rcx + rax]
    mov [q_index], eax
    lea r8, [vp8_dc_table]
    lea r9, [vp8_ac_table]
    mov cx, [r8 + rax * 2]
    mov [steps], cx                 ; y1
    mov cx, [r9 + rax * 2]
    mov [steps + 2], cx
    movzx ecx, word [r8 + rax * 2]
    add ecx, ecx
    mov [steps + 4], cx             ; y2
    movzx ecx, word [r9 + rax * 2]
    imul ecx, ecx, 101581
    shr ecx, 16
    cmp ecx, 8
    jae .y2_ac
    mov ecx, 8
.y2_ac:
    mov [steps + 6], cx
    mov ecx, eax
    cmp ecx, 117
    jbe .uv_dc
    mov ecx, 117
.uv_dc:
    mov cx, [r8 + rcx * 2]
    mov [steps + 8], cx             ; chroma
    mov cx, [r9 + rax * 2]
    mov [steps + 10], cx

    mov rax, [width]
    add rax, 15
    shr rax, 4
    mov [mbw], rax
    mov rcx, [height]
    add rcx, 15
    shr rcx, 4
    mov [mbh], rcx
    imul rax, rcx
    mov [mbs], rax
    call make_planes
    mov edi, 16
    call bordered
    mov [rec], rax
    mov [rec_stride], rdx
    mov edi, 8
    call bordered
    mov [rec + 8], rax
    mov [rec_stride + 8], rdx
    mov edi, 8
    call bordered
    mov [rec + 16], rax
    mov [rec_stride + 16], rdx
    imul rdi, [mbs], MB_size
    call m_alloc
    mov [info], rax
    imul rdi, [mbs], LEVELS_SIZE
    call m_alloc
    mov [levels], rax
    mov rdi, [mbw]
    shl rdi, 2
    call m_alloc
    mov [top_modes], rax
    imul rdi, [mbw], 9
    call m_alloc
    mov [top_nz], rax
    mov edi, PART0_MAX + 1
    call m_alloc
    mov rbx, rax                    ; the first partition
    mov dword [allow_4x4], 1

.again:
    call analyze
    lea rsi, [vp8_coeffs_default]
    lea rdi, [probs]
    mov ecx, PROBS_SIZE
    rep movsb
    lea rdi, [stats]
    mov ecx, PROBS_SIZE * 2
    xor eax, eax
    rep stosd
    mov dword [counting], 1
    call all_tokens
    mov dword [counting], 0
    call fit_probs

    ; how often a macroblock has something to say
    mov rsi, [info]
    mov rcx, [mbs]
    xor eax, eax                    ; with nothing
.skips:
    movzx edx, byte [rsi + MB.skip]
    add rax, rdx
    add rsi, MB_size
    dec rcx
    jnz .skips
    mov rcx, [mbs]
    sub rcx, rax
    imul rax, rcx, 255
    xor edx, edx
    div qword [mbs]
    test eax, eax
    jnz .prob_ok
    mov eax, 1
.prob_ok:
    mov [skip_prob], eax

    ; the first partition must fit its 19 bits
    mov rax, [mbs]
    imul rax, rax, 20
    add rax, 2048
    cmp rax, PART0_MAX
    jbe .bounded
    cmp dword [allow_4x4], 0
    je .bounded
    mov rax, [mbs]
    cmp rax, 50000                  ; at most some 10 bytes each otherwise
    jbe .bounded
    mov dword [allow_4x4], 0
    jmp .again
.bounded:
    mov rdi, rbx
    mov esi, PART0_MAX
    call enc_init
    call write_header
    call write_modes
    call enc_finish
    mov r12, rax                    ; its length

    imul r13, [mbs], 1100
    add r13, 4096
    mov eax, 192 << 20
    cmp r13, rax
    cmova r13, rax
    mov rdi, r13
    call m_alloc
    mov r14, rax
    mov rdi, rax
    mov rsi, r13
    call enc_init
    call all_tokens
    call enc_finish
    mov r13, rax

    ; frame tag: a key frame, shown
    mov rax, r12
    shl rax, 5
    or rax, 0x10
    mov edi, eax
    call out_byte
    shr edi, 8
    call out_byte
    shr edi, 8
    call out_byte
    mov edi, 0x9d
    call out_byte
    mov edi, 0x01
    call out_byte
    mov edi, 0x2a
    call out_byte
    mov rdi, [width]
    call out_byte
    shr edi, 8
    call out_byte
    mov rdi, [height]
    call out_byte
    shr edi, 8
    call out_byte
    mov rdi, rbx
    mov rsi, r12
    call out_put
    mov rdi, r14
    mov rsi, r13
    call out_put
    add rsp, 8
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret
