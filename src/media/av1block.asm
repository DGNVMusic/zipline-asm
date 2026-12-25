; AV1 tiles, partitions and blocks (specification 5.11): everything read for a
; block before its coefficients.

%include "macros.inc"
%include "media.inc"
%include "av1.inc"

extern av1_symbol, av1_bool, av1_literal, m_fail
extern av1_residual, av1_predict_intrabc, av1_find_dv
extern t_Partition_Subsize, t_Num_4x4_Blocks_Wide, t_Num_4x4_Blocks_High
extern t_Mi_Width_Log2, t_Mi_Height_Log2, t_Max_Tx_Size_Rect, t_Max_Tx_Depth
extern t_Split_Tx_Size, t_Tx_Width, t_Tx_Height, t_Subsampled_Size
extern t_Palette_Color_Context, t_Size_Group

section .rodata
intra_mode_context: db 0, 1, 2, 3, 4, 4, 4, 4, 3, 0, 1, 2, 0
wiener_mid:     dd 3, -7, 15
wiener_min:     dd -5, -23, -17
wiener_max:     dd 10, 8, 46
wiener_k:       dd 1, 2, 3
sgr_mid:        dd -32, 31
sgr_min:        dd -96, -32
sgr_max:        dd 31, 95
extern t_Sgr_Params
color_cdfs:     dd CDF_PALETTE_SIZE_2_Y_COLOR, CDF_PALETTE_SIZE_2_UV_COLOR
                dd CDF_PALETTE_SIZE_3_Y_COLOR, CDF_PALETTE_SIZE_3_UV_COLOR
                dd CDF_PALETTE_SIZE_4_Y_COLOR, CDF_PALETTE_SIZE_4_UV_COLOR
                dd CDF_PALETTE_SIZE_5_Y_COLOR, CDF_PALETTE_SIZE_5_UV_COLOR
                dd CDF_PALETTE_SIZE_6_Y_COLOR, CDF_PALETTE_SIZE_6_UV_COLOR
                dd CDF_PALETTE_SIZE_7_Y_COLOR, CDF_PALETTE_SIZE_7_UV_COLOR
                dd CDF_PALETTE_SIZE_8_Y_COLOR, CDF_PALETTE_SIZE_8_UV_COLOR

section .bss
palette_cache:  resw 16
cache_n:        resd 1
color_order:    resb 8
color_hash:     resd 1
dv_pred:        resw 2

section .text

; -- small things ------------------------------------------------------------------

; mi_at(edi = row, esi = column) -> rax, the block record there. Keeps all else.
%macro MI_AT 2                          ; row and column registers or memory
    mov eax, %1
    imul eax, [g_mi_stride]
    add eax, %2
    imul rax, rax, MI_BYTES
    add rax, [g_mi]
%endmacro

; the record of the block above (rax) / to the left of the current one
%macro MI_ABOVE 0
    mov eax, [g_mi_row]
    dec eax
    imul eax, [g_mi_stride]
    add eax, [g_mi_col]
    imul rax, rax, MI_BYTES
    add rax, [g_mi]
%endmacro
%macro MI_LEFT 0
    mov eax, [g_mi_row]
    imul eax, [g_mi_stride]
    add eax, [g_mi_col]
    dec eax
    imul rax, rax, MI_BYTES
    add rax, [g_mi]
%endmacro

; SYM table, alphabet, index-register: reads a symbol with the index'th
; distribution of the table
%macro SYM 3
    mov eax, %3
    imul eax, eax, (%2 + 1) * 2     ; N - 1 values, a 0 and the count
    lea rdi, [g_cdf + %1]
    add rdi, rax
    mov esi, %2
    call av1_symbol
%endmacro
%macro SYM1 2
    lea rdi, [g_cdf + %1]
    mov esi, %2
    call av1_symbol
%endmacro
%macro LITERAL 1
    mov edi, %1
    call av1_literal
%endmacro

; is_inside(edi = row, esi = column) -> eax
is_inside:
    xor eax, eax
    cmp esi, [g_mi_col_start]
    jl .no
    cmp esi, [g_mi_col_end]
    jge .no
    cmp edi, [g_mi_row_start]
    jl .no
    cmp edi, [g_mi_row_end]
    jge .no
    inc eax
.no:
    ret

; ns(edi = n) -> eax: a non-symmetric number read with equal odds
ns_literal:
    push rbx
    push r12
    push r13
    mov ebx, edi
    bsr r12d, edi
    inc r12d
    mov ecx, r12d
    mov r13d, 1
    shl r13d, cl
    sub r13d, ebx                   ; m
    lea edi, [r12 - 1]
    call av1_literal
    cmp eax, r13d
    jb .done
    mov ebx, eax
    LITERAL 1
    lea eax, [rax + rbx * 2]
    sub eax, r13d
.done:
    pop r13
    pop r12
    pop rbx
    ret

; -- the tile ----------------------------------------------------------------------

clear_tile_context:
    xor ebx, ebx
.plane:
    mov rdi, [g_above_level + rbx * 8]
    mov ecx, [g_mi_cols]
    add ecx, 64
    xor eax, eax
    rep stosb
    mov rdi, [g_above_dc + rbx * 8]
    mov ecx, [g_mi_cols]
    add ecx, 64
    rep stosb
    inc ebx
    cmp ebx, [g_planes]
    jb .plane
    ret

clear_left_context:
    xor ebx, ebx
.plane:
    mov rdi, [g_left_level + rbx * 8]
    mov ecx, [g_mi_rows]
    add ecx, 64
    xor eax, eax
    rep stosb
    mov rdi, [g_left_dc + rbx * 8]
    mov ecx, [g_mi_rows]
    add ecx, 64
    rep stosb
    inc ebx
    cmp ebx, [g_planes]
    jb .plane
    ret

; av1_decode_tile(): the tile between g_mi_row_start.. and g_mi_col_start..
FUNC av1_decode_tile
    push rbx
    push r12
    push r13
    push r14
    push r15
    call clear_tile_context
    xor eax, eax
    mov [g_delta_lf], rax
    mov [g_delta_lf + 8], rax
    xor ebx, ebx
.references:
    mov eax, [sgr_mid]
    mov [g_ref_sgr_xqd + rbx * 8], eax
    mov eax, [sgr_mid + 4]
    mov [g_ref_sgr_xqd + rbx * 8 + 4], eax
    imul edi, ebx, 24
    xor ecx, ecx
.wiener:
    mov eax, [wiener_mid + rcx * 4]
    mov [g_ref_wiener + rdi + rcx * 4], eax
    mov [g_ref_wiener + rdi + rcx * 4 + 12], eax
    inc ecx
    cmp ecx, 3
    jb .wiener
    inc ebx
    cmp ebx, 3
    jb .references

    mov r14d, 16                    ; sbSize4
    mov r15d, BLOCK_64X64
    cmp dword [g_sb128], 0
    je .rows
    mov r14d, 32
    mov r15d, BLOCK_128X128
.rows:
    mov r12d, [g_mi_row_start]
.row:
    cmp r12d, [g_mi_row_end]
    jge .done
    call clear_left_context
    mov r13d, [g_mi_col_start]
.column:
    cmp r13d, [g_mi_col_end]
    jge .next_row
    mov eax, [g_delta_q_present]
    mov [g_read_deltas], eax
    mov edi, r12d
    mov esi, r13d
    call clear_cdef
    mov edi, r12d
    mov esi, r13d
    mov edx, r14d
    call clear_block_decoded
    mov edi, r12d
    mov esi, r13d
    mov edx, r14d
    call read_lr
    mov edi, r12d
    mov esi, r13d
    mov edx, r15d
    call decode_partition
    add r13d, r14d
    jmp .column
.next_row:
    add r12d, r14d
    jmp .row
.done:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; clear_cdef(edi = row, esi = column)
clear_cdef:
    mov eax, edi
    shr eax, 4
    imul eax, [g_cdef_stride]
    shr esi, 4
    add eax, esi
    add rax, [g_cdef_idx]
    mov byte [rax], -1
    cmp dword [g_sb128], 0
    je .done
    mov byte [rax + 1], -1
    mov ecx, [g_cdef_stride]
    mov byte [rax + rcx], -1
    mov byte [rax + rcx + 1], -1
.done:
    ret

; clear_block_decoded(edi = row, esi = column, edx = sbSize4)
clear_block_decoded:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r14d, edi
    mov r15d, esi
    mov r13d, edx
    xor ebx, ebx                    ; plane
.plane:
    xor ecx, ecx
    xor edx, edx
    test ebx, ebx
    jz .sub
    mov ecx, [g_sub_x]
    mov edx, [g_sub_y]
.sub:
    mov r8d, [g_mi_col_end]
    sub r8d, r15d
    sar r8d, cl                     ; sbWidth4
    mov r10d, r13d
    sar r10d, cl                    ; columns of the plane
    mov ecx, edx
    mov r9d, [g_mi_row_end]
    sub r9d, r14d
    sar r9d, cl                     ; sbHeight4
    mov r11d, r13d
    sar r11d, cl                    ; rows
    imul edi, ebx, 35 * 35
    lea rdi, [g_block_decoded + rdi + 35 + 1]
    mov esi, -1                     ; y
.y:
    mov eax, -1                     ; x
.x:
    xor edx, edx
    test esi, esi
    jns .not_above
    cmp eax, r8d
    jge .store
    mov edx, 1
    jmp .store
.not_above:
    test eax, eax
    jns .store
    cmp esi, r9d
    jge .store
    mov edx, 1
.store:
    imul ecx, esi, 35
    add ecx, eax
    movsxd rcx, ecx
    mov [rdi + rcx], dl
    inc eax
    cmp eax, r10d
    jle .x
    inc esi
    cmp esi, r11d
    jle .y
    imul ecx, r11d, 35
    movsxd rcx, ecx
    mov byte [rdi + rcx - 1], 0
    inc ebx
    cmp ebx, [g_planes]
    jb .plane
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; -- loop restoration coefficients --------------------------------------------------

; read_lr(edi = row, esi = column, edx = sbSize4)
read_lr:
    cmp dword [g_allow_intrabc], 0
    jne .none
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 32
    mov [rsp], edi                  ; r
    mov [rsp + 4], esi              ; c
    mov [rsp + 8], edx              ; size
    xor ebx, ebx                    ; plane
.plane:
    cmp dword [g_lr_type + rbx * 4], RESTORE_NONE
    je .next
    xor r8d, r8d                    ; subX
    xor r9d, r9d                    ; subY
    test ebx, ebx
    jz .sub
    mov r8d, [g_sub_x]
    mov r9d, [g_sub_y]
.sub:
    ; unit rows covered by the superblock
    mov r10d, [g_lr_size + rbx * 4]
    mov ecx, r9d
    mov r11d, 4
    shr r11d, cl                    ; MI_SIZE >> subY
    mov eax, [rsp]
    imul eax, r11d
    lea eax, [rax + r10 - 1]
    xor edx, edx
    div r10d
    mov r12d, eax                   ; unitRowStart
    mov eax, [rsp]
    add eax, [rsp + 8]
    imul eax, r11d
    lea eax, [rax + r10 - 1]
    xor edx, edx
    div r10d
    cmp eax, [g_lr_rows + rbx * 4]
    cmova eax, [g_lr_rows + rbx * 4]
    mov r13d, eax                   ; unitRowEnd
    ; unit columns
    mov ecx, r8d
    mov r11d, 4
    shr r11d, cl                    ; numerator
    mov ecx, r10d                   ; denominator
    cmp dword [g_use_superres], 0
    je .columns
    imul r11d, [g_superres_denom]
    shl ecx, 3
.columns:
    mov eax, [rsp + 4]
    imul eax, r11d
    lea eax, [rax + rcx - 1]
    xor edx, edx
    div ecx
    mov r14d, eax                   ; unitColStart
    mov eax, [rsp + 4]
    add eax, [rsp + 8]
    imul eax, r11d
    lea eax, [rax + rcx - 1]
    xor edx, edx
    div ecx
    cmp eax, [g_lr_cols + rbx * 4]
    cmova eax, [g_lr_cols + rbx * 4]
    mov r15d, eax                   ; unitColEnd
.unit_row:
    cmp r12d, r13d
    jae .next
    mov [rsp + 12], r14d
.unit_col:
    mov eax, [rsp + 12]
    cmp eax, r15d
    jae .unit_row_next
    mov eax, r12d
    imul eax, [g_lr_cols + rbx * 4]
    add eax, [rsp + 12]
    imul rax, rax, LRU_BYTES
    add rax, [g_lr_units + rbx * 8]
    mov rdi, rax
    mov esi, ebx
    call read_lr_unit
    inc dword [rsp + 12]
    jmp .unit_col
.unit_row_next:
    inc r12d
    jmp .unit_row
.next:
    inc ebx
    cmp ebx, [g_planes]
    jb .plane
    add rsp, 32
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
.none:
    ret

; read_lr_unit(rdi = the unit, esi = plane)
read_lr_unit:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov rbx, rdi
    mov r12d, esi
    mov eax, [g_lr_type + r12 * 4]
    cmp eax, RESTORE_WIENER
    jne .not_wiener
    SYM1 CDF_USE_WIENER, 2
    test eax, eax
    jz .type
    mov eax, RESTORE_WIENER
    jmp .type
.not_wiener:
    cmp eax, RESTORE_SGRPROJ
    jne .switchable
    SYM1 CDF_USE_SGRPROJ, 2
    test eax, eax
    jz .type
    mov eax, RESTORE_SGRPROJ
    jmp .type
.switchable:
    SYM1 CDF_RESTORATION_TYPE, 3
.type:
    mov [rbx + LRU_TYPE], al
    cmp eax, RESTORE_WIENER
    je .wiener
    cmp eax, RESTORE_SGRPROJ
    je .sgrproj
    jmp .done
.wiener:
    xor r13d, r13d                  ; pass
.pass:
    xor r14d, r14d                  ; coefficient
    test r12d, r12d
    jz .coeff
    mov r14d, 1
    imul eax, r13d, 6
    mov word [rbx + LRU_WIENER + rax], 0
.coeff:
    imul r15d, r12d, 6
    imul eax, r13d, 3
    add r15d, eax
    add r15d, r14d                  ; index into g_ref_wiener
    mov edi, [wiener_min + r14 * 4]
    mov esi, [wiener_max + r14 * 4]
    inc esi
    mov edx, [wiener_k + r14 * 4]
    mov ecx, [g_ref_wiener + r15 * 4]
    call signed_subexp
    mov [g_ref_wiener + r15 * 4], eax
    imul ecx, r13d, 3
    add ecx, r14d
    mov [rbx + LRU_WIENER + rcx * 2], ax
    inc r14d
    cmp r14d, 3
    jb .coeff
    inc r13d
    cmp r13d, 2
    jb .pass
    jmp .done
.sgrproj:
    LITERAL 4
    mov [rbx + LRU_SGRSET], al
    shl eax, 3                      ; 4 words a set
    lea r15d, [rax]
    xor r13d, r13d                  ; i
.xqd:
    lea ecx, [r15 + r13 * 4]
    movzx eax, word [t_Sgr_Params + rcx]    ; radius
    lea r14d, [r12 * 2 + r13]       ; index into g_ref_sgr_xqd
    test eax, eax
    jz .no_radius
    mov edi, [sgr_min + r13 * 4]
    mov esi, [sgr_max + r13 * 4]
    inc esi
    mov edx, 4                      ; SGRPROJ_PRJ_SUBEXP_K
    mov ecx, [g_ref_sgr_xqd + r14 * 4]
    call signed_subexp
    jmp .store_xqd
.no_radius:
    xor eax, eax
    cmp r13d, 1
    jne .store_xqd
    mov eax, 1 << 7
    sub eax, [g_ref_sgr_xqd + r12 * 8]
    mov ecx, -32
    cmp eax, ecx
    cmovl eax, ecx
    mov ecx, 95
    cmp eax, ecx
    cmovg eax, ecx
.store_xqd:
    mov [rbx + LRU_XQD + r13 * 2], ax
    mov [g_ref_sgr_xqd + r14 * 4], eax
    inc r13d
    cmp r13d, 2
    jb .xqd
.done:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; signed_subexp(edi = low, esi = high, edx = k, ecx = reference) -> eax
; (decode_signed_subexp_with_ref_bool)
signed_subexp:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov ebx, edi                    ; low
    mov r12d, esi
    sub r12d, edi                   ; mx
    mov r13d, ecx
    sub r13d, edi                   ; r
    ; decode_subexp_bool(mx, k): r14d i, r15d mk
    mov r14d, edx                   ; k
    push rdx
    xor r15d, r15d
    xor edx, edx                    ; i
.step:
    mov ecx, r14d
    test edx, edx
    jz .b2
    lea ecx, [r14 + rdx - 1]
.b2:
    mov eax, 1
    shl eax, cl                     ; a
    lea esi, [rax + rax * 2]
    add esi, r15d
    cmp r12d, esi
    jg .more
    mov edi, r12d
    sub edi, r15d
    push rdx
    call ns_literal
    pop rdx
    add eax, r15d
    jmp .have
.more:
    push rax
    push rcx
    push rdx
    LITERAL 1
    test eax, eax
    pop rdx
    pop rcx
    pop rax
    jz .last
    inc edx
    add r15d, eax
    jmp .step
.last:
    push rdx
    LITERAL ecx
    pop rdx
    add eax, r15d
.have:
    pop rdx
    ; inverse_recenter around r, from whichever end is nearer
    mov ecx, r13d                   ; r
    lea edx, [rcx * 2]
    cmp edx, r12d
    jle .near
    lea ecx, [r12 - 1]
    sub ecx, r13d
.near:
    ; inverse_recenter(ecx, eax)
    lea edx, [rcx * 2]
    cmp eax, edx
    jg .done_recenter               ; v > 2r: v itself
    test eax, 1
    jz .even
    inc eax
    shr eax, 1
    neg eax
    add eax, ecx
    jmp .done_recenter
.even:
    shr eax, 1
    add eax, ecx
.done_recenter:
    lea edx, [r13 * 2]
    cmp edx, r12d
    jle .result
    mov edx, r12d
    dec edx
    sub edx, eax
    mov eax, edx
.result:
    add eax, ebx
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; -- partitions ----------------------------------------------------------------------

; decode_partition(edi = row, esi = column, edx = block size)
decode_partition:
    cmp edi, [g_mi_rows]
    jge .none
    cmp esi, [g_mi_cols]
    jge .none
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    sub rsp, 40
    ; r12d row, r13d column, r14d size, r15d half
    mov r12d, edi
    mov r13d, esi
    mov r14d, edx
    movzx r15d, byte [t_Num_4x4_Blocks_Wide + r14]
    shr r15d, 1
    ; hasRows, hasCols
    lea eax, [r12 + r15]
    cmp eax, [g_mi_rows]
    setl byte [rsp]
    lea eax, [r13 + r15]
    cmp eax, [g_mi_cols]
    setl byte [rsp + 1]
    xor ebx, ebx                    ; partition
    cmp r14d, BLOCK_8X8
    jb .chosen
    ; the context
    xor ebp, ebp
    movzx edx, byte [t_Mi_Width_Log2 + r14]   ; bsl
    mov [rsp + 4], edx
    lea edi, [r12 - 1]
    mov esi, r13d
    call is_inside
    test eax, eax
    jz .no_above
    lea edi, [r12 - 1]
    MI_AT edi, r13d
    movzx eax, byte [rax + MI_SIZE_F]
    movzx eax, byte [t_Mi_Width_Log2 + rax]
    cmp eax, [rsp + 4]
    jge .no_above
    inc ebp
.no_above:
    mov edi, r12d
    lea esi, [r13 - 1]
    call is_inside
    test eax, eax
    jz .no_left
    lea esi, [r13 - 1]
    MI_AT r12d, esi
    movzx eax, byte [rax + MI_SIZE_F]
    movzx eax, byte [t_Mi_Height_Log2 + rax]
    cmp eax, [rsp + 4]
    jge .no_left
    add ebp, 2
.no_left:
    ; the distribution of this size
    mov eax, [rsp + 4]
    mov ecx, CDF_PARTITION_W8
    mov edx, CDF_PARTITION_W8_STRIDE
    mov esi, 4
    cmp eax, 1
    je .table
    mov ecx, CDF_PARTITION_W16
    mov edx, CDF_PARTITION_W16_STRIDE
    mov esi, 10
    cmp eax, 2
    je .table
    mov ecx, CDF_PARTITION_W32
    cmp eax, 3
    je .table
    mov ecx, CDF_PARTITION_W64
    cmp eax, 4
    je .table
    mov ecx, CDF_PARTITION_W128
    mov edx, CDF_PARTITION_W128_STRIDE
    mov esi, 8
.table:
    imul edx, ebp
    add edx, ecx
    lea rdi, [g_cdf]
    add rdi, rdx
    cmp byte [rsp], 0
    je .no_rows
    cmp byte [rsp + 1], 0
    je .split_or_vert
    call av1_symbol
    mov ebx, eax
    jmp .chosen
.no_rows:
    cmp byte [rsp + 1], 0
    je .split
    ; split_or_horz: VERT, SPLIT, HORZ_A, VERT_A, VERT_B and VERT_4
    mov ebp, (1 << 2) | (1 << 3) | (1 << 4) | (1 << 6) | (1 << 7)
    mov eax, 1 << 9
    jmp .either
.split_or_vert:
    ; HORZ, SPLIT, HORZ_A, HORZ_B, VERT_A and HORZ_4
    mov ebp, (1 << 1) | (1 << 3) | (1 << 4) | (1 << 5) | (1 << 6)
    mov eax, 1 << 8
.either:
    cmp r14d, BLOCK_128X128
    je .gather
    or ebp, eax
.gather:
    xor edx, edx                    ; psum
    mov ecx, 1
.symbol:
    bt ebp, ecx
    jnc .skip_symbol
    movzx eax, word [rdi + rcx * 2 - 2]
    add edx, eax
    movzx eax, word [rdi + rcx * 2]
    sub edx, eax
.skip_symbol:
    inc ecx
    cmp ecx, esi
    jb .symbol
    mov [rsp + 8], dx
    mov dword [rsp + 10], 0
    lea rdi, [rsp + 8]
    mov esi, 2
    call av1_symbol
    test eax, eax
    jnz .split
    mov ebx, 1                      ; HORZ
    cmp byte [rsp + 1], 0
    jne .chosen
    mov ebx, 2                      ; VERT
    jmp .chosen
.split:
    mov ebx, 3
.chosen:
    ; subSize and splitSize
    imul eax, ebx, 22
    movzx ebp, byte [t_Partition_Subsize + rax + r14]   ; subSize
    movzx eax, byte [t_Partition_Subsize + 3 * 22 + r14]
    mov [rsp + 12], eax             ; splitSize
    lea eax, [r15]
    shr eax, 1
    mov [rsp + 16], eax             ; quarter
%macro BLOCK 3                          ; row, column, size
    mov edi, %1
    mov esi, %2
    mov edx, %3
    call decode_block
%endmacro
    cmp ebx, 3
    je .p_split
    ja .others
    BLOCK r12d, r13d, ebp
    cmp ebx, 1
    jb .out
    je .p_horz
    cmp byte [rsp + 1], 0
    je .out
    lea eax, [r13 + r15]
    BLOCK r12d, eax, ebp
    jmp .out
.p_horz:
    cmp byte [rsp], 0
    je .out
    lea eax, [r12 + r15]
    BLOCK eax, r13d, ebp
    jmp .out
.p_split:
    mov edi, r12d
    mov esi, r13d
    mov edx, ebp
    call decode_partition
    mov edi, r12d
    lea esi, [r13 + r15]
    mov edx, ebp
    call decode_partition
    lea edi, [r12 + r15]
    mov esi, r13d
    mov edx, ebp
    call decode_partition
    lea edi, [r12 + r15]
    lea esi, [r13 + r15]
    mov edx, ebp
    call decode_partition
    jmp .out
.others:
    cmp ebx, 5
    je .p_horz_b
    ja .others2
    ; HORZ_A
    BLOCK r12d, r13d, [rsp + 12]
    lea eax, [r13 + r15]
    BLOCK r12d, eax, [rsp + 12]
    lea eax, [r12 + r15]
    BLOCK eax, r13d, ebp
    jmp .out
.p_horz_b:
    BLOCK r12d, r13d, ebp
    lea eax, [r12 + r15]
    BLOCK eax, r13d, [rsp + 12]
    lea eax, [r12 + r15]
    lea ecx, [r13 + r15]
    BLOCK eax, ecx, [rsp + 12]
    jmp .out
.others2:
    cmp ebx, 7
    je .p_vert_b
    ja .fours
    ; VERT_A
    BLOCK r12d, r13d, [rsp + 12]
    lea eax, [r12 + r15]
    BLOCK eax, r13d, [rsp + 12]
    lea eax, [r13 + r15]
    BLOCK r12d, eax, ebp
    jmp .out
.p_vert_b:
    BLOCK r12d, r13d, ebp
    lea eax, [r13 + r15]
    BLOCK r12d, eax, [rsp + 12]
    lea eax, [r12 + r15]
    lea ecx, [r13 + r15]
    BLOCK eax, ecx, [rsp + 12]
    jmp .out
.fours:
    xor r14d, r14d                  ; which quarter
.quarter:
    mov eax, [rsp + 16]
    imul eax, r14d
    cmp ebx, 8
    jne .vertical
    add eax, r12d
    cmp r14d, 3
    jne .h4
    cmp eax, [g_mi_rows]
    jge .out
.h4:
    BLOCK eax, r13d, ebp
    jmp .quarter_next
.vertical:
    add eax, r13d
    cmp r14d, 3
    jne .v4
    cmp eax, [g_mi_cols]
    jge .out
.v4:
    BLOCK r12d, eax, ebp
.quarter_next:
    inc r14d
    cmp r14d, 4
    jb .quarter
.out:
    add rsp, 40
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
.none:
    ret

; -- one block -------------------------------------------------------------------------

; decode_block(edi = row, esi = column, edx = size)
decode_block:
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    sub rsp, 8
    mov [g_mi_row], edi
    mov [g_mi_col], esi
    mov [g_mi_size], edx
    movzx r12d, byte [t_Num_4x4_Blocks_Wide + rdx]
    movzx r13d, byte [t_Num_4x4_Blocks_High + rdx]
    mov [g_bw4], r12d
    mov [g_bh4], r13d
    ; HasChroma
    xor eax, eax
    cmp dword [g_planes], 1
    je .chroma_known
    ; some shapes have no chroma block: 4:2:2 cannot halve only the width of
    ; a tall one
    mov eax, edx
    mov ecx, [g_sub_x]
    lea eax, [rax * 2 + rcx]
    mov ecx, [g_sub_y]
    lea eax, [rax * 2 + rcx]
    cmp byte [t_Subsampled_Size + rax], 22  ; BLOCK_INVALID
    je m_fail
    xor eax, eax
    cmp r13d, 1
    jne .width
    cmp dword [g_sub_y], 0
    je .width
    test edi, 1
    jz .chroma_known
.width:
    cmp r12d, 1
    jne .has
    cmp dword [g_sub_x], 0
    je .has
    test esi, 1
    jz .chroma_known
.has:
    mov eax, 1
.chroma_known:
    mov [g_has_chroma], eax

    mov edi, [g_mi_row]
    dec edi
    mov esi, [g_mi_col]
    call is_inside
    mov [g_avail_u], eax
    mov [g_avail_u_chroma], eax
    mov edi, [g_mi_row]
    mov esi, [g_mi_col]
    dec esi
    call is_inside
    mov [g_avail_l], eax
    mov [g_avail_l_chroma], eax
    cmp dword [g_has_chroma], 0
    je .no_chroma
    cmp dword [g_sub_y], 0
    je .chroma_left
    cmp r13d, 1
    jne .chroma_left
    mov edi, [g_mi_row]
    sub edi, 2
    mov esi, [g_mi_col]
    call is_inside
    mov [g_avail_u_chroma], eax
.chroma_left:
    cmp dword [g_sub_x], 0
    je .info
    cmp r12d, 1
    jne .info
    mov edi, [g_mi_row]
    mov esi, [g_mi_col]
    sub esi, 2
    call is_inside
    mov [g_avail_l_chroma], eax
    jmp .info
.no_chroma:
    mov dword [g_avail_u_chroma], 0
    mov dword [g_avail_l_chroma], 0
.info:
    call mode_info
    call palette_tokens
    call read_block_tx_size
    cmp dword [g_skip], 0
    je .store
    call reset_block_context
.store:
    ; the record of the block, at every 4x4 it covers
    xor r14d, r14d                  ; y
.row:
    mov eax, [g_mi_row]
    add eax, r14d
    imul eax, [g_mi_stride]
    add eax, [g_mi_col]
    imul rax, rax, MI_BYTES
    add rax, [g_mi]
    xor r15d, r15d                  ; x
.cell:
    mov ecx, [g_mi_size]
    mov [rax + MI_SIZE_F], cl
    mov ecx, [g_ymode]
    mov [rax + MI_YMODE], cl
    cmp dword [g_has_chroma], 0
    je .no_uv
    mov ecx, [g_uvmode]
    mov [rax + MI_UVMODE], cl
.no_uv:
    mov ecx, [g_segment_id]
    mov [rax + MI_SEGID], cl
    mov ecx, [g_skip]
    mov [rax + MI_SKIP], cl
    mov ecx, [g_use_intrabc]
    mov [rax + MI_INTRABC], cl
    mov ecx, [g_tx_size]
    mov [rax + MI_TXSIZE], cl
    mov ecx, [g_palette_size_y]
    mov [rax + MI_PALY], cl
    mov ecx, [g_palette_size_uv]
    mov [rax + MI_PALUV], cl
    mov ecx, [g_delta_lf]
    mov [rax + MI_DELTALF], cl
    mov ecx, [g_delta_lf + 4]
    mov [rax + MI_DELTALF + 1], cl
    mov ecx, [g_delta_lf + 8]
    mov [rax + MI_DELTALF + 2], cl
    mov ecx, [g_delta_lf + 12]
    mov [rax + MI_DELTALF + 3], cl
    mov ecx, [g_mv]
    mov [rax + MI_MV], ecx
    add rax, MI_BYTES
    inc r15d
    cmp r15d, r12d
    jb .cell
    inc r14d
    cmp r14d, r13d
    jb .row
    call store_palette

    cmp dword [g_use_intrabc], 0
    je .residual
    call av1_predict_intrabc
.residual:
    call av1_residual
    add rsp, 8
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

; keeps the block's palettes for the caches of the blocks below and to the right
store_palette:
    xor r8d, r8d                    ; plane: Y, then U
.plane:
    mov eax, [g_palette_size_y]
    test r8d, r8d
    jz .size
    mov eax, [g_palette_size_uv]
.size:
    test eax, eax
    jz .next
    movdqu xmm0, [g_palette_y]
    test r8d, r8d
    jz .colors
    movdqu xmm0, [g_palette_u]
.colors:
    mov ecx, [g_bw4]
    mov eax, [g_mi_col]
    shl eax, 4
    add rax, [g_above_pal + r8 * 8]
.above:
    movdqu [rax], xmm0
    add rax, 16
    dec ecx
    jnz .above
    mov ecx, [g_bh4]
    mov edx, [g_mi_row]
.left:
    mov eax, edx
    and eax, 31
    shl eax, 4
    add rax, [g_left_pal + r8 * 8]
    movdqu [rax], xmm0
    inc edx
    dec ecx
    jnz .left
.next:
    inc r8d
    cmp r8d, 2
    jb .plane
    ret

reset_block_context:
    push rbx
    mov r8d, 1
    cmp dword [g_has_chroma], 0
    je .count
    mov r8d, 3
.count:
    xor ebx, ebx                    ; plane
.plane:
    xor r9d, r9d
    xor r10d, r10d
    test ebx, ebx
    jz .sub
    mov r9d, [g_sub_x]
    mov r10d, [g_sub_y]
.sub:
    mov ecx, r9d
    mov edx, [g_mi_col]
    mov esi, edx
    add esi, [g_bw4]
    shr edx, cl
    shr esi, cl
.above:
    cmp edx, esi
    jae .rows
    mov rax, [g_above_level + rbx * 8]
    mov byte [rax + rdx], 0
    mov rax, [g_above_dc + rbx * 8]
    mov byte [rax + rdx], 0
    inc edx
    jmp .above
.rows:
    mov ecx, r10d
    mov edx, [g_mi_row]
    mov esi, edx
    add esi, [g_bh4]
    shr edx, cl
    shr esi, cl
.left:
    cmp edx, esi
    jae .next
    mov rax, [g_left_level + rbx * 8]
    mov byte [rax + rdx], 0
    mov rax, [g_left_dc + rbx * 8]
    mov byte [rax + rdx], 0
    inc edx
    jmp .left
.next:
    inc ebx
    cmp ebx, r8d
    jb .plane
    pop rbx
    ret

; -- mode information -----------------------------------------------------------------

mode_info:
    push rbx
    push rbp
    push r12
    mov dword [g_skip], 0
    cmp dword [g_seg_preskip], 0
    je .skip
    call intra_segment_id
.skip:
    ; read_skip
    cmp dword [g_seg_preskip], 0
    je .skip_symbol
    cmp dword [g_seg_enabled], 0
    je .skip_symbol
    mov eax, [g_segment_id]
    cmp byte [g_feature_enabled + rax * 8 + 6], 0
    je .skip_symbol
    mov dword [g_skip], 1
    jmp .skipped
.skip_symbol:
    xor ebx, ebx
    cmp dword [g_avail_u], 0
    je .skip_left
    MI_ABOVE
    movzx eax, byte [rax + MI_SKIP]
    add ebx, eax
.skip_left:
    cmp dword [g_avail_l], 0
    je .skip_read
    MI_LEFT
    movzx eax, byte [rax + MI_SKIP]
    add ebx, eax
.skip_read:
    SYM CDF_SKIP, 2, ebx
    mov [g_skip], eax
.skipped:
    cmp dword [g_seg_preskip], 0
    jne .cdef
    call intra_segment_id
.cdef:
    call read_cdef
    call read_delta_qindex
    call read_delta_lf
    mov dword [g_read_deltas], 0
    mov dword [g_use_intrabc], 0
    mov dword [g_mv], 0
    mov dword [g_use_filter_intra], 0
    mov dword [g_palette_size_y], 0
    mov dword [g_palette_size_uv], 0
    mov dword [g_angle_y], 0
    mov dword [g_angle_uv], 0
    cmp dword [g_allow_intrabc], 0
    je .intra
    SYM1 CDF_INTRABC, 2
    mov [g_use_intrabc], eax
    test eax, eax
    jz .intra
    mov dword [g_ymode], DC_PRED
    mov dword [g_uvmode], DC_PRED
    call av1_find_dv                ; -> ax the predicted row, dx the column
    mov [dv_pred], ax
    mov [dv_pred + 2], dx
    call read_mv
    jmp .out

.intra:
    xor ebx, ebx                    ; above's context
    xor ebp, ebp                    ; left's
    cmp dword [g_avail_u], 0
    je .left_mode
    MI_ABOVE
    movzx eax, byte [rax + MI_YMODE]
    movzx ebx, byte [intra_mode_context + rax]
.left_mode:
    cmp dword [g_avail_l], 0
    je .y_mode
    MI_LEFT
    movzx eax, byte [rax + MI_YMODE]
    movzx ebp, byte [intra_mode_context + rax]
.y_mode:
    lea ebx, [rbx + rbx * 4]
    add ebx, ebp
    SYM CDF_INTRA_FRAME_Y_MODE, 13, ebx
    mov [g_ymode], eax
    ; intra_angle_info_y
    cmp dword [g_mi_size], BLOCK_8X8
    jb .uv
    lea ecx, [rax - V_PRED]
    cmp ecx, D67_PRED - V_PRED
    ja .uv
    SYM CDF_ANGLE_DELTA, 7, ecx
    sub eax, 3
    mov [g_angle_y], eax
.uv:
    mov dword [g_uvmode], DC_PRED
    cmp dword [g_has_chroma], 0
    je .palette
    ; is chroma from luma offered?
    xor ebx, ebx
    mov eax, [g_mi_size]
    cmp dword [g_is_lossless], 0
    je .lossy_cfl
    mov ecx, [g_sub_x]
    lea ecx, [rax * 2 + rcx]
    mov edx, [g_sub_y]
    lea ecx, [rcx * 2 + rdx]
    cmp byte [t_Subsampled_Size + rcx], BLOCK_4X4
    sete bl
    jmp .uv_read
.lossy_cfl:
    cmp byte [t_Num_4x4_Blocks_Wide + rax], 8
    ja .uv_read
    cmp byte [t_Num_4x4_Blocks_High + rax], 8
    ja .uv_read
    mov ebx, 1
.uv_read:
    test ebx, ebx
    jz .no_cfl
    SYM CDF_UV_MODE_CFL_ALLOWED, 14, [g_ymode]
    jmp .uv_have
.no_cfl:
    SYM CDF_UV_MODE_CFL_NOT_ALLOWED, 13, [g_ymode]
.uv_have:
    mov [g_uvmode], eax
    cmp eax, UV_CFL_PRED
    jne .angle_uv
    ; read_cfl_alphas
    SYM1 CDF_CFL_SIGN, 8
    inc eax
    xor edx, edx
    mov ecx, 3
    div ecx
    mov ebx, eax                    ; signU
    mov ebp, edx                    ; signV
    mov dword [g_cfl_alpha_u], 0
    mov dword [g_cfl_alpha_v], 0
    test ebx, ebx
    jz .v_alpha
    lea ecx, [rbx + rbx * 2 - 3]
    add ecx, ebp
    SYM CDF_CFL_ALPHA, 16, ecx
    inc eax
    cmp ebx, 1
    jne .u_sign
    neg eax
.u_sign:
    mov [g_cfl_alpha_u], eax
.v_alpha:
    test ebp, ebp
    jz .angle_uv
    lea ecx, [rbp + rbp * 2 - 3]
    add ecx, ebx
    SYM CDF_CFL_ALPHA, 16, ecx
    inc eax
    cmp ebp, 1
    jne .v_sign
    neg eax
.v_sign:
    mov [g_cfl_alpha_v], eax
.angle_uv:
    cmp dword [g_mi_size], BLOCK_8X8
    jb .palette
    mov ecx, [g_uvmode]
    sub ecx, V_PRED
    cmp ecx, D67_PRED - V_PRED
    ja .palette
    SYM CDF_ANGLE_DELTA, 7, ecx
    sub eax, 3
    mov [g_angle_uv], eax
.palette:
    cmp dword [g_mi_size], BLOCK_8X8
    jb .filter
    mov eax, [g_mi_size]
    cmp byte [t_Num_4x4_Blocks_Wide + rax], 16
    ja .filter
    cmp byte [t_Num_4x4_Blocks_High + rax], 16
    ja .filter
    cmp dword [g_allow_sct], 0
    je .filter
    call palette_mode_info
.filter:
    cmp dword [g_enable_filter_intra], 0
    je .out
    cmp dword [g_ymode], DC_PRED
    jne .out
    cmp dword [g_palette_size_y], 0
    jne .out
    mov eax, [g_mi_size]
    cmp byte [t_Num_4x4_Blocks_Wide + rax], 8
    ja .out
    cmp byte [t_Num_4x4_Blocks_High + rax], 8
    ja .out
    SYM CDF_FILTER_INTRA, 2, eax
    mov [g_use_filter_intra], eax
    test eax, eax
    jz .out
    SYM1 CDF_FILTER_INTRA_MODE, 5
    mov [g_filter_intra_mode], eax
.out:
    pop r12
    pop rbp
    pop rbx
    ret

intra_segment_id:
    push rbx
    push rbp
    push r12
    mov dword [g_segment_id], 0
    cmp dword [g_seg_enabled], 0
    je .lossless
    ; read_segment_id: ebx above left, ebp above, r12d left
    mov ebx, -1
    mov ebp, -1
    mov r12d, -1
    cmp dword [g_avail_u], 0
    je .left
    MI_ABOVE
    movzx ebp, byte [rax + MI_SEGID]
    cmp dword [g_avail_l], 0
    je .left
    movzx ebx, byte [rax - MI_BYTES + MI_SEGID]
.left:
    cmp dword [g_avail_l], 0
    je .pred
    MI_LEFT
    movzx r12d, byte [rax + MI_SEGID]
.pred:
    ; edi = the prediction
    cmp ebp, -1
    jne .have_above
    xor edi, edi
    cmp r12d, -1
    je .got
    mov edi, r12d
    jmp .got
.have_above:
    mov edi, ebp
    cmp r12d, -1
    je .got
    cmp ebx, ebp
    cmovne edi, r12d
.got:
    mov [g_segment_id], edi
    cmp dword [g_skip], 0
    jne .lossless
    ; the context
    xor ecx, ecx
    test ebx, ebx
    js .symbol
    cmp ebx, ebp
    jne .some
    cmp ebx, r12d
    jne .some
    mov ecx, 2
    jmp .symbol
.some:
    mov ecx, 1
    cmp ebx, ebp
    je .symbol
    cmp ebx, r12d
    je .symbol
    cmp ebp, r12d
    je .symbol
    xor ecx, ecx
.symbol:
    mov r12d, edi                   ; pred
    SYM CDF_SEGMENT_ID, 8, ecx
    ; neg_deinterleave(diff = eax, ref = r12d, max = LastActiveSegId + 1)
    mov ecx, [g_last_active_seg]
    inc ecx
    test r12d, r12d
    jz .set
    lea edx, [rcx - 1]
    cmp r12d, edx
    jl .middle
    sub ecx, eax
    dec ecx
    mov eax, ecx
    jmp .set
.middle:
    lea edx, [r12 * 2]
    cmp edx, ecx
    jge .upper
    cmp eax, edx
    jg .set
    jmp .alternate
.upper:
    mov edx, ecx
    sub edx, r12d
    dec edx
    add edx, edx
    cmp eax, edx
    jg .high
.alternate:
    test eax, 1
    jz .below
    inc eax
    shr eax, 1
    add eax, r12d
    jmp .set
.below:
    shr eax, 1
    neg eax
    add eax, r12d
    jmp .set
.high:
    sub ecx, eax
    dec ecx
    mov eax, ecx
.set:
    cmp eax, 7
    jbe .in_range
    xor eax, eax
.in_range:
    mov [g_segment_id], eax
.lossless:
    mov eax, [g_segment_id]
    movzx eax, byte [g_lossless + rax]
    mov [g_is_lossless], eax
    pop r12
    pop rbp
    pop rbx
    ret

read_cdef:
    mov eax, [g_skip]
    or eax, [g_coded_lossless]
    or eax, [g_allow_intrabc]
    jnz .out
    cmp dword [g_enable_cdef], 0
    je .out
    push rbx
    mov eax, [g_mi_row]
    and eax, -16
    shr eax, 4
    imul eax, [g_cdef_stride]
    mov ecx, [g_mi_col]
    and ecx, -16
    shr ecx, 4
    add eax, ecx
    mov ebx, eax
    add rbx, [g_cdef_idx]
    cmp byte [rbx], -1
    jne .done
    LITERAL dword [g_cdef_bits]
    mov [rbx], al
    cmp dword [g_bw4], 16
    jbe .tall
    mov [rbx + 1], al
.tall:
    cmp dword [g_bh4], 16
    jbe .done
    mov ecx, [g_cdef_stride]
    mov [rbx + rcx], al
    cmp dword [g_bw4], 16
    jbe .done
    mov [rbx + rcx + 1], al
.done:
    pop rbx
.out:
    ret

; ZF set when the block is a whole superblock that is skipped
whole_and_skipped:
    mov eax, BLOCK_64X64
    cmp dword [g_sb128], 0
    je .size
    mov eax, BLOCK_128X128
.size:
    cmp eax, [g_mi_size]
    jne .no
    cmp dword [g_skip], 1
    ret
.no:
    test eax, eax                   ; never zero
    ret

; delta(edi = 0) reads delta_q_abs or delta_lf_abs with its sign -> eax
; rdi = distribution
read_delta:
    push rbx
    mov esi, 4
    call av1_symbol
    cmp eax, 3                      ; DELTA_Q_SMALL, DELTA_LF_SMALL
    jne .have
    LITERAL 3
    inc eax
    mov ebx, eax
    LITERAL ebx
    mov ecx, ebx
    mov edx, 1
    shl edx, cl
    lea eax, [rax + rdx + 1]
.have:
    mov ebx, eax
    test ebx, ebx
    jz .done
    LITERAL 1
    test eax, eax
    jz .done
    neg ebx
.done:
    mov eax, ebx
    pop rbx
    ret

read_delta_qindex:
    call whole_and_skipped
    jz .out
    cmp dword [g_read_deltas], 0
    je .out
    lea rdi, [g_cdf + CDF_DELTA_Q]
    call read_delta
    test eax, eax
    jz .out
    mov ecx, [g_delta_q_res]
    shl eax, cl
    add eax, [g_current_q]
    mov ecx, 1
    cmp eax, ecx
    cmovl eax, ecx
    mov ecx, 255
    cmp eax, ecx
    cmovg eax, ecx
    mov [g_current_q], eax
.out:
    ret

read_delta_lf:
    call whole_and_skipped
    jz .out
    mov eax, [g_read_deltas]
    and eax, [g_delta_lf_present]
    jz .out
    push rbx
    push r12
    mov r12d, 1                     ; frameLfCount
    cmp dword [g_delta_lf_multi], 0
    je .count
    mov r12d, 4
    cmp dword [g_planes], 1
    jne .count
    mov r12d, 2
.count:
    xor ebx, ebx
.each:
    ; distribution 0 is the single one, 1..4 those of delta_lf_multi
    mov eax, ebx
    inc eax
    cmp dword [g_delta_lf_multi], 0
    jne .dist
    xor eax, eax
.dist:
    imul eax, eax, CDF_DELTA_LF_STRIDE
    lea rdi, [g_cdf + CDF_DELTA_LF]
    add rdi, rax
    call read_delta
    test eax, eax
    jz .next
    mov ecx, [g_delta_lf_res]
    shl eax, cl
    add eax, [g_delta_lf + rbx * 4]
    mov ecx, -63
    cmp eax, ecx
    cmovl eax, ecx
    mov ecx, 63
    cmp eax, ecx
    cmovg eax, ecx
    mov [g_delta_lf + rbx * 4], eax
.next:
    inc ebx
    cmp ebx, r12d
    jb .each
    pop r12
    pop rbx
.out:
    ret

; read_mv: the block copy's vector, the prediction in dv_pred, to g_mv
read_mv:
    push rbx
    push rbp
    push r12
    xor r12d, r12d                  ; the difference: row, column as words
    SYM1 CDF_MV_JOINT, 4
    mov ebx, eax                    ; 1: column only, 2: row only, 3: both
    cmp ebx, 2
    jb .column
    xor edi, edi
    call mv_component
    mov r12w, ax
.column:
    test ebx, 1
    jz .add
    mov edi, 1
    call mv_component
    shl eax, 16
    mov ecx, r12d
    and ecx, 0xffff
    or eax, ecx
    mov r12d, eax
.add:
    mov ax, [dv_pred]
    add ax, r12w
    mov [g_mv], ax
    shr r12d, 16
    mov ax, [dv_pred + 2]
    add ax, r12w
    mov [g_mv + 2], ax
    pop r12
    pop rbp
    pop rbx
    ret

; mv_component(edi = 0 row, 1 column) -> eax, for whole-pixel vectors
mv_component:
    push rbx
    push rbp
    push r12
    push r13
    push r14
    mov r12d, edi
    SYM CDF_MV_SIGN, 2, r12d
    mov r13d, eax                   ; sign
    SYM CDF_MV_CLASS, 11, r12d
    mov r14d, eax                   ; class
    test eax, eax
    jnz .large
    SYM CDF_MV_CLASS0_BIT, 2, r12d
    ; mag = ((bit << 3) | (3 << 1) | 1) + 1
    shl eax, 3
    or eax, 7
    inc eax
    jmp .signed
.large:
    xor ebx, ebx                    ; i
    xor ebp, ebp                    ; d
.bit:
    imul eax, r12d, 10
    add eax, ebx
    SYM CDF_MV_BIT, 2, eax
    mov ecx, ebx
    shl eax, cl
    or ebp, eax
    inc ebx
    cmp ebx, r14d
    jb .bit
    lea ecx, [r14 + 2]
    mov eax, 2                      ; CLASS0_SIZE
    shl eax, cl
    lea ecx, [rbp * 8 + 7]
    lea eax, [rax + rcx + 1]
.signed:
    test r13d, r13d
    jz .done
    neg eax
.done:
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

; -- palettes --------------------------------------------------------------------------

; get_palette_cache(edi = plane 0 or 1)
palette_get_cache:
    push rbx
    push rbp
    push r12
    push r13
    mov r12d, edi
    xor ebx, ebx                    ; aboveN
    xor ebp, ebp                    ; leftN
    mov eax, [g_mi_row]
    and eax, 15
    jz .left_n
    MI_ABOVE
    movzx ebx, byte [rax + MI_PALY + r12]
.left_n:
    cmp dword [g_avail_l], 0
    je .merge
    MI_LEFT
    movzx ebp, byte [rax + MI_PALY + r12]
.merge:
    mov eax, [g_mi_col]
    shl eax, 4
    mov rsi, [g_above_pal + r12 * 8]
    add rsi, rax                    ; the colours above
    mov eax, [g_mi_row]
    and eax, 31
    shl eax, 4
    mov rdi, [g_left_pal + r12 * 8]
    add rdi, rax                    ; and to the left
    xor ecx, ecx                    ; aboveIdx
    xor edx, edx                    ; leftIdx
    xor r8d, r8d                    ; n
    mov r9d, -1                     ; the last one taken
.next:
    cmp ecx, ebx
    jae .only_left
    cmp edx, ebp
    jae .only_above
    movzx eax, word [rsi + rcx * 2]
    movzx r10d, word [rdi + rdx * 2]
    cmp r10d, eax
    jae .take_above
    inc edx
    mov eax, r10d
    jmp .add
.take_above:
    inc ecx
    cmp r10d, eax
    jne .add
    inc edx
    jmp .add
.only_left:
    cmp edx, ebp
    jae .done
    movzx eax, word [rdi + rdx * 2]
    inc edx
    jmp .add
.only_above:
    movzx eax, word [rsi + rcx * 2]
    inc ecx
.add:
    cmp eax, r9d
    je .next
    mov [palette_cache + r8 * 2], ax
    inc r8d
    mov r9d, eax
    jmp .next
.done:
    mov [cache_n], r8d
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

; sort_colors(rdi = words, ecx = how many)
sort_colors:
    mov edx, 1
.outer:
    cmp edx, ecx
    jae .done
    movzx eax, word [rdi + rdx * 2]
    mov esi, edx
.shift:
    test esi, esi
    jz .place
    cmp [rdi + rsi * 2 - 2], ax
    jbe .place
    mov r8w, [rdi + rsi * 2 - 2]
    mov [rdi + rsi * 2], r8w
    dec esi
    jmp .shift
.place:
    mov [rdi + rsi * 2], ax
    inc edx
    jmp .outer
.done:
    ret

; CeilLog2(eax) -> eax
ceil_log2:
    cmp eax, 2
    jae .more
    xor eax, eax
    ret
.more:
    dec eax
    bsr eax, eax
    inc eax
    ret

; base_colors(rbx = destination words, ebp = size, r12d = plane 0 or 1):
; the cached and delta-coded colours of Y or U
base_colors:
    push r13
    push r14
    push r15
    mov edi, r12d
    call palette_get_cache
    xor r13d, r13d                  ; idx
    xor r14d, r14d                  ; i
.cache:
    cmp r14d, [cache_n]
    jae .cached
    cmp r13d, ebp
    jae .cached
    LITERAL 1
    test eax, eax
    jz .not_used
    mov ax, [palette_cache + r14 * 2]
    mov [rbx + r13 * 2], ax
    inc r13d
.not_used:
    inc r14d
    jmp .cache
.cached:
    cmp r13d, ebp
    jae .sort
    LITERAL dword [g_bitdepth]
    mov [rbx + r13 * 2], ax
    inc r13d
    cmp r13d, ebp
    jae .sort
    LITERAL 2
    mov r14d, [g_bitdepth]
    sub r14d, 3
    add r14d, eax                   ; paletteBits
.delta:
    cmp r13d, ebp
    jae .sort
    LITERAL r14d
    test r12d, r12d
    jnz .u_delta
    inc eax
.u_delta:
    movzx ecx, word [rbx + r13 * 2 - 2]
    add eax, ecx
    mov ecx, [g_bitdepth]
    mov edx, 1
    shl edx, cl
    lea ecx, [rdx - 1]
    cmp eax, ecx
    cmovg eax, ecx
    mov [rbx + r13 * 2], ax
    ; the range left above this colour
    sub edx, eax
    test r12d, r12d
    jnz .range
    dec edx
.range:
    mov eax, edx
    call ceil_log2
    cmp eax, r14d
    cmovl r14d, eax
    inc r13d
    jmp .delta
.sort:
    mov rdi, rbx
    mov ecx, ebp
    call sort_colors
    pop r15
    pop r14
    pop r13
    ret

palette_mode_info:
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    ; r13d = bsizeCtx
    mov eax, [g_mi_size]
    movzx r13d, byte [t_Mi_Width_Log2 + rax]
    movzx eax, byte [t_Mi_Height_Log2 + rax]
    lea r13d, [r13 + rax - 2]
    cmp dword [g_ymode], DC_PRED
    jne .uv
    xor ebx, ebx                    ; context
    cmp dword [g_avail_u], 0
    je .ctx_left
    MI_ABOVE
    cmp byte [rax + MI_PALY], 0
    je .ctx_left
    inc ebx
.ctx_left:
    cmp dword [g_avail_l], 0
    je .has_y
    MI_LEFT
    cmp byte [rax + MI_PALY], 0
    je .has_y
    inc ebx
.has_y:
    lea eax, [r13 + r13 * 2]
    add ebx, eax
    SYM CDF_PALETTE_Y_MODE, 2, ebx
    test eax, eax
    jz .uv
    SYM CDF_PALETTE_Y_SIZE, 7, r13d
    lea ebp, [rax + 2]
    mov [g_palette_size_y], ebp
    lea rbx, [g_palette_y]
    xor r12d, r12d
    call base_colors
.uv:
    cmp dword [g_has_chroma], 0
    je .done
    cmp dword [g_uvmode], DC_PRED
    jne .done
    xor ebx, ebx
    cmp dword [g_palette_size_y], 0
    setne bl
    SYM CDF_PALETTE_UV_MODE, 2, ebx
    test eax, eax
    jz .done
    SYM CDF_PALETTE_UV_SIZE, 7, r13d
    lea ebp, [rax + 2]
    mov [g_palette_size_uv], ebp
    lea rbx, [g_palette_u]
    mov r12d, 1
    call base_colors
    ; V
    LITERAL 1
    test eax, eax
    jz .v_direct
    LITERAL 2
    mov r14d, [g_bitdepth]
    sub r14d, 4
    add r14d, eax                   ; paletteBits
    LITERAL dword [g_bitdepth]
    mov [g_palette_v], ax
    mov r13d, 1
.v_delta:
    cmp r13d, ebp
    jae .done
    LITERAL r14d
    mov ebx, eax
    test eax, eax
    jz .v_value
    LITERAL 1
    test eax, eax
    jz .v_value
    neg ebx
.v_value:
    movzx eax, word [g_palette_v + r13 * 2 - 2]
    add eax, ebx
    mov ecx, [g_bitdepth]
    mov edx, 1
    shl edx, cl                     ; maxVal
    test eax, eax
    jns .v_low
    add eax, edx
.v_low:
    cmp eax, edx
    jl .v_high
    sub eax, edx
.v_high:
    xor ecx, ecx
    test eax, eax
    cmovs eax, ecx
    dec edx
    cmp eax, edx
    cmovg eax, edx
    mov [g_palette_v + r13 * 2], ax
    inc r13d
    jmp .v_delta
.v_direct:
    xor r13d, r13d
.v_each:
    LITERAL dword [g_bitdepth]
    mov [g_palette_v + r13 * 2], ax
    inc r13d
    cmp r13d, ebp
    jb .v_each
.done:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

; color_context(rdi = colour map, esi = row, edx = column, ecx = colours):
; color_order and color_hash of the specification's get_palette_color_context
color_context:
    push rbx
    sub rsp, 8                      ; the scores, a byte each
    mov qword [rsp], 0
    mov dword [color_order], 0x03020100
    mov dword [color_order + 4], 0x07060504
    imul eax, esi, 64
    add eax, edx
    movsxd rax, eax
    add rax, rdi                    ; the pixel
    test edx, edx
    jz .above
    movzx r8d, byte [rax - 1]
    add byte [rsp + r8], 2
    test esi, esi
    jz .above
    movzx r8d, byte [rax - 65]
    add byte [rsp + r8], 1
.above:
    test esi, esi
    jz .order
    movzx r8d, byte [rax - 64]
    add byte [rsp + r8], 2
.order:
    ; the three highest scores first, keeping the others in their order
    xor r8d, r8d                    ; i
.place:
    movzx r9d, byte [rsp + r8]      ; maxScore
    mov r10d, r8d                   ; maxIdx
    lea r11d, [r8 + 1]
.find:
    cmp r11d, ecx
    jge .found
    movzx eax, byte [rsp + r11]
    cmp eax, r9d
    jle .find_next
    mov r9d, eax
    mov r10d, r11d
.find_next:
    inc r11d
    jmp .find
.found:
    cmp r10d, r8d
    je .placed
    mov bl, [color_order + r10]
.shift:
    mov al, [rsp + r10 - 1]
    mov [rsp + r10], al
    mov al, [color_order + r10 - 1]
    mov [color_order + r10], al
    dec r10d
    cmp r10d, r8d
    jg .shift
    mov [rsp + r8], r9b
    mov [color_order + r8], bl
.placed:
    inc r8d
    cmp r8d, 3
    jb .place
    movzx eax, byte [rsp]
    movzx r8d, byte [rsp + 1]
    lea eax, [rax + r8 * 2]
    movzx r8d, byte [rsp + 2]
    lea eax, [rax + r8 * 2]
    mov [color_hash], eax
    add rsp, 8
    pop rbx
    ret

; color_map(rdi = map, esi = colours, edx = 0 Y | 1 UV); r12d, r13d the block's
; width and height, r14d, r15d what of it is on screen
color_map:
    push rbx
    push rbp
    sub rsp, 24
    mov rbp, rdi
    mov [rsp], esi                  ; n
    ; the distributions of this size
    lea eax, [rsi - 2]
    lea eax, [rax * 2 + rdx]
    mov eax, [color_cdfs + rax * 4]
    mov [rsp + 4], eax
    mov edi, esi
    call ns_literal
    mov [rbp], al
    mov ebx, 1                      ; the diagonal
.diagonal:
    lea eax, [r14 + r15 - 1]
    cmp ebx, eax
    jge .filled
    mov eax, r14d
    dec eax
    cmp ebx, eax
    cmovl eax, ebx
    mov [rsp + 8], eax              ; j
    mov eax, ebx
    sub eax, r15d
    inc eax
    jns .low
    xor eax, eax
.low:
    mov [rsp + 12], eax             ; the last j
.pixel:
    mov edx, [rsp + 8]
    cmp edx, [rsp + 12]
    jl .diagonal_next
    mov rdi, rbp
    mov esi, ebx
    sub esi, edx
    mov ecx, [rsp]
    call color_context
    mov eax, [color_hash]
    movsx eax, byte [t_Palette_Color_Context + rax]
    mov ecx, [rsp]
    inc ecx
    add ecx, ecx                    ; the stride of the distributions
    imul eax, ecx
    add eax, [rsp + 4]
    cdqe
    lea rdi, [g_cdf + rax]
    mov esi, [rsp]
    call av1_symbol
    mov al, [color_order + rax]
    mov ecx, ebx
    sub ecx, [rsp + 8]
    imul ecx, ecx, 64
    add ecx, [rsp + 8]
    mov [rbp + rcx], al
    dec dword [rsp + 8]
    jmp .pixel
.diagonal_next:
    inc ebx
    jmp .diagonal
.filled:
    ; repeat the last column and row over what is off screen
    xor ebx, ebx
.right:
    cmp ebx, r15d
    jge .bottom
    imul eax, ebx, 64
    lea ecx, [rax + r14 - 1]
    mov cl, [rbp + rcx]
    mov edx, r14d
.right_pixel:
    cmp edx, r12d
    jge .right_next
    lea esi, [rax + rdx]
    mov [rbp + rsi], cl
    inc edx
    jmp .right_pixel
.right_next:
    inc ebx
    jmp .right
.bottom:
    mov ebx, r15d
.bottom_row:
    cmp ebx, r13d
    jge .done
    imul edi, ebx, 64
    add rdi, rbp
    lea eax, [r15 - 1]
    imul eax, eax, 64
    lea rsi, [rbp + rax]
    mov ecx, r12d
    rep movsb
    inc ebx
    jmp .bottom_row
.done:
    add rsp, 24
    pop rbp
    pop rbx
    ret

palette_tokens:
    mov eax, [g_palette_size_y]
    or eax, [g_palette_size_uv]
    jz .none
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12d, [g_bw4]
    shl r12d, 2                     ; block width
    mov r13d, [g_bh4]
    shl r13d, 2
    mov r14d, [g_mi_cols]
    sub r14d, [g_mi_col]
    shl r14d, 2
    cmp r14d, r12d
    cmovg r14d, r12d                ; on screen
    mov r15d, [g_mi_rows]
    sub r15d, [g_mi_row]
    shl r15d, 2
    cmp r15d, r13d
    cmovg r15d, r13d
    mov esi, [g_palette_size_y]
    test esi, esi
    jz .uv
    lea rdi, [g_colormap_y]
    xor edx, edx
    call color_map
.uv:
    mov esi, [g_palette_size_uv]
    test esi, esi
    jz .done
    mov ecx, [g_sub_y]
    shr r13d, cl
    shr r15d, cl
    mov ecx, [g_sub_x]
    shr r12d, cl
    shr r14d, cl
    cmp r12d, 4
    jge .wide
    add r12d, 2
    add r14d, 2
.wide:
    cmp r13d, 4
    jge .tall
    add r13d, 2
    add r15d, 2
.tall:
    lea rdi, [g_colormap_uv]
    mov edx, 1
    call color_map
.done:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
.none:
    ret

; -- transform sizes ------------------------------------------------------------------

; get_above_tx_width(edi = row, esi = column) -> eax
above_tx_width:
    cmp edi, [g_mi_row]
    jne .stored
    cmp dword [g_avail_u], 0
    jne .neighbor
    mov eax, 64
    ret
.neighbor:
    lea ecx, [rdi - 1]
    MI_AT ecx, esi
    cmp byte [rax + MI_SKIP], 0
    je .tx
    cmp byte [rax + MI_INTRABC], 0
    je .tx
    movzx eax, byte [rax + MI_SIZE_F]
    movzx eax, byte [t_Num_4x4_Blocks_Wide + rax]
    shl eax, 2
    ret
.stored:
    lea ecx, [rdi - 1]
    MI_AT ecx, esi
.tx:
    movzx eax, byte [rax + MI_INTERTX]
    movzx eax, byte [t_Tx_Width + rax]
    ret

; get_left_tx_height(edi = row, esi = column) -> eax
left_tx_height:
    cmp esi, [g_mi_col]
    jne .stored
    cmp dword [g_avail_l], 0
    jne .neighbor
    mov eax, 64
    ret
.neighbor:
    lea ecx, [rsi - 1]
    MI_AT edi, ecx
    cmp byte [rax + MI_SKIP], 0
    je .tx
    cmp byte [rax + MI_INTRABC], 0
    je .tx
    movzx eax, byte [rax + MI_SIZE_F]
    movzx eax, byte [t_Num_4x4_Blocks_High + rax]
    shl eax, 2
    ret
.stored:
    lea ecx, [rsi - 1]
    MI_AT edi, ecx
.tx:
    movzx eax, byte [rax + MI_INTERTX]
    movzx eax, byte [t_Tx_Height + rax]
    ret

; set_inter_tx(edi = row, esi = column, edx = size, r8d = rows, r9d = columns)
set_inter_tx:
    xor r10d, r10d
.row:
    lea ecx, [rdi + r10]
    MI_AT ecx, esi
    add rax, MI_INTERTX
    mov ecx, r9d
.cell:
    mov [rax], dl
    add rax, MI_BYTES
    dec ecx
    jnz .cell
    inc r10d
    cmp r10d, r8d
    jb .row
    ret

read_block_tx_size:
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    cmp dword [g_tx_mode], 2            ; TX_MODE_SELECT
    jne .uniform
    cmp dword [g_mi_size], BLOCK_4X4
    je .uniform
    cmp dword [g_use_intrabc], 0
    je .uniform
    mov eax, [g_skip]
    or eax, [g_is_lossless]
    jnz .uniform
    ; a tree of sizes for a copied block
    mov eax, [g_mi_size]
    movzx r12d, byte [t_Max_Tx_Size_Rect + rax]
    movzx r13d, byte [t_Tx_Width + r12]
    shr r13d, 2
    movzx r14d, byte [t_Tx_Height + r12]
    shr r14d, 2
    mov ebx, [g_mi_row]
.tree_row:
    mov eax, [g_mi_row]
    add eax, [g_bh4]
    cmp ebx, eax
    jge .out
    mov ebp, [g_mi_col]
.tree_col:
    mov eax, [g_mi_col]
    add eax, [g_bw4]
    cmp ebp, eax
    jge .tree_next
    mov edi, ebx
    mov esi, ebp
    mov edx, r12d
    xor ecx, ecx
    call read_var_tx_size
    add ebp, r13d
    jmp .tree_col
.tree_next:
    add ebx, r14d
    jmp .tree_row
.uniform:
    ; read_tx_size(!skip || !is_inter)
    mov eax, [g_mi_size]
    movzx r12d, byte [t_Max_Tx_Size_Rect + rax]
    cmp dword [g_is_lossless], 0
    je .not_lossless
    xor r12d, r12d
    jmp .have
.not_lossless:
    cmp eax, BLOCK_4X4
    jbe .have
    cmp dword [g_tx_mode], 2
    jne .have
    cmp dword [g_skip], 0
    je .select
    cmp dword [g_use_intrabc], 0
    jne .have
.select:
    ; the context: how the neighbours' sizes compare
    movzx r13d, byte [t_Tx_Width + r12]
    movzx r14d, byte [t_Tx_Height + r12]
    xor r15d, r15d
    cmp dword [g_avail_u], 0
    je .left
    MI_ABOVE
    cmp byte [rax + MI_INTRABC], 0
    je .above_intra
    movzx eax, byte [rax + MI_SIZE_F]
    movzx eax, byte [t_Num_4x4_Blocks_Wide + rax]
    shl eax, 2
    jmp .above_have
.above_intra:
    mov edi, [g_mi_row]
    mov esi, [g_mi_col]
    call above_tx_width
.above_have:
    cmp eax, r13d
    jl .left
    inc r15d
.left:
    cmp dword [g_avail_l], 0
    je .symbol
    MI_LEFT
    cmp byte [rax + MI_INTRABC], 0
    je .left_intra
    movzx eax, byte [rax + MI_SIZE_F]
    movzx eax, byte [t_Num_4x4_Blocks_High + rax]
    shl eax, 2
    jmp .left_have
.left_intra:
    mov edi, [g_mi_row]
    mov esi, [g_mi_col]
    call left_tx_height
.left_have:
    cmp eax, r14d
    jl .symbol
    inc r15d
.symbol:
    mov eax, [g_mi_size]
    movzx eax, byte [t_Max_Tx_Depth + rax]
    cmp eax, 4
    je .t64
    cmp eax, 3
    je .t32
    cmp eax, 2
    je .t16
    SYM CDF_TX_8X8, 2, r15d
    jmp .depth
.t16:
    SYM CDF_TX_16X16, 3, r15d
    jmp .depth
.t32:
    SYM CDF_TX_32X32, 3, r15d
    jmp .depth
.t64:
    SYM CDF_TX_64X64, 3, r15d
.depth:
    test eax, eax
    jz .have
    movzx r12d, byte [t_Split_Tx_Size + r12]
    dec eax
    jmp .depth
.have:
    mov [g_tx_size], r12d
    mov edi, [g_mi_row]
    mov esi, [g_mi_col]
    mov edx, r12d
    mov r8d, [g_bh4]
    mov r9d, [g_bw4]
    call set_inter_tx
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

; read_var_tx_size(edi = row, esi = column, edx = size, ecx = depth)
read_var_tx_size:
    cmp edi, [g_mi_rows]
    jge .none
    cmp esi, [g_mi_cols]
    jge .none
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    sub rsp, 24                     ; stepW, stepH, w4, h4
    mov r12d, edi
    mov r13d, esi
    mov r14d, edx
    mov r15d, ecx
    xor ebx, ebx                    ; txfm_split
    cmp r14d, TX_4X4
    je .decided
    cmp r15d, 2                     ; MAX_VARTX_DEPTH
    je .decided
    ; the context
    mov edi, r12d
    mov esi, r13d
    call above_tx_width
    movzx ecx, byte [t_Tx_Width + r14]
    xor ebp, ebp
    cmp eax, ecx
    setl bpl
    mov edi, r12d
    mov esi, r13d
    call left_tx_height
    movzx ecx, byte [t_Tx_Height + r14]
    cmp eax, ecx
    jge .size
    inc ebp
.size:
    ; maxTxSz: the square size of the block's longer side, at most 64
    mov eax, [g_mi_size]
    movzx ecx, byte [t_Num_4x4_Blocks_Wide + rax]
    movzx eax, byte [t_Num_4x4_Blocks_High + rax]
    cmp ecx, eax
    cmovl ecx, eax
    mov eax, 16
    cmp ecx, eax
    cmovg ecx, eax
    bsr ecx, ecx                    ; TX_4X4 .. TX_64X64
    ; txSzSqrUp of the size being split
    movzx eax, byte [t_Tx_Width + r14]
    movzx edx, byte [t_Tx_Height + r14]
    cmp eax, edx
    cmovl eax, edx
    bsr eax, eax
    sub eax, 2
    xor edx, edx
    cmp eax, ecx
    setne dl
    imul edx, edx, 3
    add ebp, edx
    mov eax, 4                      ; TX_SIZES - 1
    sub eax, ecx
    imul eax, eax, 6
    add ebp, eax
    SYM CDF_TXFM_SPLIT, 2, ebp
    mov ebx, eax
.decided:
    test ebx, ebx
    jz .leaf
    movzx eax, byte [t_Tx_Width + r14]
    shr eax, 2
    mov [rsp + 8], eax              ; w4
    movzx eax, byte [t_Tx_Height + r14]
    shr eax, 2
    mov [rsp + 12], eax             ; h4
    movzx r14d, byte [t_Split_Tx_Size + r14]
    movzx eax, byte [t_Tx_Width + r14]
    shr eax, 2
    mov [rsp], eax                  ; stepW
    movzx eax, byte [t_Tx_Height + r14]
    shr eax, 2
    mov [rsp + 4], eax              ; stepH
    xor ebx, ebx                    ; i
.i:
    xor ebp, ebp                    ; j
.j:
    lea edi, [r12 + rbx]
    lea esi, [r13 + rbp]
    mov edx, r14d
    lea ecx, [r15 + 1]
    call read_var_tx_size
    add ebp, [rsp]
    cmp ebp, [rsp + 8]
    jb .j
    add ebx, [rsp + 4]
    cmp ebx, [rsp + 12]
    jb .i
    jmp .out
.leaf:
    movzx r9d, byte [t_Tx_Width + r14]
    shr r9d, 2
    movzx r8d, byte [t_Tx_Height + r14]
    shr r8d, 2
    mov edi, r12d
    mov esi, r13d
    mov edx, r14d
    call set_inter_tx
    mov [g_tx_size], r14d
.out:
    add rsp, 24
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
.none:
    ret
