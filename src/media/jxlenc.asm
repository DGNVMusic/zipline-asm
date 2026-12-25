; JPEG XL encoder. There is no decoder: nothing Zipline does reads JPEG XL
; pictures back (upstream's image library cannot either), it only writes them.
;
; Quality 0 and 100 are lossless: a modular frame with the YCoCg transform, the
; gradient predictor and one ANS code per channel. Anything between is a
; VarDCT frame in XYB with 8x8 transforms, libjxl's default weights and a
; uniform quantisation field, with alpha as a lossless extra channel. Colour
; profiles are kept when lossless; a lossy picture is converted to sRGB.
; The bitstream layout follows ISO/IEC 18181-1 as libjxl reads it.

%include "macros.inc"
%include "media.inc"

extern m_fail, m_alloc, out_put, out_addr, out_pos
extern pic
extern build_lengths, make_codes

%define GROUP     256                   ; pixels on a side of a group
%define GBLOCKS   32                    ; blocks on a side of a group
%define DCBLOCKS  256                   ; blocks on a side of a low-frequency group
%define MAXHIST   8

%define ANS_TOKENS (1 << 19)            ; more than any one stream holds

; a set of codes being counted and then used: prefix codes (co_aux) or ANS
struc CODER
    .freq  resd MAXHIST * 256
    .lens  resb MAXHIST * 256
    .codes resw MAXHIST * 256
    .size  resd MAXHIST                 ; highest symbol used, plus one
    .count resw MAXHIST * 256           ; ANS: frequencies out of 4096
    .start resw MAXHIST * 256           ; and how many come before
    .rev   resw MAXHIST * 4096          ; (symbol, offset) back to a slot
endstruc

%define AC_CONTEXTS 990                 ; two block contexts, 495 each

%macro PUT 2
    mov eax, %1
    mov ecx, %2
    call bw_put
%endmacro

section .rodata
%include "jxltables.inc"
; the opsin matrix and its bias
opsin:      dd 0.30, 0.622, 0.078
            dd 0.23, 0.692, 0.078
            dd 0.24342268924547819, 0.20476744424496821, 0.55180986650955360
opsin_bias: dd 0.0037930732552754493
cbrt_bias:  dd 0.155954200549248
; XYZ (D50) to linear sRGB
xyz_to_srgb:
    dd 3.1338561, -1.6168667, -0.4906146
    dd -0.9787684, 1.9161415, 0.0334540
    dd 0.0719453, -0.2289914, 1.4052427
curve_params: db 1, 3, 4, 5, 7
identity:   dd 1.0, 0.0, 0.0,  0.0, 1.0, 0.0,  0.0, 0.0, 1.0
align 16
third4:     times 4 dd 0.3333333333
half4:      times 4 dd 0.5
cbrt_guess: times 4 dd 0x2a514067
deadzone:   dd 0.6
bias_y:     dd 0.929945501              ; what the decoder makes of +-1
bias_num:   dd 0.145
one:        dd 1.0
qm_x:       dd 1.25                     ; 1 / 0.8: x_qm_scale 3
scale16:    dd 0.0000152587890625       ; 1 / 65536
inv_dc:     dd 512.0, 4096.0, 256.0     ; Y, X, B
f65535:     dd 65535.0
f256:       dd 256.0
; U32 distributions: (offset, bits) four times
d_size:     dd 1, 9,  1, 13,  1, 18,  1, 30
d_toc:      dd 0, 10,  1024, 14,  17408, 22,  4211712, 30
d_gscale:   dd 1, 11,  2049, 11,  4097, 12,  8193, 16
d_qdc:      dd 16, 0,  1, 5,  1, 8,  1, 16
d_tps:      dd 100, 0,  1000, 0,  1, 10,  1, 30
d_loops:    dd 0, 0,  0, 3,  0, 16,  0, 32
d_dur:      dd 0, 0,  1, 0,  0, 8,  0, 32
; the order code lengths of code lengths are sent in, and their fixed code
; the fixed code of a count's logarithm, 0..12: (bits, length)
logcount_codes:
    db 17, 5,  11, 4,  15, 4,  3, 4,  9, 4,  7, 4,  4, 3,  2, 3
    db 5, 3,  6, 3,  0, 3,  33, 6,  1, 7
cl_order:   db 1, 2, 3, 4, 0, 5, 17, 6, 16, 7, 8, 9, 10, 11, 12, 13, 14, 15
cl_static:  db 0, 2,  7, 4,  3, 3,  2, 2,  1, 2,  15, 4
; the tree: split on the channel, a gradient leaf for each of four
tree_tokens:
    db 1, 2,  1, 4,  1, 0
    db 0, 5, 0, 0, 0,  0, 5, 0, 0, 0,  0, 5, 0, 0, 0,  0, 5, 0, 0, 0
tree_tokens_len equ $ - tree_tokens
ident_map:  db 0, 1, 2, 3
zigzag:
    db 0, 1, 8, 16, 9, 2, 3, 10, 17, 24, 32, 25, 18, 11, 4, 5
    db 12, 19, 26, 33, 40, 48, 41, 34, 27, 20, 13, 6, 7, 14, 21, 28
    db 35, 42, 49, 56, 57, 50, 43, 36, 29, 22, 15, 23, 30, 37, 44, 51
    db 58, 59, 52, 45, 38, 31, 39, 46, 53, 60, 61, 54, 47, 55, 62, 63
; contexts of a coefficient by how many non-zeros are left and by its position
nz_context:
    dw 0, 0, 31, 62, 62, 93, 93, 93, 93, 123, 123, 123, 123
    times 8 dw 152
    times 12 dw 180
    times 31 dw 206
freq_context:
    db 0, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14
    db 15, 15, 16, 16, 17, 17, 18, 18, 19, 19, 20, 20, 21, 21, 22, 22
    db 23, 23, 23, 23, 24, 24, 24, 24, 25, 25, 25, 25, 26, 26, 26, 26
    db 27, 27, 27, 27, 28, 28, 28, 28, 29, 29, 29, 29, 30, 30, 30, 30
box_signature:
    db 0, 0, 0, 12, "JXL ", 13, 10, 0x87, 10
    db 0, 0, 0, 20, "ftypjxl ", 0, 0, 0, 0, "jxl "
box_signature_len equ $ - box_signature

section .bss align=16
co_mod:     resb CODER_size             ; modular residuals
co_ac:      resb CODER_size             ; VarDCT coefficients
co_aux:     resb CODER_size             ; the tree and the colour profile
gbuf:       resd 4 * GROUP * GROUP      ; a group's channels
zeros:      resd DCBLOCKS * DCBLOCKS    ; channels that are all zero
acsrows:    resd 2 * DCBLOCKS * DCBLOCKS
sharp:      resd DCBLOCKS * DCBLOCKS
block:      resd 3 * 64                 ; one block in Y, X, B
coefs:      resd 3 * 64
dct_tmp:    resd 64
lin:        resd 3 * 64                 ; one block in linear RGB
qmul:       resd 3 * 64                 ; coefficient to quantised, Y, X, B
mix4:       resd 9 * 4
al_cut:     resd 256                    ; the alias table being built
al_right:   resd 256
al_off:     resd 256
al_over:    resd 256
al_under:   resd 256
tokens:     resq 1
ntokens:    resq 1
nhist_ac:   resd 1
coder:      resq 1                      ; the one in use
dc_mul:     resd 3
dc_step_y:  resd 1
lut:        resd 3 * 256                ; sample to linear, R, G, B
mix:        resd 9                      ; linear RGB to opsin absorbance
primaries:  resd 9
acmap:      resb AC_CONTEXTS
nzmap:      resd 3 * GBLOCKS
clfreq:     resd 18
cllen:      resb 18
clcode:     resw 18
bw_p:       resq 1
bw_end:     resq 1
bw_base:    resq 1
bw_acc:     resq 1
bw_cnt:     resd 1
emitting:   resb 1
lossy:      resb 1
quality:    resq 1
width:      resq 1
height:     resq 1
channels:   resq 1                      ; modular channels: colour and alpha
xblocks:    resq 1
yblocks:    resq 1
xgroups:    resq 1
ygroups:    resq 1
ngroups:    resq 1
xdc:        resq 1
ydc:        resq 1
frame:      resq 1
pixels:     resq 1                      ; of this frame
qdc:        resq 1
qac:        resq 1
secbuf:     resq 1
secsize:    resq 1
hdrbuf:     resq 1
hdrsize:    resq 1
toc:        resq 1
nsections:  resq 1
section_at: resq 1
icc:        resq 1                      ; the profile to store, or 0
icc_len:    resq 1
jxlc_at:    resq 1
g_scale:    resd 1
g_qdc:      resd 1
g_qf:       resd 1

section .text

; ---- bits ----------------------------------------------------------------

; bw_start(rdi = buffer, rsi = its size)
bw_start:
    mov [bw_base], rdi
    mov [bw_p], rdi
    add rsi, rdi
    mov [bw_end], rsi
    mov qword [bw_acc], 0
    mov dword [bw_cnt], 0
    ret

; bw_put(eax = value, ecx = bits, at most 32): least significant first.
; Keeps every register but flags.
bw_put:
    push rax
    push rcx
    push rdx
    push rbx
    mov ebx, ecx
    mov eax, eax
    mov ecx, [bw_cnt]
    shl rax, cl
    or rax, [bw_acc]
    add ecx, ebx
    mov rdx, [bw_p]
.flush:
    cmp ecx, 8
    jb .done
    cmp rdx, [bw_end]
    jae m_fail
    mov [rdx], al
    inc rdx
    shr rax, 8
    sub ecx, 8
    jmp .flush
.done:
    mov [bw_p], rdx
    mov [bw_acc], rax
    mov [bw_cnt], ecx
    pop rbx
    pop rdx
    pop rcx
    pop rax
    ret

; up to the next byte boundary
bw_align:
    push rax
    push rcx
    cmp dword [bw_cnt], 0
    je .done
    mov ecx, 8
    sub ecx, [bw_cnt]
    xor eax, eax
    call bw_put
.done:
    pop rcx
    pop rax
    ret

; w_u32(eax = value, rdx = distribution): the first of its four that holds it
w_u32:
    push rbx
    push rsi
    push rdi
    mov ebx, eax
    xor esi, esi
.try:
    mov eax, ebx
    sub eax, [rdx + rsi * 8]
    jb .next
    mov ecx, [rdx + rsi * 8 + 4]
    mov edi, eax
    shr rdi, cl                     ; 64-bit: a shift of 0 keeps the value
    test rdi, rdi
    jz .found
.next:
    inc esi
    cmp esi, 4
    jb .try
    jmp m_fail
.found:
    mov edi, eax
    PUT esi, 2
    mov eax, edi
    mov ecx, [rdx + rsi * 8 + 4]
    call bw_put
    pop rdi
    pop rsi
    pop rbx
    ret

; w_u64(rax = value)
w_u64:
    push rbx
    mov rbx, rax
    test rbx, rbx
    jnz .some
    PUT 0, 2
    jmp .out
.some:
    cmp rbx, 16
    ja .byte
    PUT 1, 2
    lea eax, [rbx - 1]
    mov ecx, 4
    call bw_put
    jmp .out
.byte:
    cmp rbx, 272
    ja .long
    PUT 2, 2
    lea eax, [rbx - 17]
    mov ecx, 8
    call bw_put
    jmp .out
.long:
    PUT 3, 2
    mov eax, ebx
    and eax, 0xfff
    mov ecx, 12
    call bw_put
    shr rbx, 12
.more:
    test rbx, rbx
    jz .end
    PUT 1, 1
    movzx eax, bl
    mov ecx, 8
    call bw_put
    shr rbx, 8
    jmp .more
.end:
    PUT 0, 1
.out:
    pop rbx
    ret

; ---- entropy coding ------------------------------------------------------

; sym(eax = value, edx = histogram): counted, or written with its extra bits.
; Changes rax, rcx, rdx.
sym:
    push rbx
    push rsi
    xor ebx, ebx                    ; extra bits
    xor esi, esi                    ; how many
    cmp eax, 16
    jb .token
    bsr ecx, eax                    ; the top bit
    lea esi, [rcx - 2]              ; extra bits below the two in the token
    mov ebx, eax
    mov ecx, esi
    mov eax, ebx
    shr eax, cl
    and eax, 3
    lea eax, [rax + rsi * 4 + 8]    ; 16 + (n - 4) * 4 + the two
    push rax
    mov eax, 1
    shl eax, cl
    dec eax
    and ebx, eax
    pop rax
.token:
    shl edx, 8
    add edx, eax
    mov rcx, [coder]
    cmp byte [emitting], 0
    jne .write
    inc dword [rcx + CODER.freq + rdx * 4]
    jmp .out
.write:
    cmp rcx, co_aux
    je .prefix
    ; extra bits, their number, the symbol: written backwards later
    mov eax, esi
    shl rax, 21
    or rax, rbx
    mov rcx, rdx
    shl rcx, 26
    or rax, rcx
    mov rcx, [ntokens]
    cmp rcx, ANS_TOKENS
    jae m_fail
    mov rdx, [tokens]
    mov [rdx + rcx * 8], rax
    inc qword [ntokens]
    jmp .out
.prefix:
    movzx eax, word [rcx + CODER.codes + rdx * 2]
    movzx ecx, byte [rcx + CODER.lens + rdx]
    call bw_put
    mov eax, ebx
    mov ecx, esi
    call bw_put
.out:
    pop rsi
    pop rbx
    ret

; coder_reset(rdi = coder)
coder_reset:
    push rdi
    mov ecx, CODER_size / 4
    xor eax, eax
    rep stosd
    pop rdi
    ret

; coder_build(rdi = coder, esi = histograms): codes from the counts
coder_build:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12, rdi
    mov r13d, esi
    xor r14d, r14d
.hist:
    mov eax, r14d
    shl eax, 8
    lea rbx, [r12 + CODER.freq + rax * 4]
    xor ecx, ecx
    xor r8d, r8d                    ; symbols in use
    mov r15d, 1                     ; alphabet size
.scan:
    cmp dword [rbx + rcx * 4], 0
    je .unused
    inc r8d
    lea r15d, [rcx + 1]
.unused:
    inc ecx
    cmp ecx, 256
    jb .scan
    mov [r12 + CODER.size + r14 * 4], r15d
    cmp r12, co_aux
    je .huffman
    mov rdi, r12
    mov esi, r14d
    call ans_build
    jmp .next
.huffman:
    cmp r8d, 2
    jb .next                        ; one symbol takes no bits
    mov eax, r14d
    shl eax, 8
    mov rdi, rbx
    mov esi, r15d
    lea rdx, [r12 + CODER.lens + rax]
    mov ecx, 15
    call build_lengths
    mov eax, r14d
    shl eax, 8
    lea rdi, [r12 + CODER.lens + rax]
    mov esi, r15d
    lea rdx, [r12 + CODER.codes + rax * 2]
    call make_codes
.next:
    inc r14d
    cmp r14d, r13d
    jb .hist
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; ans_build(rdi = coder, esi = histogram): counts scaled to 4096, and the
; decoder's alias table turned inside out
ans_build:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12, rdi
    mov r13d, esi
    mov eax, esi
    shl eax, 8
    lea r14, [r12 + CODER.freq + rax * 4]
    lea r15, [r12 + CODER.count + rax * 2]
    xor ebx, ebx                    ; total
    xor ecx, ecx
.total:
    add ebx, [r14 + rcx * 4]
    mov word [r15 + rcx * 2], 0
    inc ecx
    cmp ecx, 256
    jb .total
    test ebx, ebx
    jnz .scale
    mov word [r15], 4096            ; never used: symbol 0 alone
    jmp .table
.scale:
    xor ecx, ecx
    xor edi, edi                    ; sum of the scaled counts
.one:
    mov eax, [r14 + rcx * 4]
    test eax, eax
    jz .skip
    shl rax, 12
    xor edx, edx
    div rbx
    test eax, eax
    jnz .kept
    mov eax, 1                      ; a symbol in use keeps a share
.kept:
    mov [r15 + rcx * 2], ax
    add edi, eax
.skip:
    inc ecx
    cmp ecx, 256
    jb .one
    ; make the sum exact at the largest
.adjust:
    cmp edi, 4096
    je .table
    xor ecx, ecx
    xor eax, eax                    ; largest count
    xor edx, edx                    ; its symbol
.largest:
    cmp [r15 + rcx * 2], ax
    jbe .smaller
    mov ax, [r15 + rcx * 2]
    mov edx, ecx
.smaller:
    inc ecx
    cmp ecx, 256
    jb .largest
    mov ecx, 4096
    sub ecx, edi
    jns .give
    ; too much: take from the largest, leaving it at least 1
    neg ecx
    dec eax
    cmp ecx, eax
    cmova ecx, eax
    sub [r15 + rdx * 2], cx
    sub edi, ecx
    jmp .adjust
.give:
    add [r15 + rdx * 2], cx
    mov edi, 4096
.table:
    ; where each symbol's slots start
    mov eax, r13d
    shl eax, 8
    lea r14, [r12 + CODER.start + rax * 2]
    xor ecx, ecx
    xor eax, eax
    mov ebx, 1                      ; alphabet size
.start:
    mov [r14 + rcx * 2], ax
    movzx edx, word [r15 + rcx * 2]
    test edx, edx
    jz .none
    lea ebx, [rcx + 1]
.none:
    add eax, edx
    inc ecx
    cmp ecx, 256
    jb .start
    mov [r12 + CODER.size + r13 * 4], ebx

    ; one symbol holding everything has a table of its own shape
    xor ecx, ecx
.alone:
    cmp word [r15 + rcx * 2], 4096
    je .single
    inc ecx
    cmp ecx, 256
    jb .alone
    xor ecx, ecx
    xor r8d, r8d                    ; overfull
    xor r9d, r9d                    ; underfull
.sort:
    movzx eax, word [r15 + rcx * 2]
    cmp ecx, ebx
    jb .in_use
    xor eax, eax
.in_use:
    mov [al_cut + rcx * 4], eax
    cmp eax, 16
    je .sorted
    jb .under
    mov [al_over + r8 * 4], ecx
    inc r8d
    jmp .sorted
.under:
    mov [al_under + r9 * 4], ecx
    inc r9d
.sorted:
    inc ecx
    cmp ecx, 256
    jb .sort
.pair:
    test r8d, r8d
    jz .finish
    dec r8d
    mov eax, [al_over + r8 * 4]     ; o
    test r9d, r9d
    jz m_fail
    dec r9d
    mov edx, [al_under + r9 * 4]    ; u
    mov ecx, 16
    sub ecx, [al_cut + rdx * 4]
    sub [al_cut + rax * 4], ecx
    mov [al_right + rdx * 4], eax
    mov ecx, [al_cut + rax * 4]
    mov [al_off + rdx * 4], ecx
    cmp ecx, 16
    je .pair
    jb .now_under
    mov [al_over + r8 * 4], eax
    inc r8d
    jmp .pair
.now_under:
    mov [al_under + r9 * 4], eax
    inc r9d
    jmp .pair
.finish:
    xor ecx, ecx
.entry:
    cmp dword [al_cut + rcx * 4], 16
    jne .split
    mov [al_right + rcx * 4], ecx
    mov dword [al_off + rcx * 4], 0
    mov dword [al_cut + rcx * 4], 0
    jmp .entered
.split:
    mov eax, [al_cut + rcx * 4]
    sub [al_off + rcx * 4], eax
.entered:
    inc ecx
    cmp ecx, 256
    jb .entry
    jmp .reverse
.single:
    mov eax, ecx
    xor ecx, ecx
.whole:
    mov [al_right + rcx * 4], eax
    mov dword [al_cut + rcx * 4], 0
    mov edx, ecx
    shl edx, 4
    mov [al_off + rcx * 4], edx
    inc ecx
    cmp ecx, 256
    jb .whole
.reverse:
    mov eax, r13d
    shl eax, 12
    lea r15, [r12 + CODER.rev + rax * 2]
    xor ecx, ecx                    ; slot
.slot:
    mov eax, ecx
    shr eax, 4                      ; entry
    mov edx, ecx
    and edx, 15                     ; position in it
    cmp edx, [al_cut + rax * 4]
    jb .own
    add edx, [al_off + rax * 4]
    mov eax, [al_right + rax * 4]
.own:
    movzx eax, word [r14 + rax * 2]
    add eax, edx
    mov [r15 + rax * 2], cx
    inc ecx
    cmp ecx, 4096
    jb .slot
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; VarLenUint8 of eax
var8:
    push rdx
    mov edx, eax
    test edx, edx
    jnz .some
    PUT 0, 1
    jmp .out
.some:
    PUT 1, 1
    bsr eax, edx
    push rax
    mov ecx, 3
    call bw_put
    pop rcx
    mov eax, 1
    shl eax, cl
    xor eax, edx
    call bw_put
.out:
    pop rdx
    ret

; write_counts(rbx = 256 frequencies out of 4096)
write_counts:
    push r12
    push r13
    push r14
    push r15
    xor ecx, ecx
    xor r12d, r12d                  ; symbols in use
    xor r13d, r13d                  ; the first
    xor r14d, r14d                  ; the last
.scan:
    cmp word [rbx + rcx * 2], 0
    je .unused
    test r12d, r12d
    jnz .later
    mov r13d, ecx
.later:
    mov r14d, ecx
    inc r12d
.unused:
    inc ecx
    cmp ecx, 256
    jb .scan
    cmp r12d, 2
    ja .general
    PUT 1, 1                        ; the simple form
    lea eax, [r12 - 1]
    mov ecx, 1
    call bw_put
    mov eax, r13d
    call var8
    cmp r12d, 1
    je .out
    mov eax, r14d
    call var8
    movzx eax, word [rbx + r13 * 2]
    mov ecx, 12
    call bw_put
    jmp .out
.general:
    PUT 0, 1
    PUT 0, 1                        ; not flat
    PUT 7, 3                        ; shift 12: every bit of every count
    PUT 5, 3
    lea eax, [r14 - 2]              ; size - 3
    call var8
    xor ecx, ecx
    xor r15d, r15d                  ; largest logarithm
    xor r12d, r12d                  ; first symbol with it: its count is implied
.log:
    push rcx
    movzx eax, word [rbx + rcx * 2]
    xor edx, edx
    test eax, eax
    jz .logged
    bsr edx, eax
    inc edx
.logged:
    cmp edx, r15d
    jbe .not_larger
    mov r15d, edx
    mov r12d, ecx
.not_larger:
    movzx eax, byte [logcount_codes + rdx * 2]
    movzx ecx, byte [logcount_codes + rdx * 2 + 1]
    call bw_put
    pop rcx
    inc ecx
    cmp ecx, r14d
    jbe .log
    xor edx, edx
.extra:
    cmp edx, r12d
    je .none
    movzx eax, word [rbx + rdx * 2]
    cmp eax, 2
    jb .none
    bsr ecx, eax
    btr eax, ecx
    call bw_put
.none:
    inc edx
    cmp edx, r14d
    jbe .extra
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    ret

; a modular or coefficient stream begins
stream_begin:
    mov qword [ntokens], 0
    ret

; stream_end(): the ANS coder runs backwards over the kept symbols, then the
; state and their bits go out in order
stream_end:
    cmp byte [emitting], 0
    je .none
    cmp qword [ntokens], 0
    je .none
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12, [coder]
    mov r13, [tokens]
    mov r14, [ntokens]
    mov ebx, 0x130000               ; where the decoder must end
.back:
    dec r14
    mov rax, [r13 + r14 * 8]
    mov rcx, rax
    shr rcx, 26
    and ecx, 0x7ff                  ; histogram * 256 + symbol
    movzx r8d, word [r12 + CODER.count + rcx * 2]
    mov rdx, r8
    shl rdx, 20
    mov r9, rbx
    cmp r9, rdx
    jb .fits
    ; the low half of the state goes out: keep it with the symbol
    movzx edx, bx
    shl rdx, 38
    or rax, rdx
    bts rax, 37
    mov [r13 + r14 * 8], rax
    shr ebx, 16
.fits:
    mov eax, ebx
    xor edx, edx
    div r8d                         ; eax quotient, edx remainder
    shl eax, 12
    movzx r9d, word [r12 + CODER.start + rcx * 2]
    add edx, r9d
    shr ecx, 8                      ; histogram
    shl ecx, 12
    add edx, ecx
    movzx ecx, word [r12 + CODER.rev + rdx * 2]
    lea ebx, [rax + rcx]
    test r14, r14
    jnz .back
    mov eax, ebx
    mov ecx, 32
    call bw_put
    mov r15, [ntokens]
.forward:
    mov rbx, [r13 + r14 * 8]
    bt rbx, 37
    jnc .no_state
    mov rax, rbx
    shr rax, 38
    movzx eax, ax
    mov ecx, 16
    call bw_put
.no_state:
    mov rcx, rbx
    shr rcx, 21
    and ecx, 31
    mov eax, ebx
    and eax, 0x1fffff
    call bw_put
    inc r14
    cmp r14, r15
    jb .forward
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
.none:
    ret

; write_static(eax = a code length of a code length, 0..5)
write_static:
    push rdx
    mov edx, eax
    movzx eax, byte [cl_static + rdx * 2]
    movzx ecx, byte [cl_static + rdx * 2 + 1]
    call bw_put
    pop rdx
    ret

; write_code(rbx = lengths, r15d = alphabet size, at least 2)
write_code:
    push r12
    push r13
    push r14
    ; a code of one symbol has no lengths at all
    xor ecx, ecx
    xor r8d, r8d
.used:
    cmp byte [rbx + rcx], 0
    je .empty
    inc r8d
.empty:
    inc ecx
    cmp ecx, r15d
    jb .used
    test r8d, r8d
    jnz .complex
    PUT 1, 2                        ; simple
    PUT 0, 2                        ; one symbol
    lea eax, [r15 - 1]
    bsr ecx, eax
    inc ecx
    call bw_put                     ; the last one is the only one
    jmp .out
.complex:
    xor eax, eax
    mov rdi, clfreq
    mov ecx, 18
    rep stosd
    mov rdi, cllen
    mov ecx, 18
    rep stosb
    xor ecx, ecx
.count:
    movzx eax, byte [rbx + rcx]
    inc dword [clfreq + rax * 4]
    inc ecx
    cmp ecx, r15d
    jb .count
    xor ecx, ecx
    xor r12d, r12d                  ; distinct lengths
.distinct:
    cmp dword [clfreq + rcx * 4], 0
    je .absent
    inc r12d
    mov r13d, ecx
.absent:
    inc ecx
    cmp ecx, 18
    jb .distinct
    cmp r12d, 2
    jb .coded
    push rbx
    mov rdi, clfreq
    mov esi, 18
    mov rdx, cllen
    mov ecx, 5
    call build_lengths
    mov rdi, cllen
    mov esi, 18
    mov rdx, clcode
    call make_codes
    pop rbx
.coded:
    PUT 0, 2                        ; no lengths skipped
    xor r14d, r14d
    mov edi, 32                     ; code space left
.cl:
    movzx edx, byte [cl_order + r14]
    cmp r12d, 2
    jae .cl_multi
    xor eax, eax                    ; one length: it costs no bits later
    cmp edx, r13d
    jne .cl_write
    mov eax, 3
    jmp .cl_write
.cl_multi:
    movzx eax, byte [cllen + rdx]
.cl_write:
    push rax
    call write_static
    pop rax
    cmp r12d, 2
    jb .cl_next
    test eax, eax
    jz .cl_next
    mov ecx, eax
    mov eax, 32
    shr eax, cl
    sub edi, eax
    jz .symbols
.cl_next:
    inc r14d
    cmp r14d, 18
    jb .cl
.symbols:
    xor r14d, r14d
    mov edi, 32768
.symbol:
    movzx edx, byte [rbx + r14]
    movzx eax, word [clcode + rdx * 2]
    movzx ecx, byte [cllen + rdx]
    cmp r12d, 2
    jae .put
    xor eax, eax
    xor ecx, ecx
.put:
    call bw_put
    test edx, edx
    jz .zero
    mov ecx, edx
    mov eax, 32768
    shr eax, cl
    sub edi, eax
    jz .out
.zero:
    inc r14d
    cmp r14d, r15d
    jb .symbol
.out:
    pop r14
    pop r13
    pop r12
    ret

; write_histograms(rsi = coder, edi = histograms, rdx = context map,
; ecx = contexts): nothing while only counting
write_histograms:
    cmp byte [emitting], 0
    je .skip
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12, rsi
    mov r13d, edi
    mov r14, rdx
    mov r15d, ecx
    PUT 0, 1                        ; no LZ77
    cmp r15d, 1
    je .mapped
    PUT 1, 1                        ; a plain context map
    xor ebx, ebx
    cmp r13d, 1
    jbe .bits
    mov ebx, 1
    cmp r13d, 2
    jbe .bits
    mov ebx, 2
    cmp r13d, 4
    jbe .bits
    mov ebx, 3
.bits:
    PUT ebx, 2
    xor edx, edx
.entry:
    movzx eax, byte [r14 + rdx]
    mov ecx, ebx
    call bw_put
    inc edx
    cmp edx, r15d
    jb .entry
.mapped:
    cmp r12, co_aux
    je .prefix
    PUT 0, 1                        ; ANS,
    PUT 3, 2                        ; with alphabets of up to 256
    xor ebx, ebx
.ans_config:
    PUT 4, 4
    PUT 2, 3
    PUT 0, 2
    inc ebx
    cmp ebx, r13d
    jb .ans_config
    xor r14d, r14d
.counts:
    mov eax, r14d
    shl eax, 8
    lea rbx, [r12 + CODER.count + rax * 2]
    call write_counts
    inc r14d
    cmp r14d, r13d
    jb .counts
    jmp .written
.prefix:
    PUT 1, 1                        ; prefix codes
    xor ebx, ebx
.config:
    PUT 4, 4                        ; split exponent 4,
    PUT 2, 3                        ; 2 high bits in the token,
    PUT 0, 2                        ; no low ones
    inc ebx
    cmp ebx, r13d
    jb .config
    xor ebx, ebx
.size:
    mov edx, [r12 + CODER.size + rbx * 4]
    dec edx
    jnz .large
    PUT 0, 1
    jmp .sized
.large:
    PUT 1, 1
    bsr eax, edx
    push rax
    mov ecx, 4
    call bw_put
    pop rcx
    mov eax, 1
    shl eax, cl
    xor eax, edx                    ; the bits below the top one
    call bw_put
.sized:
    inc ebx
    cmp ebx, r13d
    jb .size
    xor r14d, r14d
.code:
    mov r15d, [r12 + CODER.size + r14 * 4]
    cmp r15d, 2
    jb .next
    mov eax, r14d
    shl eax, 8
    lea rbx, [r12 + CODER.lens + rax]
    call write_code
.next:
    inc r14d
    cmp r14d, r13d
    jb .code
.written:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
.skip:
    ret

; the tree, coded by its own single code
write_tree:
    cmp byte [emitting], 0
    je .skip
    push rbx
    mov rdi, co_aux
    call coder_reset
    mov qword [coder], co_aux
    mov byte [emitting], 0
    xor ebx, ebx
.count:
    movzx eax, byte [tree_tokens + rbx]
    xor edx, edx
    call sym
    inc ebx
    cmp ebx, tree_tokens_len
    jb .count
    mov rdi, co_aux
    mov esi, 1
    call coder_build
    mov byte [emitting], 1
    mov rsi, co_aux
    mov edi, 1
    mov rdx, zeros
    mov ecx, 6
    call write_histograms
    xor ebx, ebx
.write:
    movzx eax, byte [tree_tokens + rbx]
    xor edx, edx
    call sym
    inc ebx
    cmp ebx, tree_tokens_len
    jb .write
    mov qword [coder], co_mod
    pop rbx
.skip:
    ret

; ---- modular channels ----------------------------------------------------

; code_plane(rsi = int32 samples, rdx = stride in samples, ecx = width,
; r8d = height, edi = channel): gradient prediction residuals
code_plane:
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    mov qword [coder], co_mod
    mov r12, rsi
    lea r13, [rdx * 4]              ; stride in bytes
    mov r14d, ecx
    mov r15d, r8d
    mov ebp, 3
    sub ebp, edi                    ; the tree's leaf, and its histogram
    xor ebx, ebx                    ; y
.row:
    xor edi, edi                    ; x
.sample:
    lea r9, [r12 + rdi * 4]
    xor r10d, r10d                  ; left
    test edi, edi
    jz .first
    mov r10d, [r9 - 4]
    jmp .left
.first:
    test ebx, ebx
    jz .left
    mov rax, r9
    sub rax, r13
    mov r10d, [rax]
.left:
    mov r11d, r10d                  ; top
    mov r8d, r10d                   ; top left
    test ebx, ebx
    jz .predict
    mov rax, r9
    sub rax, r13
    mov r11d, [rax]
    test edi, edi
    jz .predict
    mov r8d, [rax - 4]
.predict:
    ; left + top - top left, held between left and top
    mov eax, r10d
    cmp r10d, r11d
    jle .ordered
    xchg r10d, r11d
    mov eax, r10d
.ordered:
    add eax, r11d
    sub eax, r8d
    ; r10d = smaller, r11d = larger
    cmp eax, r10d
    cmovl eax, r10d
    cmp eax, r11d
    cmovg eax, r11d
    mov ecx, [r9]
    sub ecx, eax
    lea eax, [rcx + rcx]
    sar ecx, 31
    xor eax, ecx                    ; 0, -1, 1, -2 ... as 0, 1, 2, 3 ...
    mov edx, ebp
    call sym
    inc edi
    cmp edi, r14d
    jb .sample
    add r12, r13
    inc ebx
    cmp ebx, r15d
    jb .row
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

; a modular group header: the global tree, default weights, no transforms
group_header:
    PUT 1, 1
    PUT 1, 1
    PUT 0, 2
    ret

; load_group(rdi = x, rsi = y, rdx = width, rcx = height): the channels of
; that rectangle into gbuf, colour as Y, Co, Cg
load_group:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12, rsi
    imul r12, [width]
    add r12, rdi
    shl r12, 2
    add r12, [pixels]
    mov r13, rdx
    mov r14, rcx
    mov r15, gbuf
    xor ebx, ebx                    ; y
.row:
    xor ecx, ecx
.pixel:
    movzx eax, byte [r12 + rcx * 4]         ; r
    movzx edx, byte [r12 + rcx * 4 + 1]     ; g
    movzx edi, byte [r12 + rcx * 4 + 2]     ; b
    mov esi, eax
    sub esi, edi                    ; Co = r - b
    mov r8d, esi
    sar r8d, 1
    add r8d, edi                    ; t = b + (Co >> 1)
    mov r9d, edx
    sub r9d, r8d                    ; Cg = g - t
    mov r10d, r9d
    sar r10d, 1
    add r10d, r8d                   ; Y = t + (Cg >> 1)
    mov [r15 + rcx * 4], r10d
    mov [r15 + rcx * 4 + GROUP * GROUP * 4], esi
    mov [r15 + rcx * 4 + GROUP * GROUP * 8], r9d
    movzx eax, byte [r12 + rcx * 4 + 3]
    mov [r15 + rcx * 4 + GROUP * GROUP * 12], eax
    inc rcx
    cmp rcx, r13
    jb .pixel
    mov rax, [width]
    lea r12, [r12 + rax * 4]
    add r15, GROUP * 4
    inc ebx
    cmp rbx, r14
    jb .row
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; group_rect(rax = group) -> rdi, rsi, rdx, rcx: x, y, width, height
group_rect:
    xor edx, edx
    div qword [xgroups]
    mov rdi, rdx
    mov rsi, rax
    imul rdi, GROUP
    imul rsi, GROUP
    mov rdx, [width]
    sub rdx, rdi
    mov eax, GROUP
    cmp rdx, rax
    cmova rdx, rax
    mov rcx, [height]
    sub rcx, rsi
    cmp rcx, rax
    cmova rcx, rax
    ret

; the colour and alpha channels of a group, lossless
code_group:                             ; rax = group
    push rbx
    push r12
    push r13
    call group_rect
    mov r12, rdx
    mov r13, rcx
    call load_group
    xor ebx, ebx
.channel:
    mov rax, rbx
    imul rax, rax, GROUP * GROUP * 4
    mov rsi, gbuf
    add rsi, rax
    mov edx, GROUP
    mov ecx, r12d
    mov r8d, r13d
    mov edi, ebx
    call code_plane
    inc ebx
    cmp rbx, [channels]
    jb .channel
    pop r13
    pop r12
    pop rbx
    ret

; the alpha channel of a group, beside a VarDCT frame
code_alpha:                             ; rax = group
    call group_rect
    push rdx
    push rcx
    call load_group
    mov rsi, gbuf + GROUP * GROUP * 12
    mov edx, GROUP
    pop r8
    pop rcx
    xor edi, edi
    jmp code_plane

; ---- the sections --------------------------------------------------------

; a section ends here; with a single group they all run together
end_section:
    cmp qword [ngroups], 1
    je .out
    call bw_align
    mov rax, [bw_p]
    mov rcx, rax
    sub rcx, [section_at]
    mov [section_at], rax
    mov rax, [nsections]
    mov rdx, [toc]
    mov [rdx + rax * 4], ecx
    inc qword [nsections]
.out:
    ret

lf_global:
    PUT 1, 1                        ; default low-frequency quantisation
    cmp byte [lossy], 0
    je .modular
    mov eax, [g_scale]
    mov rdx, d_gscale
    call w_u32
    mov eax, [g_qdc]
    mov rdx, d_qdc
    call w_u32
    PUT 0, 1                        ; our own block context map
    PUT 0, 16                       ; no thresholds
    PUT 1, 1                        ; plain,
    PUT 1, 2                        ; one bit an entry:
    PUT 0, 13                       ; luma
    PUT 0x3ffffff, 26               ; and chroma
    PUT 1, 1                        ; default colour correlation
.modular:
    PUT 1, 1                        ; a global tree
    call write_tree
    mov rsi, co_mod
    mov edi, 4
    mov rdx, ident_map
    mov ecx, 4
    call write_histograms
    cmp byte [lossy], 0
    jne .alpha
    PUT 1, 1                        ; group header: global tree,
    PUT 1, 1                        ; default weights,
    PUT 1, 2                        ; one transform:
    PUT 0, 2                        ; reversible colour transform
    PUT 0, 2                        ; from channel 0
    PUT 0, 3
    PUT 0, 2                        ; YCoCg
    cmp qword [ngroups], 1
    jne .out
    xor eax, eax
    call stream_begin
    call code_group
    jmp stream_end
.alpha:
    cmp qword [channels], 4
    jne .out
    call group_header
    cmp qword [ngroups], 1
    jne .out
    xor eax, eax
    call stream_begin
    call code_alpha
    jmp stream_end
.out:
    ret

; lf_group(rax = its number): low-frequency coefficients and block data
lf_group:
    push rbx
    push r12
    push r13
    push r14
    push r15
    xor edx, edx
    div qword [xdc]
    imul r12, rdx, DCBLOCKS         ; first block across
    imul r13, rax, DCBLOCKS         ; and down
    mov r14, [xblocks]
    sub r14, r12
    mov eax, DCBLOCKS
    cmp r14, rax
    cmova r14, rax                  ; blocks across
    mov r15, [yblocks]
    sub r15, r13
    cmp r15, rax
    cmova r15, rax                  ; blocks down
    imul r13, [xblocks]
    add r13, r12                    ; offset of the first
    PUT 0, 2                        ; no extra precision
    call group_header
    call stream_begin
    xor ebx, ebx
.dc:
    mov rax, [xblocks]
    imul rax, [yblocks]
    imul rax, rbx
    add rax, r13
    mov rsi, [qdc]
    lea rsi, [rsi + rax * 4]
    mov rdx, [xblocks]
    mov ecx, r14d
    mov r8d, r15d
    mov edi, ebx
    call code_plane
    inc ebx
    cmp ebx, 3
    jb .dc
    call stream_end
    ; how many varblocks, then the colour correlation maps, the strategies
    ; with their quantiser, and the sharpness
    mov r12, r14
    imul r12, r15
    lea rax, [r12 - 1]
    xor ecx, ecx
    test rax, rax
    jz .bits
    bsr rcx, rax
    inc ecx
.bits:
    call bw_put
    call group_header
    call stream_begin
    xor ebx, ebx
.cmap:
    mov rsi, zeros
    lea rcx, [r14 + 7]
    shr rcx, 3
    lea r8, [r15 + 7]
    shr r8, 3
    mov rdx, rcx
    mov edi, ebx
    call code_plane
    inc ebx
    cmp ebx, 2
    jb .cmap
    mov eax, [g_qf]
    dec eax
    xor ecx, ecx
.acs:
    mov dword [acsrows + rcx * 4], 0
    lea rdx, [rcx + r12]
    mov [acsrows + rdx * 4], eax
    inc rcx
    cmp rcx, r12
    jb .acs
    mov rsi, acsrows
    mov rdx, r12
    mov ecx, r12d
    mov r8d, 2
    mov edi, 2
    call code_plane
    mov rsi, sharp                  ; the filter's strength, the same everywhere
    mov rdx, r14
    mov ecx, r14d
    mov r8d, r15d
    mov edi, 3
    call code_plane
    call stream_end
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

hf_global:
    PUT 1, 1                        ; default quantisation matrices
    mov rax, [ngroups]
    dec rax
    xor ecx, ecx
    test rax, rax
    jz .selector
    bsr rcx, rax
    inc ecx
.selector:
    xor eax, eax
    call bw_put                     ; one set of histograms
    PUT 2, 2                        ; natural coefficient order
    mov rsi, co_ac
    mov edi, [nhist_ac]
    mov rdx, acmap
    mov ecx, AC_CONTEXTS
    jmp write_histograms

; ac_group(rax = its number): the other coefficients
ac_group:
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    mov qword [coder], co_ac
    xor edx, edx
    div qword [xgroups]
    imul r12, rdx, GBLOCKS
    imul r13, rax, GBLOCKS
    mov r14, [xblocks]
    sub r14, r12
    mov eax, GBLOCKS
    cmp r14, rax
    cmova r14, rax
    mov r15, [yblocks]
    sub r15, r13
    cmp r15, rax
    cmova r15, rax
    imul r13, [xblocks]
    add r13, r12
    xor ebp, ebp                    ; block row
.row:
    xor ebx, ebx                    ; block column
.block:
    mov rax, rbp
    imul rax, [xblocks]
    add rax, r13
    add rax, rbx
    imul rax, rax, 3 * 64 * 2
    add rax, [qac]
    mov r12, rax                    ; the block's coefficients
    xor edi, edi                    ; Y, then X, then B
.channel:
    xor r8d, r8d                    ; non-zeros
    mov ecx, 1
.count:
    movzx eax, byte [zigzag + rcx]
    cmp word [r12 + rax * 2], 0
    je .zero
    inc r8d
.zero:
    inc ecx
    cmp ecx, 64
    jb .count
    ; predicted from the block above and the one to the left
    mov eax, edi
    imul eax, eax, GBLOCKS
    add eax, ebx
    mov r9d, 32
    test ebx, ebx
    jnz .beside
    test ebp, ebp
    jz .predicted
    mov r9d, [nzmap + rax * 4]
    jmp .predicted
.beside:
    mov r9d, [nzmap + rax * 4 - 4]
    test ebp, ebp
    jz .predicted
    add r9d, [nzmap + rax * 4]
    inc r9d
    shr r9d, 1
.predicted:
    mov [nzmap + rax * 4], r8d
    cmp r9d, 8
    jb .ctx
    shr r9d, 1
    add r9d, 4
.ctx:
    xor r10d, r10d                  ; block context: 0 luma, 1 chroma
    test edi, edi
    setnz r10b
    lea r9d, [r10 + r9 * 2]
    movzx edx, byte [acmap + r9]
    mov eax, r8d
    call sym
    test r8d, r8d
    jz .next
    imul r10d, r10d, 458
    add r10d, 74                    ; this block context's first
    xor r11d, r11d                  ; previous coefficient was not zero
    cmp r8d, 4
    seta r11b
    xor r11d, 1
    mov r9d, 1
.coef:
    movzx eax, byte [zigzag + r9]
    movsx esi, word [r12 + rax * 2]
    movzx eax, word [nz_context + r8 * 2]
    movzx ecx, byte [freq_context + r9]
    add eax, ecx
    lea eax, [r11 + rax * 2]
    add eax, r10d
    movzx edx, byte [acmap + rax]
    xor r11d, r11d
    test esi, esi
    setnz r11b
    sub r8d, r11d
    lea eax, [rsi + rsi]
    sar esi, 31
    xor eax, esi
    call sym
    inc r9d
    test r8d, r8d
    jnz .coef
.next:
    add r12, 64 * 2
    inc edi
    cmp edi, 3
    jb .channel
    inc ebx
    cmp rbx, r14
    jb .block
    inc ebp
    cmp rbp, r15
    jb .row
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

; all sections of one frame, into the section buffer
frame_body:
    push rbx
    mov rdi, [secbuf]
    mov rsi, [secsize]
    call bw_start
    mov rax, [bw_p]
    mov [section_at], rax
    mov qword [nsections], 0
    mov qword [coder], co_mod
    call lf_global
    call end_section
    mov rbx, 0
.lf:
    cmp byte [lossy], 0
    je .lf_done
    mov rax, rbx
    call lf_group
    mov qword [coder], co_mod
.lf_done:
    call end_section
    inc rbx
    mov rax, [xdc]
    imul rax, [ydc]
    cmp rbx, rax
    jb .lf
    cmp byte [lossy], 0
    je .hf_done
    call hf_global
.hf_done:
    call end_section
    xor ebx, ebx
.group:
    cmp byte [lossy], 0
    je .lossless
    mov rax, rbx
    call stream_begin
    call ac_group
    call stream_end
    cmp qword [channels], 4
    jne .grouped
    cmp qword [ngroups], 1
    je .grouped
    mov qword [coder], co_mod
    call group_header
    call stream_begin
    mov rax, rbx
    call code_alpha
    call stream_end
    jmp .grouped
.lossless:
    cmp qword [ngroups], 1
    je .grouped                     ; it went with the global channels
    call group_header
    call stream_begin
    mov rax, rbx
    call code_group
    call stream_end
.grouped:
    call end_section
    inc rbx
    cmp rbx, [ngroups]
    jb .group
    call bw_align
    cmp qword [ngroups], 1
    jne .out
    mov rax, [bw_p]
    sub rax, [secbuf]
    mov rdx, [toc]
    mov [rdx], eax
    mov qword [nsections], 1
.out:
    pop rbx
    ret

; ---- headers -------------------------------------------------------------

; image_header(): signature, size, image metadata, colour
image_header:
    push rbx
    PUT 0x0aff, 16
    PUT 0, 1                        ; size in full
    mov eax, [height]
    mov rdx, d_size
    call w_u32
    PUT 0, 3                        ; no fixed aspect ratio
    mov eax, [width]
    mov rdx, d_size
    call w_u32
    PUT 0, 1                        ; metadata: not all default
    cmp qword [pic + PIC.frames], 1
    je .still
    PUT 1, 1                        ; extra fields
    PUT 0, 3                        ; upright
    PUT 0, 1                        ; no intrinsic size
    PUT 0, 1                        ; no preview
    PUT 1, 1                        ; an animation, in milliseconds
    mov eax, 1000
    mov rdx, d_tps
    call w_u32
    PUT 0, 2
    mov eax, [pic + PIC.loops]
    mov rdx, d_loops
    call w_u32
    PUT 0, 1                        ; no timecodes
    jmp .depth
.still:
    PUT 0, 1
.depth:
    PUT 0, 1                        ; integer samples
    PUT 0, 2                        ; of 8 bits
    PUT 1, 1                        ; 16-bit buffers are enough
    cmp qword [channels], 4
    je .with_alpha
    PUT 0, 2
    jmp .extra
.with_alpha:
    PUT 1, 2
    PUT 1, 1                        ; a default extra channel is alpha
.extra:
    movzx eax, byte [lossy]
    mov ecx, 1
    call bw_put                     ; XYB or not
    cmp qword [icc], 0
    je .srgb
    PUT 0, 1
    PUT 1, 1                        ; a profile follows
    PUT 0, 2                        ; of RGB
    jmp .coloured
.srgb:
    PUT 1, 1
.coloured:
    cmp qword [pic + PIC.frames], 1
    je .tone
    PUT 1, 1                        ; default tone mapping
.tone:
    PUT 0, 2                        ; no extensions
    PUT 1, 1                        ; default transform data
    cmp qword [icc], 0
    je .out
    call write_icc
.out:
    pop rbx
    ret

; The profile in the format's own wrapping: the header as differences from a
; predicted one, the rest as it is. rbx, r12-r15 free here.
write_icc:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12, [icc]
    mov r13, [icc_len]
    lea rdi, [r13 + 256]
    call m_alloc
    mov r14, rax                    ; the wrapped profile
    mov r15, rax
    ; the size, and the commands: no tag list, one plain insert
    mov rax, r13
    call .varint
    cmp r13, 128
    jbe .no_commands
    lea rdi, [r13 - 128]
    mov ecx, 3                      ; 0, 1 and the count's bytes
.length:
    shr rdi, 7
    jz .counted
    inc ecx
    jmp .length
.counted:
    mov eax, ecx
    call .varint
    mov word [r15], 0x0100
    add r15, 2
    lea rax, [r13 - 128]
    call .varint
    jmp .header
.no_commands:
    xor eax, eax
    call .varint
.header:
    ; the predicted header
    sub rsp, 128
    mov rdi, rsp
    xor eax, eax
    mov ecx, 128
    rep stosb
    mov eax, r13d
    bswap eax
    mov [rsp], eax
    mov byte [rsp + 8], 4
    mov dword [rsp + 12], 'mntr'
    mov dword [rsp + 16], 'RGB '
    mov dword [rsp + 20], 'XYZ '
    mov dword [rsp + 36], 'acsp'
    mov byte [rsp + 70], 246
    mov byte [rsp + 71], 214
    mov byte [rsp + 73], 1
    mov byte [rsp + 78], 211
    mov byte [rsp + 79], 45
    mov eax, [r12 + 4]
    mov [rsp + 80], eax             ; the creator is predicted as the CMM
    cmp byte [r12 + 40], 'A'
    jne .not_apple
    mov byte [rsp + 41], 'P'
    mov byte [rsp + 42], 'P'
    mov byte [rsp + 43], 'L'
.not_apple:
    cmp byte [r12 + 40], 'M'
    jne .not_microsoft
    mov byte [rsp + 41], 'S'
    mov byte [rsp + 42], 'F'
    mov byte [rsp + 43], 'T'
.not_microsoft:
    cmp word [r12 + 40], 'SG'
    jne .not_sgi
    mov byte [rsp + 42], 'I'
    mov byte [rsp + 43], ' '
.not_sgi:
    cmp word [r12 + 40], 'SU'
    jne .not_sun
    mov byte [rsp + 42], 'N'
    mov byte [rsp + 43], 'W'
.not_sun:
    xor ecx, ecx
.difference:
    mov al, [r12 + rcx]
    sub al, [rsp + rcx]
    mov [r15 + rcx], al
    inc ecx
    cmp ecx, 128
    jb .difference
    add rsp, 128
    add r15, 128
    lea rcx, [r13 - 128]
    lea rsi, [r12 + 128]
    mov rdi, r15
    rep movsb
    mov r15, rdi

    sub r15, r14                    ; its length
    mov rax, r15
    call w_u64
    mov rdi, co_aux
    call coder_reset
    mov qword [coder], co_aux
    mov byte [emitting], 0
    xor ebx, ebx
.count:
    movzx eax, byte [r14 + rbx]
    xor edx, edx
    call sym
    inc rbx
    cmp rbx, r15
    jb .count
    mov rdi, co_aux
    mov esi, 1
    call coder_build
    mov byte [emitting], 1
    mov rsi, co_aux
    mov edi, 1
    mov rdx, zeros
    mov ecx, 41
    call write_histograms
    xor ebx, ebx
.write:
    movzx eax, byte [r14 + rbx]
    xor edx, edx
    call sym
    inc rbx
    cmp rbx, r15
    jb .write
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
.varint:                                ; rax, at r15
    cmp rax, 128
    jb .last
    mov ecx, eax
    or cl, 0x80
    mov [r15], cl
    inc r15
    shr rax, 7
    jmp .varint
.last:
    mov [r15], al
    inc r15
    ret

frame_header:
    push rbx
    PUT 0, 1                        ; not all default
    PUT 0, 2                        ; a regular frame
    movzx eax, byte [lossy]
    xor eax, 1
    mov ecx, 1
    call bw_put                     ; modular or VarDCT
    PUT 0, 2                        ; no flags
    cmp byte [lossy], 0
    jne .xyb
    PUT 0, 1                        ; not YCbCr
.xyb:
    PUT 0, 2                        ; not upsampled
    cmp qword [channels], 4
    jne .no_alpha
    PUT 0, 2                        ; nor the alpha
.no_alpha:
    cmp byte [lossy], 0
    jne .scales
    PUT 1, 2                        ; groups of 256
    jmp .passes
.scales:
    PUT 3, 3                        ; X and B matrix scales
    PUT 2, 3
.passes:
    PUT 0, 2                        ; one pass
    PUT 0, 1                        ; the whole picture
    PUT 0, 2                        ; replacing
    cmp qword [channels], 4
    jne .blended
    PUT 0, 2
.blended:
    cmp qword [pic + PIC.frames], 1
    je .last
    mov rax, [frame]
    mov rdx, [pic + PIC.delays]
    mov eax, [rdx + rax * 4]
    cmp eax, 1
    adc eax, 0                      ; no frame shares its instant
    and eax, 0x7fffffff
    mov rdx, d_dur
    call w_u32
    mov rax, [frame]
    inc rax
    cmp rax, [pic + PIC.frames]
    je .last
    PUT 0, 1                        ; more follow
    PUT 0, 2                        ; not kept as a reference
    jmp .named
.last:
    PUT 1, 1
.named:
    PUT 0, 2                        ; no name
    PUT 0, 1                        ; restoration filters:
    PUT 0, 1                        ; no smoothing kernel,
    cmp byte [lossy], 0
    jne .filtered
    PUT 0, 2                        ; lossless: no edge filter
    jmp .filter_set
.filtered:
    PUT 2, 2                        ; the edge-preserving filter, twice,
    PUT 0, 3                        ; with its default settings
.filter_set:
    PUT 0, 2                        ; no extensions of those
    PUT 0, 2                        ; nor of the frame
    pop rbx
    ret

; ---- colour --------------------------------------------------------------

; powf(xmm0, xmm1) -> xmm0, 0 for a base that is not positive
powf:
    xorps xmm2, xmm2
    comiss xmm0, xmm2
    ja .positive
    xorps xmm0, xmm0
    ret
.positive:
    sub rsp, 8
    movss [rsp], xmm1
    fld dword [rsp]
    movss [rsp], xmm0
    fld dword [rsp]
    fyl2x                           ; y * log2(x)
    fld st0
    frndint
    fsub st1, st0
    fxch
    f2xm1
    fld1
    faddp
    fscale
    fstp st1
    fstp dword [rsp]
    movss xmm0, [rsp]
    add rsp, 8
    ret

; fixed(rsi) -> xmm0: a big-endian s15Fixed16 number
fixed:
    mov eax, [rsi]
    bswap eax
    cvtsi2ss xmm0, eax
    mulss xmm0, [scale16]
    ret

; find_tag(edi = signature) -> rsi = its data, rdx = length; rsi = 0 if none
find_tag:
    mov r8, [icc]
    mov r9, [icc_len]
    mov ecx, [r8 + 128]
    bswap ecx
    cmp ecx, 1000
    ja .none
    lea rax, [r8 + 132]
.tag:
    test ecx, ecx
    jz .none
    lea rsi, [rax + 12]
    sub rsi, r8
    cmp rsi, r9
    ja .none
    cmp [rax], edi
    je .found
    add rax, 12
    dec ecx
    jmp .tag
.found:
    mov esi, [rax + 4]
    bswap esi
    mov edx, [rax + 8]
    bswap edx
    lea rax, [rsi + rdx]
    cmp rax, r9
    ja .none
    cmp edx, 12
    jb .none
    add rsi, r8
    ret
.none:
    xor esi, esi
    ret

; curve(rdi = 256 floats, rsi = a 'curv' or 'para' tag, rdx = length)
; -> eax = 1 when understood
curve:
    push rbx
    push r12
    push r13
    push r14
    sub rsp, 40                     ; g, a, b, c, d, e, f
    mov r12, rdi
    mov r13, rsi
    mov r14, rdx
    cmp dword [r13], 'curv'
    je .table
    cmp dword [r13], 'para'
    jne .no
    movzx eax, word [r13 + 8]
    rol ax, 8
    cmp eax, 4
    ja .no
    mov ebx, eax
    movzx eax, byte [curve_params + rbx]
    lea ecx, [rax * 4 + 12]
    cmp rcx, r14
    ja .no
    mov ecx, eax
    xor eax, eax
    mov [rsp], rax
    mov [rsp + 8], rax
    mov [rsp + 16], rax
    mov [rsp + 24], rax
    xor r8d, r8d
.param:
    lea rsi, [r13 + 12 + r8 * 4]
    call fixed
    movss [rsp + r8 * 4], xmm0
    inc r8d
    cmp r8d, ecx
    jb .param
    ; to the general form: x >= d ? (a x + b)^g + e : c x + f
    cmp ebx, 3
    jae .general
    cmp ebx, 0
    jne .shifted
    mov dword [rsp + 4], 0x3f800000         ; a = 1
    jmp .general                    ; d = 0: everything is the power
.shifted:
    ; d = -b / a; below it 0 (type 1) or c (type 2), and type 2 adds c above
    movss xmm0, [rsp + 8]
    xorps xmm1, xmm1
    subss xmm1, xmm0
    divss xmm1, [rsp + 4]
    movss xmm2, [rsp + 12]          ; c, for type 2
    movss [rsp + 16], xmm1          ; d
    mov dword [rsp + 12], 0         ; no slope below
    movss [rsp + 20], xmm2          ; e
    movss [rsp + 24], xmm2          ; f
.general:
    xor ebx, ebx
.sample:
    cvtsi2ss xmm3, ebx
    mov eax, 255
    cvtsi2ss xmm4, eax
    divss xmm3, xmm4
    comiss xmm3, [rsp + 16]
    jb .linear
    movss xmm0, xmm3
    mulss xmm0, [rsp + 4]
    addss xmm0, [rsp + 8]
    movss xmm1, [rsp]
    call powf
    addss xmm0, [rsp + 20]
    jmp .store
.linear:
    movss xmm0, xmm3
    mulss xmm0, [rsp + 12]
    addss xmm0, [rsp + 24]
.store:
    movss [r12 + rbx * 4], xmm0
    inc ebx
    cmp ebx, 256
    jb .sample
    jmp .yes

.table:
    mov eax, [r13 + 8]
    bswap eax
    mov ebx, eax                    ; entries
    lea rcx, [rbx * 2 + 12]
    cmp rcx, r14
    ja .no
    xor r8d, r8d
.entry:
    cvtsi2ss xmm0, r8d
    mov eax, 255
    cvtsi2ss xmm4, eax
    divss xmm0, xmm4                ; x
    test ebx, ebx
    jz .keep
    cmp ebx, 1
    jne .interpolate
    movzx eax, word [r13 + 12]      ; a gamma, 8.8
    rol ax, 8
    cvtsi2ss xmm1, eax
    divss xmm1, [f256]
    call powf
    jmp .keep
.interpolate:
    lea eax, [rbx - 1]
    cvtsi2ss xmm1, eax
    mulss xmm0, xmm1                ; position
    cvttss2si r9d, xmm0
    lea eax, [rbx - 2]
    cmp r9d, eax
    cmovg r9d, eax
    cvtsi2ss xmm1, r9d
    subss xmm0, xmm1                ; fraction
    movzx eax, word [r13 + 12 + r9 * 2]
    rol ax, 8
    movzx ecx, word [r13 + 14 + r9 * 2]
    rol cx, 8
    sub ecx, eax
    cvtsi2ss xmm1, ecx
    mulss xmm0, xmm1
    cvtsi2ss xmm1, eax
    addss xmm0, xmm1
    divss xmm0, [f65535]
.keep:
    movss [r12 + r8 * 4], xmm0
    inc r8d
    cmp r8d, 256
    jb .entry
.yes:
    mov eax, 1
    jmp .out
.no:
    xor eax, eax
.out:
    add rsp, 40
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; matmul(rdi = out, rsi = left, rdx = right): 3x3 floats
matmul:
    xor r8d, r8d                    ; row
.row:
    xor r9d, r9d                    ; column
.col:
    imul eax, r8d, 3
    movss xmm0, [rsi + rax * 4]
    mulss xmm0, [rdx + r9 * 4]
    movss xmm1, [rsi + rax * 4 + 4]
    mulss xmm1, [rdx + r9 * 4 + 12]
    addss xmm0, xmm1
    movss xmm1, [rsi + rax * 4 + 8]
    mulss xmm1, [rdx + r9 * 4 + 24]
    addss xmm0, xmm1
    add eax, r9d
    movss [rdi + rax * 4], xmm0
    inc r9d
    cmp r9d, 3
    jb .col
    inc r8d
    cmp r8d, 3
    jb .row
    ret

; colour_setup(): sample tables and the matrix to absorbance, from the colour
; profile when it is one of the ordinary matrix kind, else sRGB
colour_setup:
    push rbx
    push r12
    cmp qword [pic + PIC.icc], 0
    je .srgb
    mov rax, [pic + PIC.icc]
    mov [icc], rax
    mov rax, [pic + PIC.icc_len]
    mov [icc_len], rax
    cmp rax, 132
    jb .srgb
    mov rax, [icc]
    cmp dword [rax + 16], 'RGB '
    jne .srgb
    xor ebx, ebx
.channel:
    mov edi, ebx
    imul edi, edi, 4
    mov edi, [.xyz_tags + rdi]
    call find_tag
    test rsi, rsi
    jz .srgb
    cmp rdx, 20
    jb .srgb
    add rsi, 8
    xor r12d, r12d                  ; X, Y, Z down the column
.axis:
    call fixed
    lea eax, [r12 + r12 * 2]
    add eax, ebx
    movss [primaries + rax * 4], xmm0
    add rsi, 4
    inc r12d
    cmp r12d, 3
    jb .axis
    mov edi, ebx
    mov edi, [.trc_tags + rdi * 4]
    call find_tag
    test rsi, rsi
    jz .srgb
    mov eax, ebx
    shl eax, 10
    lea rdi, [lut + rax]
    call curve
    test eax, eax
    jz .srgb
    inc ebx
    cmp ebx, 3
    jb .channel
    sub rsp, 40
    mov rdi, rsp
    mov rsi, xyz_to_srgb
    mov rdx, primaries
    call matmul
    mov rdi, mix
    mov rsi, opsin
    mov rdx, rsp
    call matmul
    add rsp, 40
    jmp .spread
.srgb:
    xor ecx, ecx
.table:
    mov eax, [srgb_linear + rcx * 4]
    mov [lut + rcx * 4], eax
    mov [lut + 1024 + rcx * 4], eax
    mov [lut + 2048 + rcx * 4], eax
    inc ecx
    cmp ecx, 256
    jb .table
    mov rdi, mix
    mov rsi, opsin
    mov rdx, identity
    call matmul
.spread:
    xor ecx, ecx
.four:
    movss xmm0, [mix + rcx * 4]
    shufps xmm0, xmm0, 0
    mov rax, rcx
    shl rax, 4
    movaps [mix4 + rax], xmm0
    inc ecx
    cmp ecx, 9
    jb .four
    mov qword [icc], 0              ; the coefficients are sRGB's now
    pop r12
    pop rbx
    ret
align 4
.xyz_tags: dd 'rXYZ', 'gXYZ', 'bXYZ'
.trc_tags: dd 'rTRC', 'gTRC', 'bTRC'

; ---- the lossy transform -------------------------------------------------

; cube roots of four numbers, none negative: xmm0 -> xmm0. Uses xmm1-xmm3.
cbrt4:
    cvtdq2ps xmm1, xmm0             ; the bits as a number: close to 2^23 log2
    mulps xmm1, [third4]
    cvtps2dq xmm1, xmm1
    paddd xmm1, [cbrt_guess]
%rep 3
    movaps xmm2, xmm1
    mulps xmm2, xmm2
    movaps xmm3, xmm0
    divps xmm3, xmm2
    addps xmm3, xmm1
    addps xmm3, xmm1
    mulps xmm3, [third4]
    movaps xmm1, xmm3
%endrep
    movaps xmm0, xmm1
    ret

; absorb(%1 = which row) -> xmm0: cube root of one mixture, less the bias's
%macro ABSORB 1
    movaps xmm0, [mix4 + %1 * 48]
    mulps xmm0, [lin + rcx]
    movaps xmm1, [mix4 + %1 * 48 + 16]
    mulps xmm1, [lin + 256 + rcx]
    addps xmm0, xmm1
    movaps xmm1, [mix4 + %1 * 48 + 32]
    mulps xmm1, [lin + 512 + rcx]
    addps xmm0, xmm1
    movss xmm1, [opsin_bias]
    shufps xmm1, xmm1, 0
    addps xmm0, xmm1
    xorps xmm1, xmm1
    maxps xmm0, xmm1
    call cbrt4
    movss xmm1, [cbrt_bias]
    shufps xmm1, xmm1, 0
    subps xmm0, xmm1
%endmacro

; load_block(rdi = block column, rsi = block row): into block as Y, X, B,
; repeating the last row and column past the edges
load_block:
    push rbx
    push r12
    xor ebx, ebx                    ; row in the block
.row:
    lea rax, [rsi * 8]
    add rax, rbx
    mov rdx, [height]
    dec rdx
    cmp rax, rdx
    cmova rax, rdx
    imul rax, [width]
    mov r8, [pixels]
    lea r8, [r8 + rax * 4]          ; the picture's row
    xor r9d, r9d
.col:
    lea rax, [rdi * 8]
    add rax, r9
    mov rdx, [width]
    dec rdx
    cmp rax, rdx
    cmova rax, rdx
    mov eax, [r8 + rax * 4]
    lea r10d, [rbx * 8 + r9]
    movzx ecx, al
    mov r11d, [lut + rcx * 4]
    mov [lin + r10 * 4], r11d
    movzx ecx, ah
    mov r11d, [lut + 1024 + rcx * 4]
    mov [lin + 256 + r10 * 4], r11d
    shr eax, 16
    movzx ecx, al
    mov r11d, [lut + 2048 + rcx * 4]
    mov [lin + 512 + r10 * 4], r11d
    inc r9d
    cmp r9d, 8
    jb .col
    inc ebx
    cmp ebx, 8
    jb .row
    xor ecx, ecx
.four:
    ABSORB 0
    movaps xmm4, xmm0
    ABSORB 1
    movaps xmm5, xmm0
    ABSORB 2
    movaps [block + 512 + rcx], xmm0        ; B
    movaps xmm0, xmm4
    addps xmm0, xmm5
    mulps xmm0, [half4]
    movaps [block + rcx], xmm0              ; Y = (L + M) / 2
    subps xmm4, xmm5
    mulps xmm4, [half4]
    movaps [block + 256 + rcx], xmm4        ; X = (L - M) / 2
    add ecx, 16
    cmp ecx, 256
    jb .four
    pop r12
    pop rbx
    ret

; dct(rsi = 64 samples, rdi = 64 coefficients): scaled so that the first is
; the mean; coefficient [fx * 8 + fy], as the format lays them out
dct:
    ; down the columns: dct_tmp[fy][x]
    xor ecx, ecx                    ; fy
.down:
    xorps xmm0, xmm0
    xorps xmm1, xmm1
    mov eax, ecx
    shl eax, 5
    xor edx, edx                    ; row
.sum:
    movss xmm2, [dct_basis + rax]
    shufps xmm2, xmm2, 0
    movaps xmm3, [rsi + rdx]
    mulps xmm3, xmm2
    addps xmm0, xmm3
    movaps xmm3, [rsi + rdx + 16]
    mulps xmm3, xmm2
    addps xmm1, xmm3
    add eax, 4
    add edx, 32
    cmp edx, 256
    jb .sum
    mov eax, ecx
    shl eax, 5
    movaps [dct_tmp + rax], xmm0
    movaps [dct_tmp + rax + 16], xmm1
    inc ecx
    cmp ecx, 8
    jb .down
    ; across the rows
    xor ecx, ecx                    ; fx
.across:
    mov eax, ecx
    shl eax, 5
    movaps xmm4, [dct_basis + rax]
    movaps xmm5, [dct_basis + rax + 16]
    xor edx, edx                    ; fy
.dot:
    mov eax, edx
    shl eax, 5
    movaps xmm0, [dct_tmp + rax]
    mulps xmm0, xmm4
    movaps xmm1, [dct_tmp + rax + 16]
    mulps xmm1, xmm5
    addps xmm0, xmm1
    movhlps xmm1, xmm0
    addps xmm0, xmm1
    movaps xmm1, xmm0
    shufps xmm1, xmm1, 1
    addss xmm0, xmm1
    lea eax, [rdx + rcx * 8]
    movss [rdi + rax * 4], xmm0
    inc edx
    cmp edx, 8
    jb .dot
    inc ecx
    cmp ecx, 8
    jb .across
    ret

; quantise(xmm0 = coefficient, already multiplied) -> eax: near zero is zero
quantise:
    movss xmm1, xmm0
    andps xmm1, [abs_mask]
    comiss xmm1, [deadzone]
    jb .zero
    cvtss2si eax, xmm0
    mov ecx, 32767
    cmp eax, ecx
    cmovg eax, ecx
    neg ecx
    cmp eax, ecx
    cmovl eax, ecx
    ret
.zero:
    xor eax, eax
    ret

; transform_block(rbx = block index, rdi = column, rsi = row)
transform_block:
    push r12
    call load_block
    mov rdi, coefs
    mov rsi, block
    call dct
    mov rdi, coefs + 256
    mov rsi, block + 256
    call dct
    mov rdi, coefs + 512
    mov rsi, block + 512
    call dct
    imul r12, rbx, 3 * 64 * 2
    add r12, [qac]
    mov word [r12], 0               ; the means travel apart
    mov word [r12 + 128], 0
    mov word [r12 + 256], 0
    mov r8d, 1
.coef:
    ; Y first: what the decoder will rebuild of it is taken out of B
    movss xmm0, [coefs + r8 * 4]
    mulss xmm0, [qmul + r8 * 4]
    call quantise
    mov [r12 + r8 * 2], ax
    xorps xmm2, xmm2
    test eax, eax
    jz .rebuilt
    cvtsi2ss xmm2, eax
    cmp eax, 1
    je .unit
    cmp eax, -1
    je .unit
    movss xmm3, [bias_num]
    divss xmm3, xmm2
    subss xmm2, xmm3
    jmp .scaled
.unit:
    mulss xmm2, [bias_y]
.scaled:
    divss xmm2, [qmul + r8 * 4]
.rebuilt:
    movss xmm0, [coefs + 256 + r8 * 4]
    mulss xmm0, [qmul + 256 + r8 * 4]
    call quantise
    mov [r12 + 128 + r8 * 2], ax
    movss xmm0, [coefs + 512 + r8 * 4]
    subss xmm0, xmm2
    mulss xmm0, [qmul + 512 + r8 * 4]
    call quantise
    mov [r12 + 256 + r8 * 2], ax
    inc r8d
    cmp r8d, 64
    jb .coef
    ; the means
    mov rdx, [xblocks]
    imul rdx, [yblocks]
    mov rcx, [qdc]
    lea rcx, [rcx + rbx * 4]
    movss xmm0, [coefs]
    mulss xmm0, [dc_mul]
    cvtss2si eax, xmm0
    mov [rcx], eax
    cvtsi2ss xmm2, eax
    mulss xmm2, [dc_step_y]
    movss xmm0, [coefs + 256]
    mulss xmm0, [dc_mul + 4]
    cvtss2si eax, xmm0
    mov [rcx + rdx * 4], eax
    movss xmm0, [coefs + 512]
    subss xmm0, xmm2
    mulss xmm0, [dc_mul + 8]
    cvtss2si eax, xmm0
    lea rdx, [rdx + rdx]
    mov [rcx + rdx * 4], eax
    pop r12
    ret

; the quantiser for this quality, and the context map of the coefficients
lossy_setup:
    push rbx
    mov rax, [quality]
    dec rax
    imul rax, rax, 12
    mov ecx, [quality_table + rax]
    mov [g_scale], ecx
    mov ecx, [quality_table + rax + 4]
    mov [g_qdc], ecx
    mov ecx, [quality_table + rax + 8]
    mov [g_qf], ecx
    ; per coefficient: weight * field * global scale
    cvtsi2ss xmm1, dword [g_scale]
    mulss xmm1, [scale16]
    cvtsi2ss xmm0, dword [g_qf]
    mulss xmm0, xmm1
    xor ecx, ecx
.weight:
    movss xmm2, [quant_weights + 256 + rcx * 4]     ; Y
    mulss xmm2, xmm0
    movss [qmul + rcx * 4], xmm2
    movss xmm2, [quant_weights + rcx * 4]           ; X
    mulss xmm2, xmm0
    mulss xmm2, [qm_x]
    movss [qmul + 256 + rcx * 4], xmm2
    movss xmm2, [quant_weights + 512 + rcx * 4]     ; B
    mulss xmm2, xmm0
    movss [qmul + 512 + rcx * 4], xmm2
    inc ecx
    cmp ecx, 64
    jb .weight
    cvtsi2ss xmm0, dword [g_qdc]
    mulss xmm0, xmm1
    xor ecx, ecx
.dc:
    movss xmm2, [inv_dc + rcx * 4]
    mulss xmm2, xmm0
    movss [dc_mul + rcx * 4], xmm2
    inc ecx
    cmp ecx, 3
    jb .dc
    movss xmm0, [one]
    divss xmm0, [dc_mul]
    movss [dc_step_y], xmm0

    ; contexts to codes: non-zero counts (luma, chroma), then each of those
    ; by low, middle and high frequencies
    xor ecx, ecx
.counts:
    mov eax, ecx
    and eax, 1
    mov [acmap + rcx], al
    inc ecx
    cmp ecx, 74
    jb .counts
    xor ebx, ebx                    ; block context
.context:
    mov r8d, 1                      ; non-zeros left
.left:
    mov r9d, 1                      ; position
.position:
    lea eax, [r8 + r9]
    cmp eax, 64
    ja .next_left
    mov edx, 2                      ; low
    cmp r9d, 5
    jbe .class
    mov edx, 3
    cmp r9d, 20
    jbe .class
    mov edx, 4
.class:
    imul eax, ebx, 3
    add edx, eax                    ; 2..4 luma, 5..7 chroma
    movzx eax, word [nz_context + r8 * 2]
    movzx ecx, byte [freq_context + r9]
    add eax, ecx
    add eax, eax
    imul ecx, ebx, 458
    add eax, ecx
    mov [acmap + rax + 74], dl
    mov [acmap + rax + 75], dl
    inc r9d
    cmp r9d, 64
    jb .position
.next_left:
    inc r8d
    cmp r8d, 64
    jb .left
    inc ebx
    cmp ebx, 2
    jb .context
    ; a small picture cannot repay a context map and eight tables
    mov dword [nhist_ac], 8
    mov rax, [xblocks]
    imul rax, [yblocks]
    cmp rax, 512
    jae .many
    mov dword [nhist_ac], 1
    mov rdi, acmap
    xor eax, eax
    mov ecx, AC_CONTEXTS
    rep stosb
.many:
    pop rbx
    ret

; all blocks of this frame
transform_frame:
    push rbx
    push r12
    push r13
    xor ebx, ebx                    ; block
    xor r13d, r13d                  ; row
.row:
    xor r12d, r12d
.col:
    mov rdi, r12
    mov rsi, r13
    call transform_block
    inc rbx
    inc r12
    cmp r12, [xblocks]
    jb .col
    inc r13
    cmp r13, [yblocks]
    jb .row
    pop r13
    pop r12
    pop rbx
    ret

; ---- the file ------------------------------------------------------------

; counts, codes, then the frame's header, table of contents and sections
encode_frame:
    push rbx
    mov rax, [frame]
    imul rax, [width]
    imul rax, [height]
    mov rcx, [pic + PIC.pixels]
    lea rax, [rcx + rax * 4]
    mov [pixels], rax
    cmp byte [lossy], 0
    je .count
    call transform_frame
.count:
    mov rdi, co_mod
    call coder_reset
    mov rdi, co_ac
    call coder_reset
    mov byte [emitting], 0
    call frame_body
    mov rdi, co_mod
    mov esi, 4
    call coder_build
    mov rdi, co_ac
    mov esi, [nhist_ac]
    call coder_build
    mov byte [emitting], 1
    call frame_body
    mov rbx, [bw_p]
    sub rbx, [secbuf]               ; the sections' length

    mov rdi, [hdrbuf]
    mov rsi, [hdrsize]
    call bw_start
    cmp qword [frame], 0
    jne .frame
    call image_header
    call bw_align
.frame:
    call frame_header
    PUT 0, 1                        ; sections in order
    call bw_align
    push rbx
    xor ebx, ebx
.entry:
    mov rdx, [toc]
    mov eax, [rdx + rbx * 4]
    mov rdx, d_toc
    call w_u32
    inc rbx
    cmp rbx, [nsections]
    jb .entry
    pop rbx
    call bw_align
    mov rdi, [hdrbuf]
    mov rsi, [bw_p]
    sub rsi, rdi
    call out_put
    mov rdi, [secbuf]
    mov rsi, rbx
    call out_put
    pop rbx
    ret

; a box header: size (all of it) and name
; box(rdi = size, esi = name)
box:
    sub rsp, 8
    mov eax, edi
    bswap eax
    mov [rsp], eax
    mov [rsp + 4], esi
    mov rdi, rsp
    mov esi, 8
    call out_put
    add rsp, 8
    ret

; jxl_encode(rdi = quality: 0 or 100 lossless, else 1..99)
FUNC jxl_encode
    push rbx
    push r12
    push r13
    mov [quality], rdi
    mov byte [lossy], 0
    test rdi, rdi
    jz .mode
    cmp rdi, 100
    jae .mode
    mov byte [lossy], 1
.mode:
    mov rax, [pic + PIC.width]
    mov [width], rax
    lea rcx, [rax + 7]
    shr rcx, 3
    mov [xblocks], rcx
    lea rcx, [rax + GROUP - 1]
    shr rcx, 8
    mov [xgroups], rcx
    lea rcx, [rax + 2047]
    shr rcx, 11
    mov [xdc], rcx
    mov rax, [pic + PIC.height]
    mov [height], rax
    lea rcx, [rax + 7]
    shr rcx, 3
    mov [yblocks], rcx
    lea rcx, [rax + GROUP - 1]
    shr rcx, 8
    mov [ygroups], rcx
    imul rcx, [xgroups]
    mov [ngroups], rcx
    lea rcx, [rax + 2047]
    shr rcx, 11
    mov [ydc], rcx
    mov qword [channels], 3
    cmp qword [pic + PIC.alpha], 0
    je .opaque
    mov qword [channels], 4
.opaque:

    ; the profile is stored as it is when lossless; lossy converts to sRGB
    mov qword [icc], 0
    mov qword [icc_len], 0
    cmp byte [lossy], 0
    jne .convert
    mov rax, [pic + PIC.icc]
    test rax, rax
    jz .profiled
    cmp qword [pic + PIC.icc_len], 128
    jb .profiled
    cmp dword [rax + 16], 'RGB '    ; we always store RGB
    jne .profiled
    mov [icc], rax
    mov rax, [pic + PIC.icc_len]
    mov [icc_len], rax
    jmp .profiled
.convert:
    call colour_setup
    call lossy_setup
    mov rax, [xblocks]
    imul rax, [yblocks]
    mov rbx, rax
    lea rdi, [rax * 4]
    lea rdi, [rdi + rdi * 2]
    call m_alloc
    mov [qdc], rax
    imul rdi, rbx, 3 * 64 * 2
    call m_alloc
    mov [qac], rax
.profiled:

    mov rax, [width]
    imul rax, [height]
    cmp byte [lossy], 0
    je .exact
    lea rax, [rax + rax * 2]
    add rax, rax                    ; 6 bytes a pixel
    jmp .sized
.exact:
    imul rax, [channels]
    lea rax, [rax + rax * 2]        ; 3 bytes a sample
.sized:
    add rax, 1 << 20
    mov [secsize], rax
    mov rdi, rax
    call m_alloc
    mov [secbuf], rax
    mov rax, [icc_len]
    lea rax, [rax + rax * 2]
    mov rcx, [ngroups]
    lea rax, [rax + rcx * 8 + 65536]
    mov [hdrsize], rax
    mov rdi, rax
    call m_alloc
    mov [hdrbuf], rax
    mov rax, [xdc]
    imul rax, [ydc]
    add rax, [ngroups]
    lea rdi, [rax * 4 + 8]
    call m_alloc
    mov [toc], rax
    mov edi, ANS_TOKENS * 8
    call m_alloc
    mov [tokens], rax

    mov rdi, sharp
    mov eax, 4
    mov ecx, DCBLOCKS * DCBLOCKS
    rep stosd

    ; a bare codestream, unless there is metadata to put beside it
    cmp qword [pic + PIC.exif], 0
    je .frames
    mov rdi, box_signature
    mov esi, box_signature_len
    call out_put
    mov rdi, [pic + PIC.exif_len]
    add rdi, 12
    mov esi, 'Exif'
    call box
    sub rsp, 8
    mov qword [rsp], 0              ; the TIFF header follows at once
    mov rdi, rsp
    mov esi, 4
    call out_put
    add rsp, 8
    mov rdi, [pic + PIC.exif]
    mov rsi, [pic + PIC.exif_len]
    call out_put
    mov rax, [out_pos]
    mov [jxlc_at], rax
    xor edi, edi
    mov esi, 'jxlc'
    call box
.frames:
    mov qword [frame], 0
.frame:
    call encode_frame
    inc qword [frame]
    mov rax, [frame]
    cmp rax, [pic + PIC.frames]
    jb .frame
    cmp qword [pic + PIC.exif], 0
    je .done
    mov rbx, [out_pos]
    sub rbx, [jxlc_at]
    mov rdi, [jxlc_at]
    call out_addr
    bswap ebx
    mov [rax], ebx
.done:
    pop r13
    pop r12
    pop rbx
    ret

section .rodata
align 16
abs_mask: times 4 dd 0x7fffffff
