; AVIF: the ISOBMFF/HEIF container (ISO/IEC 14496-12, 23008-12, the AV1
; image file format) around the AV1 decoder, and the conversion of its YUV
; to RGBA.
;
; The primary item is decoded: one AV1 picture or a grid of them, with its
; alpha auxiliary item, colour description, clean aperture, rotation, mirroring
; and Exif. Of a sequence that is the still picture it carries, or its first
; frame.

%include "macros.inc"
%include "media.inc"
%include "av1.inc"

global avif_decode

extern m_fail, m_alloc, m_mark, m_release
extern pic, pic_alloc
extern av1_decode

%define TAG(a, b, c, d) ((a) | ((b) << 8) | ((c) << 16) | ((d) << 24))
%define MAX_TILES   4096

; a decoded image item
struc IMG
    .y:         resq 1
    .u:         resq 1
    .v:         resq 1
    .stride_y:  resq 1                  ; in samples
    .stride_c:  resq 1
    .w:         resd 1
    .h:         resd 1
    .depth:     resd 1
    .sub_x:     resd 1
    .sub_y:     resd 1
    .mono:      resd 1
    .matrix:    resd 1
    .range:     resd 1                  ; 1: full
endstruc

section .bss align=16

img:            resb IMG_size

file:           resq 1
file_end:       resq 1
cur:            resq 1                  ; the reader
lim:            resq 1

; the parts of the meta box: payload and end of each
pitm:           resq 2
iloc:           resq 2
iinf:           resq 2
iref:           resq 2
ipco:           resq 2
ipma:           resq 2
idat:           resq 2

primary:        resd 1
alpha_item:     resd 1
premultiplied:  resd 1

; the associations of one item
as_cur:         resq 1
as_end:         resq 1
as_left:        resd 1
as_wide:        resd 1

; the targets of a reference
ref_count:      resd 1
refs:           resd MAX_TILES

nclx_seen:      resd 1
nclx_matrix:    resd 1
nclx_range:     resd 1

grid_rows:      resd 1
grid_cols:      resd 1
grid_w:         resd 1
grid_h:         resd 1
tile_w:         resd 1
tile_h:         resd 1
canvas:         resb IMG_size

; conversion
k_y:            resd 1
k_yoff:         resd 1
k_half:         resd 1
k_rv:           resd 1
k_bu:           resd 1
k_gu:           resd 1
k_gv:           resd 1
k_c:            resd 1                  ; the chroma scale
cv_u:           resd 1
cv_v:           resd 1

turned:         resd 1                  ; some transform was applied

section .rodata
align 4
; matrix coefficients as 16.16: 2(1-Kr), 2(1-Kb), 2Kb(1-Kb)/Kg, 2Kr(1-Kr)/Kg
coef_601:       dd 91881, 116130, 22554, 46802
coef_709:       dd 103206, 121609, 12277, 30679
coef_fcc:       dd 91750, 116654, 21749, 46652
coef_240:       dd 103285, 119668, 14852, 31235
coef_2020:      dd 96639, 123299, 10784, 37444
alpha_urn:      db "urn:mpeg:mpegB:cicp:systems:auxiliary:alpha", 0
alpha_urn_len   equ $ - alpha_urn
alpha_urn2:     db "urn:mpeg:hevc:2015:auxid:1", 0
alpha_urn2_len  equ $ - alpha_urn2

section .text

; -- reading --------------------------------------------------------------------

; rd(edi = bytes, 0 to 8) -> rax, big-endian, from cur
rd:
    xor eax, eax
    mov rdx, [cur]
.byte:
    test edi, edi
    jz .done
    cmp rdx, [lim]
    jae m_fail
    shl rax, 8
    mov al, [rdx]
    inc rdx
    dec edi
    jmp .byte
.done:
    mov [cur], rdx
    ret

%macro RD 1
    mov edi, %1
    call rd
%endmacro

; next_box(rdi = position, rsi = end) -> CF set when there is none; else
; eax = type, r8 = payload, r9 = end of the box
next_box:
    mov rax, rsi
    sub rax, rdi
    cmp rax, 8
    jl .none
    mov ecx, [rdi]
    bswap ecx                       ; rcx = size
    mov edx, 8
    cmp ecx, 1
    jne .short
    cmp rax, 16
    jl m_fail
    mov rcx, [rdi + 8]
    bswap rcx
    mov edx, 16
    jmp .sized
.short:
    test ecx, ecx
    jnz .sized
    mov rcx, rax                    ; to the end
.sized:
    cmp rcx, rdx
    jb m_fail
    cmp rcx, rax
    ja m_fail
    lea r8, [rdi + rdx]
    lea r9, [rdi + rcx]
    mov eax, [rdi + 4]
    clc
    ret
.none:
    stc
    ret

; open(rsi = a part's two words): the reader over it, fails when it is absent
open:
    mov rax, [rsi]
    test rax, rax
    jz m_fail
    mov [cur], rax
    mov rax, [rsi + 8]
    mov [lim], rax
    ret

; -- the meta box ---------------------------------------------------------------

parse_file:
    push rbx
    push r12
    mov rdi, [file]
.top:
    mov rsi, [file_end]
    call next_box
    jc m_fail                       ; no meta box
    mov rdi, r9
    cmp eax, TAG('m', 'e', 't', 'a')
    jne .top
    lea rbx, [r8 + 4]               ; past version and flags
    mov r12, r9
.child:
    mov rdi, rbx
    mov rsi, r12
    call next_box
    jc .done
    mov rbx, r9
%macro PART 5
    cmp eax, TAG(%1, %2, %3, %4)
    jne %%not
    mov [%5], r8
    mov [%5 + 8], r9
    jmp .child
%%not:
%endmacro
    PART 'p', 'i', 't', 'm', pitm
    PART 'i', 'l', 'o', 'c', iloc
    PART 'i', 'i', 'n', 'f', iinf
    PART 'i', 'r', 'e', 'f', iref
    PART 'i', 'd', 'a', 't', idat
    cmp eax, TAG('i', 'p', 'r', 'p')
    jne .child
.prop:
    mov rdi, r8
    mov rsi, rbx                    ; the end of iprp
    call next_box
    jc .child
    cmp eax, TAG('i', 'p', 'c', 'o')
    jne .not_co
    mov [ipco], r8
    mov [ipco + 8], r9
.not_co:
    cmp eax, TAG('i', 'p', 'm', 'a')
    jne .not_ma
    cmp qword [ipma], 0             ; the first of them
    jne .not_ma
    mov [ipma], r8
    mov [ipma + 8], r9
.not_ma:
    mov r8, r9
    jmp .prop
.done:
    lea rsi, [pitm]
    call open
    RD 1
    mov ebx, eax                    ; version
    RD 3
    mov edi, 2
    test ebx, ebx
    jz .id
    mov edi, 4
.id:
    call rd
    mov [primary], eax
    pop r12
    pop rbx
    ret

; item_type(edi = id) -> eax = its type, 0 when it is not listed
item_type:
    push rbx
    push r12
    push r13
    mov r12d, edi
    lea rsi, [iinf]
    call open
    RD 1
    mov ebx, eax
    RD 3
    mov edi, 2
    test ebx, ebx
    jz .count
    mov edi, 4
.count:
    call rd
    mov r13, [cur]
.entry:
    mov rdi, r13
    mov rsi, [iinf + 8]
    call next_box
    jc .missing
    mov r13, r9
    cmp eax, TAG('i', 'n', 'f', 'e')
    jne .entry
    mov [cur], r8
    mov [lim], r9
    RD 1
    cmp eax, 2
    jb .entry                       ; versions without a type
    mov ebx, eax
    RD 3
    mov edi, 2
    cmp ebx, 2
    je .id
    mov edi, 4
.id:
    call rd
    cmp eax, r12d
    jne .entry
    RD 2                            ; protection
    test eax, eax
    jnz m_fail                      ; an encrypted item
    mov rax, [cur]
    lea rdx, [rax + 4]
    cmp rdx, [lim]
    ja m_fail
    mov eax, [rax]
    jmp .out
.missing:
    xor eax, eax
.out:
    pop r13
    pop r12
    pop rbx
    ret

; item_data(edi = id) -> rax = its bytes, rdx = their number. An item in
; several extents is put together in the arena.
item_data:
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    sub rsp, 72
    mov r12d, edi                   ; the id
    lea rsi, [iloc]
    call open
    RD 1
    mov [rsp], eax                  ; version
    cmp eax, 2
    ja m_fail
    RD 3
    RD 1
    mov ecx, eax
    shr ecx, 4
    mov [rsp + 4], ecx              ; offset_size
    and eax, 15
    mov [rsp + 8], eax              ; length_size
    RD 1
    mov ecx, eax
    shr ecx, 4
    mov [rsp + 12], ecx             ; base_offset_size
    and eax, 15
    cmp dword [rsp], 0
    jne .indexed
    xor eax, eax
.indexed:
    mov [rsp + 16], eax             ; index_size
    cmp dword [rsp + 4], 8
    ja m_fail
    cmp dword [rsp + 8], 8
    ja m_fail
    cmp dword [rsp + 12], 8
    ja m_fail
    cmp dword [rsp + 16], 8
    ja m_fail
    mov edi, 2
    cmp dword [rsp], 2
    jb .count
    mov edi, 4
.count:
    call rd
    mov ebp, eax                    ; items
.item:
    test ebp, ebp
    jz m_fail
    dec ebp
    mov edi, 2
    cmp dword [rsp], 2
    jb .id
    mov edi, 4
.id:
    call rd
    mov r13d, eax
    xor eax, eax
    cmp dword [rsp], 0
    je .method
    RD 2
    and eax, 15
.method:
    mov [rsp + 20], eax             ; construction_method
    RD 2                            ; data_reference_index
    mov edi, [rsp + 12]
    call rd
    mov r14, rax                    ; base_offset
    RD 2
    mov r15d, eax                   ; extents
    cmp r13d, r12d
    je .found
    ; skip the extents
    mov eax, [rsp + 16]
    add eax, [rsp + 4]
    add eax, [rsp + 8]
    imul rax, r15
    add rax, [cur]
    cmp rax, [lim]
    ja m_fail
    mov [cur], rax
    jmp .item

.found:
    ; where the offsets point into
    mov rax, [file]
    mov rcx, [file_end]
    cmp dword [rsp + 20], 0
    je .source
    cmp dword [rsp + 20], 1
    jne m_fail
    mov rax, [idat]
    mov rcx, [idat + 8]
    test rax, rax
    jz m_fail
.source:
    mov [rsp + 24], rax             ; start of the source
    sub rcx, rax
    mov [rsp + 32], rcx             ; its length
    test r15d, r15d
    jz m_fail
    cmp r15d, 4096
    ja m_fail
    mov rax, [cur]
    mov [rsp + 40], rax             ; the extents
    xor ebx, ebx                    ; total length
    mov ebp, r15d
.measure:
    call .extent
    add rbx, rdx
    mov rax, [file_end]
    sub rax, [file]
    cmp rbx, rax
    ja m_fail                       ; more than the file holds
    dec ebp
    jnz .measure
    cmp r15d, 1
    jne .join
    mov rax, [rsp + 40]
    mov [cur], rax
    call .extent
    jmp .out
.join:
    mov rdi, rbx
    call m_alloc
    mov [rsp + 48], rax
    mov r13, rax
    mov rax, [rsp + 40]
    mov [cur], rax
    mov ebp, r15d
.copy:
    call .extent
    mov rsi, rax
    mov rdi, r13
    mov rcx, rdx
    rep movsb
    mov r13, rdi
    dec ebp
    jnz .copy
    mov rax, [rsp + 48]
    mov rdx, rbx
.out:
    add rsp, 72
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

; the next extent -> rax = its bytes, rdx = length. Called with the frame of
; item_data one return address down.
.extent:
    mov edi, [rsp + 8 + 16]
    call rd
    mov edi, [rsp + 8 + 4]
    call rd
    add rax, r14
    jc m_fail
    push rax                        ; offset
    mov edi, [rsp + 16 + 8]
    call rd
    mov rdx, rax                    ; length
    pop rax
    cmp rax, [rsp + 8 + 32]
    ja m_fail
    mov rcx, [rsp + 8 + 32]
    sub rcx, rax                    ; left after the offset
    test rdx, rdx
    jnz .stated
    mov rdx, rcx                    ; 0: all that is left
.stated:
    cmp rdx, rcx
    ja m_fail
    add rax, [rsp + 8 + 24]
    ret

; assoc_open(edi = id): the reader of the item's properties
assoc_open:
    push rbx
    push r12
    push r13
    mov r12d, edi
    mov dword [as_left], 0
    cmp qword [ipma], 0
    je .out
    lea rsi, [ipma]
    call open
    RD 1
    mov ebx, eax                    ; version
    RD 3
    and eax, 1
    mov [as_wide], eax
    RD 4
    mov r13d, eax                   ; entries
.entry:
    test r13d, r13d
    jz .out
    dec r13d
    mov edi, 2
    test ebx, ebx
    jz .id
    mov edi, 4
.id:
    call rd
    cmp eax, r12d
    je .found
    RD 1                            ; associations
    mov ecx, [as_wide]
    shl eax, cl
    add rax, [cur]
    cmp rax, [lim]
    ja m_fail
    mov [cur], rax
    jmp .entry
.found:
    RD 1
    mov [as_left], eax
    mov rax, [cur]
    mov [as_cur], rax
    mov rax, [lim]
    mov [as_end], rax
.out:
    pop r13
    pop r12
    pop rbx
    ret

; assoc_next() -> CF at the end; else eax = the property's type, r8 = its
; payload, r9 = its end
assoc_next:
    push rbx
.again:
    cmp dword [as_left], 0
    je .none
    dec dword [as_left]
    mov rax, [as_cur]
    mov [cur], rax
    mov rax, [as_end]
    mov [lim], rax
    mov edi, [as_wide]
    inc edi
    call rd
    mov ecx, [as_wide]
    mov edx, 0x7f
    test ecx, ecx
    jz .mask
    mov edx, 0x7fff
.mask:
    and eax, edx
    mov ebx, eax                    ; 1-based index into ipco
    mov rax, [cur]
    mov [as_cur], rax
    test ebx, ebx
    jz .again
    mov rdi, [ipco]
.walk:
    mov rsi, [ipco + 8]
    call next_box
    jc m_fail
    mov rdi, r9
    dec ebx
    jnz .walk
    clc
    pop rbx
    ret
.none:
    stc
    pop rbx
    ret

; find_refs(edi = type, esi = from id): refs and ref_count
; find_from(edi = type, esi = to id, edx = previous) is ref_from below
find_refs:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12d, edi
    mov r13d, esi
    mov dword [ref_count], 0
    cmp qword [iref], 0
    je .out
    mov rax, [iref]
    cmp rax, [iref + 8]
    jae m_fail
    xor r14d, r14d
    cmp byte [rax], 0
    setne r14b                      ; wide ids
    lea rbx, [rax + 4]
.box:
    mov rdi, rbx
    mov rsi, [iref + 8]
    call next_box
    jc .out
    mov rbx, r9
    cmp eax, r12d
    jne .box
    mov [cur], r8
    mov [lim], r9
    call .id
    cmp eax, r13d
    jne .box
    RD 2
    cmp eax, MAX_TILES
    ja m_fail
    mov r15d, eax
.to:
    mov eax, [ref_count]
    cmp eax, r15d
    jae .out
    call .id
    mov ecx, [ref_count]
    mov [refs + rcx * 4], eax
    inc dword [ref_count]
    jmp .to
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
.id:
    lea edi, [r14 * 2 + 2]
    jmp rd

; ref_to(edi = type, esi = to id, edx = which, from 0) -> eax = the id it
; comes from, or 0
ref_to:
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 16
    mov r12d, edi
    mov r13d, esi
    mov [rsp], edx
    cmp qword [iref], 0
    je .none
    mov rax, [iref]
    cmp rax, [iref + 8]
    jae m_fail
    xor r14d, r14d
    cmp byte [rax], 0
    setne r14b
    lea rbx, [rax + 4]
.box:
    mov rdi, rbx
    mov rsi, [iref + 8]
    call next_box
    jc .none
    mov rbx, r9
    cmp eax, r12d
    jne .box
    mov [cur], r8
    mov [lim], r9
    lea edi, [r14 * 2 + 2]
    call rd
    mov [rsp + 4], eax              ; from
    RD 2
    mov r15d, eax
.to:
    test r15d, r15d
    jz .box
    dec r15d
    lea edi, [r14 * 2 + 2]
    call rd
    cmp eax, r13d
    jne .to
    cmp dword [rsp], 0
    je .found
    dec dword [rsp]
    jmp .box
.found:
    mov eax, [rsp + 4]
    jmp .out
.none:
    xor eax, eax
.out:
    add rsp, 16
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; -- the pictures -----------------------------------------------------------------

; decode_av1(edi = id): the AV1 item into img
decode_av1:
    call item_data
    mov rdi, rax
    mov rsi, rdx
    sub rsp, 8
    call av1_decode
    add rsp, 8
    mov rax, [g_plane]
    mov [img + IMG.y], rax
    mov rax, [g_plane + 8]
    mov [img + IMG.u], rax
    mov rax, [g_plane + 16]
    mov [img + IMG.v], rax
    mov eax, [g_stride]
    mov [img + IMG.stride_y], rax
    mov eax, [g_stride + 4]
    mov [img + IMG.stride_c], rax
    mov eax, [g_upscaled_w]
    mov [img + IMG.w], eax
    mov eax, [g_frame_h]
    mov [img + IMG.h], eax
    mov eax, [g_bitdepth]
    mov [img + IMG.depth], eax
    mov eax, [g_sub_x]
    mov [img + IMG.sub_x], eax
    mov eax, [g_sub_y]
    mov [img + IMG.sub_y], eax
    mov eax, [g_mono]
    mov [img + IMG.mono], eax
    mov eax, [g_matrix]
    mov [img + IMG.matrix], eax
    mov eax, [g_color_range]
    mov [img + IMG.range], eax
    ret

; decode_image(edi = id): an av01 item or a grid of them into img
decode_image:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov ebx, edi
    call item_type
    cmp eax, TAG('g', 'r', 'i', 'd')
    je .grid
    cmp eax, TAG('a', 'v', '0', '1')
    jne m_fail
    mov edi, ebx
    call decode_av1
    jmp .out

.grid:
    mov edi, ebx
    call item_data
    mov [cur], rax
    add rax, rdx
    mov [lim], rax
    RD 1                            ; version
    test eax, eax
    jnz m_fail
    RD 1
    mov r12d, eax                   ; flags
    RD 1
    inc eax
    mov [grid_rows], eax
    RD 1
    inc eax
    mov [grid_cols], eax
    mov edi, 2
    test r12d, 1
    jz .size
    mov edi, 4
.size:
    mov r12d, edi
    call rd
    mov [grid_w], eax
    mov edi, r12d
    call rd
    mov [grid_h], eax
    mov edi, TAG('d', 'i', 'm', 'g')
    mov esi, ebx
    call find_refs
    mov r14d, [grid_rows]
    imul r14d, [grid_cols]          ; tiles
    cmp r14d, [ref_count]
    jne m_fail
    ; the canvas: three planes of the full size will hold any subsampling
    mov eax, [grid_w]
    mov ecx, [grid_h]
    test eax, eax
    jz m_fail
    test ecx, ecx
    jz m_fail
    cmp eax, MEDIA_SIDE_MAX
    ja m_fail
    cmp ecx, MEDIA_SIDE_MAX
    ja m_fail
    imul rax, rcx
    cmp rax, MEDIA_PIXELS_MAX
    ja m_fail
    lea r15, [rax * 2]              ; bytes in a plane
    mov rdi, r15
    call m_alloc
    mov [canvas + IMG.y], rax
    mov rdi, r15
    call m_alloc
    mov [canvas + IMG.u], rax
    mov rdi, r15
    call m_alloc
    mov [canvas + IMG.v], rax
    mov eax, [grid_w]
    mov [canvas + IMG.stride_y], rax
    mov [canvas + IMG.stride_c], rax

    xor r13d, r13d                  ; tile
.tile:
    call m_mark
    mov r15, rax
    mov edi, [refs + r13 * 4]
    call item_type
    cmp eax, TAG('a', 'v', '0', '1')
    jne m_fail
    mov edi, [refs + r13 * 4]
    call decode_av1
    test r13d, r13d
    jnz .same
    ; the first tile sets the size and the format
    mov eax, [img + IMG.w]
    mov [tile_w], eax
    mov eax, [img + IMG.h]
    mov [tile_h], eax
    mov eax, [img + IMG.depth]
    mov [canvas + IMG.depth], eax
    mov eax, [img + IMG.sub_x]
    mov [canvas + IMG.sub_x], eax
    mov eax, [img + IMG.sub_y]
    mov [canvas + IMG.sub_y], eax
    mov eax, [img + IMG.mono]
    mov [canvas + IMG.mono], eax
    mov eax, [img + IMG.matrix]
    mov [canvas + IMG.matrix], eax
    mov eax, [img + IMG.range]
    mov [canvas + IMG.range], eax
    ; a subsampled chroma sample cannot straddle two tiles
    mov eax, [tile_w]
    and eax, [img + IMG.sub_x]
    jnz m_fail
    mov eax, [tile_h]
    and eax, [img + IMG.sub_y]
    jnz m_fail
.same:
    mov eax, [tile_w]
    cmp eax, [img + IMG.w]
    jne m_fail
    mov eax, [tile_h]
    cmp eax, [img + IMG.h]
    jne m_fail
%macro SAME 1
    mov eax, [canvas + %1]
    cmp eax, [img + %1]
    jne m_fail
%endmacro
    SAME IMG.depth
    SAME IMG.sub_x
    SAME IMG.sub_y
    SAME IMG.mono

    mov eax, r13d
    xor edx, edx
    div dword [grid_cols]           ; eax row, edx column
    imul eax, [tile_h]
    imul edx, [tile_w]
    mov r8d, edx                    ; x
    mov r9d, eax                    ; y
    xor ebx, ebx                    ; plane
.plane:
    xor ecx, ecx
    xor edx, edx
    test ebx, ebx
    jz .sub
    cmp dword [img + IMG.mono], 0
    jne .copied
    mov ecx, [img + IMG.sub_x]
    mov edx, [img + IMG.sub_y]
.sub:
    ; the part of the tile inside the canvas
    mov eax, [grid_w]
    cmp r8d, eax
    jae .next_plane
    sub eax, r8d
    cmp eax, [tile_w]
    cmova eax, [tile_w]
    add eax, ecx
    shr eax, cl
    mov r10d, eax                   ; width
    mov r11d, r8d
    shr r11d, cl                    ; x in the plane
    mov eax, [grid_h]
    cmp r9d, eax
    jae .next_plane
    sub eax, r9d
    cmp eax, [tile_h]
    cmova eax, [tile_h]
    mov ecx, edx
    add eax, ecx
    shr eax, cl
    mov r12d, eax                   ; height
    mov eax, r9d
    shr eax, cl                     ; y in the plane
    mov ecx, [grid_w]
    imul rax, rcx
    add rax, r11
    mov rdi, [canvas + IMG.y + rbx * 8]
    lea rdi, [rdi + rax * 2]
    mov rsi, [img + IMG.y + rbx * 8]
    mov rdx, [img + IMG.stride_y]
    test ebx, ebx
    jz .row
    mov rdx, [img + IMG.stride_c]
.row:
    push rsi
    push rdi
    mov ecx, r10d
    rep movsw
    pop rdi
    pop rsi
    lea rsi, [rsi + rdx * 2]
    mov eax, [grid_w]
    lea rdi, [rdi + rax * 2]
    dec r12d
    jnz .row
.next_plane:
    inc ebx
    cmp ebx, 3
    jb .plane
.copied:
    mov rdi, r15
    call m_release
    inc r13d
    cmp r13d, r14d
    jb .tile

    mov eax, [grid_w]
    mov [canvas + IMG.w], eax
    mov eax, [grid_h]
    mov [canvas + IMG.h], eax
    ; the tiles must cover it
    mov eax, [grid_cols]
    imul eax, [tile_w]
    cmp eax, [grid_w]
    jb m_fail
    mov eax, [grid_rows]
    imul eax, [tile_h]
    cmp eax, [grid_h]
    jb m_fail
    lea rsi, [canvas]
    lea rdi, [img]
    mov ecx, IMG_size
    rep movsb
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; -- colour ------------------------------------------------------------------------

; colour_info(edi = id): what its colr properties say
colour_info:
    call assoc_open
.next:
    call assoc_next
    jc .done
    cmp eax, TAG('c', 'o', 'l', 'r')
    jne .next
    mov rax, r9
    sub rax, r8
    cmp rax, 4
    jb .next
    mov ecx, [r8]
    cmp ecx, TAG('n', 'c', 'l', 'x')
    jne .profile
    cmp rax, 11
    jb .next
    movzx ecx, word [r8 + 8]        ; matrix_coefficients
    rol cx, 8
    mov [nclx_matrix], ecx
    movzx ecx, byte [r8 + 10]
    shr ecx, 7
    mov [nclx_range], ecx
    mov dword [nclx_seen], 1
    jmp .next
.profile:
    cmp ecx, TAG('p', 'r', 'o', 'f')
    je .icc
    cmp ecx, TAG('r', 'I', 'C', 'C')
    jne .next
.icc:
    sub rax, 4
    jz .next
    add r8, 4
    mov [pic + PIC.icc], r8
    mov [pic + PIC.icc_len], rax
    jmp .next
.done:
    ret

; the constants that turn img's samples into 8-bit values
conversion:
    ; luma: (y - offset) * k_y
    mov ecx, [img + IMG.depth]
    mov eax, 1
    shl eax, cl
    dec eax                         ; maxv
    mov esi, eax                    ; luma range
    mov edi, eax                    ; chroma range
    mov dword [k_yoff], 0
    cmp dword [img + IMG.range], 0
    jne .full
    sub ecx, 8
    mov eax, 16
    shl eax, cl
    mov [k_yoff], eax
    mov esi, 219
    shl esi, cl
    mov edi, 224
    shl edi, cl
.full:
    mov ecx, [img + IMG.depth]
    mov eax, 1
    dec ecx
    shl eax, cl
    mov [k_half], eax
    mov eax, 255 << 16
    mov ecx, esi
    shr ecx, 1
    add eax, ecx
    xor edx, edx
    div esi
    mov [k_y], eax
    mov eax, 255 << 16
    mov ecx, edi
    shr ecx, 1
    add eax, ecx
    xor edx, edx
    div edi
    mov [k_c], eax

    lea rsi, [coef_601]             ; 5, 6 and unspecified
    mov eax, [img + IMG.matrix]
    cmp eax, 1
    jne .not_709
    lea rsi, [coef_709]
.not_709:
    cmp eax, 4
    jne .not_fcc
    lea rsi, [coef_fcc]
.not_fcc:
    cmp eax, 7
    jne .not_240
    lea rsi, [coef_240]
.not_240:
    cmp eax, 9
    je .bt2020
    cmp eax, 10
    jne .scale
.bt2020:
    lea rsi, [coef_2020]
.scale:
%macro SCALED 2
    mov eax, [rsi + %1]
    mov ecx, [k_c]
    imul rax, rcx
    add rax, 32768
    shr rax, 16
    mov [%2], eax
%endmacro
    SCALED 0, k_rv
    SCALED 4, k_bu
    SCALED 8, k_gu
    SCALED 12, k_gv
    ret

; chroma(rsi = plane, r10d = x, r11d = y) -> eax = the sample there, filtered
; bilinearly from a subsampled plane. r8d = its width - 1, r9d = height - 1.
; Keeps rbx, rbp, r12 to r15.
chroma:
    mov eax, r10d
    mov edx, r10d
    cmp dword [img + IMG.sub_x], 0
    je .x
    shr eax, 1                      ; nearest column
    lea edx, [rax - 1]
    test r10d, 1
    jz .x
    lea edx, [rax + 1]
.x:
    test edx, edx
    jns .x_low
    xor edx, edx
.x_low:
    cmp edx, r8d
    cmovg edx, r8d
    mov ecx, r11d
    mov edi, r11d
    cmp dword [img + IMG.sub_y], 0
    je .y
    shr ecx, 1
    lea edi, [rcx - 1]
    test r11d, 1
    jz .y
    lea edi, [rcx + 1]
.y:
    test edi, edi
    jns .y_low
    xor edi, edi
.y_low:
    cmp edi, r9d
    cmovg edi, r9d
    imul rcx, [img + IMG.stride_c]
    imul rdi, [img + IMG.stride_c]
    lea rcx, [rsi + rcx * 2]        ; the near line
    lea rdi, [rsi + rdi * 2]        ; the far one
    push rbx
    movzx ebx, word [rcx + rax * 2]
    lea ebx, [rbx + rbx * 2]
    movzx ecx, word [rcx + rdx * 2]
    add ebx, ecx                    ; 3 near + far, along the near line
    movzx eax, word [rdi + rax * 2]
    lea eax, [rax + rax * 2]
    movzx edx, word [rdi + rdx * 2]
    add eax, edx                    ; and along the far one
    lea ebx, [rbx + rbx * 2]
    add eax, ebx
    add eax, 8
    shr eax, 4                      ; (9 3 3 1) / 16
    pop rbx
    ret

%macro CLAMP8 0
    test eax, eax
    jns %%low
    xor eax, eax
%%low:
    cmp eax, 255
    jle %%high
    mov eax, 255
%%high:
%endmacro

; img into pic's pixels, opaque
to_rgba:
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    call conversion
    mov r12, [pic + PIC.pixels]
    xor r13d, r13d                  ; y
    mov ecx, [img + IMG.sub_x]
    mov eax, [img + IMG.w]
    add eax, ecx
    shr eax, cl
    dec eax
    mov r8d, eax                    ; chroma columns - 1
    mov ecx, [img + IMG.sub_y]
    mov eax, [img + IMG.h]
    add eax, ecx
    shr eax, cl
    dec eax
    mov r9d, eax
.row:
    mov r14, [img + IMG.stride_y]
    imul r14, r13
    mov rax, [img + IMG.y]
    lea r14, [rax + r14 * 2]        ; the luma line
    xor r15d, r15d                  ; x
.pixel:
    movzx ebp, word [r14 + r15 * 2]
    cmp dword [img + IMG.mono], 0
    jne .gray
    mov r10d, r15d
    mov r11d, r13d
    mov rsi, [img + IMG.u]
    call chroma
    mov [cv_u], eax
    mov rsi, [img + IMG.v]
    call chroma
    mov [cv_v], eax
    mov eax, [img + IMG.matrix]
    test eax, eax
    jz .identity
    cmp eax, 8
    je .ycgco

    sub ebp, [k_yoff]
    imul ebp, [k_y]
    add ebp, 32768                  ; the luma part
    mov ebx, [cv_u]
    sub ebx, [k_half]               ; Cb
    mov ecx, [cv_v]
    sub ecx, [k_half]               ; Cr
    mov eax, ecx
    imul eax, [k_rv]
    add eax, ebp
    sar eax, 16
    CLAMP8
    mov [r12], al
    mov eax, ebx
    imul eax, [k_gu]
    imul ecx, [k_gv]
    add eax, ecx
    neg eax
    add eax, ebp
    sar eax, 16
    CLAMP8
    mov [r12 + 1], al
    imul ebx, [k_bu]
    lea eax, [rbx + rbp]
    sar eax, 16
    CLAMP8
    mov [r12 + 2], al
    jmp .opaque

.identity:                          ; G, B, R in Y, U, V
%macro PLAIN 1
    sub eax, [k_yoff]
    imul eax, [k_y]
    add eax, 32768
    sar eax, 16
    CLAMP8
    mov [r12 + %1], al
%endmacro
    mov eax, ebp
    PLAIN 1
    mov eax, [cv_u]
    PLAIN 2
    mov eax, [cv_v]
    PLAIN 0
    jmp .opaque
.ycgco:
    mov ebx, [cv_u]
    sub ebx, [k_half]               ; Cg
    mov ecx, [cv_v]
    sub ecx, [k_half]               ; Co
    lea eax, [rbp + rbx]
    PLAIN 1                         ; G = Y + Cg
    sub ebp, ebx                    ; t = Y - Cg
    mov ecx, [cv_v]
    sub ecx, [k_half]
    lea eax, [rbp + rcx]
    PLAIN 0                         ; R = t + Co
    mov ecx, [cv_v]
    sub ecx, [k_half]
    mov eax, ebp
    sub eax, ecx
    PLAIN 2                         ; B = t - Co
    jmp .opaque
.gray:
    mov eax, ebp
    sub eax, [k_yoff]
    imul eax, [k_y]
    add eax, 32768
    sar eax, 16
    CLAMP8
    mov [r12], al
    mov [r12 + 1], al
    mov [r12 + 2], al
.opaque:
    mov byte [r12 + 3], 255
    add r12, 4
    inc r15d
    cmp r15d, [img + IMG.w]
    jb .pixel
    inc r13d
    cmp r13d, [img + IMG.h]
    jb .row
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

; img's luma into pic's alpha channel
to_alpha:
    push rbx
    push r12
    push r13
    call conversion
    mov r12, [pic + PIC.pixels]
    xor r13d, r13d                  ; y
.row:
    mov rbx, [img + IMG.stride_y]
    imul rbx, r13
    mov rax, [img + IMG.y]
    lea rbx, [rax + rbx * 2]
    xor ecx, ecx
.pixel:
    movzx eax, word [rbx + rcx * 2]
    sub eax, [k_yoff]
    imul eax, [k_y]
    add eax, 32768
    sar eax, 16
    CLAMP8
    mov [r12 + 3], al
    add r12, 4
    inc ecx
    cmp ecx, [img + IMG.w]
    jb .pixel
    inc r13d
    cmp r13d, [img + IMG.h]
    jb .row
    pop r13
    pop r12
    pop rbx
    ret

; colour that was multiplied by alpha, divided by it again
unpremultiply:
    mov rsi, [pic + PIC.pixels]
    mov rcx, [pic + PIC.width]
    imul rcx, [pic + PIC.height]
.pixel:
    movzx edi, byte [rsi + 3]
    cmp edi, 255
    je .next
    test edi, edi
    jz .next
    xor r8d, r8d
.channel:
    movzx eax, byte [rsi + r8]
    imul eax, eax, 255
    mov edx, edi
    shr edx, 1
    add eax, edx
    xor edx, edx
    div edi
    cmp eax, 255
    jbe .store
    mov eax, 255
.store:
    mov [rsi + r8], al
    inc r8d
    cmp r8d, 3
    jb .channel
.next:
    add rsi, 4
    dec rcx
    jnz .pixel
    ret

; find_alpha(): alpha_item = the auxiliary item that is primary's alpha, or 0
find_alpha:
    push rbx
    push r12
    mov dword [alpha_item], 0
    xor ebx, ebx                    ; which reference
.reference:
    mov edi, TAG('a', 'u', 'x', 'l')
    mov esi, [primary]
    mov edx, ebx
    call ref_to
    test eax, eax
    jz .out
    mov r12d, eax
    mov edi, eax
    call assoc_open
.property:
    call assoc_next
    jc .next
    cmp eax, TAG('a', 'u', 'x', 'C')
    jne .property
    add r8, 4                       ; version and flags
    mov rax, r9
    sub rax, r8
    cmp rax, alpha_urn_len
    jb .second
    mov rsi, r8
    lea rdi, [alpha_urn]
    mov ecx, alpha_urn_len
    repe cmpsb
    je .is_alpha
.second:
    mov rax, r9
    sub rax, r8
    cmp rax, alpha_urn2_len
    jb .property
    mov rsi, r8
    lea rdi, [alpha_urn2]
    mov ecx, alpha_urn2_len
    repe cmpsb
    jne .property
.is_alpha:
    mov [alpha_item], r12d
    jmp .out
.next:
    inc ebx
    cmp ebx, 64
    jb .reference
.out:
    pop r12
    pop rbx
    ret

; -- transforms --------------------------------------------------------------------

; remap(r12d = new width, r13d = new height, r14 = the source index of the
; first pixel, r15 = its step along a row, rbx = its step between rows):
; a new pixel buffer
remap:
    mov eax, r12d
    imul rax, r13
    lea rdi, [rax * 4]
    call m_alloc
    mov rdi, rax
    mov rsi, [pic + PIC.pixels]
    mov [pic + PIC.pixels], rax
    mov [pic + PIC.width], r12
    mov [pic + PIC.height], r13
    xor edx, edx                    ; y
.row:
    mov rax, r14
    xor ecx, ecx
.pixel:
    mov r8d, [rsi + rax * 4]
    mov [rdi], r8d
    add rdi, 4
    add rax, r15
    inc ecx
    cmp ecx, r12d
    jb .pixel
    add r14, rbx
    inc edx
    cmp edx, r13d
    jb .row
    mov dword [turned], 1
    ret

; apply_transforms(): the primary item's clap, irot and imir, in the order
; they are associated
apply_transforms:
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    mov edi, [primary]
    call assoc_open
.property:
    call assoc_next
    jc .done
    mov rbp, r9
    sub rbp, r8                     ; payload length
    cmp eax, TAG('i', 'r', 'o', 't')
    je .rotate
    cmp eax, TAG('i', 'm', 'i', 'r')
    je .mirror
    cmp eax, TAG('c', 'l', 'a', 'p')
    je .crop
    jmp .property

.rotate:
    cmp rbp, 1
    jb m_fail
    movzx eax, byte [r8]
    and eax, 3                      ; quarter turns, anticlockwise
    jz .property
    mov r12, [pic + PIC.width]
    mov r13, [pic + PIC.height]
    cmp eax, 2
    je .half
    xchg r12, r13                   ; a quarter turn swaps the sides
    mov r8, [pic + PIC.width]
    cmp eax, 3
    je .clockwise
    ; (x, y) comes from (w - 1 - y, x)
    lea r14, [r8 - 1]
    mov r15, r8                     ; along a row: down the source
    mov rbx, -1
    jmp .go
.clockwise:
    ; (x, y) comes from (y, h - 1 - x)
    mov r14, [pic + PIC.height]
    dec r14
    imul r14, r8
    mov r15, r8
    neg r15
    mov ebx, 1
    jmp .go
.half:
    mov r14, r12
    imul r14, r13
    dec r14
    mov r15, -1
    mov rbx, r12
    neg rbx
    jmp .go

.mirror:
    cmp rbp, 1
    jb m_fail
    movzx eax, byte [r8]
    mov r12, [pic + PIC.width]
    mov r13, [pic + PIC.height]
    test eax, 1
    jz .upside_down
    lea r14, [r12 - 1]              ; left and right change places
    mov r15, -1
    mov rbx, r12
    jmp .go
.upside_down:
    lea r14, [r13 - 1]
    imul r14, r12
    mov r15d, 1
    mov rbx, r12
    neg rbx
    jmp .go

.crop:
    ; widthN/D, heightN/D, horizOffN/D, vertOffN/D
    cmp rbp, 32
    jb m_fail
%macro BE32 2
    mov %1, [r8 + %2]
    bswap %1
%endmacro
    ; along x
    BE32 eax, 0
    BE32 ecx, 4
    BE32 r10d, 16
    BE32 r11d, 20
    mov rdi, [pic + PIC.width]
    call crop_side                  ; -> rax = first, rdx = size
    mov r14, rax
    mov r12, rdx
    BE32 eax, 8
    BE32 ecx, 12
    BE32 r10d, 24
    BE32 r11d, 28
    mov rdi, [pic + PIC.height]
    call crop_side
    mov r13, rdx
    mov rbx, [pic + PIC.width]
    imul rax, rbx
    add r14, rax
    mov r15d, 1
.go:
    call remap
    jmp .property
.done:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

; crop_side(eax / ecx = size, r10d / r11d = offset of the centre, rdi = the
; full side) -> rax = first sample, rdx = samples
crop_side:
    test ecx, ecx
    jz m_fail
    test r11d, r11d
    jz m_fail
    xor edx, edx
    div ecx
    test edx, edx
    jnz m_fail                      ; not a whole number
    test eax, eax
    jz m_fail
    mov esi, eax                    ; size
    cmp rsi, rdi
    ja m_fail
    ; twice the first sample = full - size + 2 * offset
    movsxd rax, r10d
    add rax, rax
    movsxd rcx, r11d
    cqo
    idiv rcx
    test rdx, rdx
    jnz m_fail
    add rax, rdi
    sub rax, rsi
    js m_fail
    sar rax, 1                      ; a half sample rounds down
    lea rdx, [rax + rsi]
    cmp rdx, rdi
    ja m_fail
    mov rdx, rsi
    ret

; -- Exif ----------------------------------------------------------------------------

; The Exif item that describes the primary one. Its orientation is set to
; upright: the file's own transforms are what turn an AVIF, and they have been
; applied.
find_exif:
    push rbx
    push r12
    push r13
    xor ebx, ebx
.reference:
    mov edi, TAG('c', 'd', 's', 'c')
    mov esi, [primary]
    mov edx, ebx
    call ref_to
    test eax, eax
    jz .out
    mov r12d, eax
    mov edi, eax
    call item_type
    cmp eax, TAG('E', 'x', 'i', 'f')
    je .found
    inc ebx
    cmp ebx, 64
    jb .reference
    jmp .out
.found:
    mov edi, r12d
    call item_data
    cmp rdx, 4
    jb .out
    mov ecx, [rax]                  ; where the TIFF header is
    bswap ecx
    add rax, 4
    sub rdx, 4
    cmp rcx, rdx
    jae .out
    add rax, rcx
    sub rdx, rcx
    cmp rdx, 8
    jb .out
    cmp rdx, 1 << 20
    ja .out
    mov r12, rax
    mov r13, rdx
    mov rdi, rdx
    call m_alloc
    mov [pic + PIC.exif], rax
    mov [pic + PIC.exif_len], r13
    mov rdi, rax
    mov rsi, r12
    mov rcx, r13
    rep movsb
    mov rdi, rax
    mov rsi, r13
    call upright
.out:
    pop r13
    pop r12
    pop rbx
    ret

; upright(rdi = a TIFF block, rsi = its length): orientation 1 in IFD0
upright:
    xor r8d, r8d                    ; 1: big-endian
    cmp word [rdi], 'II'
    je .order
    cmp word [rdi], 'MM'
    jne .out
    mov r8d, 1
.order:
    mov eax, [rdi + 4]
    test r8d, r8d
    jz .at
    bswap eax
.at:
    lea rdx, [rax + 2]
    cmp rdx, rsi
    ja .out
    movzx ecx, word [rdi + rax]     ; entries
    test r8d, r8d
    jz .count
    rol cx, 8
.count:
    add rax, 2
.entry:
    test ecx, ecx
    jz .out
    dec ecx
    lea rdx, [rax + 12]
    cmp rdx, rsi
    ja .out
    movzx edx, word [rdi + rax]
    test r8d, r8d
    jz .tag
    rol dx, 8
.tag:
    cmp edx, 0x0112
    jne .next
    mov word [rdi + rax + 8], 1
    test r8d, r8d
    jz .out
    mov word [rdi + rax + 8], 0x0100
    ret
.next:
    add rax, 12
    jmp .entry
.out:
    ret

; -- the file ------------------------------------------------------------------------

; avif_decode(rdi = data, rsi = length): fills pic
FUNC avif_decode
    push rbx
    push r12
    push r13
    mov [file], rdi
    add rsi, rdi
    mov [file_end], rsi
    xor eax, eax
    lea rdi, [pitm]
    mov ecx, 2 * 7
    rep stosq
    mov dword [nclx_seen], 0
    mov dword [premultiplied], 0
    mov dword [turned], 0
    call parse_file

    ; the colour description: the primary item's, or its first tile's
    mov edi, [primary]
    call colour_info
    mov edi, [primary]
    call item_type
    cmp eax, TAG('g', 'r', 'i', 'd')
    jne .described
    cmp dword [nclx_seen], 0
    jne .described
    mov edi, TAG('d', 'i', 'm', 'g')
    mov esi, [primary]
    call find_refs
    cmp dword [ref_count], 0
    je m_fail
    mov edi, [refs]
    call colour_info
.described:

    mov edi, [primary]
    call decode_image
    cmp dword [nclx_seen], 0
    je .colours
    mov eax, [nclx_matrix]
    mov [img + IMG.matrix], eax
    mov eax, [nclx_range]
    mov [img + IMG.range], eax
.colours:
    mov edi, [img + IMG.w]
    mov esi, [img + IMG.h]
    mov edx, 1
    call pic_alloc
    call to_rgba

    call find_alpha
    cmp dword [alpha_item], 0
    je .shaped
    ; is the colour already multiplied by it?
    xor ebx, ebx
.premultiplied:
    mov edi, TAG('p', 'r', 'e', 'm')
    mov esi, [alpha_item]
    mov edx, ebx
    call ref_to
    test eax, eax
    jz .alpha
    cmp eax, [primary]
    je .yes
    inc ebx
    cmp ebx, 64
    jb .premultiplied
    jmp .alpha
.yes:
    mov dword [premultiplied], 1
.alpha:
    mov edi, [alpha_item]
    call decode_image
    mov eax, [img + IMG.w]
    cmp rax, [pic + PIC.width]
    jne m_fail
    mov eax, [img + IMG.h]
    cmp rax, [pic + PIC.height]
    jne m_fail
    call to_alpha
    cmp dword [premultiplied], 0
    je .shaped
    call unpremultiply
.shaped:
    call apply_transforms
    call find_exif
    pop r13
    pop r12
    pop rbx
    ret
