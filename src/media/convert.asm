; Decoding a picture and encoding it again. convert_handles says which pairs of
; formats there are codecs for; imaging.asm sees to the rest.

%include "macros.inc"
%include "media.inc"

extern m_fail, m_alloc, m_sniff, out_put
extern png_decode, png_encode
extern tiff_decode, tiff_encode
extern gif_decode, gif_encode
extern jpeg_decode, jpeg_encode
extern webp_decode, webp_encode
extern jxl_encode
extern avif_decode

section .bss align=16
global pic
pic: resb PIC_size

section .data.rel.ro align=8
; by FMT_*: decode(in, len) fills pic; encode(quality) writes the output
decoders:
    dq 0, jpeg_decode, png_decode, webp_decode, gif_decode, tiff_decode, 0, avif_decode, 0
encoders:
    dq 0, jpeg_encode, png_encode, webp_encode, gif_encode, tiff_encode, jxl_encode, 0, 0

section .rodata
; whether the format holds several frames
animates:
    db 0, 0, 0, 1, 1, 1, 1, 0, 0

section .text

; pic_alloc(width, height, frames) -> rax = the pixels (zeroed), with the
; dimensions set in pic and delays allocated. Fails over the limits.
FUNC pic_alloc
    test rdi, rdi
    jz m_fail
    test rsi, rsi
    jz m_fail
    test rdx, rdx
    jz m_fail
    cmp rdi, MEDIA_SIDE_MAX
    ja m_fail
    cmp rsi, MEDIA_SIDE_MAX
    ja m_fail
    cmp rdx, MEDIA_SIDE_MAX
    ja m_fail
    mov rax, rdi
    imul rax, rsi
    cmp rax, MEDIA_PIXELS_MAX
    ja m_fail
    imul rax, rdx
    cmp rax, MEDIA_PIXELS_MAX
    ja m_fail
    mov [pic + PIC.width], rdi
    mov [pic + PIC.height], rsi
    mov [pic + PIC.frames], rdx
    push rdx
    lea rdi, [rax * 4]
    call m_alloc
    mov [pic + PIC.pixels], rax
    pop rdi
    push rax
    shl rdi, 2
    call m_alloc
    mov [pic + PIC.delays], rax
    pop rax
    ret

; pic_finish(): what the pixels show about themselves
FUNC pic_finish
    mov rsi, [pic + PIC.pixels]
    mov rcx, [pic + PIC.width]
    imul rcx, [pic + PIC.height]
    imul rcx, [pic + PIC.frames]
    mov qword [pic + PIC.alpha], 0
    mov qword [pic + PIC.gray], 1
.pixel:
    mov eax, [rsi]
    cmp eax, 0xff000000
    jae .opaque
    mov qword [pic + PIC.alpha], 1
.opaque:
    mov edx, eax
    shr edx, 8
    xor edx, eax                    ; r^g and g^b in the low 16 bits
    test dx, dx
    jz .gray
    mov qword [pic + PIC.gray], 0
.gray:
    add rsi, 4
    dec rcx
    jnz .pixel

    ; a profile for another colour space would contradict the pixels
    mov rax, [pic + PIC.icc]
    test rax, rax
    jz .out
    cmp qword [pic + PIC.icc_len], 128
    jb .drop
    mov eax, [rax + 16]             ; the data colour space
    cmp eax, 'RGB '
    jne .not_rgb
    mov qword [pic + PIC.gray], 0   ; keep it in colour
    ret
.not_rgb:
    cmp eax, 'GRAY'
    jne .drop
    cmp qword [pic + PIC.gray], 1
    je .out
.drop:
    mov qword [pic + PIC.icc], 0
    mov qword [pic + PIC.icc_len], 0
.out:
    ret

; convert_handles(from, to) -> eax = 1 when convert_job can do it
FUNC convert_handles
    xor eax, eax
    cmp edi, FMT_HEIC
    ja .out
    cmp esi, FMT_HEIC
    ja .out
    lea rdx, [decoders]
    mov edi, edi
    cmp qword [rdx + rdi * 8], 0
    je .out
    lea rdx, [encoders]
    mov esi, esi
    cmp qword [rdx + rsi * 8], 0
    je .out
    mov eax, 1
.out:
    ret

; decode(in, len): pic from any format with a decoder
decode:
    push rbx
    push r12
    sub rsp, 8
    mov rbx, rdi
    mov r12, rsi
    call m_sniff
    lea rdx, [decoders]
    mov rax, [rdx + rax * 8]
    test rax, rax
    jz m_fail
    mov rdi, rbx
    mov rsi, r12
    call rax
    add rsp, 8
    pop r12
    pop rbx
    ret

; convert_job(in, len, format, quality)
FUNC convert_job
    push rbx
    push r12
    sub rsp, 8
    mov rbx, rdx
    mov r12, rcx
    cmp rbx, FMT_HEIC
    ja m_fail
    call decode

    ; where the output holds one picture, frames go one below another, as
    ; libvips writes them
    cmp qword [pic + PIC.frames], 1
    je .single
    lea rax, [animates]
    cmp byte [rax + rbx], 0
    jne .single
    mov rax, [pic + PIC.height]
    imul rax, [pic + PIC.frames]
    cmp rax, MEDIA_SIDE_MAX
    ja m_fail
    mov [pic + PIC.height], rax
    mov qword [pic + PIC.frames], 1
.single:
    call pic_finish
    lea rax, [encoders]
    mov rax, [rax + rbx * 8]
    test rax, rax
    jz m_fail
    mov rdi, r12
    call rax
    add rsp, 8
    pop r12
    pop rbx
    ret

; decode_job(in, len): for the tests. Writes dwords width, height, frames and
; flags (1: alpha, 2: gray), the RGBA pixels, then a dword delay per frame.
FUNC decode_job
    sub rsp, 24
    call decode
    call pic_finish
    mov eax, [pic + PIC.width]
    mov [rsp], eax
    mov eax, [pic + PIC.height]
    mov [rsp + 4], eax
    mov eax, [pic + PIC.frames]
    mov [rsp + 8], eax
    mov eax, [pic + PIC.gray]
    add eax, eax
    or eax, [pic + PIC.alpha]
    mov [rsp + 12], eax
    mov rdi, rsp
    mov esi, 16
    call out_put
    mov rsi, [pic + PIC.width]
    imul rsi, [pic + PIC.height]
    imul rsi, [pic + PIC.frames]
    shl rsi, 2
    mov rdi, [pic + PIC.pixels]
    call out_put
    mov rsi, [pic + PIC.frames]
    shl rsi, 2
    mov rdi, [pic + PIC.delays]
    call out_put
    add rsp, 24
    ret
