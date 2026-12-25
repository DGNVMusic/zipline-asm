; The predicted vector of an intra block copy: the parts of AV1's motion vector
; prediction (specification 7.10.2) that an intra frame can reach. Only blocks
; that are themselves copies offer candidates, and none of them refers to
; another frame.

%include "macros.inc"
%include "media.inc"
%include "av1.inc"

%define STACK_MAX       8               ; MAX_REF_MV_STACK_SIZE
%define REF_CAT_LEVEL   640
%define MV_BORDER       128
%define DELAY_PIXELS    256             ; INTRABC_DELAY_PIXELS

extern t_Num_4x4_Blocks_Wide, t_Num_4x4_Blocks_High

section .bss
stack_mv:       resd STACK_MAX          ; row | column << 16, 1/8 pixels
stack_weight:   resd STACK_MAX
found:          resd 1                  ; NumMvFound

section .text

; record(edi = row, esi = column) -> rax: the block there, or 0 outside the tile
record:
    xor eax, eax
    cmp esi, [g_mi_col_start]
    jl .no
    cmp esi, [g_mi_col_end]
    jge .no
    cmp edi, [g_mi_row_start]
    jl .no
    cmp edi, [g_mi_row_end]
    jge .no
    mov eax, edi
    imul eax, [g_mi_stride]
    add eax, esi
    imul rax, rax, MI_BYTES
    add rax, [g_mi]
.no:
    ret

; lower(ax = a component) -> ax: rounded to whole pixels
lower:
    movsx eax, ax
    mov ecx, eax
    neg eax
    cmovs eax, ecx
    add eax, 3
    and eax, -8
    test ecx, ecx
    jg .done
    neg eax
.done:
    ret

; candidate(rax = a block's record, edx = weight): adds its vector if it has one
candidate:
    cmp byte [rax + MI_INTRABC], 0
    je .done
    mov r8d, [rax + MI_MV]
    mov eax, r8d
    call lower
    movzx r9d, ax
    mov eax, r8d
    shr eax, 16
    call lower
    shl eax, 16
    or r9d, eax
    xor ecx, ecx
.search:
    cmp ecx, [found]
    jae .append
    cmp [stack_mv + rcx * 4], r9d
    je .merge
    inc ecx
    jmp .search
.merge:
    add [stack_weight + rcx * 4], edx
    ret
.append:
    cmp ecx, STACK_MAX
    jae .done
    mov [stack_mv + rcx * 4], r9d
    mov [stack_weight + rcx * 4], edx
    inc dword [found]
.done:
    ret

; scan(edi = 0 the rows above | 1 the columns to the left, esi = how far, -1, -3
; or -5)
scan:
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    mov ebp, edi
    mov r12d, [g_mi_row]            ; candidate row
    mov r13d, [g_mi_col]            ; candidate column
    ; r14d end, r15d the block's extent along the scan
    test ebp, ebp
    jnz .column
    mov r15d, [g_bw4]
    mov r14d, [g_mi_cols]
    sub r14d, r13d
    mov eax, esi
    cmp eax, -1
    je .row_near
    mov ecx, r12d
    and ecx, 1
    add eax, ecx
    test r13d, 1
    jnz .row_near
    inc r13d
.row_near:
    add r12d, eax
    jmp .ready
.column:
    mov r15d, [g_bh4]
    mov r14d, [g_mi_rows]
    sub r14d, r12d
    mov eax, esi
    cmp eax, -1
    je .column_near
    mov ecx, r13d
    and ecx, 1
    add eax, ecx
    test r12d, 1
    jnz .column_near
    inc r12d
.column_near:
    add r13d, eax
.ready:
    mov ebx, esi                    ; the distance asked for
    cmp r14d, r15d
    cmovg r14d, r15d
    mov eax, 16
    cmp r14d, eax
    cmovg r14d, eax
    xor esi, esi                    ; i
    push rsi
.next:
    mov esi, [rsp]
    cmp esi, r14d
    jge .done
    mov edi, r12d
    test ebp, ebp
    jnz .down
    add esi, r13d
    jmp .look
.down:
    add edi, esi
    mov esi, r13d
.look:
    call record
    test rax, rax
    jz .done
    movzx ecx, byte [rax + MI_SIZE_F]
    test ebp, ebp
    jnz .tall
    movzx ecx, byte [t_Num_4x4_Blocks_Wide + rcx]
    jmp .length
.tall:
    movzx ecx, byte [t_Num_4x4_Blocks_High + rcx]
.length:
    cmp ecx, r15d
    cmova ecx, r15d
    cmp ebx, -1
    je .step16
    mov edx, 2
    cmp ecx, edx
    cmovb ecx, edx
.step16:
    cmp r15d, 16
    jb .weigh
    mov edx, 4
    cmp ecx, edx
    cmovb ecx, edx
.weigh:
    add [rsp], ecx
    lea edx, [rcx * 2]
    call candidate
    jmp .next
.done:
    pop rsi
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

; point(edi = rows, esi = columns from the block's origin)
point:
    add edi, [g_mi_row]
    add esi, [g_mi_col]
    call record
    test rax, rax
    jz .done
    mov edx, 4
    call candidate
.done:
    ret

; sort(ecx = first, edx = end): by weight, heaviest first, keeping the order of
; equals
sort:
.outer:
    cmp edx, ecx
    jle .done
    mov r8d, ecx                    ; the new end
    lea esi, [rcx + 1]
.pass:
    cmp esi, edx
    jge .passed
    mov eax, [stack_weight + rsi * 4 - 4]
    cmp eax, [stack_weight + rsi * 4]
    jge .keep
    mov edi, [stack_weight + rsi * 4]
    mov [stack_weight + rsi * 4 - 4], edi
    mov [stack_weight + rsi * 4], eax
    mov eax, [stack_mv + rsi * 4 - 4]
    mov edi, [stack_mv + rsi * 4]
    mov [stack_mv + rsi * 4 - 4], edi
    mov [stack_mv + rsi * 4], eax
    mov r8d, esi
.keep:
    inc esi
    jmp .pass
.passed:
    mov edx, r8d
    jmp .outer
.done:
    ret

; clamp(eax = a component, ecx = MI position, edx = MI extent of the frame less
; the block's, esi = the block's extent) -> eax
clamp_component:
    shl esi, 5                      ; the block's extent in 1/8 pixels
    add esi, MV_BORDER
    shl ecx, 5
    neg ecx
    sub ecx, esi                    ; low
    shl edx, 5
    add edx, esi                    ; high
    cmp eax, ecx
    cmovl eax, ecx
    cmp eax, edx
    cmovg eax, edx
    ret

; av1_find_dv() -> ax = the row, dx = the column of the current block's predicted
; vector
FUNC av1_find_dv
    push rbx
    push rbp
    push r12
    mov dword [found], 0
    mov qword [stack_mv], 0
    xor edi, edi
    mov esi, -1
    call scan
    mov edi, 1
    mov esi, -1
    call scan
    mov ebx, [g_bw4]
    cmp ebx, [g_bh4]
    cmovb ebx, [g_bh4]
    cmp ebx, 16
    ja .nearest
    mov edi, -1
    mov esi, [g_bw4]
    call point
.nearest:
    mov ebp, [found]                ; numNearest
    xor ecx, ecx
.bonus:
    cmp ecx, ebp
    jae .further
    add dword [stack_weight + rcx * 4], REF_CAT_LEVEL
    inc ecx
    jmp .bonus
.further:
    mov edi, -1
    mov esi, -1
    call point
    xor edi, edi
    mov esi, -3
    call scan
    mov edi, 1
    mov esi, -3
    call scan
    cmp dword [g_bh4], 1
    jbe .no_far_rows
    xor edi, edi
    mov esi, -5
    call scan
.no_far_rows:
    cmp dword [g_bw4], 1
    jbe .no_far_columns
    mov edi, 1
    mov esi, -5
    call scan
.no_far_columns:
    xor ecx, ecx
    mov edx, ebp
    call sort
    mov ecx, ebp
    mov edx, [found]
    call sort

    ; clamp the candidates
    xor r12d, r12d
.clamp:
    cmp r12d, [found]
    jae .choose
    movsx eax, word [stack_mv + r12 * 4]
    mov ecx, [g_mi_row]
    mov edx, [g_mi_rows]
    sub edx, [g_bh4]
    sub edx, ecx
    mov esi, [g_bh4]
    call clamp_component
    mov [stack_mv + r12 * 4], ax
    movsx eax, word [stack_mv + r12 * 4 + 2]
    mov ecx, [g_mi_col]
    mov edx, [g_mi_cols]
    sub edx, [g_bw4]
    sub edx, ecx
    mov esi, [g_bw4]
    call clamp_component
    mov [stack_mv + r12 * 4 + 2], ax
    inc r12d
    jmp .clamp
.choose:
    ; places past the last candidate hold no motion
    mov ecx, [found]
.fill:
    cmp ecx, 2
    jae .filled
    mov dword [stack_mv + rcx * 4], 0
    inc ecx
    jmp .fill
.filled:
    mov eax, [stack_mv]
    test eax, eax
    jnz .have
    mov eax, [stack_mv + 4]
    test eax, eax
    jnz .have
    ; nothing nearby: a superblock up, or to the left at the top of the tile
    mov ecx, 16                     ; sbSize4
    cmp dword [g_sb128], 0
    je .size
    mov ecx, 32
.size:
    mov eax, [g_mi_row]
    sub eax, ecx
    cmp eax, [g_mi_row_start]
    jge .up
    shl ecx, 2
    add ecx, DELAY_PIXELS
    shl ecx, 3
    neg ecx
    xor eax, eax
    mov edx, ecx
    jmp .out
.up:
    shl ecx, 5
    neg ecx
    mov eax, ecx
    xor edx, edx
    jmp .out
.have:
    mov edx, eax
    shr edx, 16
.out:
    pop r12
    pop rbp
    pop rbx
    ret
