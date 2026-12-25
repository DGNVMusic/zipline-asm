; The AV1 decoder's shared variables and constants. The names are those of the
; AV1 specification with a g_ in front. av1obu.asm defines the variables (it
; sets AV1_DEFINE); the other modules see them as externs.

%include "av1cdf.inc"

%define MI_BYTES        24
; per 4x4 block
%define MI_SIZE_F       0               ; BlockSize
%define MI_YMODE        1
%define MI_UVMODE       2
%define MI_SEGID        3
%define MI_SKIP         4
%define MI_INTRABC      5
%define MI_TXSIZE       6
%define MI_INTERTX      7
%define MI_PALY         8
%define MI_PALUV        9
%define MI_DELTALF      12              ; 4 signed bytes
%define MI_MV           16              ; row, col: 2 words

; blocks
%define BLOCK_4X4       0
%define BLOCK_8X8       3
%define BLOCK_64X64     12
%define BLOCK_128X128   15

%define TX_4X4          0
%define TX_8X8          1
%define TX_16X16        2
%define TX_32X32        3
%define TX_64X64        4

%define DC_PRED         0
%define V_PRED          1
%define H_PRED          2
%define D67_PRED        8
%define SMOOTH_PRED     9
%define SMOOTH_V_PRED   10
%define SMOOTH_H_PRED   11
%define PAETH_PRED      12
%define UV_CFL_PRED     13

%define DCT_DCT         0
%define IDTX            9
%define V_DCT           10
%define H_DCT           11

%define RESTORE_NONE        0
%define RESTORE_WIENER      1
%define RESTORE_SGRPROJ     2
%define RESTORE_SWITCHABLE  3

; one loop restoration unit
%define LRU_BYTES       24
%define LRU_TYPE        0
%define LRU_SGRSET      1
%define LRU_XQD         2               ; 2 words
%define LRU_WIENER      8               ; [pass][3] words

; the film grain parameters, as read from the frame header
struc grain
.apply:         resd 1
.seed:          resd 1
.num_y:         resd 1
.num_cb:        resd 1
.num_cr:        resd 1
.from_luma:     resd 1
.scaling_shift: resd 1
.lag:           resd 1
.ar_shift:      resd 1
.scale_shift:   resd 1
.cb_mult:       resd 1
.cb_luma_mult:  resd 1
.cb_offset:     resd 1
.cr_mult:       resd 1
.cr_luma_mult:  resd 1
.cr_offset:     resd 1
.overlap:       resd 1
.clip:          resd 1
.y_points:      resb 32                 ; value, scaling pairs
.cb_points:     resb 32
.cr_points:     resb 32
.ar_y:          resb 32
.ar_cb:         resb 32
.ar_cr:         resb 32
endstruc

%ifdef AV1_DEFINE
  %macro V 1-2 4
    global %1
    %1: resb %2
  %endmacro
%else
  %macro V 1-2 4
    extern %1
  %endmacro
%endif

section .bss
align 32
; the working probability distributions of the tile
V g_cdf, CDF_BYTES + 32
V g_quant, 1024 * 4
V g_residual, 64 * 64 * 4
V g_colormap_y, 64 * 64
V g_colormap_uv, 64 * 64
V g_block_decoded, 3 * 35 * 35

; sequence header
V g_seq_seen
V g_seq_profile
V g_still_picture
V g_reduced_still
V g_frame_width_bits
V g_frame_height_bits
V g_max_width
V g_max_height
V g_frame_id_present
V g_delta_frame_id_len
V g_add_frame_id_len
V g_sb128
V g_enable_filter_intra
V g_enable_intra_edge
V g_enable_order_hint
V g_order_hint_bits
V g_force_sct
V g_force_intmv
V g_enable_superres
V g_enable_cdef
V g_enable_restoration
V g_bitdepth
V g_mono
V g_planes
V g_primaries
V g_transfer
V g_matrix
V g_color_range
V g_sub_x
V g_sub_y
V g_csp
V g_separate_uv_dq
V g_grain_present
V g_decoder_model_present
V g_equal_picture_interval
V g_removal_time_len
V g_present_time_len
V g_buffer_delay_len
V g_op_count
V g_op_idc, 32 * 4
V g_op_model, 32 * 4
V g_temporal_id
V g_spatial_id

; frame header
V g_frame_type
V g_show_frame
V g_showable_frame
V g_disable_cdf_update
V g_allow_sct
V g_frame_w
V g_frame_h
V g_upscaled_w
V g_use_superres
V g_superres_denom
V g_mi_cols
V g_mi_rows
V g_allow_intrabc
V g_tile_cols_log2
V g_tile_rows_log2
V g_tile_cols
V g_tile_rows
V g_mi_col_starts, 65 * 4
V g_mi_row_starts, 65 * 4
V g_tile_size_bytes
V g_base_q_idx
V g_dq_ydc
V g_dq_udc
V g_dq_uac
V g_dq_vdc
V g_dq_vac
V g_using_qm
V g_qm_y
V g_qm_u
V g_qm_v
V g_seg_enabled
V g_feature_enabled, 64
V g_feature_data, 64 * 2
V g_seg_preskip
V g_last_active_seg
V g_delta_q_present
V g_delta_q_res
V g_delta_lf_present
V g_delta_lf_res
V g_delta_lf_multi
V g_coded_lossless
V g_all_lossless
V g_lossless, 8
V g_qm_level, 3 * 8
V g_lf_level, 4 * 4
V g_lf_sharpness
V g_lf_delta_enabled
V g_lf_ref_deltas, 8 * 4
V g_cdef_damping
V g_cdef_bits
V g_cdef_y_pri, 8
V g_cdef_y_sec, 8
V g_cdef_uv_pri, 8
V g_cdef_uv_sec, 8
V g_lr_type, 3 * 4
V g_uses_lr
V g_lr_size, 3 * 4
V g_tx_mode
V g_reduced_tx_set
V g_grain, grain_size
V g_frame_done

; the tile and block being decoded
V g_mi_row_start
V g_mi_row_end
V g_mi_col_start
V g_mi_col_end
V g_current_q
V g_delta_lf, 4 * 4
V g_ref_sgr_xqd, 3 * 2 * 4
V g_ref_wiener, 3 * 2 * 3 * 4
V g_read_deltas
V g_mi_row
V g_mi_col
V g_mi_size
V g_bw4
V g_bh4
V g_has_chroma
V g_avail_u
V g_avail_l
V g_avail_u_chroma
V g_avail_l_chroma
V g_skip
V g_segment_id
V g_is_lossless
V g_use_intrabc
V g_ymode
V g_uvmode
V g_angle_y
V g_angle_uv
V g_cfl_alpha_u
V g_cfl_alpha_v
V g_palette_size_y
V g_palette_size_uv
V g_palette_y, 16
V g_palette_u, 16
V g_palette_v, 16
V g_use_filter_intra
V g_filter_intra_mode
V g_tx_size
V g_mv, 4
V g_tx_type
V g_max_luma_w
V g_max_luma_h

; the frame's arrays (pointers into the arena)
V g_mi, 8                               ; mi_rows x mi_stride records
V g_mi_stride
V g_tx_types, 8                         ; bytes at MI resolution
V g_lf_tx, 3 * 8                        ; transform size at each 4x4 of a plane
V g_above_level, 3 * 8
V g_above_dc, 3 * 8
V g_left_level, 3 * 8
V g_left_dc, 3 * 8
V g_above_pal, 2 * 8                    ; 8 words per column
V g_left_pal, 2 * 8                     ; 8 words per row of a superblock
V g_cdef_idx, 8                         ; a signed byte per 64x64
V g_cdef_stride
V g_lr_units, 3 * 8
V g_lr_cols, 3 * 4
V g_lr_rows, 3 * 4
V g_plane, 3 * 8                        ; 16-bit samples
V g_stride, 3 * 4                       ; in samples
V g_plane_w, 3 * 4                      ; decoded size, a multiple of 8
V g_plane_h, 3 * 4

section .text
