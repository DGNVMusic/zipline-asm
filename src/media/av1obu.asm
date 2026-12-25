; AV1's headers (specification 5 and 6): the OBUs of one picture, the sequence
; and frame headers, and the tile groups. Only intra frames are taken, which is
; what a still picture is made of.

%include "macros.inc"
%include "media.inc"
%define AV1_DEFINE
%include "av1.inc"

%define OBU_SEQUENCE_HEADER 1
%define OBU_FRAME_HEADER    3
%define OBU_TILE_GROUP      4
%define OBU_FRAME           6
%define OBU_PADDING         15

%define KEY_FRAME           0
%define INTRA_ONLY_FRAME    2

extern m_alloc, m_fail
extern av1_msac_init, av1_cdfs_init, av1_decode_tile, av1_postfilter
extern av1_film_grain

section .bss align=16
br_data:        resq 1
br_pos:         resq 1              ; in bits
br_end:         resq 1              ; in bits
obu_end:        resq 1              ; of the OBU in hand, in bytes
in_end:         resq 1
in_ptr:         resq 1
seen_header:    resd 1
tile_start:     resd 1
tile_end:       resd 1

section .rodata
lf_ref_defaults: dd 1, 0, 0, 0, -1, 0, -1, -1
feature_bits:    db 8, 6, 6, 6, 6, 3, 0, 0
feature_signed:  db 1, 1, 1, 1, 1, 0, 0, 0
feature_max:     db 255, 63, 63, 63, 63, 7, 0, 0
remap_lr_type:   db RESTORE_NONE, RESTORE_SWITCHABLE, RESTORE_WIENER, RESTORE_SGRPROJ

section .text

; -- the bit reader -------------------------------------------------------------

; f(edi = bits, up to 32) -> eax. Reading past the OBU ends the job.
f:
    xor eax, eax
    mov rcx, [br_pos]
    mov rsi, [br_data]
.bit:
    test edi, edi
    jz .done
    cmp rcx, [br_end]
    jae m_fail
    mov rdx, rcx
    shr rdx, 3
    movzx edx, byte [rsi + rdx]
    push rcx
    not ecx
    and ecx, 7
    shr edx, cl
    pop rcx
    and edx, 1
    lea eax, [rax * 2 + rdx]
    inc rcx
    dec edi
    jmp .bit
.done:
    mov [br_pos], rcx
    ret

%macro F 1                              ; eax = f(n)
    mov edi, %1
    call f
%endmacro
%macro FV 2                             ; variable = f(n)
    F %1
    mov [%2], eax
%endmacro
%macro FLAG 0                           ; ZF set when the next bit is 0
    F 1
    test eax, eax
%endmacro

; su(edi = 1 + magnitude bits) -> eax
su:
    push rbx
    mov ebx, edi
    call f
    lea ecx, [rbx - 1]
    mov edx, 1
    shl edx, cl
    test eax, edx
    jz .done
    lea edx, [rdx * 2]
    sub eax, edx
.done:
    pop rbx
    ret

; ns(edi = n) -> eax
ns:
    push rbx
    push r12
    mov ebx, edi
    bsr r12d, edi
    inc r12d                        ; w
    mov ecx, r12d
    mov eax, 1
    shl eax, cl
    sub eax, ebx                    ; m
    mov ebx, eax
    lea edi, [r12 - 1]
    call f
    cmp eax, ebx
    jb .done
    mov r12d, eax
    F 1
    lea eax, [rax + r12 * 2]
    sub eax, ebx
.done:
    pop r12
    pop rbx
    ret

; uvlc(), only ever skipped
uvlc:
    push rbx
    xor ebx, ebx
.zero:
    FLAG
    jnz .value
    inc ebx
    cmp ebx, 32
    jb .zero
    jmp .done
.value:
    mov edi, ebx
    call f
.done:
    pop rbx
    ret

; leb128() -> rax, from the byte position
leb128:
    push rbx
    push r12
    xor ebx, ebx
    xor r12d, r12d
.byte:
    F 8
    mov edx, eax
    and edx, 0x7f
    mov ecx, r12d
    shl rdx, cl
    or rbx, rdx
    add r12d, 7
    test eax, 0x80
    jz .done
    cmp r12d, 56
    jb .byte
    jmp m_fail
.done:
    mov rax, rbx
    pop r12
    pop rbx
    ret

byte_align:
    mov rax, [br_pos]
    add rax, 7
    and rax, -8
    mov [br_pos], rax
    ret

; -- the sequence header --------------------------------------------------------

sequence_header:
    push rbx
    push r12
    FV 3, g_seq_profile
    FV 1, g_still_picture
    FV 1, g_reduced_still
    mov dword [g_decoder_model_present], 0
    mov dword [g_equal_picture_interval], 0
    mov dword [g_op_count], 1
    mov dword [g_op_idc], 0
    mov dword [g_op_model], 0
    cmp dword [g_reduced_still], 0
    je .full
    F 5                             ; seq_level_idx
    jmp .sizes
.full:
    xor r12d, r12d                  ; initial_display_delay_present_flag
    FLAG                            ; timing_info_present_flag
    jz .no_timing
    F 32
    F 32
    FV 1, g_equal_picture_interval
    cmp dword [g_equal_picture_interval], 0
    je .model_flag
    call uvlc
.model_flag:
    FV 1, g_decoder_model_present
    cmp dword [g_decoder_model_present], 0
    je .no_timing
    F 5
    inc eax
    mov [g_buffer_delay_len], eax
    F 32
    F 5
    inc eax
    mov [g_removal_time_len], eax
    F 5
    inc eax
    mov [g_present_time_len], eax
.no_timing:
    F 1
    mov r12d, eax
    F 5
    inc eax
    mov [g_op_count], eax
    xor ebx, ebx
.op:
    F 12
    mov [g_op_idc + rbx * 4], eax
    mov dword [g_op_model + rbx * 4], 0
    F 5
    cmp eax, 7
    jbe .no_tier
    F 1
.no_tier:
    cmp dword [g_decoder_model_present], 0
    je .no_model
    FV 1, g_op_model + rbx * 4
    test eax, eax
    jz .no_model
    F dword [g_buffer_delay_len]
    F dword [g_buffer_delay_len]
    F 1
.no_model:
    test r12d, r12d
    jz .next_op
    FLAG
    jz .next_op
    F 4
.next_op:
    inc ebx
    cmp ebx, [g_op_count]
    jb .op
.sizes:
    F 4
    inc eax
    mov [g_frame_width_bits], eax
    F 4
    inc eax
    mov [g_frame_height_bits], eax
    F dword [g_frame_width_bits]
    inc eax
    mov [g_max_width], eax
    F dword [g_frame_height_bits]
    inc eax
    mov [g_max_height], eax
    mov dword [g_frame_id_present], 0
    cmp dword [g_reduced_still], 0
    jne .no_ids
    FV 1, g_frame_id_present
.no_ids:
    cmp dword [g_frame_id_present], 0
    je .tools
    F 4
    add eax, 2
    mov [g_delta_frame_id_len], eax
    F 3
    inc eax
    mov [g_add_frame_id_len], eax
.tools:
    FV 1, g_sb128
    FV 1, g_enable_filter_intra
    FV 1, g_enable_intra_edge
    mov dword [g_enable_order_hint], 0
    mov dword [g_order_hint_bits], 0
    mov dword [g_force_sct], 2          ; SELECT_SCREEN_CONTENT_TOOLS
    mov dword [g_force_intmv], 2
    cmp dword [g_reduced_still], 0
    jne .after_inter
    F 1                             ; interintra, masked, warped, dual filter
    F 1
    F 1
    F 1
    FV 1, g_enable_order_hint
    test eax, eax
    jz .no_hint
    F 1                             ; jnt_comp, ref_frame_mvs
    F 1
.no_hint:
    FLAG                            ; seq_choose_screen_content_tools
    jnz .sct_chosen
    FV 1, g_force_sct
.sct_chosen:
    cmp dword [g_force_sct], 0
    je .intmv_done
    FLAG                            ; seq_choose_integer_mv
    jnz .intmv_done
    FV 1, g_force_intmv
.intmv_done:
    cmp dword [g_enable_order_hint], 0
    je .after_inter
    F 3
    inc eax
    mov [g_order_hint_bits], eax
.after_inter:
    FV 1, g_enable_superres
    FV 1, g_enable_cdef
    FV 1, g_enable_restoration
    call color_config
    FV 1, g_grain_present
    mov dword [g_seq_seen], 1
    pop r12
    pop rbx
    ret

color_config:
    F 1                             ; high_bitdepth
    mov ecx, 8
    test eax, eax
    jz .depth
    mov ecx, 10
    cmp dword [g_seq_profile], 2
    jne .depth
    F 1                             ; twelve_bit
    lea ecx, [rax * 2 + 10]
.depth:
    mov [g_bitdepth], ecx
    mov dword [g_mono], 0
    cmp dword [g_seq_profile], 1
    je .planes
    FV 1, g_mono
.planes:
    mov eax, 3
    cmp dword [g_mono], 0
    je .count
    mov eax, 1
.count:
    mov [g_planes], eax
    mov dword [g_primaries], 2
    mov dword [g_transfer], 2
    mov dword [g_matrix], 2
    FLAG                            ; color_description_present_flag
    jz .described
    FV 8, g_primaries
    FV 8, g_transfer
    FV 8, g_matrix
.described:
    mov dword [g_csp], 0
    mov dword [g_separate_uv_dq], 0
    cmp dword [g_mono], 0
    je .colour
    FV 1, g_color_range
    mov dword [g_sub_x], 1
    mov dword [g_sub_y], 1
    ret
.colour:
    cmp dword [g_primaries], 1          ; BT.709, sRGB and identity: it is RGB
    jne .yuv
    cmp dword [g_transfer], 13
    jne .yuv
    cmp dword [g_matrix], 0
    jne .yuv
    mov dword [g_color_range], 1
    mov dword [g_sub_x], 0
    mov dword [g_sub_y], 0
    jmp .separate
.yuv:
    FV 1, g_color_range
    cmp dword [g_seq_profile], 1
    jb .p0
    je .p1
    cmp dword [g_bitdepth], 12
    je .p2_12
    mov dword [g_sub_x], 1
    mov dword [g_sub_y], 0
    jmp .position
.p2_12:
    FV 1, g_sub_x
    mov dword [g_sub_y], 0
    test eax, eax
    jz .position
    FV 1, g_sub_y
    jmp .position
.p0:
    mov dword [g_sub_x], 1
    mov dword [g_sub_y], 1
    jmp .position
.p1:
    mov dword [g_sub_x], 0
    mov dword [g_sub_y], 0
.position:
    mov eax, [g_sub_x]
    and eax, [g_sub_y]
    jz .separate
    FV 2, g_csp
.separate:
    FV 1, g_separate_uv_dq
    ret

; -- the frame header -------------------------------------------------------------

; tile_log2(edi = block, esi = target) -> eax
tile_log2:
    xor eax, eax
.k:
    mov edx, edi
    mov ecx, eax
    shl edx, cl
    cmp edx, esi
    jae .done
    inc eax
    jmp .k
.done:
    ret

frame_size:
    mov eax, [g_max_width]
    mov [g_frame_w], eax
    mov eax, [g_max_height]
    mov [g_frame_h], eax
    ret

superres_params:
    mov dword [g_use_superres], 0
    cmp dword [g_enable_superres], 0
    je .none
    FV 1, g_use_superres
.none:
    mov ecx, 8
    cmp dword [g_use_superres], 0
    je .denom
    F 3
    lea ecx, [rax + 9]
.denom:
    mov [g_superres_denom], ecx
    mov eax, [g_frame_w]
    mov [g_upscaled_w], eax
    mov eax, [g_frame_w]
    shl eax, 3
    mov ecx, [g_superres_denom]
    mov edx, ecx
    shr edx, 1
    add eax, edx
    xor edx, edx
    div ecx
    mov [g_frame_w], eax
    ret

compute_image_size:
    mov eax, [g_frame_w]
    add eax, 7
    shr eax, 3
    add eax, eax
    mov [g_mi_cols], eax
    mov eax, [g_frame_h]
    add eax, 7
    shr eax, 3
    add eax, eax
    mov [g_mi_rows], eax
    ret

uncompressed_header:
    push rbx
    push r12
    push r13
    push r14
    cmp dword [g_seq_seen], 0
    je m_fail
    mov dword [g_frame_type], KEY_FRAME
    mov dword [g_show_frame], 1
    mov dword [g_showable_frame], 0
    mov r12d, 1                     ; error_resilient_mode
    cmp dword [g_reduced_still], 0
    jne .cdf_flag
    FLAG                            ; show_existing_frame
    jnz m_fail
    FV 2, g_frame_type
    cmp eax, KEY_FRAME
    je .intra
    cmp eax, INTRA_ONLY_FRAME
    jne m_fail                      ; predicted from other frames
.intra:
    FV 1, g_show_frame
    test eax, eax
    jz .not_shown
    cmp dword [g_decoder_model_present], 0
    je .showable
    cmp dword [g_equal_picture_interval], 0
    jne .showable
    F dword [g_present_time_len]
.showable:
    cmp dword [g_frame_type], KEY_FRAME
    setne al
    movzx eax, al
    mov [g_showable_frame], eax
    jmp .resilient
.not_shown:
    FV 1, g_showable_frame
.resilient:
    cmp dword [g_frame_type], KEY_FRAME
    jne .read_resilient
    cmp dword [g_show_frame], 0
    jne .cdf_flag
.read_resilient:
    F 1
    mov r12d, eax
.cdf_flag:
    FV 1, g_disable_cdf_update
    mov eax, [g_force_sct]
    cmp eax, 2
    jne .sct
    F 1
.sct:
    mov [g_allow_sct], eax
    test eax, eax
    jz .no_intmv
    cmp dword [g_force_intmv], 2
    jne .no_intmv
    F 1
.no_intmv:
    cmp dword [g_frame_id_present], 0
    je .no_id
    mov eax, [g_add_frame_id_len]
    add eax, [g_delta_frame_id_len] ; idLen
    F eax
.no_id:
    xor r13d, r13d                  ; frame_size_override_flag
    cmp dword [g_reduced_still], 0
    jne .hint
    F 1
    mov r13d, eax
.hint:
    F dword [g_order_hint_bits]
    cmp dword [g_decoder_model_present], 0
    je .refresh
    FLAG                            ; buffer_removal_time_present_flag
    jz .refresh
    xor ebx, ebx
.removal:
    cmp ebx, [g_op_count]
    jae .refresh
    cmp dword [g_op_model + rbx * 4], 0
    je .removal_next
    mov eax, [g_op_idc + rbx * 4]
    test eax, eax
    jz .removal_read
    mov ecx, [g_temporal_id]
    bt eax, ecx
    jnc .removal_next
    mov ecx, [g_spatial_id]
    add ecx, 8
    bt eax, ecx
    jnc .removal_next
.removal_read:
    F dword [g_removal_time_len]
.removal_next:
    inc ebx
    jmp .removal
.refresh:
    mov ebx, 0xff                   ; refresh_frame_flags
    cmp dword [g_frame_type], KEY_FRAME
    jne .read_refresh
    cmp dword [g_show_frame], 0
    jne .refreshed
.read_refresh:
    F 8
    mov ebx, eax
.refreshed:
    cmp ebx, 0xff
    je .size
    test r12d, r12d
    jz .size
    cmp dword [g_enable_order_hint], 0
    je .size
    mov ebx, 8
.ref_hint:
    F dword [g_order_hint_bits]
    dec ebx
    jnz .ref_hint
.size:
    ; frame_size() and render_size()
    call frame_size
    test r13d, r13d
    jz .sized
    F dword [g_frame_width_bits]
    inc eax
    mov [g_frame_w], eax
    F dword [g_frame_height_bits]
    inc eax
    mov [g_frame_h], eax
.sized:
    call superres_params
    call compute_image_size
    FLAG                            ; render_and_frame_size_different
    jz .rendered
    F 16
    F 16
.rendered:
    mov dword [g_allow_intrabc], 0
    cmp dword [g_allow_sct], 0
    je .no_intrabc
    mov eax, [g_upscaled_w]
    cmp eax, [g_frame_w]
    jne .no_intrabc
    FV 1, g_allow_intrabc
.no_intrabc:
    cmp dword [g_reduced_still], 0
    jne .end_update
    cmp dword [g_disable_cdf_update], 0
    jne .end_update
    F 1                             ; disable_frame_end_update_cdf
.end_update:
    call check_size

    call tile_info
    call quantization_params
    call segmentation_params
    ; delta_q_params and delta_lf_params
    mov dword [g_delta_q_res], 0
    mov dword [g_delta_q_present], 0
    cmp dword [g_base_q_idx], 0
    je .no_delta_q
    FV 1, g_delta_q_present
.no_delta_q:
    mov dword [g_delta_lf_present], 0
    mov dword [g_delta_lf_res], 0
    mov dword [g_delta_lf_multi], 0
    cmp dword [g_delta_q_present], 0
    je .lossless
    FV 2, g_delta_q_res
    cmp dword [g_allow_intrabc], 0
    jne .no_delta_lf
    FV 1, g_delta_lf_present
.no_delta_lf:
    cmp dword [g_delta_lf_present], 0
    je .lossless
    FV 2, g_delta_lf_res
    FV 1, g_delta_lf_multi

.lossless:
    mov dword [g_coded_lossless], 1
    xor ebx, ebx                    ; segment
.segment:
    mov eax, [g_base_q_idx]
    cmp dword [g_seg_enabled], 0
    je .qindex
    cmp byte [g_feature_enabled + rbx * 8], 0
    je .qindex
    mov ecx, ebx
    shl ecx, 4
    movsx ecx, word [g_feature_data + rcx]
    add eax, ecx
    test eax, eax
    jns .low_ok
    xor eax, eax
.low_ok:
    mov ecx, 255
    cmp eax, ecx
    cmovg eax, ecx
.qindex:
    or eax, [g_dq_ydc]
    or eax, [g_dq_uac]
    or eax, [g_dq_udc]
    or eax, [g_dq_vac]
    or eax, [g_dq_vdc]
    sete al
    mov [g_lossless + rbx], al
    test al, al
    jnz .lossless_known
    mov dword [g_coded_lossless], 0
.lossless_known:
    cmp dword [g_using_qm], 0
    je .segment_next
    mov ecx, 15
    mov edx, 15
    mov esi, 15
    test al, al
    jnz .levels
    mov ecx, [g_qm_y]
    mov edx, [g_qm_u]
    mov esi, [g_qm_v]
.levels:
    mov [g_qm_level + rbx], cl
    mov [g_qm_level + 8 + rbx], dl
    mov [g_qm_level + 16 + rbx], sil
.segment_next:
    inc ebx
    cmp ebx, 8
    jb .segment

    xor eax, eax
    mov ecx, [g_frame_w]
    cmp ecx, [g_upscaled_w]
    jne .all
    mov eax, [g_coded_lossless]
.all:
    mov [g_all_lossless], eax

    call loop_filter_params
    call cdef_params
    call lr_params
    ; read_tx_mode
    mov dword [g_tx_mode], 0            ; ONLY_4X4
    cmp dword [g_coded_lossless], 0
    jne .tx_mode_done
    F 1
    inc eax                         ; TX_MODE_LARGEST or TX_MODE_SELECT
    mov [g_tx_mode], eax
.tx_mode_done:
    FV 1, g_reduced_tx_set
    call film_grain_params
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; the picture must be one we can hold
check_size:
    mov eax, [g_upscaled_w]
    cmp eax, MEDIA_SIDE_MAX
    ja m_fail
    mov ecx, [g_frame_h]
    cmp ecx, MEDIA_SIDE_MAX
    ja m_fail
    imul rax, rcx
    cmp rax, MEDIA_PIXELS_MAX
    ja m_fail
    ret

tile_info:
    push rbx
    push r12
    push r13
    push r14
    push r15
    ; r12d sbCols, r13d sbRows, r14d sbShift
    mov r14d, 4
    add r14d, [g_sb128]
    mov ecx, r14d
    mov r12d, 1
    shl r12d, cl
    dec r12d
    mov r13d, r12d
    add r12d, [g_mi_cols]
    shr r12d, cl
    add r13d, [g_mi_rows]
    shr r13d, cl
    ; maxTileWidthSb (ebx), maxTileAreaSb (r15d)
    lea ecx, [r14 + 2]
    mov ebx, 4096
    shr ebx, cl
    lea ecx, [r14 * 2 + 4]
    mov r15d, 4096 * 2304
    shr r15d, cl
    sub rsp, 32                     ; minLog2Tiles, maxLog2Cols, maxLog2Rows, minLog2Cols
    mov edi, ebx
    mov esi, r12d
    call tile_log2
    mov [rsp + 12], eax             ; minLog2TileCols
    mov edi, 1
    mov esi, r12d
    mov eax, 64
    cmp esi, eax
    cmova esi, eax
    call tile_log2
    mov [rsp + 4], eax
    mov edi, 1
    mov esi, r13d
    mov eax, 64
    cmp esi, eax
    cmova esi, eax
    call tile_log2
    mov [rsp + 8], eax
    mov edi, r15d
    mov esi, r12d
    imul esi, r13d
    call tile_log2
    cmp eax, [rsp + 12]
    cmovb eax, [rsp + 12]
    mov [rsp], eax                  ; minLog2Tiles

    FLAG                            ; uniform_tile_spacing_flag
    jz .explicit
    mov eax, [rsp + 12]
    mov [g_tile_cols_log2], eax
.more_cols:
    mov eax, [g_tile_cols_log2]
    cmp eax, [rsp + 4]
    jae .cols_done
    FLAG
    jz .cols_done
    inc dword [g_tile_cols_log2]
    jmp .more_cols
.cols_done:
    mov ecx, [g_tile_cols_log2]
    mov eax, 1
    shl eax, cl
    lea eax, [rax + r12 - 1]
    shr eax, cl                     ; tileWidthSb
    xor edx, edx                    ; start
    xor ebx, ebx                    ; i
.col_start:
    cmp edx, r12d
    jae .col_end
    mov ecx, r14d
    mov esi, edx
    shl esi, cl
    mov [g_mi_col_starts + rbx * 4], esi
    add edx, eax
    inc ebx
    cmp ebx, 64
    ja m_fail
    jmp .col_start
.col_end:
    mov eax, [g_mi_cols]
    mov [g_mi_col_starts + rbx * 4], eax
    mov [g_tile_cols], ebx

    mov eax, [rsp]
    sub eax, [g_tile_cols_log2]
    jns .min_rows
    xor eax, eax
.min_rows:
    mov [g_tile_rows_log2], eax
.more_rows:
    mov eax, [g_tile_rows_log2]
    cmp eax, [rsp + 8]
    jae .rows_done
    FLAG
    jz .rows_done
    inc dword [g_tile_rows_log2]
    jmp .more_rows
.rows_done:
    mov ecx, [g_tile_rows_log2]
    mov eax, 1
    shl eax, cl
    lea eax, [rax + r13 - 1]
    shr eax, cl
    xor edx, edx
    xor ebx, ebx
.row_start:
    cmp edx, r13d
    jae .row_end
    mov ecx, r14d
    mov esi, edx
    shl esi, cl
    mov [g_mi_row_starts + rbx * 4], esi
    add edx, eax
    inc ebx
    cmp ebx, 64
    ja m_fail
    jmp .row_start
.row_end:
    mov eax, [g_mi_rows]
    mov [g_mi_row_starts + rbx * 4], eax
    mov [g_tile_rows], ebx
    jmp .id

.explicit:
    mov dword [rsp + 4], 1          ; widestTileSb
    xor r15d, r15d                  ; start; the area limit is worked out below
    xor ebx, ebx
.col_explicit:
    cmp r15d, r12d
    jae .col_explicit_end
    cmp ebx, 64
    jae m_fail
    mov ecx, r14d
    mov eax, r15d
    shl eax, cl
    mov [g_mi_col_starts + rbx * 4], eax
    mov edi, r12d
    sub edi, r15d
    lea ecx, [r14 + 2]
    mov eax, 4096
    shr eax, cl
    cmp edi, eax
    cmova edi, eax
    call ns
    inc eax
    cmp eax, [rsp + 4]
    jbe .narrower
    mov [rsp + 4], eax
.narrower:
    add r15d, eax
    inc ebx
    jmp .col_explicit
.col_explicit_end:
    mov eax, [g_mi_cols]
    mov [g_mi_col_starts + rbx * 4], eax
    mov [g_tile_cols], ebx
    mov edi, 1
    mov esi, ebx
    call tile_log2
    mov [g_tile_cols_log2], eax
    ; maxTileHeightSb
    mov eax, r12d
    imul eax, r13d
    mov ecx, [rsp]
    test ecx, ecx
    jz .area
    inc ecx
    shr eax, cl
.area:
    xor edx, edx
    div dword [rsp + 4]
    test eax, eax
    jnz .height
    mov eax, 1
.height:
    mov [rsp + 8], eax
    xor r15d, r15d
    xor ebx, ebx
.row_explicit:
    cmp r15d, r13d
    jae .row_explicit_end
    cmp ebx, 64
    jae m_fail
    mov ecx, r14d
    mov eax, r15d
    shl eax, cl
    mov [g_mi_row_starts + rbx * 4], eax
    mov edi, r13d
    sub edi, r15d
    cmp edi, [rsp + 8]
    cmova edi, [rsp + 8]
    call ns
    inc eax
    add r15d, eax
    inc ebx
    jmp .row_explicit
.row_explicit_end:
    mov eax, [g_mi_rows]
    mov [g_mi_row_starts + rbx * 4], eax
    mov [g_tile_rows], ebx
    mov edi, 1
    mov esi, ebx
    call tile_log2
    mov [g_tile_rows_log2], eax
.id:
    mov eax, [g_tile_cols_log2]
    add eax, [g_tile_rows_log2]
    jz .one
    F eax                           ; context_update_tile_id
    F 2
    inc eax
    mov [g_tile_size_bytes], eax
.one:
    add rsp, 32
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

read_delta_q:
    FLAG
    jz .none
    mov edi, 7
    jmp su
.none:
    xor eax, eax
    ret

quantization_params:
    FV 8, g_base_q_idx
    call read_delta_q
    mov [g_dq_ydc], eax
    mov dword [g_dq_udc], 0
    mov dword [g_dq_uac], 0
    mov dword [g_dq_vdc], 0
    mov dword [g_dq_vac], 0
    cmp dword [g_planes], 1
    je .matrices
    push rbx
    xor ebx, ebx                    ; diff_uv_delta
    cmp dword [g_separate_uv_dq], 0
    je .shared
    F 1
    mov ebx, eax
.shared:
    call read_delta_q
    mov [g_dq_udc], eax
    mov [g_dq_vdc], eax
    call read_delta_q
    mov [g_dq_uac], eax
    mov [g_dq_vac], eax
    test ebx, ebx
    jz .done_uv
    call read_delta_q
    mov [g_dq_vdc], eax
    call read_delta_q
    mov [g_dq_vac], eax
.done_uv:
    pop rbx
.matrices:
    FV 1, g_using_qm
    test eax, eax
    jz .done
    FV 4, g_qm_y
    FV 4, g_qm_u
    mov [g_qm_v], eax
    cmp dword [g_separate_uv_dq], 0
    je .done
    FV 4, g_qm_v
.done:
    ret

segmentation_params:
    push rbx
    push r12
    push r13
    lea rdi, [g_feature_enabled]
    xor eax, eax
    mov ecx, 64 + 128
    rep stosb                       ; the data follows the flags
    mov dword [g_seg_preskip], 0
    mov dword [g_last_active_seg], 0
    FV 1, g_seg_enabled
    test eax, eax
    jz .out
    xor ebx, ebx                    ; segment
.segment:
    xor r12d, r12d                  ; feature
.feature:
    FLAG
    jz .next
    mov byte [g_feature_enabled + rbx * 8 + r12], 1
    mov [g_last_active_seg], ebx
    cmp r12d, 5                     ; SEG_LVL_REF_FRAME
    jb .value
    mov dword [g_seg_preskip], 1
.value:
    movzx r13d, byte [feature_max + r12]
    cmp byte [feature_signed + r12], 0
    je .unsigned
    movzx edi, byte [feature_bits + r12]
    inc edi
    call su
    mov ecx, r13d
    neg ecx
    cmp eax, ecx
    cmovl eax, ecx
    cmp eax, r13d
    cmovg eax, r13d
    jmp .store
.unsigned:
    movzx edi, byte [feature_bits + r12]
    call f
    cmp eax, r13d
    cmovg eax, r13d
.store:
    lea ecx, [rbx * 8 + r12]
    mov [g_feature_data + rcx * 2], ax
.next:
    inc r12d
    cmp r12d, 8
    jb .feature
    inc ebx
    cmp ebx, 8
    jb .segment
.out:
    pop r13
    pop r12
    pop rbx
    ret

loop_filter_params:
    push rbx
    lea rsi, [lf_ref_defaults]
    lea rdi, [g_lf_ref_deltas]
    mov ecx, 8
    rep movsd
    xor eax, eax
    mov [g_lf_level], eax
    mov [g_lf_level + 4], eax
    mov [g_lf_level + 8], eax
    mov [g_lf_level + 12], eax
    mov [g_lf_sharpness], eax
    mov [g_lf_delta_enabled], eax
    cmp dword [g_coded_lossless], 0
    jne .out
    cmp dword [g_allow_intrabc], 0
    jne .out
    FV 6, g_lf_level
    FV 6, g_lf_level + 4
    cmp dword [g_planes], 1
    je .sharp
    mov eax, [g_lf_level]
    or eax, [g_lf_level + 4]
    jz .sharp
    FV 6, g_lf_level + 8
    FV 6, g_lf_level + 12
.sharp:
    FV 3, g_lf_sharpness
    FV 1, g_lf_delta_enabled
    test eax, eax
    jz .out
    FLAG                            ; loop_filter_delta_update
    jz .out
    xor ebx, ebx
.ref:
    FLAG
    jz .ref_next
    mov edi, 7
    call su
    mov [g_lf_ref_deltas + rbx * 4], eax
.ref_next:
    inc ebx
    cmp ebx, 8
    jb .ref
    mov ebx, 2                      ; mode deltas: of inter blocks only
.mode:
    FLAG
    jz .mode_next
    mov edi, 7
    call su
.mode_next:
    dec ebx
    jnz .mode
.out:
    pop rbx
    ret

cdef_params:
    push rbx
    mov dword [g_cdef_bits], 0
    mov byte [g_cdef_y_pri], 0
    mov byte [g_cdef_y_sec], 0
    mov byte [g_cdef_uv_pri], 0
    mov byte [g_cdef_uv_sec], 0
    mov dword [g_cdef_damping], 3
    cmp dword [g_coded_lossless], 0
    jne .out
    cmp dword [g_allow_intrabc], 0
    jne .out
    cmp dword [g_enable_cdef], 0
    je .out
    F 2
    add eax, 3
    mov [g_cdef_damping], eax
    FV 2, g_cdef_bits
    xor ebx, ebx
.strength:
    F 4
    mov [g_cdef_y_pri + rbx], al
    F 2
    cmp eax, 3
    jne .y_sec
    inc eax
.y_sec:
    mov [g_cdef_y_sec + rbx], al
    cmp dword [g_planes], 1
    je .next
    F 4
    mov [g_cdef_uv_pri + rbx], al
    F 2
    cmp eax, 3
    jne .uv_sec
    inc eax
.uv_sec:
    mov [g_cdef_uv_sec + rbx], al
.next:
    inc ebx
    mov ecx, [g_cdef_bits]
    mov eax, 1
    shl eax, cl
    cmp ebx, eax
    jb .strength
.out:
    pop rbx
    ret

lr_params:
    push rbx
    push r12                        ; usesChromaLr
    mov dword [g_lr_type], 0
    mov dword [g_lr_type + 4], 0
    mov dword [g_lr_type + 8], 0
    mov dword [g_uses_lr], 0
    cmp dword [g_all_lossless], 0
    jne .out
    cmp dword [g_allow_intrabc], 0
    jne .out
    cmp dword [g_enable_restoration], 0
    je .out
    xor ebx, ebx
    xor r12d, r12d
.plane:
    F 2
    movzx eax, byte [remap_lr_type + rax]
    mov [g_lr_type + rbx * 4], eax
    test eax, eax
    jz .next
    mov dword [g_uses_lr], 1
    test ebx, ebx
    jz .next
    mov r12d, 1
.next:
    inc ebx
    cmp ebx, [g_planes]
    jb .plane
    cmp dword [g_uses_lr], 0
    je .out
    F 1
    mov ebx, eax                    ; lr_unit_shift
    cmp dword [g_sb128], 0
    je .small
    inc ebx
    jmp .shift
.small:
    test ebx, ebx
    jz .shift
    F 1
    add ebx, eax
.shift:
    mov ecx, 2
    sub ecx, ebx
    mov eax, 256
    shr eax, cl
    mov [g_lr_size], eax
    mov ebx, eax
    xor ecx, ecx                    ; lr_uv_shift
    mov eax, [g_sub_x]
    and eax, [g_sub_y]
    jz .chroma
    test r12d, r12d
    jz .chroma
    F 1
    mov ecx, eax
.chroma:
    shr ebx, cl
    mov [g_lr_size + 4], ebx
    mov [g_lr_size + 8], ebx
.out:
    pop r12
    pop rbx
    ret

; points(rdi = the pairs, esi = the variable for their number)
%macro POINTS 2
    F 4
    mov [g_grain + %1], eax
    xor ebx, ebx
%%point:
    cmp ebx, [g_grain + %1]
    jae %%done
    cmp ebx, 16
    jae m_fail
    F 8
    mov [g_grain + %2 + rbx * 2], al
    F 8
    mov [g_grain + %2 + rbx * 2 + 1], al
    inc ebx
    jmp %%point
%%done:
%endmacro

; COEFFS(destination, count in r12d)
%macro COEFFS 1
    xor ebx, ebx
%%coeff:
    cmp ebx, r12d
    jae %%done
    F 8
    sub eax, 128
    mov [g_grain + %1 + rbx], al
    inc ebx
    jmp %%coeff
%%done:
%endmacro

film_grain_params:
    push rbx
    push r12
    lea rdi, [g_grain]
    xor eax, eax
    mov ecx, grain_size
    rep stosb
    cmp dword [g_grain_present], 0
    je .out
    mov eax, [g_show_frame]
    or eax, [g_showable_frame]
    jz .out
    FV 1, g_grain + grain.apply
    test eax, eax
    jz .out
    FV 16, g_grain + grain.seed
    POINTS grain.num_y, grain.y_points
    cmp dword [g_mono], 0
    jne .no_from_luma
    FV 1, g_grain + grain.from_luma
.no_from_luma:
    cmp dword [g_mono], 0
    jne .after_points
    cmp dword [g_grain + grain.from_luma], 0
    jne .after_points
    mov eax, [g_sub_x]
    and eax, [g_sub_y]
    jz .chroma_points
    cmp dword [g_grain + grain.num_y], 0
    je .after_points
.chroma_points:
    POINTS grain.num_cb, grain.cb_points
    POINTS grain.num_cr, grain.cr_points
.after_points:
    F 2
    add eax, 8
    mov [g_grain + grain.scaling_shift], eax
    FV 2, g_grain + grain.lag
    lea r12d, [rax + 1]
    imul r12d, eax
    add r12d, r12d                  ; numPosLuma
    cmp dword [g_grain + grain.num_y], 0
    je .chroma_coeffs
    COEFFS grain.ar_y
    inc r12d
.chroma_coeffs:
    mov eax, [g_grain + grain.from_luma]
    or eax, [g_grain + grain.num_cb]
    jz .no_cb
    COEFFS grain.ar_cb
.no_cb:
    mov eax, [g_grain + grain.from_luma]
    or eax, [g_grain + grain.num_cr]
    jz .no_cr
    COEFFS grain.ar_cr
.no_cr:
    F 2
    add eax, 6
    mov [g_grain + grain.ar_shift], eax
    FV 2, g_grain + grain.scale_shift
    cmp dword [g_grain + grain.num_cb], 0
    je .no_cb_mult
    FV 8, g_grain + grain.cb_mult
    FV 8, g_grain + grain.cb_luma_mult
    FV 9, g_grain + grain.cb_offset
.no_cb_mult:
    cmp dword [g_grain + grain.num_cr], 0
    je .no_cr_mult
    FV 8, g_grain + grain.cr_mult
    FV 8, g_grain + grain.cr_luma_mult
    FV 9, g_grain + grain.cr_offset
.no_cr_mult:
    FV 1, g_grain + grain.overlap
    FV 1, g_grain + grain.clip
.out:
    pop r12
    pop rbx
    ret

; -- the frame's memory -----------------------------------------------------------

; alloc(rdi = bytes) -> rax. m_alloc keeps every other register.

frame_alloc:
    push rbx
    push r12
    push r13
    mov eax, [g_mi_cols]
    add eax, 32
    mov [g_mi_stride], eax
    mov ebx, [g_mi_rows]
    add ebx, 32
    imul rbx, rax                   ; the records
    imul rdi, rbx, MI_BYTES
    call m_alloc
    mov [g_mi], rax
    mov rdi, rbx
    call m_alloc
    mov [g_tx_types], rax

    xor r12d, r12d                  ; plane
.plane:
    xor ecx, ecx
    xor edx, edx
    test r12d, r12d
    jz .sub
    mov ecx, [g_sub_x]
    mov edx, [g_sub_y]
.sub:
    mov eax, [g_mi_cols]
    shl eax, 2
    shr eax, cl
    mov [g_plane_w + r12 * 4], eax
    add eax, 128 + 31
    and eax, -32
    mov [g_stride + r12 * 4], eax
    mov r13d, eax
    mov ecx, edx
    mov eax, [g_mi_rows]
    shl eax, 2
    shr eax, cl
    mov [g_plane_h + r12 * 4], eax
    add eax, 128
    imul rax, r13
    lea rdi, [rax * 2]
    call m_alloc
    mov [g_plane + r12 * 8], rax
    ; the transform sizes the loop filter needs, one byte per 4x4
    mov eax, [g_mi_rows]
    add eax, 32
    imul eax, [g_mi_stride]
    mov edi, eax
    call m_alloc
    mov [g_lf_tx + r12 * 8], rax
    mov edi, [g_mi_cols]
    add edi, 64
    call m_alloc
    mov [g_above_level + r12 * 8], rax
    mov edi, [g_mi_cols]
    add edi, 64
    call m_alloc
    mov [g_above_dc + r12 * 8], rax
    mov edi, [g_mi_rows]
    add edi, 64
    call m_alloc
    mov [g_left_level + r12 * 8], rax
    mov edi, [g_mi_rows]
    add edi, 64
    call m_alloc
    mov [g_left_dc + r12 * 8], rax
    inc r12d
    cmp r12d, [g_planes]
    jb .plane

    xor r12d, r12d
.palette:
    mov edi, [g_mi_cols]
    add edi, 64
    shl edi, 4
    call m_alloc
    mov [g_above_pal + r12 * 8], rax
    mov edi, 64 * 16
    call m_alloc
    mov [g_left_pal + r12 * 8], rax
    inc r12d
    cmp r12d, 2
    jb .palette

    mov eax, [g_mi_cols]
    shr eax, 4
    add eax, 2
    mov [g_cdef_stride], eax
    mov ebx, [g_mi_rows]
    shr ebx, 4
    add ebx, 2
    imul rbx, rax
    mov rdi, rbx
    call m_alloc
    mov [g_cdef_idx], rax

    ; the loop restoration units
    xor r12d, r12d
.lr:
    cmp dword [g_lr_type + r12 * 4], RESTORE_NONE
    je .lr_next
    xor ecx, ecx
    xor edx, edx
    test r12d, r12d
    jz .lr_sub
    mov ecx, [g_sub_x]
    mov edx, [g_sub_y]
.lr_sub:
    mov r13d, edx
    mov eax, 1
    shl eax, cl
    dec eax
    add eax, [g_upscaled_w]
    shr eax, cl
    call units
    mov [g_lr_cols + r12 * 4], eax
    mov ecx, r13d
    mov eax, 1
    shl eax, cl
    dec eax
    add eax, [g_frame_h]
    shr eax, cl
    call units
    mov [g_lr_rows + r12 * 4], eax
    imul eax, [g_lr_cols + r12 * 4]
    imul edi, eax, LRU_BYTES
    call m_alloc
    mov [g_lr_units + r12 * 8], rax
.lr_next:
    inc r12d
    cmp r12d, [g_planes]
    jb .lr
    pop r13
    pop r12
    pop rbx
    ret

; units(eax = frame size) -> eax = Max((size + unit/2) / unit, 1), r12 = plane
units:
    mov ecx, [g_lr_size + r12 * 4]
    mov edx, ecx
    shr edx, 1
    add eax, edx
    xor edx, edx
    div ecx
    test eax, eax
    jnz .done
    mov eax, 1
.done:
    ret

; -- tile groups ------------------------------------------------------------------

; tile_group(), with br_pos at its start and obu_end at its end
tile_group:
    push rbx
    push r12
    push r13
    cmp dword [seen_header], 0
    je m_fail
    mov ebx, [g_tile_cols]
    imul ebx, [g_tile_rows]         ; NumTiles
    xor eax, eax
    cmp ebx, 1
    je .flag
    F 1
.flag:
    mov dword [tile_start], 0
    lea ecx, [rbx - 1]
    mov [tile_end], ecx
    test eax, eax
    jz .range
    mov eax, [g_tile_cols_log2]
    add eax, [g_tile_rows_log2]
    mov r12d, eax
    F r12d
    mov [tile_start], eax
    F r12d
    mov [tile_end], eax
    cmp eax, ebx
    jae m_fail
.range:
    call byte_align
    mov r12d, [tile_start]
.tile:
    mov rax, [br_pos]
    shr rax, 3
    mov rsi, [obu_end]              ; bytes left, from the start of the data
    sub rsi, rax                    ; tileSize of the last one
    js m_fail
    cmp r12d, [tile_end]
    je .sized
    ; le(TileSizeBytes)
    xor r13d, r13d
    xor ebx, ebx
.le:
    F 8
    lea ecx, [rbx * 8]
    shl rax, cl
    or r13, rax
    inc ebx
    cmp ebx, [g_tile_size_bytes]
    jb .le
    inc r13                         ; tileSize
    mov rax, [br_pos]
    shr rax, 3
    mov rcx, [obu_end]
    sub rcx, rax
    cmp r13, rcx
    ja m_fail
    mov rsi, r13
.sized:
    mov rbx, rsi
    mov eax, r12d
    xor edx, edx
    div dword [g_tile_cols]         ; eax row, edx column
    mov ecx, [g_mi_row_starts + rax * 4]
    mov [g_mi_row_start], ecx
    mov ecx, [g_mi_row_starts + rax * 4 + 4]
    mov [g_mi_row_end], ecx
    mov ecx, [g_mi_col_starts + rdx * 4]
    mov [g_mi_col_start], ecx
    mov ecx, [g_mi_col_starts + rdx * 4 + 4]
    mov [g_mi_col_end], ecx
    mov eax, [g_base_q_idx]
    mov [g_current_q], eax
    mov rdi, [br_pos]
    shr rdi, 3
    add rdi, [br_data]
    mov rsi, rbx
    call av1_msac_init
    xor edi, edi
    mov eax, [g_base_q_idx]
    cmp eax, 20
    jbe .context
    inc edi
    cmp eax, 60
    jbe .context
    inc edi
    cmp eax, 120
    jbe .context
    inc edi
.context:
    call av1_cdfs_init
    call av1_decode_tile
    shl rbx, 3
    add [br_pos], rbx
    inc r12d
    cmp r12d, [tile_end]
    jbe .tile

    mov eax, [g_tile_cols]
    imul eax, [g_tile_rows]
    dec eax
    cmp [tile_end], eax
    jne .out
    call av1_postfilter
    cmp dword [g_grain + grain.apply], 0
    je .shown
    call av1_film_grain
.shown:
    mov dword [g_frame_done], 1
    mov dword [seen_header], 0
.out:
    pop r13
    pop r12
    pop rbx
    ret

; -- the stream -------------------------------------------------------------------

; av1_decode(rdi = OBUs, rsi = length): decodes the first picture into g_plane.
; Anything it cannot read ends the job.
FUNC av1_decode
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov [in_ptr], rdi
    add rsi, rdi
    mov [in_end], rsi
    mov dword [g_seq_seen], 0
    mov dword [seen_header], 0
    mov dword [g_frame_done], 0
.obu:
    cmp dword [g_frame_done], 0
    jne .done
    mov rax, [in_ptr]
    cmp rax, [in_end]
    jae m_fail                      ; no picture
    mov [br_data], rax
    mov qword [br_pos], 0
    mov rcx, [in_end]
    sub rcx, rax
    shl rcx, 3
    mov [br_end], rcx
    FLAG                            ; obu_forbidden_bit
    jnz m_fail
    F 4
    mov r12d, eax                   ; type
    F 1
    mov r13d, eax                   ; extension
    F 1
    mov r14d, eax                   ; has a size
    F 1
    mov dword [g_temporal_id], 0
    mov dword [g_spatial_id], 0
    test r13d, r13d
    jz .size
    FV 3, g_temporal_id
    FV 2, g_spatial_id
    F 3
.size:
    mov rax, [br_end]
    sub rax, [br_pos]
    shr rax, 3
    test r14d, r14d
    jz .sized
    call leb128
.sized:
    mov rcx, [br_pos]
    shr rcx, 3                      ; header bytes
    mov rdx, [br_end]
    shr rdx, 3
    sub rdx, rcx
    cmp rax, rdx
    ja m_fail
    lea r15, [rcx + rax]            ; the OBU's end
    mov [obu_end], r15
    mov rdx, r15
    shl rdx, 3
    mov [br_end], rdx
    add r15, [br_data]
    mov [in_ptr], r15

    cmp r12d, OBU_SEQUENCE_HEADER
    jne .not_sequence
    call sequence_header
    jmp .obu
.not_sequence:
    ; a layer outside the chosen operating point is left out
    test r13d, r13d
    jz .wanted
    mov eax, [g_op_idc]
    test eax, eax
    jz .wanted
    mov ecx, [g_temporal_id]
    bt eax, ecx
    jnc .obu
    mov ecx, [g_spatial_id]
    add ecx, 8
    bt eax, ecx
    jnc .obu
.wanted:
    cmp r12d, OBU_FRAME_HEADER
    je .header
    cmp r12d, OBU_FRAME
    je .frame
    cmp r12d, OBU_TILE_GROUP
    je .group
    jmp .obu
.header:
    cmp dword [seen_header], 0      ; a repeat of it
    jne .obu
    call uncompressed_header
    call frame_alloc
    mov dword [seen_header], 1
    jmp .obu
.frame:
    cmp dword [seen_header], 0
    jne .group
    call uncompressed_header
    call frame_alloc
    mov dword [seen_header], 1
    call byte_align
.group:
    call tile_group
    jmp .obu
.done:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
