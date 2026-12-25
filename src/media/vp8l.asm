; WebP lossless (VP8L). Pixels are dwords 0xAARRGGBB.
;
;   vp8l_decode(data, len)             a stream with its header
;       -> rax = pixels, edx = width, ecx = height
;   vp8l_stream(data, len, w, h)       without one, as the ALPH chunk holds it
;       -> rax = pixels
;   vp8l_encode(pixels, w, h, flags)   to the output
;       flags: 1 write the header, 2 subtract green, 4 some alpha

%include "macros.inc"
%include "media.inc"

extern m_fail, m_alloc, m_mark, m_release
extern out_byte
extern put_bits, build_lengths, make_codes, bit_buf, bit_count
extern vp8l_code_to_plane

%define MAX_ALPHABET (256 + 24 + 2048)

struc HUF
    .table  resd 256                    ; symbol | length << 16
    .count  resw 16
    .sorted resq 1
endstruc
%define GROUP_SIZE (5 * HUF_size)
%define LONG_CODE 0xff

struc LVL
    .xsize      resq 1
    .ysize      resq 1
    .cache      resq 1                  ; or 0
    .cache_bits resq 1
    .meta       resq 1                  ; group of each tile, or 0
    .meta_bits  resq 1
    .meta_w     resq 1
    .groups     resq 1
    .pixels     resq 1
    .total      resq 1
endstruc

struc XFORM
    .type  resq 1
    .bits  resq 1
    .xsize resq 1
    .data  resq 1
endstruc

section .rodata
code_order: db 17, 18, 0, 1, 2, 3, 4, 5, 16, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15

section .bss align=16
src_ptr:    resq 1
src_end:    resq 1
src_val:    resq 1
src_count:  resq 1
src_past:   resq 1                      ; bytes supplied beyond the end

xforms:     resb XFORM_size * 4
nxforms:    resq 1

clens:      resb MAX_ALPHABET
cl_huf:     resb HUF_size
cl_sorted:  resw 19

; the encoder's
freq:       resd 280 + 256 * 3 + 40
lens:       resb 280 + 256 * 3 + 40
codes:      resw 280 + 256 * 3 + 40
cl_freq:    resd 19
cl_len:     resb 19
cl_code:    resw 19

section .text

; -------------------------------------------------------------- reading ---

; bits_init(rdi = data, rsi = length)
bits_init:
    mov [src_ptr], rdi
    add rsi, rdi
    mov [src_end], rsi
    mov qword [src_val], 0
    mov qword [src_count], 0
    mov qword [src_past], 0
    ret

; refill() to more than 56 bits. Clobbers rax, rcx.
refill:
    push rdx
    mov rcx, [src_count]
.byte:
    cmp ecx, 56
    ja .out
    xor eax, eax
    mov rdx, [src_ptr]
    cmp rdx, [src_end]
    jae .past
    movzx eax, byte [rdx]
    inc qword [src_ptr]
    jmp .add
.past:
    inc qword [src_past]
    cmp qword [src_past], 64
    ja m_fail
.add:
    shl rax, cl
    or [src_val], rax
    add ecx, 8
    jmp .byte
.out:
    mov [src_count], rcx
    pop rdx
    ret

; read(ecx = 0..24 bits) -> eax. Clobbers rcx.
read:
    cmp [src_count], rcx
    jae .have
    push rcx
    call refill
    pop rcx
.have:
    mov rax, -1
    shl rax, cl
    not rax
    and rax, [src_val]
    shr qword [src_val], cl
    sub [src_count], rcx
    ret

%macro READ 1
    mov ecx, %1
    call read
%endmacro

; decode(rsi = HUF) -> eax = the symbol. Clobbers rcx, rdx.
decode:
    cmp qword [src_count], 15
    jae .have
    call refill
.have:
    mov eax, [src_val]
    and eax, 255
    mov eax, [rsi + HUF.table + rax * 4]
    mov ecx, eax
    shr ecx, 16
    cmp ecx, LONG_CODE
    je .long
    shr qword [src_val], cl
    sub [src_count], rcx
    movzx eax, ax
    ret
.long:
    push rbx
    push r8
    push r9
    xor eax, eax                    ; the code so far
    xor edx, edx                    ; index of the first of this length
    xor r8d, r8d                    ; first code of this length
    mov ebx, 1                      ; length
.bit:
    mov ecx, [src_val]
    and ecx, 1
    or eax, ecx
    shr qword [src_val], 1
    dec qword [src_count]
    movzx r9d, word [rsi + HUF.count + rbx * 2]
    mov ecx, eax
    sub ecx, r8d
    cmp ecx, r9d
    jb .found
    add edx, r9d
    add r8d, r9d
    add r8d, r8d
    add eax, eax
    inc ebx
    cmp ebx, 15
    jbe .bit
    jmp m_fail
.found:
    add edx, ecx
    mov rax, [rsi + HUF.sorted]
    movzx eax, word [rax + rdx * 2]
    pop r9
    pop r8
    pop rbx
    ret

; build(rdi = HUF with .sorted set, rsi = code lengths, rdx = how many)
build:
    push rbx
    push r12
    push r13
    sub rsp, 144                    ; next code per length, then next index
    mov r12, rdi
    mov r13, rsi
    xor eax, eax
    mov [r12 + HUF.count], rax
    mov [r12 + HUF.count + 8], rax
    mov [r12 + HUF.count + 16], rax
    mov [r12 + HUF.count + 24], rax
    xor ecx, ecx
    xor ebx, ebx                    ; symbols in use
    xor r8d, r8d                    ; the last of them
.count:
    movzx eax, byte [r13 + rcx]
    test eax, eax
    jz .uncounted
    cmp eax, 15
    ja m_fail
    inc word [r12 + HUF.count + rax * 2]
    inc ebx
    mov r8d, ecx
.uncounted:
    inc ecx
    cmp rcx, rdx
    jb .count
    test ebx, ebx
    jz m_fail
    cmp ebx, 1
    jne .canonical
    ; a lone symbol takes no bits
    mov eax, r8d
    mov rdi, r12
    mov ecx, 256
    rep stosd
    jmp .out

.canonical:
    ; the code must be complete
    mov eax, 1
    mov ecx, 1
.kraft:
    add eax, eax
    movzx r9d, word [r12 + HUF.count + rcx * 2]
    sub eax, r9d
    js m_fail
    inc ecx
    cmp ecx, 16
    jb .kraft
    test eax, eax
    jnz m_fail

    xor eax, eax                    ; code
    xor r9d, r9d                    ; index
    mov ecx, 1
.first:
    mov [rsp + rcx * 4], eax
    mov [rsp + 64 + rcx * 4], r9d
    movzx r10d, word [r12 + HUF.count + rcx * 2]
    add eax, r10d
    add eax, eax
    add r9d, r10d
    inc ecx
    cmp ecx, 16
    jb .first

    xor ebx, ebx                    ; symbol
.place:
    movzx ecx, byte [r13 + rbx]
    test ecx, ecx
    jz .next
    mov eax, [rsp + 64 + rcx * 4]
    inc dword [rsp + 64 + rcx * 4]
    mov r8, [r12 + HUF.sorted]
    mov [r8 + rax * 2], bx
    mov eax, [rsp + rcx * 4]        ; its code
    inc dword [rsp + rcx * 4]
    ; reversed, as the bits arrive
    xor r8d, r8d
    mov r9d, ecx
.reverse:
    shr eax, 1
    adc r8d, r8d
    dec r9d
    jnz .reverse
    cmp ecx, 8
    ja .longer
    mov eax, ecx
    shl eax, 16
    or eax, ebx
    mov r9d, 1
    shl r9d, cl
.fill:
    mov [r12 + HUF.table + r8 * 4], eax
    add r8d, r9d
    cmp r8d, 256
    jb .fill
    jmp .next
.longer:
    and r8d, 255
    mov dword [r12 + HUF.table + r8 * 4], LONG_CODE << 16
.next:
    inc ebx
    cmp rbx, rdx
    jb .place
.out:
    add rsp, 144
    pop r13
    pop r12
    pop rbx
    ret

; read_code(rdi = HUF with .sorted set, rsi = alphabet size): a code as the
; stream describes it
read_code:
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    sub rsp, 8
    mov r14, rdi
    mov r15, rsi
    lea rdi, [clens]
    mov rcx, r15
    xor eax, eax
    rep stosb
    READ 1
    test eax, eax
    jz .normal
    READ 1
    lea ebx, [rax + 1]              ; symbols
    READ 1
    lea ecx, [rax * 8]
    sub ecx, eax                    ; 7 more bits
    inc ecx
    call read
    cmp rax, r15
    jae m_fail
    mov byte [clens + rax], 1
    cmp ebx, 2
    jne .lengths_done
    READ 8
    cmp rax, r15
    jae m_fail
    mov byte [clens + rax], 1
    jmp .lengths_done

.normal:
    READ 4
    lea ebx, [rax + 4]              ; code length codes present
    lea rdi, [clens]                ; 19 lengths, at the start of the buffer
    xor r12d, r12d
.cl:
    READ 3
    lea rdx, [code_order]
    movzx edx, byte [rdx + r12]
    mov [clens + rdx], al
    inc r12d
    cmp r12d, ebx
    jb .cl
    lea rax, [cl_sorted]
    mov [cl_huf + HUF.sorted], rax
    lea rdi, [cl_huf]
    lea rsi, [clens]
    mov edx, 19
    call build
    lea rdi, [clens]
    mov rcx, r15
    cmp rcx, 19
    jae .wide
    mov ecx, 19
.wide:
    xor eax, eax
    rep stosb
    mov rbp, r15                    ; lengths to be read at most
    READ 1
    test eax, eax
    jz .counted
    READ 3
    lea ecx, [rax * 2 + 2]
    call read
    lea ebp, [rax + 2]
    cmp rbp, r15
    ja m_fail
.counted:
    xor ebx, ebx                    ; symbol
    mov r13d, 8                     ; the last length given
.symbol:
    cmp rbx, r15
    jae .lengths_done
    test ebp, ebp
    jz .lengths_done
    dec ebp
    lea rsi, [cl_huf]
    call decode
    cmp eax, 16
    jae .repeat
    mov [clens + rbx], al
    inc ebx
    test eax, eax
    jz .symbol
    mov r13d, eax
    jmp .symbol
.repeat:
    jne .zeros
    READ 2
    lea r12d, [rax + 3]
    mov eax, r13d
    jmp .run
.zeros:
    cmp eax, 17
    jne .many_zeros
    READ 3
    lea r12d, [rax + 3]
    xor eax, eax
    jmp .run
.many_zeros:
    READ 7
    lea r12d, [rax + 11]
    xor eax, eax
.run:
    lea rcx, [rbx + r12]
    cmp rcx, r15
    ja m_fail
.fill:
    mov [clens + rbx], al
    inc ebx
    dec r12d
    jnz .fill
    jmp .symbol

.lengths_done:
    mov rdi, r14
    lea rsi, [clens]
    mov rdx, r15
    call build
    add rsp, 8
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

; prefix_value(eax = symbol) -> eax: a length or distance code
prefix_value:
    cmp eax, 4
    jae .extra
    inc eax
    ret
.extra:
    push rbx
    mov ecx, eax
    sub ecx, 2
    shr ecx, 1
    and eax, 1
    add eax, 2
    shl eax, cl
    mov ebx, eax
    call read
    lea eax, [rax + rbx + 1]
    pop rbx
    ret

; subsample(rax = size, rcx = bits) -> rax
%macro SUBSAMPLE 0
    mov rdx, 1
    shl rdx, cl
    lea rax, [rax + rdx - 1]
    shr rax, cl
%endmacro

; ------------------------------------------------------------ one image ---

; read_groups(r15 = LVL, rcx = how many): their five codes each
read_groups:
    push rbx
    push r12
    push r13
    push r14
    push rbp
    mov r13, rcx
    mov rdi, rcx
    imul rdi, rdi, GROUP_SIZE
    call m_alloc
    mov [r15 + LVL.groups], rax
    mov r12, rax
    mov r14d, 280                   ; the green alphabet
    mov rcx, [r15 + LVL.cache_bits]
    test ecx, ecx
    jz .sized
    mov eax, 1
    shl eax, cl
    add r14d, eax
.sized:
    xor ebx, ebx                    ; which of the five
.code:
    mov ebp, r14d
    test ebx, ebx
    jz .alphabet
    mov ebp, 256
    cmp ebx, 4
    jb .alphabet
    mov ebp, 40
.alphabet:
    lea rdi, [rbp * 2]
    call m_alloc
    mov [r12 + HUF.sorted], rax
    mov rdi, r12
    mov rsi, rbp
    call read_code
    add r12, HUF_size
    inc ebx
    cmp ebx, 5
    jb .code
    dec r13
    jnz .sized
    pop rbp
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; insert p (eax) into the colour cache. Clobbers rcx, rdx.
%macro CACHE_INSERT 0
    mov rdx, [r15 + LVL.cache]
    test rdx, rdx
    jz %%none
    imul ecx, eax, 0x1e35a7bd
    push rax
    mov eax, ecx
    mov ecx, 32
    sub ecx, [r15 + LVL.cache_bits]
    shr eax, cl
    mov ecx, eax
    pop rax
    mov [rdx + rcx * 4], eax
%%none:
%endmacro

; image_data(r15 = LVL): the pixels
image_data:
    push rbx
    push rbp
    push r12
    push r13
    push r14
    sub rsp, 16
    mov r12, [r15 + LVL.pixels]
    xor r13d, r13d                  ; position
    mov r14, [r15 + LVL.total]
    xor ebx, ebx                    ; x
    xor ebp, ebp                    ; y
.pixel:
    cmp r13, r14
    jae .done
    mov rsi, [r15 + LVL.groups]
    cmp qword [r15 + LVL.meta], 0
    je .group
    mov rcx, [r15 + LVL.meta_bits]
    mov rax, rbp
    shr rax, cl
    imul rax, [r15 + LVL.meta_w]
    mov rdx, rbx
    shr rdx, cl
    add rax, rdx
    mov rdx, [r15 + LVL.meta]
    mov eax, [rdx + rax * 4]
    shr eax, 8
    and eax, 0xffff
    imul rax, rax, GROUP_SIZE
    add rsi, rax
.group:
    mov [rsp], rsi
    call decode
    cmp eax, 256
    jae .not_literal
    shl eax, 8
    mov [rsp + 8], eax              ; green
    mov rsi, [rsp]
    add rsi, HUF_size
    call decode                     ; red
    shl eax, 16
    or [rsp + 8], eax
    mov rsi, [rsp]
    add rsi, HUF_size * 2
    call decode                     ; blue
    or [rsp + 8], eax
    mov rsi, [rsp]
    add rsi, HUF_size * 3
    call decode                     ; alpha
    shl eax, 24
    or eax, [rsp + 8]
    jmp .single
.not_literal:
    cmp eax, 280
    jae .cached

    ; a copy of earlier pixels
    sub eax, 256
    call prefix_value
    mov [rsp + 8], eax              ; length
    mov rsi, [rsp]
    add rsi, HUF_size * 4
    call decode
    call prefix_value               ; distance code
    cmp eax, 120
    jbe .plane
    sub eax, 120
    jmp .distance
.plane:
    lea rdx, [vp8l_code_to_plane]
    movzx eax, byte [rdx + rax - 1]
    mov ecx, eax
    shr eax, 4                      ; rows up
    and ecx, 15
    imul rax, [r15 + LVL.xsize]
    add rax, 8
    sub rax, rcx                    ; columns left of 8
    cmp rax, 1
    jge .distance
    mov eax, 1
.distance:
    cmp rax, r13
    ja m_fail
    mov ecx, [rsp + 8]
    mov rdx, r14
    sub rdx, r13
    cmp rcx, rdx
    ja m_fail
    neg rax
    mov [rsp], rax
    mov [rsp + 8], rcx
.copy:
    mov rax, [rsp]
    add rax, r13
    mov eax, [r12 + rax * 4]
    mov [r12 + r13 * 4], eax
    CACHE_INSERT
    inc r13
    inc rbx
    cmp rbx, [r15 + LVL.xsize]
    jb .copied
    xor ebx, ebx
    inc rbp
.copied:
    dec qword [rsp + 8]
    jnz .copy
    jmp .pixel

.cached:
    sub eax, 280
    mov rdx, [r15 + LVL.cache]
    test rdx, rdx
    jz m_fail
    mov eax, [rdx + rax * 4]
.single:
    mov [r12 + r13 * 4], eax
    CACHE_INSERT
    inc r13
    inc rbx
    cmp rbx, [r15 + LVL.xsize]
    jb .pixel
    xor ebx, ebx
    inc rbp
    jmp .pixel
.done:
    add rsp, 16
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

; decode_image(rdi = width, rsi = height, rdx = 1 at the top level) -> rax =
; its pixels. Only the top level has transforms and several code groups.
decode_image:
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    sub rsp, LVL_size + 8
    mov r15, rsp
    mov [r15 + LVL.xsize], rdi
    mov [r15 + LVL.ysize], rsi
    mov rbx, rdx                    ; top level
    mov qword [r15 + LVL.cache], 0
    mov qword [r15 + LVL.cache_bits], 0
    mov qword [r15 + LVL.meta], 0
    mov qword [r15 + LVL.meta_bits], 0
    mov qword [r15 + LVL.meta_w], 0
    test rbx, rbx
    jz .no_transforms

    xor r12d, r12d                  ; the kinds seen
.transform:
    READ 1
    test eax, eax
    jz .no_transforms
    READ 2
    mov r13d, eax
    bts r12d, eax                   ; each at most once
    jc m_fail
    mov r14, [nxforms]
    imul r14, r14, XFORM_size
    lea r14, [xforms + r14]
    inc qword [nxforms]
    mov [r14 + XFORM.type], r13
    mov rax, [r15 + LVL.xsize]
    mov [r14 + XFORM.xsize], rax
    cmp r13d, 2                     ; subtract green: nothing to read
    je .transform
    cmp r13d, 3
    je .indexing
    ; predictor or colour: a value for each tile
    READ 3
    add eax, 2
    mov [r14 + XFORM.bits], rax
    mov ecx, eax
    mov rax, [r15 + LVL.ysize]
    SUBSAMPLE
    mov rsi, rax
    mov rax, [r15 + LVL.xsize]
    SUBSAMPLE
    mov rdi, rax
    xor edx, edx
    call decode_image
    mov [r14 + XFORM.data], rax
    jmp .transform
.indexing:
    READ 8
    lea ebp, [rax + 1]              ; colours
    mov rdi, rbp
    mov esi, 1
    xor edx, edx
    call decode_image
    mov rsi, rax
    mov edi, 256 * 4
    call m_alloc                    ; missing entries stay zero
    mov [r14 + XFORM.data], rax
    pxor xmm0, xmm0
    xor ecx, ecx
.palette:                           ; each colour adds to the one before
    movd xmm1, [rsi + rcx * 4]
    paddb xmm0, xmm1
    movd [rax + rcx * 4], xmm0
    inc ecx
    cmp ecx, ebp
    jb .palette
    xor eax, eax                    ; pixels per index, as a shift
    cmp ebp, 16
    ja .packed
    mov eax, 1
    cmp ebp, 4
    ja .packed
    mov eax, 2
    cmp ebp, 2
    ja .packed
    mov eax, 3
.packed:
    mov [r14 + XFORM.bits], rax
    mov ecx, eax
    mov rax, [r15 + LVL.xsize]
    SUBSAMPLE
    mov [r15 + LVL.xsize], rax
    jmp .transform

.no_transforms:
    READ 1
    test eax, eax
    jz .no_cache
    READ 4
    cmp eax, 1
    jb m_fail
    cmp eax, 11
    ja m_fail
    mov [r15 + LVL.cache_bits], rax
    mov ecx, eax
    mov edi, 4
    shl edi, cl
    call m_alloc
    mov [r15 + LVL.cache], rax
.no_cache:
    mov ebp, 1                      ; code groups
    test rbx, rbx
    jz .groups
    READ 1
    test eax, eax
    jz .groups
    READ 3
    add eax, 2
    mov [r15 + LVL.meta_bits], rax
    mov ecx, eax
    mov rax, [r15 + LVL.ysize]
    SUBSAMPLE
    mov r12, rax                    ; rows of tiles
    mov rax, [r15 + LVL.xsize]
    SUBSAMPLE
    mov [r15 + LVL.meta_w], rax
    mov rdi, rax
    mov rsi, r12
    xor edx, edx
    call decode_image
    mov [r15 + LVL.meta], rax
    imul r12, [r15 + LVL.meta_w]
    xor ecx, ecx
.highest:
    mov edx, [rax + rcx * 4]
    shr edx, 8
    and edx, 0xffff
    inc edx
    cmp edx, ebp
    cmova ebp, edx
    inc rcx
    cmp rcx, r12
    jb .highest
.groups:
    mov rcx, rbp
    call read_groups
    mov rax, [r15 + LVL.xsize]
    imul rax, [r15 + LVL.ysize]
    mov [r15 + LVL.total], rax
    lea rdi, [rax * 4]
    call m_alloc
    mov [r15 + LVL.pixels], rax
    call image_data
    mov rax, [r15 + LVL.pixels]

    test rbx, rbx
    jz .out
    mov r12, rax                    ; pixels
    mov r13, [r15 + LVL.ysize]
.undo:
    cmp qword [nxforms], 0
    je .undone
    dec qword [nxforms]
    mov r14, [nxforms]
    imul r14, r14, XFORM_size
    lea r14, [xforms + r14]
    mov rax, [r14 + XFORM.type]
    cmp eax, 1
    je .colour
    cmp eax, 2
    je .green
    cmp eax, 3
    je .index
    call undo_predictor
    jmp .undo
.colour:
    call undo_colour
    jmp .undo
.green:
    call undo_green
    jmp .undo
.index:
    call undo_indexing
    jmp .undo
.undone:
    mov rax, r12
.out:
    add rsp, LVL_size + 8
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

; ----------------------------------------------------------- transforms ---
; r12 = pixels, r13 = rows, r14 = XFORM; .xsize is the width they give

; the average of each byte of eax and edx, rounding down. Clobbers ecx, edx.
%macro AVERAGE 0
    mov ecx, eax
    and ecx, edx
    xor eax, edx
    shr eax, 1
    and eax, 0x7f7f7f7f
    add eax, ecx
%endmacro

; the predictors: rdi = the pixel, r8 = minus the row length in bytes -> eax
p_black:
    mov eax, 0xff000000
    ret
p_left:
    mov eax, [rdi - 4]
    ret
p_top:
    mov eax, [rdi + r8]
    ret
p_top_right:
    mov eax, [rdi + r8 + 4]
    ret
p_top_left:
    mov eax, [rdi + r8 - 4]
    ret
p_5:
    mov eax, [rdi - 4]
    mov edx, [rdi + r8 + 4]
    AVERAGE
    mov edx, [rdi + r8]
    AVERAGE
    ret
p_6:
    mov eax, [rdi - 4]
    mov edx, [rdi + r8 - 4]
    AVERAGE
    ret
p_7:
    mov eax, [rdi - 4]
    mov edx, [rdi + r8]
    AVERAGE
    ret
p_8:
    mov eax, [rdi + r8 - 4]
    mov edx, [rdi + r8]
    AVERAGE
    ret
p_9:
    mov eax, [rdi + r8]
    mov edx, [rdi + r8 + 4]
    AVERAGE
    ret
p_10:
    mov eax, [rdi + r8]
    mov edx, [rdi + r8 + 4]
    AVERAGE
    mov r9d, eax
    mov eax, [rdi - 4]
    mov edx, [rdi + r8 - 4]
    AVERAGE
    mov edx, r9d
    AVERAGE
    ret
p_select:                           ; top or left, whichever differs less
    movd xmm0, [rdi - 4]            ; left
    movd xmm1, [rdi + r8 - 4]       ; top left
    movd xmm2, [rdi + r8]           ; top
    psadbw xmm0, xmm1
    psadbw xmm2, xmm1
    movd eax, xmm0
    movd edx, xmm2
    cmp eax, edx
    mov eax, [rdi + r8]
    jle .top
    mov eax, [rdi - 4]
.top:
    ret
p_add_subtract:                     ; left + top - top left, clamped
    pxor xmm3, xmm3
    movd xmm0, [rdi - 4]
    movd xmm1, [rdi + r8]
    movd xmm2, [rdi + r8 - 4]
    punpcklbw xmm0, xmm3
    punpcklbw xmm1, xmm3
    punpcklbw xmm2, xmm3
    paddw xmm0, xmm1
    psubw xmm0, xmm2
    packuswb xmm0, xmm0
    movd eax, xmm0
    ret
p_half:                             ; a + (a - top left) / 2, a = avg
    mov eax, [rdi - 4]
    mov edx, [rdi + r8]
    AVERAGE
    pxor xmm3, xmm3
    movd xmm0, eax
    movd xmm2, [rdi + r8 - 4]
    punpcklbw xmm0, xmm3
    punpcklbw xmm2, xmm3
    movdqa xmm1, xmm0
    psubw xmm1, xmm2
    movdqa xmm2, xmm1
    psrlw xmm2, 15                  ; toward zero
    paddw xmm1, xmm2
    psraw xmm1, 1
    paddw xmm0, xmm1
    packuswb xmm0, xmm0
    movd eax, xmm0
    ret

section .data.rel.ro align=8
predictors:
    dq p_black, p_left, p_top, p_top_right, p_top_left, p_5, p_6, p_7
    dq p_8, p_9, p_10, p_select, p_add_subtract, p_half, p_black, p_black

section .text

; add eax to the pixel at rdi, byte by byte
%macro ADD_PIXEL 0
    movd xmm4, eax
    movd xmm5, [rdi]
    paddb xmm4, xmm5
    movd [rdi], xmm4
%endmacro

undo_predictor:
    push rbx
    push rbp
    push r15
    mov r10, [r14 + XFORM.xsize]
    mov r8, r10
    shl r8, 2
    neg r8                          ; a row up
    mov ecx, [r14 + XFORM.bits]
    mov rax, r10
    SUBSAMPLE
    mov r11, rax                    ; tiles per row
    mov rdi, r12
    add dword [rdi], 0xff000000     ; only the top byte changes
    mov rbx, 1                      ; the first row follows the left pixel
.first:
    cmp rbx, r10
    jae .first_done
    add rdi, 4
    mov eax, [rdi - 4]
    ADD_PIXEL
    inc rbx
    jmp .first
.first_done:
    mov rbp, 1                      ; y
.row:
    cmp rbp, r13
    jae .out
    add rdi, 4
    mov eax, [rdi + r8]             ; the first column follows the top one
    ADD_PIXEL
    mov ecx, [r14 + XFORM.bits]
    mov r15, rbp
    shr r15, cl
    imul r15, r11
    shl r15, 2
    add r15, [r14 + XFORM.data]     ; this row of tiles
    mov rbx, 1
.pixel:
    cmp rbx, r10
    jae .row_done
    add rdi, 4
    mov ecx, [r14 + XFORM.bits]
    mov rax, rbx
    shr rax, cl
    mov eax, [r15 + rax * 4]
    shr eax, 8
    and eax, 15
    lea rdx, [predictors]
    call [rdx + rax * 8]
    ADD_PIXEL
    inc rbx
    jmp .pixel
.row_done:
    inc rbp
    jmp .row
.out:
    pop r15
    pop rbp
    pop rbx
    ret

; (int8 multiplier * int8 colour) >> 5 into eax
%macro DELTA 2
    movsx eax, %1
    movsx edx, %2
    imul eax, edx
    sar eax, 5
%endmacro

undo_colour:
    push rbx
    push rbp
    mov r10, [r14 + XFORM.xsize]
    mov ecx, [r14 + XFORM.bits]
    mov rax, r10
    SUBSAMPLE
    mov r11, rax
    mov rdi, r12
    xor ebp, ebp                    ; y
.row:
    mov ecx, [r14 + XFORM.bits]
    mov r9, rbp
    shr r9, cl
    imul r9, r11
    shl r9, 2
    add r9, [r14 + XFORM.data]
    xor ebx, ebx
.pixel:
    mov ecx, [r14 + XFORM.bits]
    mov rax, rbx
    shr rax, cl
    mov r8d, [r9 + rax * 4]         ; green to red, green to blue, red to blue
    mov esi, [rdi]
    mov eax, esi
    shr eax, 8
    mov ecx, eax                    ; cl = green
    DELTA r8b, cl
    mov edx, esi
    shr edx, 16
    add eax, edx
    movzx eax, al                   ; the new red
    push rax
    mov eax, r8d
    shr eax, 8
    DELTA al, cl
    add esi, eax                    ; only its low byte is kept below
    shr r8d, 16
    pop rcx                         ; the new red
    DELTA r8b, cl
    add esi, eax
    mov eax, ecx
    ; keep alpha and green, then red and blue
    mov edx, [rdi]
    and edx, 0xff00ff00
    shl eax, 16
    or edx, eax
    movzx eax, sil
    or edx, eax
    mov [rdi], edx
    add rdi, 4
    inc rbx
    cmp rbx, r10
    jb .pixel
    inc rbp
    cmp rbp, r13
    jb .row
    pop rbp
    pop rbx
    ret

undo_green:
    mov rcx, [r14 + XFORM.xsize]
    imul rcx, r13
    mov rdi, r12
.pixel:
    mov eax, [rdi]
    mov edx, eax
    shr edx, 8
    movzx edx, dl
    imul edx, edx, 0x00010001
    mov esi, eax
    and esi, 0x00ff00ff
    add esi, edx
    and esi, 0x00ff00ff
    and eax, 0xff00ff00
    or eax, esi
    mov [rdi], eax
    add rdi, 4
    dec rcx
    jnz .pixel
    ret

; widen each index to its colour, into new pixels
undo_indexing:
    push rbx
    push rbp
    push r15
    mov r10, [r14 + XFORM.xsize]
    mov ecx, [r14 + XFORM.bits]
    mov rax, r10
    SUBSAMPLE
    mov r11, rax                    ; packed pixels per row
    mov rdi, r10
    imul rdi, r13
    shl rdi, 2
    call m_alloc
    mov r15, rax
    mov r8, [r14 + XFORM.data]      ; the colours
    mov ecx, [r14 + XFORM.bits]
    mov r9d, 8
    shr r9d, cl                     ; bits per index
    mov rdi, rax
    xor ebp, ebp                    ; y
.row:
    mov rsi, rbp
    imul rsi, r11
    lea rsi, [r12 + rsi * 4]
    xor ebx, ebx
.pixel:
    mov ecx, [r14 + XFORM.bits]
    mov rax, rbx
    shr rax, cl
    mov edx, [rsi + rax * 4]
    shr edx, 8                      ; green holds the indices
    mov eax, 1
    shl eax, cl
    dec eax
    and eax, ebx                    ; which of them
    imul eax, r9d
    mov ecx, eax
    shr edx, cl
    mov ecx, r9d
    mov eax, 1
    shl eax, cl
    dec eax
    and edx, eax
    mov eax, [r8 + rdx * 4]
    mov [rdi], eax
    add rdi, 4
    inc rbx
    cmp rbx, r10
    jb .pixel
    inc rbp
    cmp rbp, r13
    jb .row
    mov r12, r15
    pop r15
    pop rbp
    pop rbx
    ret

; vp8l_decode(rdi = data, rsi = length) -> rax = pixels, edx = width,
; ecx = height
FUNC vp8l_decode
    push rbx
    push r12
    sub rsp, 8
    cmp rsi, 5
    jb m_fail
    cmp byte [rdi], 0x2f
    jne m_fail
    inc rdi
    dec rsi
    call bits_init
    READ 14
    lea ebx, [rax + 1]
    READ 14
    lea r12d, [rax + 1]
    READ 1                          ; whether alpha is used: a hint
    READ 3
    test eax, eax
    jnz m_fail
    mov eax, ebx
    imul rax, r12
    cmp rax, MEDIA_PIXELS_MAX
    ja m_fail
    mov qword [nxforms], 0
    mov rdi, rbx
    mov rsi, r12
    mov edx, 1
    call decode_image
    mov edx, ebx
    mov ecx, r12d
    add rsp, 8
    pop r12
    pop rbx
    ret

; vp8l_stream(rdi = data, rsi = length, rdx = width, rcx = height) -> rax
FUNC vp8l_stream
    push rdx
    push rcx
    sub rsp, 8
    call bits_init
    add rsp, 8
    pop rsi
    pop rdi
    mov qword [nxforms], 0
    mov edx, 1
    jmp decode_image

; -------------------------------------------------------------- writing ---

%define GREEN_AT 0
%define RED_AT   280
%define BLUE_AT  (280 + 256)
%define ALPHA_AT (280 + 512)
%define DIST_AT  (280 + 768)
%define SYMBOLS  (280 + 768 + 40)

; PUT value, count
%macro PUT 2
    mov eax, %1
    mov ecx, %2
    call put_bits
%endmacro

; prefix(eax = value >= 1) -> eax = symbol, ecx = extra bits, edx = their value
prefix:
    cmp eax, 4
    ja .long
    dec eax
    xor ecx, ecx
    xor edx, edx
    ret
.long:
    dec eax
    bsr ecx, eax
    dec ecx                         ; extra bits
    mov edx, eax
    shr edx, cl
    and edx, 1                      ; the second highest bit
    push rdx
    mov edx, 1
    shl edx, cl
    dec edx
    and edx, eax
    pop rax
    lea eax, [rax + rcx * 2 + 2]
    ret

; write_code(rdi = first symbol, rsi = how many): from their counts, choose a
; code, describe it, and leave its lengths and codes
write_code:
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    sub rsp, 8
    mov r12, rdi                    ; first symbol
    mov r13, rsi                    ; how many
    lea rbx, [freq + r12 * 4]
    lea r14, [lens + r12]
    lea r15, [codes + r12 * 2]
    mov rdi, r14
    mov rcx, r13
    xor eax, eax
    rep stosb
    mov rdi, r15
    mov rcx, r13
    rep stosw

    xor ecx, ecx
    xor ebp, ebp                    ; symbols in use
    xor r8d, r8d                    ; the first two of them
    xor r9d, r9d
.used:
    cmp dword [rbx + rcx * 4], 0
    je .unused
    inc ebp
    cmp ebp, 1
    jne .not_first
    mov r8d, ecx
    jmp .unused
.not_first:
    cmp ebp, 2
    jne .unused
    mov r9d, ecx
.unused:
    inc ecx
    cmp rcx, r13
    jb .used
    cmp ebp, 2
    ja .normal
    cmp r8d, 256
    jae .normal
    cmp r9d, 256
    jae .normal

    ; one or two symbols, named outright
    mov [rsp], r9d
    PUT 1, 1
    xor eax, eax
    cmp ebp, 2
    sete al
    mov ecx, 1
    call put_bits
    cmp r8d, 1
    ja .first_wide
    PUT 0, 1
    PUT r8d, 1
    jmp .first_done
.first_wide:
    PUT 1, 1
    PUT r8d, 8
.first_done:
    cmp ebp, 2
    jne .out
    PUT [rsp], 8
    mov byte [r14 + r8], 1
    mov eax, [rsp]
    mov byte [r14 + rax], 1
    mov word [r15 + rax * 2], 1
    jmp .out

.normal:
    mov rdi, rbx
    mov rsi, r13
    mov rdx, r14
    mov ecx, 15
    call build_lengths
    mov rdi, r14
    mov rsi, r13
    mov rdx, r15
    call make_codes
    ; the lengths, themselves coded, with runs of zeros
    lea rdi, [cl_freq]
    mov ecx, 19
    xor eax, eax
    rep stosd
    xor ebp, ebp                    ; pass: 0 counts, 1 writes
.pass:
    xor ebx, ebx                    ; symbol
.length:
    movzx eax, byte [r14 + rbx]
    test eax, eax
    jnz .single
    mov ecx, 1                      ; zeros from here
.zeros:
    lea rdx, [rbx + rcx]
    cmp rdx, r13
    jae .zeros_done
    cmp ecx, 138
    jae .zeros_done
    cmp byte [r14 + rdx], 0
    jne .zeros_done
    inc ecx
    jmp .zeros
.zeros_done:
    cmp ecx, 3
    jb .single
    add ebx, ecx
    mov eax, 17
    mov r8d, 3                      ; extra bits
    lea r9d, [rcx - 3]
    cmp ecx, 11
    jb .run
    mov eax, 18
    mov r8d, 7
    lea r9d, [rcx - 11]
.run:
    call .emit
    test ebp, ebp
    jz .next_length
    PUT r9d, r8d
    jmp .next_length
.single:
    call .emit
    inc ebx
.next_length:
    cmp rbx, r13
    jb .length
    test ebp, ebp
    jnz .out
    lea rdi, [cl_freq]
    mov esi, 19
    lea rdx, [cl_len]
    mov ecx, 7
    call build_lengths
    lea rdi, [cl_len]
    mov esi, 19
    lea rdx, [cl_code]
    call make_codes
    PUT 0, 1                        ; not the simple form
    PUT 19 - 4, 4
    xor ebx, ebx
.cl:
    lea rax, [code_order]
    movzx eax, byte [rax + rbx]
    movzx eax, byte [cl_len + rax]
    mov ecx, 3
    call put_bits
    inc ebx
    cmp ebx, 19
    jb .cl
    PUT 0, 1                        ; a length for every symbol
    mov ebp, 1
    jmp .pass

; count or write the code length symbol eax
.emit:
    test ebp, ebp
    jnz .write
    inc dword [cl_freq + rax * 4]
    ret
.write:
    movzx ecx, byte [cl_len + rax]
    movzx eax, word [cl_code + rax * 2]
    jmp put_bits

.out:
    add rsp, 8
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

; put the code of the symbol eax
%macro PUT_SYMBOL 0
    movzx ecx, byte [lens + rax]
    movzx eax, word [codes + rax * 2]
    call put_bits
%endmacro

; match(rbx = pixels, r12 = position, r13 = total, rdx = distance) -> ecx =
; how many pixels repeat from there, at most 4096
match:
    mov r8, r12
    shl r8, 2
    add r8, rbx
    mov r9, rdx
    shl r9, 2
    neg r9
    mov r10, r13
    sub r10, r12
    mov eax, 4096
    cmp r10, rax
    cmova r10, rax
    xor ecx, ecx
.next:
    cmp rcx, r10
    jae .out
    mov eax, [r8 + rcx * 4]
    lea r11, [r8 + r9]
    cmp eax, [r11 + rcx * 4]
    jne .out
    inc ecx
    jmp .next
.out:
    ret

; vp8l_encode(rdi = pixels, rsi = width, rdx = height, rcx = flags)
FUNC vp8l_encode
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    sub rsp, 72
    mov [rsp], rsi                  ; width
    mov [rsp + 8], rdx              ; height
    mov [rsp + 16], rcx             ; flags
    mov r13, rsi
    imul r13, rdx                   ; total
    mov rbp, rdi
    call m_mark
    mov [rsp + 24], rax
    lea rdi, [r13 * 4 + 16]
    call m_alloc
    mov rbx, rax                    ; the pixels as coded
    xor ecx, ecx
.copy:
    mov eax, [rbp + rcx * 4]
    test qword [rsp + 16], 2
    jz .kept
    mov edx, eax
    shr edx, 8
    movzx edx, dl
    imul edx, edx, 0x00010001
    mov esi, eax
    and esi, 0x00ff00ff
    add esi, 0x01000100
    sub esi, edx
    and esi, 0x00ff00ff
    and eax, 0xff00ff00
    or eax, esi
.kept:
    mov [rbx + rcx * 4], eax
    inc rcx
    cmp rcx, r13
    jb .copy
    lea rdi, [r13 * 8]
    call m_alloc
    mov [rsp + 56], rax             ; tokens: distance code, then length
    mov edi, 65536 * 4
    call m_alloc
    mov rbp, rax                    ; the last position of each pair
    lea rdi, [freq]
    mov ecx, SYMBOLS
    xor eax, eax
    rep stosd

    xor r12d, r12d                  ; position
    xor r15d, r15d                  ; tokens
.position:
    cmp r12, r13
    jae .gathered
    mov dword [rsp + 32], 0         ; best length
    mov qword [rsp + 40], 0         ; and distance
%macro TRY 1
    mov rdx, %1
    call match
    cmp ecx, [rsp + 32]
    jbe %%no
    mov [rsp + 32], ecx
    mov [rsp + 40], rdx
%%no:
%endmacro
    cmp r12, 1
    jb .no_left
    TRY 1
.no_left:
    cmp r12, [rsp]
    jb .no_above
    TRY [rsp]
.no_above:
    lea rax, [r12 + 1]
    cmp rax, r13
    jae .choose
    imul eax, [rbx + r12 * 4], 0x1e35a7bd
    imul ecx, [rbx + r12 * 4 + 4], -0x61c8864f
    xor eax, ecx
    shr eax, 16
    mov edx, [rbp + rax * 4]        ; position + 1
    lea ecx, [r12 + 1]
    mov [rbp + rax * 4], ecx
    test edx, edx
    jz .choose
    mov rax, r12
    dec rdx
    sub rax, rdx
    cmp rax, (1 << 20) - 120
    ja .choose
    TRY rax
.choose:
    mov r14, [rsp + 56]             ; tokens
    mov ecx, [rsp + 32]
    cmp ecx, 3
    jb .literal
    mov rax, [rsp + 40]             ; distance
    mov edx, 2                      ; left
    cmp rax, 1
    je .coded
    mov edx, 1                      ; above
    cmp rax, [rsp]
    je .coded
    lea edx, [rax + 120]
.coded:
    mov [r14 + r15 * 8], edx
    mov [r14 + r15 * 8 + 4], ecx
    inc r15
    mov [rsp + 48], edx
    mov eax, ecx
    call prefix
    inc dword [freq + GREEN_AT * 4 + 256 * 4 + rax * 4]
    mov eax, [rsp + 48]
    call prefix
    inc dword [freq + DIST_AT * 4 + rax * 4]
    ; remember the positions passed over
    mov ecx, [rsp + 32]
    lea rsi, [r12 + rcx]            ; the next position
.passed:
    inc r12
    cmp r12, rsi
    jae .position
    lea rax, [r12 + 1]
    cmp rax, r13
    jae .passed
    imul eax, [rbx + r12 * 4], 0x1e35a7bd
    imul ecx, [rbx + r12 * 4 + 4], -0x61c8864f
    xor eax, ecx
    shr eax, 16
    lea ecx, [r12 + 1]
    mov [rbp + rax * 4], ecx
    jmp .passed
.literal:
    mov eax, [rbx + r12 * 4]
    mov [r14 + r15 * 8], eax
    mov dword [r14 + r15 * 8 + 4], 0
    inc r15
    movzx ecx, ah
    inc dword [freq + GREEN_AT * 4 + rcx * 4]
    movzx ecx, al
    inc dword [freq + BLUE_AT * 4 + rcx * 4]
    shr eax, 16
    movzx ecx, al
    inc dword [freq + RED_AT * 4 + rcx * 4]
    movzx ecx, ah
    inc dword [freq + ALPHA_AT * 4 + rcx * 4]
    inc r12
    jmp .position

.gathered:
    mov qword [bit_buf], 0
    mov qword [bit_count], 0
    test qword [rsp + 16], 1
    jz .no_header
    mov edi, 0x2f
    call out_byte
    mov eax, [rsp]
    dec eax
    mov ecx, 14
    call put_bits
    mov eax, [rsp + 8]
    dec eax
    mov ecx, 14
    call put_bits
    mov eax, [rsp + 16]
    shr eax, 2
    and eax, 1
    mov ecx, 1
    call put_bits
    PUT 0, 3
.no_header:
    test qword [rsp + 16], 2
    jz .no_green
    PUT 1, 1                        ; a transform:
    PUT 2, 2                        ; subtract green
.no_green:
    PUT 0, 1                        ; no more transforms
    PUT 0, 1                        ; no colour cache
    PUT 0, 1                        ; one code group
    mov edi, GREEN_AT
    mov esi, 280
    call write_code
    mov edi, RED_AT
    mov esi, 256
    call write_code
    mov edi, BLUE_AT
    mov esi, 256
    call write_code
    mov edi, ALPHA_AT
    mov esi, 256
    call write_code
    mov edi, DIST_AT
    mov esi, 40
    call write_code

    mov r14, [rsp + 56]
    xor r12d, r12d
.token:
    cmp r12, r15
    jae .flush
    mov ebx, [r14 + r12 * 8]        ; pixel, or distance code
    mov ebp, [r14 + r12 * 8 + 4]    ; length
    inc r12
    test ebp, ebp
    jnz .copy_token
    movzx eax, bh
    add eax, GREEN_AT
    PUT_SYMBOL
    mov eax, ebx
    shr eax, 16
    movzx eax, al
    add eax, RED_AT
    PUT_SYMBOL
    movzx eax, bl
    add eax, BLUE_AT
    PUT_SYMBOL
    mov eax, ebx
    shr eax, 24
    add eax, ALPHA_AT
    PUT_SYMBOL
    jmp .token
.copy_token:
    mov eax, ebp
    call prefix
    push rcx
    push rdx
    add eax, GREEN_AT + 256
    PUT_SYMBOL
    pop rax
    pop rcx
    call put_bits
    mov eax, ebx
    call prefix
    push rcx
    push rdx
    add eax, DIST_AT
    PUT_SYMBOL
    pop rax
    pop rcx
    call put_bits
    jmp .token
.flush:
    cmp qword [bit_count], 0
    je .flushed
    mov edi, [bit_buf]
    call out_byte
    mov qword [bit_count], 0
    mov qword [bit_buf], 0
.flushed:
    mov rdi, [rsp + 24]
    call m_release
    add rsp, 72
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret
