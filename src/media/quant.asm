; Reducing a picture to a palette: exactly when it has few enough colours,
; otherwise by median cut, a few rounds of k-means and Floyd-Steinberg
; dithering. For media jobs.

%include "macros.inc"
%include "media.inc"

extern m_alloc, m_mark, m_release

%define CELLS      (1 << 18)            ; 5 bits each of r, g, b and 3 of alpha
%define HASH_SIZE  1024
%define ROUNDS     3

struc BOX
    .start resq 1                       ; its first entry
    .count resq 1
    .pop   resq 1                       ; pixels in it
    .score resq 1                       ; widest channel range * pixels
    .chan  resq 1                       ; that channel
    .low   resq 1                       ; and its bounds
    .high  resq 1
    .pad   resq 1
endstruc

section .bss align=16
boxes:    resb BOX_size * 256
values:   resq 256
words:    resw 4 * 256                  ; the palette, a word per channel
sums:     resq 5 * 256                  ; r, g, b, a, pixels
pixels:   resq 1
width:    resq 1
total:    resq 1                        ; pixels
limit:    resq 1
palette:  resq 1
indices:  resq 1
colors:   resq 1
hist:     resq 1                        ; CELLS * (r, g, b, a, pixels)
entries:  resq 1                        ; colour | pixels << 32
nentries: resq 1
nboxes:   resq 1
cache:    resq 1                        ; word per cell: index + 1
clear:    resq 1                        ; 1: some pixels are fully transparent
clear_at: resq 1                        ; and their place in the palette

section .text

; cell(eax = colour) -> edx
%macro CELL 0
    mov edx, eax
    shr edx, 3
    and edx, 0x1f
    mov ecx, eax
    shr ecx, 6
    and ecx, 0x3e0
    or edx, ecx
    mov ecx, eax
    shr ecx, 9
    and ecx, 0x7c00
    or edx, ecx
    mov ecx, eax
    shr ecx, 29
    shl ecx, 15
    or edx, ecx
%endmacro

; set_word(rcx = index, eax = colour): into words
set_word:
    movd xmm0, eax
    pxor xmm1, xmm1
    punpcklbw xmm0, xmm1
    lea rdx, [words]
    movq [rdx + rcx * 8], xmm0
    ret

; nearest(eax = colour) -> eax = the palette index closest to it
nearest:
    movd xmm0, eax
    pxor xmm1, xmm1
    punpcklbw xmm0, xmm1
    punpcklqdq xmm0, xmm0           ; the colour twice
    lea rsi, [words]
    mov r8d, 0x7fffffff             ; best distance
    xor r9d, r9d                    ; its index
    xor ecx, ecx
.pair:
    movdqa xmm1, [rsi + rcx * 8]
    psubw xmm1, xmm0
    pmaddwd xmm1, xmm1
    pshufd xmm2, xmm1, 0xb1
    paddd xmm1, xmm2                ; dwords 0 and 2: two distances
    movd edx, xmm1
    cmp edx, r8d
    jge .second
    mov r8d, edx
    mov r9d, ecx
.second:
    pshufd xmm1, xmm1, 0xee
    movd edx, xmm1
    cmp edx, r8d
    jge .next
    mov r8d, edx
    lea r9d, [rcx + 1]
.next:
    add ecx, 2
    cmp ecx, [colors]
    jb .pair
    mov eax, r9d
    ret

; box_stats(rbx = BOX): pixels, widest channel and score
box_stats:
    push r12
    push r13
    push r14
    push r15
    mov r8, [entries]
    mov rax, [rbx + BOX.start]
    lea r8, [r8 + rax * 8]
    mov r9, [rbx + BOX.count]
    xor r10d, r10d                  ; pixels
    pcmpeqb xmm2, xmm2              ; minima, all ones
    pxor xmm3, xmm3                 ; maxima
    xor ecx, ecx
.entry:
    movd xmm0, [r8 + rcx * 8]
    pminub xmm2, xmm0
    pmaxub xmm3, xmm0
    mov eax, [r8 + rcx * 8 + 4]
    add r10, rax
    inc rcx
    cmp rcx, r9
    jb .entry
    mov [rbx + BOX.pop], r10
    movd r12d, xmm2
    movd r13d, xmm3
    xor r14d, r14d                  ; widest range
    xor r15d, r15d                  ; its channel
    xor ecx, ecx
.channel:
    movzx eax, r13b
    movzx edx, r12b
    sub eax, edx
    cmp eax, r14d
    jle .no
    mov r14d, eax
    mov r15d, ecx
    mov [rbx + BOX.low], rdx
    movzx eax, r13b
    mov [rbx + BOX.high], rax
.no:
    shr r12d, 8
    shr r13d, 8
    inc ecx
    cmp ecx, 4
    jb .channel
    mov [rbx + BOX.chan], r15
    mov rax, r14
    imul rax, r10
    mov [rbx + BOX.score], rax
    pop r15
    pop r14
    pop r13
    pop r12
    ret

; split(rbx = BOX): cut it at the median of its widest channel; the upper part
; becomes a new box
split:
    push r12
    push r13
    push r14
    push r15
    lea rdi, [values]
    xor eax, eax
    mov ecx, 256
    rep stosq
    mov r8, [entries]
    mov rax, [rbx + BOX.start]
    lea r8, [r8 + rax * 8]
    mov r9, [rbx + BOX.count]
    mov r10, [rbx + BOX.chan]
    shl r10d, 3                     ; its shift
    lea r11, [values]
    xor edi, edi
.gather:
    mov eax, [r8 + rdi * 8]
    mov ecx, r10d
    shr eax, cl
    movzx eax, al
    mov edx, [r8 + rdi * 8 + 4]
    add [r11 + rax * 8], rdx
    inc rdi
    cmp rdi, r9
    jb .gather
    mov rax, [rbx + BOX.pop]
    shr rax, 1
    mov r12, [rbx + BOX.low]
    xor edx, edx
.median:
    add rdx, [r11 + r12 * 8]
    cmp rdx, rax
    jae .found
    inc r12
    jmp .median
.found:
    cmp r12, [rbx + BOX.high]
    jb .partition
    mov r12, [rbx + BOX.high]
    dec r12                         ; both sides need something
.partition:
    ; entries at or below r12 to the front
    xor edi, edi                    ; front
    mov rsi, r9                     ; back
.scan:
    cmp rdi, rsi
    jae .done
    mov rax, [r8 + rdi * 8]
    mov ecx, r10d
    mov rdx, rax
    shr edx, cl
    movzx edx, dl
    cmp rdx, r12
    ja .swap
    inc rdi
    jmp .scan
.swap:
    dec rsi
    mov rdx, [r8 + rsi * 8]
    mov [r8 + rsi * 8], rax
    mov [r8 + rdi * 8], rdx
    jmp .scan
.done:
    mov rax, [nboxes]
    imul rax, rax, BOX_size
    lea r13, [boxes]
    add r13, rax
    mov rax, [rbx + BOX.start]
    add rax, rdi
    mov [r13 + BOX.start], rax
    mov rax, r9
    sub rax, rdi
    mov [r13 + BOX.count], rax
    mov [rbx + BOX.count], rdi
    call box_stats
    mov rbx, r13
    call box_stats
    inc qword [nboxes]
    pop r15
    pop r14
    pop r13
    pop r12
    ret

; median_cut(): palette and words from the histogram
median_cut:
    push rbx
    push r12
    push r13
    ; unused places hold a colour nothing is close to
    lea rdi, [words]
    mov ax, 0x4000
    mov ecx, 4 * 256
    rep stosw
    lea rbx, [boxes]
    mov qword [rbx + BOX.start], 0
    mov rax, [nentries]
    mov [rbx + BOX.count], rax
    mov qword [nboxes], 1
    call box_stats
.more:
    mov rax, [nboxes]
    cmp rax, [limit]
    jae .cut
    lea rbx, [boxes]
    xor edx, edx                    ; best box
    xor r8d, r8d                    ; its score
    xor ecx, ecx
.best:
    cmp [rbx + BOX.score], r8
    jbe .not_better
    mov r8, [rbx + BOX.score]
    mov rdx, rbx
.not_better:
    add rbx, BOX_size
    inc rcx
    cmp rcx, [nboxes]
    jb .best
    test r8, r8
    jz .cut
    mov rbx, rdx
    call split
    jmp .more
.cut:
    mov rax, [nboxes]
    mov [colors], rax

    ; each box's weighted mean
    xor r12d, r12d
.box:
    imul rax, r12, BOX_size
    lea rbx, [boxes]
    add rbx, rax
    mov r8, [entries]
    mov rax, [rbx + BOX.start]
    lea r8, [r8 + rax * 8]
    xor r9d, r9d                    ; r
    xor r10d, r10d                  ; g
    xor r11d, r11d                  ; b
    xor esi, esi                    ; a
    xor ecx, ecx
.entry:
    mov edi, [r8 + rcx * 8 + 4]
    movzx eax, byte [r8 + rcx * 8]
    imul rax, rdi
    add r9, rax
    movzx eax, byte [r8 + rcx * 8 + 1]
    imul rax, rdi
    add r10, rax
    movzx eax, byte [r8 + rcx * 8 + 2]
    imul rax, rdi
    add r11, rax
    movzx eax, byte [r8 + rcx * 8 + 3]
    imul rax, rdi
    add rsi, rax
    inc rcx
    cmp rcx, [rbx + BOX.count]
    jb .entry
    mov r13, [rbx + BOX.pop]
    mov rdi, r13
    shr rdi, 1                      ; to round
    lea rax, [rsi + rdi]
    xor edx, edx
    div r13
    mov ecx, eax
    shl ecx, 24
    lea rax, [r11 + rdi]
    xor edx, edx
    div r13
    shl eax, 16
    or ecx, eax
    lea rax, [r10 + rdi]
    xor edx, edx
    div r13
    shl eax, 8
    or ecx, eax
    lea rax, [r9 + rdi]
    xor edx, edx
    div r13
    or ecx, eax
    mov rdx, [palette]
    mov [rdx + r12 * 4], ecx
    mov eax, ecx
    mov rcx, r12
    call set_word
    inc r12
    cmp r12, [colors]
    jb .box
    pop r13
    pop r12
    pop rbx
    ret

; k_means(): move each colour to the mean of what is nearest to it
k_means:
    push rbx
    push r12
    push r13
    mov r12d, ROUNDS
.round:
    lea rdi, [sums]
    xor eax, eax
    mov ecx, 5 * 256
    rep stosq
    xor ebx, ebx
.entry:
    mov rax, [entries]
    mov eax, [rax + rbx * 8]
    call nearest
    lea r13, [rax + rax * 4]
    lea rdx, [sums]
    lea r13, [rdx + r13 * 8]
    mov rax, [entries]
    mov edi, [rax + rbx * 8 + 4]    ; pixels
    add [r13 + 32], rdi
    mov esi, [rax + rbx * 8]
    xor ecx, ecx
.channel:
    movzx eax, sil
    imul rax, rdi
    add [r13 + rcx * 8], rax
    shr esi, 8
    inc ecx
    cmp ecx, 4
    jb .channel
    inc rbx
    cmp rbx, [nentries]
    jb .entry

    xor ebx, ebx
.move:
    lea r13, [rbx + rbx * 4]
    lea rdx, [sums]
    lea r13, [rdx + r13 * 8]
    mov rsi, [r13 + 32]
    test rsi, rsi
    jz .next
    xor edi, edi                    ; the colour
    mov ecx, 3
.mean:
    mov rax, rsi
    shr rax, 1
    add rax, [r13 + rcx * 8]
    xor edx, edx
    div rsi
    shl edi, 8
    or edi, eax
    dec ecx
    jns .mean
    mov rax, [palette]
    mov [rax + rbx * 4], edi
    mov eax, edi
    mov rcx, rbx
    call set_word
.next:
    inc rbx
    cmp rbx, [colors]
    jb .move
    dec r12d
    jnz .round
    pop r13
    pop r12
    pop rbx
    ret

; dither(): write the indices
dither:
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    mov rdi, [width]
    add rdi, 2
    shl rdi, 4
    call m_alloc
    mov r12, rax                    ; errors for this row, in sixteenths
    call m_alloc
    mov r13, rax                    ; and the next
    mov r14, [pixels]
    mov r15, [indices]
    xor ebp, ebp                    ; pixel
.row:
    xor ebx, ebx                    ; x
.pixel:
    mov eax, [r14 + rbp * 4]
    test eax, eax
    jz .transparent
    movd xmm0, eax
    pxor xmm1, xmm1
    punpcklbw xmm0, xmm1
    punpcklwd xmm0, xmm1
    mov rax, rbx
    shl rax, 4
    movdqa xmm2, [r12 + rax + 16]
    psrad xmm2, 4
    paddd xmm0, xmm2
    packssdw xmm0, xmm0
    packuswb xmm0, xmm0             ; clamped
    movd eax, xmm0
    punpcklbw xmm0, xmm1
    punpcklwd xmm0, xmm1
    movdqa xmm3, xmm0               ; wanted
    CELL
    mov rsi, [cache]
    movzx ecx, word [rsi + rdx * 2]
    test ecx, ecx
    jnz .cached
    push rdx
    call nearest
    pop rdx
    lea ecx, [rax + 1]
    mov rsi, [cache]
    mov [rsi + rdx * 2], cx
.cached:
    dec ecx
    mov [r15 + rbp], cl
    mov rax, [palette]
    movd xmm0, [rax + rcx * 4]
    pxor xmm1, xmm1
    punpcklbw xmm0, xmm1
    punpcklwd xmm0, xmm1
    psubd xmm3, xmm0                ; the error
    mov rax, rbx
    shl rax, 4
    movdqa xmm0, xmm3               ; 7 to the right
    pslld xmm0, 3
    psubd xmm0, xmm3
    paddd xmm0, [r12 + rax + 32]
    movdqa [r12 + rax + 32], xmm0
    movdqa xmm0, xmm3               ; 3 below left
    pslld xmm0, 1
    paddd xmm0, xmm3
    paddd xmm0, [r13 + rax]
    movdqa [r13 + rax], xmm0
    movdqa xmm0, xmm3               ; 5 below
    pslld xmm0, 2
    paddd xmm0, xmm3
    paddd xmm0, [r13 + rax + 16]
    movdqa [r13 + rax + 16], xmm0
    paddd xmm3, [r13 + rax + 32]    ; 1 below right
    movdqa [r13 + rax + 32], xmm3
    jmp .next
.transparent:
    mov al, [clear_at]
    mov [r15 + rbp], al
.next:
    inc rbp
    inc rbx
    cmp rbx, [width]
    jb .pixel
    xchg r12, r13
    mov rdi, r13
    mov rcx, [width]
    add rcx, 2
    shl rcx, 2
    xor eax, eax
    rep stosd
    cmp rbp, [total]
    jb .row
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

; quantize(pixels, width, height, max colours <= 256, palette, indices)
; -> rax = how many colours the RGBA palette got. Fully transparent pixels
; become transparent black.
FUNC quantize
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    sub rsp, 8
    mov [pixels], rdi
    mov [width], rsi
    imul rsi, rdx
    mov [total], rsi
    mov [limit], rcx
    mov [palette], r8
    mov [indices], r9

    mov rsi, rdi
    mov rcx, [total]
.clean:
    cmp byte [rsi + 3], 0
    jne .kept
    mov dword [rsi], 0
.kept:
    add rsi, 4
    dec rcx
    jnz .clean

    ; few enough colours: take them as they are
    call m_mark
    mov r15, rax
    mov edi, HASH_SIZE * 8
    call m_alloc
    mov r12, rax                    ; colour | (index + 1) << 32
    mov r13, [pixels]
    mov r14, [indices]
    xor ebx, ebx                    ; colours
    xor ebp, ebp                    ; pixel
.exact:
    mov eax, [r13 + rbp * 4]
    imul ecx, eax, 0x9e3779b1
    shr ecx, 22
.probe:
    mov rdx, [r12 + rcx * 8]
    test rdx, rdx
    jz .insert
    cmp edx, eax
    je .have
    inc ecx
    and ecx, HASH_SIZE - 1
    jmp .probe
.insert:
    cmp rbx, [limit]
    jae .many
    mov rdx, [palette]
    mov [rdx + rbx * 4], eax
    inc rbx
    mov rdx, rbx
    shl rdx, 32
    or rdx, rax
    mov [r12 + rcx * 8], rdx
.have:
    shr rdx, 32
    dec edx
    mov [r14 + rbp], dl
    inc rbp
    cmp rbp, [total]
    jb .exact
    mov [colors], rbx
    jmp .done

.many:
    mov edi, CELLS * 40
    call m_alloc
    mov [hist], rax
    mov r8, [pixels]
    xor ebx, ebx
    mov qword [clear], 0
.count:
    mov eax, [r8 + rbx * 4]
    test eax, eax
    jnz .seen
    mov qword [clear], 1            ; these get a colour of their own
    jmp .counted
.seen:
    CELL
    lea rdx, [rdx + rdx * 4]
    mov rsi, [hist]
    lea rsi, [rsi + rdx * 8]
    inc qword [rsi + 32]
    xor ecx, ecx
.add:
    movzx edx, al
    add [rsi + rcx * 8], rdx
    shr eax, 8
    inc ecx
    cmp ecx, 4
    jb .add
.counted:
    inc rbx
    cmp rbx, [total]
    jb .count

    ; the cells in use, each as its mean colour and its pixels
    mov edi, CELLS * 8
    call m_alloc
    mov [entries], rax
    mov r8, rax
    mov rsi, [hist]
    xor ebx, ebx                    ; entries
    xor ebp, ebp                    ; cell
.cell:
    mov rdi, [rsi + 32]
    test rdi, rdi
    jz .empty
    xor r9d, r9d                    ; colour
    mov ecx, 3
.mean:
    mov rax, rdi
    shr rax, 1
    add rax, [rsi + rcx * 8]
    xor edx, edx
    div rdi
    shl r9d, 8
    or r9d, eax
    dec ecx
    jns .mean
    mov [r8 + rbx * 8], r9d
    mov [r8 + rbx * 8 + 4], edi
    inc rbx
.empty:
    add rsi, 40
    inc ebp
    cmp ebp, CELLS
    jb .cell
    mov [nentries], rbx

    mov rax, [clear]
    sub [limit], rax
    call median_cut
    call k_means
    cmp qword [clear], 0
    je .mapped
    mov rcx, [colors]
    mov [clear_at], rcx
    mov rdx, [palette]
    mov dword [rdx + rcx * 4], 0
    xor eax, eax
    call set_word
    inc qword [colors]
.mapped:
    mov edi, CELLS * 2
    call m_alloc
    mov [cache], rax
    call dither
.done:
    mov rdi, r15
    call m_release
    mov rax, [colors]
    add rsp, 8
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret
