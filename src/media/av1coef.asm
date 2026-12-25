; AV1's residual syntax (specification 5.11.34 to 5.11.40 and the contexts of
; section 8.3): the transform blocks of a block, their types and coefficients.
; Prediction and reconstruction happen block by block, as the syntax asks.

%include "macros.inc"
%include "media.inc"
%include "av1.inc"

%define TX_16X32        9
%define TX_32X16        10
%define TX_16X64        17
%define TX_64X16        18

%define TX_CLASS_2D     0
%define TX_CLASS_HORIZ  1
%define TX_CLASS_VERT   2

extern m_fail
extern av1_symbol, av1_bool
extern av1_predict, av1_reconstruct
extern t_Tx_Width, t_Tx_Height, t_Tx_Width_Log2, t_Tx_Height_Log2
extern t_Tx_Size_Sqr, t_Tx_Size_Sqr_Up, t_Adjusted_Tx_Size, t_Max_Tx_Size_Rect
extern t_Num_4x4_Blocks_Wide, t_Num_4x4_Blocks_High, t_Subsampled_Size
extern t_Coeff_Base_Ctx_Offset, t_Mag_Ref_Offset_With_Tx_Class, t_Sig_Ref_Diff_Offset
extern t_Tx_Type_In_Set_Intra, t_Tx_Type_In_Set_Inter, t_Mode_To_Txfm
extern t_Tx_Type_Intra_Inv_Set1, t_Tx_Type_Intra_Inv_Set2
extern t_Tx_Type_Inter_Inv_Set1, t_Tx_Type_Inter_Inv_Set2, t_Tx_Type_Inter_Inv_Set3
extern t_Filter_Intra_Mode_To_Intra_Dir
extern t_Default_Scan_4x4, t_Default_Scan_4x8, t_Default_Scan_8x4, t_Default_Scan_8x8
extern t_Default_Scan_8x16, t_Default_Scan_16x8, t_Default_Scan_16x16, t_Default_Scan_16x32
extern t_Default_Scan_32x16, t_Default_Scan_4x16, t_Default_Scan_16x4, t_Default_Scan_8x32
extern t_Default_Scan_32x8, t_Default_Scan_32x32
extern t_Mrow_Scan_4x4, t_Mrow_Scan_4x8, t_Mrow_Scan_8x4, t_Mrow_Scan_8x8, t_Mrow_Scan_8x16
extern t_Mrow_Scan_16x8, t_Mrow_Scan_16x16, t_Mrow_Scan_4x16, t_Mrow_Scan_16x4
extern t_Mcol_Scan_4x4, t_Mcol_Scan_4x8, t_Mcol_Scan_8x4, t_Mcol_Scan_8x8, t_Mcol_Scan_8x16
extern t_Mcol_Scan_16x8, t_Mcol_Scan_16x16, t_Mcol_Scan_4x16, t_Mcol_Scan_16x4

section .data.rel.ro progbits alloc noexec write align=8
; the scans of each transform size (the sizes of 64 use the 32 point ones)
default_scans:
    dq t_Default_Scan_4x4, t_Default_Scan_8x8, t_Default_Scan_16x16, t_Default_Scan_32x32
    dq t_Default_Scan_32x32, t_Default_Scan_4x8, t_Default_Scan_8x4, t_Default_Scan_8x16
    dq t_Default_Scan_16x8, t_Default_Scan_16x32, t_Default_Scan_32x16, t_Default_Scan_32x32
    dq t_Default_Scan_32x32, t_Default_Scan_4x16, t_Default_Scan_16x4, t_Default_Scan_8x32
    dq t_Default_Scan_32x8, t_Default_Scan_16x32, t_Default_Scan_32x16
mrow_scans:
    dq t_Mrow_Scan_4x4, t_Mrow_Scan_8x8, t_Mrow_Scan_16x16, 0, 0, t_Mrow_Scan_4x8
    dq t_Mrow_Scan_8x4, t_Mrow_Scan_8x16, t_Mrow_Scan_16x8, 0, 0, 0, 0
    dq t_Mrow_Scan_4x16, t_Mrow_Scan_16x4, 0, 0, 0, 0
mcol_scans:
    dq t_Mcol_Scan_4x4, t_Mcol_Scan_8x8, t_Mcol_Scan_16x16, 0, 0, t_Mcol_Scan_4x8
    dq t_Mcol_Scan_8x4, t_Mcol_Scan_8x16, t_Mcol_Scan_16x8, 0, 0, 0, 0
    dq t_Mcol_Scan_4x16, t_Mcol_Scan_16x4, 0, 0, 0, 0

section .rodata
; by transform type (DCT_DCT .. H_FLIPADST)
tx_class:       db 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2, 1, 2, 1, 2, 1

section .bss
co_plane:       resd 1
co_txsz:        resd 1
co_x4:          resd 1
co_y4:          resd 1
co_w4:          resd 1
co_h4:          resd 1
co_ctx_size:    resd 1              ; txSzCtx
co_ptype:       resd 1
co_eob:         resd 1
co_class:       resd 1
co_bwl:         resd 1
co_width:       resd 1              ; of the coefficient block, at most 32
co_height:      resd 1
co_area:        resd 1
co_cul:         resd 1
co_dc_cat:      resd 1
co_br_cdf:      resd 1
co_base_cdf:    resd 1
co_offsets:     resq 1              ; Coeff_Base_Ctx_Offset of this size

section .text

; av1_get_qindex(edi = 1 to ignore the block's delta) -> eax, for g_segment_id
FUNC av1_get_qindex
    cmp dword [g_seg_enabled], 0
    je .plain
    mov eax, [g_segment_id]
    cmp byte [g_feature_enabled + rax * 8], 0
    je .plain
    lea ecx, [rax * 8]
    movsx ecx, word [g_feature_data + rcx * 2]
    mov eax, [g_base_q_idx]
    test edi, edi
    jnz .add
    cmp dword [g_delta_q_present], 0
    je .add
    mov eax, [g_current_q]
.add:
    add eax, ecx
    xor ecx, ecx
    test eax, eax
    cmovs eax, ecx
    mov ecx, 255
    cmp eax, ecx
    cmovg eax, ecx
    ret
.plain:
    mov eax, [g_base_q_idx]
    test edi, edi
    jnz .done
    cmp dword [g_delta_q_present], 0
    je .done
    mov eax, [g_current_q]
.done:
    ret

; residual_size(eax = block size, edi = plane) -> eax. Changes ecx.
residual_size:
    test edi, edi
    jz .done
    mov ecx, [g_sub_x]
    lea eax, [rax * 2 + rcx]
    mov ecx, [g_sub_y]
    lea eax, [rax * 2 + rcx]
    movzx eax, byte [t_Subsampled_Size + rax]
.done:
    ret

; get_tx_size(edi = plane) -> eax. Changes ecx.
get_tx_size:
    mov eax, [g_tx_size]
    test edi, edi
    jz .done
    mov eax, [g_mi_size]
    call residual_size
    movzx eax, byte [t_Max_Tx_Size_Rect + rax]
    cmp byte [t_Tx_Width + rax], 64
    je .big
    cmp byte [t_Tx_Height + rax], 64
    jne .done
.big:
    cmp byte [t_Tx_Width + rax], 16
    jne .not_narrow
    mov eax, TX_16X32
    ret
.not_narrow:
    cmp byte [t_Tx_Height + rax], 16
    jne .square
    mov eax, TX_32X16
    ret
.square:
    mov eax, TX_32X32
.done:
    ret

; -- the block's transform blocks ------------------------------------------------

; av1_residual(): all of the current block
FUNC av1_residual
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    sub rsp, 56
    ; [0] chunks across, [4] down, [8] chunk x, [12] chunk y, [16] chunk size
    ; [20] plane, [24] txSz, [28] blocks across, [32] down (4x4 units)
    ; [36] base x, [40] base y
    mov eax, [g_bw4]
    shr eax, 4
    mov ecx, 1
    cmp eax, ecx
    cmovb eax, ecx
    mov [rsp], eax
    mov edx, [g_bh4]
    shr edx, 4
    cmp edx, ecx
    cmovb edx, ecx
    mov [rsp + 4], edx
    imul eax, edx
    mov ecx, [g_mi_size]
    cmp eax, 1
    jbe .size
    mov ecx, BLOCK_64X64
.size:
    mov [rsp + 16], ecx
    mov dword [rsp + 12], 0
.chunk_y:
    mov dword [rsp + 8], 0
.chunk_x:
    mov dword [rsp + 20], 0
.plane:
    mov edi, [rsp + 20]
    xor eax, eax
    cmp dword [g_is_lossless], 0
    jne .tx
    call get_tx_size
.tx:
    mov [rsp + 24], eax
    movzx r14d, byte [t_Tx_Width + rax]
    shr r14d, 2                     ; stepX
    movzx r15d, byte [t_Tx_Height + rax]
    shr r15d, 2
    mov eax, [rsp + 16]
    mov edi, [rsp + 20]
    call residual_size
    movzx ecx, byte [t_Num_4x4_Blocks_Wide + rax]
    mov [rsp + 28], ecx
    movzx ecx, byte [t_Num_4x4_Blocks_High + rax]
    mov [rsp + 32], ecx
    cmp dword [g_use_intrabc], 0
    je .blocks
    cmp dword [g_is_lossless], 0
    jne .blocks
    cmp dword [rsp + 20], 0
    jne .blocks
    mov edi, [rsp + 8]
    shl edi, 4
    add edi, [g_mi_col]
    shl edi, 2
    mov esi, [rsp + 12]
    shl esi, 4
    add esi, [g_mi_row]
    shl esi, 2
    mov edx, [rsp + 28]
    shl edx, 2
    mov ecx, [rsp + 32]
    shl ecx, 2
    call transform_tree
    jmp .plane_next
.blocks:
    xor ecx, ecx
    xor edx, edx
    cmp dword [rsp + 20], 0
    je .base
    mov ecx, [g_sub_x]
    mov edx, [g_sub_y]
.base:
    mov eax, [g_mi_col]
    shr eax, cl
    shl eax, 2
    mov [rsp + 36], eax
    ; this chunk's offset within the block, in 4x4 units of the plane
    mov ebp, [rsp + 8]
    shl ebp, 4
    shr ebp, cl
    mov ecx, edx
    mov eax, [g_mi_row]
    shr eax, cl
    shl eax, 2
    mov [rsp + 40], eax
    mov eax, [rsp + 12]
    shl eax, 4
    shr eax, cl
    mov [rsp + 44], eax
    xor r13d, r13d                  ; y
.y:
    cmp r13d, [rsp + 32]
    jae .plane_next
    xor r12d, r12d                  ; x
.x:
    cmp r12d, [rsp + 28]
    jae .y_next
    mov edi, [rsp + 20]
    mov esi, [rsp + 36]
    mov edx, [rsp + 40]
    mov ecx, [rsp + 24]
    lea r8d, [r12 + rbp]
    mov r9d, r13d
    add r9d, [rsp + 44]
    call transform_block
    add r12d, r14d
    jmp .x
.y_next:
    add r13d, r15d
    jmp .y
.plane_next:
    inc dword [rsp + 20]
    cmp dword [g_has_chroma], 0
    je .chunk_next
    cmp dword [rsp + 20], 3
    jb .plane
.chunk_next:
    inc dword [rsp + 8]
    mov eax, [rsp + 8]
    cmp eax, [rsp]
    jb .chunk_x
    inc dword [rsp + 12]
    mov eax, [rsp + 12]
    cmp eax, [rsp + 4]
    jb .chunk_y
    add rsp, 56
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

; transform_tree(edi = x, esi = y, edx = width, ecx = height), luma
transform_tree:
    mov eax, [g_mi_cols]
    shl eax, 2
    cmp edi, eax
    jge .none
    mov eax, [g_mi_rows]
    shl eax, 2
    cmp esi, eax
    jge .none
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12d, edi
    mov r13d, esi
    mov r14d, edx
    mov r15d, ecx
    mov eax, esi
    shr eax, 2
    imul eax, [g_mi_stride]
    mov ecx, edi
    shr ecx, 2
    add eax, ecx
    imul rax, rax, MI_BYTES
    add rax, [g_mi]
    movzx eax, byte [rax + MI_INTERTX]
    movzx ecx, byte [t_Tx_Width + rax]
    cmp r14d, ecx
    ja .split
    movzx ecx, byte [t_Tx_Height + rax]
    cmp r15d, ecx
    ja .split
    xor ecx, ecx                    ; find_tx_size
.find:
    movzx eax, byte [t_Tx_Width + rcx]
    cmp eax, r14d
    jne .find_next
    movzx eax, byte [t_Tx_Height + rcx]
    cmp eax, r15d
    je .found
.find_next:
    inc ecx
    cmp ecx, 19
    jb .find
    jmp m_fail
.found:
    xor edi, edi
    mov esi, r12d
    mov edx, r13d
    xor r8d, r8d
    xor r9d, r9d
    call transform_block
    jmp .out
.split:
    cmp r14d, r15d
    jbe .not_wide
    shr r14d, 1
    mov edi, r12d
    mov esi, r13d
    mov edx, r14d
    mov ecx, r15d
    call transform_tree
    lea edi, [r12 + r14]
    mov esi, r13d
    mov edx, r14d
    mov ecx, r15d
    call transform_tree
    jmp .out
.not_wide:
    jae .quarters
    shr r15d, 1
    mov edi, r12d
    mov esi, r13d
    mov edx, r14d
    mov ecx, r15d
    call transform_tree
    mov edi, r12d
    lea esi, [r13 + r15]
    mov edx, r14d
    mov ecx, r15d
    call transform_tree
    jmp .out
.quarters:
    shr r14d, 1
    shr r15d, 1
    xor ebx, ebx
.quarter:
    mov edi, r12d
    test ebx, 1
    jz .left
    add edi, r14d
.left:
    mov esi, r13d
    test ebx, 2
    jz .top
    add esi, r15d
.top:
    mov edx, r14d
    mov ecx, r15d
    call transform_tree
    inc ebx
    cmp ebx, 4
    jb .quarter
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
.none:
    ret

; transform_block(edi = plane, esi = base x, edx = base y, ecx = txSz,
;                 r8d = x, r9d = y in 4x4 units from the base)
transform_block:
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    sub rsp, 40
    ; [0] column, [4] row of the block within the plane's grid
    ; [8] x | y << 16, [12] stepX, [16] stepY, [20] BlockDecoded position
    mov r12d, edi                   ; plane
    lea r13d, [rsi + r8 * 4]        ; startX
    lea r14d, [rdx + r9 * 4]        ; startY
    mov r15d, ecx                   ; txSz
    mov eax, r9d
    shl eax, 16
    or eax, r8d
    mov [rsp + 8], eax
    xor ebx, ebx                    ; subX
    xor ebp, ebp                    ; subY
    test edi, edi
    jz .sub
    mov ebx, [g_sub_x]
    mov ebp, [g_sub_y]
.sub:
    ; off the frame?
    mov eax, [g_mi_cols]
    shl eax, 2
    mov ecx, ebx
    shr eax, cl
    cmp r13d, eax
    jge .out
    mov eax, [g_mi_rows]
    shl eax, 2
    mov ecx, ebp
    shr eax, cl
    cmp r14d, eax
    jge .out
    movzx eax, byte [t_Tx_Width + r15]
    shr eax, 2
    mov [rsp + 12], eax
    movzx eax, byte [t_Tx_Height + r15]
    shr eax, 2
    mov [rsp + 16], eax
    ; where the block is: in the frame's grid, then within the superblock
    mov esi, 15
    cmp dword [g_sb128], 0
    je .mask
    mov esi, 31
.mask:
    mov eax, r13d
    mov ecx, ebx
    shl eax, cl
    shr eax, 2                      ; col
    mov edx, eax
    shr eax, cl
    mov [rsp], eax
    and edx, esi
    shr edx, cl                     ; sub-block column of the plane
    mov eax, r14d
    mov ecx, ebp
    shl eax, cl
    shr eax, 2                      ; row
    mov edi, eax
    shr eax, cl
    mov [rsp + 4], eax
    and edi, esi
    shr edi, cl                     ; sub-block row of the plane
    imul eax, r12d, 35 * 35
    imul edi, edi, 35
    add eax, edi
    add eax, edx
    add eax, 35 + 1
    mov [rsp + 20], eax

    cmp dword [g_use_intrabc], 0
    jne .predicted
    xor r8d, r8d                    ; flags: left, above, above right, below left
    mov eax, [g_avail_l]
    test r12d, r12d
    jz .have_left
    mov eax, [g_avail_l_chroma]
.have_left:
    or ax, [rsp + 8]                ; x > 0
    test eax, eax
    jz .above
    or r8d, 1
.above:
    mov eax, [g_avail_u]
    test r12d, r12d
    jz .have_above
    mov eax, [g_avail_u_chroma]
.have_above:
    or ax, [rsp + 10]               ; y > 0
    test eax, eax
    jz .corners
    or r8d, 2
.corners:
    mov eax, [rsp + 20]
    mov ecx, [rsp + 12]
    add ecx, eax
    cmp byte [g_block_decoded + rcx - 35], 0
    je .below_left
    or r8d, 4
.below_left:
    imul ecx, [rsp + 16], 35
    add ecx, eax
    cmp byte [g_block_decoded + rcx - 1], 0
    je .predict
    or r8d, 8
.predict:
    mov edi, r12d
    mov esi, r13d
    mov edx, r14d
    mov ecx, r15d
    mov r9d, [rsp + 8]
    call av1_predict
    test r12d, r12d
    jnz .predicted
    mov eax, [rsp + 12]
    lea eax, [r13 + rax * 4]
    mov [g_max_luma_w], eax
    mov eax, [rsp + 16]
    lea eax, [r14 + rax * 4]
    mov [g_max_luma_h], eax
.predicted:
    cmp dword [g_skip], 0
    jne .record
    mov edi, r12d
    mov esi, r13d
    mov edx, r14d
    mov ecx, r15d
    call coeffs
    test eax, eax
    jz .record
    mov edi, r12d
    mov esi, r13d
    mov edx, r14d
    mov ecx, r15d
    call av1_reconstruct
.record:
    mov eax, [rsp + 4]
    imul eax, [g_mi_stride]
    add eax, [rsp]
    add rax, [g_lf_tx + r12 * 8]
    mov edx, [rsp + 20]
    lea rdx, [g_block_decoded + rdx]
    mov ebx, [rsp + 16]             ; rows
.row:
    xor ecx, ecx
.cell:
    mov [rax + rcx], r15b
    mov byte [rdx + rcx], 1
    inc ecx
    cmp ecx, [rsp + 12]
    jb .cell
    mov ecx, [g_mi_stride]
    add rax, rcx
    add rdx, 35
    dec ebx
    jnz .row
.out:
    add rsp, 40
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

; -- coefficients ------------------------------------------------------------------

; tx_set(edi = txSz) -> eax: TX_SET_DCTONLY 0, then the intra or inter sets
tx_set:
    movzx eax, byte [t_Tx_Size_Sqr_Up + rdi]
    cmp eax, TX_32X32
    ja .dct
    cmp dword [g_use_intrabc], 0
    je .intra
    cmp dword [g_reduced_tx_set], 0
    jne .inter3
    cmp eax, TX_32X32
    je .inter3
    cmp byte [t_Tx_Size_Sqr + rdi], TX_16X16
    je .two
    mov eax, 1
    ret
.inter3:
    mov eax, 3
    ret
.intra:
    cmp eax, TX_32X32
    je .dct
    cmp dword [g_reduced_tx_set], 0
    jne .two
    cmp byte [t_Tx_Size_Sqr + rdi], TX_16X16
    je .two
    mov eax, 1
    ret
.two:
    mov eax, 2
    ret
.dct:
    xor eax, eax
    ret

; compute_tx_type(): of co_plane, co_txsz at co_x4, co_y4 -> eax
compute_tx_type:
    mov edi, [co_txsz]
    cmp dword [g_is_lossless], 0
    jne .dct
    cmp byte [t_Tx_Size_Sqr_Up + rdi], TX_32X32
    ja .dct
    call tx_set
    mov edx, eax                    ; txSet
    cmp dword [co_plane], 0
    jne .chroma
    mov eax, [co_y4]
    imul eax, [g_mi_stride]
    add eax, [co_x4]
    add rax, [g_tx_types]
    movzx eax, byte [rax]
    ret
.chroma:
    shl edx, 4
    cmp dword [g_use_intrabc], 0
    je .intra
    ; the type of the luma block at the same place
    mov eax, [co_y4]
    mov ecx, [g_sub_y]
    shl eax, cl
    cmp eax, [g_mi_row]
    cmovl eax, [g_mi_row]
    imul eax, [g_mi_stride]
    mov esi, [co_x4]
    mov ecx, [g_sub_x]
    shl esi, cl
    cmp esi, [g_mi_col]
    cmovl esi, [g_mi_col]
    add eax, esi
    add rax, [g_tx_types]
    movzx eax, byte [rax]
    add edx, eax
    cmp byte [t_Tx_Type_In_Set_Inter + rdx], 0
    je .dct
    ret
.intra:
    mov eax, [g_uvmode]
    movzx eax, byte [t_Mode_To_Txfm + rax]
    add edx, eax
    cmp byte [t_Tx_Type_In_Set_Intra + rdx], 0
    je .dct
    ret
.dct:
    mov eax, DCT_DCT
    ret

; transform_type(): reads the luma block's type and writes it over its 4x4s
transform_type:
    push rbx
    mov edi, [co_txsz]
    call tx_set
    mov ebx, eax                    ; set
    mov eax, DCT_DCT
    test ebx, ebx
    jz .store
    mov eax, [g_base_q_idx]
    cmp dword [g_seg_enabled], 0
    je .q
    mov edi, 1
    call av1_get_qindex
.q:
    test eax, eax
    mov eax, DCT_DCT
    jz .store
    mov edi, [co_txsz]
    movzx ecx, byte [t_Tx_Size_Sqr + rdi]
    cmp dword [g_use_intrabc], 0
    je .intra
    cmp ebx, 1
    jne .inter2
    imul ecx, ecx, CDF_INTER_TX_TYPE_SET1_STRIDE
    lea rdi, [g_cdf + CDF_INTER_TX_TYPE_SET1 + rcx]
    mov esi, 16
    call av1_symbol
    movzx eax, byte [t_Tx_Type_Inter_Inv_Set1 + rax]
    jmp .store
.inter2:
    cmp ebx, 2
    jne .inter3
    lea rdi, [g_cdf + CDF_INTER_TX_TYPE_SET2]
    mov esi, 12
    call av1_symbol
    movzx eax, byte [t_Tx_Type_Inter_Inv_Set2 + rax]
    jmp .store
.inter3:
    imul ecx, ecx, CDF_INTER_TX_TYPE_SET3_STRIDE
    lea rdi, [g_cdf + CDF_INTER_TX_TYPE_SET3 + rcx]
    mov esi, 2
    call av1_symbol
    movzx eax, byte [t_Tx_Type_Inter_Inv_Set3 + rax]
    jmp .store
.intra:
    mov eax, [g_ymode]
    cmp dword [g_use_filter_intra], 0
    je .dir
    mov eax, [g_filter_intra_mode]
    movzx eax, byte [t_Filter_Intra_Mode_To_Intra_Dir + rax]
.dir:
    imul ecx, ecx, 13               ; INTRA_MODES
    add ecx, eax
    cmp ebx, 1
    jne .intra2
    imul ecx, ecx, CDF_INTRA_TX_TYPE_SET1_STRIDE
    lea rdi, [g_cdf + CDF_INTRA_TX_TYPE_SET1 + rcx]
    mov esi, 7
    call av1_symbol
    movzx eax, byte [t_Tx_Type_Intra_Inv_Set1 + rax]
    jmp .store
.intra2:
    imul ecx, ecx, CDF_INTRA_TX_TYPE_SET2_STRIDE
    lea rdi, [g_cdf + CDF_INTRA_TX_TYPE_SET2 + rcx]
    mov esi, 5
    call av1_symbol
    movzx eax, byte [t_Tx_Type_Intra_Inv_Set2 + rax]
.store:
    call store_tx_type
    pop rbx
    ret

; store_tx_type(eax = type): over the transform block. Changes rcx, rdx, rsi, rdi.
store_tx_type:
    mov edx, [co_y4]
    imul edx, [g_mi_stride]
    add edx, [co_x4]
    add rdx, [g_tx_types]
    mov esi, [co_h4]
.row:
    mov rdi, rdx
    mov ecx, [co_w4]
    rep stosb
    mov ecx, [g_mi_stride]
    add rdx, rcx
    dec esi
    jnz .row
    ret

; txb_skip_context(): for all_zero -> eax
txb_skip_context:
    mov edi, [co_plane]
    mov eax, [g_mi_size]
    call residual_size
    mov r8d, eax                    ; bsize
    mov r9d, [g_mi_cols]            ; maxX4
    mov r10d, [g_mi_rows]
    test edi, edi
    jz .max
    mov ecx, [g_sub_x]
    shr r9d, cl
    mov ecx, [g_sub_y]
    shr r10d, cl
.max:
    xor eax, eax                    ; above
    xor edx, edx                    ; left
    mov rsi, [g_above_level + rdi * 8]
    mov r11, [g_above_dc + rdi * 8]
    mov ecx, [co_x4]
    mov ebp, [co_w4]
.above:
    cmp ecx, r9d
    jae .above_done
    movzx ebx, byte [rsi + rcx]
    test edi, edi
    jnz .above_or
    cmp ebx, eax
    cmova eax, ebx
    jmp .above_next
.above_or:
    or al, bl
    or al, [r11 + rcx]
.above_next:
    inc ecx
    dec ebp
    jnz .above
.above_done:
    mov rsi, [g_left_level + rdi * 8]
    mov r11, [g_left_dc + rdi * 8]
    mov ecx, [co_y4]
    mov ebp, [co_h4]
.left:
    cmp ecx, r10d
    jae .left_done
    test edi, edi
    jnz .left_or
    movzx ebx, byte [rsi + rcx]
    cmp ebx, edx
    cmova edx, ebx
    jmp .left_next
.left_or:
    or dl, [rsi + rcx]
    or dl, [r11 + rcx]
.left_next:
    inc ecx
    dec ebp
    jnz .left
.left_done:
    mov esi, [co_txsz]
    movzx ebx, byte [t_Num_4x4_Blocks_Wide + r8]
    shl ebx, 2                      ; bw
    movzx ebp, byte [t_Num_4x4_Blocks_High + r8]
    shl ebp, 2
    movzx r9d, byte [t_Tx_Width + rsi]
    movzx r10d, byte [t_Tx_Height + rsi]
    test edi, edi
    jnz .chroma
    cmp ebx, r9d
    jne .luma
    cmp ebp, r10d
    jne .luma
    xor eax, eax
    ret
.luma:
    ; 1 when both are zero, 2 or 3 when one is, else 4 to 6
    mov ecx, eax
    cmp edx, eax
    cmova ecx, edx                  ; the larger
    cmp edx, eax
    mov ebx, edx
    cmova ebx, eax                  ; the smaller
    test ecx, ecx
    jnz .some
    mov eax, 1
    ret
.some:
    test ebx, ebx
    jnz .both
    xor eax, eax
    cmp ecx, 3
    seta al
    add eax, 2
    ret
.both:
    mov eax, 4
    cmp ecx, 3
    jbe .done
    mov eax, 5
    cmp ebx, 3
    jbe .done
    mov eax, 6
.done:
    ret
.chroma:
    xor ecx, ecx
    test eax, eax
    setnz cl
    test edx, edx
    setnz al
    movzx eax, al
    add eax, ecx
    add eax, 7
    imul ebx, ebp
    imul r9d, r10d
    cmp ebx, r9d
    jbe .done
    add eax, 3
    ret

; dc_sign_context() -> eax
dc_sign_context:
    mov edi, [co_plane]
    mov r9d, [g_mi_cols]
    mov r10d, [g_mi_rows]
    test edi, edi
    jz .max
    mov ecx, [g_sub_x]
    shr r9d, cl
    mov ecx, [g_sub_y]
    shr r10d, cl
.max:
    xor eax, eax
    mov rsi, [g_above_dc + rdi * 8]
    mov ecx, [co_x4]
    mov edx, [co_w4]
.above:
    cmp ecx, r9d
    jae .left_start
    call .count
    inc ecx
    dec edx
    jnz .above
.left_start:
    mov rsi, [g_left_dc + rdi * 8]
    mov ecx, [co_y4]
    mov edx, [co_h4]
.left:
    cmp ecx, r10d
    jae .sum
    call .count
    inc ecx
    dec edx
    jnz .left
.sum:
    mov ecx, 1
    test eax, eax
    js .negative
    jz .done
    mov eax, 2
.done:
    ret
.negative:
    mov eax, ecx
    ret
.count:
    cmp byte [rsi + rcx], 1
    jb .counted
    ja .positive
    dec eax
    ret
.positive:
    inc eax
.counted:
    ret

; coeffs(edi = plane, esi = x, edx = y, ecx = txSz) -> eax = eob, the
; coefficients in g_quant and the type in g_tx_type
coeffs:
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    mov [co_plane], edi
    mov [co_txsz], ecx
    shr esi, 2
    mov [co_x4], esi
    shr edx, 2
    mov [co_y4], edx
    movzx eax, byte [t_Tx_Width + rcx]
    shr eax, 2
    mov [co_w4], eax
    movzx eax, byte [t_Tx_Height + rcx]
    shr eax, 2
    mov [co_h4], eax
    movzx eax, byte [t_Tx_Size_Sqr + rcx]
    movzx edx, byte [t_Tx_Size_Sqr_Up + rcx]
    lea eax, [rax + rdx + 1]
    shr eax, 1
    mov [co_ctx_size], eax
    xor eax, eax
    test edi, edi
    setnz al
    mov [co_ptype], eax
    mov dword [co_eob], 0
    mov dword [co_cul], 0
    mov dword [co_dc_cat], 0

    call txb_skip_context
    imul ecx, [co_ctx_size], 13     ; TXB_SKIP_CONTEXTS
    add ecx, eax
    imul ecx, ecx, CDF_TXB_SKIP_STRIDE
    lea rdi, [g_cdf + CDF_TXB_SKIP + rcx]
    mov esi, 2
    call av1_symbol
    test eax, eax
    jz .present
    cmp dword [co_plane], 0
    jne .contexts
    xor eax, eax                    ; DCT_DCT
    call store_tx_type
    jmp .contexts
.present:
    cmp dword [co_plane], 0
    jne .type
    call transform_type
.type:
    call compute_tx_type
    mov [g_tx_type], eax
    movzx eax, byte [tx_class + rax]
    mov [co_class], eax

    ; the coefficient block: the transform's size, but at most 32 a side
    mov ecx, [co_txsz]
    movzx eax, byte [t_Adjusted_Tx_Size + rcx]
    movzx edx, byte [t_Tx_Width_Log2 + rax]
    mov [co_bwl], edx
    movzx edx, byte [t_Tx_Width + rax]
    mov [co_width], edx
    movzx eax, byte [t_Tx_Height + rax]
    mov [co_height], eax
    imul eax, edx
    mov [co_area], eax
    lea rdi, [g_quant]
    mov ecx, eax
    xor eax, eax
    rep stosd
    ; Coeff_Base_Ctx_Offset[txSz]
    imul eax, [co_txsz], 25
    lea rax, [t_Coeff_Base_Ctx_Offset + rax]
    mov [co_offsets], rax

    ; get_scan
    mov ecx, [co_txsz]
    mov rax, [default_scans + rcx * 8]
    cmp byte [t_Tx_Size_Sqr_Up + rcx], TX_64X64
    je .scan
    cmp ecx, TX_16X64
    je .scan
    cmp ecx, TX_64X16
    je .scan
    cmp dword [g_tx_type], IDTX
    je .scan
    cmp dword [co_class], TX_CLASS_VERT
    jne .not_vert
    mov rax, [mrow_scans + rcx * 8]
    jmp .scan
.not_vert:
    cmp dword [co_class], TX_CLASS_HORIZ
    jne .scan
    mov rax, [mcol_scans + rcx * 8]
.scan:
    test rax, rax
    jz m_fail
    mov r15, rax

    ; eob_pt
    mov ecx, [co_txsz]
    movzx eax, byte [t_Tx_Width_Log2 + rcx]
    mov edx, 5
    cmp eax, edx
    cmova eax, edx
    movzx ecx, byte [t_Tx_Height_Log2 + rcx]
    cmp ecx, edx
    cmova ecx, edx
    lea ebx, [rax + rcx - 4]        ; eobMultisize
    xor eax, eax
    cmp dword [co_class], TX_CLASS_2D
    setne al
    mov ecx, [co_ptype]
    lea ecx, [rax + rcx * 2]        ; ptype * 2 + ctx
    cmp ebx, 1
    ja .eob_64
    je .eob_32
    imul ecx, ecx, CDF_EOB_PT_16_STRIDE
    lea rdi, [g_cdf + CDF_EOB_PT_16 + rcx]
    jmp .eob_read
.eob_32:
    imul ecx, ecx, CDF_EOB_PT_32_STRIDE
    lea rdi, [g_cdf + CDF_EOB_PT_32 + rcx]
    jmp .eob_read
.eob_64:
    cmp ebx, 3
    ja .eob_256
    je .eob_128
    imul ecx, ecx, CDF_EOB_PT_64_STRIDE
    lea rdi, [g_cdf + CDF_EOB_PT_64 + rcx]
    jmp .eob_read
.eob_128:
    imul ecx, ecx, CDF_EOB_PT_128_STRIDE
    lea rdi, [g_cdf + CDF_EOB_PT_128 + rcx]
    jmp .eob_read
.eob_256:
    cmp ebx, 5
    je .eob_512
    ja .eob_1024
    imul ecx, ecx, CDF_EOB_PT_256_STRIDE
    lea rdi, [g_cdf + CDF_EOB_PT_256 + rcx]
    jmp .eob_read
.eob_512:
    imul ecx, [co_ptype], CDF_EOB_PT_512_STRIDE
    lea rdi, [g_cdf + CDF_EOB_PT_512 + rcx]
    jmp .eob_read
.eob_1024:
    imul ecx, [co_ptype], CDF_EOB_PT_1024_STRIDE
    lea rdi, [g_cdf + CDF_EOB_PT_1024 + rcx]
.eob_read:
    lea esi, [rbx + 5]
    call av1_symbol
    lea ebx, [rax + 1]              ; eobPt
    mov r14d, ebx                   ; eob
    cmp ebx, 2
    jb .eob_done
    lea ecx, [rbx - 2]
    mov r14d, 1
    shl r14d, cl
    inc r14d
    cmp ebx, 3
    jb .eob_done
    imul ecx, [co_ctx_size], 2
    add ecx, [co_ptype]
    imul ecx, ecx, 9                ; EOB_COEF_CONTEXTS
    lea ecx, [rcx + rbx - 3]
    imul ecx, ecx, CDF_EOB_EXTRA_STRIDE
    lea rdi, [g_cdf + CDF_EOB_EXTRA + rcx]
    mov esi, 2
    call av1_symbol
    test eax, eax
    jz .extra_bits
    lea ecx, [rbx - 3]
    mov eax, 1
    shl eax, cl
    add r14d, eax
.extra_bits:
    lea ebp, [rbx - 4]              ; the shift of the next bit
.extra_bit:
    test ebp, ebp
    js .eob_done
    call av1_bool
    mov ecx, ebp
    shl eax, cl
    add r14d, eax
    dec ebp
    jmp .extra_bit
.eob_done:
    cmp r14d, [co_area]
    ja m_fail
    mov [co_eob], r14d

    ; the distributions of this size and plane type
    imul eax, [co_ctx_size], 2
    add eax, [co_ptype]
    imul ecx, eax, 42 * CDF_COEFF_BASE_STRIDE
    add ecx, CDF_COEFF_BASE
    mov [co_base_cdf], ecx
    mov eax, [co_ctx_size]
    mov ecx, TX_32X32
    cmp eax, ecx
    cmova eax, ecx
    add eax, eax
    add eax, [co_ptype]
    imul ecx, eax, 21 * CDF_COEFF_BR_STRIDE
    add ecx, CDF_COEFF_BR
    mov [co_br_cdf], ecx

    ; the levels, from the last coefficient back to the first
    lea ebx, [r14 - 1]              ; c
.level:
    movzx r12d, word [r15 + rbx * 2]    ; pos
    mov eax, [co_eob]
    dec eax
    cmp ebx, eax
    jne .base
    ; coeff_base_eob
    xor ecx, ecx
    test ebx, ebx
    jz .eob_ctx
    mov ecx, 1
    mov eax, [co_area]
    shr eax, 3
    cmp ebx, eax
    jbe .eob_ctx
    mov ecx, 2
    mov eax, [co_area]
    shr eax, 2
    cmp ebx, eax
    jbe .eob_ctx
    mov ecx, 3
.eob_ctx:
    imul eax, [co_ctx_size], 2
    add eax, [co_ptype]
    lea ecx, [rcx + rax * 4]        ; SIG_COEF_CONTEXTS_EOB
    imul ecx, ecx, CDF_COEFF_BASE_EOB_STRIDE
    lea rdi, [g_cdf + CDF_COEFF_BASE_EOB + rcx]
    mov esi, 3
    call av1_symbol
    lea r13d, [rax + 1]             ; level
    jmp .range
.base:
    ; coeff_base's context: the five neighbours already read
    mov r8d, r12d
    mov ecx, [co_bwl]
    shr r8d, cl                     ; row
    mov r9d, r8d
    shl r9d, cl
    neg r9d
    add r9d, r12d                   ; col
    imul eax, [co_class], 10
    lea rsi, [t_Sig_Ref_Diff_Offset + rax]
    xor edx, edx                    ; mag
    mov edi, 5
.neighbor:
    movzx eax, byte [rsi]
    add eax, r8d
    cmp eax, [co_height]
    jae .neighbor_next
    movzx r10d, byte [rsi + 1]
    add r10d, r9d
    cmp r10d, [co_width]
    jae .neighbor_next
    mov ecx, [co_bwl]
    shl eax, cl
    add eax, r10d
    mov eax, [g_quant + rax * 4]
    mov ecx, 3
    cmp eax, ecx
    cmova eax, ecx
    add edx, eax
.neighbor_next:
    add rsi, 2
    dec edi
    jnz .neighbor
    inc edx
    shr edx, 1
    mov eax, 4
    cmp edx, eax
    cmova edx, eax                  ; ctx
    cmp dword [co_class], TX_CLASS_2D
    jne .one_d
    test r12d, r12d
    jnz .two_d
    xor edx, edx
    jmp .base_read
.two_d:
    mov eax, 4
    cmp r8d, eax
    cmova r8d, eax
    cmp r9d, eax
    cmova r9d, eax
    lea eax, [r8 + r8 * 4]
    add eax, r9d
    mov rcx, [co_offsets]
    movzx eax, byte [rcx + rax]
    add edx, eax
    jmp .base_read
.one_d:
    cmp dword [co_class], TX_CLASS_VERT
    je .by_row
    mov r8d, r9d
.by_row:
    mov eax, 2
    cmp r8d, eax
    cmova r8d, eax
    lea eax, [r8 + r8 * 4 + 26]     ; SIG_COEF_CONTEXTS_2D
    add edx, eax
.base_read:
    imul edx, edx, CDF_COEFF_BASE_STRIDE
    add edx, [co_base_cdf]
    lea rdi, [g_cdf + rdx]
    mov esi, 4
    call av1_symbol
    mov r13d, eax
.range:
    cmp r13d, 2                     ; NUM_BASE_LEVELS
    jbe .level_done
    ; coeff_br's context: three neighbours
    mov r8d, r12d
    mov ecx, [co_bwl]
    shr r8d, cl                     ; row
    mov r9d, r8d
    shl r9d, cl
    neg r9d
    add r9d, r12d                   ; col
    imul eax, [co_class], 6
    lea rsi, [t_Mag_Ref_Offset_With_Tx_Class + rax]
    xor edx, edx
    mov edi, 3
.br_neighbor:
    movzx eax, byte [rsi]
    add eax, r8d
    cmp eax, [co_height]
    jae .br_next
    movzx r10d, byte [rsi + 1]
    add r10d, r9d
    cmp r10d, [co_width]
    jae .br_next
    mov ecx, [co_bwl]
    shl eax, cl
    add eax, r10d
    mov eax, [g_quant + rax * 4]
    mov ecx, 15                     ; COEFF_BASE_RANGE + NUM_BASE_LEVELS + 1
    cmp eax, ecx
    cmova eax, ecx
    add edx, eax
.br_next:
    add rsi, 2
    dec edi
    jnz .br_neighbor
    inc edx
    shr edx, 1
    mov eax, 6
    cmp edx, eax
    cmova edx, eax                  ; mag
    test r12d, r12d
    jz .br_read
    mov eax, [co_class]
    cmp eax, TX_CLASS_HORIZ
    je .horizontal
    ja .vertical
    cmp r8d, 2
    jae .far
    cmp r9d, 2
    jae .far
    jmp .near
.horizontal:
    test r9d, r9d
    jz .near
    jmp .far
.vertical:
    test r8d, r8d
    jz .near
.far:
    add edx, 14
    jmp .br_read
.near:
    add edx, 7
.br_read:
    imul edx, edx, CDF_COEFF_BR_STRIDE
    add edx, [co_br_cdf]
    mov ebp, edx
    mov r14d, 4                     ; COEFF_BASE_RANGE / (BR_CDF_SIZE - 1)
.br:
    lea rdi, [g_cdf + rbp]
    mov esi, 4
    call av1_symbol
    add r13d, eax
    cmp eax, 3
    jb .level_done
    dec r14d
    jnz .br
.level_done:
    mov [g_quant + r12 * 4], r13d
    dec ebx
    jns .level

    ; signs and the long tails, from the first coefficient on
    xor ebx, ebx                    ; c
.sign:
    cmp ebx, [co_eob]
    jae .signs_done
    movzx r12d, word [r15 + rbx * 2]
    mov r13d, [g_quant + r12 * 4]
    xor ebp, ebp                    ; sign
    test r13d, r13d
    jz .magnitude
    test ebx, ebx
    jnz .sign_bit
    call dc_sign_context
    imul ecx, [co_ptype], 3         ; DC_SIGN_CONTEXTS
    add ecx, eax
    imul ecx, ecx, CDF_DC_SIGN_STRIDE
    lea rdi, [g_cdf + CDF_DC_SIGN + rcx]
    mov esi, 2
    call av1_symbol
    mov ebp, eax
    jmp .magnitude
.sign_bit:
    call av1_bool
    mov ebp, eax
.magnitude:
    cmp r13d, 14                    ; COEFF_BASE_RANGE + NUM_BASE_LEVELS
    jbe .magnitude_done
    xor r14d, r14d                  ; length
.length:
    inc r14d
    cmp r14d, 24
    ja m_fail
    call av1_bool
    test eax, eax
    jz .length
    mov r13d, 1
.data:
    dec r14d
    jz .golomb
    call av1_bool
    lea r13d, [rax + r13 * 2]
    jmp .data
.golomb:
    add r13d, 14
.magnitude_done:
    test r12d, r12d
    jnz .store
    test r13d, r13d
    jz .store
    mov eax, 2
    sub eax, ebp                    ; 2 positive, 1 negative
    mov [co_dc_cat], eax
.store:
    and r13d, 0xfffff
    add [co_cul], r13d
    mov eax, 63
    cmp [co_cul], eax
    jbe .signed
    mov [co_cul], eax
.signed:
    test ebp, ebp
    jz .put
    neg r13d
.put:
    mov [g_quant + r12 * 4], r13d
    inc ebx
    jmp .sign
.signs_done:

.contexts:
    mov edi, [co_plane]
    mov rsi, [g_above_level + rdi * 8]
    mov rdx, [g_above_dc + rdi * 8]
    mov ecx, [co_x4]
    mov ebx, [co_w4]
    mov al, [co_cul]
    mov ah, [co_dc_cat]
.above:
    mov [rsi + rcx], al
    mov [rdx + rcx], ah
    inc ecx
    dec ebx
    jnz .above
    mov rsi, [g_left_level + rdi * 8]
    mov rdx, [g_left_dc + rdi * 8]
    mov ecx, [co_y4]
    mov ebx, [co_h4]
.left:
    mov [rsi + rcx], al
    mov [rdx + rcx], ah
    inc ecx
    dec ebx
    jnz .left
    mov eax, [co_eob]
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret
