; The AV1 filters applied to a whole decoded frame (specification 7.14 to
; 7.17): deblocking, CDEF, superres upscaling and loop restoration.
;
; The frame is g_plane, 16-bit samples. Deblocking works in place; each later
; filter writes to a new set of planes. On return g_plane and g_stride name
; the finished picture.

%include "macros.inc"
%include "media.inc"
%include "av1.inc"

global av1_postfilter

extern m_alloc, m_fail
extern t_Tx_Width, t_Tx_Height
extern t_Div_Table, t_Cdef_Pri_Taps, t_Cdef_Sec_Taps, t_Cdef_Directions
extern t_Cdef_Uv_Dir, t_Sgr_Params, t_Upscale_Filter

%define CDEF_UNAVAIL    0x8000
%define CB_STRIDE       32              ; bytes in a row of the CDEF buffer
%define LR_STRIDE       400             ; samples in a row of the LR buffers
%define LR_ROWS         72

section .bss align=16

; CDEF: the block with its two-sample border
cdef_buf:       resw 16 * 16
; loop restoration: the padded source of one block
lr_src:         resw LR_STRIDE * LR_ROWS
lr_sum:         resd (LR_STRIDE + 1) * (LR_ROWS + 1)
lr_sqs:         resd (LR_STRIDE + 1) * (LR_ROWS + 1)
lr_a:           resd LR_STRIDE * LR_ROWS
lr_b:           resd LR_STRIDE * LR_ROWS
lr_flt0:        resd LR_STRIDE * LR_ROWS
lr_flt1:        resd LR_STRIDE * LR_ROWS
lr_inter:       resd LR_STRIDE * LR_ROWS

cur_planes:     resq 3                  ; deblocked
cdef_planes:    resq 3                  ; deblocked and CDEF filtered
out_planes:     resq 3                  ; loop restored

pmax:           resd 1                  ; the largest sample value
bdshift:        resd 1                  ; BitDepth - 8

; deblocking
lf_plane:       resd 1
lf_pass:        resd 1
lf_sx:          resd 1
lf_sy:          resd 1
lf_size:        resd 1
lf_limit:       resd 1
lf_blimit:      resd 1
lf_thresh:      resd 1
lf_flat:        resd 1
lf_px:          resd 16                 ; p6 .. p0, q0 .. q6

; CDEF
cd_r:           resd 1
cd_c:           resd 1
cd_idx:         resd 1
cd_dir:         resd 1
cd_var:         resd 1
cd_pri:         resd 1                  ; luma strengths
cd_sec:         resd 1
cd_uvpri:       resd 1
cd_uvsec:       resd 1
cd_partial:     resd 8 * 16
cd_cost:        resd 8
cd_off:         resq 12                 ; byte offsets into cdef_buf
cd_weight:      resd 12
cd_prithr:      resd 4                  ; xmm arguments
cd_secthr:      resd 4
cd_priadj:      resd 4
cd_secadj:      resd 4

; superres
us_stride:      resd 3
us_w:           resd 3
us_step:        resd 1                  ; stepX
us_x0:          resd 1                  ; srcX of the first sample

; loop restoration
lr_plane:       resd 1
lr_w:           resd 1                  ; of the plane
lr_h:           resd 1
lr_x0:          resd 1                  ; of the block
lr_y0:          resd 1
lr_bw:          resd 1
lr_bh:          resd 1
lr_stripe0:     resd 1
lr_stripe1:     resd 1
lr_unit:        resq 1
lr_unit_row:    resd 1
lr_vf:          resd 7
lr_hf:          resd 7
lr_r:           resd 1
lr_s:           resd 1
lr_n:           resd 1
lr_recip:       resd 1

section .rodata
align 16
words_8000:     times 8 dw CDEF_UNAVAIL
words_8:        times 8 dw 8

section .text

; ---------------------------------------------------------------------------
av1_postfilter:
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    mov ecx, [g_bitdepth]
    mov eax, 1
    shl eax, cl
    dec eax
    mov [pmax], eax
    sub ecx, 8
    mov [bdshift], ecx

    mov eax, [g_lf_level]
    or eax, [g_lf_level + 4]
    jz .no_deblock
    call deblock
.no_deblock:
    xor ebx, ebx
.planes:
    mov rax, [g_plane + rbx * 8]
    mov [cur_planes + rbx * 8], rax
    mov [cdef_planes + rbx * 8], rax
    inc ebx
    cmp ebx, [g_planes]
    jb .planes

    cmp dword [g_enable_cdef], 0
    je .no_cdef
    cmp dword [g_coded_lossless], 0
    jne .no_cdef
    cmp dword [g_allow_intrabc], 0
    jne .no_cdef
    call cdef
.no_cdef:
    cmp dword [g_use_superres], 0
    je .no_superres
    call superres
.no_superres:
    xor ebx, ebx
.final:
    mov rax, [cdef_planes + rbx * 8]
    mov [out_planes + rbx * 8], rax
    inc ebx
    cmp ebx, [g_planes]
    jb .final
    cmp dword [g_uses_lr], 0
    je .no_lr
    call restore
.no_lr:
    xor ebx, ebx
.publish:
    mov rax, [out_planes + rbx * 8]
    mov [g_plane + rbx * 8], rax
    inc ebx
    cmp ebx, [g_planes]
    jb .publish
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

; plane_bytes(ebx = plane) -> rax = the bytes of a plane buffer
plane_bytes:
    mov eax, [g_plane_h + rbx * 4]
    add eax, 128
    mov ecx, [g_stride + rbx * 4]
    imul rax, rcx
    add rax, rax
    ret

; -- deblocking ---------------------------------------------------------------

deblock:
    xor eax, eax
    mov [lf_plane], eax
    mov ecx, [bdshift]
    mov eax, 1
    shl eax, cl
    mov [lf_flat], eax
.plane:
    mov eax, [lf_plane]
    xor ecx, ecx
    xor edx, edx
    test eax, eax
    jz .sub
    cmp dword [g_lf_level + rax * 4 + 4], 0
    je .next_plane
    mov ecx, [g_sub_x]
    mov edx, [g_sub_y]
.sub:
    mov [lf_sx], ecx
    mov [lf_sy], edx
    mov dword [lf_pass], 0
.pass:
    xor r12d, r12d                  ; row
.row:
    cmp r12d, [g_mi_rows]
    jae .next_pass
    lea eax, [r12 * 4]
    cmp eax, [g_frame_h]
    jae .next_pass
    cmp dword [lf_pass], 0
    je .row_ok
    test r12d, r12d
    jz .next_row
.row_ok:
    xor r15d, r15d                  ; column
.column:
    cmp r15d, [g_mi_cols]
    jae .next_row
    lea eax, [r15 * 4]
    cmp eax, [g_frame_w]
    jae .next_row
    cmp dword [lf_pass], 0
    jne .edge
    test r15d, r15d
    jz .next_column
.edge:
    call deblock_edge
.next_column:
    mov ecx, [lf_sx]
    mov eax, 1
    shl eax, cl
    add r15d, eax
    jmp .column
.next_row:
    mov ecx, [lf_sy]
    mov eax, 1
    shl eax, cl
    add r12d, eax
    jmp .row
.next_pass:
    inc dword [lf_pass]
    cmp dword [lf_pass], 2
    jb .pass
.next_plane:
    inc dword [lf_plane]
    mov eax, [lf_plane]
    cmp eax, [g_planes]
    jb .plane
    ret

; deblock_edge(r12d = row, r15d = column): one 4 sample boundary
deblock_edge:
    mov r13d, r12d
    or r13d, [lf_sy]                ; the block on this side
    mov r14d, r15d
    or r14d, [lf_sx]
    mov r8d, r13d                   ; and on the other
    mov r9d, r14d
    mov eax, 1
    cmp dword [lf_pass], 0
    je .across_x
    mov ecx, [lf_sy]
    shl eax, cl
    sub r8d, eax
    jmp .sizes
.across_x:
    mov ecx, [lf_sx]
    shl eax, cl
    sub r9d, eax
.sizes:
    mov edx, [lf_plane]
    mov rsi, [g_lf_tx + rdx * 8]
    mov eax, r13d
    mov ecx, [lf_sy]
    shr eax, cl
    imul eax, [g_mi_stride]
    mov edx, r14d
    mov ecx, [lf_sx]
    shr edx, cl
    add eax, edx
    movzx ebx, byte [rsi + rax]     ; txSz
    mov eax, r8d
    mov ecx, [lf_sy]
    shr eax, cl
    imul eax, [g_mi_stride]
    mov edx, r9d
    mov ecx, [lf_sx]
    shr edx, cl
    add eax, edx
    movzx ebp, byte [rsi + rax]     ; prevTxSz
    ; the position in the plane
    mov r10d, r15d
    shl r10d, 2
    mov ecx, [lf_sx]
    shr r10d, cl                    ; xP
    mov r11d, r12d
    shl r11d, 2
    mov ecx, [lf_sy]
    shr r11d, cl                    ; yP
    cmp dword [lf_pass], 0
    jne .horizontal
    movzx eax, byte [t_Tx_Width + rbx]
    lea ecx, [rax - 1]
    test r10d, ecx
    jnz .out                        ; not a transform edge
    movzx ecx, byte [t_Tx_Width + rbp]
    jmp .filter_size
.horizontal:
    movzx eax, byte [t_Tx_Height + rbx]
    lea ecx, [rax - 1]
    test r11d, ecx
    jnz .out
    movzx ecx, byte [t_Tx_Height + rbp]
.filter_size:
    cmp ecx, eax
    cmova ecx, eax
    mov eax, 16
    cmp dword [lf_plane], 0
    je .cap
    mov eax, 8
.cap:
    cmp ecx, eax
    cmova ecx, eax
    mov [lf_size], ecx

    mov eax, r13d
    imul eax, [g_mi_stride]
    add eax, r14d
    imul rdi, rax, MI_BYTES
    add rdi, [g_mi]
    call filter_level
    test eax, eax
    jnz .level
    mov eax, r8d
    imul eax, [g_mi_stride]
    add eax, r9d
    imul rdi, rax, MI_BYTES
    add rdi, [g_mi]
    call filter_level
    test eax, eax
    jz .out
.level:
    ; limit, blimit and thresh, scaled to the bit depth
    mov ebx, eax                    ; lvl
    xor ecx, ecx
    mov edx, [g_lf_sharpness]
    test edx, edx
    jz .shift
    inc ecx
    cmp edx, 4
    jbe .shift
    inc ecx
.shift:
    mov eax, ebx
    shr eax, cl
    test edx, edx
    jz .at_least_one
    mov ecx, 9
    sub ecx, edx
    cmp eax, ecx
    cmovg eax, ecx
.at_least_one:
    cmp eax, 1
    mov ecx, 1
    cmovl eax, ecx                  ; limit
    lea edx, [rbx * 2 + 4]
    add edx, eax                    ; blimit
    shr ebx, 4                      ; thresh
    mov ecx, [bdshift]
    shl eax, cl
    mov [lf_limit], eax
    shl edx, cl
    mov [lf_blimit], edx
    shl ebx, cl
    mov [lf_thresh], ebx

    mov eax, [lf_plane]
    mov esi, [g_stride + rax * 4]
    mov rdi, [g_plane + rax * 8]
    mov ecx, r11d
    imul rcx, rsi
    add rcx, r10
    lea rdi, [rdi + rcx * 2]        ; q0 of the first line
    add rsi, rsi                    ; bytes in a row
    mov ebx, 2
    ; rsi = the step across the edge, rbx = from one line to the next
    cmp dword [lf_pass], 0
    jne .go
    xchg rbx, rsi
.go:
    mov ebp, 4
.line:
    push rdi
    push rsi
    call filter_line
    pop rsi
    pop rdi
    add rdi, rbx
    dec ebp
    jnz .line
.out:
    ret

; filter_level(rdi = mode info) -> eax. Keeps r8 to r15 and rsi.
filter_level:
    mov ecx, [lf_plane]
    test ecx, ecx
    jnz .chroma
    mov ecx, [lf_pass]
    jmp .index
.chroma:
    inc ecx
.index:                             ; ecx = i
    xor edx, edx
    cmp dword [g_delta_lf_multi], 0
    je .delta
    mov edx, ecx
.delta:
    movsx eax, byte [rdi + MI_DELTALF + rdx]
    add eax, [g_lf_level + rcx * 4]
    call clip63
    cmp dword [g_seg_enabled], 0
    je .deltas
    movzx edx, byte [rdi + MI_SEGID]
    lea edx, [rdx * 8 + rcx + 1]    ; SEG_LVL_ALT_LF_Y_V + i
    cmp byte [g_feature_enabled + rdx], 0
    je .deltas
    movsx edx, word [g_feature_data + rdx * 2]
    add eax, edx
    call clip63
.deltas:
    cmp dword [g_lf_delta_enabled], 0
    je .done
    mov ecx, eax
    shr ecx, 5
    mov edx, [g_lf_ref_deltas]      ; of INTRA_FRAME
    shl edx, cl
    add eax, edx
    call clip63
.done:
    ret

clip63:
    test eax, eax
    jns .high
    xor eax, eax
.high:
    cmp eax, 63
    jle .done
    mov eax, 63
.done:
    ret

; -- one line across an edge ------------------------------------------------

%define P(k)    [lf_px + (6 - (k)) * 4]
%define Q(k)    [lf_px + (7 + (k)) * 4]

; ABSDIFF(a, b): eax = |a - b|
%macro ABSDIFF 2
    mov eax, %1
    sub eax, %2
    cdq
    xor eax, edx
    sub eax, edx
%endmacro

; OVER(a, b, limit): leaves if |a - b| > limit
%macro OVER 4
    ABSDIFF %1, %2
    cmp eax, %3
    jg %4
%endmacro

; filter_line(rdi = q0, rsi = bytes from a sample to the next one across)
; Keeps rbx, rbp, r12 to r15.
filter_line:
    ; load filterLen / 2 samples or so each side
    mov ecx, 2                      ; size 4
    cmp dword [lf_size], 4
    je .load
    mov ecx, 3                      ; chroma
    cmp dword [lf_plane], 0
    jne .load
    mov ecx, 4                      ; size 8
    cmp dword [lf_size], 8
    je .load
    mov ecx, 7
.load:
    xor edx, edx                    ; k
    mov r8, rdi                     ; q
    mov r9, rdi
    sub r9, rsi                     ; p
.sample:
    movzx eax, word [r8]
    mov [lf_px + 28 + rdx * 4], eax
    movzx eax, word [r9]
    mov r10d, 6
    sub r10d, edx
    mov [lf_px + r10 * 4], eax
    add r8, rsi
    sub r9, rsi
    inc edx
    cmp edx, ecx
    jb .sample
    mov r11d, ecx                   ; samples loaded per side

    ; filterMask
    mov ecx, [lf_limit]
    OVER P(1), P(0), ecx, .keep
    OVER Q(1), Q(0), ecx, .keep
    ABSDIFF P(0), Q(0)
    lea r8d, [rax * 2]
    ABSDIFF P(1), Q(1)
    shr eax, 1
    add eax, r8d
    cmp eax, [lf_blimit]
    jg .keep
    cmp r11d, 3
    jb .flatness
    OVER P(2), P(1), ecx, .keep
    OVER Q(2), Q(1), ecx, .keep
    cmp r11d, 4
    jb .flatness
    OVER P(3), P(2), ecx, .keep
    OVER Q(3), Q(2), ecx, .keep
.flatness:
    cmp dword [lf_size], 8
    jl .narrow
    mov ecx, [lf_flat]
    OVER P(1), P(0), ecx, .narrow
    OVER Q(1), Q(0), ecx, .narrow
    OVER P(2), P(0), ecx, .narrow
    OVER Q(2), Q(0), ecx, .narrow
    cmp r11d, 4
    jb .wide_short
    OVER P(3), P(0), ecx, .narrow
    OVER Q(3), Q(0), ecx, .narrow
    cmp dword [lf_size], 16
    jl .wide_short
    OVER P(6), P(0), ecx, .wide_short
    OVER Q(6), Q(0), ecx, .wide_short
    OVER P(5), P(0), ecx, .wide_short
    OVER Q(5), Q(0), ecx, .wide_short
    OVER P(4), P(0), ecx, .wide_short
    OVER Q(4), Q(0), ecx, .wide_short
    mov r8d, 6                      ; n
    mov r9d, 1                      ; n2
    mov r10d, 4                     ; log2Size
    jmp wide_filter
.wide_short:
    mov r10d, 3
    mov r8d, 3
    xor r9d, r9d
    cmp dword [lf_plane], 0
    je wide_filter
    mov r8d, 2
    mov r9d, 1
    jmp wide_filter

.narrow:
    ; hevMask
    xor r8d, r8d
    mov ecx, [lf_thresh]
    ABSDIFF P(1), P(0)
    cmp eax, ecx
    jg .hev
    ABSDIFF Q(1), Q(0)
    cmp eax, ecx
    jle .filter4
.hev:
    mov r8d, 1
.filter4:
    ; the samples are taken as signed around the middle of the range
    mov ecx, [bdshift]
    mov r9d, 0x80
    shl r9d, cl                     ; middle
    mov r10d, r9d
    neg r10d                        ; lowest
    lea r11d, [r9 - 1]              ; highest
    xor eax, eax
    test r8d, r8d
    jz .outer_done
    mov eax, P(1)
    sub eax, Q(1)                   ; (p1 - mid) - (q1 - mid)
    call clamp4
.outer_done:
    mov edx, Q(0)
    sub edx, P(0)
    lea edx, [rdx + rdx * 2]
    add eax, edx
    call clamp4
    mov ecx, eax                    ; filter
    add eax, 4
    call clamp4
    sar eax, 3
    mov edx, eax                    ; filter1
    lea eax, [rcx + 3]
    call clamp4
    sar eax, 3
    mov ecx, eax                    ; filter2
    mov eax, Q(0)
    sub eax, r9d
    sub eax, edx
    call clamp4
    add eax, r9d
    mov [rdi], ax
    mov eax, P(0)
    sub eax, r9d
    add eax, ecx
    call clamp4
    add eax, r9d
    mov rcx, rdi
    sub rcx, rsi
    mov [rcx], ax                   ; p0
    test r8d, r8d
    jnz .keep
    inc edx                         ; Round2(filter1, 1)
    sar edx, 1
    mov eax, Q(1)
    sub eax, r9d
    sub eax, edx
    call clamp4
    add eax, r9d
    mov [rdi + rsi], ax
    mov eax, P(1)
    sub eax, r9d
    add eax, edx
    call clamp4
    add eax, r9d
    mov rcx, rsi
    add rcx, rcx
    mov rdx, rdi
    sub rdx, rcx
    mov [rdx], ax
.keep:
    ret

; clamp4(eax, r10d = lowest, r11d = highest) -> eax
clamp4:
    cmp eax, r10d
    cmovl eax, r10d
    cmp eax, r11d
    cmovg eax, r11d
    ret

; wide_filter(rdi = q0, rsi = step, r8d = n, r9d = n2, r10d = log2Size):
; a low pass over the loaded samples
wide_filter:
    push rbx
    push rbp
    mov eax, r8d
    neg eax
    movsxd rbp, eax                 ; i
.i:
    xor ebx, ebx                    ; t
    mov eax, r8d
    neg eax                         ; j
.j:
    lea ecx, [rbp + rax]            ; p = Clip3(-(n + 1), n, i + j)
    mov edx, r8d
    not edx                         ; -(n + 1)
    cmp ecx, edx
    cmovl ecx, edx
    cmp ecx, r8d
    cmovg ecx, r8d
    movsxd rcx, ecx
    mov edx, [lf_px + 28 + rcx * 4]
    add ebx, edx
    mov ecx, eax
    neg ecx
    cmovs ecx, eax                  ; |j|
    cmp ecx, r9d
    jg .next
    add ebx, edx                    ; a tap of 2
.next:
    inc eax
    cmp eax, r8d
    jle .j
    mov ecx, r10d
    mov eax, 1
    shl eax, cl
    shr eax, 1
    add eax, ebx
    shr eax, cl
    mov rcx, rbp
    imul rcx, rsi
    mov [rdi + rcx], ax
    inc rbp
    movsxd rax, r8d
    cmp rbp, rax
    jl .i
    pop rbp
    pop rbx
    ret

; -- CDEF ----------------------------------------------------------------------

cdef:
    xor ebx, ebx
.copy:
    call plane_bytes
    mov r12, rax
    mov rdi, rax
    call m_alloc
    mov [cdef_planes + rbx * 8], rax
    mov rdi, rax
    mov rsi, [g_plane + rbx * 8]
    mov rcx, r12
    shr rcx, 3
    rep movsq
    inc ebx
    cmp ebx, [g_planes]
    jb .copy

    mov dword [cd_r], 0
.row:
    mov dword [cd_c], 0
.column:
    call cdef_block
    add dword [cd_c], 2
    mov eax, [cd_c]
    cmp eax, [g_mi_cols]
    jb .column
    add dword [cd_r], 2
    mov eax, [cd_r]
    cmp eax, [g_mi_rows]
    jb .row
    ret

; the 8x8 luma block at (cd_r, cd_c) and its chroma
cdef_block:
    mov eax, [cd_r]
    shr eax, 4
    imul eax, [g_cdef_stride]
    mov ecx, [cd_c]
    shr ecx, 4
    add eax, ecx
    add rax, [g_cdef_idx]
    movsx eax, byte [rax]
    test eax, eax
    js .out
    mov [cd_idx], eax
    ; skipped if all four blocks are
    mov eax, [cd_r]
    imul eax, [g_mi_stride]
    add eax, [cd_c]
    imul rax, rax, MI_BYTES
    add rax, [g_mi]
    mov ecx, [g_mi_stride]
    imul rcx, rcx, MI_BYTES
    mov dl, [rax + MI_SKIP]
    and dl, [rax + MI_BYTES + MI_SKIP]
    and dl, [rax + rcx + MI_SKIP]
    and dl, [rax + rcx + MI_BYTES + MI_SKIP]
    jnz .out

    mov eax, [cd_idx]
    mov ecx, [bdshift]
    movzx edx, byte [g_cdef_y_pri + rax]
    shl edx, cl
    mov [cd_pri], edx
    movzx edx, byte [g_cdef_y_sec + rax]
    shl edx, cl
    mov [cd_sec], edx
    movzx edx, byte [g_cdef_uv_pri + rax]
    shl edx, cl
    mov [cd_uvpri], edx
    movzx edx, byte [g_cdef_uv_sec + rax]
    shl edx, cl
    mov [cd_uvsec], edx
    mov eax, [cd_pri]
    or eax, [cd_sec]
    or eax, [cd_uvpri]
    or eax, [cd_uvsec]
    jz .out

    call cdef_direction
    ; luma: the primary strength follows the variance
    mov eax, [cd_pri]
    xor ebp, ebp                    ; dir
    test eax, eax
    jz .dir
    mov ebp, [cd_dir]
.dir:
    mov edx, [cd_var]
    test edx, edx
    jz .no_var
    xor ecx, ecx                    ; varStr
    mov r8d, edx
    shr r8d, 6
    jz .adjust
    bsr ecx, r8d
    mov r8d, 12
    cmp ecx, r8d
    cmova ecx, r8d
.adjust:
    add ecx, 4
    imul eax, ecx
    add eax, 8
    shr eax, 4
    jmp .luma
.no_var:
    xor eax, eax
.luma:
    mov ecx, eax                    ; priStr
    mov edx, [cd_sec]
    mov eax, ecx
    or eax, edx
    jz .chroma
    mov r8d, [g_cdef_damping]
    add r8d, [bdshift]
    xor edi, edi
    call cdef_filter                ; (edi = plane, ecx, edx, r8d, ebp)
.chroma:
    cmp dword [g_planes], 1
    je .out
    mov ecx, [cd_uvpri]
    mov edx, [cd_uvsec]
    mov eax, ecx
    or eax, edx
    jz .out
    xor ebp, ebp
    test ecx, ecx
    jz .uv_dir
    mov eax, [g_sub_x]
    lea eax, [rax * 2]
    add eax, [g_sub_y]
    shl eax, 3
    add eax, [cd_dir]
    movzx ebp, byte [t_Cdef_Uv_Dir + rax]
.uv_dir:
    mov r8d, [g_cdef_damping]
    add r8d, [bdshift]
    dec r8d
    mov edi, 1
    call cdef_filter
    mov ecx, [cd_uvpri]
    mov edx, [cd_uvsec]
    mov r8d, [g_cdef_damping]
    add r8d, [bdshift]
    dec r8d
    mov edi, 2
    call cdef_filter
.out:
    ret

; cdef_direction(): cd_dir and cd_var of the luma block
cdef_direction:
    lea rdi, [cd_partial]
    xor eax, eax
    mov ecx, 8 * 16
    rep stosd
    mov eax, [cd_r]
    shl eax, 2
    mov ecx, [g_stride]
    imul rax, rcx
    mov ecx, [cd_c]
    lea rax, [rax + rcx * 4]
    mov rsi, [g_plane]
    lea rsi, [rsi + rax * 2]        ; the block
    mov r10d, [g_stride]
    add r10, r10
    xor r8d, r8d                    ; i
.i:
    xor r9d, r9d                    ; j
.j:
    movzx eax, word [rsi + r9 * 2]
    mov ecx, [bdshift]
    shr eax, cl
    sub eax, 128                    ; x
%macro PARTIAL 2                    ; which, index in ecx
    add [cd_partial + (%1) * 64 + rcx * 4], eax
%endmacro
    lea ecx, [r8 + r9]
    PARTIAL 0, ecx
    mov ecx, r9d
    shr ecx, 1
    add ecx, r8d
    PARTIAL 1, ecx
    mov ecx, r8d
    PARTIAL 2, ecx
    mov edx, r9d
    shr edx, 1
    mov ecx, r8d
    sub ecx, edx
    add ecx, 3
    PARTIAL 3, ecx
    mov ecx, r8d
    sub ecx, r9d
    add ecx, 7
    PARTIAL 4, ecx
    mov edx, r8d
    shr edx, 1
    mov ecx, r9d
    sub ecx, edx
    add ecx, 3
    PARTIAL 5, ecx
    mov ecx, r9d
    PARTIAL 6, ecx
    mov ecx, r8d
    shr ecx, 1
    add ecx, r9d
    PARTIAL 7, ecx
    inc r9d
    cmp r9d, 8
    jb .j
    add rsi, r10
    inc r8d
    cmp r8d, 8
    jb .i

    lea rdi, [cd_cost]
    xor eax, eax
    mov ecx, 8
    rep stosd
    ; straight: 2 and 6
    xor ecx, ecx
.straight:
    mov eax, [cd_partial + 2 * 64 + rcx * 4]
    imul eax, eax
    add [cd_cost + 8], eax
    mov eax, [cd_partial + 6 * 64 + rcx * 4]
    imul eax, eax
    add [cd_cost + 24], eax
    inc ecx
    cmp ecx, 8
    jb .straight
    movzx eax, word [t_Div_Table + 16]
    imul eax, [cd_cost + 8]
    mov [cd_cost + 8], eax
    movzx eax, word [t_Div_Table + 16]
    imul eax, [cd_cost + 24]
    mov [cd_cost + 24], eax
    ; the diagonals: 0 and 4
%macro DIAGONAL 1
    xor ecx, ecx
%%i:
    mov eax, [cd_partial + %1 * 64 + rcx * 4]
    imul eax, eax
    mov edx, 14
    sub edx, ecx
    mov edx, [cd_partial + %1 * 64 + rdx * 4]
    imul edx, edx
    add eax, edx
    movzx edx, word [t_Div_Table + rcx * 2 + 2]
    imul eax, edx
    add [cd_cost + %1 * 4], eax
    inc ecx
    cmp ecx, 7
    jb %%i
    mov eax, [cd_partial + %1 * 64 + 7 * 4]
    imul eax, eax
    movzx edx, word [t_Div_Table + 16]
    imul eax, edx
    add [cd_cost + %1 * 4], eax
%endmacro
    DIAGONAL 0
    DIAGONAL 4
    ; the rest
    mov r8d, 1                      ; i
.odd:
    mov eax, r8d
    shl eax, 6
    lea rsi, [cd_partial + rax]
    xor r9d, r9d                    ; cost
    xor ecx, ecx
.middle:
    mov eax, [rsi + rcx * 4 + 12]
    imul eax, eax
    add r9d, eax
    inc ecx
    cmp ecx, 5
    jb .middle
    movzx eax, word [t_Div_Table + 16]
    imul r9d, eax
    xor ecx, ecx
.ends:
    mov eax, [rsi + rcx * 4]
    imul eax, eax
    mov edx, 10
    sub edx, ecx
    mov edx, [rsi + rdx * 4]
    imul edx, edx
    add eax, edx
    lea edx, [rcx * 2 + 2]
    movzx edx, word [t_Div_Table + rdx * 2]
    imul eax, edx
    add r9d, eax
    inc ecx
    cmp ecx, 3
    jb .ends
    mov [cd_cost + r8 * 4], r9d
    add r8d, 2
    cmp r8d, 8
    jb .odd

    xor eax, eax                    ; bestCost
    xor edx, edx                    ; yDir
    xor ecx, ecx
.best:
    cmp [cd_cost + rcx * 4], eax
    jle .not
    mov eax, [cd_cost + rcx * 4]
    mov edx, ecx
.not:
    inc ecx
    cmp ecx, 8
    jb .best
    mov [cd_dir], edx
    add edx, 4
    and edx, 7
    sub eax, [cd_cost + rdx * 4]
    sar eax, 10
    mov [cd_var], eax
    ret

; cdef_tap(eax = direction, esi = k) -> rax = the byte offset of the sample
cdef_tap:
    lea ecx, [rax * 4]
    lea ecx, [rcx + rsi * 2]
    movsx eax, byte [t_Cdef_Directions + rcx]
    movsx ecx, byte [t_Cdef_Directions + rcx + 1]
    imul eax, eax, CB_STRIDE / 2
    add eax, ecx
    add eax, eax
    cdqe
    ret

; cdef_filter(edi = plane, ecx = priStr, edx = secStr, r8d = damping,
;             ebp = dir): one block into cdef_planes
cdef_filter:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12d, edi                   ; plane
    mov r13d, ecx                   ; priStr
    mov r14d, edx                   ; secStr

    ; strengths and damping shifts for the vector code
    movd xmm0, r13d
    pshuflw xmm0, xmm0, 0
    punpcklqdq xmm0, xmm0
    movdqu [cd_prithr], xmm0
    movd xmm0, r14d
    pshuflw xmm0, xmm0, 0
    punpcklqdq xmm0, xmm0
    movdqu [cd_secthr], xmm0
    xor eax, eax
    mov [cd_priadj], eax
    mov [cd_priadj + 4], eax
    mov [cd_secadj], eax
    mov [cd_secadj + 4], eax
    test r13d, r13d
    jz .no_pri
    bsr ecx, r13d
    mov eax, r8d
    sub eax, ecx
    mov ecx, 0
    cmovs eax, ecx
    mov [cd_priadj], eax
.no_pri:
    test r14d, r14d
    jz .no_sec
    bsr ecx, r14d
    mov eax, r8d
    sub eax, ecx
    mov ecx, 0
    cmovs eax, ecx
    mov [cd_secadj], eax
.no_sec:

    ; the taps: entries 0-3 primary, 4-11 secondary
    mov ecx, [bdshift]
    mov ebx, r13d
    shr ebx, cl
    and ebx, 1                      ; which set of weights
    xor r15d, r15d                  ; entry of the primaries
    xor esi, esi                    ; k
.taps:
    mov eax, ebp
    call cdef_tap
    mov [cd_off + r15 * 8], rax
    neg rax
    mov [cd_off + r15 * 8 + 8], rax
    movzx eax, byte [t_Cdef_Pri_Taps + rbx * 2 + rsi]
    mov [cd_weight + r15 * 4], eax
    mov [cd_weight + r15 * 4 + 4], eax
    lea edi, [rsi * 4 + 4]          ; entry of the secondaries
    movzx r8d, byte [t_Cdef_Sec_Taps + rbx * 2 + rsi]
    mov r9d, -2
.side:
    lea eax, [rbp + r9]
    and eax, 7
    call cdef_tap
    mov [cd_off + rdi * 8], rax
    neg rax
    mov [cd_off + rdi * 8 + 8], rax
    mov [cd_weight + rdi * 4], r8d
    mov [cd_weight + rdi * 4 + 4], r8d
    add edi, 2
    add r9d, 4
    cmp r9d, 2
    jle .side
    add r15d, 2
    inc esi
    cmp esi, 2
    jb .taps

    ; the block, its border filled where there is no frame
    xor ecx, ecx
    xor edx, edx
    test r12d, r12d
    jz .sub
    mov ecx, [g_sub_x]
    mov edx, [g_sub_y]
.sub:
    mov r8d, 8
    shr r8d, cl                     ; w
    mov eax, [cd_c]
    shl eax, 2
    shr eax, cl
    mov r10d, eax                   ; x0
    mov r9d, 8
    mov ecx, edx
    shr r9d, cl                     ; h
    mov eax, [cd_r]
    shl eax, 2
    shr eax, cl
    mov r11d, eax                   ; y0
    mov r13d, -2                    ; row
.fill_row:
    mov r14d, -2                    ; column
    lea eax, [r13 + 2]
    shl eax, 4                      ; CB_STRIDE / 2 samples a row
    lea rdi, [cdef_buf + rax * 2]
.fill:
    mov eax, CDEF_UNAVAIL
    lea ecx, [r11 + r13]            ; y
    cmp ecx, [g_plane_h + r12 * 4]
    jae .store                      ; also when negative
    lea edx, [r10 + r14]            ; x
    cmp edx, [g_plane_w + r12 * 4]
    jae .store
    mov eax, [g_stride + r12 * 4]
    imul rax, rcx
    add rax, rdx
    mov rsi, [g_plane + r12 * 8]
    movzx eax, word [rsi + rax * 2]
.store:
    lea ecx, [r14 + 2]
    mov [rdi + rcx * 2], ax
    inc r14d
    lea eax, [r8 + 2]
    cmp r14d, eax
    jl .fill
    inc r13d
    lea eax, [r9 + 2]
    cmp r13d, eax
    jl .fill_row

    ; where the result goes
    mov eax, [g_stride + r12 * 4]
    mov edx, eax
    imul rax, r11
    add rax, r10
    mov rdi, [cdef_planes + r12 * 8]
    lea rdi, [rdi + rax * 2]
    add rdx, rdx                    ; bytes in a row
    lea rsi, [cdef_buf + 2 * CB_STRIDE + 4]
    movdqa xmm15, [words_8000]
    movd xmm12, [cd_priadj]
    movd xmm13, [cd_secadj]
    movdqu xmm10, [cd_prithr]
    movdqu xmm11, [cd_secthr]
    xor ebx, ebx                    ; row
.line:
    cmp r8d, 8
    jne .short
    movdqu xmm0, [rsi]              ; x
    jmp .loaded
.short:
    movq xmm0, [rsi]
.loaded:
    pxor xmm1, xmm1                 ; sum
    movdqa xmm2, xmm0               ; max
    movdqa xmm3, xmm0               ; min
    xor ecx, ecx                    ; tap
.tap:
    mov rax, [cd_off + rcx * 8]
    cmp r8d, 8
    jne .tap_short
    movdqu xmm4, [rsi + rax]
    jmp .tap_loaded
.tap_short:
    movq xmm4, [rsi + rax]
.tap_loaded:
    movdqa xmm5, xmm4
    pcmpeqw xmm5, xmm15             ; unavailable: take x, which adds nothing
    movdqa xmm6, xmm5
    pand xmm6, xmm0
    pandn xmm5, xmm4
    por xmm5, xmm6                  ; p
    pmaxsw xmm2, xmm5
    pminsw xmm3, xmm5
    psubw xmm5, xmm0                ; diff
    movdqa xmm6, xmm5
    psraw xmm6, 15                  ; sign
    pxor xmm5, xmm6
    psubw xmm5, xmm6                ; |diff|
    movdqa xmm7, xmm5
    cmp ecx, 4
    jae .secondary
    psrlw xmm7, xmm12
    movdqa xmm8, xmm10
    jmp .constrain
.secondary:
    psrlw xmm7, xmm13
    movdqa xmm8, xmm11
.constrain:
    psubusw xmm8, xmm7              ; max(0, threshold - (|diff| >> adj))
    pminsw xmm8, xmm5
    pxor xmm8, xmm6
    psubw xmm8, xmm6
    movd xmm9, [cd_weight + rcx * 4]
    pshuflw xmm9, xmm9, 0
    punpcklqdq xmm9, xmm9
    pmullw xmm8, xmm9
    paddw xmm1, xmm8
    inc ecx
    cmp ecx, 12
    jb .tap
    ; x + ((8 + sum - (sum < 0)) >> 4), kept within min and max
    movdqa xmm4, xmm1
    psraw xmm4, 15
    paddw xmm1, xmm4
    paddw xmm1, [words_8]
    psraw xmm1, 4
    paddw xmm0, xmm1
    pminsw xmm0, xmm2
    pmaxsw xmm0, xmm3
    cmp r8d, 8
    jne .put_short
    movdqu [rdi], xmm0
    jmp .put
.put_short:
    movq [rdi], xmm0
.put:
    add rdi, rdx
    add rsi, CB_STRIDE
    inc ebx
    cmp ebx, r9d
    jb .line
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; -- superres -------------------------------------------------------------------

; Both pictures are widened to g_upscaled_w, into new planes with a new
; stride.
superres:
    xor ebx, ebx
.plane:
    xor ecx, ecx
    test ebx, ebx
    jz .sub
    mov ecx, [g_sub_x]
.sub:
    mov eax, 1
    shl eax, cl
    dec eax
    add eax, [g_upscaled_w]
    shr eax, cl
    mov [us_w + rbx * 4], eax
    add eax, 128 + 31
    and eax, -32
    mov [us_stride + rbx * 4], eax
    mov eax, [g_plane_h + rbx * 4]
    add eax, 128
    mov edi, [us_stride + rbx * 4]
    imul rdi, rax
    add rdi, rdi
    mov r12, rdi
    call m_alloc
    mov rsi, [cur_planes + rbx * 8]
    mov [cur_planes + rbx * 8], rax
    mov rdi, rax
    call upscale_plane
    mov rax, [g_plane + rbx * 8]
    cmp [cdef_planes + rbx * 8], rax
    jne .filtered
    mov rax, [cur_planes + rbx * 8]
    mov [cdef_planes + rbx * 8], rax
    jmp .next
.filtered:
    mov rdi, r12
    call m_alloc
    mov rsi, [cdef_planes + rbx * 8]
    mov [cdef_planes + rbx * 8], rax
    mov rdi, rax
    call upscale_plane
.next:
    inc ebx
    cmp ebx, [g_planes]
    jb .plane
    xor ebx, ebx
.adopt:
    mov eax, [us_stride + rbx * 4]
    mov [g_stride + rbx * 4], eax
    mov eax, [us_w + rbx * 4]
    mov [g_plane_w + rbx * 4], eax
    inc ebx
    cmp ebx, [g_planes]
    jb .adopt
    ret

; upscale_plane(rsi = from, rdi = to, ebx = plane)
upscale_plane:
    push rbx
    push r12
    push r13
    push r14
    push r15
    xor ecx, ecx
    xor edx, edx
    test ebx, ebx
    jz .sub
    mov ecx, [g_sub_x]
    mov edx, [g_sub_y]
.sub:
    mov eax, 1
    shl eax, cl
    dec eax
    add eax, [g_frame_w]
    shr eax, cl
    mov r8d, eax                    ; downscaled width
    mov ecx, edx
    mov eax, 1
    shl eax, cl
    dec eax
    add eax, [g_frame_h]
    shr eax, cl
    mov r9d, eax                    ; rows
    mov r10d, [us_w + rbx * 4]      ; upscaled width
    ; stepX
    mov eax, r8d
    shl eax, 14
    mov ecx, r10d
    shr ecx, 1
    add eax, ecx
    xor edx, edx
    div r10d
    mov [us_step], eax
    ; initialSubpelX
    mov ecx, r10d
    imul ecx, eax
    mov eax, r8d
    shl eax, 14
    sub ecx, eax                    ; err
    mov eax, ecx
    shr eax, 31
    add ecx, eax
    sar ecx, 1                      ; err / 2, towards zero
    mov eax, r10d
    sub eax, r8d
    shl eax, 13
    neg eax
    mov edx, r10d
    shr edx, 1
    add eax, edx
    cdq
    idiv r10d
    add eax, 128
    sub eax, ecx
    and eax, 16383
    sub eax, 16384
    mov [us_x0], eax
    mov r13d, [g_plane_w + rbx * 4]
    dec r13d                        ; maxX
    mov r14d, [g_stride + rbx * 4]
    mov r15d, [us_stride + rbx * 4]
    add r14, r14
    add r15, r15
.row:
    mov ebp, [us_x0]                ; srcX
    xor ebx, ebx                    ; x
.x:
    mov eax, ebp
    and eax, 16383
    shr eax, 8                      ; the phase
    shl eax, 4
    lea rdx, [t_Upscale_Filter + rax]
    mov eax, ebp
    sar eax, 14
    sub eax, 3                      ; the first of the 8 samples
    xor r8d, r8d                    ; sum
    xor ecx, ecx                    ; k
.tap:
    lea r11d, [rax + rcx]
    test r11d, r11d
    jns .low
    xor r11d, r11d
.low:
    cmp r11d, r13d
    cmovg r11d, r13d
    movzx r11d, word [rsi + r11 * 2]
    movsx r12d, word [rdx + rcx * 2]
    imul r11d, r12d
    add r8d, r11d
    inc ecx
    cmp ecx, 8
    jb .tap
    add r8d, 64
    sar r8d, 7
    jns .not_below
    xor r8d, r8d
.not_below:
    cmp r8d, [pmax]
    cmovg r8d, [pmax]
    mov [rdi + rbx * 2], r8w
    add ebp, [us_step]
    inc ebx
    cmp ebx, r10d
    jb .x
    add rsi, r14
    add rdi, r15
    dec r9d
    jnz .row
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; -- loop restoration ------------------------------------------------------------

; Reads cur_planes (deblocked) and cdef_planes, writes new out_planes. A
; block here is the part of one restoration unit within one 64 line stripe.
restore:
    xor eax, eax
    mov [lr_plane], eax
.plane:
    mov ebx, [lr_plane]
    cmp dword [g_lr_type + rbx * 4], RESTORE_NONE
    je .next_plane
    call plane_bytes
    mov r12, rax
    mov rdi, rax
    call m_alloc
    mov [out_planes + rbx * 8], rax
    mov rdi, rax
    mov rsi, [cdef_planes + rbx * 8]
    mov rcx, r12
    shr rcx, 3
    rep movsq

    xor ecx, ecx
    xor edx, edx
    test ebx, ebx
    jz .sub
    mov ecx, [g_sub_x]
    mov edx, [g_sub_y]
.sub:
    mov eax, 1
    shl eax, cl
    dec eax
    add eax, [g_upscaled_w]
    shr eax, cl
    mov [lr_w], eax
    mov ecx, edx
    mov eax, 1
    shl eax, cl
    dec eax
    add eax, [g_frame_h]
    shr eax, cl
    mov [lr_h], eax

    mov dword [lr_y0], 0
.band:
    mov eax, [lr_y0]
    cmp eax, [lr_h]
    jae .next_plane
    call band_of                    ; r12d = stripe, r13d = unit row
    mov r14d, r12d
    mov r15d, r13d
    mov ebp, [lr_y0]
.grow:
    mov eax, 4
    xor ecx, ecx
    cmp dword [lr_plane], 0
    je .step
    mov ecx, [g_sub_y]
.step:
    shr eax, cl
    add ebp, eax
    cmp ebp, [lr_h]
    jae .grown
    mov eax, ebp
    call band_of
    cmp r12d, r14d
    jne .grown
    cmp r13d, r15d
    je .grow
.grown:
    mov eax, [lr_h]
    cmp ebp, eax
    cmova ebp, eax
    mov eax, ebp
    sub eax, [lr_y0]
    mov [lr_bh], eax
    mov [lr_unit_row], r15d
    ; the stripe's first and last line
    mov eax, r14d
    shl eax, 6
    sub eax, 8
    xor ecx, ecx
    cmp dword [lr_plane], 0
    je .stripe
    mov ecx, [g_sub_y]
.stripe:
    sar eax, cl
    mov [lr_stripe0], eax
    mov edx, 64
    shr edx, cl
    lea eax, [rax + rdx - 1]
    mov [lr_stripe1], eax
    ; across the units
    xor r14d, r14d                  ; unit column
.unit:
    mov ebx, [lr_plane]
    mov eax, r14d
    imul eax, [g_lr_size + rbx * 4]
    cmp eax, [lr_w]
    jae .band_done
    mov [lr_x0], eax
    add eax, [g_lr_size + rbx * 4]
    mov ecx, [g_lr_cols + rbx * 4]
    dec ecx
    cmp r14d, ecx
    jb .width
    mov eax, [lr_w]
.width:
    cmp eax, [lr_w]
    cmova eax, [lr_w]
    sub eax, [lr_x0]
    mov [lr_bw], eax
    cmp eax, LR_STRIDE - 8
    ja m_fail
    mov eax, [lr_unit_row]
    imul eax, [g_lr_cols + rbx * 4]
    add eax, r14d
    imul rax, rax, LRU_BYTES
    add rax, [g_lr_units + rbx * 8]
    mov [lr_unit], rax
    cmp byte [rax + LRU_TYPE], RESTORE_NONE
    je .next_unit
    call lr_fetch
    mov rax, [lr_unit]
    cmp byte [rax + LRU_TYPE], RESTORE_WIENER
    jne .sgr
    call wiener
    jmp .next_unit
.sgr:
    call sgrproj
.next_unit:
    inc r14d
    mov ebx, [lr_plane]
    cmp r14d, [g_lr_cols + rbx * 4]
    jb .unit
.band_done:
    mov eax, [lr_bh]
    add [lr_y0], eax
    jmp .band
.next_plane:
    inc dword [lr_plane]
    mov eax, [lr_plane]
    cmp eax, [g_planes]
    jb .plane
    ret

; band_of(eax = line of the plane) -> r12d = its stripe, r13d = its unit row
band_of:
    xor ecx, ecx
    cmp dword [lr_plane], 0
    je .row
    mov ecx, [g_sub_y]
.row:
    shl eax, cl
    shr eax, 2                      ; the luma block row
    lea eax, [rax * 4 + 8]
    mov r12d, eax
    shr r12d, 6
    shr eax, cl
    xor edx, edx
    mov r8d, [lr_plane]
    div dword [g_lr_size + r8 * 4]
    mov r13d, [g_lr_rows + r8 * 4]
    dec r13d
    cmp eax, r13d
    cmovb r13d, eax
    ret

; lr_fetch(): the block with three samples around it, into lr_src. Lines
; outside the stripe come from before CDEF, and only two of them exist.
lr_fetch:
    push rbx
    push r12
    push r13
    mov ebx, [lr_plane]
    xor r12d, r12d                  ; row
.row:
    mov eax, [lr_y0]
    add eax, r12d
    sub eax, 3
    jns .low
    xor eax, eax
.low:
    mov ecx, [lr_h]
    dec ecx
    cmp eax, ecx
    cmovg eax, ecx
    mov rsi, [cur_planes + rbx * 8]
    mov ecx, [lr_stripe0]
    cmp eax, ecx
    jge .below
    sub ecx, 2
    cmp eax, ecx
    cmovl eax, ecx
    jmp .line
.below:
    mov ecx, [lr_stripe1]
    cmp eax, ecx
    jle .inside
    add ecx, 2
    cmp eax, ecx
    cmovg eax, ecx
    jmp .line
.inside:
    mov rsi, [cdef_planes + rbx * 8]
.line:
    mov ecx, [g_stride + rbx * 4]
    movsxd rax, eax
    imul rax, rcx
    lea rsi, [rsi + rax * 2]
    imul edi, r12d, LR_STRIDE * 2
    lea rdi, [lr_src + rdi]
    mov r8d, [lr_x0]
    sub r8d, 3                      ; x
    mov r9d, [lr_w]
    dec r9d
    mov r10d, [lr_bw]
    add r10d, 6
    xor ecx, ecx
.sample:
    lea eax, [r8 + rcx]
    test eax, eax
    jns .left
    xor eax, eax
.left:
    cmp eax, r9d
    cmovg eax, r9d
    movzx eax, word [rsi + rax * 2]
    mov [rdi + rcx * 2], ax
    inc ecx
    cmp ecx, r10d
    jb .sample
    inc r12d
    mov eax, [lr_bh]
    add eax, 6
    cmp r12d, eax
    jb .row
    pop r13
    pop r12
    pop rbx
    ret

; out_block(rax = sample offset of the block's first line) -> rdi = where it
; goes, rdx = bytes in a row
out_block:
    mov ebx, [lr_plane]
    mov eax, [g_stride + rbx * 4]
    mov edx, eax
    mov ecx, [lr_y0]
    imul rax, rcx
    mov ecx, [lr_x0]
    add rax, rcx
    mov rdi, [out_planes + rbx * 8]
    lea rdi, [rdi + rax * 2]
    add rdx, rdx
    ret

; wiener_taps(rsi = three coefficients, rdi = seven dwords)
wiener_taps:
    mov edx, 128
    xor ecx, ecx
.tap:
    movsx eax, word [rsi + rcx * 2]
    mov [rdi + rcx * 4], eax
    mov r8d, 6
    sub r8d, ecx
    mov [rdi + r8 * 4], eax
    sub edx, eax
    sub edx, eax
    inc ecx
    cmp ecx, 3
    jb .tap
    mov [rdi + 12], edx
    ret

wiener:
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    mov rax, [lr_unit]
    lea rsi, [rax + LRU_WIENER]
    lea rdi, [lr_vf]
    call wiener_taps
    mov rax, [lr_unit]
    lea rsi, [rax + LRU_WIENER + 6]
    lea rdi, [lr_hf]
    call wiener_taps

    ; r10d = InterRound0, r11d = InterRound1
    mov r10d, 3
    mov r11d, 11
    cmp dword [g_bitdepth], 12
    jne .rounding
    mov r10d, 5
    mov r11d, 9
.rounding:
    mov ecx, [g_bitdepth]
    add ecx, 6
    sub ecx, r10d
    mov r8d, 1
    shl r8d, cl                     ; offset
    mov ecx, [g_bitdepth]
    add ecx, 8
    sub ecx, r10d
    mov r9d, 1
    shl r9d, cl
    dec r9d
    sub r9d, r8d                    ; limit - offset
    neg r8d                         ; -offset

    ; across
    mov r12d, [lr_bh]
    add r12d, 6                     ; rows
    lea rsi, [lr_src]
    lea rdi, [lr_inter]
    mov r13d, [lr_bw]
.h_row:
    xor r14d, r14d                  ; column
.h_column:
    xor edx, edx
%assign t 0
%rep 7
    movzx eax, word [rsi + r14 * 2 + t * 2]
    imul eax, [lr_hf + t * 4]
    add edx, eax
%assign t t + 1
%endrep
    mov ecx, r10d
    mov eax, 1
    shl eax, cl
    shr eax, 1
    add eax, edx
    sar eax, cl
    cmp eax, r8d
    cmovl eax, r8d
    cmp eax, r9d
    cmovg eax, r9d
    mov [rdi + r14 * 4], eax
    inc r14d
    cmp r14d, r13d
    jb .h_column
    add rsi, LR_STRIDE * 2
    add rdi, LR_STRIDE * 4
    dec r12d
    jnz .h_row

    ; down
    call out_block
    lea rsi, [lr_inter]
    mov r12d, [lr_bh]
.v_row:
    xor r14d, r14d
.v_column:
    xor ebp, ebp
%assign t 0
%rep 7
    mov eax, [rsi + r14 * 4 + t * LR_STRIDE * 4]
    imul eax, [lr_vf + t * 4]
    add ebp, eax
%assign t t + 1
%endrep
    mov ecx, r11d
    mov eax, 1
    shl eax, cl
    shr eax, 1
    add eax, ebp
    sar eax, cl
    jns .not_below
    xor eax, eax
.not_below:
    cmp eax, [pmax]
    cmovg eax, [pmax]
    mov [rdi + r14 * 2], ax
    inc r14d
    cmp r14d, r13d
    jb .v_column
    add rsi, LR_STRIDE * 4
    add rdi, rdx
    dec r12d
    jnz .v_row
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

; the running totals of the samples and of their squares: entry (y, x) is
; the total above and left of sample (y, x)
integrals:
    mov r8d, [lr_bw]
    add r8d, 6                      ; columns
    mov r9d, [lr_bh]
    add r9d, 6                      ; rows
    xor eax, eax
    lea rdi, [lr_sum]
    lea ecx, [r8 + 1]
    rep stosd
    lea rdi, [lr_sqs]
    lea ecx, [r8 + 1]
    rep stosd
    lea rsi, [lr_src]
    lea rdi, [lr_sum + (LR_STRIDE + 1) * 4]
    lea rbx, [lr_sqs + (LR_STRIDE + 1) * 4]
.row:
    mov dword [rdi], 0
    mov dword [rbx], 0
    xor ecx, ecx                    ; column
    xor edx, edx                    ; this row's total
    xor r10d, r10d                  ; and of squares
.column:
    movzx eax, word [rsi + rcx * 2]
    add edx, eax
    imul eax, eax
    add r10d, eax
    mov eax, [rdi + rcx * 4 + 4 - (LR_STRIDE + 1) * 4]
    add eax, edx
    mov [rdi + rcx * 4 + 4], eax
    mov eax, [rbx + rcx * 4 + 4 - (LR_STRIDE + 1) * 4]
    add eax, r10d                   ; modulo 2^32: only differences count
    mov [rbx + rcx * 4 + 4], eax
    inc ecx
    cmp ecx, r8d
    jb .column
    add rsi, LR_STRIDE * 2
    add rdi, (LR_STRIDE + 1) * 4
    add rbx, (LR_STRIDE + 1) * 4
    dec r9d
    jnz .row
    ret

; box_filter(edi = pass, rsi = where flt goes), if its radius is not 0
box_filter:
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    sub rsp, 24
    mov [rsp], edi                  ; pass
    mov [rsp + 8], rsi
    mov rax, [lr_unit]
    movzx eax, byte [rax + LRU_SGRSET]
    lea eax, [rax * 4]
    lea eax, [rax + rdi * 2]
    movzx ecx, word [t_Sgr_Params + rax * 2]    ; r
    movzx esi, word [t_Sgr_Params + rax * 2 + 2] ; eps
    test ecx, ecx
    jz .out
    mov [lr_r], ecx
    lea eax, [rcx * 2 + 1]
    imul eax, eax
    mov [lr_n], eax                 ; n
    mov ecx, eax
    imul eax, eax
    imul eax, esi                   ; n2e
    mov esi, eax
    shr eax, 1
    add eax, 1 << 20
    xor edx, edx
    div esi
    mov [lr_s], eax
    mov eax, ecx
    shr eax, 1
    add eax, 4096
    xor edx, edx
    div ecx
    mov [lr_recip], eax

    ; A and B, with one extra sample around the block; entry (i + 1, j + 1)
    mov r12d, -1                    ; i
.ab_row:
    ; the corners of the window of column -1
    mov eax, r12d
    add eax, 3
    mov ecx, eax
    sub eax, [lr_r]                 ; top
    add ecx, [lr_r]
    inc ecx                         ; bottom
    imul eax, eax, (LR_STRIDE + 1)
    imul ecx, ecx, (LR_STRIDE + 1)
    mov edx, 2                      ; column of the source: j + 3
    sub edx, [lr_r]                 ; left
    add eax, edx
    add ecx, edx
    mov r14d, eax                   ; top left
    mov r15d, ecx                   ; bottom left
    lea eax, [r12 + 1]
    imul eax, eax, LR_STRIDE
    mov r13d, eax                   ; where A and B go
    mov ebp, [lr_bw]
    add ebp, 2                      ; columns
    mov ebx, [lr_r]
    lea ebx, [rbx * 2 + 1]          ; window width
.ab:
    mov eax, r15d
    add eax, ebx
    mov ecx, r14d
    add ecx, ebx
    mov esi, [lr_sum + rax * 4]
    sub esi, [lr_sum + rcx * 4]
    sub esi, [lr_sum + r15 * 4]
    add esi, [lr_sum + r14 * 4]     ; b
    mov edi, [lr_sqs + rax * 4]
    sub edi, [lr_sqs + rcx * 4]
    sub edi, [lr_sqs + r15 * 4]
    add edi, [lr_sqs + r14 * 4]     ; a
    mov ecx, [bdshift]
    mov r8d, 1
    shl r8d, cl
    shr r8d, 1
    add r8d, esi
    shr r8d, cl                     ; d
    add ecx, ecx
    mov eax, 1
    shl eax, cl
    shr eax, 1
    add eax, edi
    shr eax, cl                     ; a, rounded
    imul eax, [lr_n]
    imul r8d, r8d
    sub eax, r8d                    ; p
    jns .positive
    xor eax, eax
.positive:
    mov edx, [lr_s]
    imul rax, rdx
    add rax, 1 << 19
    shr rax, 20                     ; z
    cmp rax, 255
    jae .z_high
    test eax, eax
    jz .z_zero
    mov ecx, eax
    mov r8d, eax
    shr r8d, 1
    shl eax, 8
    add eax, r8d
    inc ecx
    xor edx, edx
    div ecx
    jmp .a2
.z_high:
    mov eax, 256
    jmp .a2
.z_zero:
    mov eax, 1
.a2:
    mov [lr_a + r13 * 4], eax
    mov ecx, 256
    sub ecx, eax
    imul rcx, rsi
    mov eax, [lr_recip]
    imul rax, rcx
    add rax, 1 << 11
    shr rax, 12
    mov [lr_b + r13 * 4], eax
    inc r14d
    inc r15d
    inc r13d
    dec ebp
    jnz .ab
    mov eax, 1
    cmp dword [rsp], 0
    jne .ab_step
    inc eax                         ; the first pass uses the odd rows only
.ab_step:
    add r12d, eax
    cmp r12d, [lr_bh]
    jle .ab_row

    ; F
    mov rdi, [rsp + 8]
    lea rsi, [lr_src + 3 * LR_STRIDE * 2 + 6]
    xor r12d, r12d                  ; i
    mov ebp, LR_STRIDE + 1          ; entry of (0, 0)
.f_row:
    xor ecx, ecx                    ; j
.f:
    lea eax, [rbp + rcx]
%define UP(x)   [x + rax * 4 - LR_STRIDE * 4]
%define MID(x)  [x + rax * 4]
%define DOWN(x) [x + rax * 4 + LR_STRIDE * 4]
    cmp dword [rsp], 0
    jne .three
    test r12d, 1
    jnz .odd
    ; the rows above and below, weighted 5 6 5
%macro EVEN 2                       ; array, result
    mov %2, UP(%1)
    add %2, DOWN(%1)
    imul %2, %2, 6
    mov edx, UP(%1 - 4)
    add edx, UP(%1 + 4)
    add edx, DOWN(%1 - 4)
    add edx, DOWN(%1 + 4)
    lea edx, [rdx + rdx * 4]
    add %2, edx
%endmacro
    EVEN lr_a, r8d
    EVEN lr_b, r9d
    mov r10d, 5
    jmp .apply
.odd:
%macro ODD 2
    mov %2, MID(%1)
    imul %2, %2, 6
    mov edx, MID(%1 - 4)
    add edx, MID(%1 + 4)
    lea edx, [rdx + rdx * 4]
    add %2, edx
%endmacro
    ODD lr_a, r8d
    ODD lr_b, r9d
    mov r10d, 4
    jmp .apply
.three:
%macro SQUARE 2                     ; 4 on the cross, 3 on the corners
    mov %2, MID(%1)
    add %2, MID(%1 - 4)
    add %2, MID(%1 + 4)
    add %2, UP(%1)
    add %2, DOWN(%1)
    shl %2, 2
    mov edx, UP(%1 - 4)
    add edx, UP(%1 + 4)
    add edx, DOWN(%1 - 4)
    add edx, DOWN(%1 + 4)
    lea edx, [rdx + rdx * 2]
    add %2, edx
%endmacro
    SQUARE lr_a, r8d
    SQUARE lr_b, r9d
    mov r10d, 5
.apply:
    movzx eax, word [rsi + rcx * 2]
    imul eax, r8d
    add eax, r9d                    ; v
    ; Round2(v, SGR_BITS + shift - RST_BITS)
    xchg ecx, r10d
    add ecx, 4
    mov edx, 1
    shl edx, cl
    shr edx, 1
    add eax, edx
    shr eax, cl
    xchg ecx, r10d
    mov [rdi + rcx * 4], eax
    inc ecx
    cmp ecx, [lr_bw]
    jb .f
    add rsi, LR_STRIDE * 2
    add rdi, LR_STRIDE * 4
    add ebp, LR_STRIDE
    inc r12d
    cmp r12d, [lr_bh]
    jb .f_row
.out:
    add rsp, 24
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

sgrproj:
    push rbx
    push r12
    push r13
    push r14
    push r15
    call integrals
    xor edi, edi
    lea rsi, [lr_flt0]
    call box_filter
    mov edi, 1
    lea rsi, [lr_flt1]
    call box_filter

    mov rax, [lr_unit]
    movsx r8d, word [rax + LRU_XQD]         ; w0
    movsx r9d, word [rax + LRU_XQD + 2]     ; w1
    mov r10d, 128
    sub r10d, r8d
    sub r10d, r9d                           ; w2
    movzx eax, byte [rax + LRU_SGRSET]
    movzx r11d, word [t_Sgr_Params + rax * 8]       ; r0
    movzx r15d, word [t_Sgr_Params + rax * 8 + 4]   ; r1
    call out_block
    lea rsi, [lr_src + 3 * LR_STRIDE * 2 + 6]
    xor r12d, r12d                  ; line of lr_flt
    mov r13d, [lr_bh]
.row:
    xor ecx, ecx
.column:
    movzx eax, word [rsi + rcx * 2]
    shl eax, 4                      ; u
    mov r14d, r9d
    imul r14d, eax                  ; v
    lea ebx, [r12 + rcx]
    mov ebp, eax
    test r11d, r11d
    jz .u0
    mov ebp, [lr_flt0 + rbx * 4]
.u0:
    imul ebp, r8d
    add r14d, ebp
    test r15d, r15d
    jz .u1
    mov eax, [lr_flt1 + rbx * 4]
.u1:
    imul eax, r10d
    add eax, r14d
    add eax, 1 << 10
    sar eax, 11
    jns .not_below
    xor eax, eax
.not_below:
    cmp eax, [pmax]
    cmovg eax, [pmax]
    mov [rdi + rcx * 2], ax
    inc ecx
    cmp ecx, [lr_bw]
    jb .column
    add rsi, LR_STRIDE * 2
    add rdi, rdx
    add r12d, LR_STRIDE
    dec r13d
    jnz .row
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
