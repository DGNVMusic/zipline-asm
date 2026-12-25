; AV1's arithmetic ("symbol") decoder (specification 8.2 and 8.3). The
; distributions are kept inverted, 32768 - cdf, followed by their use count.

%include "macros.inc"
%include "media.inc"
%include "av1.inc"

%define WSIZE 64
%define LOTS_OF_BITS 0x4000

section .bss align=16
sm_dif:     resq 1
sm_ptr:     resq 1
sm_end:     resq 1
sm_rng:     resd 1
sm_cnt:     resd 1

extern av1_default_cdfs, av1_default_coeff_cdfs, mem_copy

section .text

%ifdef AV1_TRACE
section .rodata
trace_sym:  db "s "
trace_bit:  db "b "
section .bss
trace_line: resb 64
section .text
; trace(esi = 0 symbol | 1 bool, eax = value, ecx = alphabet size)
trace:
    push rax
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    push r8
    push r9
    push r10
    push r11
    lea rdi, [trace_line]
    mov word [rdi], 's '
    test esi, esi
    jz .kind
    mov word [rdi], 'b '
.kind:
    add rdi, 2
    mov r8d, ecx
    call .number
    test esi, esi
    jnz .newline
    mov byte [rdi], ' '
    inc rdi
    mov eax, r8d
    call .number
.newline:
    mov byte [rdi], 10
    inc rdi
    lea rsi, [trace_line]
    mov rdx, rdi
    sub rdx, rsi
    mov edi, 2
    mov eax, 1
    syscall
    pop r11
    pop r10
    pop r9
    pop r8
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rbx
    pop rax
    ret
.number:
    mov ebx, 10
    xor r9d, r9d
.digit:
    xor edx, edx
    div ebx
    add edx, '0'
    push rdx
    inc r9d
    test eax, eax
    jnz .digit
.put:
    pop rdx
    mov [rdi], dl
    inc rdi
    dec r9d
    jnz .put
    ret
%endif

; av1_msac_init(rdi = data, rsi = size)
FUNC av1_msac_init
    mov [sm_ptr], rdi
    add rsi, rdi
    mov [sm_end], rsi
    mov rax, (1 << (WSIZE - 1)) - 1
    mov [sm_dif], rax
    mov dword [sm_rng], 0x8000
    mov dword [sm_cnt], -15
    ; falls into refill

; refill: tops the window up; changes rax, rcx, rdx, rsi
refill:
    mov rax, [sm_dif]
    mov rsi, [sm_ptr]
    mov ecx, WSIZE - 9 - 15
    sub ecx, [sm_cnt]               ; the shift of the next byte
    mov edx, [sm_cnt]
.byte:
    test ecx, ecx
    js .store
    cmp rsi, [sm_end]
    jae .end
    push rbx
    movzx ebx, byte [rsi]
    shl rbx, cl
    xor rax, rbx
    pop rbx
    inc rsi
    add edx, 8
    sub ecx, 8
    jmp .byte
.end:
    mov edx, LOTS_OF_BITS
.store:
    mov [sm_dif], rax
    mov [sm_ptr], rsi
    mov [sm_cnt], edx
    ret

; normalize: rax = dif, edx = rng; keeps both renormalised in the state
%macro NORMALIZE 0
    bsr ecx, edx
    neg ecx
    add ecx, 15                     ; 16 - width
    sub [sm_cnt], ecx
    inc rax
    shl rax, cl
    dec rax
    shl edx, cl
    mov [sm_dif], rax
    mov [sm_rng], edx
    cmp dword [sm_cnt], 0
    jge %%done
    call refill
%%done:
%endmacro

; av1_symbol(rdi = distribution, esi = number of symbols) -> eax
FUNC av1_symbol
    push r8
    push r9
    push r10
    push r11
    push rsi
    mov r8d, [sm_rng]
    mov r9d, r8d
    shr r9d, 8                      ; R >> 8
    mov r10, [sm_dif]
    mov r11, r10
    shr r11, WSIZE - 16             ; c
    mov edx, r8d                    ; v
    mov eax, -1
    lea ecx, [rsi * 4 - 4]          ; EC_MIN_PROB * (N - 1)
.search:
    mov r8d, edx                    ; u
    inc eax
    movzx edx, word [rdi + rax * 2]
    shr edx, 6
    imul edx, r9d
    shr edx, 1
    add edx, ecx
    sub ecx, 4
    cmp r11d, edx
    jb .search
    ; r8 = u, edx = v
    sub r8d, edx
    shl rdx, WSIZE - 16
    sub r10, rdx
    mov r9d, eax                    ; symbol

    cmp dword [g_disable_cdf_update], 0
    jne .updated
    ; rate = 3 + (count > 15) + (count > 31) + min(log2(N), 2)
    movzx ecx, word [rdi + rsi * 2]
    cmp ecx, 32
    jae .full
    inc word [rdi + rsi * 2]
.full:
    cmp ecx, 16
    mov edx, 3
    sbb edx, -1                     ; +1 when count > 15
    cmp ecx, 32
    sbb edx, -1
    bsr ecx, esi
    cmp ecx, 2
    jbe .log
    mov ecx, 2
.log:
    add ecx, edx
    lea edx, [rsi - 1]              ; entries to move
    xor eax, eax
.adapt:
    cmp eax, edx
    jae .updated
    movzx r11d, word [rdi + rax * 2]
    cmp eax, r9d
    jae .down
    mov esi, 32768
    sub esi, r11d
    shr esi, cl
    add [rdi + rax * 2], si
    inc eax
    jmp .adapt
.down:
    shr r11d, cl
    sub [rdi + rax * 2], r11w
    inc eax
    jmp .adapt
.updated:
    mov rax, r10
    mov edx, r8d
    NORMALIZE
    mov eax, r9d
%ifdef AV1_TRACE
    xor esi, esi
    mov ecx, [rsp]
    call trace
%endif
    pop rsi
    pop r11
    pop r10
    pop r9
    pop r8
    ret

; av1_bool() -> eax, a bit coded with equal odds
FUNC av1_bool
    mov rax, [sm_dif]
    mov edx, [sm_rng]
    mov ecx, edx
    shr ecx, 8
    shl ecx, 7                      ; (R >> 8) * (16384 >> 6) >> 1
    add ecx, 4                      ; v
    mov esi, ecx
    shl rsi, WSIZE - 16             ; vw
    cmp rax, rsi
    jb .one
    sub edx, ecx
    sub rax, rsi
    NORMALIZE
    xor eax, eax
    jmp .out
.one:
    mov edx, ecx
    NORMALIZE
    mov eax, 1
.out:
%ifdef AV1_TRACE
    mov ecx, eax
    mov esi, 1
    call trace
%endif
    ret

; av1_literal(edi = bits) -> eax
FUNC av1_literal
    push rbx
    push r8
    xor ebx, ebx
    mov r8d, edi
.bit:
    test r8d, r8d
    jz .done
    push rdi
    call av1_bool
    pop rdi
    lea ebx, [rbx * 2 + rax]
    dec r8d
    jmp .bit
.done:
    mov eax, ebx
    pop r8
    pop rbx
    ret

; av1_cdfs_init(edi = the coefficient context 0..3): the tile starts from the
; default distributions
FUNC av1_cdfs_init
    push rbx
    mov ebx, edi
    lea rdi, [g_cdf]
    lea rsi, [av1_default_cdfs]
    mov edx, CDF_NONCOEFF_BYTES
    call mem_copy
    imul eax, ebx, CDF_COEFF_BYTES
    lea rdi, [g_cdf + CDF_NONCOEFF_BYTES]
    lea rsi, [av1_default_coeff_cdfs]
    add rsi, rax
    mov edx, CDF_COEFF_BYTES
    call mem_copy
    pop rbx
    ret
