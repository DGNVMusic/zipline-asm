; VP8 prediction and inverse transforms (RFC 6386), shared by the decoder and
; the encoder so that both reconstruct the same picture.
;
; Modes are numbered as libwebp numbers them: 4x4 DC TM VE HE RD VR LD VL HD
; HU, and DC TM V H for the whole-macroblock and chroma predictions.

%include "macros.inc"
%include "media.inc"

extern vp8_bpred_taps

section .text

; clip eax to a byte
%macro CLIP8 0
    cmp eax, 255
    jbe %%ok
    sar eax, 31
    not eax
    and eax, 255
%%ok:
%endmacro

; vp8_idct_add(rdi = dst, rsi = stride, rdx = 16 coefficients): the inverse
; DCT added to the prediction at dst
FUNC vp8_idct_add
    push rbx
    push rbp
    push r12
    push r13
    sub rsp, 64
    xor ecx, ecx
.vertical:
    movsx r8d, word [rdx + rcx * 2]
    movsx r9d, word [rdx + rcx * 2 + 16]
    lea eax, [r8 + r9]              ; a
    sub r8d, r9d                    ; b
    movsx r9d, word [rdx + rcx * 2 + 8]
    movsx r10d, word [rdx + rcx * 2 + 24]
    imul r11d, r9d, 35468
    sar r11d, 16
    imul ebx, r10d, 20091
    sar ebx, 16
    add ebx, r10d
    sub r11d, ebx                   ; c
    imul ebx, r9d, 20091
    sar ebx, 16
    add ebx, r9d
    imul r10d, r10d, 35468
    sar r10d, 16
    add ebx, r10d                   ; d
    mov r12d, ecx
    shl r12d, 4
    lea r9d, [rax + rbx]
    mov [rsp + r12], r9d
    lea r9d, [r8 + r11]
    mov [rsp + r12 + 4], r9d
    mov r9d, r8d
    sub r9d, r11d
    mov [rsp + r12 + 8], r9d
    sub eax, ebx
    mov [rsp + r12 + 12], eax
    inc ecx
    cmp ecx, 4
    jb .vertical

    xor ecx, ecx
.horizontal:
    mov r8d, [rsp + rcx * 4]
    add r8d, 4                      ; dc
    mov r9d, [rsp + rcx * 4 + 32]
    lea ebp, [r8 + r9]              ; a
    sub r8d, r9d                    ; b
    mov r9d, [rsp + rcx * 4 + 16]
    mov r10d, [rsp + rcx * 4 + 48]
    imul r11d, r9d, 35468
    sar r11d, 16
    imul ebx, r10d, 20091
    sar ebx, 16
    add ebx, r10d
    sub r11d, ebx                   ; c
    imul ebx, r9d, 20091
    sar ebx, 16
    add ebx, r9d
    imul r10d, r10d, 35468
    sar r10d, 16
    add ebx, r10d                   ; d

%macro STORE 2
    movzx r9d, byte [rdi + %1]
    mov eax, %2
    sar eax, 3
    add eax, r9d
    CLIP8
    mov [rdi + %1], al
%endmacro
    lea r12d, [rbp + rbx]
    STORE 0, r12d
    lea r12d, [r8 + r11]
    STORE 1, r12d
    mov r12d, r8d
    sub r12d, r11d
    STORE 2, r12d
    mov r12d, ebp
    sub r12d, ebx
    STORE 3, r12d
    add rdi, rsi
    inc ecx
    cmp ecx, 4
    jb .horizontal
    add rsp, 64
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

; vp8_iwht(rdi = 16 second-order coefficients, rsi = 16 blocks of 16): the
; inverse Walsh-Hadamard transform, giving each block its first coefficient
FUNC vp8_iwht
    sub rsp, 64
    xor ecx, ecx
.vertical:
    movsx eax, word [rdi + rcx * 2]
    movsx edx, word [rdi + rcx * 2 + 24]
    lea r8d, [rax + rdx]            ; a0
    sub eax, edx                    ; a3
    mov r9d, eax
    movsx eax, word [rdi + rcx * 2 + 8]
    movsx edx, word [rdi + rcx * 2 + 16]
    lea r10d, [rax + rdx]           ; a1
    sub eax, edx                    ; a2
    lea edx, [r8 + r10]
    mov [rsp + rcx * 4], edx
    sub r8d, r10d
    mov [rsp + rcx * 4 + 32], r8d
    lea edx, [r9 + rax]
    mov [rsp + rcx * 4 + 16], edx
    sub r9d, eax
    mov [rsp + rcx * 4 + 48], r9d
    inc ecx
    cmp ecx, 4
    jb .vertical

    xor ecx, ecx
.horizontal:
    mov eax, ecx
    shl eax, 4
    mov r8d, [rsp + rax]
    add r8d, 3                      ; dc
    mov edx, [rsp + rax + 12]
    lea r9d, [r8 + rdx]             ; a0
    sub r8d, edx                    ; a3
    mov r10d, [rsp + rax + 4]
    mov edx, [rsp + rax + 8]
    lea r11d, [r10 + rdx]           ; a1
    sub r10d, edx                   ; a2
    lea edx, [r9 + r11]
    sar edx, 3
    mov [rsi], dx
    lea edx, [r8 + r10]
    sar edx, 3
    mov [rsi + 32], dx
    sub r9d, r11d
    sar r9d, 3
    mov [rsi + 64], r9w
    sub r8d, r10d
    sar r8d, 3
    mov [rsi + 96], r8w
    add rsi, 128
    inc ecx
    cmp ecx, 4
    jb .horizontal
    add rsp, 64
    ret

; vp8_pred4(rdi = dst, rsi = stride, edx = mode, rcx = the four pixels above
; and to the right): a 4x4 prediction from the pixels around dst
FUNC vp8_pred4
    push rbx
    sub rsp, 16
    ; the edge: L K J I X A B C D E F G H, I the topmost of the left column
    mov al, [rdi - 1]
    mov [rsp + 3], al
    mov al, [rdi + rsi - 1]
    mov [rsp + 2], al
    mov al, [rdi + rsi * 2 - 1]
    mov [rsp + 1], al
    lea rax, [rsi + rsi * 2]
    mov al, [rdi + rax - 1]
    mov [rsp], al
    mov rax, rdi
    sub rax, rsi
    mov r8d, [rax]
    mov [rsp + 5], r8d
    mov r8b, [rax - 1]
    mov [rsp + 4], r8b
    mov eax, [rcx]
    mov [rsp + 9], eax

    cmp edx, 1
    ja .taps
    je .tm
    ; DC: the four above and the four to the left
    mov eax, 4
    xor ecx, ecx
.dc_sum:
    movzx r8d, byte [rsp + rcx]
    add eax, r8d
    movzx r8d, byte [rsp + rcx + 5]
    add eax, r8d
    inc ecx
    cmp ecx, 4
    jb .dc_sum
    shr eax, 3
    imul eax, eax, 0x01010101
    mov [rdi], eax
    mov [rdi + rsi], eax
    mov [rdi + rsi * 2], eax
    lea rcx, [rsi + rsi * 2]
    mov [rdi + rcx], eax
    jmp .out
.tm:
    xor r9d, r9d                    ; y
.tm_row:
    mov eax, 3
    sub eax, r9d
    movzx r10d, byte [rsp + rax]    ; the left pixel of this row
    movzx eax, byte [rsp + 4]
    sub r10d, eax                   ; L - X
    xor ecx, ecx
.tm_pixel:
    movzx eax, byte [rsp + rcx + 5]
    add eax, r10d
    CLIP8
    mov [rdi + rcx], al
    inc ecx
    cmp ecx, 4
    jb .tm_pixel
    add rdi, rsi
    inc r9d
    cmp r9d, 4
    jb .tm_row
    jmp .out
.taps:
    sub edx, 2
    shl edx, 6
    lea rbx, [vp8_bpred_taps]
    add rbx, rdx
    xor r9d, r9d
.tap_row:
    xor ecx, ecx
.tap_pixel:
    movzx r8d, byte [rbx]
    movzx eax, byte [rsp + r8]
    movzx r8d, byte [rbx + 1]
    movzx r10d, byte [rsp + r8]
    add eax, r10d
    movzx r8d, byte [rbx + 2]
    movzx r10d, byte [rsp + r8]
    add eax, r10d
    movzx r8d, byte [rbx + 3]
    movzx r10d, byte [rsp + r8]
    lea eax, [rax + r10 + 2]
    shr eax, 2
    mov [rdi + rcx], al
    add rbx, 4
    inc ecx
    cmp ecx, 4
    jb .tap_pixel
    add rdi, rsi
    inc r9d
    cmp r9d, 4
    jb .tap_row
.out:
    add rsp, 16
    pop rbx
    ret

; vp8_pred_block(rdi = dst, rsi = stride, edx = mode, ecx = 16 or 8, r8d =
; what is there: 1 the left column, 2 the row above): a macroblock prediction
FUNC vp8_pred_block
    push rbx
    mov ebx, ecx                    ; size
    mov r11, rdi
    sub r11, rsi                    ; the row above
    cmp edx, 1
    je .tm
    cmp edx, 2
    je .vertical
    cmp edx, 3
    je .horizontal

    xor eax, eax                    ; sum
    xor r10d, r10d                  ; how many sides
    test r8d, 2
    jz .no_top
    inc r10d
    xor ecx, ecx
.sum_top:
    movzx r9d, byte [r11 + rcx]
    add eax, r9d
    inc ecx
    cmp ecx, ebx
    jb .sum_top
.no_top:
    test r8d, 1
    jz .no_left
    inc r10d
    lea r9, [rdi - 1]
    xor ecx, ecx
.sum_left:
    movzx edx, byte [r9]
    add eax, edx
    add r9, rsi
    inc ecx
    cmp ecx, ebx
    jb .sum_left
.no_left:
    test r10d, r10d
    jnz .average
    mov eax, 128
    jmp .flat
.average:
    ; over size pixels per side, rounded
    mov ecx, 3
    cmp ebx, 8
    je .sized
    mov ecx, 4
.sized:
    lea ecx, [rcx + r10 - 1]
    mov edx, 1
    shl edx, cl
    shr edx, 1
    add eax, edx
    shr eax, cl
.flat:
    imul eax, eax, 0x01010101
    mov edx, ebx
.flat_row:
    xor ecx, ecx
.flat_pixels:
    mov [rdi + rcx], eax
    add ecx, 4
    cmp ecx, ebx
    jb .flat_pixels
    add rdi, rsi
    dec edx
    jnz .flat_row
    jmp .out

.vertical:
    mov edx, ebx
.vertical_row:
    xor ecx, ecx
.vertical_pixels:
    mov eax, [r11 + rcx]
    mov [rdi + rcx], eax
    add ecx, 4
    cmp ecx, ebx
    jb .vertical_pixels
    add rdi, rsi
    dec edx
    jnz .vertical_row
    jmp .out

.horizontal:
    mov edx, ebx
.horizontal_row:
    movzx eax, byte [rdi - 1]
    imul eax, eax, 0x01010101
    xor ecx, ecx
.horizontal_pixels:
    mov [rdi + rcx], eax
    add ecx, 4
    cmp ecx, ebx
    jb .horizontal_pixels
    add rdi, rsi
    dec edx
    jnz .horizontal_row
    jmp .out

.tm:
    movzx r9d, byte [r11 - 1]       ; above and left
    mov edx, ebx
.tm_row:
    movzx r10d, byte [rdi - 1]
    sub r10d, r9d
    xor ecx, ecx
.tm_pixel:
    movzx eax, byte [r11 + rcx]
    add eax, r10d
    CLIP8
    mov [rdi + rcx], al
    inc ecx
    cmp ecx, ebx
    jb .tm_pixel
    add rdi, rsi
    dec edx
    jnz .tm_row
.out:
    pop rbx
    ret
