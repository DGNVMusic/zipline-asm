; AV1's reconstruction (specification 7.12.3 and 7.13): dequantisation, the
; two-dimensional inverse transform and the addition to the prediction.

%include "macros.inc"
%include "media.inc"
%include "av1.inc"

extern m_fail, av1_get_qindex
extern t_Tx_Width, t_Tx_Height, t_Tx_Width_Log2, t_Tx_Height_Log2
extern t_Dc_Qlookup, t_Ac_Qlookup, t_Quantizer_Matrix, t_Qm_Offset, t_Transform_Row_Shift
extern av1_idct4, av1_idct8, av1_idct16, av1_idct32, av1_idct64
extern av1_iadst4, av1_iadst8, av1_iadst16
extern av1_iidentity4, av1_iidentity8, av1_iidentity16, av1_iidentity32

%define QM_SIZE         3344            ; one quantiser matrix

; transform types, as bits
%define ROW_DCT         (1 << 0 | 1 << 1 | 1 << 4 | 1 << 11)
%define ROW_ADST        (1 << 2 | 1 << 3 | 1 << 5 | 1 << 6 | 1 << 7 | 1 << 8 | 1 << 13 | 1 << 15)
%define COL_DCT         (1 << 0 | 1 << 2 | 1 << 5 | 1 << 10)
%define COL_ADST        (1 << 1 | 1 << 3 | 1 << 4 | 1 << 6 | 1 << 7 | 1 << 8 | 1 << 12 | 1 << 14)
%define FLIP_UD         (1 << 4 | 1 << 6 | 1 << 8 | 1 << 14)
%define FLIP_LR         (1 << 5 | 1 << 6 | 1 << 7 | 1 << 15)

section .data.rel.ro progbits alloc noexec write align=8
; by kind (DCT, ADST, identity) and log2 of the length from 2
transforms:
    dq av1_idct4, av1_idct8, av1_idct16, av1_idct32, av1_idct64
    dq av1_iadst4, av1_iadst8, av1_iadst16, 0, 0
    dq av1_iidentity4, av1_iidentity8, av1_iidentity16, av1_iidentity32, 0

section .bss align=16
itx_in:         resd 64
itx_out:        resd 64
rt_row_fn:      resq 1
rt_col_fn:      resq 1
rt_qm:          resq 1                  ; the quantiser matrix, or 0
rt_dc:          resd 1
rt_ac:          resd 1
rt_w:           resd 1
rt_h:           resd 1
rt_tw:          resd 1                  ; of the coefficients, at most 32
rt_th:          resd 1
rt_denom_shift: resd 1
rt_row_shift:   resd 1
rt_col_shift:   resd 1
rt_rect:        resd 1
rt_limit:       resd 1                  ; dequantised values are clamped to it

section .text

; wht(rsi = in, rdi = out, ecx = shift): the lossless transform of 4
wht:
    mov eax, [rsi]                  ; a
    mov edx, [rsi + 4]              ; c
    mov r10d, [rsi + 8]             ; d
    mov r11d, [rsi + 12]            ; b
    sar eax, cl
    sar edx, cl
    sar r10d, cl
    sar r11d, cl
    add eax, edx                    ; a += c
    sub r10d, r11d                  ; d -= b
    mov ecx, eax
    sub ecx, r10d
    sar ecx, 1                      ; e
    neg r11d
    add r11d, ecx                   ; b = e - b
    neg edx
    add edx, ecx                    ; c = e - c
    sub eax, r11d                   ; a -= b
    add r10d, edx                   ; d += c
    mov [rdi], eax
    mov [rdi + 4], r11d
    mov [rdi + 8], edx
    mov [rdi + 12], r10d
    ret

; quantizer(rsi = table, eax = index) -> eax; r8d = qindex before the clamp
%macro QUANTIZER 2                      ; table, destination
    xor ecx, ecx
    test eax, eax
    cmovs eax, ecx
    mov ecx, 255
    cmp eax, ecx
    cmovg eax, ecx
    mov ecx, [g_bitdepth]
    sub ecx, 8
    shr ecx, 1
    shl ecx, 8
    add eax, ecx
    movzx eax, word [%1 + rax * 2]
    mov [%2], eax
%endmacro

; av1_reconstruct(edi = plane, esi = x, edx = y, ecx = txSz)
FUNC av1_reconstruct
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    mov r12d, edi                   ; plane
    mov r13d, esi
    mov r14d, edx
    mov r15d, ecx                   ; txSz

    movzx eax, byte [t_Tx_Width + r15]
    mov [rt_w], eax
    mov ecx, 32
    cmp eax, ecx
    cmova eax, ecx
    mov [rt_tw], eax
    movzx eax, byte [t_Tx_Height + r15]
    mov [rt_h], eax
    cmp eax, ecx
    cmova eax, ecx
    mov [rt_th], eax

    ; dqDenom: 2 above 256 samples, 4 above 1024
    mov eax, [rt_w]
    imul eax, [rt_h]
    xor ecx, ecx
    cmp eax, 256
    jbe .denom
    mov ecx, 1
    cmp eax, 1024
    jbe .denom
    mov ecx, 2
.denom:
    mov [rt_denom_shift], ecx
    mov ecx, [g_bitdepth]
    add ecx, 7
    mov eax, 1
    shl eax, cl
    mov [rt_limit], eax

    ; the quantiser values
    xor edi, edi
    call av1_get_qindex
    mov ebx, eax                    ; qindex
    mov eax, ebx
    cmp r12d, 1
    je .dc_u
    ja .dc_v
    add eax, [g_dq_ydc]
    jmp .dc
.dc_u:
    add eax, [g_dq_udc]
    jmp .dc
.dc_v:
    add eax, [g_dq_vdc]
.dc:
    QUANTIZER t_Dc_Qlookup, rt_dc
    mov eax, ebx
    cmp r12d, 1
    je .ac_u
    jb .ac
    add eax, [g_dq_vac]
    jmp .ac
.ac_u:
    add eax, [g_dq_uac]
.ac:
    QUANTIZER t_Ac_Qlookup, rt_ac

    ; the quantiser matrix
    mov qword [rt_qm], 0
    cmp dword [g_using_qm], 0
    je .no_qm
    cmp dword [g_tx_type], IDTX
    jae .no_qm
    mov eax, [g_segment_id]
    lea ecx, [r12 * 8]
    add eax, ecx
    movzx eax, byte [g_qm_level + rax]
    cmp eax, 15
    jae .no_qm
    add eax, eax                    ; luma, chroma
    xor ecx, ecx
    test r12d, r12d
    setnz cl
    add eax, ecx
    imul eax, eax, QM_SIZE
    movzx ecx, word [t_Qm_Offset + r15 * 2]
    add eax, ecx
    lea rax, [t_Quantizer_Matrix + rax]
    mov [rt_qm], rax
.no_qm:

    ; shifts, ranges and transforms
    movzx eax, byte [t_Transform_Row_Shift + r15]
    mov [rt_row_shift], eax
    mov dword [rt_col_shift], 4
    movzx eax, byte [t_Tx_Width_Log2 + r15]
    movzx ecx, byte [t_Tx_Height_Log2 + r15]
    mov edx, eax
    sub edx, ecx
    mov esi, edx
    neg edx
    cmovs edx, esi
    xor esi, esi
    cmp edx, 1
    sete sil
    mov [rt_rect], esi
    cmp dword [g_is_lossless], 0
    je .lossy
    mov dword [rt_row_shift], 0
    mov dword [rt_col_shift], 0
    jmp .rows
.lossy:
    mov edx, [g_tx_type]
    ; the row transform, by the width
    mov esi, ROW_DCT
    mov edi, ROW_ADST
    xor ebx, ebx                    ; kind
    bt esi, edx
    jc .row_kind
    mov ebx, 1
    bt edi, edx
    jc .row_kind
    mov ebx, 2
.row_kind:
    lea ebx, [rbx + rbx * 4]
    add ebx, eax
    mov rbx, [transforms + rbx * 8 - 16]
    test rbx, rbx
    jz m_fail
    mov [rt_row_fn], rbx
    mov esi, COL_DCT
    mov edi, COL_ADST
    xor ebx, ebx
    bt esi, edx
    jc .col_kind
    mov ebx, 1
    bt edi, edx
    jc .col_kind
    mov ebx, 2
.col_kind:
    lea ebx, [rbx + rbx * 4]
    add ebx, ecx
    mov rbx, [transforms + rbx * 8 - 16]
    test rbx, rbx
    jz m_fail
    mov [rt_col_fn], rbx

.rows:
    ; the row range, bd + 8 bits
    mov ecx, [g_bitdepth]
    add ecx, 7
    mov r8d, 1
    shl r8d, cl
    mov r9d, r8d
    dec r8d
    neg r9d
    xor ebx, ebx                    ; i
.row:
    imul eax, ebx, 64 * 4
    lea rbp, [g_residual + rax]
    cmp ebx, [rt_th]
    jae .row_zero
    ; anything there?
    mov eax, ebx
    imul eax, [rt_tw]
    lea rsi, [g_quant + rax * 4]
    xor ecx, ecx
    xor eax, eax
.scan:
    or eax, [rsi + rcx * 4]
    inc ecx
    cmp ecx, [rt_tw]
    jb .scan
    test eax, eax
    jz .row_zero
    ; dequantise
    xor ecx, ecx                    ; j
.dequantize:
    xor eax, eax
    cmp ecx, [rt_tw]
    jae .stored
    movsxd rdi, dword [rsi + rcx * 4]
    test rdi, rdi
    jz .stored
    mov eax, [rt_ac]
    mov edx, ebx
    or edx, ecx
    jnz .q
    mov eax, [rt_dc]
.q:
    mov r10, [rt_qm]
    test r10, r10
    jz .multiply
    mov edx, ebx
    imul edx, [rt_tw]
    add edx, ecx
    movzx edx, byte [r10 + rdx]
    imul eax, edx
    add eax, 16
    shr eax, 5
.multiply:
    imul rax, rdi
    mov rdx, rax
    neg rax
    cmovs rax, rdx                  ; its size
    and eax, 0xffffff
    mov r10, rcx
    mov ecx, [rt_denom_shift]
    shr eax, cl
    mov rcx, r10
    test rdx, rdx
    jns .clamp
    neg eax
.clamp:
    mov edx, [rt_limit]
    mov edi, edx
    neg edi
    dec edx
    cmp eax, edx
    cmovg eax, edx
    cmp eax, edi
    cmovl eax, edi
.stored:
    cmp dword [rt_rect], 0
    je .range
    movsxd rax, eax
    imul rax, rax, 2896
    add rax, 2048
    sar rax, 12
.range:
    cmp dword [g_is_lossless], 0
    jne .put
    cmp eax, r8d
    cmovg eax, r8d
    cmp eax, r9d
    cmovl eax, r9d
.put:
    mov [itx_in + rcx * 4], eax
    inc ecx
    cmp ecx, [rt_w]
    jb .dequantize

    lea rsi, [itx_in]
    lea rdi, [itx_out]
    cmp dword [g_is_lossless], 0
    je .row_transform
    mov ecx, 2
    call wht
    jmp .row_store
.row_transform:
    call [rt_row_fn]
.row_store:
    ; Round2(, rowShift), then into the column range, Max(bd + 6, 16) bits
    mov ecx, [g_bitdepth]
    add ecx, 5
    mov eax, 15
    cmp ecx, eax
    cmovb ecx, eax
    mov r11d, 1
    shl r11d, cl
    mov r10d, r11d
    neg r10d                        ; low
    dec r11d                        ; high
    mov ecx, [rt_row_shift]
    mov edi, 1
    shl edi, cl
    shr edi, 1                      ; the rounding
    xor esi, esi                    ; j
.row_out:
    mov eax, [itx_out + rsi * 4]
    add eax, edi
    sar eax, cl
    cmp eax, r11d
    cmovg eax, r11d
    cmp eax, r10d
    cmovl eax, r10d
    mov [rbp + rsi * 4], eax
    inc esi
    cmp esi, [rt_w]
    jb .row_out
    jmp .row_next
.row_zero:
    mov rdi, rbp
    mov ecx, [rt_w]
    xor eax, eax
    rep stosd
.row_next:
    inc ebx
    cmp ebx, [rt_h]
    jb .row

    ; the columns, in their own range
    mov ecx, [g_bitdepth]
    add ecx, 5
    mov eax, 15
    cmp ecx, eax
    cmovb ecx, eax
    mov r8d, 1
    shl r8d, cl
    mov r9d, r8d
    dec r8d
    neg r9d
    xor ebx, ebx                    ; j
.column:
    lea rsi, [g_residual + rbx * 4]
    xor ecx, ecx
.gather:
    mov eax, [rsi]
    mov [itx_in + rcx * 4], eax
    add rsi, 64 * 4
    inc ecx
    cmp ecx, [rt_h]
    jb .gather
    lea rsi, [itx_in]
    lea rdi, [itx_out]
    cmp dword [g_is_lossless], 0
    je .col_transform
    xor ecx, ecx
    call wht
    jmp .col_store
.col_transform:
    call [rt_col_fn]
.col_store:
    mov ecx, [rt_col_shift]
    mov edi, 1
    shl edi, cl
    shr edi, 1
    lea rsi, [g_residual + rbx * 4]
    xor edx, edx
.scatter:
    mov eax, [itx_out + rdx * 4]
    add eax, edi
    sar eax, cl
    mov [rsi], eax
    add rsi, 64 * 4
    inc edx
    cmp edx, [rt_h]
    jb .scatter
    inc ebx
    cmp ebx, [rt_w]
    jb .column

    ; add to the prediction, flipped as the type says
    mov eax, [g_stride + r12 * 4]
    add eax, eax
    mov r9, rax                     ; the stride in bytes
    imul rax, r14
    add rax, [g_plane + r12 * 8]
    lea r10, [rax + r13 * 2]        ; the block
    mov ecx, [g_bitdepth]
    mov r8d, 1
    shl r8d, cl
    dec r8d                         ; the largest sample
    xor r11d, r11d                  ; flip up down, left right
    xor r15d, r15d
    cmp dword [g_is_lossless], 0
    jne .add
    mov edx, [g_tx_type]
    mov eax, FLIP_UD
    bt eax, edx
    setc r11b
    mov eax, FLIP_LR
    bt eax, edx
    setc r15b
.add:
    xor ebx, ebx                    ; i
.add_row:
    mov eax, ebx
    test r11d, r11d
    jz .yy
    mov eax, [rt_h]
    dec eax
    sub eax, ebx
.yy:
    imul rax, r9
    lea rdi, [r10 + rax]
    imul eax, ebx, 64 * 4
    lea rsi, [g_residual + rax]
    mov edx, 1                      ; the step along the row
    xor ecx, ecx                    ; x
    test r15d, r15d
    jz .samples
    mov ecx, [rt_w]
    dec ecx
    mov rdx, -1
.samples:
    mov ebp, [rt_w]
.sample:
    movzx eax, word [rdi + rcx * 2]
    add eax, [rsi]
    xor r12d, r12d
    test eax, eax
    cmovs eax, r12d
    cmp eax, r8d
    cmovg eax, r8d
    mov [rdi + rcx * 2], ax
    add rsi, 4
    add rcx, rdx
    dec ebp
    jnz .sample
    inc ebx
    cmp ebx, [rt_h]
    jb .add_row
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret
