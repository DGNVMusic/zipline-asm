; GIF 87a and 89a: global and local palettes, interlace, transparency and
; animation. Decoding composes each frame on the screen as a viewer would, so a
; PIC's frames are whole pictures.

%include "macros.inc"
%include "media.inc"

extern m_fail, m_alloc, m_mark, m_release
extern out_put, out_byte, out_le16, out_pos
extern lzw_decode, lzw_encode, quantize
extern pic, pic_alloc

%define MAX_FRAMES 65535

section .rodata
header:    db "GIF89a"
netscape:  db 0x21, 0xff, 11, "NETSCAPE2.0", 3, 1
; interlaced rows: first and step of the four passes
passes:    db 0, 8,  4, 8,  2, 4,  1, 2

section .bss align=16
input:     resq 1
input_end: resq 1
screen_w:  resq 1
screen_h:  resq 1
global_table: resd 256
global_size: resq 1
local_table: resd 256
colors:    resd 256                     ; the table in use
ncolors:   resq 1
; the graphic control of the next image
disposal:  resq 1
transparent: resq 1                     ; -1: none
delay:     resq 1
; the image at hand
left:      resq 1
top:       resq 1
im_w:      resq 1
im_h:      resq 1
interlaced: resq 1
canvas:    resq 1
saved:     resq 1
data:      resq 1                       ; the image's LZW bytes, joined
indices:   resq 1
frame:     resq 1
counting:  resq 1                       ; 1: only measure
palette:   resd 256

section .text

; need(rcx = bytes): fail unless rsi has them
%macro NEED 1
    lea rax, [rsi + %1]
    cmp rax, [input_end]
    ja m_fail
%endmacro

; read_table(rdi = 256 entries, rcx = how many, rsi) : RGB into RGBA
read_table:
    lea rax, [rcx + rcx * 2]
    add rax, rsi
    cmp rax, [input_end]
    ja m_fail
.entry:
    movzx eax, word [rsi]
    movzx edx, byte [rsi + 2]
    shl edx, 16
    or eax, edx
    or eax, 0xff000000
    stosd
    add rsi, 3
    dec rcx
    jnz .entry
    ret

; blocks(rsi, rdi = where to join them or 0) -> rsi past the terminator,
; rax = bytes. A file cut short ends the chain.
blocks:
    xor edx, edx                    ; total
.block:
    cmp rsi, [input_end]
    jae .out
    movzx ecx, byte [rsi]
    inc rsi
    test ecx, ecx
    jz .out
    mov rax, [input_end]
    sub rax, rsi
    cmp rcx, rax
    cmova rcx, rax
    add rdx, rcx
    test rdi, rdi
    jz .skip
    rep movsb
    jmp .block
.skip:
    add rsi, rcx
    jmp .block
.out:
    mov rax, rdx
    ret

; extension(rsi = after the 0x21) -> rsi past it
extension:
    NEED 1
    movzx eax, byte [rsi]
    inc rsi
    cmp al, 0xf9
    je .control
    cmp al, 0xff
    je .application
.skip:
    xor edi, edi
    jmp blocks
.control:
    NEED 6
    cmp byte [rsi], 4
    jne .skip
    movzx eax, byte [rsi + 1]
    mov edx, eax
    shr edx, 2
    and edx, 7
    mov [disposal], rdx
    mov qword [transparent], -1
    test al, 1
    jz .opaque
    movzx edx, byte [rsi + 4]
    mov [transparent], rdx
.opaque:
    movzx eax, word [rsi + 2]
    imul eax, eax, 10               ; hundredths to milliseconds
    mov [delay], rax
    jmp .skip
.application:
    lea rax, [rsi + 16]
    cmp rax, [input_end]
    ja .skip
    cmp byte [rsi], 11
    jne .skip
    mov rax, "NETSCAPE"
    cmp [rsi + 1], rax
    jne .skip
    cmp byte [rsi + 12], 3
    jne .skip
    cmp byte [rsi + 13], 1
    jne .skip
    movzx eax, word [rsi + 14]
    test eax, eax
    jz .forever
    inc eax                         ; repeats after the first showing
.forever:
    mov [pic + PIC.loops], rax
    jmp .skip

; image_header(rsi = after the 0x2C) -> rsi at the table or the code size
image_header:
    NEED 9
    movzx eax, word [rsi]
    mov [left], rax
    movzx eax, word [rsi + 2]
    mov [top], rax
    movzx eax, word [rsi + 4]
    mov [im_w], rax
    movzx eax, word [rsi + 6]
    mov [im_h], rax
    movzx ebx, byte [rsi + 8]       ; flags
    add rsi, 9
    mov eax, ebx
    and eax, 0x40
    mov [interlaced], rax
    ; the table it uses
    test bl, 0x80
    jz .global
    mov ecx, ebx
    and ecx, 7
    mov eax, 2
    shl eax, cl
    mov [ncolors], rax
    mov ecx, eax
    lea rdi, [local_table]
    xor eax, eax
    push rcx
    mov ecx, 256
    rep stosd
    pop rcx
    lea rdi, [local_table]
    call read_table
    push rsi
    lea rsi, [local_table]
    jmp .use
.global:
    mov rax, [global_size]
    mov [ncolors], rax
    push rsi
    lea rsi, [global_table]
.use:
    lea rdi, [colors]
    mov ecx, 256
    rep movsd
    pop rsi
    ret

; draw(): the image's indices onto the canvas, clipped
draw:
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    mov r12, [indices]              ; next source row
    xor r15d, r15d                  ; interlace pass
    xor r13d, r13d                  ; the row on the screen, within the image
    xor r14d, r14d                  ; source rows done
.row:
    cmp r14, [im_h]
    jae .out
    mov rax, r14
    cmp qword [interlaced], 0
    je .placed
.pass:
    cmp r13, [im_h]
    jb .in_pass
    inc r15d
    cmp r15d, 4
    jae .out
    lea rax, [passes]
    movzx r13d, byte [rax + r15 * 2]
    jmp .pass
.in_pass:
    mov rax, r13
    lea rdx, [passes]
    movzx edx, byte [rdx + r15 * 2 + 1]
    add r13, rdx
.placed:
    add rax, [top]                  ; the screen row
    cmp rax, [screen_h]
    jae .next
    imul rax, [screen_w]
    add rax, [left]
    mov rdi, [canvas]
    lea rdi, [rdi + rax * 4]
    mov rcx, [screen_w]
    sub rcx, [left]
    jbe .next
    cmp rcx, [im_w]
    cmova rcx, [im_w]
    xor ebx, ebx
.pixel:
    cmp rbx, rcx
    jae .next
    movzx eax, byte [r12 + rbx]
    cmp rax, [transparent]
    je .skip
    lea rdx, [colors]
    mov eax, [rdx + rax * 4]
    mov [rdi + rbx * 4], eax
.skip:
    inc rbx
    jmp .pixel
.next:
    add r12, [im_w]
    inc r14
    jmp .row
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

; clear_rect(): the image's area back to nothing
clear_rect:
    mov r8, [top]
    mov r9, [top]
    add r9, [im_h]
    cmp r9, [screen_h]
    cmova r9, [screen_h]
.row:
    cmp r8, r9
    jae .out
    mov rcx, [screen_w]
    sub rcx, [left]
    jbe .out
    cmp rcx, [im_w]
    cmova rcx, [im_w]
    mov rax, r8
    imul rax, [screen_w]
    add rax, [left]
    mov rdi, [canvas]
    lea rdi, [rdi + rax * 4]
    xor eax, eax
    rep stosd
    inc r8
    jmp .row
.out:
    ret

; walk() -> rax = images in the file. Draws each as a frame unless counting.
walk:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov qword [frame], 0
    mov qword [disposal], 0
    mov qword [transparent], -1
    mov qword [delay], 0
    mov rsi, [input]
    add rsi, 13
    cmp qword [global_size], 0
    je .block
    mov rax, [global_size]
    lea rax, [rax + rax * 2]
    add rsi, rax
.block:
    cmp rsi, [input_end]
    jae .done                       ; no trailer: what was read stands
    movzx eax, byte [rsi]
    inc rsi
    cmp al, 0x3b
    je .done
    cmp al, 0x21
    jne .not_extension
    call extension
    jmp .block
.not_extension:
    cmp al, 0x2c
    jne .done                       ; stray bytes after the last image
    cmp qword [frame], MAX_FRAMES
    jae .done
    call image_header
    NEED 1
    movzx r12d, byte [rsi]          ; the code size
    inc rsi
    cmp qword [counting], 0
    je .decode
    cmp qword [frame], 0
    jne .measured
    ; a screen of no size takes the first image's
    cmp qword [screen_w], 0
    je .adopt
    cmp qword [screen_h], 0
    jne .measured
.adopt:
    mov rax, [left]
    add rax, [im_w]
    mov [screen_w], rax
    mov rax, [top]
    add rax, [im_h]
    mov [screen_h], rax
.measured:
    xor edi, edi
    call blocks
    jmp .counted
.decode:
    cmp r12d, 8
    ja m_fail
    call m_mark
    mov r13, rax
    mov rdi, [data]
    call blocks
    mov r14, rax                    ; compressed bytes
    push rsi
    mov rdi, [im_w]
    imul rdi, [im_h]
    cmp rdi, MEDIA_PIXELS_MAX
    ja m_fail
    mov r15, rdi
    call m_alloc
    mov [indices], rax
    ; rows that never arrive stay transparent, or the first colour
    test r15, r15
    jz .drawn
    mov rcx, r15
    mov rdi, rax
    mov rax, [transparent]
    cmp rax, -1
    je .zero
    rep stosb
    jmp .filled
.zero:
    xor eax, eax
    rep stosb
.filled:
    mov rdi, [data]
    mov rsi, r14
    mov rdx, [indices]
    mov rcx, r15
    mov r8, r12
    call lzw_decode
.drawn:
    cmp qword [disposal], 3
    jne .draw
    mov rsi, [canvas]
    mov rdi, [saved]
    mov rcx, [screen_w]
    imul rcx, [screen_h]
    rep movsd
.draw:
    test r15, r15
    jz .keep
    call draw
.keep:
    ; the frame is the screen as it now looks
    mov rax, [screen_w]
    imul rax, [screen_h]
    mov rcx, rax
    imul rax, [frame]
    mov rdi, [pic + PIC.pixels]
    lea rdi, [rdi + rax * 4]
    mov rsi, [canvas]
    rep movsd
    mov rax, [frame]
    mov rdx, [delay]
    mov rdi, [pic + PIC.delays]
    mov [rdi + rax * 4], edx
    ; and then is put away as its control says
    cmp qword [disposal], 2
    jne .not_background
    call clear_rect
    jmp .disposed
.not_background:
    cmp qword [disposal], 3
    jne .disposed
    mov rsi, [saved]
    mov rdi, [canvas]
    mov rcx, [screen_w]
    imul rcx, [screen_h]
    rep movsd
.disposed:
    mov rdi, r13
    call m_release
    pop rsi
.counted:
    inc qword [frame]
    ; a control speaks for one image
    mov qword [disposal], 0
    mov qword [transparent], -1
    mov qword [delay], 0
    jmp .block
.done:
    mov rax, [frame]
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; gif_decode(in, len): fills pic
FUNC gif_decode
    push rbx
    mov [input], rdi
    lea rax, [rdi + rsi]
    mov [input_end], rax
    cmp rsi, 13
    jb m_fail
    mov eax, [rdi]
    cmp eax, 'GIF8'
    jne m_fail
    movzx eax, word [rdi + 6]
    mov [screen_w], rax
    movzx eax, word [rdi + 8]
    mov [screen_h], rax
    movzx ebx, byte [rdi + 10]
    mov qword [global_size], 0
    test bl, 0x80
    jz .no_table
    mov ecx, ebx
    and ecx, 7
    mov eax, 2
    shl eax, cl
    mov [global_size], rax
    mov ecx, eax
    lea rsi, [rdi + 13]
    lea rdi, [global_table]
    call read_table
.no_table:
    mov qword [pic + PIC.loops], 1  ; once, unless the file says otherwise
    mov qword [counting], 1
    call walk
    test rax, rax
    jz m_fail
    mov rdx, rax
    mov rdi, [screen_w]
    mov rsi, [screen_h]
    call pic_alloc
    mov rdi, [screen_w]
    imul rdi, [screen_h]
    shl rdi, 2
    call m_alloc
    mov [canvas], rax
    call m_alloc
    mov [saved], rax
    mov rdi, [input_end]
    sub rdi, [input]
    call m_alloc
    mov [data], rax
    mov qword [counting], 0
    call walk
    pop rbx
    ret

; -------------------------------------------------------------- encoding ---

; gif_encode(quality): write pic, each frame with a palette of its own
FUNC gif_encode
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    sub rsp, 8
    ; a GIF pixel is there or it is not
    mov rsi, [pic + PIC.pixels]
    mov rcx, [pic + PIC.width]
    imul rcx, [pic + PIC.height]
    mov r15, rcx                    ; pixels per frame
    imul rcx, [pic + PIC.frames]
    xor ebp, ebp                    ; 1: some are not
.threshold:
    cmp byte [rsi + 3], 128
    jae .solid
    mov dword [rsi], 0
    mov ebp, 1
    jmp .next_pixel
.solid:
    mov byte [rsi + 3], 255
.next_pixel:
    add rsi, 4
    dec rcx
    jnz .threshold

    lea rdi, [header]
    mov esi, 6
    call out_put
    mov rdi, [pic + PIC.width]
    call out_le16
    mov rdi, [pic + PIC.height]
    call out_le16
    xor edi, edi
    call out_byte                   ; no global table
    call out_byte
    call out_byte
    cmp qword [pic + PIC.frames], 1
    je .frames
    mov rbx, [pic + PIC.loops]
    cmp rbx, 1
    je .frames                      ; once needs no saying
    lea rdi, [netscape]
    mov esi, 16
    call out_put
    xor edi, edi
    test rbx, rbx
    jz .loops
    lea rdi, [rbx - 1]
.loops:
    call out_le16
    xor edi, edi
    call out_byte

.frames:
    mov rdi, r15
    call m_alloc
    mov [indices], rax
    lea rdi, [r15 + r15]
    add rdi, 64
    call m_alloc
    mov [data], rax
    xor r14d, r14d                  ; frame
.frame:
    mov rdi, r15
    imul rdi, r14
    shl rdi, 2
    add rdi, [pic + PIC.pixels]
    mov rsi, [pic + PIC.width]
    mov rdx, [pic + PIC.height]
    mov ecx, 256
    lea r8, [palette]
    mov r9, [indices]
    call quantize
    mov r12, rax                    ; colours
    ; the transparent one, if any
    mov r13, -1
    xor ecx, ecx
    lea rdx, [palette]
.find:
    cmp byte [rdx + rcx * 4 + 3], 0
    jne .visible
    mov r13, rcx
.visible:
    inc ecx
    cmp rcx, r12
    jb .find
    ; bits for that many
    mov ebx, 1
.bits:
    mov eax, 1
    mov ecx, ebx
    shl eax, cl
    cmp rax, r12
    jae .sized
    inc ebx
    jmp .bits
.sized:
    ; graphic control
    mov edi, 0x21
    call out_byte
    mov edi, 0xf9
    call out_byte
    mov edi, 4
    call out_byte
    ; with see-through pictures, each frame is cleared before the next
    mov edi, 1 << 2
    test ebp, ebp
    jz .disposal
    mov edi, 2 << 2
.disposal:
    cmp r13, -1
    je .flags
    or edi, 1
.flags:
    call out_byte
    mov rax, [pic + PIC.delays]
    mov eax, [rax + r14 * 4]
    add eax, 5
    xor edx, edx
    mov ecx, 10
    div ecx
    mov edi, eax
    call out_le16
    xor edi, edi
    cmp r13, -1
    je .index
    mov rdi, r13
.index:
    call out_byte
    xor edi, edi
    call out_byte
    ; the image
    mov edi, 0x2c
    call out_byte
    xor edi, edi
    call out_le16
    call out_le16
    mov rdi, [pic + PIC.width]
    call out_le16
    mov rdi, [pic + PIC.height]
    call out_le16
    lea edi, [rbx - 1 + 0x80]
    call out_byte
    mov qword [rsp], 0
.entry:
    mov rcx, [rsp]
    lea rdx, [palette]
    xor eax, eax
    cmp rcx, r12
    jae .padding
    mov eax, [rdx + rcx * 4]
.padding:
    mov edi, eax
    call out_byte
    shr eax, 8
    mov edi, eax
    call out_byte
    shr eax, 8
    mov edi, eax
    call out_byte
    inc qword [rsp]
    mov ecx, ebx
    mov eax, 1
    shl eax, cl
    cmp [rsp], rax
    jb .entry
    ; the root size is at least two
    mov eax, ebx
    cmp eax, 2
    jae .root
    mov eax, 2
.root:
    mov [rsp], rax
    mov edi, eax
    call out_byte
    mov rdi, [indices]
    mov rsi, r15
    mov rdx, [data]
    mov rcx, [rsp]
    call lzw_encode
    mov r13, rax                    ; bytes
    mov r12, [data]
.block:
    test r13, r13
    jz .blocks_done
    mov ebx, 255
    cmp r13, rbx
    cmovb rbx, r13
    mov edi, ebx
    call out_byte
    mov rdi, r12
    mov rsi, rbx
    call out_put
    add r12, rbx
    sub r13, rbx
    jmp .block
.blocks_done:
    xor edi, edi
    call out_byte
    inc r14
    cmp r14, [pic + PIC.frames]
    jb .frame
    mov edi, 0x3b
    call out_byte
    add rsp, 8
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret
