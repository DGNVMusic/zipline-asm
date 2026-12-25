; AV1's prediction of intra frames (specification 7.11): the intra modes with
; their edge filters, palettes, chroma from luma and intra block copy. Samples
; are 16 bits wide whatever the bit depth.

%include "macros.inc"
%include "media.inc"
%include "av1.inc"

%define HAVE_LEFT       1
%define HAVE_ABOVE      2
%define HAVE_AR         4
%define HAVE_BL         8

%define EDGE_BEFORE     32              ; words kept ahead of the edge arrays
%define EDGE_WORDS      (EDGE_BEFORE + 576)

extern t_Tx_Width, t_Tx_Height, t_Tx_Width_Log2, t_Tx_Height_Log2
extern t_Num_4x4_Blocks_Wide, t_Num_4x4_Blocks_High, t_Subsampled_Size
extern t_Mode_To_Angle, t_Dr_Intra_Derivative, t_Intra_Filter_Taps, t_Intra_Edge_Kernel
extern t_Sm_Weights_Tx_4x4, t_Sm_Weights_Tx_8x8, t_Sm_Weights_Tx_16x16
extern t_Sm_Weights_Tx_32x32, t_Sm_Weights_Tx_64x64

section .data.rel.ro progbits alloc noexec write align=8
; by log2 of the side, from 2
smooth_weights: dq t_Sm_Weights_Tx_4x4, t_Sm_Weights_Tx_8x8, t_Sm_Weights_Tx_16x16
                dq t_Sm_Weights_Tx_32x32, t_Sm_Weights_Tx_64x64

section .bss align=16
above_buf:      resw EDGE_WORDS
left_buf:       resw EDGE_WORDS
copy_buf:       resw 128 * 128          ; the source of a block copy
cfl_luma:       resd 32 * 32
pp_dst:         resq 1                  ; the block's first sample
pp_stride:      resq 1                  ; in bytes
pp_plane:       resd 1
pp_x:           resd 1
pp_y:           resd 1
pp_w:           resd 1
pp_h:           resd 1
pp_log2w:       resd 1
pp_log2h:       resd 1
pp_mode:        resd 1
pp_flags:       resd 1
pp_maxx:        resd 1
pp_maxy:        resd 1
pp_txsz:        resd 1
pp_txw:         resd 1
pp_txh:         resd 1
pp_angle:       resd 1
pp_up_above:    resd 1
pp_up_left:     resd 1
pp_filter_type: resd 1

%define ABOVE (above_buf + EDGE_BEFORE * 2)
%define LEFT  (left_buf + EDGE_BEFORE * 2)

section .text

; av1_predict(edi = plane, esi = x, edx = y, ecx = txSz, r8d = what is there,
;             r9d = x4 | y4 << 16 of the transform block within its block)
FUNC av1_predict
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    mov [pp_plane], edi
    mov [pp_x], esi
    mov [pp_y], edx
    mov [pp_txsz], ecx
    mov [pp_flags], r8d
    mov eax, [g_stride + rdi * 4]
    add eax, eax
    mov [pp_stride], rax
    imul rax, rdx
    mov ebx, esi
    lea rax, [rax + rbx * 2]
    add rax, [g_plane + rdi * 8]
    mov [pp_dst], rax
    movzx eax, byte [t_Tx_Width_Log2 + rcx]
    mov [pp_log2w], eax
    movzx eax, byte [t_Tx_Height_Log2 + rcx]
    mov [pp_log2h], eax
    movzx eax, byte [t_Tx_Width + rcx]
    mov [pp_w], eax
    mov [pp_txw], eax
    movzx eax, byte [t_Tx_Height + rcx]
    mov [pp_h], eax
    mov [pp_txh], eax

    mov eax, [g_palette_size_y]
    test edi, edi
    jz .palette_size
    mov eax, [g_palette_size_uv]
.palette_size:
    test eax, eax
    jnz .palette

    ; the mode, chroma from luma starting from DC
    mov eax, [g_ymode]
    test edi, edi
    jz .mode
    mov eax, [g_uvmode]
    cmp eax, UV_CFL_PRED
    jne .mode
    mov eax, DC_PRED
.mode:
    mov [pp_mode], eax

    mov eax, [g_mi_cols]
    shl eax, 2
    mov ebx, [g_mi_rows]
    shl ebx, 2
    test edi, edi
    jz .bounds
    mov ecx, [g_sub_x]
    shr eax, cl
    mov ecx, [g_sub_y]
    shr ebx, cl
.bounds:
    dec eax
    dec ebx
    mov [pp_maxx], eax
    mov [pp_maxy], ebx
    call build_edges

    mov eax, [pp_mode]
    cmp dword [pp_plane], 0
    jne .not_recursive
    cmp dword [g_use_filter_intra], 0
    je .not_recursive
    call predict_recursive
    jmp .done
.not_recursive:
    cmp eax, DC_PRED
    je .dc
    cmp eax, D67_PRED
    jbe .directional
    cmp eax, PAETH_PRED
    je .paeth
    call predict_smooth
    jmp .cfl
.dc:
    call predict_dc
    jmp .cfl
.directional:
    call predict_directional
    jmp .cfl
.paeth:
    call predict_paeth
.cfl:
    cmp dword [pp_plane], 0
    je .done
    cmp dword [g_uvmode], UV_CFL_PRED
    jne .done
    call chroma_from_luma
    jmp .done

.palette:
    lea rbx, [g_palette_y]
    lea rsi, [g_colormap_y]
    test edi, edi
    jz .map
    lea rsi, [g_colormap_uv]
    lea rbx, [g_palette_u]
    cmp edi, 1
    je .map
    lea rbx, [g_palette_v]
.map:
    movzx eax, r9w                  ; x4
    shr r9d, 16                     ; y4
    shl r9d, 8                      ; y4 * 4 * 64
    lea eax, [r9 + rax * 4]
    add rsi, rax
    mov rdi, [pp_dst]
    mov edx, [pp_h]
.palette_row:
    xor ecx, ecx
.palette_sample:
    movzx eax, byte [rsi + rcx]
    movzx eax, word [rbx + rax * 2]
    mov [rdi + rcx * 2], ax
    inc ecx
    cmp ecx, [pp_w]
    jb .palette_sample
    add rsi, 64
    add rdi, [pp_stride]
    dec edx
    jnz .palette_row
.done:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

; the row above and the column to the left of the block, each w + h long
build_edges:
    mov r8, [pp_dst]
    mov r9, [pp_stride]
    mov r10, r8
    sub r10, r9                     ; the row above
    mov r11d, [pp_flags]
    mov ebp, [pp_w]
    add ebp, [pp_h]                 ; how many
    mov ecx, [g_bitdepth]
    mov r12d, 1
    dec ecx
    shl r12d, cl                    ; half the range

    ; above
    xor ecx, ecx
    test r11d, HAVE_ABOVE
    jnz .above_copy
    lea eax, [r12 - 1]
    test r11d, HAVE_LEFT
    jz .above_fill
    movzx eax, word [r8 - 2]
.above_fill:
    mov [ABOVE + rcx * 2], ax
    inc ecx
    cmp ecx, ebp
    jb .above_fill
    jmp .left
.above_copy:
    mov eax, [pp_w]
    test r11d, HAVE_AR
    jz .above_limit
    add eax, eax
.above_limit:
    dec eax                         ; the last offset
    mov edx, [pp_maxx]
    sub edx, [pp_x]
    cmp eax, edx
    cmovg eax, edx
    mov edx, eax
.above_sample:
    mov eax, ecx
    cmp eax, edx
    cmovg eax, edx
    movsxd rax, eax
    movzx eax, word [r10 + rax * 2]
    mov [ABOVE + rcx * 2], ax
    inc ecx
    cmp ecx, ebp
    jb .above_sample

.left:
    xor ecx, ecx
    test r11d, HAVE_LEFT
    jnz .left_copy
    lea eax, [r12 + 1]
    test r11d, HAVE_ABOVE
    jz .left_fill
    movzx eax, word [r10]
.left_fill:
    mov [LEFT + rcx * 2], ax
    inc ecx
    cmp ecx, ebp
    jb .left_fill
    jmp .corner
.left_copy:
    mov eax, [pp_h]
    test r11d, HAVE_BL
    jz .left_limit
    add eax, eax
.left_limit:
    dec eax
    mov edx, [pp_maxy]
    sub edx, [pp_y]
    cmp eax, edx
    cmovg eax, edx
    mov edx, eax
.left_sample:
    mov eax, ecx
    cmp eax, edx
    cmovg eax, edx
    movsxd rax, eax
    imul rax, r9
    movzx eax, word [r8 + rax - 2]
    mov [LEFT + rcx * 2], ax
    inc ecx
    cmp ecx, ebp
    jb .left_sample

.corner:
    mov eax, r12d
    mov ecx, r11d
    and ecx, HAVE_LEFT | HAVE_ABOVE
    jz .corner_store
    cmp ecx, HAVE_ABOVE
    je .corner_above
    cmp ecx, HAVE_LEFT
    je .corner_left
    movzx eax, word [r10 - 2]
    jmp .corner_store
.corner_above:
    movzx eax, word [r10]
    jmp .corner_store
.corner_left:
    movzx eax, word [r8 - 2]
.corner_store:
    mov [ABOVE - 2], ax
    mov [LEFT - 2], ax
    ret

; fill_block(eax = value)
fill_block:
    mov rdi, [pp_dst]
    mov edx, [pp_h]
.row:
    mov ecx, [pp_w]
    mov rsi, rdi
    rep stosw
    mov rdi, rsi
    add rdi, [pp_stride]
    dec edx
    jnz .row
    ret

predict_dc:
    mov r11d, [pp_flags]
    xor eax, eax                    ; sum
    xor ebx, ebx                    ; count
    test r11d, HAVE_LEFT
    jz .above
    mov ecx, [pp_h]
    add ebx, ecx
.left_sum:
    movzx edx, word [LEFT + rcx * 2 - 2]
    add eax, edx
    dec ecx
    jnz .left_sum
.above:
    test r11d, HAVE_ABOVE
    jz .divide
    mov ecx, [pp_w]
    add ebx, ecx
.above_sum:
    movzx edx, word [ABOVE + rcx * 2 - 2]
    add eax, edx
    dec ecx
    jnz .above_sum
.divide:
    test ebx, ebx
    jz .none
    mov ecx, ebx
    shr ecx, 1
    add eax, ecx
    xor edx, edx
    div ebx
    jmp fill_block
.none:
    mov ecx, [g_bitdepth]
    dec ecx
    mov eax, 1
    shl eax, cl
    jmp fill_block

predict_paeth:
    mov rdi, [pp_dst]
    xor ebx, ebx                    ; i
.row:
    movzx r8d, word [LEFT + rbx * 2]
    movzx r10d, word [ABOVE - 2]    ; top left
    xor ecx, ecx
.sample:
    movzx r9d, word [ABOVE + rcx * 2]
    ; pLeft = |top - topLeft|, pTop = |left - topLeft|
    mov eax, r9d
    sub eax, r10d
    mov edx, eax
    neg eax
    cmovs eax, edx                  ; pLeft
    mov edx, r8d
    sub edx, r10d
    mov ebp, edx
    neg edx
    cmovs edx, ebp                  ; pTop
    mov ebp, r9d
    add ebp, r8d
    sub ebp, r10d
    sub ebp, r10d
    mov esi, ebp
    neg ebp
    cmovs ebp, esi                  ; pTopLeft
    mov esi, r8d
    cmp eax, edx
    ja .not_left
    cmp eax, ebp
    jbe .store
.not_left:
    mov esi, r9d
    cmp edx, ebp
    jbe .store
    mov esi, r10d
.store:
    mov [rdi + rcx * 2], si
    inc ecx
    cmp ecx, [pp_w]
    jb .sample
    add rdi, [pp_stride]
    inc ebx
    cmp ebx, [pp_h]
    jb .row
    ret

predict_smooth:
    mov eax, [pp_log2w]
    mov r12, [smooth_weights + rax * 8 - 16]    ; across
    mov eax, [pp_log2h]
    mov r13, [smooth_weights + rax * 8 - 16]    ; down
    mov eax, [pp_w]
    movzx r14d, word [ABOVE + rax * 2 - 2]      ; top right
    mov eax, [pp_h]
    movzx r15d, word [LEFT + rax * 2 - 2]       ; bottom left
    mov rdi, [pp_dst]
    xor ebx, ebx                    ; i
.row:
    movzx r8d, byte [r13 + rbx]     ; the weight down
    movzx r9d, word [LEFT + rbx * 2]
    xor ecx, ecx
.sample:
    movzx r10d, byte [r12 + rcx]    ; the weight across
    movzx r11d, word [ABOVE + rcx * 2]
    cmp dword [pp_mode], SMOOTH_H_PRED
    je .across_only
    ; vertical part
    mov eax, r8d
    imul eax, r11d
    mov edx, 256
    sub edx, r8d
    imul edx, r15d
    add eax, edx
    cmp dword [pp_mode], SMOOTH_V_PRED
    je .one
    mov edx, r10d
    imul edx, r9d
    add eax, edx
    mov edx, 256
    sub edx, r10d
    imul edx, r14d
    add eax, edx
    add eax, 256
    shr eax, 9
    jmp .store
.across_only:
    mov eax, r10d
    imul eax, r9d
    mov edx, 256
    sub edx, r10d
    imul edx, r14d
    add eax, edx
.one:
    add eax, 128
    shr eax, 8
.store:
    mov [rdi + rcx * 2], ax
    inc ecx
    cmp ecx, [pp_w]
    jb .sample
    add rdi, [pp_stride]
    inc ebx
    cmp ebx, [pp_h]
    jb .row
    ret

; the recursive ("filter") intra prediction, 4x2 samples at a time
predict_recursive:
    sub rsp, 32                     ; p[0..6], dwords
    mov rbp, [pp_dst]
    xor r12d, r12d                  ; row (i2 * 2)
.rows:
    xor r13d, r13d                  ; column (j4 * 4)
.columns:
    mov r14, [pp_stride]
    mov eax, r12d
    imul rax, r14
    lea r15, [rbp + rax]            ; the row's start
    xor ecx, ecx                    ; p[0..4]
.top:
    lea eax, [r13 + rcx - 1]
    movsxd rax, eax
    test r12d, r12d
    jnz .inner_top
    movsx edx, word [ABOVE + rax * 2]
    jmp .top_store
.inner_top:
    test r13d, r13d
    jnz .from_frame
    test ecx, ecx
    jnz .from_frame
    movsx edx, word [LEFT + r12 * 2 - 2]
    jmp .top_store
.from_frame:
    mov rsi, r15
    sub rsi, r14                    ; the row above, within the block
    movzx edx, word [rsi + rax * 2]
.top_store:
    mov [rsp + rcx * 4], edx
    inc ecx
    cmp ecx, 5
    jb .top
    ; p[5], p[6]: to the left
    test r13d, r13d
    jnz .left_frame
    movzx edx, word [LEFT + r12 * 2]
    mov [rsp + 20], edx
    movzx edx, word [LEFT + r12 * 2 + 2]
    mov [rsp + 24], edx
    jmp .filter
.left_frame:
    movzx edx, word [r15 + r13 * 2 - 2]
    mov [rsp + 20], edx
    lea rsi, [r15 + r14]
    movzx edx, word [rsi + r13 * 2 - 2]
    mov [rsp + 24], edx
.filter:
    imul eax, [g_filter_intra_mode], 56
    lea rsi, [t_Intra_Filter_Taps + rax]
    xor ebx, ebx                    ; which of the eight
.output:
    xor edx, edx                    ; pr
    xor ecx, ecx
.tap:
    movsx eax, byte [rsi + rcx]
    imul eax, [rsp + rcx * 4]
    add edx, eax
    inc ecx
    cmp ecx, 7
    jb .tap
    ; Round2Signed(pr, 4)
    mov eax, edx
    neg eax
    cmovs eax, edx
    add eax, 8
    sar eax, 4
    test edx, edx
    jns .signed
    neg eax
.signed:
    xor ecx, ecx
    test eax, eax
    cmovs eax, ecx
    mov ecx, [g_bitdepth]
    mov edx, 1
    shl edx, cl
    dec edx
    cmp eax, edx
    cmovg eax, edx
    mov ecx, ebx
    and ecx, 3
    add ecx, r13d                   ; column
    mov rdi, r15
    cmp ebx, 4
    jb .upper
    add rdi, r14
.upper:
    mov [rdi + rcx * 2], ax
    add rsi, 7
    inc ebx
    cmp ebx, 8
    jb .output
    add r13d, 4
    cmp r13d, [pp_w]
    jb .columns
    add r12d, 2
    cmp r12d, [pp_h]
    jb .rows
    add rsp, 32
    ret

; -- directional prediction ----------------------------------------------------

; is_smooth(edi = row, esi = column, edx = plane) -> eax
is_smooth:
    mov eax, edi
    imul eax, [g_mi_stride]
    add eax, esi
    imul rax, rax, MI_BYTES
    add rax, [g_mi]
    test edx, edx
    jz .luma
    movzx eax, byte [rax + MI_UVMODE]
    jmp .test
.luma:
    movzx eax, byte [rax + MI_YMODE]
.test:
    sub eax, SMOOTH_PRED
    cmp eax, SMOOTH_H_PRED - SMOOTH_PRED
    setbe al
    movzx eax, al
    ret

; filter_type() -> eax: is a neighbour smoothly predicted?
filter_type:
    push rbx
    xor ebx, ebx
    mov eax, [g_avail_u]
    cmp dword [pp_plane], 0
    je .above
    mov eax, [g_avail_u_chroma]
.above:
    test eax, eax
    jz .left
    mov edi, [g_mi_row]
    dec edi
    mov esi, [g_mi_col]
    cmp dword [pp_plane], 0
    je .above_test
    cmp dword [g_sub_x], 0
    je .above_y
    test esi, 1
    jnz .above_y
    inc esi
.above_y:
    cmp dword [g_sub_y], 0
    je .above_test
    test dword [g_mi_row], 1
    jz .above_test
    dec edi
.above_test:
    mov edx, [pp_plane]
    call is_smooth
    or ebx, eax
.left:
    mov eax, [g_avail_l]
    cmp dword [pp_plane], 0
    je .left_have
    mov eax, [g_avail_l_chroma]
.left_have:
    test eax, eax
    jz .done
    mov edi, [g_mi_row]
    mov esi, [g_mi_col]
    dec esi
    cmp dword [pp_plane], 0
    je .left_test
    cmp dword [g_sub_x], 0
    je .left_y
    test dword [g_mi_col], 1
    jz .left_y
    dec esi
.left_y:
    cmp dword [g_sub_y], 0
    je .left_test
    test edi, 1
    jnz .left_test
    inc edi
.left_test:
    mov edx, [pp_plane]
    call is_smooth
    or ebx, eax
.done:
    mov eax, ebx
    pop rbx
    ret

; edge_strength(edi = delta) -> eax, 0 to 3
edge_strength:
    mov eax, edi
    neg eax
    cmovs eax, edi                  ; d
    mov ecx, [pp_w]
    add ecx, [pp_h]
    xor edx, edx                    ; strength
    cmp dword [pp_filter_type], 0
    jne .smooth
    cmp ecx, 8
    ja .p12
    cmp eax, 56
    jb .done
    mov edx, 1
    jmp .done
.p12:
    cmp ecx, 16
    ja .p24
    cmp eax, 40
    jb .done
    mov edx, 1
    jmp .done
.p24:
    cmp ecx, 24
    ja .p32
    cmp eax, 8
    jb .done
    mov edx, 1
    cmp eax, 16
    jb .done
    mov edx, 2
    cmp eax, 32
    jb .done
    mov edx, 3
    jmp .done
.p32:
    cmp ecx, 32
    ja .three
    mov edx, 1
    cmp eax, 4
    jb .done
    mov edx, 2
    cmp eax, 32
    jb .done
    mov edx, 3
    jmp .done
.smooth:
    cmp ecx, 8
    ja .s16
    cmp eax, 40
    jb .done
    mov edx, 1
    cmp eax, 64
    jb .done
    mov edx, 2
    jmp .done
.s16:
    cmp ecx, 16
    ja .s24
    cmp eax, 20
    jb .done
    mov edx, 1
    cmp eax, 48
    jb .done
    mov edx, 2
    jmp .done
.s24:
    cmp ecx, 24
    ja .three
    cmp eax, 4
    jb .done
.three:
    mov edx, 3
.done:
    mov eax, edx
    ret

; use_upsample(edi = delta) -> eax
use_upsample:
    mov eax, edi
    neg eax
    cmovs eax, edi
    test eax, eax
    jz .no
    cmp eax, 40
    jae .no
    mov ecx, [pp_w]
    add ecx, [pp_h]
    mov edx, 16
    cmp dword [pp_filter_type], 0
    je .limit
    mov edx, 8
.limit:
    cmp ecx, edx
    ja .no
    mov eax, 1
    ret
.no:
    xor eax, eax
    ret

; filter_edge(rdi = ABOVE or LEFT, esi = size, edx = strength)
filter_edge:
    test edx, edx
    jz .none
    sub rsp, 280                    ; edge[], at most 129 words
    push rdi
    push rsi
    mov ecx, esi
    lea rsi, [rdi - 2]
    lea rdi, [rsp + 16]
    rep movsw
    pop rsi
    pop rdi
    lea eax, [rdx + rdx * 4 - 5]    ; the kernel
    lea r8, [t_Intra_Edge_Kernel + rax]
    lea r9d, [rsi - 1]              ; the last index
    mov r10d, 1                     ; i
.sample:
    cmp r10d, esi
    jae .done
    xor r11d, r11d                  ; s
    xor ecx, ecx                    ; j
.tap:
    lea eax, [r10 + rcx - 2]
    xor edx, edx
    test eax, eax
    cmovs eax, edx
    cmp eax, r9d
    cmovg eax, r9d
    movzx eax, word [rsp + rax * 2]
    movzx edx, byte [r8 + rcx]
    imul eax, edx
    add r11d, eax
    inc ecx
    cmp ecx, 5
    jb .tap
    add r11d, 8
    shr r11d, 4
    mov [rdi + r10 * 2 - 2], r11w
    inc r10d
    jmp .sample
.done:
    add rsp, 280
.none:
    ret

; upsample_edge(rdi = ABOVE or LEFT, esi = samples): doubles them, from -2
upsample_edge:
    sub rsp, 64                     ; dup[], samples + 3 words, at most 19
    movzx eax, word [rdi - 2]
    mov [rsp], ax
    mov rcx, -1
.copy:
    movzx eax, word [rdi + rcx * 2]
    mov [rsp + rcx * 2 + 4], ax
    inc rcx
    cmp ecx, esi
    jl .copy
    movzx eax, word [rdi + rsi * 2 - 2]
    mov [rsp + rsi * 2 + 4], ax
    movzx eax, word [rsp]
    mov [rdi - 4], ax
    mov ecx, [g_bitdepth]
    mov r8d, 1
    shl r8d, cl
    dec r8d                         ; the largest sample
    xor ecx, ecx                    ; i
.sample:
    movzx eax, word [rsp + rcx * 2 + 2]
    movzx edx, word [rsp + rcx * 2 + 4]
    add eax, edx
    imul eax, eax, 9
    movzx edx, word [rsp + rcx * 2]
    sub eax, edx
    movzx edx, word [rsp + rcx * 2 + 6]
    sub eax, edx
    add eax, 8
    sar eax, 4
    xor edx, edx
    test eax, eax
    cmovs eax, edx
    cmp eax, r8d
    cmovg eax, r8d
    lea edx, [rcx * 4]
    movsxd rdx, edx
    mov [rdi + rdx - 2], ax
    movzx eax, word [rsp + rcx * 2 + 4]
    mov [rdi + rdx], ax
    inc ecx
    cmp ecx, esi
    jb .sample
    add rsp, 64
    ret

predict_directional:
    mov eax, [g_angle_y]
    cmp dword [pp_plane], 0
    je .delta
    mov eax, [g_angle_uv]
.delta:
    lea eax, [rax + rax * 2]        ; ANGLE_STEP
    mov ecx, [pp_mode]
    movzx ecx, word [t_Mode_To_Angle + rcx * 2]
    add eax, ecx
    mov [pp_angle], eax
    mov dword [pp_up_above], 0
    mov dword [pp_up_left], 0
    cmp dword [g_enable_intra_edge], 0
    je .derivatives
    cmp eax, 90
    je .derivatives
    cmp eax, 180
    je .derivatives
    jl .corner_test
    jmp .corner_done
.corner_test:
    cmp eax, 90
    jle .corner_done
    mov ecx, [pp_w]
    add ecx, [pp_h]
    cmp ecx, 24
    jb .corner_done
    movzx eax, word [LEFT]
    movzx ecx, word [ABOVE]
    add eax, ecx
    lea eax, [rax + rax * 4]
    movzx ecx, word [ABOVE - 2]
    lea ecx, [rcx + rcx * 2]
    lea eax, [rax + rcx * 2 + 8]
    shr eax, 4
    mov [ABOVE - 2], ax
    mov [LEFT - 2], ax
.corner_done:
    call filter_type
    mov [pp_filter_type], eax

    test dword [pp_flags], HAVE_ABOVE
    jz .filter_left
    mov edi, [pp_angle]
    sub edi, 90
    call edge_strength
    mov ebx, eax
    mov esi, [pp_maxx]
    sub esi, [pp_x]
    inc esi
    cmp esi, [pp_w]
    cmovg esi, [pp_w]
    cmp dword [pp_angle], 90
    jge .above_px
    add esi, [pp_h]
.above_px:
    inc esi
    lea rdi, [ABOVE]
    mov edx, ebx
    call filter_edge
.filter_left:
    test dword [pp_flags], HAVE_LEFT
    jz .upsample
    mov edi, [pp_angle]
    sub edi, 180
    call edge_strength
    mov ebx, eax
    mov esi, [pp_maxy]
    sub esi, [pp_y]
    inc esi
    cmp esi, [pp_h]
    cmovg esi, [pp_h]
    cmp dword [pp_angle], 180
    jle .left_px
    add esi, [pp_w]
.left_px:
    inc esi
    lea rdi, [LEFT]
    mov edx, ebx
    call filter_edge
.upsample:
    mov edi, [pp_angle]
    sub edi, 90
    call use_upsample
    mov [pp_up_above], eax
    test eax, eax
    jz .upsample_left
    mov esi, [pp_w]
    cmp dword [pp_angle], 90
    jge .up_above
    add esi, [pp_h]
.up_above:
    lea rdi, [ABOVE]
    call upsample_edge
.upsample_left:
    mov edi, [pp_angle]
    sub edi, 180
    call use_upsample
    mov [pp_up_left], eax
    test eax, eax
    jz .derivatives
    mov esi, [pp_h]
    cmp dword [pp_angle], 180
    jle .up_left
    add esi, [pp_w]
.up_left:
    lea rdi, [LEFT]
    call upsample_edge

.derivatives:
    ; r12d dx, r13d dy
    xor r12d, r12d
    xor r13d, r13d
    mov eax, [pp_angle]
    cmp eax, 90
    je .vertical
    cmp eax, 180
    je .horizontal
    jg .third
    cmp eax, 90
    jg .second
    movzx r12d, word [t_Dr_Intra_Derivative + rax * 2]
    jmp .zone1
.second:
    mov ecx, 180
    sub ecx, eax
    movzx r12d, word [t_Dr_Intra_Derivative + rcx * 2]
    movzx r13d, word [t_Dr_Intra_Derivative + rax * 2 - 180]
    jmp .zone2
.third:
    mov ecx, 270
    sub ecx, eax
    movzx r13d, word [t_Dr_Intra_Derivative + rcx * 2]
    jmp .zone3

.vertical:
    mov rdi, [pp_dst]
    mov edx, [pp_h]
.vertical_row:
    lea rsi, [ABOVE]
    mov ecx, [pp_w]
    mov rax, rdi
    rep movsw
    mov rdi, rax
    add rdi, [pp_stride]
    dec edx
    jnz .vertical_row
    ret
.horizontal:
    mov rdi, [pp_dst]
    xor edx, edx
.horizontal_row:
    movzx eax, word [LEFT + rdx * 2]
    mov ecx, [pp_w]
    mov rsi, rdi
    rep stosw
    mov rdi, rsi
    add rdi, [pp_stride]
    inc edx
    cmp edx, [pp_h]
    jb .horizontal_row
    ret

; below 90 degrees: from the row above alone
.zone1:
    mov rdi, [pp_dst]
    mov r14d, [pp_w]
    add r14d, [pp_h]
    dec r14d
    mov ecx, [pp_up_above]
    shl r14d, cl                    ; maxBaseX
    xor ebx, ebx                    ; i
.z1_row:
    lea eax, [rbx + 1]
    imul eax, r12d
    mov r8d, eax                    ; idx
    mov ecx, 6
    sub ecx, [pp_up_above]
    sar eax, cl
    mov r9d, eax                    ; base of the row
    mov ecx, [pp_up_above]
    shl r8d, cl
    shr r8d, 1
    and r8d, 0x1f                   ; shift
    xor r10d, r10d                  ; j
.z1_sample:
    mov eax, r10d
    mov ecx, [pp_up_above]
    shl eax, cl
    add eax, r9d                    ; base
    cmp eax, r14d
    jge .z1_end
    movsxd rax, eax
    movzx edx, word [ABOVE + rax * 2]
    movzx eax, word [ABOVE + rax * 2 + 2]
    mov ecx, 32
    sub ecx, r8d
    imul edx, ecx
    imul eax, r8d
    lea eax, [rax + rdx + 16]
    shr eax, 5
    jmp .z1_store
.z1_end:
    movsxd rax, r14d
    movzx eax, word [ABOVE + rax * 2]
.z1_store:
    mov [rdi + r10 * 2], ax
    inc r10d
    cmp r10d, [pp_w]
    jb .z1_sample
    add rdi, [pp_stride]
    inc ebx
    cmp ebx, [pp_h]
    jb .z1_row
    ret

; between 90 and 180: from both
.zone2:
    mov rdi, [pp_dst]
    mov ecx, [pp_up_above]
    mov r14d, -1
    shl r14d, cl                    ; -(1 << upsampleAbove)
    xor ebx, ebx                    ; i
.z2_row:
    xor r10d, r10d                  ; j
.z2_sample:
    mov eax, r10d
    shl eax, 6
    lea edx, [rbx + 1]
    imul edx, r12d
    sub eax, edx                    ; idx
    mov r8d, eax
    mov ecx, 6
    sub ecx, [pp_up_above]
    sar eax, cl                     ; base
    cmp eax, r14d
    jl .z2_left
    mov ecx, [pp_up_above]
    shl r8d, cl
    sar r8d, 1
    and r8d, 0x1f
    movsxd rax, eax
    movzx edx, word [ABOVE + rax * 2]
    movzx eax, word [ABOVE + rax * 2 + 2]
    jmp .z2_blend
.z2_left:
    mov eax, ebx
    shl eax, 6
    lea edx, [r10 + 1]
    imul edx, r13d
    sub eax, edx                    ; idx
    mov r8d, eax
    mov ecx, 6
    sub ecx, [pp_up_left]
    sar eax, cl
    mov ecx, [pp_up_left]
    shl r8d, cl
    sar r8d, 1
    and r8d, 0x1f
    movsxd rax, eax
    movzx edx, word [LEFT + rax * 2]
    movzx eax, word [LEFT + rax * 2 + 2]
.z2_blend:
    mov ecx, 32
    sub ecx, r8d
    imul edx, ecx
    imul eax, r8d
    lea eax, [rax + rdx + 16]
    shr eax, 5
    mov [rdi + r10 * 2], ax
    inc r10d
    cmp r10d, [pp_w]
    jb .z2_sample
    add rdi, [pp_stride]
    inc ebx
    cmp ebx, [pp_h]
    jb .z2_row
    ret

; above 180: from the column to the left alone
.zone3:
    xor r10d, r10d                  ; j
.z3_column:
    lea eax, [r10 + 1]
    imul eax, r13d
    mov r8d, eax
    mov ecx, 6
    sub ecx, [pp_up_left]
    sar eax, cl
    mov r9d, eax                    ; base of the column
    mov ecx, [pp_up_left]
    shl r8d, cl
    shr r8d, 1
    and r8d, 0x1f
    mov rdi, [pp_dst]
    lea rdi, [rdi + r10 * 2]
    xor ebx, ebx                    ; i
.z3_sample:
    mov eax, ebx
    mov ecx, [pp_up_left]
    shl eax, cl
    add eax, r9d
    movsxd rax, eax
    movzx edx, word [LEFT + rax * 2]
    movzx eax, word [LEFT + rax * 2 + 2]
    mov ecx, 32
    sub ecx, r8d
    imul edx, ecx
    imul eax, r8d
    lea eax, [rax + rdx + 16]
    shr eax, 5
    mov [rdi], ax
    add rdi, [pp_stride]
    inc ebx
    cmp ebx, [pp_h]
    jb .z3_sample
    inc r10d
    cmp r10d, [pp_w]
    jb .z3_column
    ret

; -- chroma from luma ----------------------------------------------------------

; adds the scaled luma variation to the chroma DC prediction
chroma_from_luma:
    mov r12d, [g_sub_x]
    mov r13d, [g_sub_y]
    mov r14d, [g_cfl_alpha_u]
    cmp dword [pp_plane], 1
    je .alpha
    mov r14d, [g_cfl_alpha_v]
.alpha:
    mov r8d, [g_stride]
    add r8d, r8d                    ; the luma stride in bytes
    xor r15d, r15d                  ; the sum
    xor ebx, ebx                    ; i
.row:
    mov eax, [pp_y]
    add eax, ebx
    mov ecx, r13d
    shl eax, cl                     ; lumaY
    mov edx, 1
    shl edx, cl
    mov ecx, [g_max_luma_h]
    sub ecx, edx
    cmp eax, ecx
    cmovg eax, ecx
    imul rax, r8
    add rax, [g_plane]
    mov rsi, rax                    ; the luma row
    xor r9d, r9d                    ; j
.sample:
    mov eax, [pp_x]
    add eax, r9d
    mov ecx, r12d
    shl eax, cl
    mov edx, 1
    shl edx, cl
    mov ecx, [g_max_luma_w]
    sub ecx, edx
    cmp eax, ecx
    cmovg eax, ecx                  ; lumaX
    lea rax, [rsi + rax * 2]
    movzx edx, word [rax]
    test r12d, r12d
    jz .one_across
    movzx ecx, word [rax + 2]
    add edx, ecx
.one_across:
    test r13d, r13d
    jz .summed
    movzx ecx, word [rax + r8]
    add edx, ecx
    test r12d, r12d
    jz .summed
    movzx ecx, word [rax + r8 + 2]
    add edx, ecx
.summed:
    mov ecx, 3
    sub ecx, r12d
    sub ecx, r13d
    shl edx, cl
    mov eax, ebx
    shl eax, 5
    add eax, r9d
    mov [cfl_luma + rax * 4], edx
    add r15d, edx
    inc r9d
    cmp r9d, [pp_w]
    jb .sample
    inc ebx
    cmp ebx, [pp_h]
    jb .row
    ; the average
    mov ecx, [pp_log2w]
    add ecx, [pp_log2h]
    mov eax, 1
    shl eax, cl
    shr eax, 1
    add r15d, eax
    shr r15d, cl

    mov ecx, [g_bitdepth]
    mov ebp, 1
    shl ebp, cl
    dec ebp
    mov rdi, [pp_dst]
    xor ebx, ebx
.apply_row:
    mov eax, ebx
    shl eax, 5
    lea rsi, [cfl_luma + rax * 4]
    xor r9d, r9d
.apply:
    mov eax, [rsi + r9 * 4]
    sub eax, r15d
    imul eax, r14d
    ; Round2Signed(, 6)
    mov edx, eax
    neg eax
    cmovs eax, edx
    add eax, 32
    shr eax, 6
    test edx, edx
    jns .signed
    neg eax
.signed:
    movzx edx, word [rdi + r9 * 2]
    add eax, edx
    xor edx, edx
    test eax, eax
    cmovs eax, edx
    cmp eax, ebp
    cmovg eax, ebp
    mov [rdi + r9 * 2], ax
    inc r9d
    cmp r9d, [pp_w]
    jb .apply
    add rdi, [pp_stride]
    inc ebx
    cmp ebx, [pp_h]
    jb .apply_row
    ret

; -- intra block copy ------------------------------------------------------------

; av1_predict_intrabc(): the whole block, from this frame at g_mv
FUNC av1_predict_intrabc
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    sub rsp, 56
    ; [0] plane, [4] width, [8] height, [12] x, [16] y, [20] last x, [24] last y
    ; [28] across fraction, [32] down fraction, [36] source x, [40] source y
    mov dword [rsp], 0
.plane:
    mov edi, [rsp]
    xor r12d, r12d                  ; subX
    xor r13d, r13d                  ; subY
    mov eax, [g_mi_size]
    test edi, edi
    jz .size
    mov r12d, [g_sub_x]
    mov r13d, [g_sub_y]
    lea eax, [rax * 2 + r12]
    lea eax, [rax * 2 + r13]
    movzx eax, byte [t_Subsampled_Size + rax]
.size:
    movzx ecx, byte [t_Num_4x4_Blocks_Wide + rax]
    shl ecx, 2
    mov [rsp + 4], ecx
    movzx ecx, byte [t_Num_4x4_Blocks_High + rax]
    shl ecx, 2
    mov [rsp + 8], ecx
    mov ecx, r12d
    mov eax, [g_mi_col]
    shr eax, cl
    shl eax, 2
    mov [rsp + 12], eax
    mov eax, [g_mi_cols]
    shl eax, 2
    add eax, r12d
    shr eax, cl
    dec eax
    mov [rsp + 20], eax
    mov ecx, r13d
    mov eax, [g_mi_row]
    shr eax, cl
    shl eax, 2
    mov [rsp + 16], eax
    mov eax, [g_mi_rows]
    shl eax, 2
    add eax, r13d
    shr eax, cl
    dec eax
    mov [rsp + 24], eax
    ; the vector in sixteenths of this plane's samples
    movsx eax, word [g_mv + 2]
    add eax, eax
    mov ecx, r12d
    sar eax, cl
    mov edx, eax
    and edx, 15
    mov [rsp + 28], edx
    sar eax, 4
    add eax, [rsp + 12]
    mov [rsp + 36], eax
    movsx eax, word [g_mv]
    add eax, eax
    mov ecx, r13d
    sar eax, cl
    mov edx, eax
    and edx, 15
    mov [rsp + 32], edx
    sar eax, 4
    add eax, [rsp + 16]
    mov [rsp + 40], eax

    ; InterRound0, InterRound1
    mov r14d, 3
    mov r15d, 11
    cmp dword [g_bitdepth], 12
    jne .rounds
    mov r14d, 5
    mov r15d, 9
.rounds:
    mov eax, [g_stride + rdi * 4]
    add eax, eax
    mov r8, rax                     ; the stride in bytes
    mov r9, [g_plane + rdi * 8]

    xor ebx, ebx                    ; row
.row:
    xor ebp, ebp                    ; column
.sample:
    ; two rows of two, each clamped into the frame
    xor r12d, r12d                  ; the vertical sum
    xor r13d, r13d                  ; which row
.tap_row:
    mov eax, [rsp + 40]
    add eax, ebx
    add eax, r13d
    xor ecx, ecx
    test eax, eax
    cmovs eax, ecx
    cmp eax, [rsp + 24]
    cmovg eax, [rsp + 24]
    imul rax, r8
    add rax, r9
    mov rsi, rax                    ; the source row
    mov eax, [rsp + 36]
    add eax, ebp
    mov edx, eax
    inc edx
    test eax, eax
    cmovs eax, ecx
    cmp eax, [rsp + 20]
    cmovg eax, [rsp + 20]
    test edx, edx
    cmovs edx, ecx
    cmp edx, [rsp + 20]
    cmovg edx, [rsp + 20]
    movzx eax, word [rsi + rax * 2]
    movzx edx, word [rsi + rdx * 2]
    mov ecx, [rsp + 28]
    shl ecx, 3                      ; the second tap
    sub edx, eax
    imul edx, ecx
    shl eax, 7
    add eax, edx
    mov ecx, r14d
    mov edx, 1
    shl edx, cl
    shr edx, 1
    add eax, edx
    shr eax, cl                     ; the intermediate sample
    mov ecx, [rsp + 32]
    shl ecx, 3
    test r13d, r13d
    jnz .second
    mov edx, 128
    sub edx, ecx
    mov ecx, edx
.second:
    imul eax, ecx
    add r12d, eax
    inc r13d
    cmp r13d, 2
    jb .tap_row
    mov ecx, r15d
    mov eax, 1
    shl eax, cl
    shr eax, 1
    add eax, r12d
    shr eax, cl
    mov ecx, ebx
    shl ecx, 7
    add ecx, ebp
    mov [copy_buf + rcx * 2], ax
    inc ebp
    cmp ebp, [rsp + 4]
    jb .sample
    inc ebx
    cmp ebx, [rsp + 8]
    jb .row

    ; into the frame
    mov eax, [rsp + 16]
    imul rax, r8
    add rax, r9
    mov ecx, [rsp + 12]
    lea rdi, [rax + rcx * 2]
    lea rsi, [copy_buf]
    mov edx, [rsp + 8]
.store_row:
    mov ecx, [rsp + 4]
    mov rax, rdi
    mov rbx, rsi
    rep movsw
    lea rdi, [rax + r8]
    lea rsi, [rbx + 256]
    dec edx
    jnz .store_row
    inc dword [rsp]
    cmp dword [g_has_chroma], 0
    je .done
    cmp dword [rsp], 3
    jb .plane
.done:
    add rsp, 56
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret
